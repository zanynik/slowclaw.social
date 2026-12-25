// Renders a flat clip (docs/clip-styles.md). Usage: node render.mjs PROJECT [--stills]
// PROJECT holds film.json and film.js, and build/ with timeline.json and mix.wav from the idea-to-video skill.
// --stills writes build/stills.jpg, two moments of every line, and renders nothing else.
import { spawnSync } from 'node:child_process';
import { createServer } from 'node:http';
import { createRequire } from 'node:module';
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync, rmSync } from 'node:fs';
import { cpus } from 'node:os';
import { join, resolve, extname, basename } from 'node:path';
import { fileURLToPath } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright');
const HERE = fileURLToPath(new URL('.', import.meta.url)), P = resolve(process.argv[2]), FPS = 30;
const read = f => JSON.parse(readFileSync(join(P, f), 'utf8'));
const film = read('film.json'), tl = read('build/timeline.json');
const FONTS = { 'Patrick Hand': 'patrick-hand', Anton: 'anton', Bricolage: 'bricolage', 'Bricolage Regular': 'bricolage-regular', Fraunces: 'fraunces', 'Fraunces Italic': 'fraunces-italic' };
const page = `<!doctype html><meta charset="utf-8"><style>*{margin:0}body{width:1080px;height:1920px;overflow:hidden}
${Object.entries(FONTS).map(([n, f]) => `@font-face{font-family:"${n}";src:url(/kit/fonts/${f}.woff2)}`).join('')}</style><body>
<script>window.DATA=${JSON.stringify({ film, tl }).replace(/</g, '\\u003c')}</script>
<script type="module">import { start } from '/kit/kit.js'; import film from '/film/film.js'; await start(film);</script>`;
const server = createServer((q, r) => {
  const u = new URL(q.url, 'http://x').pathname, type = { '.js': 'text/javascript', '.woff2': 'font/woff2' }[extname(u)];
  if (u === '/') return r.writeHead(200, { 'Content-Type': 'text/html' }).end(page);
  const file = u === '/film/film.js' ? join(P, 'film.js') : u === '/kit/kit.js' ? join(HERE, 'kit.js') : u.startsWith('/kit/fonts/') ? join(HERE, 'fonts', basename(u)) : null;
  if (!file || !type || !existsSync(file)) return r.writeHead(404).end();
  r.writeHead(200, { 'Content-Type': type }).end(readFileSync(file));
}).listen(0, '127.0.0.1');
await new Promise(ok => server.once('listening', ok));

const browser = await chromium.launch();
async function open() {
  const p = await browser.newPage({ viewport: { width: 1080, height: 1920 } }), errors = [];
  p.on('pageerror', e => errors.push(e.message));
  await p.goto(`http://127.0.0.1:${server.address().port}/`);
  await p.waitForFunction('window.ready', null, { timeout: 15000 }).catch(() => { throw new Error('the film did not start: ' + errors.join('; ')); });
  return { p, shot: async t => { await p.evaluate(t => window.seek(t), t); return p.screenshot({ type: 'jpeg', quality: 93 }); } };
}
const run = (cmd, args) => { const r = spawnSync(cmd, args, { stdio: ['ignore', 'inherit', 'inherit'] }); if (r.status) throw new Error(cmd + ' failed'); };
const dir = join(P, 'build', 'flat'); rmSync(dir, { recursive: true, force: true }); mkdirSync(dir, { recursive: true });
try {
  if (process.argv.includes('--stills')) {
    const { shot } = await open(), at = tl.lines.flatMap(l => [l.t0 + (l.t1 - l.t0) * .35, l.t1 + .1]).concat(tl.total - .3);
    for (const [i, t] of at.entries()) writeFileSync(join(dir, String(i).padStart(3, '0') + '.jpg'), await shot(t));
    run('ffmpeg', ['-y', '-loglevel', 'error', '-i', join(dir, '%03d.jpg'), '-vf', `scale=270:-1,tile=7x${Math.ceil(at.length / 7)}`, '-frames:v', '1', join(P, 'build', 'stills.jpg')]);
    console.log('look at', join(P, 'build', 'stills.jpg'));
  } else {
    const n = Math.floor(tl.total * FPS), workers = Math.max(1, Math.min(4, cpus().length)); let next = 0, done = 0;
    await Promise.all(Array.from({ length: workers }, async () => {
      const { shot } = await open();
      while (next < n) { const i = next++; writeFileSync(join(dir, String(i).padStart(5, '0') + '.jpg'), await shot(i / FPS)); if (++done % 150 === 0) console.log(`${done} of ${n} frames`); }
    }));
    const out = join(P, (film.title || 'film').replace(/[^\w .-]/g, '').trim() + '.mp4'), tmp = join(P, 'build', 'tmp.mp4');
    run('ffmpeg', ['-y', '-loglevel', 'error', '-framerate', String(FPS), '-i', join(dir, '%05d.jpg'), '-i', join(P, 'build', 'mix.wav'), '-map', '0:v', '-map', '1:a', '-af', 'loudnorm=I=-15:TP=-1.5:LRA=11',
      '-ar', '48000', '-c:v', 'libx264', '-crf', '19', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '192k', '-shortest', '-movflags', '+faststart', tmp]);
    renameSync(tmp, out); console.log('done:', out);
  }
} finally { await browser.close(); server.close(); rmSync(dir, { recursive: true, force: true }); }
