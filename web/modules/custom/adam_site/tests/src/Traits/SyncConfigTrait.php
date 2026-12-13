<?php

declare(strict_types=1);

namespace Drupal\Tests\adam_site\Traits;

use Drupal\Core\Config\Entity\ConfigEntityStorageInterface;
use Drupal\Core\Config\Entity\ConfigEntityTypeInterface;
use Drupal\Core\Config\FileStorage;

/**
 * Installs configuration from the site's config/sync directory in tests.
 *
 * Tests then use the real content model instead of a copy that could drift.
 */
trait SyncConfigTrait {

  /**
   * Creates config entities from config/sync whose names start with a prefix.
   *
   * @param string[] $prefixes
   *   Config name prefixes, e.g. "taxonomy.vocabulary.".
   */
  protected function installSyncConfig(array $prefixes): void {
    $storage = new FileStorage(DRUPAL_ROOT . '/../config/sync');
    $config_manager = $this->container->get('config.manager');
    $entity_type_manager = $this->container->get('entity_type.manager');
    $names = [];
    foreach ($prefixes as $prefix) {
      $names = array_merge($names, $storage->listAll($prefix));
    }
    // Field storages before fields, vocabularies and types before both.
    usort($names, fn($a, $b) => $this->weight($a) <=> $this->weight($b));
    foreach (array_unique($names) as $name) {
      $entity_type_id = $config_manager->getEntityTypeIdByName($name);
      $data = $storage->read($name);
      if ($data === FALSE) {
        throw new \RuntimeException("config/sync/$name.yml cannot be read.");
      }
      if ($entity_type_id) {
        $entity_storage = $entity_type_manager->getStorage($entity_type_id);
        $entity_type = $entity_storage->getEntityType();
        assert($entity_storage instanceof ConfigEntityStorageInterface && $entity_type instanceof ConfigEntityTypeInterface);
        $id = $entity_storage::getIDFromConfigName($name, $entity_type->getConfigPrefix());
        if (!$entity_storage->load($id)) {
          $entity_storage->createFromStorageRecord($data)->save();
        }
      }
      else {
        $this->config($name)->setData($data)->save();
      }
    }
  }

  /**
   * Install order of a config name.
   */
  private function weight(string $name): int {
    return match (TRUE) {
      str_starts_with($name, 'field.storage.') => 1,
      str_starts_with($name, 'field.field.') => 2,
      default => 0,
    };
  }

}
