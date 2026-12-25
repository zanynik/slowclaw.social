// The stage for flat clips: one SVG of 1080x1920 that is drawn anew for any time t, so frames can be rendered
// in any order. A film gives build(k), which returns the SVG once, and frame(t, k), which places everything for t.
const { film: J, tl } = window.DATA;
const NS = 'http://www.w3.org/2000/svg';
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
const EASE = {
  linear: x => x,
  out: x => 1 - (1 - x) ** 3,
  inout: x => x < .5 ? 4 * x ** 3 : 1 - (-2 * x + 2) ** 3 / 2,
  back: x => 1 + 2.7 * (x - 1) ** 3 + 1.7 * (x - 1) ** 2,          // lands with a small overshoot
  bounce: x => { const n = 7.5625, d = 2.75; return x < 1 / d ? n * x * x : x < 2 / d ? n * (x -= 1.5 / d) * x + .75 : x < 2.5 / d ? n * (x -= 2.25 / d) * x + .9375 : n * (x -= 2.625 / d) * x + .984375; },
};
// Each look: colours, font, texture and how the captions look. film.json can change any of it under "style".
export const LOOKS = {
  drawn:  { bg: '#f6f1e4', ink: '#22304a', accent: '#e4572e', soft: '#7fb7d9', font: 'Patrick Hand', caption: 'plain', captionY: 1500, captionSize: 84, grain: .10 },
  words:  { bg: '#111111', ink: '#fff8ec', accent: '#ffd23e', soft: '#ff5a5f', font: 'Anton', caption: 'none', grain: .06 },
  cutout: { bg: '#20435c', ink: '#fff6e0', accent: '#f2a541', soft: '#8fb8a8', font: 'Fraunces', caption: 'plain', captionY: 330, captionSize: 76, captionInk: '#33202b', grain: .20 },
  cards:  { bg: '#ffcf56', ink: '#1d1a26', accent: '#ff5b3a', soft: '#ffffff', font: 'Bricolage', caption: 'words', captionY: 1530, captionSize: 70, grain: 0 },
  chat:   { bg: '#e9e4f5', ink: '#1f1b2e', accent: '#6b4ce6', soft: '#ffffff', font: 'Bricolage', caption: 'none', grain: 0 },
};
const S = { ...LOOKS[J.look], ...(J.style || {}) };
if (!LOOKS[J.look]) throw new Error('film.json needs a look: ' + Object.keys(LOOKS).join(', '));
const el = id => document.getElementById(id) || (() => { throw new Error('no element with id ' + id); })();
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/'/g, '’');
const measure = (() => { const c = document.createElement('canvas').getContext('2d'); return (s, size, font = S.font) => { c.font = `${size}px ${font}`; return c.measureText(s).width; }; })();

const k = {
  S, lines: tl.lines, end: tl.total, clamp, esc, measure,
  /** When line i starts and ends being spoken. */
  L: i => tl.lines[i].t0, E: i => tl.lines[i].t1,
  /** 0 to 1 from time a, taking d seconds. */
  p: (t, a, d = .5, ease = 'out') => EASE[ease](clamp((t - a) / d)),
  mix: (a, b, x) => a + (b - a) * x,
  /** Place an element: x, y (moved by), s (size), r (degrees), o (opacity). It turns and grows around data-c="x y". */
  set(id, { x = 0, y = 0, s = 1, sx = s, sy = s, r = 0, o = 1 } = {}) {
    const e = el(id), [cx, cy] = (e.dataset.c || '540 960').split(' ').map(Number);
    e.setAttribute('transform', `translate(${x + cx} ${y + cy}) rotate(${r}) scale(${sx || 1e-4} ${sy || 1e-4}) translate(${-cx} ${-cy})`);
    e.setAttribute('opacity', o);
  },
  /** Show an element only from a to b, with a short fade (0 for a cut). */
  show(id, t, a, b = 1e9, fade = .2) { el(id).setAttribute('opacity', t < a || t >= b ? 0 : fade ? clamp((t - a) / fade) * clamp((b - t) / fade) : 1); },
  /** Draw the strokes of a group one after another, as a pen would: x from 0 to 1. Fills come at the end. */
  pen(id, x) {
    const all = [...el(id).querySelectorAll('path,line,circle,rect,ellipse,polyline,polygon')];
    if (el(id).getTotalLength) all.unshift(el(id));
    const len = all.map(e => e.getTotalLength()), sum = len.reduce((a, b) => a + b, 0); let at = x * sum;
    all.forEach((e, i) => { const l = len[i], d = clamp(at / l); e.style.strokeDasharray = l + 1; e.style.strokeDashoffset = (l + 1) * (1 - d); e.style.strokeOpacity = d ? 1 : 0; e.style.fillOpacity = clamp((d - .8) * 5); at -= l; });
  },
  /** The words of line i with the moment each one is spoken (estimated from its length). */
  words(i) {
    const l = tl.lines[i], w = l.cap.replace(/\n/g, ' ').split(' ').filter(Boolean), n = w.map(x => x.length + 2), sum = n.reduce((a, b) => a + b, 0);
    let at = 0; return w.map((word, j) => { const t0 = l.t0 + (l.t1 - l.t0) * at / sum; at += n[j]; return { word, t0, t1: l.t0 + (l.t1 - l.t0) * at / sum }; });
  },
  /** Rows of text that each fill the width, as on a poster. Give the rows of line i; returns SVG. Use postAt to move it. */
  poster(id, i, rows, { x = 90, width = 900, y = 960, gap = 26, max = 420, colors = [] } = {}) {
    const words = k.words(i); let n = 0;
    const size = rows.map(r => Math.min(max, width / measure(r, 100) * 100)), cap = .86;         // Anton: capitals are .86 of the size
    const h = size.reduce((a, b) => a + b * cap + gap, -gap); let at = y - h / 2;
    const out = rows.map((r, j) => {
      at += size[j] * cap; const yy = at; at += gap; let xx = x + (width - measure(r, size[j])) / 2;
      return r.split(' ').map(w => { const at2 = xx, ww = measure(w, size[j]); xx += ww + measure(' ', size[j]);
        const t0 = words[Math.min(n, words.length - 1)].t0; n++;
        return `<g class="w" data-t="${t0}" data-c="${at2 + ww / 2} ${yy - size[j] * cap / 2}"><text x="${at2}" y="${yy}" font-size="${size[j]}" fill="${colors[j] || S.ink}">${esc(w)}</text></g>`; }).join('');
    }).join('');
    return `<g id="${id}">${out}</g>`;
  },
  /** Bring the words of a poster in as they are spoken. how: pop, rise, slam. */
  postAt(id, t, how = 'pop') {
    for (const g of el(id).querySelectorAll('.w')) {
      const q = clamp((t - g.dataset.t + .06) / (how === 'slam' ? .14 : .26)), [cx, cy] = g.dataset.c.split(' ').map(Number);
      const s = how === 'slam' ? 1 + 1.4 * (1 - EASE.out(q)) : how === 'pop' ? Math.max(1e-4, EASE.back(q)) : 1, y = how === 'rise' ? 90 * (1 - EASE.out(q)) : 0;
      g.setAttribute('transform', `translate(${cx} ${cy + y}) scale(${s}) translate(${-cx} ${-cy})`); g.setAttribute('opacity', clamp(q * 3));
    }
  },
  /** A steady wobble for things that should feel alive: sway(t, seconds per turn, size, offset). */
  sway: (t, every = 3, size = 10, off = 0) => size * Math.sin((t / every + off) * 2 * Math.PI),
};

const defs = `<defs>
  <filter id="boil" x="-5%" y="-5%" width="110%" height="110%"><feTurbulence id="boil-n" type="fractalNoise" baseFrequency=".012" numOctaves="2" seed="1"/><feDisplacementMap in="SourceGraphic" scale="9" xChannelSelector="R" yChannelSelector="G"/></filter>
  <filter id="paper" x="-20%" y="-20%" width="140%" height="140%"><feTurbulence type="fractalNoise" baseFrequency=".035" numOctaves="3" seed="4" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="7" xChannelSelector="R" yChannelSelector="G" result="d"/><feDropShadow in="d" dx="4" dy="12" stdDeviation="9" flood-color="#000" flood-opacity=".38"/></filter>
  <filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="14" stdDeviation="16" flood-color="#000" flood-opacity=".16"/></filter>
  <filter id="grain-f" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency=".8" numOctaves="2" seed="7"/><feColorMatrix values="0 0 0 0 .5  0 0 0 0 .5  0 0 0 0 .5  1.6 0 0 0 -.45"/></filter></defs>`;

// Captions: a line is cut into short parts, at a comma or full stop where it can, which change as they are spoken.
let chunks = [];
const cut = () => tl.lines.flatMap((l, i) => {
  const out = []; let cur = [], size = S.captionSize || 80;
  for (const w of k.words(i)) { if (cur.length && measure([...cur, w].map(x => x.word).join(' '), size) > 880) { const stop = cur.findLastIndex(x => /[.,:;!?…”]$/.test(x.word)) + 1 || cur.length; out.push(cur.slice(0, stop)); cur = cur.slice(stop); } cur.push(w); }
  if (cur.length === 1 && out.length && out.at(-1).length > 2) cur.unshift(out.at(-1).pop());                 // no word on its own
  out.push(cur); return out.map((c, j) => ({ words: c, a: c[0].t0 - .06, last: j === out.length - 1, i }));
});
function caption(t) {
  if (S.caption === 'none') return '';
  let n = chunks.findLastIndex(c => t >= c.a); if (n < 0) return '';
  const c = chunks[n], y = S.captionY, size = S.captionSize;
  if (c.last && t > tl.lines[c.i].t1 + .9) return '';
  let x = 540 - measure(c.words.map(w => w.word).join(' '), size) / 2; const x0 = x;
  const body = c.words.map(w => { const at = x; x += measure(w.word + ' ', size); return `<text x="${at}" y="${y}" font-size="${size}" fill="${S.caption === 'words' && t >= w.t0 - .05 && t < w.t1 ? S.accent : S.captionInk || S.ink}">${esc(w.word)}</text>`; }).join('');
  const box = S.caption === 'words' ? `<rect x="${x0 - 34}" y="${y - size * .98}" width="${x - x0 + 50}" height="${size * 1.42}" rx="26" fill="${S.captionBg || '#fff'}"/>` : '';
  return `<g>${box}${body}</g>`;
}

export async function start(film) {
  await Promise.all([...document.fonts].map(f => f.load()));
  chunks = cut();
  document.body.style.background = S.bg;
  document.body.innerHTML = `<svg xmlns="${NS}" width="1080" height="1920" viewBox="0 0 1080 1920" font-family="${S.font}">${defs}
    <rect width="1080" height="1920" fill="${S.bg}"/><g id="film"></g><g id="caption"></g>
    ${S.grain ? `<rect width="1080" height="1920" filter="url(#grain-f)" opacity="${S.grain}" style="mix-blend-mode:${J.look === 'words' ? 'screen' : 'multiply'}"/>` : ''}</svg>`;
  el('film').innerHTML = film.build(k);
  window.seek = t => {
    el('boil-n').setAttribute('seed', 1 + Math.floor(t * 6) % 5);     // hand-drawn lines move a little, six times a second
    film.frame(t, k); el('caption').innerHTML = caption(t);
  };
  window.seek(0); window.ready = true;
}
