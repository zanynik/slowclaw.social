// Only words, as big as they go. Each line gets its own poster, colours and move.
const LINES = [
  { rows: ['YOU DON’T', 'NEED A', 'FINISHED', 'THOUGHT'], bg: '#111111', colors: ['#fff8ec', '#fff8ec', '#ffd23e', '#ffd23e'], how: 'rise' },
  { rows: ['TO START', 'TALKING.'], bg: '#ffd23e', colors: ['#111111', '#111111'], how: 'pop' },
  { rows: ['NOBODY', 'HAS ONE.'], bg: '#ff5a5f', colors: ['#fff8ec', '#111111'], how: 'slam' },
  { rows: ['TALKING', 'IS HOW IT', 'GETS', 'FINISHED.'], bg: '#2447f5', colors: ['#ffd23e', '#fff8ec', '#fff8ec', '#ffd23e'], how: 'rise' },
  { rows: ['SO', 'START.'], bg: '#111111', colors: ['#fff8ec', '#ffd23e'], how: 'slam' },
];
export default {
  build: k => LINES.map((l, i) => `<g id="s${i}" data-c="0 960"><rect y="-40" width="1080" height="2000" fill="${l.bg}"/><g id="z${i}">${k.poster('p' + i, i, l.rows, { colors: l.colors, max: 540 })}</g></g>`).join('')
    + `<rect id="cursor" x="490" y="1500" width="100" height="22" fill="${k.S.accent}"/>`,
  frame(t, k) {
    LINES.forEach((l, i) => {
      const a = i ? k.L(i) - .16 : -1, dir = i % 2 ? 1 : -1;
      k.set('s' + i, { x: i ? dir * 1080 * (1 - k.p(t, a, .28, 'inout')) : 0, o: t < a ? 0 : 1 });
      k.set('z' + i, { s: 1 + .05 * k.clamp((t - k.L(i)) / 3), r: i === 2 ? -4 : 0 });
      k.postAt('p' + i, t, l.how);
    });
    k.set('cursor', { o: t > k.E(4) && Math.floor((t - k.E(4)) / .28) % 2 === 0 ? 1 : 0 });
  },
};
