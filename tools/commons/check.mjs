#!/usr/bin/env node
// Builds the commons pages from sample.json, which holds unsafe text on purpose, and checks them in a
// real browser: node tools/commons/check.mjs (needs playwright, like tools/web-dev/smoke.mjs).
// With a folder, node tools/commons/check.mjs --shots <folder>, it also saves pictures of the pages to look at.
import { execFileSync } from 'node:child_process';
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright');
const here = name => fileURLToPath(new URL(name, import.meta.url));
const out = mkdtempSync(join(tmpdir(), 'commons-'));
let failed = 0;
const check = (name, ok) => { console.log(ok ? 'ok  ' : 'FAIL', name); if (!ok) failed++; };
const read = path => readFileSync(join(out, path), 'utf8');
let browser;
try {
  cpSync(here('../../web/'), out, { recursive: true });
  execFileSync(process.execPath, [here('build.mjs'), out, '--from', here('sample.json')], { stdio: 'inherit' });
  check('a safe picture is drawn, an unsafe one is not', existsSync(join(out, 'commons/four-chairs-0a1b2c/picture.png')) && !existsSync(join(out, 'commons/scene-1-0d0e0f/picture.png')));

  browser = await chromium.launch();
  const page = await (await browser.newContext()).newPage();
  const errors = [], reports = [];
  page.on('pageerror', e => errors.push(e.message));
  page.on('dialog', d => { errors.push('dialog'); d.dismiss(); });
  await page.route('**/*', route => {
    const url = new URL(route.request().url());
    if (url.pathname.endsWith('/rpc/commons_report')) {
      if (route.request().method() === 'POST') reports.push(route.request().postDataJSON());
      return route.fulfill({ status: 200, headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' }, body: '' });
    }
    if (url.hostname !== 'slowclaw.social') return route.abort();
    const file = join(out, url.pathname.endsWith('/') ? url.pathname + 'index.html' : url.pathname);
    const type = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.png': 'image/png', '.svg': 'image/svg+xml', '.jpg': 'image/jpeg', '.json': 'application/json' }[extname(file)];
    return existsSync(file) ? route.fulfill({ body: readFileSync(file), contentType: type || 'text/plain' }) : route.fulfill({ status: 404, body: '' });
  });

  await page.goto('https://slowclaw.social/commons/');
  check('the list is newest first', (await page.locator('.pieces h2').allInnerTexts()).join('|') === 'Four chairs & a "page"|Scene 1|The empty shelf|One page each');
  await page.click('.pieces h2 a >> nth=0');
  check('a piece shows its text as text', /<script>alert\(1\)<\/script>/.test(await page.locator('.piece').innerText()) && (await page.locator('.piece b').count()) === 0);
  check('it links to where else it is published', (await page.locator('.piece footer a[href="https://example.com/four-chairs"]').count()) === 1);
  await page.click('.report summary');
  await page.selectOption('.report select', 'spam');
  await page.click('.report button');
  await page.waitForSelector('text=It will be reviewed');
  check('a report is sent for this piece', reports[0]?.p_piece === 'four-chairs-0a1b2c' && reports[0]?.p_reason === 'spam');

  await page.goto('https://slowclaw.social/commons/scene-1-0d0e0f/');
  check('a film has a player', /\/commons-film\/scene-1-0d0e0f\.mp4$/.test(await page.locator('.piece video').getAttribute('src')));
  await page.goto('https://slowclaw.social/commons/one-page-each-0f0e0d/');
  const card = page.locator('.piece img.card');
  check('a quote card is its upright picture, described by its words', (await card.getAttribute('alt')) === 'Bring the page you would save from a fire.'
    && (await card.evaluate(im => im.naturalWidth + 'x' + im.naturalHeight)) === '1080x1350' && (await page.locator('.piece > p').count()) === 1);
  // painting.jpg is plain red.
  check('a painted picture is drawn, and the page does not name its file', (await card.evaluate(im => {
    const c = Object.assign(document.createElement('canvas'), { width: 1080, height: 1350 }).getContext('2d');
    c.drawImage(im, 0, 0);
    const [r, g, b] = c.getImageData(1070, 1340, 1, 1).data;
    return r > 180 && g < 70 && b < 60;
  })) && !/picture:|data:image/.test(read('commons/one-page-each-0f0e0d/index.html')));
  await page.goto('https://slowclaw.social/commons/collections/a-short-book/');
  check('a book lists its chapters in its own order', (await page.locator('.chapters a').allInnerTexts()).join('|') === 'The empty shelf|Four chairs & a "page"');
  check('a book has its cover, and its words stay text', (await page.locator('.cover img').evaluate(im => im.naturalWidth)) > 0 && /A <i>short<\/i> book/.test(await page.locator('.cover h1').innerText()));
  await page.click('.start');
  check('reading starts at the first chapter and goes on to the next', /The empty shelf/.test(await page.locator('h1').innerText()));
  const slides = page.locator('.piece .slides img');
  check('a slideshow shows all its pictures, described by their words', (await slides.evaluateAll(all => all.map(im => im.alt).join('|'))) === 'Slide 1 of 3. A shelf|Slide 2 of 3. Nobody "reads" <b>|Slide 3 of 3. The end'
    && existsSync(join(out, 'commons/the-empty-shelf-0b0b0b/slide-3.png')) && !existsSync(join(out, 'commons/one-page-each-0f0e0d/slide-2.png')));
  await page.click('.slide-on');
  await page.waitForFunction(() => document.querySelector('.slide-count').textContent === '2/3');
  check('it can be turned, and the next picture is there', await slides.nth(1).evaluate(async im => { await im.decode(); return im.naturalWidth === 1080; }));
  await page.click('.turn .next');
  check('the last chapter leads back to the book', /Four chairs/.test(await page.locator('h1').innerText())
    && (await page.locator('.turn a[rel=prev]').count()) === 1 && (await page.locator('.turn a.next').count()) === 0
    && (await page.locator('.turn a[href="/commons/collections/a-short-book/"]').count()) === 1);
  check('a collection without a safe cover has a plain one, an empty one no page', !existsSync(join(out, 'commons/collections/a-short-film/cover.png'))
    && !existsSync(join(out, 'commons/collections/nothing-yet/index.html')));
  await page.goto('https://slowclaw.social/commons/');
  await page.click('h2 a[href="/commons/clips/"]');
  check('clips have a page of their own, and play there', /\/commons-film\/scene-1-0d0e0f\.mp4$/.test(await page.locator('.clips video').getAttribute('src'))
    && (await page.locator('.clips a').getAttribute('href')) === '/commons/scene-1-0d0e0f/');
  await page.goto('https://slowclaw.social/commons/');
  await page.click('a[href="/commons/picture-stories/"]');
  check('picture stories have a page of their own', (await page.locator('.pieces h2').allInnerTexts()).join('|') === 'The empty shelf' && /Picture story/.test(await page.locator('.pieces li').innerText()));
  await page.goto('https://slowclaw.social/commons/by/user-a/');
  check('an author page shows books as covers, then single pieces', (await page.locator('.shelf li').count()) === 1
    && (await page.locator('.pieces h2').allInnerTexts()).join('|') === 'One page each');
  await page.goto('https://slowclaw.social/commons/by/user-b/');
  check('unsafe links are left out', (await page.locator('a[href^="javascript"]').count()) === 0 && !/javascript:/.test(read('commons/scene-1-0d0e0f/index.html')));

  await page.goto('https://slowclaw.social/commons/');
  check('the commons shows the newest finds', (await page.locator('.small-finds li').count()) === 3);
  await page.click('header a[href="/commons/finds/"]');
  check('finds are cards, without unsafe ones', (await page.locator('.find h2').allInnerTexts()).slice(0, 3).join('|') === 'They whistle whole <b>sentences</b>|A rule meant for helping was used to hurt|Older card 1'
    && (await page.locator('.find b, .find i, .find script').count()) === 0);
  check('a find links to its source', (await page.locator('.source-line').first().getAttribute('href')) === 'https://example.com/whistles?a=1&b=2'
    && (await page.locator('.source-line').first().innerText()).includes('Example Review · User C · Article · 9 min read · Oct 2025'));
  const story = page.locator('.find .slides').first();
  await story.locator('.slide-on').click();
  await page.waitForFunction(() => document.querySelector('.slide-count').textContent === '2/3');
  check('its slides turn and are drawn', await story.locator('img').nth(1).evaluate(async im => { await im.decode(); return im.naturalWidth > 0; }));
  check('no player before a tap', (await page.locator('iframe').count()) === 0);
  await page.click('.still');
  check('a video plays in its card, from its place', /youtube-nocookie\.com\/embed\/abcdefghijk\?.*start=65$/.test(await page.locator('.find .video iframe').getAttribute('src')));
  await page.click('.pages a[rel=next]');
  check('earlier finds are on the next page', (await page.locator('.find h2').allInnerTexts()).join('|') === 'Older card 19|Older card 20');
  await page.goto('https://slowclaw.social/commons/finds/whistles-0a0a0a/');
  check('a find has a page to share, with a preview', /They whistle/.test(await page.locator('h1').innerText()) && existsSync(join(out, 'commons/finds/whistles-0a0a0a/picture.png'))
    && (await page.locator('.small-finds li').count()) === 3);
  check('unsafe finds have no page', !existsSync(join(out, 'commons/finds/unsafe-0c0c0c')) && !existsSync(join(out, 'commons/finds/bad-link-0d0d0d')));

  for (const file of ['commons/finds/feed.xml', 'commons/feed.xml', 'commons/by/user-a/feed.xml', 'sitemap.xml']) {
    const wrong = await page.evaluate(text => new DOMParser().parseFromString(text, 'application/xml').querySelector('parsererror')?.textContent, read(file));
    check(file + ' is valid XML', !wrong);
  }
  check('the sitemap lists every page', (read('sitemap.xml').match(/<loc>/g) || []).length === 36);

  await page.goto('https://slowclaw.social/');
  check('the front page shows what is new', (await page.locator('.grown li').count()) > 0 && (await page.locator('.latest .small-finds li').count()) > 0);
  check('it asks nothing of YouTube, and has no store link before the app is out', (await page.locator('.front img[src*="ytimg"]').count()) === 0
    && (await page.locator('.soon').count()) === 1 && (await page.locator('a[href*="apps.apple.com"]').count()) === 0);
  await page.click('.site-head a[href="#/signin"]');
  await page.waitForSelector('.auth h1');
  check('sign-in takes its place', !(await page.locator('.front').isVisible()));
  await page.click('.auth a[href="#/"]');
  await page.waitForSelector('.front h1', { state: 'visible' });
  check('and leads back', (await page.locator('.auth').count()) === 0);
  const shots = process.argv.includes('--shots') ? process.argv[process.argv.indexOf('--shots') + 1] : null;
  if (shots) for (const [name, path, width, colorScheme] of [['front', '/', 1280, 'light'], ['front-dark', '/', 1280, 'dark'], ['front-phone', '/', 390, 'light'], ['front-tablet', '/', 820, 'light'],
    ['commons', '/commons/', 1000, 'light'], ['commons-phone', '/commons/', 390, 'dark'], ['finds', '/commons/finds/whistles-0a0a0a/', 1000, 'dark'], ['help-phone', '/support/', 390, 'light']]) {
    await page.setViewportSize({ width, height: 850 });
    await page.emulateMedia({ colorScheme });
    await page.goto('https://slowclaw.social' + path);
    await page.evaluate(() => Promise.all([...document.images].map(im => { im.loading = 'eager'; return im.decode().catch(() => {}); })));
    check(`${name} does not scroll sideways`, await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await page.screenshot({ path: join(shots, name + '.png'), fullPage: true });
  }
  check('no errors on the pages', errors.length === 0);
  if (errors.length) console.log(errors.join('\n'));
} finally {
  await browser?.close();
  rmSync(out, { recursive: true, force: true });
}
process.exit(failed ? 1 : 0);
