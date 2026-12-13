// Browser checks of the local website (docker/bin/site-check), in Chromium.
//
//   --a11y            axe-core (WCAG 2.0, 2.1 and 2.2 at levels A and AA, best
//                     practices) on every page at desktop (1440 × 900) and
//                     mobile (390 × 844) size, plus the JavaScript errors and
//                     failed requests of the pages
//   --shots DIR       full-page screenshots <name>-desktop.png, <name>-mobile.png
//   --baseline DIR    compares the screenshots with an earlier set: differing
//                     pixels are drawn into the images of --diff DIR
//
// Pages: --pages FILE with lines "<name><TAB><URL>" (written by pages.py).
// Before a check or a screenshot the page is scrolled to its end and back, so
// that content shown on scrolling is visible, with reduced motion.
// Exit code 0 = no finding, 1 = findings.
import { chromium } from 'playwright';
import { createRequire } from 'node:module';
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import pixelmatch from 'pixelmatch';
import { PNG } from 'pngjs';

const { values: args } = parseArgs({
  options: {
    pages: { type: 'string' },
    a11y: { type: 'boolean', default: false },
    shots: { type: 'string' },
    baseline: { type: 'string' },
    diff: { type: 'string' },
    workers: { type: 'string', default: '4' },
  },
});
if (!args.pages || (!args.a11y && !args.shots)) {
  console.error('usage: browser.mjs --pages FILE [--a11y] [--shots DIR [--baseline DIR --diff DIR]]');
  process.exit(2);
}

const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa', 'best-practice'];
const VIEWPORTS = [
  ['desktop', { viewport: { width: 1440, height: 900 } }],
  ['mobile', { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true }],
];
const axeSource = createRequire(import.meta.url)('axe-core').source;
const pages = readFileSync(args.pages, 'utf8').split('\n').filter(Boolean).map((line) => line.split('\t'));
if (args.shots) {
  mkdirSync(args.shots, { recursive: true });
}

const violations = new Map();
const pageErrors = [];
let views = 0;

async function prepare(page, url) {
  const response = await page.goto(url, { waitUntil: 'networkidle', timeout: 60000 });
  await page.evaluate(async () => {
    const step = Math.max(200, Math.floor(window.innerHeight / 2));
    for (let y = 0; y < document.documentElement.scrollHeight; y += step) {
      window.scrollTo(0, y);
      await new Promise((resolve) => { setTimeout(resolve, 60); });
    }
    window.scrollTo(0, 0);
    await document.fonts.ready;
  });
  await page.waitForLoadState('networkidle');
  await page.waitForTimeout(300);
  return response;
}

async function visit(context, label, name, url) {
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(`JavaScript error: ${error.message}`));
  page.on('console', (message) => {
    // Failed resources are reported by the response handler below.
    if (message.type() === 'error' && !message.text().startsWith('Failed to load resource')) {
      errors.push(`console error: ${message.text()}`);
    }
  });
  page.on('response', (response) => {
    if (response.status() >= 400 && response.url() !== url) {
      errors.push(`HTTP ${response.status()} ${response.url()}`);
    }
  });
  page.on('requestfailed', (request) => {
    const reason = request.failure()?.errorText ?? '';
    if (reason !== 'net::ERR_ABORTED') {
      errors.push(`request failed: ${request.url()} ${reason}`);
    }
  });
  try {
    await prepare(page, url);
    if (args.a11y) {
      await page.addScriptTag({ content: axeSource });
      const result = await page.evaluate((tags) => window.axe.run(document, { runOnly: { type: 'tag', values: tags } }), AXE_TAGS);
      for (const violation of result.violations) {
        const key = `${violation.id} (${violation.impact})`;
        if (!violations.has(key)) {
          violations.set(key, { help: violation.help, views: [], nodes: new Set() });
        }
        const entry = violations.get(key);
        entry.views.push(`${label} ${url}`);
        violation.nodes.slice(0, 3).forEach((node) => entry.nodes.add(`${node.target.join(' ')} :: ${(node.failureSummary || '').split('\n')[1] || ''}`.trim()));
      }
      errors.forEach((error) => pageErrors.push(`${label} ${url}: ${error}`));
    }
    if (args.shots) {
      await page.screenshot({ path: join(args.shots, `${name}-${label}.png`), fullPage: true, animations: 'disabled', caret: 'hide' });
    }
  }
  catch (error) {
    pageErrors.push(`${label} ${url}: ${error.message.split('\n')[0]}`);
  }
  finally {
    views++;
    await page.close();
  }
}

const browser = await chromium.launch();
for (const [label, options] of VIEWPORTS) {
  const context = await browser.newContext({ ...options, deviceScaleFactor: 1, reducedMotion: 'reduce', bypassCSP: true });
  const queue = [...pages];
  const worker = async () => {
    for (let next = queue.shift(); next; next = queue.shift()) {
      await visit(context, label, next[0], next[1]);
    }
  };
  await Promise.all(Array.from({ length: Math.max(1, Number(args.workers)) }, worker));
  await context.close();
}
await browser.close();

let findings = 0;
console.log(`page views: ${views} (${pages.length} pages × ${VIEWPORTS.length} sizes)`);
if (args.a11y) {
  console.log(`accessibility violations (axe-core ${createRequire(import.meta.url)('axe-core').version}): ${violations.size} rules`);
  for (const [key, entry] of violations) {
    console.log(`\n${key}: ${entry.help} – ${entry.views.length} page views`);
    entry.views.slice(0, 5).forEach((view) => console.log(`    ${view}`));
    [...entry.nodes].slice(0, 6).forEach((node) => console.log(`    node: ${node}`));
  }
  findings += violations.size;
}
console.log(`\npage errors: ${pageErrors.length}`);
pageErrors.slice(0, 50).forEach((error) => console.log(`    ${error}`));
findings += pageErrors.length;

function crop(png, width, height) {
  if (png.width === width && png.height === height) {
    return png.data;
  }
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    png.data.copy(data, y * width * 4, y * png.width * 4, (y * png.width + width) * 4);
  }
  return data;
}

if (args.shots && args.baseline) {
  mkdirSync(args.diff, { recursive: true });
  const differences = [];
  const current = readdirSync(args.shots).filter((file) => file.endsWith('.png')).sort();
  for (const file of current) {
    const before = join(args.baseline, file);
    if (!existsSync(before)) {
      differences.push(`${file}: new (not in the baseline)`);
      continue;
    }
    const a = PNG.sync.read(readFileSync(before));
    const b = PNG.sync.read(readFileSync(join(args.shots, file)));
    const width = Math.min(a.width, b.width);
    const height = Math.min(a.height, b.height);
    const diff = new PNG({ width, height });
    const pixels = pixelmatch(crop(a, width, height), crop(b, width, height), diff.data, width, height, { threshold: 0.1 });
    const size = a.width === b.width && a.height === b.height ? '' : `, size ${a.width}×${a.height} -> ${b.width}×${b.height}`;
    if (pixels || size) {
      differences.push(`${file}: ${pixels} differing pixels${size}`);
      writeFileSync(join(args.diff, file), PNG.sync.write(diff));
    }
  }
  for (const file of readdirSync(args.baseline).filter((name) => name.endsWith('.png')).sort()) {
    if (!current.includes(file)) {
      differences.push(`${file}: missing now (only in the baseline)`);
    }
  }
  console.log(`\nscreenshots compared with the baseline: ${current.length}, different: ${differences.length}`);
  differences.forEach((line) => console.log(`    ${line}`));
  findings += differences.length;
}
else if (args.shots) {
  console.log(`\nscreenshots: ${readdirSync(args.shots).filter((file) => file.endsWith('.png')).length}`);
}
process.exit(findings ? 1 : 0);
