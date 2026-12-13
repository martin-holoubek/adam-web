<?php

/**
 * @file
 * Deploy hooks of the site module.
 *
 * "drush deploy" runs each of them once per environment, after the
 * configuration import (Drush records them in the key-value store).
 */

declare(strict_types=1);

use Drupal\holmartis_content_seed\ContentSeeder;

/**
 * Creates the initial content from content/{cs,en}.json.
 *
 * Czech is the source language. Node IDs are fixed: the home page is 1 and
 * the 404 page 2 (system.site refers to them).
 */
function adam_site_deploy_initial_content(): string {
  return \Drupal::service(ContentSeeder::class)
    ->import('adam_site', __DIR__ . '/content', ['cs', 'en']);
}
