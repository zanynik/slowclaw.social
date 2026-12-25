// Two people in a chat. The joke or the disagreement is in the rhythm: who writes, who waits.
const MSG = [ // me: on the right. at: a line of the script, or a divider between them.
  { me: 1, rows: ['Best idea of my life.'], line: 0 }, { rows: ['Write it down.'], line: 1 }, { me: 1, rows: ['No need.', 'I will remember it.'], line: 2 },
  { day: 'Next morning' }, { rows: ['Good morning!', 'How is the idea?'], line: 3 }, { me: 1, rows: ['What idea?'], line: 4 }];
const SIZE = 70, PAD = 46;
let y = 400; const POS = MSG.map(m => { const h = m.day ? 60 : m.rows.length * 88 + 66, at = y; y += h + (m.day ? 60 : 44); return { y: at, h }; });
export default {
  build: k => `<g id="night" opacity="0"><rect width="1080" height="1920" fill="#1f1b38"/></g>
    <g id="thread">${MSG.map((m, i) => {
      const { y, h } = POS[i];
      if (m.day) return `<g id="m${i}" data-c="540 ${y}"><text id="day" x="540" y="${y + 40}" font-size="42" text-anchor="middle" fill="#8a80ad">${m.day}</text></g>`;
      const w = Math.max(...m.rows.map(r => k.measure(r, SIZE))) + PAD * 2, x = m.me ? 1010 - w : 190;
      return `${m.me ? '' : `<g id="f${i}" data-c="115 ${y + h - 55}"><circle cx="115" cy="${y + h - 55}" r="55" fill="#ffb84d"/><path d="M98 ${y + h - 65} v10 M132 ${y + h - 65} v10 M96 ${y + h - 38} q19 18 38 0" stroke="#1f1b2e" stroke-width="8" fill="none" stroke-linecap="round"/></g>`}
        <g id="m${i}" data-c="${m.me ? 1010 : 190} ${y + h}"><rect x="${x}" y="${y}" width="${w}" height="${h}" rx="48" fill="${m.me ? k.S.accent : k.S.soft}" filter="url(#soft)"/>${m.rows.map((r, j) => `<text x="${x + PAD}" y="${y + 98 + j * 88}" font-size="${SIZE}" fill="${m.me ? '#fff' : k.S.ink}">${k.esc(r)}</text>`).join('')}</g>`;
    }).join('')}
      <g id="dots" data-c="260 0">${[0, 1, 2].map(i => `<circle id="d${i}" cx="${890 + i * 40}" cy="0" r="14" fill="${k.S.accent}"/>`).join('')}</g></g>
    <g><rect width="1080" height="300" fill="#fff"/><circle cx="130" cy="205" r="52" fill="#ffb84d"/><path d="M114 195 v10 M146 195 v10 M112 220 q18 17 36 0" stroke="#1f1b2e" stroke-width="8" fill="none" stroke-linecap="round"/><text x="215" y="200" font-size="56" fill="${k.S.ink}">Better Judgement</text><text x="215" y="250" font-size="36" fill="#8a80ad">online, as always</text></g>`,
  frame(t, k) {
    const { L, E, p } = k, night = p(t, E(2) + .35, .5) * (1 - p(t, L(3) - .55, .4));
    document.getElementById('night').setAttribute('opacity', night);
    MSG.forEach((m, i) => { const a = m.day ? E(2) + .75 : L(m.line) - .1; k.set('m' + i, { s: p(t, a, .38, 'back'), o: t < a ? 0 : 1 }); if (!m.me && !m.day) k.set('f' + i, { s: p(t, a, .38, 'back') }); });
    k.set('thread', { y: -140 * p(t, L(4) - .3, .5, 'inout') });
    // Three dots before the last answer: the pause is the joke.
    const wait = t > E(3) + .1 && t < L(4) - .1; k.set('dots', { y: POS[5].y + 70, o: wait ? 1 : 0 });
    [0, 1, 2].forEach(i => k.set('d' + i, { y: -Math.abs(Math.sin(t * 7 - i * .7)) * 16 }));
  },
};
