#!/bin/bash
# Tests of deploy/deploy.sh against a simulated hosting – never a real server.
#
#   deploy/tests/run.sh
#
# The tests run in a throwaway container without network (--network none), so
# neither ssh nor rsync can reach any server: "ssh" is a stub that runs the
# remote commands in a local folder (the server's home), "composer" and Drush
# are stubs that record what they were asked to do and simulate the site: its
# database tables, the active configuration (imported from config/sync by
# site:install and drush deploy, compared by config:status) and failures. The
# project under test is a small git repository built from the deploy/ folder
# of this project. VERBOSE=1 shows the output of deploy.sh for every test.
# Exit code 0 = all tests passed.

# The checks are expressions in single quotes, evaluated later (eval).
# shellcheck disable=SC2016,SC2034

set -u

if [ "${1:-}" != --inside ]; then
	deploy_dir=$(cd "$(dirname "$0")/.." && pwd)
	image=adam-web-deploy-test:dev
	docker build --quiet --tag "$image" "$deploy_dir/tests" >/dev/null || exit 2
	exec docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp/home \
		-e VERBOSE="${VERBOSE:-}" -v "$deploy_dir:/deploy:ro" "$image" bash /deploy/tests/run.sh --inside
fi

# The deploy/ folder under test (in the container: mounted at /deploy).
source=${DEPLOY_TEST_SOURCE:-/deploy}

work=$(mktemp -d)
mkdir -p "$HOME"
export SERVER_HOME="$work/server" STUBS="$work/stubs" PROJECT="$work/project"
mkdir -p "$SERVER_HOME" "$STUBS/local" "$STUBS/server" "$STUBS/openrsync"
# the constants of deploy.sh (single-quoted)
constant() { sed -n "s/^$1='\\(.*\\)'\$/\\1/p" "$source/deploy.sh" | head -n 1; }
HOST=$(constant HOST)
DIR=$(constant DIR)
PHP=$(constant PHP)
if [ -z "$HOST" ] || [ -z "$DIR" ] || [ -z "$PHP" ]; then
	echo "HOST, DIR or PHP not found in deploy.sh" >&2
	exit 2
fi
UUID=11111111-2222-4333-8444-555555555555

# --- stubs -------------------------------------------------------------------

# ssh [-l user] <host> <command ...>: runs the command in the server's home folder and
# records the host (user@host: rsync passes the user of user@host as -l user).
cat >"$STUBS/local/ssh" <<'STUB'
#!/bin/bash
user=
if [ "$1" = -l ]; then
	user=$2
	shift 2
fi
case "$1" in -*) echo "ssh stub: unexpected option $1" >&2; exit 255 ;; esac
host=${user:+$user@}$1
shift
echo "$host" >>"$SERVER_HOME/.ssh-hosts"
cd "$SERVER_HOME" || exit 255
HOME="$SERVER_HOME" PATH="$STUBS/server:$PATH" exec bash -c "$*"
STUB

# The rsync of macOS (openrsync): only its version is asked for.
cat >"$STUBS/openrsync/rsync" <<'STUB'
#!/bin/bash
if [ "${1:-}" = --version ]; then
	echo "openrsync: protocol version 29"
	echo "rsync version 2.6.9 compatible"
	exit 0
fi
echo "openrsync stub: transfers are not simulated" >&2
exit 1
STUB

# PHP of the hosting: only its path is used (deploy/drush.sh, deploy.sh).
printf '#!/bin/sh\necho "PHP stub" >&2\nexit 1\n' >"$STUBS/server/$PHP"

# composer install: puts the Drush stub into vendor/bin.
cat >"$STUBS/server/composer" <<'STUB'
#!/bin/bash
mkdir -p vendor/bin
cp "$STUBS/drush" vendor/bin/drush
chmod +x vendor/bin/drush
mkdir -p "$HOME/.state-$(basename "$PWD")"
echo "composer $*" >>"$HOME/.state-$(basename "$PWD")/log"
STUB

# Drush: state of the simulated site in ~/.state-<folder>/: installed (Drupal
# bootstraps), uuid, active/ (the active configuration), tables (number of
# tables of the database, if set; else 0, or 87 when installed), maintenance,
# state-<key> (other state values), log; fail-<command> (":" as "-", e.g.
# fail-deploy, fail-locale-update), fail-sql and long-status simulate failures
# and a long answer; locale-changes-config makes locale:update change the
# active configuration (a translation of configuration); fail-compare makes the comparison of
# the configuration with the deployed commit fail; lock-after-<command>
# (e.g. lock-after-cache-rebuild) makes the site folder read-only after the
# command (no file can be created there any more, e.g. the disk quota).
cat >"$STUBS/drush" <<'STUB'
#!/bin/bash
state="$HOME/.state-$(basename "$PWD")"
mkdir -p "$state"
echo "drush $*" >>"$state/log"
[ ! -f "$state/fail-$(printf '%s' "$1" | tr : -)" ] || { echo "simulated failure of drush $1" >&2; exit 1; }
NL='
'
# the items in which the active configuration differs from the configuration in the folder $1:
# "name", or "name collection" for a language override (language/cs/x.yml: "x language.cs")
items() {
	{ (cd "$1" && find . -name '*.yml'); (cd "$state/active" 2>/dev/null && find . -name '*.yml'); } |
		sed 's#^\./##' | LC_ALL=C sort -u |
		while IFS= read -r path; do
			! cmp -s "$1/$path" "$state/active/$path" || continue
			case "$path" in
				*/*) echo "$(basename "$path" .yml) $(dirname "$path" | tr / .)" ;;
				*) echo "${path%.yml}" ;;
			esac
		done
}
# the configuration names that differ between config/sync and the active configuration (drush
# config:status lists a language override by the name of its configuration)
drift() { items config/sync | cut -d ' ' -f 1 | LC_ALL=C sort -u; }
import() {
	rm -rf "$state/active"
	cp -R config/sync "$state/active"
}
case "$1" in
	status)
		if [ -f "$state/installed" ]; then
			echo Successful
			# more than a pipe holds: a reader that stops at the first line ends Drush by SIGPIPE
			[ ! -f "$state/long-status" ] || exec seq 1 100000
		fi
		;;
	site:install)
		rm -f "$state"/state-*
		import
		sed -n 's/^uuid: *//p' config/sync/system.site.yml >"$state/uuid"
		touch "$state/installed"
		mkdir -p web/sites/default/files/styles
		echo upload >web/sites/default/files/photo.jpg
		echo "User password: secret-for-the-test"
		;;
	php:eval)
		case "$2" in
			# deploy.sh: the active configuration compared with config/sync and with the commit
			*DEPLOY_COMMIT_CONFIG*)
				[ ! -f "$state/fail-compare" ] || { echo "simulated failure of the comparison" >&2; exit 1; }
				[ -f "${DEPLOY_COMMIT_CONFIG:-}/system.site.yml" ] || { echo "no configuration of the commit" >&2; exit 1; }
				echo "$DEPLOY_COMMIT_CONFIG" >"$state/compared-with"
				commit=$(items "$DEPLOY_COMMIT_CONFIG")
				items config/sync | while IFS= read -r item; do
					case "$NL$commit$NL" in
						*"$NL$item$NL"*) echo "differs=$item" ;;
						*) echo "equals=$item" ;;
					esac
				done
				echo compared=done
				;;
			*)
				if [ -f "$state/installed" ]; then
					case "$2" in *system.site*) echo "site-uuid=$(cat "$state/uuid")" ;; esac
					case "$2" in *deploy.unfinished_first_deployment*) echo "installed-by=$(cat "$state/state-deploy.unfinished_first_deployment" 2>/dev/null)" ;; esac
				fi
				;;
		esac
		;;
	config:status)
		[ -f "$state/installed" ] || { echo "simulated: Drupal is not installed" >&2; exit 1; }
		drift
		;;
	sql:query)
		[ ! -f "$state/fail-sql" ] || { echo "simulated failure of sql:query" >&2; exit 1; }
		if [ -f "$state/tables" ]; then cat "$state/tables"; elif [ -f "$state/installed" ]; then echo 87; else echo 0; fi
		;;
	sql:dump) for arg in "$@"; do case "$arg" in --result-file=*) echo dump | gzip >"${arg#--result-file=}.gz" ;; esac; done ;;
	state:set) if [ "$2" = system.maintenance_mode ]; then echo "$3" >"$state/maintenance"; else echo "$3" >"$state/state-$2"; fi ;;
	state:delete) rm -f "$state/state-$2" ;;
	# updatedb runs before config:import: a failure (fail-deploy) leaves the active configuration as it was
	deploy) import ;;
	locale:update) [ ! -f "$state/locale-changes-config" ] || printf 'name: Translated\n' >>"$state/active/system.site.yml" ;;
esac
[ ! -f "$state/lock-after-$(printf '%s' "$1" | tr : -)" ] || chmod a-w "$PWD"
exit 0
STUB
chmod +x "$STUBS/local/ssh" "$STUBS/openrsync/rsync" "$STUBS/server/"* "$STUBS/drush"
export PATH="$STUBS/local:$PATH"
if [ "$(command -v ssh)" != "$STUBS/local/ssh" ]; then
	echo "The ssh stub is not first in PATH - stopped." >&2
	exit 2
fi
export RSYNC_RSH="$STUBS/local/ssh"

# --- the project under test --------------------------------------------------

mkdir -p "$PROJECT/config/sync" "$PROJECT/web/sites/default" "$PROJECT/web/modules/custom/site/content"
cp -R "$source" "$PROJECT/deploy"
rm -rf "$PROJECT/deploy/tests"
cd "$PROJECT" || exit 2
printf '{}\n' >composer.json
printf '{}\n' >composer.lock
printf 'module: {}\n' >config/sync/core.extension.yml
printf "uuid: %s\nname: Test\n" "$UUID" >config/sync/system.site.yml
printf 'country: {}\n' >config/sync/system.date.yml
printf '<?php\n' >web/sites/default/settings.php
printf '<?php\n' >web/index.php
printf '{"title": "Home"}\n' >web/modules/custom/site/content/en.json
# not the ignore rules of a real project: files that exist only on the server
# must survive without them (rsync-protect.txt)
printf '/vendor/\n/web/sites/*/files/\n/web/sites/*/settings.local.php\n/DEPLOYED_REVISION\n/tmp/\n' >.gitignore
git init --quiet --initial-branch=main
git config user.name Test
git config user.email test@example.com
git config commit.gpgsign false
commit() {
	git add --all
	git commit --quiet --message "$1"
	git update-ref refs/remotes/origin/main HEAD
}
commit "initial"

# --- helpers -------------------------------------------------------------------

failures=0
tests=0
output=
run_deploy() {
	output=$(deploy/deploy.sh "$@" 2>&1)
	status=$?
}
check() {
	tests=$((tests + 1))
	if eval "$2"; then
		echo "PASS  $1"
		[ -z "${VERBOSE:-}" ] || printf '%s\n' "$output" | sed 's/^/      | /'
	else
		echo "FAIL  $1"
		printf '%s\n' "$output" | sed 's/^/      | /'
		failures=$((failures + 1))
	fi
}
says() { printf '%s' "$output" | grep -q -e "$1"; }
site="$SERVER_HOME/$DIR"
state="$SERVER_HOME/.state-$DIR"
deployed() { cat "$site/DEPLOYED_REVISION" 2>/dev/null; }
deploying() { cat "$site/DEPLOYING_REVISION" 2>/dev/null; }
maintenance_calls() { grep -c 'state:set system.maintenance_mode 1' "$state/log" 2>/dev/null; }
installs() { if [ -f "$state/log" ]; then grep -c '^drush site:install' "$state/log"; else echo 0; fi; }
drush_deploys() { if [ -f "$state/log" ]; then grep -c '^drush deploy' "$state/log"; else echo 0; fi; }
# the record of the first deployment that installed the database, until it finishes
mark() { cat "$state/state-deploy.unfinished_first_deployment" 2>/dev/null; }
# backups on the server: backups db|files (their number)
backups() { find "$SERVER_HOME/$DIR-backups" -name "$1-*" 2>/dev/null | wc -l | tr -d ' '; }
# the line of the log with the last call of a Drush command (empty: never called)
last_call() { if [ -f "$state/log" ]; then grep -n "^drush $1" "$state/log" | tail -n 1 | cut -d: -f1; fi; }
ssh_calls() { if [ -f "$SERVER_HOME/.ssh-hosts" ]; then wc -l <"$SERVER_HOME/.ssh-hosts" | tr -d ' '; else echo 0; fi; }
# removes the folder on the server and the simulated site (a deployment leaves
# web/sites/default read-only)
wipe() {
	chmod -R u+w "$site" 2>/dev/null
	rm -rf "$site" "$state"
}
# a new folder, prepared as deploy/README.md describes: only the hosting settings
settings_only() {
	wipe
	mkdir -p "$site/web/sites/default" "$state"
	printf '<?php\n' >"$site/web/sites/default/settings.local.php"
}
# a website deployed by other means (e.g. the one this site replaces): no
# DEPLOYED_REVISION, no deploy/ folder, its own Drush, a database with tables
foreign_site() {
	settings_only
	mkdir -p "$site/vendor/bin"
	printf 'old site\n' >"$site/web/index.php"
	printf '#!/bin/sh\nexit 1\n' >"$site/vendor/bin/drush"
	chmod +x "$site/vendor/bin/drush"
	echo 42 >"$state/tables"
}
untouched() {
	[ "$(cat "$site/web/index.php")" = "old site" ] && [ -x "$site/vendor/bin/drush" ] && [ ! -e "$site/composer.json" ] &&
		! grep -q -E '^(composer|drush)' "$state/log" 2>/dev/null
}

# --- the first deployment ------------------------------------------------------

foreign_site
run_deploy --first
check "another website in the folder: the first deployment, dry run, stops" \
	'[ "$status" -ne 0 ] && says "it is not empty" && says "vendor"'
run_deploy --first --yes
check "another website in the folder: the first deployment stops before the upload, nothing changed" \
	'[ "$status" -ne 0 ] && untouched && [ ! -e "$site/DEPLOYING_REVISION" ]'
foreign_site
echo 0123456789abcdef0123456789abcdef01234567 >"$site/DEPLOYING_REVISION"
run_deploy --first --yes
check "an unfinished deployment of another repository in the folder: the first deployment stops" \
	'[ "$status" -ne 0 ] && says "it is not empty" && untouched'
# a name that git resolves in this repository too, unlike the full hash that deploy.sh writes
foreign_site
echo main >"$site/DEPLOYING_REVISION"
run_deploy --first --yes
check "an unfinished deployment recorded as a branch name, not a full hash: the first deployment stops" \
	'[ "$status" -ne 0 ] && says "it is not empty" && untouched'
wipe

run_deploy --first
check "first deployment, dry run: nothing changes on the server" \
	'[ "$status" -eq 0 ] && [ ! -e "$site" ] && says "DRY RUN"'

settings_only
mkdir -p "$site/tmp/php-bin"
run_deploy --first
check "a folder with only the hosting settings and tmp/: the first deployment may run" \
	'[ "$status" -eq 0 ] && says "DRY RUN" && [ ! -e "$site/composer.json" ]'

# The hosting settings point to a database that has tables (e.g. that of the
# website this one replaces); Drupal does not bootstrap with the new code.
echo 42 >"$state/tables"
run_deploy --first --yes
check "a database with tables: the first deployment stops before the install" \
	'[ "$status" -ne 0 ] && says "database is not empty" && [ "$(installs)" = 0 ] && [ ! -e "$site/DEPLOYED_REVISION" ]'
check "a stopped first deployment is recorded and says how to repeat it" \
	'[ "$(deploying)" = "$(git rev-parse HEAD)" ] && says "did not finish" && says "--first --yes"'
check "a first deployment stopped by a database with tables never claims that a repeat skips the install" \
	'! says "skips"'
run_deploy --yes
check "an unfinished first deployment: a deployment without --first stops and asks for --first" \
	'[ "$status" -ne 0 ] && says "repeat it with --first"'

settings_only
touch "$state/fail-sql"
run_deploy --first --yes
check "the database cannot be checked: the first deployment stops before the install" \
	'[ "$status" -ne 0 ] && says "could not be checked" && [ "$(installs)" = 0 ]'

# Drupal bootstraps with the database (no table count, to test the status check
# alone); the long answer of drush status must not hide it (SIGPIPE).
settings_only
touch "$state/installed" "$state/long-status"
echo 0 >"$state/tables"
run_deploy --first --yes
check "an installed database, long answer of drush status: the first deployment stops before the install" \
	'[ "$status" -ne 0 ] && says "already installed" && [ "$(installs)" = 0 ]'

# What the stopped attempt above uploaded, with an empty database: an unfinished
# first deployment of this repository is repeated.
rm -f "$state/installed" "$state/long-status" "$state/tables" "$site/DEPLOYED_REVISION"
before=$(installs)
run_deploy --first --yes
check "first deployment (repeating an unfinished one) installs the site and records the revision" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ "$(installs)" = $((before + 1)) ] && grep -q "^drush deploy" "$state/log" && [ "$(cat "$state/maintenance")" = 0 ] && grep -q "^drush state:set deploy.unfinished_first_deployment" "$state/log" && [ -z "$(mark)" ]'
check "the generated admin password is not printed" '! says secret-for-the-test'
check "ssh goes only to the alias of the hosting" '[ "$(sort -u "$SERVER_HOME/.ssh-hosts")" = "$HOST" ]'

# --- a first deployment that fails after the install --------------------------

# The install succeeds, drush deploy fails: Drupal bootstraps, DEPLOYED_REVISION
# is missing, the database records the first deployment that installed it.
settings_only
touch "$state/fail-deploy"
run_deploy --first --yes
rm -f "$state/fail-deploy"
check "a first deployment that fails after the install: unfinished, recorded in the folder and the database" \
	'[ "$status" -ne 0 ] && [ "$(installs)" = 1 ] && [ "$(deploying)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYED_REVISION" ] && [ "$(mark)" = "$(git rev-parse HEAD)" ] && says "The database records this unfinished first deployment" && says "skips the install" && says "A failed first deployment"'
run_deploy --yes
check "after a first deployment that failed after the install, a deployment without --first asks for --first" \
	'[ "$status" -ne 0 ] && says "repeat it with --first" && [ ! -e "$site/DEPLOYED_REVISION" ]'

deploys=$(drush_deploys)
good_uuid=$(cat "$state/uuid")
echo 99999999-8888-4777-8666-555555555555 >"$state/uuid"
run_deploy --first --yes
check "after a failed first deployment, a database of another site (other UUID): --first stops, nothing installed or deployed" \
	'[ "$status" -ne 0 ] && says "already installed" && says "99999999-8888" && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = "$deploys" ] && [ ! -e "$site/DEPLOYED_REVISION" ]'
echo "$good_uuid" >"$state/uuid"

# The site UUID matches, but no first deployment recorded that it installed the
# database (e.g. a copy of the database of this site).
installed_by=$(mark)
rm -f "$state/state-deploy.unfinished_first_deployment"
run_deploy --first --yes
check "after a failed first deployment, this site's database that it did not install: --first stops, nothing installed or deployed" \
	'[ "$status" -ne 0 ] && says "already installed" && says "no record" && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = "$deploys" ]'
echo "$installed_by" >"$state/state-deploy.unfinished_first_deployment"

# The check of the installed site fails (Drush or PHP on the server): that says
# nothing about which site it is – no "not the site", no advice to drop tables.
touch "$state/fail-php-eval"
run_deploy --first --yes
rm -f "$state/fail-php-eval"
check "after a failed first deployment, the check of the installed site fails: --first stops with what Drush said, nothing changed" \
	'[ "$status" -ne 0 ] && says "the check of the site in it failed" && says "simulated failure of drush php:eval" && says "do not drop any table" && ! says "It is not the site" && ! says "no record" && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = "$deploys" ] && [ "$(mark)" = "$installed_by" ]'

# A commit that does not contain the unfinished first deployment (main moved back).
initial=$(git rev-parse HEAD)
printf 'side\n' >web/side.txt
commit "side"
side=$(git rev-parse HEAD)
git checkout --quiet -B main "$initial"
git update-ref refs/remotes/origin/main HEAD
echo "$side" >"$site/DEPLOYING_REVISION"
calls=$(ssh_calls)
run_deploy --first --yes
check "after a failed first deployment, a commit that does not contain it: --first stops before the upload" \
	'[ "$status" -ne 0 ] && says "does not contain it" && [ "$(ssh_calls)" = $((calls + 1)) ] && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = "$deploys" ]'
echo "$initial" >"$site/DEPLOYING_REVISION"

run_deploy --first
check "after a failed first deployment, the dry run says that the install is skipped if it installed the site" \
	'[ "$status" -eq 0 ] && says "DRY RUN" && says "install skipped if the unfinished first deployment installed the site"'
dumps=$(backups db)
tars=$(backups files)
run_deploy --first --yes
check "--first repeated after a failure behind the install: install skipped, the remaining steps run, revision recorded" \
	'[ "$status" -eq 0 ] && says "the install is skipped" && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = $((deploys + 1)) ] && grep -q "^drush locale:update" "$state/log" && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ -z "$(mark)" ] && [ "$(cat "$state/maintenance")" = 0 ] && diff -r config/sync "$state/active" >/dev/null'
check "--first that finishes an installed site backs up its database and files before drush deploy" \
	'[ "$(backups db)" = $((dumps + 1)) ] && [ "$(backups files)" = $((tars + 1)) ] && [ -n "$(last_call sql:dump)" ] && [ "$(last_call sql:dump)" -lt "$(last_call deploy)" ]'

# The install and drush deploy succeed, the interface translations fail; the
# fix is a later commit with a configuration change.
settings_only
touch "$state/fail-locale-update"
run_deploy --first --yes
rm -f "$state/fail-locale-update"
check "a first deployment that fails in the interface translations: unfinished, recorded in the database" \
	'[ "$status" -ne 0 ] && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = 1 ] && [ -n "$(mark)" ] && [ ! -e "$site/DEPLOYED_REVISION" ]'
unfinished=$(git rev-parse HEAD)
printf 'default: site_theme\n' >config/sync/system.theme.yml
commit "theme"
later=$(git rev-parse HEAD)

# The repeat with the later commit stops before it reaches the installed site
# (Drush status fails, so the database with tables stops it): the folder still
# records the unfinished first deployment, as the database does.
touch "$state/fail-status"
run_deploy --first --yes
rm -f "$state/fail-status"
check "a repeated first deployment that stops before the install or the finish keeps the record of the folder" \
	'[ "$status" -ne 0 ] && says "database is not empty" && [ "$(deploying)" = "$unfinished" ] && [ "$(mark)" = "$unfinished" ] && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = 1 ]'

# The repeat with the later commit stops between moving the two records: the
# database records the later commit, the folder (which takes no new file) still
# the earlier one. The message says to repeat it with this commit.
touch "$state/lock-after-state-set"
run_deploy --first --yes
rm -f "$state/lock-after-state-set"
chmod u+w "$site"
check "a repeat stopped between moving the two records says to repeat it with this commit" \
	'[ "$status" -ne 0 ] && [ "$(mark)" = "$later" ] && [ "$(deploying)" = "$unfinished" ] && says "with this commit skips the install" && [ "$(drush_deploys)" = 1 ]'

# The repeat with the later commit fails in drush deploy: both records name the
# later commit, so the next repeat finishes it.
touch "$state/fail-deploy"
run_deploy --first --yes
rm -f "$state/fail-deploy"
check "a repeated first deployment with a later commit that fails: the folder and the database both record that commit" \
	'[ "$status" -ne 0 ] && [ "$(installs)" = 1 ] && [ "$(deploying)" = "$later" ] && [ "$(mark)" = "$later" ] && [ ! -e "$site/DEPLOYED_REVISION" ]'

# The database records another commit than the folder (e.g. a copy of another
# folder's database, or a record left behind): not the site that this unfinished
# first deployment installed.
echo "$unfinished" >"$state/state-deploy.unfinished_first_deployment"
deploys=$(drush_deploys)
run_deploy --first --yes
check "--first with a database that records another commit than the folder: stops, nothing installed or deployed" \
	'[ "$status" -ne 0 ] && says "It is not the site" && says "installed by the first deployment of: $unfinished" && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = "$deploys" ] && [ ! -e "$site/DEPLOYED_REVISION" ]'
echo "$later" >"$state/state-deploy.unfinished_first_deployment"

# An attempt with the later commit stopped between moving the two records: the
# database records the later commit already, the folder still the earlier one.
echo "$unfinished" >"$site/DEPLOYING_REVISION"
run_deploy --first --yes
check "an attempt stopped between moving the two records: repeating it with its commit finishes it" \
	'[ "$status" -eq 0 ] && says "the install is skipped" && [ "$(deployed)" = "$later" ]'
check "--first repeated with a later commit: install skipped, its configuration imported, revision recorded" \
	'[ "$status" -eq 0 ] && [ "$(installs)" = 1 ] && [ "$(drush_deploys)" = 3 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ -z "$(mark)" ] && diff -r config/sync "$state/active" >/dev/null'

# The last step fails: DEPLOYED_REVISION cannot be written (the folder takes no
# new file). The database must still record the first deployment, or neither
# --first nor a deployment without it would finish the site.
settings_only
touch "$state/lock-after-cache-rebuild"
run_deploy --first --yes
rm -f "$state/lock-after-cache-rebuild"
chmod u+w "$site"
check "a first deployment that cannot write DEPLOYED_REVISION: unfinished, still recorded in the folder and the database" \
	'[ "$status" -ne 0 ] && [ "$(installs)" = 1 ] && [ ! -e "$site/DEPLOYED_REVISION" ] && [ "$(deploying)" = "$(git rev-parse HEAD)" ] && [ "$(mark)" = "$(git rev-parse HEAD)" ]'
run_deploy --first --yes
check "--first finishes a first deployment that could not write DEPLOYED_REVISION" \
	'[ "$status" -eq 0 ] && [ "$(installs)" = 1 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ -z "$(mark)" ]'

# The install succeeds, but its record cannot be written: a repeat cannot tell
# the database from another site's, so the message must not promise one.
settings_only
touch "$state/fail-state-set"
run_deploy --first --yes
rm -f "$state/fail-state-set"
check "the record cannot be written after the install: the message says so and to start from an empty database" \
	'[ "$status" -ne 0 ] && [ "$(installs)" = 1 ] && [ -z "$(mark)" ] && says "the record that this first deployment installed it was not written" && says "Start again from an empty database" && ! says "skips"'
settings_only
touch "$state/fail-site-install"
run_deploy --first --yes
rm -f "$state/fail-site-install"
check "drush site:install fails: the message says that the database may hold part of the site" \
	'[ "$status" -ne 0 ] && [ -z "$(mark)" ] && says "drush site:install did not finish" && says "Start again from an empty database" && ! says "skips"'

# The record cannot be removed at the end (Drush fails there): the site is
# deployed all the same, and the next deployment removes the record.
settings_only
touch "$state/fail-state-delete"
run_deploy --first --yes
rm -f "$state/fail-state-delete"
check "the record of the first deployment cannot be removed at its end: deployed, a warning says how to remove it" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ -n "$(mark)" ] && says "WARNING: the site is deployed" && says "state:delete deploy.unfinished_first_deployment"'
run_deploy --yes
check "the next deployment removes a leftover record of the first deployment" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ -z "$(mark)" ]'
touch "$state/fail-state-delete"
run_deploy --yes
rm -f "$state/fail-state-delete"
check "a deployment that cannot remove the record (Drush fails at the end) is deployed, with a warning" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && [ "$(cat "$state/maintenance")" = 0 ] && says "WARNING: the site is deployed"'

# A new folder, but the database of an unfinished first deployment of this site
# (e.g. a copy): --first stops, the folder holds no unfinished first deployment.
settings_only
touch "$state/installed"
echo "$UUID" >"$state/uuid"
git rev-parse HEAD >"$state/state-deploy.unfinished_first_deployment"
run_deploy --first --yes
check "a new folder with the database of an unfinished first deployment of this site: --first stops, nothing installed or deployed" \
	'[ "$status" -ne 0 ] && says "already installed" && [ "$(installs)" = 0 ] && [ "$(drush_deploys)" = 0 ]'

# the site as the first deployment leaves it, for the tests below
settings_only
run_deploy --first --yes
check "first deployment into a new folder: installed and recorded" \
	'[ "$status" -eq 0 ] && [ "$(installs)" = 1 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ -z "$(mark)" ]'

before=$(installs)
run_deploy --first --yes
check "--first on an installed site stops before the upload" \
	'[ "$status" -ne 0 ] && says "already holds an installed site" && [ "$(installs)" = "$before" ]'

# --- next deployments ----------------------------------------------------------

printf '<?php\n// changed\n' >web/sites/default/settings.php
printf '{"title": "%s: title]"}\n' '[DOPLNIT' >web/modules/custom/site/content/en.json
commit "second"
run_deploy
check "dry run of the next deployment changes nothing and warns about placeholders" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" != "$(git rev-parse HEAD)" ] && says "WARNING: 1 placeholder"'

# Files that exist only on the server (Composer scaffold, private files). The
# .gitignore of this project does not list them, as if rsync ignored the filter
# rule (openrsync); a protected file that a commit contains is still uploaded.
server_only='web/autoload.php web/.htaccess web/sites/default/default.settings.php private/key.txt'
mkdir -p "$site/private"
chmod u+w "$site/web/sites/default"
for file in $server_only web/robots.txt; do
	printf 'only on the server\n' >"$site/$file"
done
chmod a-w "$site/web/sites/default"
printf 'stale\n' >"$site/web/stale.txt"
printf 'User-agent: *\n' >web/robots.txt
commit "robots.txt"
run_deploy --yes
check "next deployment: backups, maintenance mode, upload, revision" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && ls "$SERVER_HOME/$DIR-backups/"db-*.sql.gz >/dev/null 2>&1 && ls "$SERVER_HOME/$DIR-backups/"files-*.tar.gz >/dev/null 2>&1 && grep -q changed "$site/web/sites/default/settings.php" && [ "$(cat "$state/maintenance")" = 0 ]'
check "the placeholder warning does not stop the deployment" 'says "WARNING: 1 placeholder"'
survived() {
	for file in $server_only; do
		[ -f "$site/$file" ] || return 1
	done
}
check "files that exist only on the server survive without the .gitignore filter" \
	'survived && [ ! -e "$site/web/stale.txt" ]'
check "a protected file that the commit contains is uploaded" '[ "$(cat "$site/web/robots.txt")" = "User-agent: *" ]'

printf 'third\n' >web/third.txt
commit "third"
before=$(maintenance_calls)

printf 'changed: by an administrator\n' >>"$state/active/system.site.yml"
run_deploy --yes
check "configuration changed on the server: stop before the upload" \
	'[ "$status" -ne 0 ] && [ ! -e "$site/web/third.txt" ] && [ "$(maintenance_calls)" = "$before" ] && says "differs from the deployed config/sync" && says "^system.site$"'
cp config/sync/system.site.yml "$state/active/system.site.yml"

good_uuid=$(cat "$state/uuid")
echo 99999999-8888-4777-8666-555555555555 >"$state/uuid"
run_deploy --yes
check "another site (other site UUID): stop before the upload" \
	'[ "$status" -ne 0 ] && [ ! -e "$site/web/third.txt" ] && [ "$(maintenance_calls)" = "$before" ] && says "site UUID"'
run_deploy
check "another site: the dry run stops too" '[ "$status" -ne 0 ] && says "site UUID"'
echo "$good_uuid" >"$state/uuid"

good_revision=$(deployed)
echo 0123456789abcdef0123456789abcdef01234567 >"$site/DEPLOYED_REVISION"
run_deploy --yes
check "a site deployed from another repository (same UUID): stop before the upload" \
	'[ "$status" -ne 0 ] && [ ! -e "$site/web/third.txt" ] && [ "$(maintenance_calls)" = "$before" ] && says "not in this repository"'
git rev-parse --short "$good_revision" >"$site/DEPLOYED_REVISION"
run_deploy
check "DEPLOYED_REVISION holding an abbreviated hash, not the full one: stop" \
	'[ "$status" -ne 0 ] && says "not in this repository"'
echo "$good_revision" >"$site/DEPLOYED_REVISION"
echo main >"$site/DEPLOYING_REVISION"
run_deploy
check "DEPLOYING_REVISION holding a branch name, not a full hash: stop" \
	'[ "$status" -ne 0 ] && says "DEPLOYING_REVISION records an unfinished deployment of main"'
rm -f "$site/DEPLOYING_REVISION"

rm -f "$site/DEPLOYED_REVISION"
run_deploy --yes
check "an installed site without DEPLOYED_REVISION: stop before the upload" \
	'[ "$status" -ne 0 ] && [ ! -e "$site/web/third.txt" ] && says "DEPLOYED_REVISION"'
echo "$good_revision" >"$site/DEPLOYED_REVISION"

third=$(git rev-parse HEAD)
git checkout --quiet -B main HEAD~2
git update-ref refs/remotes/origin/main HEAD
run_deploy --yes
check "an older commit than the deployed one: stop before the upload" \
	'[ "$status" -ne 0 ] && [ ! -e "$site/web/third.txt" ] && says "not an ancestor"'
git checkout --quiet -B main "$third"
git update-ref refs/remotes/origin/main HEAD

run_deploy --yes
check "the same site again: deployed" '[ "$status" -eq 0 ] && [ -e "$site/web/third.txt" ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ]'

# --- a failed deployment ---------------------------------------------------------

# The deployment of a configuration change fails after the upload, before the
# configuration import: config/sync on the server is new, the active
# configuration old.
before_failure=$(deployed)
printf "uuid: %s\nname: 'Test, renamed'\n" "$UUID" >config/sync/system.site.yml
printf 'page: {}\n' >config/sync/system.performance.yml
printf 'fourth\n' >web/fourth.txt
commit "fourth"
fourth=$(git rev-parse HEAD)
touch "$state/fail-deploy"
run_deploy --yes
check "a failure after the backups: exit code, maintenance mode and rollback note" \
	'[ "$status" -ne 0 ] && [ "$(cat "$state/maintenance")" = 1 ] && says "may stay in maintenance mode"'
check "a failed deployment is recorded on the server and the message says how to finish it" \
	'[ "$(deploying)" = "$fourth" ] && [ "$(deployed)" = "$before_failure" ] && says "A failed deployment"'
rm -f "$state/fail-deploy"

# An administrator changes configuration that the failed deployment does not touch.
printf 'changed: by an administrator\n' >>"$state/active/system.date.yml"
run_deploy --yes
check "after a failed deployment, another configuration change on the server: stop before the upload" \
	'[ "$status" -ne 0 ] && says "Unexpected differences" && says "^system.date$" && ! says "^system.performance$" && [ "$(deploying)" = "$fourth" ]'
# The same change made locally and committed after the failed deployment: the server equals that commit.
cp "$state/active/system.date.yml" config/sync/system.date.yml
commit "the change of the administration, exported"
run_deploy
check "after a failed deployment, a change on the server that the deployed commit contains: accepted" \
	'[ "$status" -eq 0 ] && says "DRY RUN" && says "already equals" && says "^there): system.date$" && says "imported now"'
git checkout --quiet -B main "$fourth"
git update-ref refs/remotes/origin/main HEAD
cp config/sync/system.date.yml "$state/active/system.date.yml"

# A commit without the failed one (main moved back).
git checkout --quiet -B main "$before_failure"
printf 'other\n' >web/other.txt
commit "other"
run_deploy --yes
check "after a failed deployment, a commit that does not contain it: stop before the upload" \
	'[ "$status" -ne 0 ] && says "did not finish; deploy that commit or a later one" && [ ! -e "$site/web/other.txt" ]'
git checkout --quiet -B main "$fourth"
git update-ref refs/remotes/origin/main HEAD

run_deploy
check "after a failed deployment, the dry run accepts the configuration it changes" \
	'[ "$status" -eq 0 ] && says "did not finish" && says "imported now"'
run_deploy --yes
check "the next deployment after the fix finishes it: configuration imported, record removed" \
	'[ "$status" -eq 0 ] && [ "$(cat "$state/maintenance")" = 0 ] && [ "$(deployed)" = "$fourth" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && diff -r config/sync "$state/active" >/dev/null'

# A failed deployment that renames a configuration file (its ID changed): git sees a rename and
# would list only the new name, but the active configuration on the server holds the old one.
block() { printf 'id: %s\nlabel: Block\nregion: content\nweight: 0\nstatus: true\nplugin: system_main_block\n' "$1"; }
block old_id >config/sync/block.block.old_id.yml
commit "block"
run_deploy --yes
check "a new configuration file: deployed" '[ "$status" -eq 0 ] && [ -f "$state/active/block.block.old_id.yml" ]'
git mv config/sync/block.block.old_id.yml config/sync/block.block.new_id.yml
block new_id >config/sync/block.block.new_id.yml
commit "rename the block"
renamed=$(git rev-parse HEAD)
touch "$state/fail-deploy"
run_deploy --yes
rm -f "$state/fail-deploy"
check "a failed deployment of a renamed configuration file (git reports a rename): recorded as unfinished" \
	'[ "$status" -ne 0 ] && [ "$(deploying)" = "$renamed" ] && git diff --name-status HEAD~1 HEAD -- config/sync | grep -q "^R"'
run_deploy --yes
check "the next deployment expects both names of the renamed configuration file and finishes the failed one" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$renamed" ] && [ ! -e "$site/DEPLOYING_REVISION" ] && diff -r config/sync "$state/active" >/dev/null'

# --- interface translations that change the configuration ------------------------

printf 'translations\n' >web/translations.txt
commit "translations"
touch "$state/locale-changes-config"
run_deploy --yes
rm -f "$state/locale-changes-config"
check "the interface translations change the configuration: deployed, with a warning that names it" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && says "WARNING: the interface translations" && says "^  system.site$" && says "unless its commit contains them"'
run_deploy
check "the configuration changed by the translations: the next deployment of a commit without it stops" \
	'[ "$status" -ne 0 ] && says "differs from the deployed config/sync and from config/sync of" && says "^system.site$" && [ ! -e "$site/tmp/deploy-commit-config" ]'

# The way out of deploy/README.md: the same translation made locally, exported and
# committed. The server still differs from the deployed config/sync, but equals the commit.
cp "$state/active/system.site.yml" config/sync/system.site.yml
commit "the translated configuration, exported"
run_deploy
check "the translated configuration committed: the dry run accepts it, compared with the commit on the server" \
	'[ "$status" -eq 0 ] && says "DRY RUN" && says "already equals" && says "^there): system.site$" && [ "$(cat "$state/compared-with")" = "$site/tmp/deploy-commit-config" ] && [ ! -e "$site/tmp/deploy-commit-config" ]'
run_deploy --yes
check "the translated configuration committed: deployed, the configuration equals config/sync" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && diff -r config/sync "$state/active" >/dev/null && [ ! -e "$site/tmp/deploy-commit-config" ]'
check "translations that do not change the configuration: no warning" '! says "WARNING: the interface translations"'

# A translation written into a language override, committed, and a change made in the
# administration, not committed: only the item that differs from the commit too stops it.
mkdir -p "$state/active/language/cs" config/sync/language/cs
printf 'name: Přeložený název\n' >"$state/active/language/cs/system.site.yml"
cp "$state/active/language/cs/system.site.yml" config/sync/language/cs/system.site.yml
printf 'changed: by an administrator\n' >>"$state/active/system.date.yml"
commit "the language override, exported"
before=$(maintenance_calls)
run_deploy --yes
check "a language override equal to the commit and another change on the server: stop, only the other one listed" \
	'[ "$status" -ne 0 ] && says "^system.date$" && ! says "^system.site" && [ "$(maintenance_calls)" = "$before" ] && [ "$(deployed)" != "$(git rev-parse HEAD)" ] && [ ! -e "$site/tmp/deploy-commit-config" ]'
cp "$state/active/system.date.yml" config/sync/system.date.yml
commit "the change of the administration, exported"
run_deploy --yes
check "both differences committed: deployed, the configuration equals config/sync" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && says "already equals" && diff -r config/sync "$state/active" >/dev/null'

# The server and the commit change the same configuration differently.
printf 'changed: on the server\n' >>"$state/active/system.date.yml"
printf 'changed: in the commit\n' >>config/sync/system.date.yml
commit "another change of the date settings"
run_deploy --yes
check "the server and the commit change the same configuration differently: stop" \
	'[ "$status" -ne 0 ] && says "^system.date$" && [ "$(deployed)" != "$(git rev-parse HEAD)" ]'
cp "$site/config/sync/system.date.yml" "$state/active/system.date.yml"

# Item by item: the server changed a configuration as the commit does, and the commit adds
# its language override as well, which the server lacks – no item differs from both.
printf 'changed: on the server and in the commit\n' >>"$state/active/system.performance.yml"
cp "$state/active/system.performance.yml" config/sync/system.performance.yml
printf 'page: {}\n' >config/sync/language/cs/system.performance.yml
commit "the performance settings and their translation"
run_deploy --yes
check "a configuration equal to the commit whose language override only the commit has: deployed" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && says "^there): system.performance$" && diff -r config/sync "$state/active" >/dev/null'

# The comparison itself fails (Drush on the server): that confirms nothing.
printf 'changed: by an administrator\n' >>"$state/active/system.site.yml"
cp "$state/active/system.site.yml" config/sync/system.site.yml
commit "the site settings, exported"
touch "$state/fail-compare"
before=$(maintenance_calls)
run_deploy --yes
rm -f "$state/fail-compare"
check "the comparison with the commit fails: stop before the upload, the copy of config/sync removed" \
	'[ "$status" -ne 0 ] && says "the comparison with config/sync of" && says "simulated failure of the comparison" && [ "$(maintenance_calls)" = "$before" ] && [ "$(deployed)" != "$(git rev-parse HEAD)" ] && [ ! -e "$site/tmp/deploy-commit-config" ]'
run_deploy --yes
check "the same deployment once the comparison runs: deployed" \
	'[ "$status" -eq 0 ] && [ "$(deployed)" = "$(git rev-parse HEAD)" ] && diff -r config/sync "$state/active" >/dev/null'

# --- the environment of the script ----------------------------------------------

mv "$site" "$site.moved"
run_deploy --yes
check "no project folder on the server: stop, the first deployment needs --first" \
	'[ "$status" -ne 0 ] && says "--first"'
mv "$site.moved" "$site"

calls=$(ssh_calls)
output=$(PATH="$STUBS/openrsync:$PATH" deploy/deploy.sh --yes 2>&1)
status=$?
check "the openrsync of macOS: stop before the server is contacted" \
	'[ "$status" -ne 0 ] && says "needs rsync 3" && [ "$(ssh_calls)" = "$calls" ]'

calls=$(ssh_calls)
output=$(DEPLOY_TARGET="$HOST:elsewhere" deploy/deploy.sh --yes 2>&1)
status=$?
check "DEPLOY_TARGET host:folder (an upload over SSH without the checks): refused" \
	'[ "$status" -ne 0 ] && says "absolute local folder" && [ "$(ssh_calls)" = "$calls" ] && [ ! -e "$SERVER_HOME/elsewhere" ]'
output=$(DEPLOY_TARGET=relative/folder deploy/deploy.sh --yes 2>&1)
status=$?
check "DEPLOY_TARGET relative folder: refused" '[ "$status" -ne 0 ] && says "absolute local folder" && [ ! -e relative ]'
calls=$(ssh_calls)
output=$(DEPLOY_TARGET="$work/local-target" deploy/deploy.sh --yes 2>&1)
status=$?
check "DEPLOY_TARGET local folder: uploaded there, the server is not contacted" \
	'[ "$status" -eq 0 ] && [ -f "$work/local-target/web/fourth.txt" ] && [ "$(ssh_calls)" = "$calls" ]'

# The constants of deploy.sh changed by hand: an option for ssh (it would run the
# command of -oProxyCommand on the computer) or shell code for the server.
calls=$(ssh_calls)
sed -i "s|^HOST=.*|HOST='-oProxyCommand=touch $work/proxy-command'|" deploy/deploy.sh
run_deploy --yes
check "HOST that is an option of ssh: refused before ssh or rsync runs" \
	'[ "$status" -eq 2 ] && says "HOST must be an SSH alias" && [ "$(ssh_calls)" = "$calls" ] && [ ! -e "$work/proxy-command" ]'
git checkout --quiet deploy/deploy.sh
sed -i "s|^PHP=.*|PHP='php; touch injected'|" deploy/deploy.sh
run_deploy --yes
check "PHP with shell code: refused before the server is contacted" \
	'[ "$status" -eq 2 ] && says "PHP must be a command" && [ "$(ssh_calls)" = "$calls" ] && [ ! -e "$SERVER_HOME/injected" ]'
git checkout --quiet deploy/deploy.sh

git checkout --quiet -b feature
run_deploy --yes
check "a real deployment only from main equal to origin/main" \
	'[ "$status" -ne 0 ] && says "Deploy only from main"'

echo
echo "$tests tests, $failures failed."
[ "$failures" -eq 0 ]
