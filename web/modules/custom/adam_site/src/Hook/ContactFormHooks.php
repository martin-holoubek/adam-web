<?php

declare(strict_types=1);

namespace Drupal\adam_site\Hook;

use Drupal\Core\Form\FormStateInterface;
use Drupal\Core\Hook\Attribute\Hook;

/**
 * The purpose of the sender fields of contact forms (WCAG 2.2, 1.3.5).
 *
 * Browsers and assistive technologies fill in the name and the email address
 * of a visitor when the fields name their purpose. Until Holmartis Contact
 * does this itself (a request recorded in the documentation of the site), the
 * site adds the autocomplete tokens.
 */
final class ContactFormHooks {

  /**
   * Implements hook_form_BASE_FORM_ID_alter() for contact_message_form.
   *
   * @param array $form
   *   The form.
   * @param \Drupal\Core\Form\FormStateInterface $form_state
   *   The form state.
   * @param string $form_id
   *   The form ID.
   */
  #[Hook('form_contact_message_form_alter')]
  public function messageFormAlter(array &$form, FormStateInterface $form_state, string $form_id): void {
    foreach (['name' => 'name', 'mail' => 'email'] as $key => $token) {
      // Anonymous visitors type both; logged-in users only see them.
      if (isset($form[$key]['#type']) && in_array($form[$key]['#type'], ['textfield', 'email'], TRUE)) {
        $form[$key]['#attributes']['autocomplete'] = $token;
      }
    }
  }

}
