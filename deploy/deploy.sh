#!/bin/bash
# deploy.sh [--first] [--yes] – deploys the committed web to the shared hosting over SSH
# (SSH alias "adam-web" in ~/.ssh/config) into ~/adam-web on the server.
#
#   without --yes  dry run: checks the target and shows what rsync would change; nothing changes
#                  on the site (the comparison of the configuration may copy config/sync into its
#                  private tmp/ and removes it again)
#   --first        first deploy: installs the site from config/sync into an empty database (needs
#                  settings.local.php); "drush deploy" then runs the deploy hooks (e.g. the initial
#                  content)
#
# Before anything is uploaded (dry runs included) the target is checked. --first stops unless the
# folder is missing or holds nothing but web/sites/default/settings.local.php and tmp/ (or what an
# unfinished first deployment of this repository left there), and later, before the install,
# unless the database has no table; a first deployment that failed after the install is finished
# without installing again (after backups), but only on the site that it installed (the database
# records the commit of the unfinished first deployment that the folder records, the site UUID
# equals config/sync/system.site.yml). Every later deploy stops unless the folder holds this very
# site – DEPLOYED_REVISION is the full hash of a commit of this repository and an ancestor of HEAD,
# the site UUID equals config/sync/system.site.yml – and unless its configuration matches the
# deployed config/sync or, item by item, config/sync of this commit (otherwise a change made in the
# administration would be overwritten; for that comparison config/sync of the commit is copied into
# the private tmp/ of the site and removed again); after a deployment that did not finish
# (DEPLOYING_REVISION) the differences in the configuration which that deployment changes are
# expected as well. Then: back up the database and the
# uploaded files, maintenance mode on, upload, composer install, drush deploy, interface
# translations, maintenance mode off. The content lives in the database and in
# web/sites/default/files on the server – a deploy never overwrites it.
#
# The hosting may be shared with other domains of the owner – the script touches only ~/adam-web
# and ~/adam-web-backups. Symlinks of public_html and DNS are one-time manual steps
# (deploy/README.md). A real deploy (--yes) runs only from main equal to origin/main (DEPLOY_TARGET
# tests excepted). Needs rsync 3 (macOS /usr/bin/rsync is openrsync: refused). Tests against
# a simulated hosting: deploy/tests/run.sh.
set -euo pipefail
HOST='adam-web'
DIR='adam-web'
PHP='php8.5'
# (passed to ssh, rsync and the shell on the server: never an option such as -oProxyCommand=..., and
# nothing that a shell interprets – the questions of the template allow nothing else)
case "$HOST" in
  '' | -* | *[![:alnum:]._@-]*) echo "HOST must be an SSH alias or user@host (now: $HOST)." >&2; exit 2 ;;
esac
case "$DIR" in
  '' | . | .. | -* | *[![:alnum:]._-]*) echo "DIR must be the name of one folder in the home directory (now: $DIR)." >&2; exit 2 ;;
esac
case "$PHP" in
  '' | -* | *[![:alnum:]._/+-]*) echo "PHP must be a command or a full path (now: $PHP)." >&2; exit 2 ;;
esac
# marker of facts still missing in the content (a warning, not a stop; content_placeholder in
# .copier-answers.yml)
PLACEHOLDER='[DOPLNIT'
NL='
'
YES=0
FIRST=0
for arg in "$@"; do
  case "$arg" in
    --yes) YES=1 ;;
    --first) FIRST=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
cd "$(dirname "$0")/.."

# DEPLOY_TARGET only for testing the upload into a local folder – never a host:path, with which
# rsync would upload over SSH without the checks and backups below
if [ -n "${DEPLOY_TARGET:-}" ]; then
  case "$DEPLOY_TARGET" in
    *:*) echo "DEPLOY_TARGET must be an absolute local folder without \":\" (now: $DEPLOY_TARGET)." >&2; exit 2 ;;
    /*) ;;
    *) echo "DEPLOY_TARGET must be an absolute local folder (now: $DEPLOY_TARGET)." >&2; exit 2 ;;
  esac
fi

# rsync 3 (samba rsync): openrsync, the /usr/bin/rsync of macOS, ignores the filter rule of
# .gitignore, and --delete-after would then delete the files that exist only on the server
RSYNC_VERSION=$(rsync --version 2>&1 || true)
case "$(printf '%s\n' "$RSYNC_VERSION" | sed -n -e '1s/[[:space:]][[:space:]]*/ /g' -e '1p')" in
  'rsync version 3.'* | 'rsync version v3.'*) ;;
  *)
    echo "deploy.sh needs rsync 3 (samba rsync); $(command -v rsync || echo 'rsync (not found)') reports:" >&2
    printf '%s\n' "$RSYNC_VERSION" | sed -n -e '/./!d' -e '1,2s/^/  /p' >&2
    echo "The openrsync of macOS (/usr/bin/rsync) ignores the filter rules of the upload and would delete" >&2
    echo "files on the server. Install rsync 3 (e.g. Homebrew: brew install rsync) and put it first in PATH." >&2
    exit 1
    ;;
esac

if [ -n "$(git status --porcelain)" ]; then
  echo "The working tree has uncommitted changes – commit them first." >&2
  exit 1
fi
REV=$(git rev-parse --short HEAD)
REV_FULL=$(git rev-parse HEAD)
if [ "$YES" -eq 1 ] && [ -z "${DEPLOY_TARGET:-}" ]; then
  BRANCH=$(git rev-parse --abbrev-ref HEAD)
  if [ "$BRANCH" != main ] || [ "$REV_FULL" != "$(git rev-parse origin/main 2>/dev/null)" ]; then
    echo "Deploy only from main equal to origin/main (now: $BRANCH at $REV) – merge the PR and pull first." >&2
    exit 1
  fi
fi
# upload exactly the commit (not the working folder): files ignored by git are neither uploaded
# nor deleted on the server (vendor, core, settings.local.php, files)
SRC=$(mktemp -d)
# what a failure leaves on the server: "first" (an unfinished first deployment), "update" (maintenance mode)
STAGE=
finish() {
  status=$?
  rm -rf "$SRC"
  if [ "$status" -ne 0 ] && [ "$STAGE" = first ]; then
    echo >&2
    echo "The first deployment of $REV did not finish – see above for what stopped it (and, if it got as far as" >&2
    echo "the database, what it left there). Once the cause is fixed, deploy/deploy.sh --first --yes repeats it;" >&2
    echo "what the repeat does in each case: deploy/README.md, A failed first deployment." >&2
  elif [ "$status" -ne 0 ] && [ "$STAGE" = update ]; then
    echo >&2
    echo "The deployment of $REV failed; the site may stay in maintenance mode. Fix the cause and deploy" >&2
    echo "this commit or a later one again – the server records the unfinished deployment, and the next one" >&2
    echo "expects its configuration changes (deploy/README.md, A failed deployment) – or roll back" >&2
    echo "(deploy/README.md, Rollback). The backups made just now are in" >&2
    # shellcheck disable=SC2088 # the folder as the reader knows it
    echo "~/$DIR-backups on the server." >&2
  fi
}
trap finish EXIT
git archive HEAD | tar -x -C "$SRC"
# never let rsync --delete run against an incomplete tree
for required in composer.json composer.lock config/sync/core.extension.yml config/sync/system.site.yml \
    deploy/drush.sh deploy/rsync-exclude.txt deploy/rsync-protect.txt web/sites/default/settings.php; do
  test -f "$SRC/$required" || { echo "export of the commit is incomplete: $required missing" >&2; exit 1; }
done
SITE_UUID=$(sed -n 's/^uuid: *//p' "$SRC/config/sync/system.site.yml" | tr -d "'\"")
test -n "$SITE_UUID" || { echo "config/sync/system.site.yml has no uuid" >&2; exit 1; }
# (passed to the server on a command line)
case "$SITE_UUID" in
  *[!0123456789abcdef-]*) echo "config/sync/system.site.yml: the uuid $SITE_UUID is not a lowercase UUID" >&2; exit 1 ;;
esac

# placeholders of missing facts in the commit: configuration, custom code and the initial content
# (content/*.json – imported by the first deployment only)
PLACES=("$SRC/config" "$SRC/web/modules/custom" "$SRC/web/themes/custom")
PLACEHOLDER_FILES=$( { grep -r -l -F -- "$PLACEHOLDER" "${PLACES[@]}" 2>/dev/null || true; } | sed "s#^$SRC/##")
if [ -n "$PLACEHOLDER_FILES" ]; then
  COUNT=$( { grep -r -o -h -F -- "$PLACEHOLDER" "${PLACES[@]}" 2>/dev/null || true; } | wc -l | tr -d ' ')
  echo "WARNING: $COUNT placeholder(s) \"$PLACEHOLDER\" in $(printf '%s\n' "$PLACEHOLDER_FILES" | wc -l | tr -d ' ') file(s) of the commit –"
  echo "         the website shows them until the facts are filled in (docker/bin/smoke-test lists the pages):"
  printf '%s\n' "$PLACEHOLDER_FILES" | sed -n '1,10s/^/           /p'
fi

# deploy/rsync-exclude.txt: never uploaded and never deleted on the server; deploy/rsync-protect.txt:
# files that exist only on the server (Composer scaffold, uploads, private files) – never deleted,
# without relying on the filter rule of .gitignore, which covers the other files ignored by git
RSYNC_OPTS=(-az --delete-after "--exclude-from=$SRC/deploy/rsync-exclude.txt"
  "--filter=merge $SRC/deploy/rsync-protect.txt" "--filter=:- .gitignore")
# DEPLOY_TARGET only for testing the upload into a local folder: DEPLOY_TARGET=/tmp/x deploy/deploy.sh [--yes]
# (with --yes it uploads into the folder and stops – the server is never contacted)
TARGET=${DEPLOY_TARGET:-$HOST:$DIR}

refuse() {
  echo "STOP: ~/$DIR on $HOST – $1." >&2
  echo "Nothing was uploaded or changed. See deploy/README.md, \"${2:-Which site is in the folder}\"." >&2
  exit 1
}
field() { printf '%s\n' "$IDENTITY" | sed -n "s/^$1=//p"; }
# a commit of this repository, written as the script writes it: the full hash – never a branch,
# a tag, HEAD or an abbreviation, which git would resolve in this repository whatever the server holds
FULL_HASH='^[0123456789abcdef]{40}$'
is_commit() { [[ $1 =~ $FULL_HASH ]] && git cat-file -e "$1^{commit}" 2>/dev/null; }
short() { git rev-parse --short "$1"; }
# the names (as drush config:status lists them) of the configuration files changed from $1 to $2:
# the difference and every file a commit between them touched; a renamed file by both names (git
# would list only the new one, but the active configuration still holds the old one)
config_changes() {
  { git diff --no-renames --name-only "$1" "$2" -- config/sync
    git log --no-renames --format= --name-only "$1..$2" -- config/sync; } |
    awk '/^config\/sync\/.*\.yml$/ { name = $0; sub(/^.*\//, "", name); sub(/\.yml$/, "", name); print name }' |
    LC_ALL=C sort -u
}
# in_list <name> <list>: the list (one name per line) holds the name
in_list() {
  case "$NL$2$NL" in
    *"$NL$1$NL"*) return 0 ;;
  esac
  return 1
}
# Compares the active configuration on the server with config/sync of this commit, item by item
# (each configuration in each collection, the language overrides included), as drush config:status
# compares it with the deployed config/sync. Of the names in CHANGED, sets CONFLICTS – the items that
# differ from both, one per line ("name" or "name (collection)"; a name that the comparison does
# not confirm counts too) – and ACCEPTED, the names whose items all equal this commit. config/sync
# of the commit goes into the private tmp/ of the site for the comparison and is removed again.
compare_with_commit() {
  echo "== server: compare the changed configuration with config/sync of $REV"
  rsync -a --delete "$SRC/config/sync/" "$HOST:$DIR/tmp/deploy-commit-config/" ||
    refuse "config/sync of $REV could not be copied into ~/$DIR/tmp for the comparison"
  # (a function: macOS bash 3.2 mis-parses a here-document inside $( ))
  compare_remote() {
    ssh "$HOST" bash -s -- "$DIR" "$PHP" <<'COMPARE'
set -eu
DIR=$1; PHP=$2
cd ~/"$DIR"
export PHP
status=0
DEPLOY_COMMIT_CONFIG="$PWD/tmp/deploy-commit-config" bash deploy/drush.sh php:eval '
$dir = getenv("DEPLOY_COMMIT_CONFIG");
if (!is_string($dir) || !is_file("$dir/system.site.yml")) {
  throw new \RuntimeException("No configuration of the commit in $dir.");
}
$active = \Drupal::service("config.storage");
$transformer = \Drupal::service("config.import_transformer");
// The items in which the active configuration differs from a storage, as drush config:status
// finds them: "name" or "name collection"; a renamed configuration by both names.
$differences = function (\Drupal\Core\Config\StorageInterface $storage) use ($active, $transformer): array {
  $comparer = new \Drupal\Core\Config\StorageComparer($active, $transformer->transform($storage));
  $comparer->createChangelist();
  $items = [];
  foreach ($comparer->getAllCollectionNames() as $collection) {
    foreach ($comparer->getChangelist(NULL, $collection) as $operation => $names) {
      foreach ($names as $name) {
        foreach ($operation === "rename" ? $comparer->extractRenameNames($name) : [$name] as $one) {
          $items[trim("$one $collection")] = TRUE;
        }
      }
    }
  }
  return $items;
};
$deployed = $differences(\Drupal::service("config.storage.sync"));
$commit = $differences(new \Drupal\Core\Config\FileStorage($dir));
foreach (array_keys($deployed) as $item) {
  echo isset($commit[$item]) ? "differs=" : "equals=", $item, PHP_EOL;
}
echo "compared=done", PHP_EOL;
' || status=$?
rm -rf tmp/deploy-commit-config
exit "$status"
COMPARE
  }
  COMPARISON=$(compare_remote) || refuse "the comparison with config/sync of $REV failed (exit status $?)"
  [ "$(printf '%s\n' "$COMPARISON" | sed -n 's/^compared=//p')" = 'done' ] ||
    refuse "the comparison with config/sync of $REV did not finish"
  CONFLICTS=
  ACCEPTED=
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    differs=$(printf '%s\n' "$COMPARISON" | sed -n 's/^differs=//p' | awk -v name="$name" '$1 == name')
    if [ -n "$differs" ]; then
      CONFLICTS="$CONFLICTS$(printf '%s\n' "$differs" | sed 's/^\([^ ]*\) \(.*\)$/\1 (\2)/')$NL"
    elif printf '%s\n' "$COMPARISON" | sed -n 's/^equals=//p' | awk -v name="$name" '$1 == name { found = 1 } END { exit !found }'; then
      ACCEPTED="$ACCEPTED$name$NL"
    else
      CONFLICTS="$CONFLICTS$name (not confirmed by the comparison)$NL"
    fi
  done <<CHANGED
$CHANGED
CHANGED
}

# the target, before anything is uploaded (dry runs too)
# --first: the unfinished first deployment of this repository that the folder holds (DEPLOYING_REVISION,
# a full hash), or "-"
UNFINISHED=-
if [ -z "${DEPLOY_TARGET:-}" ] && [ "$FIRST" = 1 ]; then
  # --first replaces the code of the folder and installs into its database: only a new folder,
  # prepared as deploy/README.md describes, qualifies
  echo "== server: check that ~/$DIR holds no site"
  # (a function: macOS bash 3.2 mis-parses a here-document inside $( ))
  inspect_new() {
    ssh "$HOST" bash -s -- "$DIR" <<'CHECK'
set -euo pipefail
DIR=$1
if [ ! -e ~/"$DIR" ] && [ ! -L ~/"$DIR" ]; then
  echo "folder=missing"
  echo "check=done"
  exit 0
fi
cd ~/"$DIR"
echo "revision=$(cat DEPLOYED_REVISION 2>/dev/null || true)"
echo "deploying=$(cat DEPLOYING_REVISION 2>/dev/null || true)"
# everything but the hosting settings and the private tmp/ of the site, unexpected folders not
# descended into; an error of find (e.g. an unreadable folder) ends the check without check=done
entries=$(find . -mindepth 1 \
  \( -path ./tmp -prune \) -o \
  \( \( -path ./web -o -path ./web/sites -o -path ./web/sites/default \) -type d \) -o \
  \( -path ./web/sites/default/settings.local.php \( -type f -o -type l \) \) -o \
  \( -print -prune \))
printf '%s\n' "$entries" | sed -e '/^$/d' -e 's#^\./#entry=#'
echo "check=done"
CHECK
  }
  IDENTITY=$(inspect_new) || refuse "the check of the folder failed (exit status $?)" "First deployment"
  DEPLOYED=$(field revision | head -n 1)
  DEPLOYING=$(field deploying | head -n 1)
  ENTRIES=$(field entry)
  if [ "$(field check)" != "done" ]; then
    refuse "the check of the folder did not finish" "First deployment"
  elif [ "$(field folder)" = missing ]; then
    # shellcheck disable=SC2088 # the folder as the reader knows it
    echo "~/$DIR does not exist yet – the first deployment creates it."
  elif [ -n "$DEPLOYED" ]; then
    refuse "it already holds an installed site (DEPLOYED_REVISION $DEPLOYED) – deploy without --first" "First deployment"
  elif [ -z "$ENTRIES" ]; then
    # shellcheck disable=SC2088 # the folder as the reader knows it
    echo "~/$DIR holds no site (at most the hosting settings and tmp/)."
  elif [ -n "$DEPLOYING" ] && is_commit "$DEPLOYING"; then
    UNFINISHED=$DEPLOYING
    # the site that it may have installed must not get older code (as after a failed deployment)
    git merge-base --is-ancestor "$DEPLOYING" HEAD ||
      refuse "it holds an unfinished first deployment of $(short "$UNFINISHED"), and $REV does not contain it; repeat it with that commit or a later one" "A failed first deployment"
    # shellcheck disable=SC2088 # the folder as the reader knows it
    echo "~/$DIR holds an unfinished first deployment of this repository ($(short "$UNFINISHED")) – it is repeated: if that"
    echo "deployment installed the site, the install is skipped and the remaining steps run; else a database that"
    echo "has tables stops it before the install."
  else
    refuse "it is not empty: --first deploys only into a folder that holds nothing but
web/sites/default/settings.local.php and tmp/; found (the first 10):
$(printf '%s\n' "$ENTRIES" | sed -n '1,10s/^/  /p')
A website deployed otherwise (e.g. the one this site replaces) stays untouched" "First deployment"
  fi
elif [ -z "${DEPLOY_TARGET:-}" ]; then
  # the folder must hold this very site: another site in it (e.g. a website that this one replaces)
  # would get this code and configuration on its database
  echo "== server: check that ~/$DIR holds this site"
  # (a function: macOS bash 3.2 mis-parses a here-document inside $( ))
  identify() {
    ssh "$HOST" bash -s -- "$DIR" "$PHP" <<'IDENTIFY'
set -eu
DIR=$1; PHP=$2
[ -d ~/"$DIR" ] || { echo "folder=missing"; echo "check=done"; exit 0; }
cd ~/"$DIR"
export PHP
echo "revision=$(cat DEPLOYED_REVISION 2>/dev/null || true)"
echo "deploying=$(cat DEPLOYING_REVISION 2>/dev/null || true)"
if [ ! -x vendor/bin/drush ] || [ ! -f deploy/drush.sh ]; then
  echo "drush=missing"
  echo "check=done"
  exit 0
fi
bash deploy/drush.sh php:eval 'echo "site-uuid=" . \Drupal::config("system.site")->get("uuid") . PHP_EOL;' 2>/dev/null || echo "drush=failed"
if drift=$(bash deploy/drush.sh config:status --format=list 2>/dev/null); then
  printf '%s\n' "$drift" | sed -e '/^$/d' -e 's/^/drift=/'
else
  echo "drush=failed"
fi
echo "check=done"
IDENTIFY
  }
  IDENTITY=$(identify) || refuse "the check of the folder failed (exit status $?)"
  DEPLOYED=$(field revision | head -n 1)
  DEPLOYING=$(field deploying | head -n 1)
  REMOTE_UUID=$(field site-uuid | head -n 1)
  DRIFT=$(field drift)
  # the names in DRIFT: IMPORTED – changed by the unfinished deployment (DEPLOYING_REVISION); CHANGED
  # – any other; of these, ACCEPTED – equal to this commit already (compare_with_commit)
  IMPORTED=
  CHANGED=
  ACCEPTED=
  if [ "$(field check)" != "done" ]; then
    refuse "the check of the folder did not finish"
  elif [ "$(field folder)" = missing ]; then
    refuse "the folder does not exist; the first deployment runs with --first"
  elif [ -z "$DEPLOYED" ] && [ -n "$DEPLOYING" ] && is_commit "$DEPLOYING"; then
    refuse "the first deployment of $(short "$DEPLOYING") did not finish; repeat it with --first" "A failed first deployment"
  elif [ -z "$DEPLOYED" ]; then
    refuse "no DEPLOYED_REVISION: the folder was not deployed by this script, or its first deployment did not finish"
  elif ! is_commit "$DEPLOYED"; then
    refuse "the deployed revision $DEPLOYED is not in this repository (as a full commit hash): the folder holds another site"
  elif ! git merge-base --is-ancestor "$DEPLOYED" HEAD; then
    refuse "the deployed revision $DEPLOYED is not an ancestor of $REV: this commit is older than the deployed code, or diverged from it"
  elif [ -n "$(field drush)" ]; then
    refuse "Drush does not run there ($(field drush | head -n 1))"
  elif [ "$REMOTE_UUID" != "$SITE_UUID" ]; then
    refuse "its site UUID is ${REMOTE_UUID:-unknown}, config/sync/system.site.yml has $SITE_UUID: another site"
  fi
  if [ -n "$DEPLOYING" ]; then
    # the deployment of DEPLOYING did not finish: its upload may have put its config/sync on the
    # server before the import, so the configuration it changes differs – expected, imported now
    if ! is_commit "$DEPLOYING" || ! git merge-base --is-ancestor "$DEPLOYED" "$DEPLOYING"; then
      refuse "DEPLOYING_REVISION records an unfinished deployment of $DEPLOYING, which is not a later commit of this repository"
    elif ! git merge-base --is-ancestor "$DEPLOYING" HEAD; then
      refuse "the deployment of $(short "$DEPLOYING") did not finish; deploy that commit or a later one ($REV does not contain it)" "A failed deployment"
    fi
    EXPECTED=$(config_changes "$DEPLOYED" "$DEPLOYING")
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      if in_list "$name" "$EXPECTED"; then
        IMPORTED="$IMPORTED$name$NL"
      else
        CHANGED="$CHANGED$name$NL"
      fi
    done <<DRIFT
$DRIFT
DRIFT
  elif [ -n "$DRIFT" ]; then
    CHANGED="$DRIFT$NL"
  fi
  # Configuration that differs from the deployed config/sync (and that no unfinished deployment
  # changes) may already equal this commit – e.g. a translation that drush locale:update wrote on
  # the server and that was exported and committed since: its import changes nothing there. Only
  # what differs from both would be overwritten.
  if [ -n "$CHANGED" ]; then
    compare_with_commit
    if [ -n "$CONFLICTS" ] && [ -n "$DEPLOYING" ]; then
      echo "The deployment of $(short "$DEPLOYING") did not finish, and the configuration on the server differs from the" >&2
      echo "deployed config/sync also where that deployment changes nothing, and from config/sync of $REV – a change" >&2
      echo "made in the administration would be overwritten. Do not export the whole active configuration now (it" >&2
      echo "still holds the state before that deployment): repeat the change locally and commit it, or undo it in the" >&2
      echo "administration (deploy/README.md, A failed deployment). Unexpected differences:" >&2
      printf '%s' "$CONFLICTS" >&2
      exit 1
    elif [ -n "$CONFLICTS" ]; then
      echo "The configuration on the server differs from the deployed config/sync and from config/sync of $REV – a" >&2
      echo "change made in the administration (or by the interface translations) would be overwritten. Make the same" >&2
      echo "change locally, export it and commit it – a commit that contains it passes this check (deploy/README.md," >&2
      echo "Next deployments). Differences:" >&2
      printf '%s' "$CONFLICTS" >&2
      exit 1
    fi
  fi
  # shellcheck disable=SC2088 # the folder as the reader knows it
  echo "~/$DIR holds this site (UUID $SITE_UUID, deployed $(short "$DEPLOYED"))$( [ -n "$DRIFT" ] || echo '; configuration unchanged')."
  if [ -n "$DEPLOYING" ]; then
    echo "The deployment of $(short "$DEPLOYING") did not finish (the site may be in maintenance mode); this one completes it."
    [ -z "$IMPORTED" ] || echo "Configuration that it changes and the server has not imported yet: $(printf '%s' "$IMPORTED" | wc -l | tr -d ' ') item(s) – imported now."
  fi
  if [ -n "$ACCEPTED" ]; then
    echo "Configuration that differs from the deployed config/sync but already equals $REV (its import changes nothing"
    echo "there): $(printf '%s' "$ACCEPTED" | tr '\n' ' ' | sed 's/ $//')"
  fi
fi

if [ "$YES" -ne 1 ]; then
  echo "DRY RUN (commit $REV) – nothing changes on the server. Files that would change:"
  rsync "${RSYNC_OPTS[@]}" -n --itemize-changes "$SRC/" "$TARGET/" | sed -n "1,60p"  # sed reads all: no SIGPIPE for rsync
  if [ "$FIRST" -eq 1 ] && [ "$UNFINISHED" != - ]; then
    echo "Then on the server: composer install --no-dev; the install skipped if the unfinished first deployment installed the site (backups first), else a check that the database has no table and drush site:install --existing-config; drush deploy, translations."
  elif [ "$FIRST" -eq 1 ]; then
    echo "Then on the server: composer install --no-dev, a check that the database has no table, drush site:install --existing-config, drush deploy (creates the initial content), translations."
  else
    echo "Then on the server: backups, maintenance mode, composer install --no-dev, drush deploy, translations, maintenance mode off."
  fi
  echo "Run again with --yes to deploy."
  exit 0
fi

# (passed to the server on command lines: hexadecimal only)
HEX='^[0123456789abcdef]+$'
if ! [[ $REV =~ $HEX && $REV_FULL =~ $FULL_HASH ]] || { [ "$UNFINISHED" != - ] && ! [[ $UNFINISHED =~ $FULL_HASH ]]; }; then
  echo "unexpected commit hash (HEAD $REV_FULL, unfinished first deployment $UNFINISHED)" >&2
  exit 1
fi
if [ -z "${DEPLOY_TARGET:-}" ]; then
  if [ "$FIRST" = 1 ]; then
    echo "== server: start of the first deployment"
    STAGE=first
  else
    echo "== server: backups, maintenance mode"
    STAGE=update
  fi
  ssh "$HOST" bash -s -- "$DIR" "$PHP" "$REV" "$REV_FULL" "$FIRST" "$UNFINISHED" <<'PRE'
set -eu
DIR=$1; PHP=$2; REV=$3; REV_FULL=$4; FIRST=$5; UNFINISHED=$6
mkdir -p ~/"$DIR"
cd ~/"$DIR"
DRUSH="bash deploy/drush.sh"
export PHP
if [ "$FIRST" != 1 ]; then
  # backups before every update: database (last 10) and uploaded files without generated derivatives
  # (last 5); readable only by the account (the hosting is shared)
  umask 077
  mkdir -p ~/"$DIR"-backups
  chmod 700 ~/"$DIR"-backups
  STAMP=$(date +%Y%m%d-%H%M%S)
  $DRUSH sql:dump --gzip --result-file="$HOME/$DIR-backups/db-$STAMP-$REV.sql"
  if [ -d web/sites/default/files ]; then
    tar -czf ~/"$DIR"-backups/files-"$STAMP"-"$REV".tar.gz -C web/sites/default \
      --exclude=files/styles --exclude=files/css --exclude=files/js --exclude=files/php files
  fi
  ls -1t ~/"$DIR"-backups/db-*.sql.gz | tail -n +11 | xargs -r rm --
  ls -1t ~/"$DIR"-backups/files-*.tar.gz 2>/dev/null | tail -n +6 | xargs -r rm --
fi
# unfinished until the last step of the deployment removes it: the next deployment then expects
# the configuration changes of this commit (deploy.sh, the check of the target). A repeated first
# deployment keeps the record of the unfinished one: the record in the database must name it, and
# the server moves both records to this commit together, after the upload (below).
if [ "$FIRST" != 1 ] || [ "$UNFINISHED" = - ]; then
  echo "$REV_FULL" > DEPLOYING_REVISION
fi
if [ "$FIRST" != 1 ]; then
  $DRUSH state:set system.maintenance_mode 1 --input-format=integer
  $DRUSH cache:rebuild
fi
PRE
fi

echo "== upload (commit $REV)"
rsync "${RSYNC_OPTS[@]}" "$SRC/" "$TARGET/"
if [ -n "${DEPLOY_TARGET:-}" ]; then
  echo "uploaded into the local folder $DEPLOY_TARGET – server steps skipped"
  exit 0
fi

echo "== server"
ssh "$HOST" bash -s -- "$DIR" "$PHP" "$FIRST" "$REV" "$REV_FULL" "$UNFINISHED" "$SITE_UUID" "$HOST" <<'REMOTE'
set -eu -o pipefail
DIR=$1; PHP=$2; FIRST=$3; REV=$4; REV_FULL=$5; UNFINISHED=$6; SITE_UUID=$7; HOST=$8
cd ~/"$DIR"
# private temporary folder of the site (settings.local.php: file_temp_path), not the shared /tmp;
# PHP 8.5 first in PATH as `php` (the default php is 7.3) for Composer and Drush with its sub-processes
mkdir -p tmp/php-bin
chmod 700 tmp
ln -sfn "$(command -v "$PHP")" tmp/php-bin/php
export PATH="$PWD/tmp/php-bin:$PATH" PHP
# a record of the deployment (DEPLOYED_REVISION, DEPLOYING_REVISION), written whole – into the
# private tmp/, then renamed: a write that fails (e.g. the disk quota) leaves the previous record
# rather than an empty one
record() {
  printf '%s\n' "$2" >"tmp/$1"
  mv -f "tmp/$1" "$1"
}
# --first: what a failure leaves in the database, said when this script stops – install (drush
# site:install did not finish), mark (installed, the record of this first deployment not written),
# resumable (the database records this unfinished first deployment), resumable_this (the database
# records this commit already, the folder not yet); empty: nothing to add to the messages above
left=
said() {
  status=$?
  [ "$status" -ne 0 ] || return 0
  case "$left" in
    install)
      echo "drush site:install did not finish: the database may hold part of the site, so a repeated --first" >&2
      echo "stops at a database that has tables. Start again from an empty database (deploy/README.md, A failed" >&2
      echo "first deployment)." >&2
      ;;
    mark)
      echo "The site was installed, but the record that this first deployment installed it was not written" >&2
      echo "(drush state:set, see above): a repeated --first cannot tell this database from another site's and" >&2
      echo "stops before changing it. Start again from an empty database (deploy/README.md, A failed first" >&2
      echo "deployment)." >&2
      ;;
    resumable)
      echo "The database records this unfinished first deployment: once the cause is fixed, deploy/deploy.sh" >&2
      echo "--first --yes with this commit or a later one skips the install and runs the remaining steps." >&2
      ;;
    resumable_this)
      echo "The database records this commit ($REV) as the unfinished first deployment, the folder not yet: once the" >&2
      echo "cause is fixed, deploy/deploy.sh --first --yes with this commit skips the install and runs the remaining" >&2
      echo "steps (a later commit stops before it changes the database)." >&2
      ;;
  esac
}
trap said EXIT
test -f web/sites/default/settings.local.php || { echo "missing web/sites/default/settings.local.php (deploy/settings.local.php.example)" >&2; exit 1; }
composer install --no-dev --optimize-autoloader --no-interaction --no-progress
DRUSH="bash deploy/drush.sh"
# A first deployment records in the database that it installed it (the state value MARK: the full
# hash of the commit that DEPLOYING_REVISION records), until it finishes (removed at the end of every
# deployment): only such a site may --first finish instead of installing (deploy/README.md, A failed
# first deployment).
MARK=deploy.unfinished_first_deployment
if [ "$FIRST" = 1 ]; then
  # never install over a site: site:install drops every table of the database. The output of Drush
  # is read whole – in `| grep -q` Drush could end by SIGPIPE, and pipefail would hide the answer.
  install=1
  bootstrap=$($DRUSH status --field=bootstrap 2>/dev/null || true)
  case "$bootstrap" in
    *Successful*)
      # Drupal is installed: finished without installing only if the folder held an unfinished first
      # deployment of this repository (checked before the upload) and the site is the one it installed
      answer=
      if [ "$UNFINISHED" != - ] && [ ! -e DEPLOYED_REVISION ]; then
        uuid_php="echo 'site-uuid=' . \\Drupal::config('system.site')->get('uuid') . PHP_EOL;"
        mark_php="echo 'installed-by=' . \\Drupal::state()->get('$MARK', '') . PHP_EOL;"
        # a check that fails (or answers without both lines) says nothing about which site this is:
        # it stops with what Drush said, never with "not the site"
        if ! answer=$($DRUSH php:eval "$uuid_php $mark_php" 2>&1) ||
            [ -z "$(printf '%s\n' "$answer" | sed -n '/^site-uuid=./p')" ] ||
            [ -z "$(printf '%s\n' "$answer" | sed -n '/^installed-by=/p')" ]; then
          echo "Drupal is installed in this database, but the check of the site in it failed (drush php:eval):" >&2
          printf '%s\n' "$answer" | sed -e '/^$/d' -e 's/^/  /' >&2
          echo "Nothing was installed, and the database is unchanged. The failed check says nothing about which site" >&2
          echo "the database holds – do not drop any table: fix the cause (e.g. Drush or PHP on the server) and" >&2
          echo "repeat deploy/deploy.sh --first --yes (deploy/README.md, A failed first deployment)." >&2
          exit 1
        fi
      fi
      uuid=$(printf '%s\n' "$answer" | sed -n 's/^site-uuid=//p')
      installed_by=$(printf '%s\n' "$answer" | sed -n 's/^installed-by=//p')
      # the record of the folder, as the unfinished first deployment left it (unchanged before the upload)
      folder=$(cat DEPLOYING_REVISION 2>/dev/null || true)
      # The database must record the very commit that the folder records: a database that another
      # first deployment installed (e.g. a copy) does not pass. The one exception is this commit: an
      # attempt with it that stopped between moving the two records (below) left only the database
      # at it, and repeating the attempt finishes that.
      if [ "$UNFINISHED" != - ] && [ "$uuid" = "$SITE_UUID" ] && [ "$folder" = "$UNFINISHED" ] &&
          { [ "$installed_by" = "$UNFINISHED" ] || [ "$installed_by" = "$REV_FULL" ]; }; then
        echo "The database holds the site that the unfinished first deployment of ${UNFINISHED:0:12} installed"
        echo "(site UUID $uuid) – the install is skipped; backups, then the remaining steps."
        install=0
        left=resumable
        [ "$installed_by" = "$UNFINISHED" ] || left=resumable_this
        # the remaining steps change the installed site (drush deploy imports config/sync over any
        # change made in its administration): the same backups first as before every update
        (
          umask 077
          mkdir -p ~/"$DIR"-backups
          chmod 700 ~/"$DIR"-backups
          stamp=$(date +%Y%m%d-%H%M%S)
          $DRUSH sql:dump --gzip --result-file="$HOME/$DIR-backups/db-$stamp-$REV.sql"
          if [ -d web/sites/default/files ]; then
            tar -czf ~/"$DIR"-backups/files-"$stamp"-"$REV".tar.gz -C web/sites/default \
              --exclude=files/styles --exclude=files/css --exclude=files/js --exclude=files/php files
          fi
          ls -1t ~/"$DIR"-backups/db-*.sql.gz | tail -n +11 | xargs -r rm --
          { ls -1t ~/"$DIR"-backups/files-*.tar.gz 2>/dev/null || true; } | tail -n +6 | xargs -r rm --
        )
        # a later commit: both records move to it, the database first (see above)
        if [ "$installed_by" != "$REV_FULL" ]; then
          $DRUSH state:set "$MARK" "$REV_FULL" --input-format=string
          left=resumable_this
        fi
        if [ "$folder" != "$REV_FULL" ]; then
          record DEPLOYING_REVISION "$REV_FULL"
          left=resumable
        fi
      else
        echo "Drupal is already installed in this database – --first would wipe it; nothing was installed." >&2
        if [ "$UNFINISHED" = - ]; then
          echo "--first installs only into a database without tables: check which database" >&2
          echo "web/sites/default/settings.local.php points to (deploy/README.md, First deployment)." >&2
        else
          case "$installed_by" in *[!0123456789abcdef]*) installed_by='(not a commit hash)' ;; esac
          echo "It is not the site that the unfinished first deployment of ${UNFINISHED:0:12} installed:" >&2
          echo "  site UUID ${uuid:-unknown} (config/sync/system.site.yml: $SITE_UUID)" >&2
          echo "  installed by the first deployment of: ${installed_by:-no record}" >&2
          echo "  the unfinished first deployment that the folder records: ${folder:-none}" >&2
          echo "Check which database web/sites/default/settings.local.php points to (deploy/README.md, A failed" >&2
          echo "first deployment)." >&2
        fi
        exit 1
      fi
      ;;
  esac
  if [ "$install" = 1 ]; then
    if ! tables=$($DRUSH sql:query 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()'); then
      echo "The database could not be checked (drush sql:query failed) – nothing was installed." >&2
      exit 1
    fi
    tables=$(printf '%s' "$tables" | tr -d '[:space:]')
    if [ "$tables" != 0 ]; then
      echo "The database is not empty (tables: ${tables:-unknown}) – --first installs only into a database" >&2
      echo "without tables; nothing was installed (deploy/README.md, First deployment; after a failed first" >&2
      echo "deployment: A failed first deployment)." >&2
      exit 1
    fi
    # the folder records this commit before the install: the record in the database (below) names it
    record DEPLOYING_REVISION "$REV_FULL"
    # Drush generates a random admin password; it is filtered out of the output and never passed on
    # the command line (visible in the process list of the shared host). The owner sets his own
    # afterwards with deploy/set-password.sh (deploy/README.md).
    left=install
    $DRUSH site:install --existing-config --yes --account-name=admin 2>&1 | sed -e '/User password/d' -e '/Installation complete/d'
    left=mark
    $DRUSH state:set "$MARK" "$REV_FULL" --input-format=string
    left=resumable
  fi
fi
# updatedb, config:import, cache:rebuild, deploy hooks (the first deploy creates the initial content)
$DRUSH deploy --yes
# interface translations: Drupal core, modules and themes, and the site's own texts
$DRUSH locale:check
$DRUSH locale:update
$DRUSH state:set system.maintenance_mode 0 --input-format=integer
$DRUSH cache:rebuild
# not writable (Drupal status report); read permissions stay as the owner set them (e.g. 440).
# The next upload restores the write permission of the folder (rsync -a takes it from git).
chmod a-w web/sites/default/settings.php web/sites/default/settings.local.php web/sites/default
# the full commit: the next deployment checks that it belongs to the history of the repository.
# Written whole: a write that fails leaves no DEPLOYED_REVISION rather than an empty one, so the
# deployment stays unfinished and can be repeated.
record DEPLOYED_REVISION "$REV_FULL"
left=
rm -f DEPLOYING_REVISION
echo "deployed $REV"
# The record of an unfinished first deployment goes only now that DEPLOYED_REVISION says that the
# site is deployed: removed before it, a failure in between would leave a deployed site that
# neither --first nor a deployment without it accepts. Every deployment removes it, so a leftover
# one never stays (Drush deletes a missing value without an error); a failure is only a warning –
# the site is deployed, and --first never takes a folder with DEPLOYED_REVISION.
if ! $DRUSH state:delete "$MARK"; then
  echo "WARNING: the site is deployed ($REV), but the record of an unfinished first deployment could not be" >&2
  echo "removed from its database (drush state:delete failed, see above). The next deployment removes it;" >&2
  echo "to remove it now: ssh $HOST bash $DIR/deploy/drush.sh state:delete $MARK" >&2
fi
# locale:update writes a translation of a string that is also configuration (e.g. the label of a
# view) into the active configuration: the next deployment would stop on that difference. Only a
# warning – the site is deployed.
if drift=$($DRUSH config:status --format=list 2>/dev/null); then
  drift=$(printf '%s\n' "$drift" | sed -e '/^$/d')
  if [ -n "$drift" ]; then
    echo "WARNING: the interface translations (drush locale:update) changed the configuration on the server:" >&2
    printf '%s\n' "$drift" | sed 's/^/  /' >&2
    echo "The next deployment stops on these differences unless its commit contains them: run docker/bin/site-install" >&2
    echo "locally (it imports the same translations), export the configuration, commit it and deploy that commit" >&2
    echo "- configuration that already equals the deployed commit passes the check. Do not undo it on the server" >&2
    echo "(deploy/README.md, Interface translations)." >&2
  fi
else
  echo "WARNING: the configuration could not be compared with config/sync after the interface translations" >&2
  echo "(drush config:status failed); the next deployment compares it before it uploads anything." >&2
fi
REMOTE
STAGE=
