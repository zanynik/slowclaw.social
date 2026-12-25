// A short list as a stack of cards: one card per point, one simple moving picture on each.
const C = ['#ff5b3a', '#3b6cf6', '#0f9d7a'];
const ink = '#1d1a26';
const ART = [
  `<g id="lamp" data-c="540 640"><path d="M540 640 V760" stroke="${ink}" stroke-width="12"/><path d="M440 860 L490 760 H590 L640 860 Z" fill="#ffcf56"/></g><path id="glow" d="M440 868 L330 1180 H750 L640 868 Z" fill="#ffcf56" opacity=".5"/>
   <rect x="300" y="1090" width="250" height="90" rx="40" fill="#fff"/><rect x="270" y="1140" width="310" height="90" rx="34" fill="#ffe9df"/><rect x="660" y="1130" width="130" height="16" rx="8" fill="${ink}"/><path d="M680 1146 V1230 M770 1146 V1230" stroke="${ink}" stroke-width="12"/><g id="cup"><rect x="700" y="1084" width="44" height="46" rx="8" fill="#fff"/></g>`,
  `<rect x="250" y="820" width="580" height="330" rx="36" fill="#fff"/><text x="300" y="945" font-size="70" fill="${ink}">I keep</text><text id="type" x="300" y="1040" font-size="70" fill="${C[1]}"></text><rect id="caret" x="300" y="985" width="10" height="70" fill="${ink}"/>`,
  `<g id="you" data-c="360 1230"><circle cx="360" cy="880" r="84" fill="#fff"/><path d="M230 1230 q0 -230 130 -230 t130 230 z" fill="#fff"/><path d="M380 868 v12 M410 868 v12" stroke="${ink}" stroke-width="12" stroke-linecap="round"/><path id="m1" d="M384 912 h30" stroke="${ink}" stroke-width="10" stroke-linecap="round"/></g>
   <g id="old" data-c="720 1230"><circle cx="720" cy="880" r="84" fill="#bfe8dc"/><path d="M590 1230 q0 -230 130 -230 t130 230 z" fill="#bfe8dc"/><path d="M670 868 v12 M700 868 v12" stroke="${ink}" stroke-width="12" stroke-linecap="round"/><path id="m2" d="M666 912 h30" stroke="${ink}" stroke-width="10" stroke-linecap="round"/></g>`,
];
const TITLE = [['Describe', 'the room'], ['Finish the', 'sentence'], ['Argue with', 'last week']];
export default {
  build: k => `<g id="intro" data-c="540 800"><text x="540" y="720" font-size="170" text-anchor="middle" fill="${ink}">Empty</text><text x="540" y="890" font-size="170" text-anchor="middle" fill="${ink}">head?</text>
      <g id="three" data-c="540 1140"><circle cx="540" cy="1140" r="150" fill="${C[0]}"/><text x="540" y="1210" font-size="200" text-anchor="middle" fill="#fff">3</text></g></g>
    ${ART.map((a, i) => `<g id="card${i}" data-c="540 1900"><rect x="110" y="260" width="860" height="1080" rx="64" fill="${C[i]}" filter="url(#soft)"/>
      <text x="180" y="440" font-size="150" fill="#fff" opacity=".45">${i + 1}</text>${TITLE[i].map((r, j) => `<text x="320" y="${380 + j * 92}" font-size="90" fill="#fff">${r}</text>`).join('')}${a}</g>`).join('')}
    <g id="end" data-c="540 860"><circle cx="540" cy="820" r="300" fill="#fff" filter="url(#soft)"/><path id="ring" d="M540 580 a240 240 0 1 1 -.1 0" fill="none" stroke="${C[0]}" stroke-width="44" stroke-linecap="round"/><text id="clock" x="540" y="872" font-size="150" text-anchor="middle" fill="${ink}">2:00</text></g>`,
  frame(t, k) {
    const { L, E, p } = k, last = L(4) - .15;
    k.set('intro', { o: t < L(1) ? 1 : 0, s: p(t, .1, .5, 'back') }); k.set('three', { s: p(t, L(0) + 1, .5, 'back'), r: k.sway(t, 2, 6) });
    ART.forEach((_, i) => {
      const up = p(t, L(i + 1) - .2, .55, 'back'), under = [1, 2].filter(d => i + d <= 2 && t > L(i + d + 1) - .2).reduce((a, d) => a + p(t, L(i + d + 1) - .2, .5), 0), off = p(t, last, .4, 'inout');
      k.set('card' + i, { y: 2000 * (1 - up) - under * 46 + 1900 * off, s: 1 - under * .05, r: (1 - up) * 14 + (i - 1) * 1.6 });
    });
    k.set('lamp', { r: k.sway(t, 2.4, 7) }); k.set('cup', { y: Math.abs(k.sway(t, 1.6, 8)) }); document.getElementById('glow').setAttribute('opacity', .4 + k.sway(t, 2.4, .12));
    const s = 'avoiding…', n = Math.floor(k.clamp((t - L(2) - 1.6) / 1) * s.length), type = document.getElementById('type'); type.textContent = s.slice(0, n);
    k.set('caret', { x: k.measure(s.slice(0, n), 70) + 8, o: Math.floor(t * 3) % 2 });
    const talk = Math.sin(t * 16) > 0, first = Math.floor(t / .9) % 2 === 0;
    document.getElementById('m1').setAttribute('stroke-width', first && talk ? 34 : 10); document.getElementById('m2').setAttribute('stroke-width', !first && talk ? 34 : 10);
    k.set('you', { r: first ? 4 : 0 }); k.set('old', { r: first ? 0 : -4 });
    k.set('end', { s: p(t, last + .15, .5, 'back') }); k.pen('ring', 1 - .12 * k.clamp((t - E(4)) / 1.4)); document.getElementById('ring').style.fillOpacity = 0;
    const left = 120 - Math.max(0, Math.floor((t - E(4)) / .45)); document.getElementById('clock').textContent = `${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}`;
  },
};
