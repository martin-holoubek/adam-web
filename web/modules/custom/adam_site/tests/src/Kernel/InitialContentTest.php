<?php

declare(strict_types=1);

namespace Drupal\Tests\adam_site\Kernel;

use Drupal\adam_site\Hook\SeoHooks;
use Drupal\Core\Cache\CacheableMetadata;
use Drupal\Core\Entity\FieldableEntityInterface;
use Drupal\Core\Field\FieldItemListInterface;
use Drupal\KernelTests\KernelTestBase;
use Drupal\language\Entity\ConfigurableLanguage;
use Drupal\menu_link_content\MenuLinkContentInterface;
use Drupal\node\Entity\Node;
use Drupal\node\NodeInterface;
use Drupal\paragraphs\ParagraphInterface;
use Drupal\taxonomy\TermInterface;
use Drupal\Tests\adam_site\Traits\SyncConfigTrait;
use Drupal\user\Entity\Role;
use Drupal\user\Entity\User;
use Drupal\user\RoleInterface;
use PHPUnit\Framework\Attributes\Group;
use PHPUnit\Framework\Attributes\RunTestsInSeparateProcesses;

// cspell:ignore stitek ukazka pisu zástupný neposkytuji právní služby Ukázka
// cspell:ignore zajmy praxe zivotopis ukazkovy clanek zastupny
// cspell:ignore DOPLNIT Píšu ctools
/**
 * Tests the initial content and the structured data of its articles.
 *
 * The content model comes from config/sync, the content from content/*.json,
 * the sample articles of local development from content/samples/*.json.
 */
#[Group('adam_site')]
#[RunTestsInSeparateProcesses]
final class InitialContentTest extends KernelTestBase {

  use SyncConfigTrait;

  /**
   * {@inheritdoc}
   */
  protected static $modules = [
    'system', 'user', 'field', 'text', 'options', 'link', 'file', 'image', 'media', 'taxonomy', 'node', 'path',
    'path_alias', 'language', 'content_translation', 'block_content', 'menu_link_content', 'filter',
    'token', 'metatag', 'paragraphs', 'entity_reference_revisions', 'holmartis_typography',
    'holmartis_content_seed', 'ctools', 'pathauto', 'adam_site',
  ];

  /**
   * The Czech content (source language).
   *
   * @var array{langcode: string, entities: list<array{key: string, entity_type: string, bundle?: string, id?: int, values: array<string, mixed>}>}
   */
  private array $source;

  /**
   * {@inheritdoc}
   */
  protected function setUp(): void {
    parent::setUp();
    $types = ['user', 'node', 'paragraph', 'taxonomy_term', 'block_content', 'menu_link_content', 'media', 'file'];
    foreach (array_merge($types, ['path_alias']) as $type) {
      $this->installEntitySchema($type);
    }
    $this->installSchema('file', ['file_usage']);
    $this->installSchema('node', ['node_access']);
    $this->installConfig(['system', 'filter', 'node', 'language', 'holmartis_typography', 'pathauto']);
    // The import runs as user 1, who exists on every installed site.
    User::create(['uid' => 1, 'name' => 'admin', 'status' => 1])->save();
    $czech = ConfigurableLanguage::createFromLangcode('cs');
    $czech->save();
    $this->config('system.site')->set('default_langcode', 'cs')->save();
    $this->container->get('language.default')->set($czech);
    if (!ConfigurableLanguage::load('en')) {
      ConfigurableLanguage::createFromLangcode('en')->save();
    }
    $this->container->get('language_manager')->reset();
    $this->installSyncConfig([
      'filter.format.',
      'node.type.',
      'paragraphs.paragraphs_type.',
      'taxonomy.vocabulary.',
      'block_content.type.',
      'media.type.',
      'field.storage.node.',
      'field.storage.paragraph.',
      'field.storage.block_content.',
      'field.storage.media.',
      'field.field.node.',
      'field.field.paragraph.',
      'field.field.block_content.',
      'field.field.media.',
      'language.content_settings.',
      'pathauto.pattern.',
    ]);
    $path = $this->container->get('extension.list.module')->getPath('adam_site');
    $this->source = json_decode((string) file_get_contents($path . '/content/cs.json'), TRUE, 512, JSON_THROW_ON_ERROR);
  }

  /**
   * The deploy hook creates all content in Czech and English, once.
   */
  public function testImport(): void {
    $this->import();

    // Fixed IDs: the home page is node 1, the 404 page node 2 (system.site).
    $home = Node::load(1);
    $this->assertNotNull($home);
    $this->assertSame('landing_page', $home->bundle());
    $this->assertSame($this->entity('node:not-found')['values']['title'], Node::load(2)?->label());
    $this->assertCount($this->countSource('node'), Node::loadMultiple());

    // Every page and every section of the home page exists in both languages.
    foreach (Node::loadMultiple() as $node) {
      $this->assertEqualsCanonicalizing(['cs', 'en'], array_keys($node->getTranslationLanguages()), (string) $node->label());
    }
    $sections = $home->get('field_sections')->referencedEntities();
    $this->assertCount(count($this->entity('node:home')['values']['field_sections']), $sections);
    foreach ($sections as $section) {
      $this->assertEqualsCanonicalizing(['cs', 'en'], array_keys($section->getTranslationLanguages()));
    }

    // Translated URL aliases without the language prefix.
    $aliases = $this->container->get('path_alias.manager');
    $writing = $this->fixedId('node:writing');
    $this->assertSame('/pisu', $aliases->getAliasByPath('/node/' . $writing, 'cs'));
    $this->assertSame('/writing', $aliases->getAliasByPath('/node/' . $writing, 'en'));
    $storage = $this->container->get('entity_type.manager');

    // No articles and no tags: those come from the editor (or, locally, from
    // the samples).
    $this->assertSame(0, $this->countSource('taxonomy_term'));
    $this->assertEmpty($storage->getStorage('taxonomy_term')->loadMultiple());
    $this->assertEmpty($storage->getStorage('node')->loadByProperties(['type' => 'article']));

    // Sections without known content are unpublished in both languages, and
    // nothing published shows a [DOPLNIT] hint.
    $hidden = [];
    foreach ($sections as $section) {
      $this->assertInstanceOf(ParagraphInterface::class, $section);
      $this->assertSame($section->isPublished(), $section->getTranslation('en')->isPublished());
      if (!$section->isPublished()) {
        $hidden[] = $section->get('field_anchor')->value;
      }
    }
    $this->assertSame(['zajmy', 'praxe', 'zivotopis'], $hidden);
    foreach (Node::loadMultiple() as $node) {
      foreach (['cs', 'en'] as $langcode) {
        $this->assertNoHint($node->getTranslation($langcode), $node->label() . " ($langcode)");
      }
    }

    // Menus and the site information: no address and no phone number. The
    // link to the articles is off until the first article.
    $links = $storage->getStorage('menu_link_content')->loadByProperties(['menu_name' => 'main']);
    $main = array_filter($this->source['entities'], static fn (array $entity) => str_starts_with($entity['key'], 'menu_link_content:main:'));
    $this->assertCount(count($main), $links);
    foreach ($links as $link) {
      $this->assertInstanceOf(MenuLinkContentInterface::class, $link);
      $this->assertSame($link->getTitle() !== 'Píšu', $link->isEnabled(), $link->getTitle());
      $url = $link->getUrlObject();
      if ($url->getOption('fragment')) {
        // A section of the home page: the front page, not its node path.
        $this->assertSame('<front>', $url->getRouteName());
      }
    }
    $blocks = $storage->getStorage('block_content')->loadByProperties(['type' => 'site_info']);
    $block = reset($blocks);
    $this->assertNotFalse($block);
    $this->assertSame('adam@holoubek.com', $block->get('field_email')->value);
    $this->assertTrue($block->get('field_phone')->isEmpty());
    $this->assertTrue($block->get('field_address')->isEmpty());
    $this->assertStringContainsString('neposkytuji právní služby', (string) $block->get('field_footer_note')->value);

    // A second run changes nothing.
    $this->assertStringContainsString('skipped', adam_site_deploy_initial_content());
    $this->assertCount($this->countSource('node'), Node::loadMultiple());
  }

  /**
   * The sample articles exist only where settings.php enables them.
   */
  public function testSamples(): void {
    $this->import();
    $this->assertStringContainsString('skipped', adam_site_deploy_sample_content());
    $this->assertEmpty($this->container->get('entity_type.manager')->getStorage('node')->loadByProperties(['type' => 'article']));

    $this->importSamples();
    $articles = $this->container->get('entity_type.manager')->getStorage('node')->loadByProperties(['type' => 'article']);
    $this->assertCount(2, $articles);
    foreach ($articles as $article) {
      // Marked as placeholders in both languages.
      $this->assertStringContainsString('zástupný text', (string) $article->label());
      $this->assertStringContainsString('placeholder', (string) $article->getTranslation('en')->label());
    }
    // URL aliases from the patterns of Pathauto, per language.
    $aliases = $this->container->get('path_alias.manager');
    $article = reset($articles);
    $this->assertMatchesRegularExpression('#^/pisu/ukazkovy-clanek-\d-zastupny-text$#', $aliases->getAliasByPath('/node/' . $article->id(), 'cs'));
    $this->assertMatchesRegularExpression('#^/writing/sample-article-\d-placeholder-text$#', $aliases->getAliasByPath('/node/' . $article->id(), 'en'));
    $terms = $this->container->get('entity_type.manager')->getStorage('taxonomy_term')->loadMultiple();
    $tag = reset($terms);
    $this->assertInstanceOf(TermInterface::class, $tag);
    $this->assertSame('/pisu/stitek/ukazka', $aliases->getAliasByPath('/taxonomy/term/' . $tag->id(), 'cs'));
    $this->assertSame('/writing/tag/sample', $aliases->getAliasByPath('/taxonomy/term/' . $tag->id(), 'en'));
  }

  /**
   * Tests the BlogPosting of an article.
   */
  public function testBlogPosting(): void {
    $this->import();
    $this->importSamples();
    // Visitors may view published content, as on the site.
    Role::create(['id' => RoleInterface::ANONYMOUS_ID, 'label' => 'Anonymous user'])->grantPermission('access content')->save();
    $hooks = new SeoHooks($this->container->get('entity_type.manager'));
    $article = Node::load($this->articleId());
    $this->assertInstanceOf(NodeInterface::class, $article);
    $owner = ['@type' => 'Person', '@id' => 'https://adam.example.com/#person', 'name' => 'Adam Holoubek'];

    $cacheability = new CacheableMetadata();
    $item = $hooks->blogPosting($article, [$owner], $cacheability);
    $this->assertIsArray($item);
    $this->assertSame('BlogPosting', $item['@type']);
    $this->assertSame((string) $article->label(), $item['headline']);
    $this->assertSame(['@id' => 'https://adam.example.com/#person'], $item['author']);
    $this->assertSame($item['author'], $item['publisher']);
    $this->assertSame('cs', $item['inLanguage']);
    $this->assertSame('Ukázka', $item['keywords']);
    $this->assertSame((string) $article->get('field_summary')->value, $item['description']);
    $this->assertSame($item['mainEntityOfPage'] . '#article', $item['@id']);
    $this->assertSame(date('c', (int) $article->getCreatedTime()), $item['datePublished']);
    $this->assertArrayNotHasKey('image', $item);
    $this->assertContains('node:' . $article->id(), $cacheability->getCacheTags());

    // The English translation: its language and the English tag.
    $english = $hooks->blogPosting($article->getTranslation('en'), [$owner], new CacheableMetadata());
    $this->assertIsArray($english);
    $this->assertSame('en', $english['inLanguage']);
    $this->assertSame('Sample', $english['keywords']);

    // A tag that the visitor may not see is left out.
    $tag = $article->get('field_tags')->entity;
    $this->assertInstanceOf(TermInterface::class, $tag);
    $tag->setUnpublished()->save();
    // As on a new request: access results are cached per request.
    $this->container->get('entity_type.manager')->getAccessControlHandler('taxonomy_term')->resetCache();
    $hidden = $hooks->blogPosting($article, [$owner], $cacheability = new CacheableMetadata());
    $this->assertIsArray($hidden);
    $this->assertArrayNotHasKey('keywords', $hidden);
    $this->assertContains('user.permissions', $cacheability->getCacheContexts());
    $tag->setPublished()->save();

    // Without the site owner there is no author, so no item.
    $this->assertNull($hooks->blogPosting($article, [], new CacheableMetadata()));

    // The alter hook adds the item to article pages only.
    $graph = [$owner];
    $hooks->jsonLdAlter($graph, ['node' => $article, 'cacheability' => new CacheableMetadata()]);
    $this->assertCount(2, $graph);
    $graph = [$owner];
    $hooks->jsonLdAlter($graph, ['node' => Node::load(1), 'cacheability' => new CacheableMetadata()]);
    $this->assertSame([$owner], $graph);
  }

  /**
   * Runs the deploy hook.
   */
  private function import(): void {
    $this->container->get('module_handler')->loadInclude('adam_site', 'php', 'adam_site.deploy');
    $this->assertStringContainsString('imported', adam_site_deploy_initial_content());
  }

  /**
   * Runs the deploy hook of the sample articles, enabled as in Docker.
   */
  private function importSamples(): void {
    $this->setSetting('adam_site_sample_content', TRUE);
    $this->assertStringContainsString('imported', adam_site_deploy_sample_content());
  }

  /**
   * Asserts that no published text of an entity shows a [DOPLNIT] hint.
   *
   * Unpublished paragraphs keep their hints for the editor; published ones
   * are checked with their items.
   */
  private function assertNoHint(FieldableEntityInterface $entity, string $label): void {
    foreach ($entity->getFields() as $name => $items) {
      if (!$items instanceof FieldItemListInterface) {
        continue;
      }
      if ($items->getFieldDefinition()->getType() === 'entity_reference_revisions') {
        foreach ($items->referencedEntities() as $child) {
          if ($child instanceof ParagraphInterface && $child->isPublished()) {
            $langcode = $entity->language()->getId();
            $this->assertNoHint($child->hasTranslation($langcode) ? $child->getTranslation($langcode) : $child, "$label/$name");
          }
        }
        continue;
      }
      foreach ($items->getValue() as $value) {
        foreach ((array) $value as $property) {
          if (is_string($property)) {
            $this->assertStringNotContainsString('[DOPLNIT', $property, "$label: $name");
          }
        }
      }
    }
  }

  /**
   * The ID of the first article of the content.
   */
  private function articleId(): int {
    $ids = $this->container->get('entity_type.manager')->getStorage('node')->getQuery()
      ->accessCheck(FALSE)
      ->condition('type', 'article')
      ->sort('nid')
      ->range(0, 1)
      ->execute();
    $this->assertNotEmpty($ids);
    return (int) reset($ids);
  }

  /**
   * An entity of the Czech content by its key.
   *
   * @return array{key: string, entity_type: string, bundle?: string, id?: int, values: array<string, mixed>}
   *   The entity.
   */
  private function entity(string $key): array {
    foreach ($this->source['entities'] as $entity) {
      if ($entity['key'] === $key) {
        return $entity;
      }
    }
    $this->fail("No entity $key in the content.");
  }

  /**
   * The fixed ID of an entity of the content.
   */
  private function fixedId(string $key): int {
    $id = $this->entity($key)['id'] ?? NULL;
    $this->assertIsInt($id, "The entity $key has no fixed ID.");
    return $id;
  }

  /**
   * The number of entities of a type in the content.
   */
  private function countSource(string $entity_type): int {
    return count(array_filter($this->source['entities'], static fn (array $entity) => $entity['entity_type'] === $entity_type));
  }

}
