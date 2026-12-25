// A little fable in cut paper. Layers move at different speeds, so the picture has depth.
const hill = (y, h, c, n, off) => { let d = `M-200 ${y}`; for (let i = 0; i < n; i++) d += ` q200 ${i % 2 ? h : -h} 400 0`; return `<path d="${d} V2200 H-200 Z" fill="${c}" filter="url(#paper)" transform="translate(${off} 0)"/>`; };
const tree = (x, y, s, c) => `<g transform="translate(${x} ${y}) scale(${s})" filter="url(#paper)"><rect x="-12" y="-60" width="24" height="120" fill="#5b3a29"/><path d="M0 -330 L95 -50 H-95 Z" fill="${c}"/></g>`;
export default {
  build: k => `<rect width="1080" height="1920" fill="#f08a5d"/><g transform="translate(0 170)">
    <g id="sun" data-c="760 560"><circle cx="760" cy="560" r="150" fill="#ffe3a3" filter="url(#paper)"/></g>
    <g id="far">${hill(980, 120, '#6f9a94', 9, 0)}</g>
    <g id="mid">${hill(1120, 90, '#3f7268', 11, -120)}${[200, 620, 1050, 1500, 1900, 2350].map((x, i) => tree(x, 1130 + i % 2 * 25, .8 + i % 3 * .15, i % 2 ? '#2f5d50' : '#4d8b6f')).join('')}</g>
    <g id="sea"><path d="M-40 1010 H1140 V2000 H-40 Z" fill="#2c6e8f" filter="url(#paper)"/>${[0, 1, 2].map(i => `<path id="w${i}" d="M-200 ${1090 + i * 95} ${'q50 -46 100 0 t100 0 '.repeat(8)} V2100 H-200 Z" fill="${['#3f8fae', '#5fb0c5', '#a5d8dd'][i]}" filter="url(#paper)"/>`).join('')}</g>
    <g id="near"><path d="M-300 1330 q500 -60 1000 0 t1000 0 t1000 0 t1000 0 V2100 H-300 Z" fill="#e8c07d" filter="url(#paper)"/>${[150, 700, 1300, 1800, 2500].map((x, i) => `<path d="M${x} 1345 q-14 -70 -40 -92 M${x} 1345 q0 -80 6 -112 M${x} 1345 q16 -64 44 -84" stroke="#5a7d3a" stroke-width="12" fill="none" stroke-linecap="round"/>`).join('')}</g>
    <g id="snail" data-c="430 1310"><g filter="url(#paper)"><path id="foot" d="M270 1312 q30 -46 120 -44 h110 q50 0 62 -70 q6 -44 46 -44 q48 0 46 52 q-8 106 -104 108 z" fill="#f7d9b0"/>
      <circle cx="400" cy="1205" r="104" fill="#c8553d"/><path d="M400 1205 m0 0 a20 20 0 0 1 38 8 a44 44 0 0 1 -86 8 a68 68 0 0 1 128 -36" fill="none" stroke="#ffe3a3" stroke-width="15" stroke-linecap="round"/></g>
      <g id="eyes" data-c="612 1160"><path d="M592 1165 L574 1086 M628 1165 L648 1086" stroke="#f7d9b0" stroke-width="13" stroke-linecap="round"/><circle cx="574" cy="1082" r="15" fill="#2b2118"/><circle cx="648" cy="1082" r="15" fill="#2b2118"/></g></g>
    <g id="bird" data-c="700 700"><g filter="url(#paper)"><path d="M590 700 q90 -90 210 -30 l70 24 l-70 22 q-90 80 -210 -16 z" fill="#2b2d42"/><path d="M868 692 l46 12 l-48 12 z" fill="#f2a541"/><circle cx="800" cy="682" r="9" fill="#fff"/></g><g id="wing" data-c="700 690"><path d="M650 700 q20 -150 130 -160 q-10 110 -50 165 z" fill="#565a7c" filter="url(#paper)"/></g></g></g>`,
  frame(t, k) {
    const { L, E, p, mix } = k, shore = p(t, L(3) - .3, 1.6, 'inout');
    // The snail walks on the spot while the world goes by. It stops to think, and at the sea.
    const pause = p(t, L(1), .5), on = p(t, L(2) + 1.2, .6), run = Math.min(t, L(1)) + (t > L(2) + 1.2 ? Math.min(t, L(4)) - L(2) - 1.2 : 0), go = t > L(4) ? 0 : 1 - pause + on;
    k.set('far', { x: -run * 14, y: 700 * shore }); k.set('mid', { x: -run * 44, y: 800 * shore }); k.set('near', { x: -run * 95 });
    k.set('sun', { y: mix(0, 330, k.clamp(t / k.end)), s: 1 + .02 * k.sway(t, 4, 1) });
    k.set('sea', { y: 900 * (1 - shore) });
    [0, 1, 2].forEach(i => k.set('w' + i, { x: k.sway(t, 5 + i, 60, i / 3), y: k.sway(t, 4, 10, i / 4) }));
    const step = go * Math.sin(t * 5); k.set('snail', { x: 20, y: 24, sx: 1 + .035 * step, sy: 1 - .035 * step }); k.set('eyes', { r: k.sway(t, 2.5, 6) - 14 * (pause - on) });
    const a = p(t, L(1) - .5, 1), away = p(t, E(1) + .2, 1.1, 'inout'), back = p(t, L(3), 1.4);
    const x = mix(mix(-1000, -80, a), 900, away), bx = t < L(3) - .1 ? x : mix(900, 40, back);
    k.set('bird', { x: bx, y: k.sway(t, 1.6, 22) + 60, sx: t < L(3) - .1 ? 1 : -1, r: -4 }); k.set('wing', { sy: .35 + .65 * Math.sin(t * 13), r: -8 });
  },
};
