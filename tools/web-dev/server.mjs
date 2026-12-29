#!/usr/bin/env node
// Work on the website without an iPhone: serves ../../web in local mode with sample data.
//
//   node tools/web-dev/server.mjs        then open http://localhost:8787
//
// It answers the same /api routes as ios-app/SlowClawApp/Sync/LocalServer.swift (pairing is
// approved at once, edits are kept in memory). No dependencies; nothing here ships to users.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../web/', import.meta.url));
const port = Number(process.env.PORT || 8787);
const ago = (days, hour = 9) => { const d = new Date(Date.now() - days * 864e5); d.setHours(hour, 12, 0, 0); return d.toISOString(); };
const row = (extra, days = 0, hour) => ({ created_at: ago(days, hour), updated_at: ago(days, hour), deleted: false, ...extra });

const slide = (words, colour, extra = '') => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 1350"${extra}><rect width="1080" height="1350" fill="${colour}"/><text x="100" y="600" font-size="96" fill="#fff">${words}</text></svg>`;

const data = {
  device: 'Sample iPhone',
  journals: [
    row({ id: 'journal_1', title: 'Planning the week', body: 'Three things matter this week: finish the draft, call user_a about the venue, and take Friday off.\n\nThe draft is the one I keep avoiding.' }, 0, 8),
    row({ id: 'journal_2', title: '', body: 'Slept badly, but the morning walk helped. I want to keep the walks even when it rains.' }, 0, 7),
    row({ id: 'journal_3', title: 'A reading group', body: 'What if the reading group met every second week and each person brought one page they loved?' }, 1, 21),
    row({ id: 'journal_4', title: 'Loose thought', body: 'Something to come back to.' }, 3, 12),
  ],
  space_items: [
    row({ id: 'item_1', journal_id: 'journal_1', kind: 'todo', text: 'Finish the draft', done: false }, 0),
    row({ id: 'item_2', journal_id: 'journal_1', kind: 'todo', text: 'Call user_a about the venue', done: false }, 0),
    row({ id: 'item_3', journal_id: null, kind: 'todo', text: 'Book Friday off', done: true }, 1),
    row({ id: 'item_4', journal_id: 'journal_2', kind: 'todo', text: 'Buy a rain jacket', done: false }, 0),
    row({ id: 'item_5', journal_id: 'journal_3', kind: 'idea', text: 'Reading group: one loved page each', done: false }, 1),
    row({ id: 'item_6', journal_id: 'journal_3', kind: 'question', text: 'Who would host the first evening?', done: false }, 1),
  ],
  atlas_domains: [
    row({ id: 'reading', title: 'Reading', description: '', sort_order: 0 }, 30),
  ],
  atlas_pages: [
    row({ id: 'idea_group', domain_id: 'reading', parent_id: null, title: 'A reading group', kind: 'Project', status: 'exploring', summary: 'Meet every second week; each person brings one page they loved.', thinking: 'One loved page is enough.\n\nOpen: who hosts?', links: [{ label: 'Notes', url: 'https://example.com/notes' }, { label: 'bad', url: 'javascript:alert(1)' }] }, 21),
    row({ id: 'idea_host', domain_id: 'reading', parent_id: 'idea_group', title: 'Find a host for the first evening', kind: '', status: 'spark', summary: '', links: [] }, 1),
  ],
  atlas_snippets: [
    row({ id: 'snip_journal_3', journal_id: 'journal_3', page_ids: ['idea_group', 'idea_host'], type: 'progress', text: 'Settled the format: every second week, one loved page each.', reflection: '', at: ago(1) }, 1),
  ],
  works: [
    row({ id: 'work_script', page_id: 'idea_host', title: 'The reading group: a short film', kind: 'script', summary: 'Scenes grown from journal entries.', published_url: null,
      cover: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300"><rect width="400" height="300" fill="#1d2b4f"/></svg>' }, 0),
    row({ id: 'work_notes', page_id: null, title: 'Loose notes', kind: 'essay', summary: '', published_url: null,
      cover: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 3" onload="alert(1)"><rect width="4" height="3"/></svg>' }, 2),
    row({ id: 'book-idea', page_id: null, title: 'Four Chairs', kind: 'book', summary: 'How a kitchen became a reading group.', gaps: 'What happens when nobody reads?', published_url: null, cover: null }, 9),
    row({ id: 'quote-cards', page_id: null, title: 'Quote cards', kind: 'card', summary: '', published_url: null, cover: null }, 8),
  ],
  works_agent_runs: [
    { id: 'run_1', started_at: ago(0), finished_at: ago(0), summary: 'Wrote scene 1 from the newest journal.', session_url: 'https://claude.ai/code/session_example123' },
    { id: 'run_0', started_at: ago(3), finished_at: ago(3), summary: 'Older run.', session_url: 'javascript:alert(1)' },
  ],
  blocks: [
    { ...row({ id: 'block_1', work_id: 'work_script', parent_id: null, position: 1, title: 'Scene 1: the first evening', stage: 'image',
      body: 'INT. KITCHEN – NIGHT\n\nFour chairs. Each guest holds one page. Nobody wants to read first.\n\nThe kettle clicks off. MIRA turns her page face down, then face up again. Someone coughs.',
      history: [{ at: ago(6), body: 'INT. KITCHEN – NIGHT\n\nFour chairs. Nobody wants to read first.\n\nThe kettle clicks off. MIRA turns her page face down, then face up again.' }],
      svg: '<svg xmlns="http://www.w3.org/2000/svg" width="960" height="540" viewBox="0 0 960 540"><rect width="960" height="540" fill="#f1dfb8"/><circle cx="480" cy="270" r="80" fill="#f2a93b"/></svg>', image: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', video: '00000000-0000-4000-8000-000000000001/block_1-0a1b2c.mp4', caption: 'Storyboard: four chairs around a table', action: 'publish', action_to: '', done_at: ago(4), done_url: 'javascript:alert(1)', commons_id: 'four-chairs-0a1b2c', journal_ids: ['journal_3'] }, 5), revised_at: ago(1), updated_at: ago(0) },
    { ...row({ id: 'block_2', work_id: 'work_script', parent_id: null, position: 2, title: 'Scene 2: the page', stage: 'text', video: 'https://example.com/a.mp4',
      body: 'A guest reads her page aloud. The others listen with their eyes on the table. When she is done, nobody says that it was good. The next one turns the page over and begins, too fast at first.', history: [], image: 'data:image/svg+xml;base64,PHN2Zz4=', svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" onload="alert(1)"><rect width="10" height="10"/></svg>', caption: '', action: 'share', action_to: '',
      done_at: null, done_url: null, commons_id: '"><b>', journal_ids: [] }, 6), created_at: ago(9), revised_at: ago(6), surfaced_at: ago(6) },
    { ...row({ id: 'block_3', work_id: 'work_notes', parent_id: null, position: 1, title: 'Why four chairs', stage: 'video',
      clip: { journal_id: 'journal_3', quotes: ['Four chairs are enough to begin with.'], mood: 'warm' },
      body: 'Four chairs are enough to begin with.', history: [], image: null, svg: null, caption: '', action: 'publish', action_to: '',
      done_at: null, done_url: null, journal_ids: ['journal_3'] }, 7), revised_at: ago(7) },
    { ...row({ id: 'block_4', work_id: 'quote-cards', parent_id: null, position: 1, title: 'One page each', stage: 'image',
      body: 'Bring the page you would save from a fire.', history: [], image: null, caption: '', action: 'publish', action_to: '',
      svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 1350"><rect width="1080" height="1350" fill="#f1dfb8"/></svg>',
      done_at: ago(8), done_url: null, commons_id: 'one-page-each-0f0e0d', journal_ids: ['journal_3'] }, 8), revised_at: ago(8) },
    // A slideshow, and one with an unsafe slide, which shows only its first picture.
    ...[['block_7', 'How a table fills', 11, ''], ['block_8', 'One bad slide', 12, ' onload="alert(1)"']].map(([id, title, days, bad]) => (
      { ...row({ id, work_id: 'quote-cards', parent_id: null, position: 2, title, stage: 'image',
        body: 'First one chair.\n\nThen two.\n\nThen a table.', history: [], image: null, caption: '', action: 'publish', action_to: '',
        svg: slide('First one chair.', '#1d2b4f'), slides: [slide('Then two.', '#7a3350'), slide('Then a table.', '#2e8c6a', bad)],
        done_at: null, done_url: null, journal_ids: ['journal_3'] }, days), revised_at: ago(days) })),
    // An idea for a book of two pieces, waiting for an answer.
    { ...row({ id: 'block_6', work_id: 'book-idea', parent_id: null, position: 0, title: 'Four Chairs', stage: 'text', gathers: ['block_4', 'block_2'],
      body: 'Both ask what a page needs before it can be read aloud.', history: [], image: null, svg: null, caption: '', action: 'none', action_to: '',
      done_at: null, done_url: null, journal_ids: [] }, 10), revised_at: ago(10) },
    // An idea for a short clip, waiting for an answer.
    { ...row({ id: 'block_5', work_id: 'work_script', parent_id: 'block_2', position: 3, title: 'The page nobody claims', stage: 'video',
      body: 'Four pages on the table, and one that nobody wrote.', history: [], image: null, svg: null, caption: '', action: 'none', action_to: '',
      done_at: null, done_url: null, journal_ids: [] }, 9), revised_at: ago(9) },
  ],
  // Published, and improved by the agent since then.
  block_reactions: [
    row({ id: 'react_1', block_id: 'block_1', work_id: 'work_script', kind: 'approve', note: '' }, 5),
    row({ id: 'react_2', block_id: 'block_1', work_id: 'work_script', kind: 'note', note: 'Show what they hold.' }, 5),
  ],
  finds: [
    row({ id: 'find_1', rank: 2, role: 'challenge', page_ids: ['idea_group'], title: 'Why most reading groups fall apart', url: 'https://example.com/groups', source: 'Example Review', author: 'user_a', format: 'essay', minutes: 9, published_on: '2024-03-02',
      gist: 'Groups that never agree on one book lose their shared conversation within a few months.', why: 'Your format lets everyone bring a different page. This is the best case against that.', question: 'What would hold your group together without a shared book?',
      hook: 'The groups that last all read the same book', svg: slide('One book.', '#7a3350'), slides: [slide('No shared talk.', '#1d2b4f'), slide('Read it.', '#2e8c6a')] }, 0),
    row({ id: 'find_2', rank: 1, role: 'gap', page_ids: ['idea_host', 'gone'], title: 'How a library starts fifty groups a year', url: 'https://www.youtube.com/watch?v=abcdefghijk', source: 'Example Library', author: '', format: 'video', minutes: 14, published_on: null,
      hook: 'Fifty new reading groups a year, from one library', starts_at: 125, gist: 'A librarian shows the first evening, minute by minute.', why: 'You have no plan for the first evening yet.', question: '' }, 1),
    row({ id: 'find_4', rank: 3, role: 'extend', surprise: true, page_ids: [], title: 'How eels find the sea', url: 'https://example.com/eels', source: 'Example Nature', author: '', format: 'article', minutes: 6, published_on: null,
      gist: 'Nobody has ever seen them arrive.', why: 'Nothing you write about is near this.', question: 'What do you know the way to without knowing how?' }, 0),
    row({ id: 'find_3', role: 'extend', page_ids: ['idea_group'], title: 'An unsafe link', url: 'javascript:alert(1)', source: '', author: '', format: 'article', minutes: null, published_on: null, gist: '', why: '', question: '' }, 1),
  ],
  find_reactions: [],
  discover_runs: [
    { id: 'drun_1', started_at: ago(0), finished_at: ago(0), summary: 'Two finds for A reading group.', searches: ['why reading groups fail', 'how to host a first book club evening'] },
  ],
};

const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.json': 'application/json' };
const send = (res, status, body, type = 'application/json') => { res.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' }); res.end(body); };
const json = (res, value, status = 200) => send(res, status, JSON.stringify(value));

async function body(req) {
  let raw = '';
  for await (const chunk of req) raw += chunk;
  try { return JSON.parse(raw || '{}'); } catch { return {}; }
}

createServer(async (req, res) => {
  const path = new URL(req.url, 'http://localhost').pathname;
  if (path === '/mode.js') return send(res, 200, "window.SLOWCLAW_MODE = 'local';\n", 'text/javascript');
  if (path === '/api/pair/start') return json(res, { ok: true, expires: Date.now() / 1000 + 180 });
  if (path === '/api/pair/poll') return json(res, { token: 'dev', device: data.device });
  if (path.startsWith('/api/')) {
    if (req.headers.authorization !== 'Bearer dev') return json(res, { error: 'pair this browser first' }, 401);
    if (path === '/api/data') {
      const live = list => list.filter(r => !r.deleted);
      return json(res, { ...data, journals: live(data.journals), space_items: live(data.space_items) });
    }
    if (path === '/api/signout') return json(res, { ok: true });
    if (path === '/api/save' && req.method === 'POST') {
      const { table, row: incoming } = await body(req);
      const list = data[table];
      if (!Array.isArray(list) || !incoming?.id || !['journals', 'space_items'].includes(table)) return json(res, { error: 'could not save' }, 400);
      const i = list.findIndex(r => r.id === incoming.id);
      const saved = { ...(i >= 0 ? list[i] : {}), ...incoming };
      if (i >= 0) list[i] = saved; else list.push(saved);
      return json(res, { row: saved });
    }
    return json(res, { error: 'not found' }, 404);
  }
  const file = normalize(join(root, path === '/' ? 'index.html' : path));
  if (!file.startsWith(root)) return json(res, { error: 'not found' }, 404);
  try { send(res, 200, await readFile(file), types[extname(file)] || 'application/octet-stream'); }
  catch { json(res, { error: 'not found' }, 404); }
}).listen(port, () => console.log(`SlowClaw web (local mode, sample data): http://localhost:${port}`));
