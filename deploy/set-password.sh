#!/bin/bash
# set-password.sh <user> – sets the password of a Drupal account on the hosting.
#
# The password is typed without echo and handed to Drupal in an environment variable, so it
# never appears on a command line (process list of the shared host), in the shell history or
# in a log. Run it from the Mac in an interactive terminal:
#
#   ssh -t <ssh-alias> bash <project-folder>/deploy/set-password.sh admin
#
# Drush runs through deploy/drush.sh (PHP 8.5 on the hosting; PHP=php in the local Docker container).
set -eu
cd "$(dirname "$0")/.."
user=${1:?usage: set-password.sh <user>}

IFS= read -rsp "New password for $user: " first
echo
IFS= read -rsp "Repeat the password: " second
echo
if [ "$first" != "$second" ]; then
  echo "The passwords differ – nothing changed." >&2
  exit 1
fi
if [ "${#first}" -lt 12 ]; then
  echo "Use at least 12 characters – nothing changed." >&2
  exit 1
fi

SITE_ACCOUNT="$user" SITE_PASSWORD="$first" bash deploy/drush.sh php:eval '
$account = user_load_by_name(getenv("SITE_ACCOUNT"));
if (!$account) {
  fwrite(STDERR, "No such user." . PHP_EOL);
  exit(1);
}
$account->setPassword(getenv("SITE_PASSWORD"));
$account->save();
echo "The password of " . $account->getAccountName() . " was changed." . PHP_EOL;
'
