<?php

declare(strict_types=1);

namespace Drupal\adam_site\Hook;

use Drupal\Core\Cache\CacheableMetadata;
use Drupal\Core\Entity\EntityTypeManagerInterface;
use Drupal\Core\Hook\Attribute\Hook;
use Drupal\file\FileInterface;
use Drupal\image\ImageStyleInterface;
use Drupal\media\MediaInterface;
use Drupal\node\NodeInterface;

/**
 * Structured data of the articles (schema.org BlogPosting).
 *
 * Holmartis SEO builds the site owner (Person), WebSite and BreadcrumbList;
 * an article page gets a BlogPosting by the owner: headline, description
 * (the summary), dates, language, image and keywords (the tags); only the
 * image and the tags that the visitor may see. Until the module does this
 * itself (a request recorded in the documentation of the site), the site adds
 * it with the alter hook of the module.
 */
final class SeoHooks {

  public function __construct(
    private readonly EntityTypeManagerInterface $entityTypeManager,
  ) {}

  /**
   * Implements hook_holmartis_seo_json_ld_alter().
   *
   * @param array $graph
   *   The items of the graph.
   * @param array $context
   *   The context of the graph (see holmartis_seo.api.php).
   */
  #[Hook('holmartis_seo_json_ld_alter')]
  public function jsonLdAlter(array &$graph, array $context): void {
    $node = $context['node'] ?? NULL;
    $cacheability = $context['cacheability'] ?? NULL;
    if (!$node instanceof NodeInterface || $node->bundle() !== 'article' || !$node->hasField('field_summary') || !$cacheability instanceof CacheableMetadata) {
      return;
    }
    $item = $this->blogPosting($node, $graph, $cacheability);
    if ($item) {
      $graph[] = $item;
    }
  }

  /**
   * The BlogPosting item of an article, NULL without the site owner.
   *
   * @param \Drupal\node\NodeInterface $node
   *   The article, in the content language.
   * @param array $graph
   *   The items of the graph (the owner is looked up there).
   * @param \Drupal\Core\Cache\CacheableMetadata $cacheability
   *   Collects the cacheability of what the item is built from.
   *
   * @return array<string, mixed>|null
   *   The item.
   */
  public function blogPosting(NodeInterface $node, array $graph, CacheableMetadata $cacheability): ?array {
    $owner = NULL;
    foreach ($graph as $candidate) {
      if (is_array($candidate) && ($candidate['@type'] ?? '') === 'Person' && !empty($candidate['@id'])) {
        $owner = ['@id' => (string) $candidate['@id']];
        break;
      }
    }
    if (!$owner) {
      return NULL;
    }
    $cacheability->addCacheableDependency($node);
    $url = $node->toUrl('canonical', ['absolute' => TRUE])->toString(TRUE);
    $cacheability->addCacheableDependency($url);
    $address = $url->getGeneratedUrl();
    $item = [
      '@type' => 'BlogPosting',
      '@id' => $address . '#article',
      'mainEntityOfPage' => $address,
      'headline' => (string) $node->label(),
      'datePublished' => date('c', (int) $node->getCreatedTime()),
      'dateModified' => date('c', (int) $node->getChangedTime()),
      'inLanguage' => $node->language()->getId(),
      'author' => $owner,
      'publisher' => $owner,
    ];
    $summary = trim((string) $node->get('field_summary')->value);
    if ($summary !== '') {
      $item['description'] = $summary;
    }
    if ($image = $this->imageUrl($node, $cacheability)) {
      $item['image'] = $image;
    }
    $keywords = [];
    if ($node->hasField('field_tags')) {
      foreach ($node->get('field_tags')->referencedEntities() as $term) {
        $cacheability->addCacheableDependency($term);
        $access = $term->access('view', NULL, TRUE);
        $cacheability->addCacheableDependency($access);
        if (!$access->isAllowed()) {
          continue;
        }
        $langcode = $node->language()->getId();
        $term = $term->hasTranslation($langcode) ? $term->getTranslation($langcode) : $term;
        $keywords[] = (string) $term->label();
      }
    }
    if ($keywords) {
      $item['keywords'] = implode(', ', $keywords);
    }
    return $item;
  }

  /**
   * The absolute URL of the image of an article (WebP, 1600 px), or ''.
   */
  private function imageUrl(NodeInterface $node, CacheableMetadata $cacheability): string {
    $media = $node->hasField('field_media') ? $node->get('field_media')->entity : NULL;
    if (!$media instanceof MediaInterface || !$media->hasField('field_media_image')) {
      return '';
    }
    $cacheability->addCacheableDependency($media);
    $access = $media->access('view', NULL, TRUE);
    $cacheability->addCacheableDependency($access);
    if (!$access->isAllowed()) {
      return '';
    }
    $file = $media->get('field_media_image')->entity;
    if (!$file instanceof FileInterface) {
      return '';
    }
    $cacheability->addCacheableDependency($file);
    $style = $this->entityTypeManager->getStorage('image_style')->load('width_1600');
    if (!$style instanceof ImageStyleInterface) {
      return '';
    }
    $cacheability->addCacheableDependency($style);
    return $style->buildUrl((string) $file->getFileUri());
  }

}
