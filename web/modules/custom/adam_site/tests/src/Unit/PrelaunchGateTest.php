<?php

declare(strict_types=1);

namespace Drupal\Tests\adam_site\Unit;

use Drupal\Tests\UnitTestCase;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\Attributes\Group;
use function AdamWeb\Prelaunch\allowed;

/**
 * Tests the pre-launch gate of the website (assets/prelaunch).
 *
 * The gate itself ends the request; its decision and its page are tested
 * here, the responses on the local site (docs: deploy/README.md).
 */
#[Group('adam_site')]
final class PrelaunchGateTest extends UnitTestCase {

  /**
   * The folder of the gate.
   */
  private const DIRECTORY = __DIR__ . '/../../../../../../../assets/prelaunch';

  /**
   * {@inheritdoc}
   */
  public static function setUpBeforeClass(): void {
    parent::setUpBeforeClass();
    require_once self::DIRECTORY . '/gate.php';
  }

  /**
   * Allowed are only the listed addresses and ranges.
   *
   * @param string $client
   *   The address of the client.
   * @param list<string> $allowed
   *   The allowed addresses or ranges.
   * @param bool $expected
   *   Whether the client sees the website.
   */
  #[DataProvider('providerAllowed')]
  public function testAllowed(string $client, array $allowed, bool $expected): void {
    $this->assertSame($expected, allowed($client, $allowed));
  }

  /**
   * Data for testAllowed().
   *
   * @return array<string, array{string, list<string>, bool}>
   *   Client, allowed addresses, expected result.
   */
  public static function providerAllowed(): array {
    // Addresses of the documentation ranges (RFC 5737, RFC 3849).
    return [
      'listed IPv4 address' => ['192.0.2.10', ['192.0.2.10'], TRUE],
      'another IPv4 address' => ['192.0.2.11', ['192.0.2.10'], FALSE],
      'IPv4 range' => ['198.51.100.7', ['198.51.100.0/24'], TRUE],
      'IPv6 range of a home network' => ['2001:db8:1:2::abcd', ['192.0.2.10', '2001:db8:1:2::/64'], TRUE],
      'IPv6 outside the range' => ['2001:db8:1:3::1', ['2001:db8:1:2::/64'], FALSE],
      'empty list lets nobody in' => ['192.0.2.10', [], FALSE],
      'no client address' => ['', ['192.0.2.10'], FALSE],
      'invalid entry' => ['192.0.2.10', ['not an address'], FALSE],
    ];
  }

  /**
   * The page is a complete document that asks nothing from other servers.
   */
  public function testPage(): void {
    $page = file_get_contents(self::DIRECTORY . '/prelaunch.html');
    $this->assertIsString($page);
    $this->assertStringStartsWith("<!DOCTYPE html>\n<html lang=\"cs\">", $page);
    $this->assertStringContainsString('<meta name="robots" content="noindex, nofollow">', $page);
    $this->assertStringContainsString('<h1 class="reveal reveal--2">Adam Holoubek</h1>', $page);
    $this->assertStringContainsString('lang="en"', $page);
    // No script, no request elsewhere: fonts of the theme only, by path.
    $this->assertStringNotContainsString('<script', $page);
    $this->assertDoesNotMatchRegularExpression('#(src|href)="(https?:)?//#', $page);
    $this->assertDoesNotMatchRegularExpression('#url\("?(https?:)?//#', $page);
    $this->assertLessThan(16384, strlen($page));
  }

}
