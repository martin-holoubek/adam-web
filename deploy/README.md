# Deployment to shared hosting

The website runs on shared hosting with SSH and PHP 8.5 (no Docker): the committed
tree is uploaded with `rsync`, then `composer install --no-dev` and `drush deploy` run on the server.
The hosting may be shared with other domains of the owner – touch only `~/adam-web` and the folders
of the website's domains.

| Path on the server | Content |
|---|---|
| `~/adam-web/` | the project (code, `vendor/`, `config/`) – outside any public folder |
| `~/adam-web/web/` | Drupal web root (the domain's `public_html` is a symlink to it) |
| `~/adam-web-backups/` | database and file backups made before every update (and before a failed first deployment is finished) |

Drush runs only through `deploy/drush.sh`, which puts the right PHP first in `PATH` (Drush starts its
sub-processes with `/usr/bin/env php`, so `php8.5 vendor/bin/drush` alone is not enough), e.g.
`ssh adam-web bash adam-web/deploy/drush.sh status`. If the remote shell is not bash (e.g. fish),
run commands through `bash -c '…'` and quote the whole remote command once more for ssh.

`deploy/deploy.sh` needs **rsync 3** on the computer (samba rsync, e.g. `brew install rsync`, first in `PATH`):
the `/usr/bin/rsync` of macOS is openrsync, which ignores the filter rules of the upload – the script refuses
it. The upload never touches `deploy/rsync-exclude.txt` (not uploaded, never deleted) and never deletes
`deploy/rsync-protect.txt` (files that exist only on the server: Composer scaffold such as `web/index.php` and
`web/.htaccess`, uploaded and private files); the other files ignored by git are kept by the filter rule of
`.gitignore`.

## First deployment

1. **Database** – create a MariaDB database and user in the hosting administration (utf8mb4,
   `utf8mb4_unicode_ci`). The database must have no table: the install refuses any other.
2. **Settings** – on the server create `~/adam-web/web/sites/default/settings.local.php` from
   `deploy/settings.local.php.example` (database, `hash_salt`, private temporary folder, optionally the e-mail for
   security update notifications). Type the password by hand; never commit it. Apart from this file (and the
   private `tmp/` that the script creates) the folder must be empty or missing. **Before the website opens**
   keep the pre-launch gate of the example in the file with the owner's public IP address – see
   [Before the website opens](#before-the-website-opens).
3. **Dry run** – `deploy/deploy.sh --first` checks that `~/adam-web` is missing or holds nothing but
   `web/sites/default/settings.local.php` and `tmp/`, and shows what would be uploaded; nothing changes. Any
   other file – e.g. another website deployed there by other means – stops it, with the list of what was found.
4. **Deploy** – `deploy/deploy.sh --first --yes` makes the same check, records the deployment as unfinished
   (`DEPLOYING_REVISION`), uploads the committed tree (`git archive`) and runs `composer install --no-dev`. Then it
   stops unless Drupal does not bootstrap there and the database has no table (`drush sql:query`; a failed query
   stops it too) – only then `drush site:install --existing-config` (random admin password, neither printed nor on
   a command line), `drush deploy` (its deploy hooks create the initial content) and the interface translations;
   at the end it writes `DEPLOYED_REVISION`. If it stops half way, fix the cause and run it again – see *A failed
   first deployment*.
5. **Admin password** – set in an interactive terminal; the password is typed without echo and never appears
   on a command line, in the shell history or in a log:
   `ssh -t adam-web bash adam-web/deploy/set-password.sh admin`
6. **PHP limits** – `web/.user.ini` sets `max_input_vars = 10000` (large page forms) and hides PHP errors from
   visitors; check *Reports → Status report → PHP*. Then `chmod 440` the settings file and check the site still
   loads (if not, PHP runs as another user: back to `444`).
7. **Domain** – point the domain's `public_html` to `~/adam-web/web` (symlink), certificates (Let's
   Encrypt) in the hosting administration, then choose the canonical host (with or without `www`) and add the
   redirect of the other one to `assets/htaccess-prepend.txt`.
8. **Cron** – an hourly job in the hosting administration with the full path of PHP and the site URI:
   `PHP=<full path of php8.5> bash ~/adam-web/deploy/drush.sh --uri=https://adam.holoubek.com --quiet cron`;
   once it runs, uninstall Automated Cron locally and deploy the configuration.
9. **Monitoring** – an external uptime monitor and the security update e-mail (step 2); while the
   pre-launch gate is on, the monitor sees HTTP 503.

## Before the website opens

The website may run on the hosting before it opens to everybody: `settings.local.php` on the server calls the
pre-launch gate `assets/prelaunch/gate.php` with the client addresses that see it (IPv4 or IPv6, single
addresses or CIDR ranges). Everybody else gets `assets/prelaunch/prelaunch.html` – a page of its own, without
scripts and without requests to other servers – with HTTP 503, `Retry-After` and `noindex`, so search engines
treat it as temporary. The addresses stay in `settings.local.php` and never go into the repository.

- **Behind the gate:** every PHP entry point that loads `settings.php` – the pages, the administration and
  the login, `sitemap.xml`, the feeds. **Not behind it:** Drush and the cron job (command line) and the files
  the web server serves itself: theme assets and uploaded files (their addresses are not published anywhere
  while the pages are closed). `.htaccess` refuses the initial content of the site module
  (`modules/custom/*/content/`), the text files of core, modules and themes, `core/install.php` and
  `update.php` in any case.
- **Fails closed:** an empty list, an invalid address or a missing page file lets nobody in.
- **Check after step 7:** from the allowed address the website loads; from another network (a phone on
  mobile data with Wi-Fi off) the pre-launch page shows. PHP must see the real client address
  (`REMOTE_ADDR`): behind a proxy that hides it, everybody gets the page. When the domain has an IPv6
  address (AAAA) and the home network IPv6 too, the browser connects over IPv6 – add the IPv6 range of
  the home network (`/64`).
- **Open the website:** delete the two lines of the gate from `settings.local.php` – no deployment needed –
  and check the website from another network.

## A failed first deployment

`deploy/deploy.sh --first --yes` records the deployment as unfinished (`DEPLOYING_REVISION`, the full hash of the
commit) before it uploads anything, and removes the record only at its last step. If it stops, fix the cause and
run `deploy/deploy.sh --first --yes` again, with the same commit or a later one (one that contains it; another
commit stops before the upload). A deployment without `--first` stops until the first one has finished. The
repeated first deployment

- installs the site if the failed one stopped before the install (e.g. the database had tables, or
  `composer install` failed) – only into a database without tables, as the first time;
- skips the install if the failed one installed the site and a later step failed (`drush deploy`, the interface
  translations, `cache:rebuild`, the file permissions): it backs up the database and the uploaded files into
  `~/adam-web-backups` as before every update, runs the remaining steps and writes `DEPLOYED_REVISION`.
  `drush deploy` imports `config/sync` as at the first attempt: a change made in the administration of the
  half-deployed site in the meantime is overwritten (the backup keeps it) – unlike later deployments, the first
  one does not compare the configuration first.

When a first deployment stops on the server, the script says which case it left: the database records the
unfinished first deployment (the repeat skips the install), or the install itself failed half way, or its record
could not be written after the install – then a repeat stops at the installed database, and the way on is
*Starting again from an empty database* (below).

It skips the install only when all of this holds; otherwise it stops before the install with "Drupal is already
installed in this database", and the database stays as it is:

- `DEPLOYING_REVISION` holds the full hash of a commit of this repository, and `DEPLOYED_REVISION` is missing;
- Drupal bootstraps with the site UUID of `config/sync/system.site.yml`;
- the database records the unfinished first deployment that the folder records: the state value
  `deploy.unfinished_first_deployment` holds the same full hash as `DEPLOYING_REVISION`. It is written right after
  `drush site:install` and deleted at the very end, once `DEPLOYED_REVISION` is written (every later deployment
  deletes a leftover one too). A repeat with a later commit leaves both records as they are until it reaches the
  installed site, then moves both to its commit, the database first; if it stops between the two, repeating it with
  the same commit finishes it.

Another site never has that record, and a database whose record names another commit than the folder (e.g. the
database of another unfinished first deployment, or a record left behind) does not pass. The record ties the
database to a commit, not to one folder, though: a copy of the database of an unfinished first deployment has the
record too, and in a folder whose `DEPLOYING_REVISION` names the same commit it would be finished like the original
(after the backup): never point another folder's `settings.local.php` at such a copy. A finished site has no record – every
deployment deletes it; only if that failed (the script warns) does the database keep it until the next deployment.

If Drupal bootstraps but the check itself fails (`drush php:eval`, e.g. Drush or PHP does not run there), it stops
with "the check of the site in it failed" and Drush's error, and changes nothing. That says nothing about which site
the database holds: fix the cause and repeat – never drop tables because of it.

### Starting again from an empty database

Only for a first deployment that never finished, after the script said that the install failed half way or that its
record could not be written – a repeat then stops with "Drupal is already installed in this database" ("installed by
the first deployment of: no record") or "The database is not empty". Never

- when `~/adam-web/DEPLOYED_REVISION` exists: the site is deployed – deploy without `--first`;
- when the site UUID that the script shows differs from `config/sync/system.site.yml`: the database holds another
  site;
- when the check of the site failed (above): fix its cause instead;
- unless it is certain that the database is the new site's, created for it in step 1 of *First deployment*, and holds
  nothing else (nothing entered in the administration since).

1. check which database `web/sites/default/settings.local.php` points to
   (`ssh adam-web bash adam-web/deploy/drush.sh status --fields=db-name,db-hostname`);
2. back it up: `ssh adam-web 'mkdir -p ~/adam-web-backups && chmod 700 ~/adam-web-backups && bash adam-web/deploy/drush.sh sql:dump --gzip --result-file=$HOME/adam-web-backups/before-sql-drop.sql'`;
3. drop its tables: `ssh -t adam-web bash adam-web/deploy/drush.sh sql:drop` (it asks for confirmation);
4. `deploy/deploy.sh --first --yes`.

## Next deployments

Merge the pull request, update `main`, then `deploy/deploy.sh` (dry run) and `deploy/deploy.sh --yes`:

1. stop unless `~/adam-web` holds this very site (see below) and its configuration equals the deployed
   `config/sync` – a change made in the administration would be overwritten. A configuration that differs is
   compared once more, item by item (its language overrides too), with `config/sync` of the commit being
   deployed: for that, `config/sync` of the commit is copied into the private `~/adam-web/tmp/` and
   removed again, and Drupal compares it on the server as `drush config:status` does. What already equals the
   commit passes (its import changes nothing); only what differs from both stops the deployment. So make the
   same change locally, `drush config:export` and commit it (`drush config:get <name>` on the server shows its
   value), then deploy that commit – or undo the change in the administration (never a translation, see
   *Interface translations*). If the comparison fails, the deployment stops too. The dry run makes the same
   checks (the copy in `tmp/` included; nothing else on the server changes);
2. back up the database (last 10) and the uploaded files (last 5), record the deployment as unfinished
   (`DEPLOYING_REVISION`), maintenance mode on;
3. upload, `composer install --no-dev`, `drush deploy` (database updates, configuration import, cache rebuild,
   deploy hooks), interface translations, maintenance mode off, `DEPLOYED_REVISION` written and the record of the
   unfinished deployment removed;
4. the record of an unfinished first deployment (*A failed first deployment*) deleted from the database, if any.
   If Drush fails there, the script warns and still ends successfully – the site is deployed; the next deployment
   deletes the record, or `ssh adam-web bash adam-web/deploy/drush.sh state:delete deploy.unfinished_first_deployment`.

The **content lives on the server** (database and `web/sites/default/files`); a deploy never overwrites it.

Placeholders of missing facts (`[DOPLNIT…`) in the deployed commit are reported as a warning before every
deployment; they do not stop it. `docker/bin/smoke-test` lists the local pages that show them.

## Interface translations

Every deployment imports the interface translations after `drush deploy`: `drush locale:check` and
`drush locale:update` (Drupal core and the projects from localize.drupal.org, and the `.po` files of the custom
modules and themes). They are not configuration – but a translation of a string that is also configuration
(e.g. the label of a view or a field) is written by `locale:update` into the active configuration of the default
language, or into a language override of it (e.g. the translation of a module's setting). The next deployment
would then stop on that difference (*Next deployments*, step 1).

The translated configuration therefore belongs to `config/sync` (`config/sync/language/<language>/`). One that is
missing there does not stay: the next `drush config:import` deletes the language override, and Drupal core
(Locale) then keeps the **source text as a customised translation** of its strings, which `drush locale:update`
never replaces – the site shows them untranslated. Exported after that, the configuration would carry the source
text as the translation.

- **Locally, before the commit:** `docker/bin/site-install` checks it. Right after the installer – which
  imports the same translations – it stops when a language override is missing from `config/sync` or differs from
  it, and lists them; at that moment the site holds the translations of the `.po` files. Export them
  (`docker compose exec web drush config:export --yes`), keep only the listed files in `config/sync/language/`,
  commit them with the translations and run `docker/bin/site-install` again. After `drush deploy` the whole
  configuration must equal `config/sync` (a difference there is the project's own, exit status 1). After
  `drush locale:update` it compares it once more; a difference that only the translations made ends with
  **exit status 3**, the list and the YAML difference – export it, check that no translation equals the source
  text, and commit it; `docker/bin/smoke-test` checks it as well.
- **In the CI:** the translations come from localize.drupal.org at the time of the run, so a community
  translation published since `config/sync` was exported fails the install step even for an unchanged commit.
  The workflow reports exit status 3 as an error of its own ("New interface translations change the
  configuration"), and the log shows the difference; the run still fails, as a deployment would change the
  configuration on the server the same way. Run `docker/bin/site-install` locally – it gets the same
  translations – export, check and commit, as above. The translations are not pinned on purpose: the site and
  every deployment take the current community translations; pinning them would need the `.po` files in git and
  a workflow to refresh them.
- **On the server:** after the translations `deploy.sh` compares the configuration once more and warns (the site
  is deployed) when they changed it – e.g. a new community translation published since the local install. The
  next deployment stops on that difference until its commit contains the same configuration: repeat
  `docker/bin/site-install` locally (it imports the same translations), export, commit and deploy that commit –
  the check accepts configuration that already equals the deployed commit (*Next deployments*, step 1). Do not
  export the configuration on the server, and do not undo the translation there: Drupal would keep the source
  text as a customised translation (above).

## A failed deployment

If a step fails, the site may stay in maintenance mode – the script says so. Fix the cause and deploy the same
commit (or a later one, e.g. with the fix) again; that finishes the deployment. Or roll back (below).

A failure between the upload and the configuration import leaves the new `config/sync` on the server, but the
old active configuration, so the configuration differs. `DEPLOYING_REVISION` records the commit that did not
finish; while it exists, the next deployment

- must deploy that commit or a later one (one that contains it) – otherwise it stops;
- expects the differences in the configuration that the unfinished deployment changes (every configuration file
  changed between `DEPLOYED_REVISION` and `DEPLOYING_REVISION`, a renamed one by its old and its new name) and
  imports them;
- stops on any other difference that the deployed commit does not contain either (compared as in *Next
  deployments*, step 1): a change made in the administration in the meantime. Do **not** run
  `drush config:export` on the server and commit the result – the active configuration still holds the state
  before the unfinished deployment, and committing it would revert that deployment. Repeat only the change
  locally and commit it, or undo it in the administration, then deploy again. Do not run `drush config:import`
  on the server by hand either: `drush deploy` runs the database updates first.

The expected differences are configuration names (as `drush config:status` lists them), so a translation of a
configuration counts as the configuration itself; the comparison with the deployed commit works item by item.

If Drush itself does not run after the failure (e.g. `composer install` stopped half way), the check of the
target stops ("Drush does not run there"): repair that on the server first – `composer install --no-dev` in
`~/adam-web` with PHP 8.5 first in `PATH`, as `deploy.sh` runs it – then deploy again.

## Which site is in the folder

Before anything is uploaded, every deployment after the first checks that the folder on the server holds this
site, and stops otherwise without changing anything:

| Check | Stops when |
|---|---|
| `DEPLOYED_REVISION` | missing (the folder was not deployed by this script, or its first deployment did not finish – then repeat it with `--first`, see *A failed first deployment*) |
| the revision in it | is not the full hash of a commit of this repository (another site; a branch name, a tag or an abbreviated hash never counts), or not an ancestor of the deployed commit (older or diverged code) |
| the site UUID (`drush php:eval`) | differs from `uuid` in `config/sync/system.site.yml` |
| `DEPLOYING_REVISION` (only after a failure) | is not the full hash of a later commit of this repository, or the deployed commit does not contain it (see *A failed deployment*) |

Two sites built from the same configuration share the site UUID; the revision check tells them apart. The first
deployment has its own check (see *First deployment*): it never deploys into a folder that holds another website.
The checks are tested against a simulated hosting by `deploy/tests/run.sh` (a throwaway container without network;
no server is contacted).

## Rollback

1. code – `git revert <commit>`, merge, then `deploy/deploy.sh --yes` (deploying an older commit is refused:
   database updates cannot be undone by older code). After a failed deployment the revert commit contains the
   failed one, so it is accepted (see *A failed deployment*);
2. database, only if needed – on the server:
   `gunzip -c ~/adam-web-backups/<file>.sql.gz | bash ~/adam-web/deploy/drush.sh sql:cli`, then `drush cr`;
3. files, only if needed – `cd ~/adam-web/web/sites/default && tar -xzf ~/adam-web-backups/<file>.tar.gz`.

## Checks after a deployment

```
curl -sI https://adam.holoubek.com/ | head -1
curl -s https://adam.holoubek.com/ | grep -o '<link rel="canonical"[^>]*>'
```

The canonical URL must start with `https://`; if it does not, the hosting terminates HTTPS in a proxy – set
`reverse_proxy` in `settings.local.php` (see the example file).
