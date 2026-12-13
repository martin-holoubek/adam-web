<?php

declare(strict_types=1);

namespace Drupal\Tests\adam_site\Unit;

use Drupal\Component\Serialization\Yaml;
use Drupal\Tests\UnitTestCase;
use PHPUnit\Framework\Attributes\Group;

/**
 * Tests that the configuration refers only to pages of the initial content.
 *
 * The configuration in config/sync (front page, 404 page, links) refers to
 * nodes by ID, and the deploy hook creates them with fixed IDs from
 * content/cs.json. Both must stay in step: a node without a fixed ID gets
 * whatever ID comes next on a new environment.
 */
#[Group('adam_site')]
final class ConfigReferencesTest extends UnitTestCase {

  /**
   * Node IDs in config/sync belong to nodes with that fixed ID in the content.
   */
  public function testNodeReferences(): void {
    $content = json_decode((string) file_get_contents(dirname(__DIR__, 3) . '/content/cs.json'), TRUE, 512, JSON_THROW_ON_ERROR);
    $fixed = [];
    foreach ($content['entities'] as $entity) {
      if ($entity['entity_type'] === 'node' && isset($entity['id'])) {
        $fixed[(int) $entity['id']] = $entity['key'];
      }
    }

    $sync = $this->root . '/../config/sync';
    $site = Yaml::decode((string) file_get_contents($sync . '/system.site.yml'));
    $this->assertSame('/node/' . array_search('node:home', $fixed, TRUE), $site['page']['front']);
    $this->assertSame('/node/' . array_search('node:not-found', $fixed, TRUE), $site['page']['404']);

    $references = 0;
    foreach (glob($sync . '/*.yml') ?: [] as $file) {
      preg_match_all('#\bnode/(\d+)\b#', (string) file_get_contents($file), $matches);
      foreach ($matches[1] as $id) {
        $references++;
        $this->assertArrayHasKey((int) $id, $fixed, sprintf('%s refers to node/%d, which the initial content does not create with a fixed ID.', basename($file), $id));
      }
    }
    $this->assertGreaterThanOrEqual(2, $references);
  }

}
