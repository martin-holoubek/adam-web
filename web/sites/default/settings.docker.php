<?php

// phpcs:ignoreFile

/**
 * @file
 * Settings for local development in Docker Compose.
 *
 * Included by settings.php when the DRUPAL_ENV environment variable is
 * "docker". Connection details come from compose.yaml, secrets from the files
 * Compose mounts in /run/secrets (created by docker/bin/init-secrets).
 */

$docker_secret = static function (string $name): string {
  $value = @file_get_contents('/run/secrets/' . $name);
  if ($value === FALSE || trim($value) === '') {
    throw new \RuntimeException("Missing Docker secret '$name'. Run docker/bin/init-secrets.");
  }
  return trim($value);
};

$databases['default']['default'] = [
  'driver' => 'mysql',
  'host' => getenv('DB_HOST'),
  'port' => getenv('DB_PORT'),
  'database' => getenv('DB_NAME'),
  'username' => getenv('DB_USER'),
  'password' => $docker_secret('db_password'),
  'prefix' => '',
  'collation' => 'utf8mb4_unicode_ci',
  'init_commands' => [
    'isolation_level' => 'SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED',
  ],
];

$settings['hash_salt'] = $docker_secret('hash_salt');

// Local host names: *.localhost resolves to the Mac without editing /etc/hosts.
$settings['trusted_host_patterns'][] = '^' . preg_quote((string) getenv('LOCAL_HOST')) . '$';
$settings['trusted_host_patterns'][] = '^localhost$';
// Browser tests from other containers (Playwright, validators) reach the site
// by this name.
$settings['trusted_host_patterns'][] = '^host\.docker\.internal$';

// Sample articles of local development (adam_site_deploy_sample_content()):
// never on the hosting.
$settings['adam_site_sample_content'] = TRUE;

// Development: show all errors, keep the bind-mounted files writable.
$config['system.logging']['error_level'] = 'verbose';
$settings['skip_permissions_hardening'] = TRUE;
