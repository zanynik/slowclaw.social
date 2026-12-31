#!/usr/bin/env node
// Builds the public pages of the commons (slowclaw.social/commons/) from the published pieces in
// Supabase, as plain HTML that search engines and feed readers can read without JavaScript.
//
//   node tools/commons/build.mjs _site                          into a copy of web/
//   node tools/commons/build.mjs _site --from sample.json       from a file instead of the database
//   node tools/commons/build.mjs --state                        prints a fingerprint of what is published
//
// It reads with the public key, so it sees what any visitor may see: live pieces only. Run by
// .github/workflows/pages.yml. Pictures need playwright and a Chrome; everything else needs only Node.
import { createHash } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { findPages } from './finds.mjs';
import { filled, plain } from './painted.mjs';

const SITE = 'https://slowclaw.social';
const SUPABASE_URL = 'https://docmtelcjyvfyjlujibb.supabase.co';
const SUPABASE_KEY = 'sb_publishable_w9ZdQLfwKjo56BDs24ziag_tt2_X_Z3';
const CONTACT = 'zanynik@gmail.com';
const APP = '6760304163'; // its number in the App Store
const FEED_LENGTH = 50;
const FIND_PREVIEWS = 300; // only the newest finds get a picture for link previews, or every deploy would take longer than the last

// ---------- reading ----------
async function rows(path) {
  const all = [];
  for (let offset = 0; ; offset += 500) {
    const res = await fetch(`${SUPABASE_URL}/rest/v1/${path}&limit=500&offset=${offset}`, { headers: { apikey: SUPABASE_KEY } });
    // Stop rather than publish a site with an empty commons.
    if (!res.ok) throw new Error(`Could not read the commons (${res.status}): ${await res.text()}`);
    const page = await res.json();
    all.push(...page);
    if (page.length < 500) return all;
  }
}

// Apple's public list knows the app from the moment it is out. No answer stops the build: the link must not come and go.
async function isInStore() {
  const res = await fetch(`https://itunes.apple.com/lookup?id=${APP}`);
  if (!res.ok) throw new Error(`Could not ask the App Store (${res.status})`);
  return (await res.json()).resultCount > 0;
}

async function published() {
  return {
    authors: await rows('commons_authors?select=id,name,url&order=id'),
    collections: await rows('commons_collections?select=id,author,kind,title,summary,svg,updated_at&order=id'),
    pieces: await rows('commons_pieces?select=id,author,collection_id,position,work_title,kind,title,body,svg,slides,caption,summary,ideas,link,has_film,published_at,updated_at&order=published_at.desc,id'),
    finds: await rows('commons_finds?select=id,url,title,source,author,format,minutes,published_on,hook,gist,svg,slides,starts_at,topics,shared_at,updated_at&order=shared_at.desc,id'),
  };
}

// ---------- text ----------
// Everything written by people goes through esc: for HTML text, HTML attributes and XML alike.
const esc = value => String(value ?? '').replace(/[^\t\n\r\x20-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/gu, '')
  .replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const https = url => /^https:\/\/[^\s"<>]+$/.test(url || '') ? url : null;
// The same rule as the database check on blocks.svg.
const safeSvg = svg => typeof svg === 'string' && svg.length <= 60000 && /^\s*<svg[\s>]/i.test(svg)
  && !/<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=/i
    .test(svg.replace(/xmlns(:xlink)?\s*=\s*"http:\/\/www\.w3\.org\/[0-9]{4}\/(svg|xlink)"/gi, ''));
const KINDS = { script: 'Scene', book: 'Chapter', essay: 'Essay', document: 'Text', email: 'Letter', post: 'Post', card: 'Quote card', video: 'Film', game: 'Game' };
const kindOf = p => p.has_film ? 'Film' : p.rest ? 'Picture story' : p.collection?.kind === 'book' && ['essay', 'document'].includes(p.kind) ? 'Chapter' : KINDS[p.kind] || 'Text';
// What the whole is called, and one part of it.
const COLLECTIONS = { script: ['Script', 'scene'], book: ['Book', 'chapter'], essay: ['Essays', 'essay'], email: ['Letter', 'part'] };
const wholeOf = c => (COLLECTIONS[c.kind] || ['Series', 'part'])[0];
const partOf = c => (COLLECTIONS[c.kind] || ['Series', 'part'])[1];
const count = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
const day = iso => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' });
const pageOf = p => `${SITE}/commons/${p.id}/`;
const pictureOf = p => p.picture ? `${pageOf(p)}picture.png` : null;
const filmOf = p => p.has_film ? `${SUPABASE_URL}/functions/v1/commons-film/${p.id}.mp4` : null;
const collectionPage = c => `${SITE}/commons/collections/${c.id}/`;
const authorPage = a => `${SITE}/commons/by/${a.id}/`;
// Width over height of a drawing: storyboards are 16:9, quote cards 4:5.
const shape = svg => {
  const [w, h] = (/viewBox\s*=\s*"([^"]*)"/i.exec(svg)?.[1] || '').trim().split(/[\s,]+/).slice(2).map(Number);
  return w > 0 && h > 0 ? Math.min(3, Math.max(1 / 3, w / h)) : 16 / 9;
};
// A quote card says it all in its picture; its words go in the picture's description.
const isCard = p => p.kind === 'card' && p.picture && !p.has_film;
const altOf = p => isCard(p) ? p.body : p.caption;
// A slideshow: picture.png is the first, slide-2.png and so on come after it.
const wordsIn = svg => [...svg.matchAll(/<text\b[^>]*>([\s\S]*?)<\/text>/gi)]
  .map(m => m[1].replace(/<[^>]+>/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'").replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim())
  .filter(Boolean).join(' ');
const slidesOf = p => [{ file: 'picture.png', svg: p.svg, ...p.picture }, ...p.rest];
const strip = p => `<div class="strip${p.picture.width < p.picture.height ? ' upright' : ''}" tabindex="0" role="group" aria-label="${p.rest.length + 1} slides">
${slidesOf(p).map((s, i) => `<img src="${s.file}" alt="${esc(`Slide ${i + 1} of ${p.rest.length + 1}. ${wordsIn(s.svg)}`)}" width="${s.width}" height="${s.height}"${i ? ' loading="lazy"' : ''}>`).join('\n')}
</div>`;
const prose = p => p.kind === 'script' ? `<div class="script">${esc(p.body)}</div>`
  : p.body.split(/\n\s*\n/).filter(x => x.trim()).map(x => `<p>${esc(x.trim()).replace(/\n/g, '<br>')}</p>`).join('\n');

// ---------- pages ----------
const tab = (href, name, here) => `<a href="${href}"${here ? ' aria-current="true"' : ''}>${name}</a>`;
function page({ title, description, url, feed, feedTitle, picture, article, body, finds }) {
  const inFinds = url.startsWith(`${SITE}/commons/finds/`), inAbout = url === `${SITE}/commons/about/`;
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self'${finds ? ' data: https://i.ytimg.com; frame-src https://www.youtube-nocookie.com' : ''}; media-src ${SUPABASE_URL}; style-src 'self'; script-src 'self'; connect-src ${SUPABASE_URL}; base-uri 'none'; form-action 'none'">
  <title>${esc(title)}</title>
  <meta name="description" content="${esc(description)}">
  <link rel="canonical" href="${esc(url)}">
  <link rel="alternate" type="application/rss+xml" title="${esc(feedTitle)}" href="${esc(feed)}">
  <meta property="og:site_name" content="SlowClaw commons">
  <meta property="og:type" content="${article ? 'article' : 'website'}">
  <meta property="og:title" content="${esc(title)}">
  <meta property="og:description" content="${esc(description)}">
  <meta property="og:url" content="${esc(url)}">${picture ? `
  <meta property="og:image" content="${esc(picture)}">
  <meta name="twitter:card" content="summary_large_image">` : ''}${article ? `
  <meta property="article:published_time" content="${esc(article.published_at)}">` : ''}
  <meta name="theme-color" content="#fafaf9" media="(prefers-color-scheme: light)">
  <meta name="theme-color" content="#111614" media="(prefers-color-scheme: dark)">
  <meta name="referrer" content="strict-origin-when-cross-origin">
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="/front/icon.png">
  <link rel="stylesheet" href="/style.css">
  <link rel="stylesheet" href="/commons.css">
</head>
<body class="commons">
<header class="site-head"><a class="home" href="/"><img src="/front/mark.svg" alt="" width="30" height="30">SlowClaw</a><nav>${tab('/commons/', 'Commons', !inFinds && !inAbout)}${tab('/commons/finds/', 'Finds', inFinds)}${tab('/commons/about/', 'About', inAbout)}</nav></header>
<main>
${body}
</main>
<a class="about-app" href="/"><img src="/front/mark.svg" alt="" width="52" height="52"><span><strong>SlowClaw is a journal you talk to</strong>See how it works, and what grows out of it.</span></a>
<footer class="site-foot"><nav><a href="/commons/about/">About the commons</a><a href="${esc(new URL(feed).pathname)}">RSS</a><a href="/support/">Help</a><a href="/privacy/">Privacy</a><a href="/terms/">Rules and terms</a></nav></footer>
</body>
</html>
`;
}

const findsOf = findPages({ SITE, FEED_LENGTH, esc, https, safeSvg, shape, wordsIn, page });
let allAuthors = new Map();
const byline = (p, a) => `<a href="/commons/by/${esc(a.id)}/">${esc(a.name)}</a> · ${kindOf(p)}${p.collection ? ` in <a href="/commons/collections/${p.collection.id}/">${esc(p.collection.title)}</a>` : ''} · <time datetime="${esc(p.published_at)}">${day(p.published_at)}</time>`;

const list = (pieces, authors) => pieces.length ? `<ul class="pieces">
${pieces.map(p => `<li>
  ${p.picture ? `<a class="pic" href="/commons/${p.id}/" tabindex="-1" aria-hidden="true"><img src="/commons/${p.id}/picture.png" alt="" loading="lazy" width="${p.picture.width}" height="${p.picture.height}"></a>` : ''}
  <div><h2><a href="/commons/${p.id}/">${esc(p.title)}</a></h2>
  <p>${esc(p.summary)}</p>
  <p class="small muted">${byline(p, authors.get(p.author))}</p></div>
</li>`).join('\n')}
</ul>` : '<p class="muted">Nothing has been published yet.</p>';

// Clips and films side by side, each played where it stands.
const clipRow = films => `<ul class="clips">
${films.map(p => `<li><video controls playsinline preload="${p.picture ? 'none' : 'metadata'}" src="${esc(filmOf(p))}"${p.picture ? ` poster="/commons/${p.id}/picture.png"` : ''} aria-label="${esc(p.title)}"></video>
<a href="/commons/${p.id}/">${esc(p.title)}</a><span class="small muted">${esc(allAuthors.get(p.author).name)} · ${day(p.published_at)}</span></li>`).join('\n')}
</ul>`;

// A book as it stands on a shelf: its drawing with the title under it, so that every collection has a cover.
const cover = (c, tag = 'span') => `<span class="cover${c.picture ? '' : ' plain'}">${c.picture ? `<img src="/commons/collections/${c.id}/cover.png" alt="" loading="lazy" width="${c.picture.width}" height="${c.picture.height}">` : ''}<${tag} class="cover-title">${esc(c.title)}</${tag}><span class="cover-author">${esc(allAuthors.get(c.author).name)}</span></span>`;
const shelf = collections => collections.length ? `<ul class="shelf">
${collections.map(c => `<li><a href="/commons/collections/${c.id}/">${cover(c)}<span class="small muted">${wholeOf(c)} · ${count(c.pieces.length, partOf(c))}</span></a></li>`).join('\n')}
</ul>` : '';

function collectionPageHtml(c, a) {
  const first = c.pieces[0];
  return page({
    title: `${c.title} · ${a.name}`, description: c.summary || `${wholeOf(c)} by ${a.name}, in the SlowClaw commons.`, url: collectionPage(c), feed: `${authorPage(a)}feed.xml`, feedTitle: a.name,
    picture: c.picture ? `${collectionPage(c)}cover.png` : null,
    body: `<section class="book">
${cover(c, 'h1')}
<div>
<p class="muted">${wholeOf(c)} by <a href="/commons/by/${esc(a.id)}/">${esc(a.name)}</a> · ${count(c.pieces.length, partOf(c))} so far</p>
${c.summary ? `<p>${esc(c.summary)}</p>` : ''}
<p><a class="start" href="/commons/${first.id}/">Start reading</a></p>
</div>
</section>
<ol class="chapters">
${c.pieces.map(p => `<li><a href="/commons/${p.id}/">${esc(p.title)}</a><p class="small muted">${esc(p.summary)}</p></li>`).join('\n')}
</ol>`,
  });
}

// Reading on: the way through a collection, above the pieces from elsewhere.
function turn(p) {
  const c = p.collection;
  if (!c) return '';
  const i = c.pieces.indexOf(p), before = c.pieces[i - 1], next = c.pieces[i + 1], word = partOf(c);
  return `<nav class="turn" aria-label="${esc(c.title)}">
${next ? `<a class="next" rel="next" href="/commons/${next.id}/"><span class="small muted">Next ${word}</span>${esc(next.title)}</a>` : `<p class="next"><span class="small muted">This is the latest ${word} so far.</span></p>`}
<p class="small">${before ? `<a rel="prev" href="/commons/${before.id}/">Previous: ${esc(before.title)}</a> · ` : ''}<a href="/commons/collections/${c.id}/">All of ${esc(c.title)}</a></p>
</nav>`;
}

function piecePage(p, a, more) {
  const film = filmOf(p), link = https(p.link);
  return page({
    title: `${p.title} · ${a.name}`, description: p.summary, url: pageOf(p), feed: `${authorPage(a)}feed.xml`, feedTitle: a.name, picture: pictureOf(p), article: p,
    body: `<article class="piece" data-piece="${p.id}">
<h1>${esc(p.title)}</h1>
<p class="muted">${byline(p, a)}</p>
${film ? `<video controls playsinline preload="${p.picture ? 'none' : 'metadata'}" src="${esc(film)}"${p.picture ? ' poster="picture.png"' : ''}></video>`
    : p.rest ? strip(p)
    : p.picture ? `<img class="picture${isCard(p) ? ' card' : ''}" src="picture.png" alt="${esc(altOf(p))}" width="${p.picture.width}" height="${p.picture.height}">` : ''}
${isCard(p) ? '' : prose(p)}
${turn(p)}
<footer class="small muted">
<p>${p.collection || !p.work_title ? 'Grown' : `From “${esc(p.work_title)}”, grown`} from a journal in <a href="/">SlowClaw</a>.${link ? ` Also at <a href="${esc(link)}" rel="noopener">${esc(new URL(link).hostname)}</a>.` : ''}</p>
<p>${p.ideas.map(i => `<span class="idea">${esc(i)}</span>`).join(' ')}</p>
<details class="report"><summary>Report this piece</summary>
<label>What is wrong with it?
<select><option value="harmful">It is harmful or hateful</option><option value="private">It shares something private</option><option value="copied">It copies someone’s work</option><option value="spam">It is spam</option><option value="other">Something else</option></select></label>
<label>Anything to add? (optional)<textarea maxlength="1000" rows="3"></textarea></label>
<button type="button">Send report</button><p role="status"></p></details>
</footer>
</article>
${more.length ? `<section><h2 class="more">More from the commons</h2>${list(more, allAuthors)}</section>` : ''}
<script src="/slides.js" defer></script>
<script src="/commons.js" defer></script>`,
  });
}

// The front page is web/index.html; here it gets what is new, and the link to the App Store once the app is out.
function frontPage(html, pieces, finds) {
  const fill = (from, to, text) => {
    const start = html.indexOf(from), end = html.indexOf(to, start);
    if (start < 0 || end < 0) throw new Error(`web/index.html has lost its place for ${from}`);
    html = html.slice(0, start) + text + html.slice(end + to.length);
  };
  // Pictures from YouTube stay off this page: they would tell Google about every visitor.
  const drawn = finds.filter(f => !f.youTube).slice(0, 3), pictured = pieces.filter(p => p.picture).slice(0, 3);
  fill('<!-- latest -->', '<!-- latest -->', `${pictured.length ? `<section class="latest"><div class="top"><h2>Grown and shared</h2><a href="/commons/">Everything in the commons</a><p>Pieces that grew out of people’s journals, published for anyone to read.</p></div>
<ul class="grown">
${pictured.map(p => `<li><a href="/commons/${p.id}/"><img src="/commons/${p.id}/picture.png" alt="" loading="lazy" width="${p.picture.width}" height="${p.picture.height}">${esc(p.title)}</a><span class="small muted">${esc(allAuthors.get(p.author).name)} · ${kindOf(p)}</span></li>`).join('\n')}
</ul></section>` : ''}
${drawn.length ? `<section class="latest"><div class="top"><h2>Finds from around the web</h2><a href="/commons/finds/">All finds</a><p>Articles, news and talks worth a minute, in short cards.</p></div>
${findsOf.small(drawn)}</section>` : ''}`);
  if (inStore) {
    fill('<!-- store -->', '<!-- /store -->', `<a class="store" href="https://apps.apple.com/app/id${APP}">Get it on the App Store</a>`);
    fill('<!-- app-banner -->', '<!-- app-banner -->', `<meta name="apple-itunes-app" content="app-id=${APP}">`);
  }
  return html;
}

const about = () => page({
  title: 'About the commons', description: 'How pieces get into the SlowClaw commons, how they reach readers, and how to report one.',
  url: `${SITE}/commons/about/`, feed: `${SITE}/commons/feed.xml`, feedTitle: 'SlowClaw commons',
  body: `<article class="piece"><h1>About the commons</h1>
<p>SlowClaw is a journal you speak into. Some entries grow into something finished: an essay, a scene, a picture, a short film. When their author taps <strong>Publish</strong>, the piece comes here, for anyone to read.</p>
<h2>How a piece finds its readers</h2>
<p>There are no likes, no follower counts and no trending list. In SlowClaw, a reader’s own agent compares the commons with the ideas in that reader’s journal, and brings a piece to their Discover page when it fills a gap, takes an idea further or argues well against it. That happens on the reader’s side. Authors do not learn who was matched, or why.</p>
<h2>What is public and what is not</h2>
<p>Only the published piece is public, with its author’s public name. Journals are never published, and no piece comes here without its author’s tap. Authors can take a piece out again in the app; it leaves these pages within a few hours.</p>
<h2>Finds are something else</h2>
<p><a href="/commons/finds/">Finds</a> are nobody’s pieces. They are short cards about good things elsewhere on the web, each with its source. An AI agent looks for them, reads the original, and writes and draws the card. A card says only what the original says, and nothing about any reader or their journal.</p>
<h2>What does not belong here</h2>
<ul><li>Hate, harassment, threats, or sexual or violent content meant to shock or harm.</li><li>Private details about other people.</li><li>Work copied from someone else.</li><li>Spam and advertising.</li></ul>
<p>Every piece has a <strong>Report</strong> link at the bottom. A piece that several people report is taken down until it has been reviewed, and authors who keep breaking these rules lose their place here. In the app, readers can also block an author.</p>
<h2>Contact</h2>
<p>Questions and requests: <a href="mailto:${CONTACT}">${CONTACT}</a>. The full rules are in the <a href="/terms/">terms</a>. SlowClaw is open source.</p>
<h2>Follow without SlowClaw</h2>
<p>The whole commons has an <a href="/commons/feed.xml">RSS feed</a>, and so does every author.</p></article>`,
});

function rss({ title, description, url, self, pieces, authors }) {
  const item = p => {
    const a = authors.get(p.author), picture = pictureOf(p), film = filmOf(p);
    const html = `${p.rest ? slidesOf(p).map(s => `<p><img src="${esc(pageOf(p) + s.file)}" alt="${esc(wordsIn(s.svg))}"></p>`).join('') : picture ? `<p><img src="${esc(picture)}" alt="${esc(altOf(p))}"></p>` : ''}${film ? `<p><a href="${esc(pageOf(p))}">Watch the film</a></p>` : ''}${p.kind === 'script' ? `<pre>${esc(p.body)}</pre>` : prose(p)}`;
    return `<item>
<title>${esc(p.title)}</title>
<link>${esc(pageOf(p))}</link>
<guid isPermaLink="true">${esc(pageOf(p))}</guid>
<dc:creator>${esc(a.name)}</dc:creator>
<pubDate>${new Date(p.published_at).toUTCString()}</pubDate>
<description>${esc(p.summary)}</description>
${p.ideas.map(i => `<category>${esc(i)}</category>`).join('')}
<content:encoded>${esc(html)}</content:encoded>
</item>`;
  };
  return `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
<channel>
<title>${esc(title)}</title>
<link>${esc(url)}</link>
<description>${esc(description)}</description>
<language>en</language>
<atom:link href="${esc(self)}" rel="self" type="application/rss+xml"/>
${pieces.slice(0, FEED_LENGTH).map(item).join('\n')}
</channel>
</rss>
`;
}

// ---------- pictures ----------
async function drawPictures(out, pieces, collections, finds) {
  const drawable = [...pieces.map(p => [p, join(out, 'commons', p.id, 'picture.png')]), ...collections.map(c => [c, join(out, 'commons', 'collections', c.id, 'cover.png')])]
    .filter(([x]) => safeSvg(plain(x.svg)));
  const paintings = from ? join(from, '..', 'painting.jpg') : `${SUPABASE_URL}/functions/v1/commons-picture`;
  const previews = finds.slice(0, FIND_PREVIEWS).filter(f => !f.youTube);
  if (!drawable.length && !previews.length) return;
  const { chromium } = createRequire(join(process.cwd(), 'x.js'))('playwright');
  const browser = await chromium.launch(process.env.CHROME_CHANNEL ? { channel: process.env.CHROME_CHANNEL } : {});
  try {
    const context = await browser.newContext({ viewport: { width: 960, height: 540 }, javaScriptEnabled: false, offline: true });
    const tab = await context.newPage();
    const draw = async (svg, path) => {
      const ratio = shape(svg), width = ratio < 1 ? 1080 : 960, height = Math.round(width / ratio);
      await tab.setViewportSize({ width, height });
      await tab.setContent(`<style>body{margin:0}svg{display:block;width:${width}px;height:${height}px}</style>${svg}`);
      await tab.screenshot({ path });
      return { width, height };
    };
    for (const [p, path] of drawable) {
      const first = await filled(p.svg, p.id, paintings);
      if (!first) continue;
      p.picture = await draw(first, path);
      // All or none: a story with a page missing makes no sense.
      if (p.has_film || !Array.isArray(p.slides) || !p.slides.length || !p.slides.every(s => safeSvg(plain(s)))) continue;
      const others = await Promise.all(p.slides.map(s => filled(s, p.id, paintings)));
      if (others.includes(null)) continue;
      p.rest = [];
      for (const [i, svg] of p.slides.entries()) {
        const file = `slide-${i + 2}.png`;
        p.rest.push({ file, svg, ...await draw(others[i], join(path, '..', file)) });
      }
    }
    for (const f of previews) { await draw(f.svg, join(out, 'commons', 'finds', f.id, 'picture.png')); f.preview = true; }
  } finally { await browser.close(); }
}

// ---------- start ----------
const args = process.argv.slice(2);
const from = args.includes('--from') ? args[args.indexOf('--from') + 1] : null;
const data = from ? JSON.parse(await readFile(from, 'utf8')) : await published();
const inStore = from ? args.includes('--in-store') : await isInStore();
const state = createHash('sha256').update(JSON.stringify([data, inStore])).digest('hex');
if (args.includes('--state')) {
  console.log(state);
} else {
  const out = args[0];
  if (!out || out.startsWith('--')) throw new Error('Say where to write: node tools/commons/build.mjs <folder>');
  const authors = allAuthors = new Map(data.authors.map(a => [a.id, a]));
  const pieces = data.pieces.filter(p => authors.has(p.author) && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(p.id));
  const put = async (path, text) => { await mkdir(join(out, path, '..'), { recursive: true }); await writeFile(join(out, path), text); };
  for (const p of pieces) await mkdir(join(out, 'commons', p.id), { recursive: true });
  // Only what has a piece to show, in the author's order.
  const collections = (data.collections || []).filter(c => authors.has(c.author) && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(c.id))
    .map(c => ({ ...c, pieces: pieces.filter(p => p.collection_id === c.id && p.author === c.author).sort((a, b) => a.position - b.position || a.published_at.localeCompare(b.published_at)) }))
    .filter(c => c.pieces.length)
    // The one that grew last comes first: pieces are newest first.
    .sort((a, b) => pieces.findIndex(p => p.collection_id === a.id) - pieces.findIndex(p => p.collection_id === b.id));
  for (const c of collections) {
    for (const p of c.pieces) p.collection = c;
    await mkdir(join(out, 'commons', 'collections', c.id), { recursive: true });
  }
  const finds = findsOf.usable(data.finds);
  for (const f of finds) await mkdir(join(out, 'commons', 'finds', f.id), { recursive: true });
  await drawPictures(out, pieces, collections, finds);

  // Two others: first from different authors, then those that share a subject, then the newest.
  const others = p => pieces.filter(x => x !== p && !(p.collection && x.collection === p.collection)).map((x, i) => [x, (x.author !== p.author ? 4 : 0) + x.ideas.filter(t => p.ideas.includes(t)).length * 2 - i / 1000])
    .sort((a, b) => b[1] - a[1]).slice(0, 2).map(x => x[0]);
  for (const p of pieces) await put(`commons/${p.id}/index.html`, piecePage(p, authors.get(p.author), others(p)));
  for (const c of collections) await put(`commons/collections/${c.id}/index.html`, collectionPageHtml(c, authors.get(c.author)));

  await findsOf.write(finds, put);

  const feed = `${SITE}/commons/feed.xml`, words = 'Essays, scenes, pictures and films that grew out of people’s journals.';
  const stories = pieces.filter(p => p.rest), films = pieces.filter(p => p.has_film);
  if (films.length) await put('commons/clips/index.html', page({ title: 'Clips · SlowClaw commons', description: 'Short clips and films that grew out of people’s journals.', url: `${SITE}/commons/clips/`, feed, feedTitle: 'SlowClaw commons',
    body: `<h1>Clips</h1>\n<p class="lead">Short clips and films that grew out of people’s journals.</p>\n${clipRow(films)}` }));
  await put('commons/index.html', page({ title: 'The commons · SlowClaw', description: words, url: `${SITE}/commons/`, feed, feedTitle: 'SlowClaw commons', finds: finds.length > 0,
    body: `<h1>The commons</h1>\n<p class="lead">${words} Published from <a href="/">SlowClaw</a>, newest first. <a href="/commons/about/">How it works</a></p>\n${films.length ? `<section><h2 class="more"><a href="/commons/clips/">Clips</a></h2>\n${clipRow(films.slice(0, 3))}</section>\n` : ''}${stories.length ? `<p class="small"><a href="/commons/picture-stories/">Picture stories to swipe through</a> · ${stories.length}</p>\n` : ''}${finds.length ? `<section class="new-finds"><h2 class="more"><a href="/commons/finds/">Finds from around the web</a></h2>${findsOf.small(finds.slice(0, 3))}</section>\n` : ''}${list(pieces, authors)}` }));
  if (stories.length) await put('commons/picture-stories/index.html', page({ title: 'Picture stories · SlowClaw commons', description: 'Ideas and scenes told in a few pictures, to swipe through.', url: `${SITE}/commons/picture-stories/`, feed, feedTitle: 'SlowClaw commons',
    body: `<h1>Picture stories</h1>\n<p class="lead">Ideas and scenes told in a few pictures, to swipe through.</p>\n${list(stories, authors)}` }));
  await put('commons/feed.xml', rss({ title: 'SlowClaw commons', description: words, url: `${SITE}/commons/`, self: feed, pieces, authors }));
  await put('commons/about/index.html', about());

  const writers = [...authors.values()].filter(a => pieces.some(p => p.author === a.id));
  for (const a of writers) {
    const own = pieces.filter(p => p.author === a.id), single = own.filter(p => !p.collection), self = `${authorPage(a)}feed.xml`, site = https(a.url);
    const description = `What ${a.name} has published from SlowClaw.`;
    await put(`commons/by/${a.id}/index.html`, page({ title: `${a.name} · SlowClaw commons`, description, url: authorPage(a), feed: self, feedTitle: a.name,
      body: `<h1>${esc(a.name)}</h1>\n<p class="lead">${own.length} ${own.length === 1 ? 'piece' : 'pieces'} in the commons.${site ? ` <a href="${esc(site)}" rel="noopener">${esc(new URL(site).hostname)}</a> ·` : ''} <a href="feed.xml">RSS</a></p>\n${shelf(collections.filter(c => c.author === a.id))}\n${single.length ? `${single.length < own.length ? '<h2 class="more">Single pieces</h2>\n' : ''}${list(single, authors)}` : ''}` }));
    await put(`commons/by/${a.id}/feed.xml`, rss({ title: `${a.name} · SlowClaw commons`, description, url: authorPage(a), self, pieces: own, authors }));
  }

  const newest = own => own.map(p => p.updated_at).sort().at(-1);
  const place = (loc, at) => `<url><loc>${esc(loc)}</loc>${at ? `<lastmod>${new Date(at).toISOString()}</lastmod>` : ''}</url>`;
  await put('sitemap.xml', `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${[place(`${SITE}/`), place(`${SITE}/commons/`, newest(pieces)), place(`${SITE}/commons/about/`), ...(finds.length ? [place(`${SITE}/commons/finds/`, newest(finds)), ...finds.map(f => place(findsOf.pageOf(f), f.updated_at))] : []), ...(stories.length ? [place(`${SITE}/commons/picture-stories/`, newest(stories))] : []), ...(films.length ? [place(`${SITE}/commons/clips/`, newest(films))] : []),
    ...writers.map(a => place(authorPage(a), newest(pieces.filter(p => p.author === a.id)))), ...collections.map(c => place(collectionPage(c), newest(c.pieces))), ...pieces.map(p => place(pageOf(p), p.updated_at))].join('\n')}
</urlset>
`);
  await put('robots.txt', `User-agent: *\nAllow: /\n\nSitemap: ${SITE}/sitemap.xml\n`);
  await put('index.html', frontPage(await readFile(join(out, 'index.html'), 'utf8'), pieces, finds));
  // For the hourly look in pages.yml.
  await put('commons/state.txt', state + '\n');
  console.log(`The commons: ${pieces.length} pieces by ${writers.length} authors, ${pieces.filter(p => p.picture).length} pictures, ${finds.length} finds.`);
}
