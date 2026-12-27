// The pages of the finds (slowclaw.social/commons/finds/): short cards about good things elsewhere on the web, from the
// table commons_finds. build.mjs hands in what both share. The cards look like those in Discover (web/app.js, findCard).
const FINDS_ON_A_PAGE = 20;
const WORDS = 'Good things from around the web in short cards: articles, news and talks worth a minute, and the original if you want more.';
const FORMATS = { article: 'Article', essay: 'Essay', news: 'News', paper: 'Paper', video: 'Video', podcast: 'Podcast', book: 'Book' };
const SCRIPTS = '<script src="/slides.js" defer></script>\n<script src="/commons.js" defer></script>';

// The video's id, from the addresses YouTube uses. As in web/app.js.
function youTubeID(address) {
  let u; try { u = new URL(address); } catch { return null; }
  const parts = u.pathname.split('/').filter(Boolean);
  const id = u.protocol !== 'https:' ? null : u.hostname === 'youtu.be' ? parts[0]
    : !['youtube.com', 'www.youtube.com', 'm.youtube.com'].includes(u.hostname) ? null
    : u.pathname === '/watch' ? u.searchParams.get('v') : parts.length === 2 && ['shorts', 'embed', 'live'].includes(parts[0]) ? parts[1] : null;
  return /^[A-Za-z0-9_-]{11}$/.test(id || '') ? id : null;
}
const still = f => `https://i.ytimg.com/vi/${f.youTube}/hqdefault.jpg`;
const clock = s => (s >= 3600 ? Math.floor(s / 3600) + ':' + String(Math.floor(s / 60) % 60).padStart(2, '0') : Math.floor(s / 60)) + ':' + String(s % 60).padStart(2, '0');

export function findPages({ SITE, FEED_LENGTH, esc, https, safeSvg, shape, wordsIn, page }) {
  const pageOf = f => `${SITE}/commons/finds/${f.id}/`;
  const feed = `${SITE}/commons/finds/feed.xml`;
  const pagePath = n => n === 1 ? 'commons/finds/' : `commons/finds/page-${n}/`;

  // A card needs its picture: the video's still, or a drawing. With one unsafe slide only the first is shown.
  const usable = rows => (rows || [])
    .filter(f => /^[a-z0-9]+(-[a-z0-9]+)*$/.test(f.id) && !/^page-\d+$/.test(f.id) && https(f.url))
    .map(f => ({ ...f, youTube: youTubeID(f.url), rest: Array.isArray(f.slides) && f.slides.length && f.slides.every(safeSvg) ? f.slides : null }))
    .filter(f => f.youTube || safeSvg(f.svg));

  // Drawings go into the page itself: small, sharp, and never an address on this site that opens as a document.
  const drawn = (svg, alt, { lazy = false, name = '' } = {}) => {
    const ratio = shape(svg), width = ratio < 1 ? 1080 : 960;
    return `<img${name ? ` class="${name}"` : ''} src="data:image/svg+xml;base64,${Buffer.from(svg).toString('base64')}" alt="${esc(alt)}" width="${width}" height="${Math.round(width / ratio)}"${lazy ? ' loading="lazy"' : ''}>`;
  };

  function picture(f) {
    if (f.youTube) {
      const start = Number.isInteger(f.starts_at) && f.starts_at > 0 ? f.starts_at : 0;
      // A link, so that it works without the script; commons.js plays it in place.
      return `<div class="video"><a class="still" href="${esc(f.url)}" rel="noopener" data-video="${f.youTube}" data-start="${start}" aria-label="${esc('Play ' + f.title)}"><img src="${still(f)}" alt="" loading="lazy"><span class="play" aria-hidden="true">▶</span>${start ? `<span class="starts">Starts at ${clock(start)}</span>` : ''}</a></div>`;
    }
    if (!f.rest) return drawn(f.svg, wordsIn(f.svg), { name: 'picture' });
    const all = [f.svg, ...f.rest];
    return `<div class="strip${shape(f.svg) < 1 ? ' upright' : ''}" tabindex="0" role="group" aria-label="${all.length} slides">
${all.map((svg, i) => drawn(svg, `Slide ${i + 1} of ${all.length}. ${wordsIn(svg)}`, { lazy: i > 0 })).join('\n')}
</div>`;
  }

  const month = f => f.published_on ? new Date(f.published_on + 'T12:00:00Z').toLocaleDateString('en-US', { month: 'short', year: 'numeric', timeZone: 'UTC' }) : '';
  const length = f => f.minutes ? `${f.minutes} min${['video', 'podcast'].includes(f.format) ? '' : ' read'}` : '';
  const from = f => [f.source, f.author === f.source ? '' : f.author, FORMATS[f.format], length(f), month(f)].filter(Boolean).join(' · ');
  const verb = f => ({ video: 'Watch', podcast: 'Listen', book: 'See the book' })[f.format] || 'Read';

  const card = (f, alone = false) => `<article class="card find">
${picture(f)}
${alone ? `<h1>${esc(f.hook)}</h1>` : `<h2><a href="/commons/finds/${f.id}/">${esc(f.hook)}</a></h2>`}
<p>${esc(f.gist)}</p>
<a class="source-line" href="${esc(f.url)}" rel="noopener"><span><span class="original">${esc(f.title)}</span><span class="muted small">${esc(from(f))}</span></span><span class="small">${verb(f)} ↗</span></a>
</article>`;
  const note = '<p class="small muted">An AI reads the original, then writes and draws the card in its own words. It can be wrong, so the original counts. If something is wrong, or it is your work and you want the card gone, <a href="/support/">write to us</a>.</p>';

  // The newest or most alike ones, small and side by side.
  const small = finds => `<ul class="small-finds">
${finds.map(f => `<li><a href="/commons/finds/${f.id}/">${f.youTube ? `<img src="${still(f)}" alt="" loading="lazy">` : drawn(f.svg, '', { lazy: true })}<span>${esc(f.hook)}</span></a><span class="small muted">${esc(f.source)}</span></li>`).join('\n')}
</ul>`;
  const alike = (f, finds) => finds.filter(x => x !== f).map((x, i) => [x, x.topics.filter(t => f.topics.includes(t)).length - i / 1000])
    .sort((a, b) => b[1] - a[1]).slice(0, 3).map(x => x[0]);

  const one = (f, finds) => page({
    title: `${f.hook} · SlowClaw finds`, description: f.gist, url: pageOf(f), feed, feedTitle: 'SlowClaw finds', finds: true,
    picture: f.youTube ? still(f) : f.preview ? `${pageOf(f)}picture.png` : null, article: { published_at: f.shared_at },
    body: `<div class="finds">
${card(f, true)}
<p>${f.topics.map(t => `<span class="idea">${esc(t)}</span>`).join(' ')}</p>
${note}
</div>
${finds.length > 1 ? `<section><h2 class="more">More finds</h2>${small(alike(f, finds))}</section>` : ''}
<p><a href="/commons/finds/">All finds</a></p>
${SCRIPTS}`,
  });

  const many = (finds, n, last) => page({
    title: `Finds${n > 1 ? `, page ${n}` : ''} · SlowClaw commons`, description: WORDS, url: `${SITE}/${pagePath(n)}`, feed, feedTitle: 'SlowClaw finds', finds: true,
    body: `<div class="finds">
<h1>Finds</h1>
<p class="lead">${WORDS} <a href="/commons/finds/feed.xml">RSS</a></p>
${finds.map(f => card(f)).join('\n') || '<p class="muted">Nothing here yet.</p>'}
${last > 1 ? `<nav class="pages" aria-label="Pages">${n > 1 ? `<a rel="prev" href="/${pagePath(n - 1)}">← Newer</a>` : '<span></span>'}${n < last ? `<a rel="next" href="/${pagePath(n + 1)}">Earlier →</a>` : ''}</nav>` : ''}
${note}
</div>
${SCRIPTS}`,
  });

  const rss = finds => `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
<channel>
<title>SlowClaw finds</title>
<link>${SITE}/commons/finds/</link>
<description>${esc(WORDS)}</description>
<language>en</language>
<atom:link href="${feed}" rel="self" type="application/rss+xml"/>
${finds.slice(0, FEED_LENGTH).map(f => `<item>
<title>${esc(f.hook)}</title>
<link>${esc(pageOf(f))}</link>
<guid isPermaLink="true">${esc(pageOf(f))}</guid>
<pubDate>${new Date(f.shared_at).toUTCString()}</pubDate>
<description>${esc(`${f.gist} (${f.title}, ${from(f)}: ${f.url})`)}</description>
${f.topics.map(t => `<category>${esc(t)}</category>`).join('')}
</item>`).join('\n')}
</channel>
</rss>
`;

  async function write(finds, put) {
    for (const f of finds) await put(`commons/finds/${f.id}/index.html`, one(f, finds));
    const last = Math.max(1, Math.ceil(finds.length / FINDS_ON_A_PAGE));
    for (let n = 1; n <= last; n++) await put(`${pagePath(n)}index.html`, many(finds.slice((n - 1) * FINDS_ON_A_PAGE, n * FINDS_ON_A_PAGE), n, last));
    await put('commons/finds/feed.xml', rss(finds));
    // For the front page of slowclaw.social (web/app.js).
    await put('commons/finds/latest.json', JSON.stringify(finds.slice(0, 3).map(f => ({ id: f.id, hook: f.hook, source: f.source, kind: FORMATS[f.format] }))));
  }
  return { usable, small, pageOf, write };
}
