<?php

// phpcs:ignoreFile

/**
 * @file
 * Settings of Adam Holoubek – personal website shared by every environment (in git).
 *
 * Environment-specific values are added by the included files:
 * - settings.docker.php (in git): local Docker stack, when DRUPAL_ENV=docker;
 * - settings.local.php (never in git): the hosting – database credentials,
 *   hash salt, private temporary folder (deploy/settings.local.php.example).
 *
 * All options: web/sites/default/default.settings.php (Composer scaffold).
 */

$databases = [];

$settings['hash_salt'] = '';

$settings['update_free_access'] = FALSE;

$settings['container_yamls'][] = $app_root . '/' . $site_path . '/services.yml';

$settings['file_scan_ignore_directories'] = [
  'node_modules',
  'bower_components',
];

$settings['entity_update_batch_size'] = 50;
$settings['entity_update_backup'] = TRUE;
$settings['migrate_node_migrate_type_classic'] = FALSE;

// Drupal 12 disables browser (HTML5) form validation by default; a new site
// adopts that behaviour now. https://www.drupal.org/node/3537128
$settings['enable_html5_validation'] = FALSE;

// Configuration lives in the repository and is deployed with "drush deploy".
$settings['config_sync_directory'] = '../config/sync';

// Production host names; the canonical one (with or without www) is decided
// at the first deployment, the other is redirected by .htaccess.
$settings['trusted_host_patterns'] = [
  '^(www\.)?adam\.holoubek\.com$',
];

if (getenv('DRUPAL_ENV') === 'docker') {
  include $app_root . '/' . $site_path . '/settings.docker.php';
}

if (file_exists($app_root . '/' . $site_path . '/settings.local.php')) {
  include $app_root . '/' . $site_path . '/settings.local.php';
}
