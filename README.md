# Adam Holoubek – personal website

Personal website of Adam Holoubek, a law student (Drupal 11): adam.holoubek.com in Czech and English

| Language | Path |
|---|---|
| `cs` (default) | `/` |
| `en` | `/en` |

All content – texts, images, menus – lives in Drupal and is edited in the administration. Configuration and
code are in git; a deploy never overwrites the content.

## The site

| Part | Where |
|---|---|
| Content model | recipes [Holmartis Portfolio](https://github.com/holmartis/drupal-recipe-portfolio) (landing pages built from sections, site information, contact form) and [Holmartis Blog](https://github.com/holmartis/drupal-recipe-blog) (articles with tags and sources, the article list section), applied once; the result is in `config/sync` |
| Look | theme [Holmartis Ink](https://github.com/holmartis/drupal-theme-ink), a sub-theme of Holmartis Components; follows the light or dark setting of the visitor's device; a profile prints as a CV |
| Structured data, sitemap | [Holmartis SEO](https://github.com/holmartis/drupal-module-seo): the owner as a `Person` (with the school as `affiliation`), `x-default` English |
| Site module `adam_site` | the initial content in Czech and English (deploy hook `adam_site_deploy_initial_content`, `content/cs.json` and `content/en.json`): what is known is published; sections and items without known content are unpublished, with `[DOPLNIT: …]` hints for the editor (a test makes sure nothing published shows one). Two placeholder articles and their tag (`content/samples/`) only where `settings.php` sets `$settings['adam_site_sample_content']` – the Docker stack, never the hosting (deploy hook `adam_site_deploy_sample_content`). Also the `BlogPosting` of articles (`hook_holmartis_seo_json_ld_alter`) and the autocomplete tokens of the sender fields of the contact form (`hook_form_contact_message_form_alter`) |
| Content editor | role `content_editor`: landing pages, articles and tags in both languages, the main and footer menus, the site information; the address of their own pages, not the administration of all URL aliases. Every section and item has a *Published* checkbox: unpublished, it stays in the form and visitors do not see it |
| URL aliases | [Pathauto](https://www.drupal.org/project/pathauto): articles `/pisu/<title>` and `/writing/<title>`, tags `/pisu/stitek/<name>` and `/writing/tag/<name>`; the editor may change an alias; a changed title adds an alias and keeps the old one working |
| Contact form | spam protection by [Honeypot](https://www.drupal.org/project/honeypot) – the hidden field only: its time restriction would turn off the page cache of the home page, which shows the form; errors at the fields by the core module Inline Form Errors |
| Before the launch | the pre-launch gate `assets/prelaunch/` lets only listed addresses see the website, everybody else gets a page of its own with HTTP 503 – [deploy/README.md](deploy/README.md#before-the-website-opens) |

Unneeded parts of the portfolio recipe (case studies, technologies and their section types) are removed. The
Holmartis packages (`holmartis/drupal-*`, version `1.0.x-dev` until their first release) come from a path
repository, see [Local development](#local-development).

## Stack

| Part | Version |
|---|---|
| Drupal core | 11 (`drupal/core-recommended`) |
| PHP / database | PHP 8.5 (Apache), MariaDB 11.4 (`utf8mb4_unicode_ci`, `READ COMMITTED`) |
| Development | `drupal/core-dev` (PHPUnit, PHP_CodeSniffer with the Drupal standards, PHPStan with phpstan-drupal) |

Docker is used for local development only.

## Local development

Requirements: Docker. Nothing else is installed on the computer – PHP, Composer and Drush run in the `web`
container.
The local packages in `../../../HOLMARTIS/SourceCodes` are mounted read-only at `/packages` and installed from there by a
Composer path repository (symlinked, so changes in a package show at once). Before the project is pushed,
replace the path repository with the published packages.

```
docker/bin/init-secrets
docker compose up -d --build
docker compose exec web composer install
docker/bin/site-install
docker/bin/smoke-test
```

| What | Where |
|---|---|
| Site | http://adam-web.localhost:9080 |
| Admin login | `docker compose exec web drush uli` |
| Mail catcher (Mailpit) | http://localhost:8033 – every e-mail of the local site ends here |
| Database | `127.0.0.1:13314`, database and user `adam_web_dev`, password in `.secrets/db_password` |

| Script | Purpose |
|---|---|
| `docker/bin/init-secrets` | creates local secrets in `.secrets/` (git-ignored); keeps existing ones |
| `docker/bin/site-install` | **erases the local database** and installs the site from `config/sync`, then `drush deploy` and the interface translations – exactly the first deployment of a new environment; fails when the configuration then differs from `config/sync` (exit status 3: only the interface translations changed it) |
| `docker/bin/smoke-test` | languages, sitemap (required), placeholders `[DOPLNIT` on published pages (a warning), 404, host header protection, blocked PHP files, security headers, SVG compression, an image derivative created by the web server, configuration in sync, Mailpit |
| `docker/bin/checks` | `composer validate`, coding standards, static analysis, frontend and spelling checks, unit, kernel and functional tests (also run by the CI) |
| `docker/bin/site-check` | every page of the sitemap: links, SEO, redirects, page cache, W3C (Nu Html Checker), accessibility (axe-core); screenshots and their comparison |
| `docker/bin/lint-frontend` | ESLint, Stylelint and CSpell of the custom modules and themes with the configuration of Drupal core |
| `deploy/tests/run.sh` | tests of `deploy/deploy.sh` against a simulated hosting (no server is contacted) |

## Configuration

All configuration is exported to `config/sync` and versioned: change it locally, `drush config:export`, commit
the YAML with the code, deploy with `drush deploy`. Interface translations are imported with
`drush locale:check` and `drush locale:update` (`docker/bin/site-install` and every deployment run them).
After `locale:update` always check `drush config:status`: a translation of a string that is also configuration
(the label of a view or a field) is written into the active configuration of the default language – export it
and commit it with the translations, or the next deployment stops on the difference. `docker/bin/site-install`
fails with the list of such differences (exit status 3; the CI reports it as an error of its own, also when a new
community translation changes it for an unchanged commit); details in [deploy/README.md](deploy/README.md),
*Interface translations*.

| File | In git | Purpose |
|---|---|---|
| `web/sites/default/settings.php` | yes | shared settings, trusted hosts, includes |
| `web/sites/default/settings.docker.php` | yes | local Docker: database from Compose, secrets, local host names, verbose errors |
| `web/sites/default/settings.local.php` | **no** | the hosting: database credentials, hash salt |
| `assets/htaccess-prepend.txt` | yes | security headers and redirects, prepended to `web/.htaccess` by Composer scaffold |

## Quality checks

```
docker/bin/checks
docker/bin/smoke-test
docker/bin/site-check
deploy/tests/run.sh
```

| Check | What | Tools |
|---|---|---|
| `checks` | `composer validate`; coding standards (Drupal, DrupalPractice); PHPStan level 8 with the deprecation rules (also code that would block Drupal 12); ESLint, Stylelint and CSpell (`docker/bin/lint-frontend`); unit, kernel and functional tests of `web/modules/custom` | the `web` container; the tests run as the web server user (`www-data`, as functional tests need) with their own SQLite database in the container, never the site's database; the frontend tools run in a throwaway Node container |
| `smoke-test` | the running site: languages, sitemap, 404, trusted hosts, blocked PHP files, security headers, gzip of SVG, an image derivative created by the web server (a test image, removed afterwards; skipped without the Image module), `config:status`, Mailpit; placeholders of missing facts on the published pages as a warning | `curl`, Drush |
| `site-check` | every page of the sitemap (required; a sitemap index is followed) and the 404 page: status, canonical URL, hreflang with `x-default` (alternates only on this or a related site), links, images, scripts and stylesheets, sharing images, page cache, the redirects of `assets/htaccess-prepend.txt`; Nu Html Checker without errors and warnings; axe-core (WCAG 2.2 A and AA, best practices) at desktop and mobile size with JavaScript errors and failed requests | throwaway containers (Playwright with Chromium, Python, Nu Html Checker); results in `tmp/site-check/` |
| `deploy/tests/run.sh` | `deploy/deploy.sh` against a simulated hosting: first deployment (only into an empty folder and database), next deployment, refusals (another site, another repository, older commit, changed configuration, rsync other than rsync 3), a failed deployment and the one that finishes it, files that exist only on the server | a throwaway container without network |

Kernel tests install the real configuration from `config/sync` where a test needs it. Run as root, functional tests
fail on file permissions: `docker/bin/checks` prepares their folders for `www-data` and runs PHPUnit as that user.

`docker/bin/site-check` requests the pages by the site's own host name and port, as a browser on the computer does
(the Host header passes the trusted host patterns, the absolute URLs are the real ones): its container joins the
network of the stack and forwards the port to the `web` service.
Links to `https://holmartis.com`
are checked on its local copy (`related_sites` in
`.copier-answers.yml`) when that stack runs; otherwise they are only listed.

```
docker/bin/site-check --no-a11y                 # links and W3C only
docker/bin/site-check --pages /,/contact        # only some pages
docker/bin/site-check --shots                   # screenshots into tmp/site-check/shots
mv tmp/site-check/shots tmp/shots-before        # ... change the theme ...
docker/bin/site-check --baseline tmp/shots-before   # compare; differences in tmp/site-check/shots-diff
```

Words that the spelling check does not know but an extension uses on purpose go to `.cspell-project-words.txt` in
the extension; words of another language in a file to a `cspell:ignore` comment in that file.

## Deployment

`deploy/deploy.sh` – see [deploy/README.md](deploy/README.md), including the pre-launch gate
([Before the website opens](deploy/README.md#before-the-website-opens)).

## Template

Generated from the Copier template `holmartis/template-drupal-stack`; the answers and the template version
(`_commit`) are in `.copier-answers.yml` – never edit it by hand. Take over later changes of the template with
`copier update` in a clean working tree on a new branch, review the diff and resolve conflicts, then follow the
notes for the new version in the template's `UPGRADING.md` (rebuild the stack, run the checks, a clean install).

## Licence

Copyright © Adam Holoubek – proprietary, all rights reserved (`"license": "proprietary"` in `composer.json`).

- Drupal core, the contributed projects and every other package that Composer installs keep their own licences.
- Drupal modules and themes, the custom ones in `web/modules/custom` and `web/themes/custom` included, must be
  licensed under GPL-2.0-or-later whenever they are distributed (Drupal's licence); so are the settings files in
  `web/sites/default/`.
- The files generated from the template `holmartis/template-drupal-stack` – the Docker stack, the scripts in
  `docker/` and `deploy/`, the CI workflow and their documentation – are used under the licence of the template.
