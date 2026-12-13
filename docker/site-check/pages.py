"""HTTP checks of every page of the local website (docker/bin/site-check).

Pages: every URL of /sitemap.xml (a sitemap index is followed) and the 404
page. A missing sitemap, a sitemap without any <loc> and a sitemap index that
leads elsewhere are problems (then the front page of every language is checked
still). For each page:

- HTTP 200 (the 404 page: 404); the HTML is saved for the HTML checker;
- the canonical URL is the page itself; hreflang alternates for every language
  plus x-default, the alternate of the page's own language is the page, and
  every alternate (also those of the sitemap) answers 200 on this site or on
  the local copy of a related site (--map) – an alternate elsewhere is a
  problem and never requested;
- every link, image, script, stylesheet, icon and sharing image answers 200
  (redirects count as broken links); links to the production domain and to
  related sites (--map) are checked on their local copies; same-page anchors
  point to an existing id;
- the anonymous page cache: the second request of a page is a cache HIT.

Then every unconditional redirect of the redirect file (a RewriteRule with
R=3xx and a literal path, not preceded by RewriteCond) answers with its status
and target, and a target on this or a related site answers 200.

External links are listed, never requested. Exit code 0 = no problem found,
1 = problems, 2 = the site could not be checked.
"""

import argparse
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from html import unescape
from html.parser import HTMLParser

USER_AGENT = 'site-check'
NOT_FOUND_PATH = '/site-check-page-that-does-not-exist'


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Redirects are checked, not followed."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)
CACHE = {}


def get(url, fresh=False):
    """GET without following redirects: (status, headers, body)."""
    if url in CACHE and not fresh:
        return CACHE[url]
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    try:
        with OPENER.open(request, timeout=60) as response:
            result = (response.status, response.headers, response.read().decode('utf-8', 'replace'))
    except urllib.error.HTTPError as error:
        result = (error.code, error.headers, error.read().decode('utf-8', 'replace'))
    except (urllib.error.URLError, OSError) as error:
        result = (0, {}, str(error))
    if not fresh:
        CACHE[url] = result
    return result


class Page(HTMLParser):
    """Links, assets, ids, canonical URL and alternates of an HTML page."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.lang = None
        self.links, self.assets, self.ids = [], [], set()
        self.canonical, self.alternates = None, {}

    def handle_starttag(self, tag, attrs):
        a = {name: value or '' for name, value in attrs}
        if tag == 'html':
            self.lang = a.get('lang')
        if a.get('id'):
            self.ids.add(a['id'])
        if tag == 'a' and a.get('name'):
            self.ids.add(a['name'])
        if tag in ('a', 'area') and a.get('href'):
            self.links.append(a['href'])
        elif tag == 'link':
            rel = set(a.get('rel', '').lower().split())
            if 'canonical' in rel:
                self.canonical = a.get('href')
            elif 'alternate' in rel and a.get('hreflang'):
                self.alternates[a['hreflang']] = a.get('href')
            elif rel & {'stylesheet', 'icon', 'apple-touch-icon', 'manifest', 'preload', 'modulepreload'} and a.get('href'):
                self.assets.append(a['href'])
        elif tag == 'meta' and a.get('content'):
            if a.get('property', a.get('name', '')) in ('og:image', 'og:image:url', 'twitter:image'):
                self.assets.append(a['content'])
        elif tag in ('img', 'script', 'source', 'video', 'audio', 'iframe'):
            for name in ('src', 'poster'):
                if a.get(name):
                    self.assets.append(a[name])
            for part in a.get('srcset', '').split(','):
                if part.strip():
                    self.assets.append(part.strip().split()[0])


def slug(base, url):
    """File name of a page: its path, e.g. "cs_kontakt"; the front page "home"."""
    path = urllib.parse.urlsplit(url[len(base):] if url.startswith(base) else url).path
    return re.sub(r'[^A-Za-z0-9]+', '_', path).strip('_') or 'home'


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', required=True, help='local URL of the site, e.g. http://example.localhost:8080')
    parser.add_argument('--production', action='append', default=[], help='production URL of the site (repeatable)')
    parser.add_argument('--languages', required=True, help='language codes, the default first, e.g. en,cs')
    parser.add_argument('--map', action='append', default=[], help='PRODUCTION_URL=LOCAL_URL of a related site')
    parser.add_argument('--redirects', help='file with Apache RewriteRule redirects to check')
    parser.add_argument('--pages', help='only these paths, comma separated, e.g. /,/cs/kontakt')
    parser.add_argument('--out', required=True, help='output folder (pages.txt, html/)')
    args = parser.parse_args()

    base = args.base.rstrip('/')
    languages = [code for code in args.languages.split(',') if code]
    to_local = {prod.rstrip('/'): base for prod in args.production}
    for rule in args.map:
        prod, sep, local = rule.partition('=')
        if not sep:
            parser.error(f'--map expects PRODUCTION_URL=LOCAL_URL, got {rule}')
        to_local[prod.rstrip('/')] = local.rstrip('/')
    local_bases = {base, *to_local.values()}

    related = set()

    def localise(url):
        """The local URL of a URL on this or a related site, else None."""
        for local in local_bases:
            if url == local or url.startswith(local + '/'):
                return url
        for prod, local in to_local.items():
            if url == prod or url.startswith(prod + '/'):
                if local != base:
                    related.add(url)
                return local + url[len(prod):]
        return None

    problems, external, notes = [], set(), []

    def check_url(url, where):
        status = get(url)[0]
        if status != 200:
            problems.append(f'{status or "no response"} {url}  (on {where})')

    def check_alternate(href, where):
        """An hreflang alternate: requested on this or a related site, else a problem."""
        local = localise(href)
        if local:
            check_url(local, where if local == href else f'{where} [as {href}]')
        else:
            problems.append(f'hreflang alternate {href} is neither on this site nor on a related one  (on {where})')

    def is_sitemap(body):
        return re.search(r'<(urlset|sitemapindex)[\s>]', body) is not None

    def locs(xml):
        return [unescape(loc) for loc in re.findall(r'<loc>\s*([^<\s]+)\s*</loc>', xml)]

    status, _, sitemap = get(base + '/sitemap.xml')
    if status == 0:
        print(f'The site does not answer: {base} ({sitemap})')
        return 2
    has_sitemap = status == 200 and is_sitemap(sitemap)
    pages = []
    if has_sitemap:
        found, alternates = set(), set()
        sitemaps = [(base + '/sitemap.xml', sitemap)]
        seen = {base + '/sitemap.xml'}
        while sitemaps:
            url, xml = sitemaps.pop(0)
            if re.search(r'<sitemapindex[\s>]', xml):
                children = locs(xml)
                if not children:
                    problems.append(f'sitemap index without any <loc>: {url}')
                for child in children:
                    local = localise(child)
                    if not local or not local.startswith(base + '/'):
                        problems.append(f'sitemap {child} is not on this site  (sitemap index {url})')
                        continue
                    if local in seen:
                        continue
                    seen.add(local)
                    child_status, _, body = get(local)
                    if child_status != 200 or not is_sitemap(body):
                        problems.append(f'{child_status or "no response"} {local}, not a sitemap  (sitemap index {url})')
                        continue
                    sitemaps.append((local, body))
            else:
                urls = locs(xml)
                if not urls:
                    problems.append(f'sitemap without any page (no <loc>): {url}')
                found.update(urls)
                alternates.update(unescape(href) for href in
                                  re.findall(r'hreflang="[^"]+"\s+href="([^"]+)"', xml))
        for alternate in sorted(alternates):
            check_alternate(alternate, 'sitemap')
        pages = sorted(found)
        print(f'{len(pages)} pages in the sitemap' + (f' ({len(seen)} sitemap files)' if len(seen) > 1 else ''))
    else:
        problems.append(f'no sitemap: /sitemap.xml -> HTTP {status}'
                        + (', neither <urlset> nor <sitemapindex>' if status == 200 else ''))
        found = set()
    if not pages:
        pages = [base + '/'] + [f'{base}/{code}' for code in languages[1:]]
        notes.append('no page from the sitemap: the front pages of the languages are checked'
                     + ('' if has_sitemap else ', canonical and hreflang not'))
    if args.pages:
        wanted = {base + (path if path.startswith('/') else '/' + path) for path in args.pages.split(',') if path}
        wanted = {url if url != base else base + '/' for url in wanted}
        missing = wanted - found
        if has_sitemap and missing:
            problems.extend(f'not in the sitemap: {url}' for url in sorted(missing))
        pages = sorted(wanted)

    expected_langs = set(languages) | {'x-default'} if len(languages) > 1 else set()
    html_dir = os.path.join(args.out, 'html')
    os.makedirs(html_dir, exist_ok=True)
    listed, cache_headers, misses = [], 0, []
    not_found = base + NOT_FOUND_PATH

    for url in pages + [not_found]:
        is_404 = url == not_found
        if not url.startswith(base + '/') and url != base:
            problems.append(f'outside the local site: {url}  (sitemap)')
            continue
        status, headers, html = get(url)
        if status != (404 if is_404 else 200):
            problems.append(f'{status or "no response"} {url}  (expected {404 if is_404 else 200})')
            if not html or status == 0:
                continue
        name = '404' if is_404 else slug(base, url)
        with open(os.path.join(html_dir, name + '.html'), 'w', encoding='utf-8') as handle:
            handle.write(html)
        listed.append(f'{name}\t{url}')
        page = Page()
        page.feed(html)
        if has_sitemap and not is_404:
            if page.canonical != url:
                problems.append(f'canonical {page.canonical} on {url}')
            if expected_langs and set(page.alternates) != expected_langs:
                problems.append(f'hreflang {",".join(sorted(page.alternates)) or "none"} on {url}')
            if page.alternates and page.lang in page.alternates and page.alternates[page.lang] != url:
                problems.append(f'hreflang {page.lang} -> {page.alternates[page.lang]} on {url} (not the page itself)')
            for lang, href in sorted(page.alternates.items()):
                if not href.startswith(('http://', 'https://')):
                    problems.append(f'hreflang {lang} -> {href or "(empty)"} on {url}: not an absolute URL')
                else:
                    check_alternate(href, url)
        for href in page.links + page.assets:
            href = href.strip()
            if href.startswith(('mailto:', 'tel:', 'data:', 'javascript:', 'sms:')):
                continue
            if href.startswith('#'):
                if len(href) > 1 and urllib.parse.unquote(href[1:]) not in page.ids:
                    problems.append(f'anchor {href} missing on {url}')
                continue
            target = urllib.parse.urljoin(url, href).split('#')[0]
            local = localise(target)
            if local:
                check_url(local, url if local == target else f'{url} [as {target}]')
            elif target.startswith(('http://', 'https://')):
                external.add(target)
        if not is_404 and status == 200:
            again = get(url, fresh=True)[1]
            if again.get('X-Drupal-Cache'):
                cache_headers += 1
                if again.get('X-Drupal-Cache') != 'HIT':
                    misses.append(url)
    if cache_headers:
        problems.extend(f'page cache MISS on the second request: {url}' for url in misses)
    else:
        notes.append('no X-Drupal-Cache header: the page cache (page_cache module) is off')

    redirects = 0
    if args.redirects and os.path.exists(args.redirects):
        conditional = False
        with open(args.redirects, encoding='utf-8') as handle:
            for line in handle:
                line = line.strip()
                if line.startswith('RewriteCond'):
                    conditional = True
                    continue
                match = re.match(r'RewriteRule\s+\^((?:[A-Za-z0-9_~/-]|\\\.)*?)(/\?)?\$\s+(\S+)\s+\[([^\]]*)\]', line)
                if line.startswith('RewriteRule'):
                    was_conditional, conditional = conditional, False
                    if not match or was_conditional:
                        continue
                    path, target, flags = match.group(1).replace('\\.', '.'), match.group(3), match.group(4)
                    code = re.search(r'\bR(?:=(\d{3}))?\b', flags)
                    if not code or target == '-' or '$' in target or '%{' in target:
                        continue
                    expected = int(code.group(1) or 302)
                    redirects += 1
                    status, headers, _ = get(f'{base}/{path}')
                    location = headers.get('Location') if headers else None
                    if status != expected or location != target:
                        problems.append(f'redirect /{path}: {status} -> {location}, expected {expected} -> {target}')
                    local = localise(target)
                    if local:
                        check_url(local, f'redirect /{path}')
                    else:
                        external.add(target)

    with open(os.path.join(args.out, 'pages.txt'), 'w', encoding='utf-8') as handle:
        handle.write('\n'.join(listed) + '\n')

    print(f'pages checked: {len(listed)} (including the 404 page), URLs requested: {len(CACHE)}')
    print(f'redirects checked: {redirects}')
    if args.map:
        print(f'links to related sites, checked on their local copies: {len(related)}')
    for note in notes:
        print(f'note: {note}')
    if external:
        print(f'external links (not requested): {len(external)}')
        for url in sorted(external):
            print(f'   {url}')
    print(f'problems: {len(problems)}')
    for problem in problems:
        print(f'   {problem}')
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
