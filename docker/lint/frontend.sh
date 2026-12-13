#!/bin/sh
# Frontend and spelling checks of the custom modules and themes of the site
# (docker/bin/lint-frontend), the same as the checks of the Holmartis Drupal
# packages (.github/scripts/lint-frontend.sh there) and of drupal.org GitLab CI:
# ESLint for JavaScript and YAML, Stylelint for CSS and CSpell, with the
# configuration, tool versions (core/package.json, yarn.lock) and dictionaries
# of the Drupal core installed in the site (web/core, mounted read-only at
# /site/web). The tools are installed once per core version into the cache
# volume mounted at /cache.
#
# Words that the dictionaries do not know but an extension uses on purpose
# (names, terms) belong to .cspell-project-words.txt in the extension, one per
# line; words of another language in a file rather to a "cspell:ignore" comment
# in that file. Translations (*.po) and the site content (content/*.json) are
# not spell-checked. Arguments: names of extensions to check (default: all).
set -eu

site=/site
cache=/cache
work=/tmp/work
mkdir -p "$cache" "$work"

# Corepack runs the Yarn version of core (packageManager in core/package.json).
export COREPACK_HOME="$cache/corepack" COREPACK_ENABLE_DOWNLOAD_PROMPT=0
export YARN_ENABLE_TELEMETRY=0 YARN_ENABLE_SCRIPTS=0 YARN_ENABLE_GLOBAL_CACHE=1 YARN_GLOBAL_FOLDER="$cache/yarn"

# The CSpell configuration of a contrib project as gitlab_templates prepares
# it (assets/.cspell.json and scripts/prepare-cspell.php), with the
# dictionaries of core; translations are left out.
cat >/tmp/cspell-config.mjs <<'EOF'
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [core, projectName] = process.argv.slice(2);
const config = existsSync('.cspell.json')
  ? JSON.parse(readFileSync('.cspell.json', 'utf8'))
  : {
      language: 'en-US',
      allowCompoundWords: false,
      globRoot: '.',
      minWordLength: 4,
      ignorePaths: [],
      dictionaries: [],
      dictionaryDefinitions: [],
      words: [],
      flagWords: [
        'blacklist->blocklist, denylist',
        'blacklists->blocklists, denylists',
        "blacklist's->blocklist's, denylist's",
        'blacklisted->blocklisted, denylisted',
        'e-mail',
        'grey',
        'queuing',
        'whitelist:allowlist',
        'whitelists:allowlists',
        "whitelist's:allowlist's",
        'whitelisted:allowlisted',
      ],
      overrides: [
        {
          filename: '**/{*.engine,*.inc,*.install,*.module,*.profile,*.theme}',
          languageId: 'php',
        },
      ],
    };

const nonProject = ['web', 'vendor', 'node_modules', '.git', 'recipes'];
const standardNames = ['license', 'copyright', 'maintainers', 'changelog', 'composer'];
const nameParts = projectName.split('_');
const standardFiles = [];
const walk = (dir) => {
  readdirSync(dir, { withFileTypes: true }).forEach((entry) => {
    const path = dir === '.' ? entry.name : join(dir, entry.name);
    if (entry.isDirectory()) {
      if (!nonProject.includes(path)) {
        walk(path);
      }
      return;
    }
    if (entry.name.endsWith('.info.yml')) {
      nameParts.push(...entry.name.replace('.info.yml', '').split('_'));
    }
    const base = entry.name.split('.')[0].toLowerCase();
    if (standardNames.includes(base)) {
      standardFiles.push(path);
    }
  });
};
walk('.');

const unique = (items) => [...new Set(items)].filter((item) => item !== '');
config.words = unique([
  ...(config.words || []),
  ...nameParts,
  'lando',
  'ddev',
  'drush',
  'simpletest',
  'browsertest',
  'chromedriver',
]);
config.ignorePaths = unique([
  ...(config.ignorePaths || []),
  ...nonProject,
  '*.patch',
  '*.svg',
  '*_ignore_*',
  '*cspell.json',
  '**/.*.json',
  'package.json',
  'yarn.lock',
  'phpstan*',
  '.*ignore',
  '**/*.po',
  // Site only: the content of the website in its languages (content/*.json).
  'content/**',
  ...standardFiles,
]);
const definitions = [
  { name: 'drupal', path: `${core}/misc/cspell/drupal-dictionary.txt` },
  { name: 'dictionary', path: `${core}/misc/cspell/dictionary.txt` },
];
if (existsSync('.cspell-project-words.txt')) {
  definitions.push({
    name: 'project-words',
    path: './.cspell-project-words.txt',
    description: "The project's own words",
  });
}
const names = definitions.map((definition) => definition.name);
config.dictionaries = unique([
  ...(config.dictionaries || []),
  'companies',
  'fonts',
  'html',
  'php',
  'softwareTerms',
  'misc',
  'typescript',
  'node',
  'css',
  'bash',
  'filetypes',
  'npm',
  'lorem-ipsum',
  'sql',
  'fullstack',
  ...names,
]);
config.dictionaryDefinitions = [
  ...definitions,
  ...(config.dictionaryDefinitions || []).filter(
    (definition) => !names.includes(definition.name),
  ),
];
writeFileSync('.cspell.json', `${JSON.stringify(config, null, 2)}\n`);
EOF

version=$(sed -n "s/.*const VERSION = '\([^']*\)'.*/\1/p" "$site/web/core/lib/Drupal.php")
if [ -z "$version" ]; then
  echo "No Drupal core in web/core - run composer install first." >&2
  exit 2
fi
core="$cache/drupal-core-$version"
if [ ! -x "$core/node_modules/.bin/cspell" ]; then
  echo "== Tools of Drupal core $version (yarn install)"
  tmp="$cache/tmp-$$"
  rm -rf "$tmp"
  mkdir -p "$tmp/core-$version"
  tar -C "$site/web/core" --exclude=./node_modules -cf - . | tar -C "$tmp/core-$version" -xf -
  if ! (cd "$tmp/core-$version" && corepack yarn install --immutable >"$tmp/yarn.log" 2>&1); then
    tail -n 40 "$tmp/yarn.log" >&2
    rm -rf "$tmp"
    exit 1
  fi
  # Another run may have installed the same version meanwhile.
  mv -T "$tmp/core-$version" "$core" 2>/dev/null || true
  rm -rf "$tmp"
fi
bin="$core/node_modules/.bin"
echo "Drupal core $version: ESLint $("$bin/eslint" --version), Stylelint $("$bin/stylelint" --version), CSpell $("$bin/cspell" --version)"

failed=
checked=0
for dir in "$site"/web/modules/custom/* "$site"/web/themes/custom/*; do
  [ -d "$dir" ] || continue
  name=$(basename "$dir")
  if [ $# -gt 0 ] && ! printf ' %s ' "$*" | grep -q " $name "; then
    continue
  fi
  checked=$((checked + 1))
  echo
  echo "######## $name (${dir#"$site"/})"
  rm -rf "$work"
  mkdir -p "$work/web/modules/custom/$name"
  ln -sfn "$core" "$work/web/core"
  tar -C "$dir" --exclude=./node_modules -cf - . | tar -C "$work/web/modules/custom/$name" -xf -
  cd "$work/web/modules/custom/$name"

  echo "== ESLint (JavaScript and YAML)"
  # The configuration of core for contrib projects, above the extension
  # folder, used in addition to a configuration of the extension.
  ln -sfn "$work/web/core/.eslintrc.passing.json" ../.eslintrc.json
  ln -sfn "$work/web/core/.eslintrc.jquery.json" ../.eslintrc.jquery.json
  [ -e .prettierrc.json ] || ln -s "$work/web/core/.prettierrc.json" .prettierrc.json
  [ -e .prettierignore ] || echo '*.yml' >.prettierignore
  if find . -name '*.min.js' | grep -q . && ! grep -qs '\.min\.js' .eslintignore; then
    echo '*.min.js' >>.eslintignore
  fi
  "$bin/eslint" --no-error-on-unmatched-pattern --ignore-pattern='*.es6.js' \
    --resolve-plugins-relative-to="$work/web/core" --ext=.js,.yml . || failed="$failed $name:ESLint"

  echo "== Stylelint (CSS)"
  if find . -name '*.css' -not -path './node_modules/*' | grep -q .; then
    config="--config=$work/web/core/.stylelintrc.json"
    for file in .stylelintrc .stylelintrc.* stylelint.config.*; do
      if [ -e "$file" ]; then
        config=
      fi
    done
    # shellcheck disable=SC2086 # An empty $config is no argument.
    "$bin/stylelint" --ignore-path ./.stylelintignore $config --formatter=verbose '**/*.css' || failed="$failed $name:Stylelint"
  else
    echo "No CSS files."
  fi

  echo "== CSpell"
  node /tmp/cspell-config.mjs "$work/web/core" "$name"
  "$bin/cspell" -c .cspell.json --show-suggestions --show-context --no-progress . || failed="$failed $name:CSpell"
  cd /
done

echo
if [ "$checked" -eq 0 ]; then
  echo "No custom module or theme to check."
elif [ -n "$failed" ]; then
  echo "Failed:$failed" >&2
  exit 1
else
  echo "All frontend and spelling checks passed ($checked extensions)."
fi
