<?php

/**
 * @file
 * The pre-launch gate: the website before it opens to everybody.
 *
 * On the hosting, settings.local.php calls gate() with the client addresses
 * (IPv4 or IPv6, single addresses or CIDR ranges) that see the website:
 *
 * @code
 * require_once dirname(DRUPAL_ROOT) . '/assets/prelaunch/gate.php';
 * \AdamWeb\Prelaunch\gate(['<public IP address of the owner>']);
 * @endcode
 *
 * Everybody else gets prelaunch.html with HTTP 503 and Retry-After, which
 * search engines treat as temporary, and noindex. The addresses never go
 * into the repository. Every PHP entry point that loads settings.php is
 * behind the gate (index.php, core/install.php, update.php, rebuild.php);
 * Drush and cron (command line) are not, nor are the static files the web
 * server serves itself (theme assets, uploaded files). An empty list lets
 * nobody in: the gate fails closed. Open the website by deleting the call.
 */

declare(strict_types=1);

namespace AdamWeb\Prelaunch;

use Symfony\Component\HttpFoundation\IpUtils;

/**
 * Whether a client address is one of the allowed addresses or ranges.
 *
 * @param string $client
 *   The address of the client ($_SERVER['REMOTE_ADDR']).
 * @param list<string> $allowed
 *   Allowed addresses or CIDR ranges.
 */
function allowed(string $client, array $allowed): bool {
  return $client !== '' && $allowed !== [] && IpUtils::checkIp($client, $allowed);
}

/**
 * Ends the request with the pre-launch page, unless the client is allowed.
 *
 * @param list<string> $allowed
 *   Allowed addresses or CIDR ranges.
 */
function gate(array $allowed): void {
  if (PHP_SAPI === 'cli') {
    return;
  }
  // settings.php runs before Drupal has a request; the address of the
  // connection itself, never a forwarded header a client could forge.
  // phpcs:ignore Drupal.Semantics.RemoteAddress.RemoteAddress
  $client = $_SERVER['REMOTE_ADDR'] ?? '';
  if (is_string($client) && allowed($client, $allowed)) {
    return;
  }
  $page = file_get_contents(__DIR__ . '/prelaunch.html');
  if ($page === FALSE) {
    throw new \RuntimeException('The pre-launch page assets/prelaunch/prelaunch.html is missing.');
  }
  http_response_code(503);
  header('Retry-After: 86400');
  header('Cache-Control: no-store');
  header('X-Robots-Tag: noindex, nofollow');
  header('Content-Type: text/html; charset=utf-8');
  echo $page;
  exit;
}
