#!/usr/bin/env node
// Clicks through the website in a real browser against the sample-data server.
//
//   npm install --no-save playwright && npx playwright install chromium   (once)
//   node tools/web-dev/smoke.mjs
//
// Exits non-zero when a check fails or the page logs an error. Run it after changing web/.
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright');
const port = 8700 + Math.floor(Math.random() * 200);
const server = spawn(process.execPath, [fileURLToPath(new URL('./server.mjs', import.meta.url))], { env: { ...process.env, PORT: String(port) } });
await new Promise((resolve, reject) => { server.stdout.once('data', resolve); server.once('error', reject); });

let failed = 0;
const check = (name, ok) => { console.log(ok ? 'ok  ' : 'FAIL', name); if (!ok) failed++; };
const browser = await chromium.launch();
try {
  const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });
  page.setDefaultTimeout(10000);
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  const items = () => page.locator('.card .items li');
  const nav = name => page.click(`.nav button:has-text("${name}")`);

  await page.goto(`http://localhost:${port}/`);
  await page.waitForSelector('.journals .title');
  check('pairs and lists journals', (await page.locator('.journals .title').count()) === 4);
  check('page title follows the view', (await page.title()) === 'Journal · SlowClaw');

  await page.keyboard.press('/');
  await page.keyboard.type('morning walk');
  check('"/" searches', (await page.locator('.journals .title').count()) === 1);
  await page.fill('input.search', '');

  await nav('To-dos');
  await page.fill('[data-add="todo"]', 'First new');
  await page.keyboard.press('Enter');
  await page.waitForSelector('text=First new');
  check('add box keeps the cursor', await page.evaluate(() => document.activeElement?.dataset?.add === 'todo'));

  const before = await items().count();
  await items().filter({ hasText: 'Finish the draft' }).locator('input[type=checkbox]').check();
  await page.waitForFunction(n => document.querySelectorAll('.card .items li').length === n - 1, before);
  await page.click('#status button:has-text("Undo")');
  await page.waitForFunction(n => document.querySelectorAll('.card .items li').length === n, before);
  check('checking a to-do can be undone', true);

  await page.locator('.items li span.text', { hasText: 'Buy a rain jacket' }).click();
  await page.keyboard.press('ControlOrMeta+A');
  await page.keyboard.type('Buy a good rain jacket');
  await page.keyboard.press('Enter');
  await page.waitForSelector('text=Buy a good rain jacket');
  check('click a line to edit it', true);

  await items().filter({ hasText: 'First new' }).locator('button[title=Remove]').click();
  await page.waitForFunction(() => !document.body.innerText.includes('First new'));
  await page.click('#status button:has-text("Undo")');
  await page.waitForSelector('text=First new');
  check('removing a line can be undone', true);

  check('to-dos are one list; older ideas and questions are not shown', (await page.locator('.card .items li').filter({ hasText: /loved page|host the first/ }).count()) === 0);
  check('the menu has no book or spaces', (await page.locator('.nav button').allInnerTexts()).map(t => t.replace(/\s*\d*$/, '')).join('|') === 'Feed|Journal|To-dos|Projects|Idea atlas|Discover');

  await nav('Journal');
  await page.click('.journals button:has-text("Planning the week")');
  await page.locator('.editor textarea').press('End');
  await page.keyboard.type(' More.');
  await page.waitForSelector('#status:has-text("Saved")');
  check('editor saves by itself', true);
  await page.click('text=Done');

  // Done pressed right after typing: saved once, and the list (not the editor) is shown.
  await page.waitForSelector('h1:has-text("Journal")');
  await page.keyboard.press('n');
  await page.waitForSelector('.editor textarea');
  await page.keyboard.type('Quick entry');
  await page.click('text=Done');
  await page.waitForSelector('.journals .title:has-text("Quick entry")');
  check('new entry survives a fast Done', (await page.locator('.journals .title:has-text("Quick entry")').count()) === 1
    && (await page.evaluate(() => location.hash)) === '#/');

  for (const [name, selector] of [['Discover', '.find']]) {
    await nav(name);
    await page.waitForSelector(selector);
    check(name + ' page', true);
  }

  check('discover shows safe finds only, in the agent\'s order', (await page.locator('.find .find-role').allInnerTexts()).join('|') === 'Fill a gap|Think again|Today’s surprise');
  check('a find names the idea it is for', (await page.locator('.find >> nth=0 >> .find-top button').allInnerTexts()).join('|') === '· Find a host for the first evening →');
  check('discover lists the searches it sent', (await page.locator('.agent-run li').count()) === 2);
  check('local view: no picture or player from YouTube', (await page.locator('.find .video, .find img[src^="http"]').count()) === 0 && (await page.locator('.find .words-cover').count()) === 2);
  check('a long read is told in slides', (await page.locator('#f-find_1 .strip img').count()) === 3);
  check('discover has an end', (await page.locator('.find + .caught-up').count()) === 1);
  await page.click('.filters button:has-text("Fill a gap")');
  check('discover filters by role', (await page.locator('.find').count()) === 1);

  await nav('Feed');
  await page.waitForSelector('.feed .block.card');
  check('feed shows the latest block first', /first evening/.test(await page.locator('.feed .block.card h2').first().innerText()));
  check('an updated card shows only what is new, marked, and says why', (await page.locator('#b-block_1 .block-text').innerText()).replace(/\s+/g, ' ') === 'Each guest holds one page. ⋯ Someone coughs.'
    && (await page.locator('.feed mark').count()) === 2
    && /What changed since you published it\s+After your comment: “Show what they hold.”/.test(await page.locator('#b-block_1 .changes').innerText()));
  await page.click('#b-block_1 button:has-text("See the whole piece")');
  check('and then the whole text, with the new lines still marked', /Four chairs.*Nobody wants to read first/s.test(await page.locator('#b-block_1 .block-text').innerText())
    && (await page.locator('#b-block_1 mark').count()) === 2);
  check('safe drawings and png or jpeg pictures are shown, nothing else', (await page.locator('.feed img').count()) === 5
    && (await page.locator('.feed img[src^="data:image/svg+xml"]').count()) === 5);
  const strip = page.locator('#b-block_7 .strip'), count = page.locator('#b-block_7 .slide-count');
  check('a slideshow has all its slides, described by their words', (await strip.locator('img').count()) === 3
    && (await strip.locator('img >> nth=1').getAttribute('alt')) === 'Slide 2 of 3. Then two.' && (await page.locator('#b-block_7 .dots span').count()) === 3);
  check('with an unsafe slide only the first picture is shown', (await page.locator('#b-block_8 img').count()) === 1 && (await page.locator('#b-block_8 .strip').count()) === 0);
  await page.click('#b-block_7 .slide-on');
  await page.waitForFunction(() => document.querySelector('#b-block_7 .slide-count').textContent === '2/3');
  await strip.evaluate(s => s.scrollTo({ left: s.scrollWidth, behavior: 'instant' }));
  await page.waitForFunction(() => document.querySelector('#b-block_7 .slide-count').textContent === '3/3');
  check('it turns by arrow and by swipe, and the dots follow', (await page.locator('#b-block_7 .dots span').evaluateAll(all => all.map(d => +d.classList.contains('on')).join(''))) === '001'
    && await page.locator('#b-block_7 .slide-on').isHidden());
  await page.click('#b-block_2 button[title=Like]');
  await page.waitForTimeout(200);
  check('it stays where it was when something else changes', (await count.innerText()) === '3/3');
  check('a published piece is not in the feed any more', (await page.locator('#b-block_4').count()) === 0);
  check('an unsafe published link is not shown', (await page.locator('.reactions a[href^="javascript"]').count()) === 0);
  check('a published block links to its page in the commons', (await page.locator('.reactions a[href*="/commons/"]').count()) === 1
    && (await page.locator('.reactions a[href="https://slowclaw.social/commons/four-chairs-0a1b2c/"]').count()) === 1);
  check('phone view: says where to watch a video, and drops an unsafe one', (await page.locator('.feed :text("This scene has a video")').count()) === 1
    && (await page.locator('.feed video, .feed .clip').count()) === 0);
  check('a voice clip says where to hear it', (await page.locator('.feed :text("A clip in your own voice")').count()) === 1);
  check('a voice clip is published from the phone only', (await page.locator('#b-block_3').count()) === 1
    && (await page.locator('#b-block_3 .reactions button.primary').innerText()) === 'Publish');
  await page.click('#b-block_3 .reactions button.primary');
  check('and the website says so', /in the iPhone app/.test(await page.locator('#status').innerText()));
  const rows = await page.locator('.feed .reactions').evaluateAll(all => all.map(r => [...r.querySelectorAll('button')].slice(0, 4).map(b => b.title || b.innerText).join()));
  check('every card has the same buttons, whatever it is', rows.length === 7 && new Set(rows).size === 1 && rows[0] === 'Like,Dislike,Comment,Share');
  check('a piece the agent did not mark for publishing can be published too', (await page.locator('#b-block_2 .reactions button.primary').innerText()) === 'Publish');
  check('a long piece shows three lines and more, a new version says so', (await page.locator('#b-block_2 .block-text.cut').count()) === 1
    && (await page.locator('.feed .renewed').count()) === 1);
  await page.click('#b-block_2 button:has-text("more")');
  check('more shows the whole text', (await page.locator('#b-block_2 .block-text.cut').count()) === 0);
  await page.click('.feed .block.card >> nth=0 >> .top-line button');
  await page.waitForSelector('.feed.work details');
  check('a work shows its blocks in order, with versions', (await page.locator('.feed.work .block h2').allInnerTexts()).join('|') === 'Scene 1: the first evening|Scene 2: the page');

  await nav('Feed');
  await page.waitForSelector('.updated');
  check('the feed says when it was last updated, in one line', /^Updated today at /.test(await page.locator('.updated').innerText())
    && (await page.locator('.agent-run').count()) === 0);

  await nav('Projects');
  await page.waitForSelector('.shelf .cover');
  check('projects show collections as covers, the newest first, and no idea for a book', (await page.locator('.shelf .cover-title').allInnerTexts()).join('|') === 'The reading group: a short film|Loose notes');
  check('a cover says how much it holds and when it changed', /2 scenes · today/.test(await page.locator('.shelf li >> nth=0').innerText()));
  check('an unsafe cover is not shown', (await page.locator('.shelf li >> nth=0 >> img[src^="data:image/svg+xml"]').count()) === 1 && (await page.locator('.shelf li >> nth=1 >> img').count()) === 0);
  check('single pieces are listed by kind', (await page.locator('.singles li').allInnerTexts()).join('|') === 'Cards and picture stories · 3 pieces');
  await page.click('.filters button:has-text("Drafts")');
  check('drafts: what has something unpublished', (await page.locator('.shelf li').count()) === 2 && (await page.locator('.singles li').innerText()) === 'Cards and picture stories · 2 drafts');
  await page.click('.filters button:has-text("Published")');
  await page.click('.singles button:has-text("Cards")');
  await page.waitForSelector('#b-block_4');
  check('published: a kind opens with its pieces', (await page.locator('.feed .block').count()) === 1);
  check('a quote card is only its picture, described by its words', (await page.locator('#b-block_4 h2, #b-block_4 .block-text').count()) === 0
    && (await page.locator('#b-block_4 img').getAttribute('alt')) === 'Bring the page you would save from a fire.');
  await page.click('button:has-text("← Projects")');
  await page.click('.shelf li >> nth=0 >> button');
  await page.waitForSelector('.feed.work');
  check('a collection opens from its cover', /short film/.test(await page.locator('.feed.work h1').innerText()));
  check('one opened under Published shows only those parts', (await page.locator('.feed.work .block h2').allInnerTexts()).join('|') === 'Scene 1: the first evening');
  await page.click('.filters button:has-text("All")');
  check('and all of them again', (await page.locator('.feed.work .block').count()) === 2);
  await nav('Projects');
  check('local view: no link to a public page', (await page.locator('a:has-text("My public page")').count()) === 0);

  await nav('Idea atlas');
  await page.waitForSelector('.ideas li.child');
  check('atlas lists ideas with their pieces', (await page.locator('.ideas li').count()) === 2);
  await page.click('.ideas li button:has-text("A reading group")');
  await page.waitForSelector('.path .step.progress');
  check('an idea shows its path', /every second week/.test(await page.locator('.path').innerText()));
  check('an idea says where the thinking stands', /One loved page is enough\.\s+Open: who hosts\?/.test(await page.locator('.thinking').innerText()));
  check('only https links are shown', (await page.locator('.atlas .links a').count()) === 1);
  await page.click('.path button:has-text("Open")');
  await page.waitForSelector('.editor textarea');
  check('a step opens its entry, which shows its ideas', (await page.locator('.card h2:has-text("Ideas · Progress")').count()) === 1);
  await page.click('text=Done');

  await page.setViewportSize({ width: 390, height: 780 });
  await page.click('.menu-btn');
  check('phone: menu opens', await page.locator('.side.open').isVisible());
  await page.mouse.click(370, 400);
  check('phone: tapping outside closes it', (await page.locator('.side.open').count()) === 0);
  check('phone: no sideways scroll', await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));

  // The website itself (cloud mode), with Supabase answered from the sample data.
  const clip = '00000000-0000-4000-8000-000000000001/block_1-0a1b2c.mp4';
  const sample = await (await fetch(`http://localhost:${port}/api/data`, { headers: { Authorization: 'Bearer dev' } })).json();
  const cloud = await browser.newPage({ viewport: { width: 1200, height: 800 } });
  cloud.on('pageerror', e => errors.push(e.message));
  await cloud.route('**/mode.js', r => r.fulfill({ contentType: 'text/javascript', body: '' }));
  let signs = 0, saved = null;
  await cloud.route('https://*.supabase.co/**', r => {
    const { pathname } = new URL(r.request().url());
    const headers = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' };
    if (r.request().method() === 'OPTIONS') return r.fulfill({ status: 204, headers });
    if (pathname === '/rest/v1/rpc/commons_my_page') return r.fulfill({ json: 'user-a', headers });
    if (pathname === '/rest/v1/commons_pieces') return r.fulfill({ json: [{ id: 'made-on-the-phone-0a1b2c', title: 'Made on the phone', published_at: '2026-12-31T04:00:00Z' }], headers });
    if (pathname === '/rest/v1/rpc/book_save') {
      saved = r.request().postDataJSON();
      saved.p_blocks.forEach((id, k) => Object.assign(sample.blocks.find(b => b.id === id), { book_id: saved.p_work, book_position: (k + 1) * 10 }));
      sample.blocks = sample.blocks.filter(b => !b.gathers);
      return r.fulfill({ json: saved.p_work, headers });
    }
    if (pathname === '/rest/v1/rpc/commons_withdraw') {
      Object.assign(sample.blocks.find(b => b.commons_id === r.request().postDataJSON().p_piece), { commons_id: null, done_at: null });
      return r.fulfill({ json: true, headers });
    }
    if (pathname.startsWith('/rest/v1/') && r.request().method() === 'POST') return r.fulfill({ json: r.request().postDataJSON(), headers });
    if (pathname.startsWith('/rest/v1/')) return r.fulfill({ json: sample[pathname.slice(9)] || [], headers });
    if (pathname === '/storage/v1/object/sign/slowclaw-works/' + clip) { if (r.request().method() === 'POST') signs++; return r.fulfill({ json: { signedURL: '/object/sign/slowclaw-works/' + clip + '?token=t' }, headers }); }
    return r.fulfill({ status: 404, json: {}, headers });
  });
  await cloud.addInitScript(() => self === top && localStorage.setItem('slowclaw.session.v2', JSON.stringify({ access: 'a', refresh: 'r', expires: Date.now() / 1000 + 9999, email: 'user_a@example.com' })));
  await cloud.goto(`http://localhost:${port}/#/feed`);
  await cloud.waitForSelector('.feed .clip');
  check('website: the Feed starts with the published clips', (await cloud.locator('.clip-row video').count()) === 1 && (await cloud.locator('.clip-row a').innerText()) === 'Made on the phone');
  check('website: one block has a video, over its picture', (await cloud.locator('.feed .clip').count()) === 1 && (await cloud.locator('.feed .clip img').count()) === 1);
  await cloud.click('.feed .clip');
  await cloud.waitForSelector('#b-block_1 video');
  check('website: the video plays from a signed link', (await cloud.locator('#b-block_1 video').getAttribute('src')).endsWith('/storage/v1/object/sign/slowclaw-works/' + clip + '?token=t'));
  await cloud.locator('.feed .block.card >> nth=0 >> button[title=Like]').click();
  await cloud.waitForSelector('.feed button.on[title=Like]');
  check('website: a reaction keeps the player', (await cloud.locator('#b-block_1 video').count()) === 1 && signs === 1);

  check('website: only a published block that was improved since offers an update', (await cloud.locator('button:text-is("Update")').count()) === 1);
  cloud.once('dialog', d => d.accept());
  await cloud.click('#b-block_1 button:text-is("Update")');
  await cloud.waitForSelector('#b-block_1.published-line:has-text("The update goes out soon")');
  await cloud.click('#b-block_1 button:has-text("See it in Projects")');
  await cloud.waitForSelector('.feed.work #b-block_1 .reactions');
  await cloud.goto(`http://localhost:${port}/#/feed`);
  await cloud.waitForSelector('#b-block_2');
  check('website: a published card shrinks to a line, and is gone when the feed is opened again', (await cloud.locator('#b-block_1').count()) === 0);

  check('website: a clip idea can be asked for, and not published', (await cloud.locator('#b-block_5 button.primary').allInnerTexts()).join() === 'Make clip');
  await cloud.click('#b-block_5 button:has-text("Make clip")');
  await cloud.waitForSelector('#b-block_5 :text("Making it soon")');
  await cloud.click('#b-block_5 button:has-text("Undo")');
  await cloud.click('#b-block_5 button[title=Dislike]');
  await cloud.waitForSelector('#b-block_5', { state: 'detached' });
  check('website: a dislike asks why, in one tap', (await cloud.locator('#status .why button').allInnerTexts()).join('|') === 'Not my voice|Boring|Wrong idea');
  await cloud.click('#status button:has-text("Undo")');
  await cloud.waitForSelector('#b-block_5 button:has-text("Make clip")');
  check('website: a clip idea is put away with a thumbs-down, and comes back with Undo', true);

  check('website: a card says what it is and where it comes from', /^Picture story · from your journal on /.test(await cloud.locator('#b-block_7 .top-line button').innerText())
    && /^The reading group: a short film · Scene 2/.test(await cloud.locator('#b-block_2 .top-line button').innerText()));
  await cloud.dblclick('#b-block_2 h2');
  await cloud.waitForSelector('#b-block_2 button.on[title=Like]');
  await cloud.click('#b-block_2 button[title=Comment]');
  await cloud.waitForFunction(() => document.querySelector('#b-block_2').getBoundingClientRect().top < 60);
  const card = await cloud.locator('#b-block_2').boundingBox(), panel = await cloud.locator('.comments').boundingBox();
  check('website: comments open below the card, which stays in view', card.y >= -20 && card.y + 200 < panel.y);
  await cloud.fill('.comments textarea', 'Shorter.');
  const [comment] = await Promise.all([cloud.waitForRequest(r => r.method() === 'POST' && /block_reactions/.test(r.url())), cloud.click('.comments button.primary')]);
  check('website: a comment is sent, and the panel closes', comment.postDataJSON()[0].kind === 'note' && comment.postDataJSON()[0].note === 'Shorter.' && (await cloud.locator('.comments').count()) === 0);
  await cloud.waitForSelector('#status:has-text("Saved")');
  await cloud.click('#b-block_2 button[title=Dislike]');
  await cloud.waitForSelector('#b-block_2', { state: 'detached' });
  const [why] = await Promise.all([cloud.waitForRequest(r => r.method() === 'POST' && /block_reactions/.test(r.url())), cloud.click('#status .why button:has-text("Boring")')]);
  check('website: the reason is kept with the dislike', why.postDataJSON()[0].kind === 'down' && why.postDataJSON()[0].note === 'Boring');
  await cloud.goto(`http://localhost:${port}/#/projects`);
  await cloud.click('button:has-text("Disliked")');
  await cloud.waitForSelector('#b-block_2 button.on[title=Dislike]');
  await cloud.click('#b-block_2 button[title=Dislike]');
  await cloud.waitForSelector('#b-block_2', { state: 'detached' });
  await cloud.goto(`http://localhost:${port}/#/feed`);
  await cloud.waitForSelector('#b-block_2');
  check('website: double click likes, and a disliked piece waits in Projects', true);

  await cloud.goto(`http://localhost:${port}/#/singles/card`);
  cloud.once('dialog', d => d.accept());
  await cloud.click('#b-block_4 button:has-text("Take out")');
  await cloud.waitForSelector('#b-block_4 button.primary:has-text("Publish")');
  check('website: a card taken out of the commons is a draft again', true);

  await cloud.goto(`http://localhost:${port}/#/projects`);
  check('website: Projects links to the public page', (await cloud.locator('a:has-text("My public page")').getAttribute('href')) === '/commons/by/user-a/');
  await cloud.click('.singles button:has-text("Clips")');
  await cloud.waitForSelector('#film-made-on-the-phone-0a1b2c');
  check('website: a published clip from the phone plays here', (await cloud.locator('#film-made-on-the-phone-0a1b2c video').getAttribute('src')).endsWith('/functions/v1/commons-film/made-on-the-phone-0a1b2c.mp4')
    && (await cloud.locator('#film-made-on-the-phone-0a1b2c a').getAttribute('href')) === 'https://slowclaw.social/commons/made-on-the-phone-0a1b2c/');
  await cloud.goto(`http://localhost:${port}/#/projects`);
  await cloud.waitForSelector('.singles');

  await cloud.goto(`http://localhost:${port}/#/feed`);
  await cloud.waitForSelector('#b-block_6');
  check('website: a book idea shows its pieces in order and what is missing', (await cloud.locator('#b-block_6 li').allInnerTexts()).join('|') === 'One page each|Scene 2: the page'
    && /What happens when nobody reads/.test(await cloud.locator('#b-block_6').innerText()) && (await cloud.locator('#b-block_6 button.primary').innerText()) === 'Make book');
  // A piece of it is public, so it asks first.
  cloud.once('dialog', d => d.accept());
  await cloud.click('#b-block_6 button.primary');
  await cloud.waitForSelector('.feed.work h1:has-text("Four Chairs")');
  check('website: the book opens with its pieces', saved?.p_blocks.join() === 'block_4,block_2' && saved.p_work === 'book-idea' && (await cloud.locator('.feed.work .block').count()) === 2);
  await cloud.goto(`http://localhost:${port}/#/feed`);
  await cloud.waitForSelector('#b-block_2');
  check('website: a piece in a book says which chapter it is', /^Four Chairs · Scene 2/.test(await cloud.locator('#b-block_2 .top-line button').innerText())
    && /^Four Chairs · Chapter 1/.test(await cloud.locator('#b-block_4 .top-line button').innerText()) && (await cloud.locator('#b-block_6').count()) === 0);

  await cloud.goto(`http://localhost:${port}/#/discover`);
  await cloud.waitForSelector('.find');
  check('website: an unseen find is new, and the end comes after it', (await cloud.locator('.find').count()) === 3 && (await cloud.locator('.find + .caught-up').count()) === 1);
  await cloud.click('#f-find_2 .still');
  const player = await cloud.locator('#f-find_2 iframe').getAttribute('src');
  check('website: a video plays in its card, from the part that matters', /^https:\/\/www\.youtube-nocookie\.com\/embed\/abcdefghijk\?.*start=125$/.test(player));
  await cloud.click('#f-find_2 button[title=Like]');
  await cloud.waitForSelector('#f-find_2 button.on[title=Like]');
  check('website: a like keeps the player', (await cloud.locator('#f-find_2 iframe').count()) === 1);
  await cloud.click('.filters button:has-text("Liked")');
  check('website: a liked find is under Liked', (await cloud.locator('.find').count()) === 1);
  await cloud.click('.filters button:has-text("All")');
  await cloud.click('#f-find_1 button:has-text("more")');
  check('website: more shows why it is here', /best case against/.test(await cloud.locator('#f-find_1 .find-why').innerText()));
  await cloud.click('#f-find_1 button[title=Dislike]');
  await cloud.waitForSelector('#f-find_1', { state: 'detached' });
  await cloud.click('#status button:has-text("Undo")');
  await cloud.waitForSelector('#f-find_1');
  await cloud.click('#f-find_1 button[title=Dislike]');
  await cloud.click('#status .why button:has-text("Too basic")');
  await cloud.waitForSelector('#status:has-text("Noted")');
  await cloud.click('.disliked-finds summary');
  await cloud.click('.disliked-finds button:has-text("Bring back")');
  await cloud.waitForSelector('#f-find_1');
  check('website: a find can be disliked and brought back, also later', (await cloud.locator('.disliked-finds').count()) === 0);

  await cloud.click('#f-find_1 button.primary');
  await cloud.waitForSelector('.answers');
  check('website: a reply shows the card and its question', /fall apart/.test(await cloud.locator('.answers').innerText()) && /hold your group/.test(await cloud.locator('.answers').innerText()));
  const [sent] = await Promise.all([cloud.waitForRequest(r => r.method() === 'POST' && /\/journals/.test(r.url())), cloud.fill('.editor textarea', 'The people, not the book.')]);
  const entry = sent.postDataJSON()[0];
  check('website: a reply is a journal entry, with the card apart from the words', entry.body === 'The people, not the book.' && entry.about.find_id === 'find_1' && entry.about.url === 'https://example.com/groups');
  // The answer to the save brings the reply into the page, so do not leave before it is there.
  await cloud.waitForSelector('#status:has-text("Saved")');
  await cloud.goto(`http://localhost:${port}/#/discover`);
  await cloud.waitForSelector('.caught-up');
  await cloud.click('.earlier');
  check('website: seen finds are earlier ones on the next visit', (await cloud.locator('.caught-up ~ .find').count()) >= 1);
  check('website: a card leads to the reply', (await cloud.locator('#f-find_1 button:has-text("You replied")').count()) === 1);

  check('no page errors' + (errors.length ? ': ' + errors.join('; ') : ''), errors.length === 0);
} catch (e) {
  check('ran to the end: ' + e.message.split('\n')[0], false);
  // What it was waiting for, and what the page showed instead.
  console.log(e.stack);
  for (const p of browser.contexts().flatMap(c => c.pages())) console.log('\n' + p.url() + '\n' + (await p.innerText('body').catch(() => '')).slice(0, 1500));
} finally {
  await browser.close();
  server.kill();
}
process.exit(failed ? 1 : 0);
