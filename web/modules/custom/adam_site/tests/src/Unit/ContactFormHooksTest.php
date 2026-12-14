<?php

declare(strict_types=1);

namespace Drupal\Tests\adam_site\Unit;

use Drupal\adam_site\Hook\ContactFormHooks;
use Drupal\Core\Form\FormState;
use Drupal\Tests\UnitTestCase;
use PHPUnit\Framework\Attributes\Group;

/**
 * Tests the autocomplete tokens of the sender fields of contact forms.
 */
#[Group('adam_site')]
final class ContactFormHooksTest extends UnitTestCase {

  /**
   * Fields that visitors type get the token of their purpose.
   */
  public function testAnonymousVisitor(): void {
    $form = [
      'name' => ['#type' => 'textfield'],
      'mail' => ['#type' => 'email', '#attributes' => ['class' => ['wide']]],
      'message' => ['#type' => 'textarea'],
    ];
    (new ContactFormHooks())->messageFormAlter($form, new FormState(), 'contact_message_inquiry_form');
    $this->assertSame('name', $form['name']['#attributes']['autocomplete']);
    $this->assertSame(['class' => ['wide'], 'autocomplete' => 'email'], $form['mail']['#attributes']);
    $this->assertArrayNotHasKey('#attributes', $form['message']);
  }

  /**
   * Logged-in users only see their name and address: nothing to fill in.
   */
  public function testLoggedInUser(): void {
    $form = [
      'name' => ['#type' => 'item', '#value' => 'Jane'],
      'mail' => ['#type' => 'item', '#value' => 'jane@example.com'],
    ];
    $expected = $form;
    (new ContactFormHooks())->messageFormAlter($form, new FormState(), 'contact_message_inquiry_form');
    $this->assertSame($expected, $form);
  }

}
