#!/bin/bash
# drush.sh <arguments> – runs the site's Drush on the hosting with PHP 8.5.
#
# The default `php` of the hosting is 7.3. `php8.5 vendor/bin/drush` does not work: vendor/bin/drush
# is a shell wrapper, and Drush starts its sub-processes (drush deploy → updatedb, config:import,
# deploy hooks) through `#!/usr/bin/env php`. So PHP 8.5 is put first in PATH under the name `php`
# (a symlink in the private tmp folder of the project) and Drush runs normally:
#
#   ssh <ssh-alias> bash <project-folder>/deploy/drush.sh status
#
# PHP selects another binary (default php8.5; local Docker container: PHP=php).
set -eu
cd "$(dirname "$0")/.."
php=$(command -v "${PHP:-php8.5}") || { echo "PHP binary ${PHP:-php8.5} not found" >&2; exit 1; }
bin="$PWD/tmp/php-bin"
mkdir -p "$bin"
chmod 700 tmp
ln -sfn "$php" "$bin/php"
export PATH="$bin:$PATH"
exec vendor/bin/drush "$@"
