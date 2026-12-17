<?php

/**
 * @file
 * Deploy hooks of the site module.
 *
 * "drush deploy" runs each of them once per environment, after the
 * configuration import (Drush records them in the key-value store), in the
 * order of their names.
 */

declare(strict_types=1);

use Drupal\Core\Site\Settings;
use Drupal\holmartis_content_seed\ContentSeeder;
use Drupal\holmartis_content_seed\ExistingContent;

/**
 * Creates the initial content from content/{cs,en}.json.
 *
 * Czech is the source language. Node IDs are fixed: the home page is 1 and
 * the 404 page 2 (system.site refers to them). Sections and items without
 * known content yet are unpublished; the editor publishes them when filled
 * in.
 */
function adam_site_deploy_initial_content(): string {
  return \Drupal::service(ContentSeeder::class)
    ->import('adam_site', __DIR__ . '/content', ['cs', 'en']);
}

/**
 * Creates sample articles from content-samples/{cs,en}.json – locally only.
 *
 * Only where settings.php sets $settings['adam_site_sample_content'] = TRUE
 * (the Docker stack: settings.docker.php): two articles marked as
 * placeholder text and their tag, so that the pages of articles can be
 * checked. Elsewhere nothing is created, and Drush records the hook as run:
 * the hosting never gets the samples.
 */
function adam_site_deploy_sample_content(): string {
  if (!Settings::get('adam_site_sample_content', FALSE)) {
    return 'Sample content skipped: not enabled in settings.php.';
  }
  $result = \Drupal::service(ContentSeeder::class)
    ->import('adam_site_samples', __DIR__ . '/content-samples', ['cs', 'en'], ExistingContent::Allow);
  // Pathauto aliases only the default translation of a new entity; the
  // import saves each entity with its translations at once. (An editor saves
  // a translation separately, which Pathauto aliases.)
  if (\Drupal::hasService('pathauto.generator')) {
    $generator = \Drupal::service('pathauto.generator');
    $entityTypeManager = \Drupal::entityTypeManager();
    $entities = array_merge(
      $entityTypeManager->getStorage('node')->loadByProperties(['type' => 'article']),
      $entityTypeManager->getStorage('taxonomy_term')->loadByProperties(['vid' => 'tags']),
    );
    foreach ($entities as $entity) {
      foreach (array_keys($entity->getTranslationLanguages(FALSE)) as $langcode) {
        $generator->updateEntityAlias($entity->getTranslation($langcode), 'update');
      }
    }
  }
  return $result;
}
