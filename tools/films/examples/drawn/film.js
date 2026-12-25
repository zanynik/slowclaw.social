// An explainer, drawn by hand while it is told: one picture that grows, not a row of slides.
const COL = ['#d7263d', '#f46036', '#f2b134', '#3ba55d', '#2e86de', '#6a4c93'];
const AIR = [[250, 800], [470, 730], [700, 810], [880, 740], [330, 960], [590, 910], [800, 980]];
// Where one blue ray goes from ball to ball.
const BLUE = ['M536 520 L470 730 L330 960 L120 1120', 'M556 520 L700 810 L590 910 L640 1200', 'M576 520 L880 740 L800 980 L960 1140'];
export default {
  build: k => `<rect id="blue" width="1080" height="1920" fill="#bfe0f2"/>
    <g filter="url(#boil)" fill="none" stroke="${k.S.ink}" stroke-width="9" stroke-linecap="round" stroke-linejoin="round">
      <g id="sun" data-c="540 300"><circle cx="540" cy="300" r="112" fill="#ffd95a"/>
        ${[...Array(12)].map((_, i) => { const a = i * Math.PI / 6, c = Math.cos(a), s = Math.sin(a); return `<line x1="${540 + c * 145}" y1="${300 + s * 145}" x2="${540 + c * 190}" y2="${300 + s * 190}"/>`; }).join('')}</g>
      <g id="white"><path d="M540 520 V1240" stroke="#fff" stroke-width="74"/><path d="M500 520 V1240"/><path d="M580 520 V1240"/></g>
      <g id="rays">${COL.map((c, i) => `<path d="M${540 + (i - 2.5) * 13} 520 C${540 + (i - 2.5) * 13} 760 ${540 + (i - 2.5) * 130} 900 ${540 + (i - 2.5) * 150} 1240" stroke="${c}" stroke-width="22"/>`).join('')}</g>
      <g id="air">${AIR.map(([x, y], i) => `<g id="a${i}" data-c="${x} ${y}"><circle cx="${x}" cy="${y}" r="42" fill="#fff"/><path d="M${x - 14} ${y - 4} v2 M${x + 14} ${y - 4} v2 M${x - 12} ${y + 14} q12 10 24 0" stroke-width="7"/></g>`).join('')}</g>
      <path id="red" d="M520 520 C530 800 505 1000 520 1290" stroke="${COL[0]}" stroke-width="24"/>
      ${BLUE.map((d, i) => `<path id="b${i}" d="${d}" stroke="${COL[4]}" stroke-width="20"/>`).join('')}
      <g id="hill"><path d="M-20 1350 Q300 1230 620 1320 T1100 1290 V1960 H-20 Z" fill="#cfe3b4"/>
        <g id="kid" data-c="540 1290"><circle cx="540" cy="1160" r="40" fill="${k.S.bg}"/><path d="M540 1200 V1275 M540 1220 L500 1190 M540 1220 L585 1185 M540 1275 L515 1325 M540 1275 L565 1325"/></g></g>
    </g>`,
  frame(t, k) {
    const { L, E, p } = k, all = L(5) - .2;
    k.pen('sun', p(t, 0, 1.1, 'inout')); k.set('sun', { r: k.sway(t, 6, 5) });
    k.show('white', t, L(0) + .5, L(1) - .1); k.pen('white', p(t, L(0) + .5, .7));
    k.show('rays', t, L(1), L(2) + .1); k.pen('rays', p(t, L(1), E(1) - L(1), 'linear'));
    AIR.forEach((_, i) => k.set('a' + i, { s: p(t, L(2) + i * .1, .4, 'back'), x: k.sway(t, 2.6, 9, i / 7), y: k.sway(t, 3.1, 9, i / 5) }));
    k.show('red', t, L(3) - .05, all); k.pen('red', p(t, L(3), .8));
    BLUE.forEach((_, i) => { k.show('b' + i, t, L(4)); k.pen('b' + i, p(t, L(4) + i * .3, 1.2, 'linear')); });
    k.show('blue', t, all, 1e9, 1.6);
    k.set('hill', { y: 800 * (1 - p(t, all, .9)) }); k.set('kid', { s: p(t, all + .7, .5, 'back'), r: k.sway(t, 2.4, 3) });
  },
};
