// SlowClaw web: read and tend your journals, spaces, lists and book.
// Plain JavaScript, no build step. Two modes, set by mode.js:
//   cloud  (slowclaw.social): Supabase Auth + PostgREST; row-level security keeps rows private.
//   local  (served by the iPhone over Wi-Fi): talks only to the phone; nothing goes online.

const MODE = window.SLOWCLAW_MODE === 'local' ? 'local' : 'cloud';
const SUPABASE_URL = 'https://docmtelcjyvfyjlujibb.supabase.co';
const SUPABASE_KEY = 'sb_publishable_w9ZdQLfwKjo56BDs24ziag_tt2_X_Z3';
const SESSION_KEY = MODE === 'local' ? 'slowclaw.local.v1' : 'slowclaw.session.v2';
const KINDS = [
  { id: 'todo', label: 'To-dos', one: 'to-do' },
  { id: 'idea', label: 'Ideas', one: 'idea' },
  { id: 'question', label: 'Questions', one: 'question' },
  { id: 'note', label: 'Notes', one: 'note' },
];

const state = { session: null, journals: [], spaces: [], items: [], book: [], atlas: { domains: [], pages: [], snippets: [] }, works: { works: [], blocks: [], reactions: [], runs: [] }, discover: { finds: [], reactions: [], runs: [] }, loading: false, error: null, query: '' };
const app = document.getElementById('app');

// ---------- tiny DOM helper (text is always set via textContent) ----------
function h(tag, props = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'value') el.value = v;
    else if (k === 'checked') el.checked = !!v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) {
    if (c == null || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

// ---------- storage ----------
function loadSession() {
  try { return JSON.parse(localStorage.getItem(SESSION_KEY) || 'null'); } catch { return null; }
}
function saveSession(s) {
  state.session = s;
  try { s ? localStorage.setItem(SESSION_KEY, JSON.stringify(s)) : localStorage.removeItem(SESSION_KEY); } catch {}
}

// ---------- auth ----------
async function auth(path, body, token) {
  const headers = { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' };
  if (token) headers.Authorization = 'Bearer ' + token;
  const res = await fetch(SUPABASE_URL + path, { method: path === '/auth/v1/user' ? 'PUT' : 'POST', headers, body: JSON.stringify(body) });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const known = {
      invalid_credentials: 'Email or password is incorrect.',
      email_not_confirmed: 'Confirm your email first (check your inbox), then sign in.',
      user_already_exists: 'An account with this email already exists. Sign in instead.',
      weak_password: 'Choose a longer password (at least 10 characters).',
      over_email_send_rate_limit: 'Too many emails were sent. Try again later.',
    };
    throw new Error(known[data.error_code] || data.msg || data.error_description || data.message || 'Request failed.');
  }
  return data;
}

function adopt(data) {
  if (!data.access_token) return false;
  saveSession({
    access: data.access_token,
    refresh: data.refresh_token,
    expires: Date.now() / 1000 + Number(data.expires_in || 3600),
    email: data.user?.email || state.session?.email || '',
  });
  return true;
}

async function token() {
  const s = state.session;
  if (!s) throw new Error('Not signed in.');
  if (s.expires < Date.now() / 1000 + 60) {
    try {
      const data = await auth('/auth/v1/token?grant_type=refresh_token', { refresh_token: s.refresh });
      adopt(data);
    } catch (e) {
      saveSession(null);
      render();
      throw e;
    }
  }
  return state.session.access;
}

// ---------- REST ----------
async function rest(method, path, body) {
  const headers = { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + (await token()), 'Content-Type': 'application/json' };
  if (method === 'POST') headers.Prefer = 'resolution=merge-duplicates,return=representation';
  const res = await fetch(SUPABASE_URL + '/rest/v1/' + path, { method, headers, body: body ? JSON.stringify(body) : undefined });
  if (res.status === 401) { saveSession(null); render(); throw new Error('Session expired. Sign in again.'); }
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.message || 'Request failed (' + res.status + ').');
  return data;
}

// Local mode: the phone's own API, unlocked by the token it issued after the QR scan.
async function phone(method, path, body) {
  const res = await fetch(path, {
    method, headers: { Authorization: 'Bearer ' + state.session.token, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  }).catch(() => { throw new Error('Cannot reach the iPhone. Keep SlowClaw open on it and stay on the same Wi-Fi.'); });
  if (res.status === 401) { signOut(); throw new Error('This browser is no longer paired. Scan the code again.'); }
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.error || 'Request failed (' + res.status + ').');
  return data;
}

function signOut() {
  players.clear();
  if (MODE === 'local' && state.session) phone('POST', 'api/signout').catch(() => {});
  saveSession(null);
  Object.assign(state, { journals: [], spaces: [], items: [], book: [], atlas: { domains: [], pages: [], snippets: [] }, works: { works: [], blocks: [], reactions: [], runs: [] }, discover: { finds: [], reactions: [], runs: [] }, error: null, query: '' });
  render();
}

async function fetchAll(table) {
  const rows = [];
  for (let offset = 0; ; offset += 1000) {
    const page = await rest('GET', `${table}?select=*&deleted=eq.false&order=created_at.desc&limit=1000&offset=${offset}`);
    rows.push(...page);
    if (page.length < 1000) break;
  }
  return rows;
}

// Background refreshes must not rebuild the editor under the cursor.
const editorOpen = () => !!document.querySelector('.editor');
const renderUnlessEditing = () => { if (!editorOpen()) render(); };

async function loadAll() {
  state.loading = true; state.error = null; renderUnlessEditing();
  try {
    if (MODE === 'local') {
      const d = await phone('GET', 'api/data');
      state.atlas = { domains: d.atlas_domains || [], pages: d.atlas_pages || [], snippets: d.atlas_snippets || [] };
      state.works = { works: d.works || [], blocks: d.blocks || [], reactions: d.block_reactions || [], runs: d.works_agent_runs || [] };
      Object.assign(state, { journals: d.journals, spaces: d.spaces, items: d.space_items, book: d.book_nodes, discover: { finds: d.finds || [], reactions: d.find_reactions || [], runs: d.discover_runs || [] } });
    } else {
      if (!state.session.email) {
        const res = await fetch(SUPABASE_URL + '/auth/v1/user', { headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + (await token()) } });
        const user = await res.json().catch(() => ({}));
        if (user.email) saveSession({ ...state.session, email: user.email });
      }
      // The atlas tables are newer: an account without them still loads everything else.
      const optional = table => fetchAll(table).catch(() => []);
      const [journals, spaces, items, book, domains, pages, snippets, works, blocks, reactions, runs, finds, findReacts, findRuns] = await Promise.all([fetchAll('journals'), fetchAll('spaces'),
        fetchAll('space_items'), fetchAll('book_nodes'), optional('atlas_domains'), optional('atlas_pages'), optional('atlas_snippets'),
        optional('works'), optional('blocks'), optional('block_reactions'),
        rest('GET', 'works_agent_runs?select=id,started_at,finished_at,summary,session_url&order=started_at.desc&limit=10').catch(() => []),
        optional('finds'), optional('find_reactions'),
        rest('GET', 'discover_runs?select=id,started_at,summary,searches&order=started_at.desc&limit=5').catch(() => [])]);
      Object.assign(state, { journals, spaces, items, book, atlas: { domains, pages, snippets }, works: { works, blocks, reactions, runs }, discover: { finds, reactions: findReacts, runs: findRuns } });
    }
  } catch (e) {
    state.error = e.message;
  }
  state.loading = false;
  renderUnlessEditing();
}

async function save(table, row, { quiet = false, done = 'Saved', undo = null } = {}) {
  const now = new Date().toISOString();
  const full = { ...row, updated_at: now };
  flash('Saving…');
  try {
    const saved = MODE === 'local'
      ? (await phone('POST', 'api/save', { table, row: full })).row
      : (await rest('POST', `${table}?on_conflict=user_id,id`, [full]))[0];
    if (!saved) throw new Error('Not saved.');
    const list = state[table === 'space_items' ? 'items' : table];
    const i = list.findIndex(r => r.id === saved.id);
    if (saved.deleted || row.deleted) { if (i >= 0) list.splice(i, 1); }
    else if (i >= 0) list[i] = saved; else list.unshift(saved);
    flash(done, { undo });
  } catch (e) {
    flash(e.message, { sticky: true });
    return false;
  }
  if (!quiet) render();
  return true;
}

const uid = prefix => prefix + '_' + (crypto.randomUUID ? crypto.randomUUID()
  : Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join(''));

// One small message in the corner. `undo` adds a button and keeps the message up a little longer.
let flashTimer;
function flash(text, { sticky = false, undo = null } = {}) {
  const el = document.getElementById('status');
  clearTimeout(flashTimer);
  const hide = () => { el.hidden = true; el.replaceChildren(); };
  el.replaceChildren(text, undo ? h('button', { class: 'link', onclick: () => { hide(); undo(); } }, 'Undo') : '');
  el.hidden = !text;
  if (!sticky) flashTimer = setTimeout(hide, undo ? 6000 : 1500);
}

// ---------- routing ----------
function route() {
  const parts = location.hash.replace(/^#\/?/, '').split('/');
  return { view: parts[0] || 'journals', id: decodeURIComponent(parts[1] || '') };
}
const go = hash => { location.hash = hash; };
window.addEventListener('hashchange', () => {
  document.querySelector('.side')?.classList.remove('open');
  if (!['feed', 'work'].includes(route().view)) feedSince = null;
  render();
});

// ---------- helpers ----------
const spaceById = id => state.spaces.find(s => s.id === id);
const sortedSpaces = () => [...state.spaces].sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name));
const words = text => (text.trim().match(/\S+/g) || []).length;
const typing = () => /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement?.tagName || '');
const journalTitle = j => (j.title || '').trim() || (j.body || '').split('\n')[0].slice(0, 60) || 'Untitled';
function dayLabel(iso) {
  const d = new Date(iso), today = new Date();
  const y = new Date(); y.setDate(today.getDate() - 1);
  if (d.toDateString() === today.toDateString()) return 'Today';
  if (d.toDateString() === y.toDateString()) return 'Yesterday';
  return d.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'short', year: d.getFullYear() === today.getFullYear() ? undefined : 'numeric' });
}

// ---------- views ----------
const TITLES = { feed: 'Feed', projects: 'Projects', journals: 'Journal', todos: 'To-dos', book: 'Book', atlas: 'Idea atlas', discover: 'Discover', unsorted: 'Unsorted', new: 'New entry' };
function pageTitle() {
  const r = route();
  if (!state.session) return 'SlowClaw';
  const name = r.view === 'space' ? spaceById(r.id)?.name
    : r.view === 'journal' ? (j => j && journalTitle(j))(state.journals.find(j => j.id === r.id))
    : r.view === 'idea' ? atlasPage(r.id)?.title
    : r.view === 'work' ? workByID(r.id)?.title
    : r.view === 'project' ? (atlasPage(r.id)?.title || 'Other works')
    : TITLES[r.view];
  return name ? name + ' · SlowClaw' : 'SlowClaw';
}

function render() {
  stopPairing();
  // Adding several things in a row: the box you typed in keeps the cursor after the redraw.
  const focused = document.activeElement?.dataset?.add;
  app.replaceChildren(state.session ? shell() : MODE === 'local' ? pairView() : authView());
  document.title = pageTitle();
  if (focused) app.querySelector(`[data-add="${CSS.escape(focused)}"]`)?.focus();
}

// ---------- QR sign-in ----------
const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
const randomHex = n => hex(crypto.getRandomValues(new Uint8Array(n)));

function qrCanvas(text) {
  const qr = qrcode(0, 'M');
  qr.addData(text);
  qr.make();
  const n = qr.getModuleCount(), cell = 6, pad = 4 * cell, size = n * cell + 2 * pad;
  const canvas = h('canvas', { width: size, height: size, class: 'qr', 'aria-label': 'Sign-in code' });
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, size, size);
  ctx.fillStyle = '#000';
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (qr.isDark(r, c)) ctx.fillRect(pad + c * cell, pad + r * cell, cell, cell);
  return canvas;
}

let pairing = null;
function stopPairing() { if (pairing) { clearTimeout(pairing.timer); pairing.stopped = true; pairing = null; } }

// slowclaw.social: the phone seals a fresh session for this browser with `key` (only in the
// QR code) and drops it in a relay that holds it for two minutes. The relay sees ciphertext.
async function cloudQR(box, note) {
  stopPairing();
  const job = pairing = { stopped: false };
  const id = randomHex(32), key = randomHex(32), secret = randomHex(32);
  const call = async (input) => {
    const res = await fetch(SUPABASE_URL + '/functions/v1/cloud-qr', {
      method: 'POST', headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' }, body: JSON.stringify(input) });
    const v = await res.json().catch(() => ({}));
    if (!res.ok || v.error) throw new Error(v.error || 'Request failed');
    return v;
  };
  try {
    const { expires } = await call({ action: 'start', id, secret });
    if (job.stopped) return;
    box.replaceChildren(qrCanvas(JSON.stringify({ type: 'slowclaw-cloud', id, key, expires })));
    const poll = async () => {
      if (job.stopped) return;
      if (Date.now() / 1000 > expires - 2) return cloudQR(box, note);
      try {
        const v = await call({ action: 'poll', id, secret });
        if (v.payload) {
          const raw = Uint8Array.from(atob(v.payload), c => c.charCodeAt(0));
          const k = await crypto.subtle.importKey('raw', Uint8Array.from(key.match(/../g), x => parseInt(x, 16)), { name: 'AES-GCM' }, false, ['decrypt']);
          const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: raw.slice(0, 12), additionalData: new TextEncoder().encode('cloud-qr/' + id) }, k, raw.slice(12));
          const s = JSON.parse(new TextDecoder().decode(plain));
          if (s.nonce !== id || s.expires_at < Date.now() / 1000) throw new Error('This code expired. A new one is shown.');
          call({ action: 'ack', id, secret }).catch(() => {});
          stopPairing();
          adopt({ ...s, user: { email: s.email } });
          go('#/'); render(); loadAll();
          return;
        }
      } catch (e) {
        if (String(e.message).includes('QR_EXPIRED')) return cloudQR(box, note);
        note.textContent = e.message; note.hidden = false;
      }
      job.timer = setTimeout(poll, 2000);
    };
    job.timer = setTimeout(poll, 2000);
  } catch (e) {
    note.textContent = 'Could not show a code: ' + e.message; note.hidden = false;
  }
}

// Local view: the phone approves this browser when it scans the code. No cloud involved.
async function localQR(box, note) {
  stopPairing();
  const job = pairing = { stopped: false };
  const id = randomHex(16), secret = randomHex(32);
  try {
    const res = await fetch('api/pair/start', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id, secret }) });
    const v = await res.json();
    if (!res.ok) throw new Error(v.error || 'Request failed');
    if (job.stopped) return;
    box.replaceChildren(qrCanvas(JSON.stringify({ type: 'slowclaw-local', id })));
    const poll = async () => {
      if (job.stopped) return;
      if (Date.now() / 1000 > v.expires - 2) return localQR(box, note);
      try {
        const r = await fetch('api/pair/poll', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id, secret }) });
        const p = await r.json();
        if (r.status === 404) return localQR(box, note);
        if (p.token) { stopPairing(); saveSession({ token: p.token, email: p.device || 'This iPhone' }); render(); loadAll(); return; }
      } catch { note.textContent = 'Cannot reach the iPhone. Keep SlowClaw open on it.'; note.hidden = false; }
      job.timer = setTimeout(poll, 1500);
    };
    job.timer = setTimeout(poll, 1500);
  } catch (e) {
    note.textContent = 'Could not show a code: ' + e.message; note.hidden = false;
  }
}

function pairView() {
  const box = h('div', { class: 'qr-box' }, h('p', { class: 'muted' }, 'Preparing a code…'));
  const note = h('div', { class: 'notice', hidden: true });
  const view = h('div', { class: 'auth' },
    h('h1', {}, 'SlowClaw on this Wi-Fi'),
    h('p', { class: 'muted' }, 'On your iPhone, open SlowClaw → Settings → Scan a browser\'s sign-in code, and point it at this code. Your journals go straight from the phone to this browser; nothing goes online.'),
    box, note);
  setTimeout(() => localQR(box, note), 0);
  return view;
}

function authView(mode = 'signin', message = '') {
  const email = h('input', { type: 'email', placeholder: 'Email', autocomplete: 'username', required: true });
  const password = h('input', { type: 'password', placeholder: 'Password', autocomplete: mode === 'signup' ? 'new-password' : 'current-password', required: true, minlength: 6 });
  const note = h('div', { class: 'notice', hidden: !message }, message);
  const show = (text) => { note.textContent = text; note.hidden = false; };
  const submit = async (e) => {
    e.preventDefault();
    try {
      if (mode === 'signin') {
        adopt(await auth('/auth/v1/token?grant_type=password', { email: email.value, password: password.value }));
        render(); loadAll();
      } else {
        const data = await auth('/auth/v1/signup', { email: email.value, password: password.value });
        if (adopt(data)) { render(); loadAll(); } else show('Check your email to confirm your account, then sign in.');
      }
    } catch (err) { show(err.message); }
  };
  const swap = (m) => app.replaceChildren(authView(m));
  const box = h('div', { class: 'qr-box' }, h('p', { class: 'muted' }, 'Preparing a code…'));
  setTimeout(() => cloudQR(box, note), 0);
  return h('div', { class: 'auth' },
    h('h1', {}, 'SlowClaw'),
    h('p', { class: 'muted' }, 'Your journals, sorted into spaces with to-dos, ideas, questions and a living book.'),
    h('div', { class: 'card' },
      h('h2', {}, 'Sign in with your iPhone'),
      h('p', { class: 'small muted' }, 'In SlowClaw on your iPhone: Settings → Scan a browser\'s sign-in code. No password needed.'),
      box),
    h('details', {},
      h('summary', { class: 'muted small' }, 'Use email and password instead'),
    h('form', { onsubmit: submit },
      email, password,
      h('button', { class: 'primary', type: 'submit' }, mode === 'signin' ? 'Sign in' : 'Create account'),
      h('div', { class: 'row small' },
        h('button', { class: 'link', type: 'button', onclick: () => swap(mode === 'signin' ? 'signup' : 'signin') },
          mode === 'signin' ? 'Create an account' : 'I already have an account'),
        h('button', { class: 'link', type: 'button', onclick: async () => {
          if (!email.value) return show('Enter your email first.');
          try { await auth('/auth/v1/recover?redirect_to=' + encodeURIComponent('https://slowclaw.social/'), { email: email.value }); show('Password reset email sent.'); } catch (err) { show(err.message); }
        } }, 'Forgot password')))),
      note);
}

function setPasswordView() {
  const password = h('input', { type: 'password', placeholder: 'New password', autocomplete: 'new-password', minlength: 6 });
  const note = h('div', { class: 'notice', hidden: true });
  return h('div', { class: 'auth' },
    h('h1', {}, 'Set a new password'),
    h('form', { onsubmit: async (e) => {
      e.preventDefault();
      try { await auth('/auth/v1/user', { password: password.value }, await token()); go('#/'); render(); loadAll(); }
      catch (err) { note.textContent = err.message; note.hidden = false; }
    } }, password, h('button', { class: 'primary', type: 'submit' }, 'Save password'), note));
}

function shell() {
  const r = route();
  if (r.view === 'set-password') return setPasswordView();
  const side = h('aside', { class: 'side' });
  const openTodos = id => state.items.filter(i => i.space_id === id && i.kind === 'todo' && !i.done).length;
  const navItem = (label, hash, count, active) =>
    h('li', {}, h('button', { class: active ? 'active' : '', onclick: () => go(hash) }, h('span', {}, label), count ? h('span', { class: 'count' }, count) : null));
  const unsorted = state.journals.filter(j => !spaceById(j.space_id));
  side.append(
    h('div', { class: 'brand' }, 'SlowClaw', h('button', { class: 'icon', title: 'Refresh', 'aria-label': 'Refresh', onclick: loadAll }, '↻')),
    h('ul', { class: 'nav' },
      feedBlocks().length ? navItem('Feed', '#/feed', newSinceLook() || '', r.view === 'feed' || r.view === 'work') : null,
      navItem('All journals', '#/journals', state.journals.length, r.view === 'journals'),
      navItem('To-dos', '#/todos', state.items.filter(i => i.kind === 'todo' && !i.done && spaceById(i.space_id)).length, r.view === 'todos'),
      navItem('Book', '#/book', state.book.filter(isPassage).length, r.view === 'book'),
      state.atlas.pages.length ? navItem('Idea atlas', '#/atlas', state.atlas.pages.length, r.view === 'atlas' || r.view === 'idea') : null,
      state.discover.finds.length ? navItem('Discover', '#/discover', visibleFinds().filter(f => !findHas(f.id, 'opened')).length || '', r.view === 'discover') : null,
      navItem('Unsorted', '#/unsorted', unsorted.length, r.view === 'unsorted')),
    h('div', { class: 'nav-title' }, 'Spaces'),
    h('ul', { class: 'nav' },
      state.works.works.some(w => !w.deleted) ? navItem('Projects', '#/projects', '', r.view === 'projects' || r.view === 'project') : null,
      sortedSpaces().map(s => navItem(s.name, '#/space/' + encodeURIComponent(s.id), openTodos(s.id) || '', r.view === 'space' && r.id === s.id)),
      h('li', {}, h('button', { class: 'muted', onclick: addSpace }, '+ New space'))),
    h('div', { class: 'side-foot' },
      MODE === 'local' ? h('span', {}, 'Local view · nothing goes online') : null,
      h('span', {}, /@phone\.slowclaw\.invalid$/.test(state.session.email || '') ? 'Signed in with your iPhone' : state.session.email),
      h('button', { class: 'link', onclick: signOut }, 'Sign out')));

  let content;
  if (state.loading && !state.journals.length && !state.spaces.length) content = h('p', { class: 'muted' }, 'Loading…');
  else if (r.view === 'space') content = spaceView(r.id);
  else if (r.view === 'journal') content = journalView(r.id);
  else if (r.view === 'new') content = journalView(null);
  else if (r.view === 'todos') content = todosView();
  else if (r.view === 'book') content = bookView(r.id);
  else if (r.view === 'atlas') content = atlasView();
  else if (r.view === 'idea') content = ideaView(r.id);
  else if (r.view === 'feed') content = feedView();
  else if (r.view === 'work') content = workView(r.id);
  else if (r.view === 'projects') content = projectsView();
  else if (r.view === 'project') content = projectView(r.id);
  else if (r.view === 'discover') content = discoverView();
  else if (r.view === 'unsorted') content = journalsView('Unsorted', unsorted, 'Journals the phone has not filed yet. Open one to choose a space.');
  else content = journalsView('Journal', state.journals);

  const backdrop = h('div', { class: 'backdrop', onclick: () => side.classList.remove('open') });
  const main = h('main', {},
    h('button', { class: 'menu-btn', 'aria-label': 'Open menu', onclick: () => side.classList.add('open') }, '☰ Menu'),
    state.error ? h('div', { class: 'notice', role: 'alert' }, state.error, ' ', h('button', { class: 'link', onclick: loadAll }, 'Try again')) : null,
    content);
  return h('div', { class: 'shell' }, side, backdrop, main);
}

function journalsView(title, journals, hint) {
  const search = h('input', { type: 'search', class: 'search', placeholder: 'Search  ( / )', 'aria-label': 'Search journals', value: state.query || '' });
  const list = h('div');
  const draw = () => {
    const q = (state.query || '').toLowerCase();
    const shown = [...journals]
      .filter(j => !q || (j.title + ' ' + j.body + ' ' + (spaceById(j.space_id)?.name || '')).toLowerCase().includes(q))
      .sort((a, b) => b.created_at.localeCompare(a.created_at));
    let lastDay = '';
    const nodes = [];
    for (const j of shown) {
      const day = dayLabel(j.created_at);
      if (day !== lastDay) { nodes.push(h('li', { class: 'day' }, day)); lastDay = day; }
      nodes.push(journalRow(j));
    }
    list.replaceChildren(shown.length ? h('ul', { class: 'journals' }, nodes)
      : h('p', { class: 'muted empty' }, q ? `Nothing matches “${state.query.trim()}”.` : 'Nothing here yet. Record a journal on your iPhone and it shows up here.'));
  };
  search.addEventListener('input', () => { state.query = search.value; draw(); });
  draw();
  return h('div', {},
    h('h1', {}, title),
    hint ? h('p', { class: 'muted' }, hint) : null,
    h('div', { class: 'toolbar' }, search, h('button', { onclick: newJournal }, '+ New entry')),
    list);
}

// `withDay` is for lists that are not grouped under day headings.
function journalRow(j, withDay = false) {
  const space = spaceById(j.space_id);
  return h('li', {}, h('button', { onclick: () => go('#/journal/' + encodeURIComponent(j.id)) },
    h('span', { class: 'title' }, journalTitle(j)),
    j.body ? h('span', { class: 'snippet' }, j.body) : null,
    h('span', { class: 'small muted' },
      withDay ? dayLabel(j.created_at) + ', ' : '',
      new Date(j.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }), ' ',
      space && !withDay ? h('span', { class: 'chip' }, space.name) : null)));
}

// One line of a list: tick it (to-dos), click the text to edit it, or remove it.
function itemRow(item) {
  const text = h('span', { class: 'text', tabindex: '0', role: 'button', title: 'Click to edit' }, item.text);
  const edit = () => {
    const input = h('input', { type: 'text', class: 'text', value: item.text, 'aria-label': 'Edit' });
    let finished = false;
    const finish = (keep) => {
      if (finished) return;
      finished = true;
      const next = input.value.trim();
      if (keep && next && next !== item.text) save('space_items', { ...item, text: next });
      else input.replaceWith(text);
    };
    input.addEventListener('keydown', e => { if (e.key === 'Enter') finish(true); if (e.key === 'Escape') finish(false); });
    input.addEventListener('blur', () => finish(true));
    text.replaceWith(input);
    input.focus();
  };
  text.addEventListener('click', edit);
  text.addEventListener('keydown', e => { if (e.key === 'Enter') edit(); });
  const toggle = done => save('space_items', { ...item, done }, done
    ? { done: 'Done', undo: () => save('space_items', { ...state.items.find(i => i.id === item.id) || item, done: false }) } : {});
  const remove = () => save('space_items', { ...item, deleted: true }, { done: 'Removed', undo: () => save('space_items', { ...item, deleted: false }) });
  return h('li', { class: item.done ? 'done' : '' },
    item.kind === 'todo' ? h('input', { type: 'checkbox', checked: item.done, 'aria-label': 'Done: ' + item.text, onchange: e => toggle(e.target.checked) }) : null,
    text,
    item.journal_id && state.journals.some(j => j.id === item.journal_id)
      ? h('button', { class: 'icon', title: 'Open the entry this came from', 'aria-label': 'Open the entry this came from', onclick: () => go('#/journal/' + encodeURIComponent(item.journal_id)) }, '↗')
      : null,
    h('button', { class: 'icon', title: 'Remove', 'aria-label': 'Remove: ' + item.text, onclick: remove }, '×'));
}

// The text box that adds to a list. `key` lets render() give it the cursor back.
function addBox(key, placeholder, make) {
  const input = h('input', { type: 'text', placeholder, 'data-add': key, 'aria-label': placeholder });
  const add = () => {
    const text = input.value.trim();
    if (!text) return input.focus();
    input.value = '';
    save('space_items', { id: uid('item'), journal_id: null, text, done: false, created_at: new Date().toISOString(), deleted: false, ...make() });
  };
  input.addEventListener('keydown', e => { if (e.key === 'Enter') add(); });
  return { input, button: h('button', { onclick: add }, 'Add') };
}

function spaceView(id) {
  const space = spaceById(id);
  if (!space) return h('p', { class: 'muted' }, 'This space no longer exists.');
  const items = state.items.filter(i => i.space_id === id);
  const journals = state.journals.filter(j => j.space_id === id);
  return h('div', {},
    h('h1', {}, space.name),
    h('div', { class: 'toolbar small' },
      h('button', { onclick: () => renameSpace(space) }, 'Rename'),
      h('button', { onclick: () => deleteSpace(space) }, 'Delete space')),
    space.summary ? h('div', { class: 'card' }, h('h2', {}, 'Overview'), h('div', { class: 'summary' }, space.summary)) : null,
    KINDS.map(k => itemsCard(space, k, items.filter(i => i.kind === k.id))),
    h('div', { class: 'card' },
      h('h2', {}, `Journal entries (${journals.length})`),
      journals.length ? h('ul', { class: 'journals' }, journals.map(j => journalRow(j, true))) : h('p', { class: 'muted small' }, 'No entries yet.')));
}

function itemsCard(space, kind, items) {
  const open = items.filter(i => !i.done).sort((a, b) => b.created_at.localeCompare(a.created_at));
  const done = items.filter(i => i.done);
  const add = addBox(kind.id + ':' + space.id, `Add ${kind.one}…`, () => ({ space_id: space.id, kind: kind.id }));
  return h('div', { class: 'card' },
    h('h2', {}, kind.label, done.length && kind.id === 'todo' ? h('span', { class: 'small muted' }, `${done.length} done`) : null),
    open.length ? h('ul', { class: 'items' }, open.map(itemRow)) : h('p', { class: 'muted small' }, `No ${kind.label.toLowerCase()} yet.`),
    kind.id === 'todo' && done.length ? h('details', {}, h('summary', { class: 'small muted' }, 'Show done'), h('ul', { class: 'items' }, done.map(itemRow))) : null,
    h('div', { class: 'add-row' }, add.input, add.button));
}

function journalView(id) {
  // id === null is a new entry that is only stored once it has some text.
  let j = id === null ? null : state.journals.find(x => x.id === id);
  if (id !== null && !j) return h('p', { class: 'muted' }, 'This entry was not found.');
  const isNew = !j;
  if (isNew) j = { id: uid('journal'), title: '', body: '', space_id: null, created_at: new Date().toISOString(), deleted: false };
  let stored = !isNew;
  const title = h('input', { class: 'title-input', type: 'text', value: j.title, placeholder: 'Title', 'aria-label': 'Title' });
  const body = h('textarea', { value: j.body, placeholder: isNew ? 'Write…' : null, 'aria-label': 'Entry text' });
  const count = h('span', {});
  const fit = () => {
    body.style.height = 'auto';
    body.style.height = Math.max(220, body.scrollHeight + 2) + 'px';
    const n = words(body.value);
    count.textContent = n ? ` · ${n} ${n === 1 ? 'word' : 'words'}` : '';
  };
  setTimeout(fit, 0);
  const select = h('select', {},
    h('option', { value: '' }, 'Unsorted'),
    sortedSpaces().map(s => h('option', { value: s.id }, s.name)));
  select.value = j.space_id || '';
  const current = () => ({ ...j, title: title.value.trim(), body: body.value, space_id: select.value || null });
  const dirty = () => { const c = current(); return c.title !== j.title || c.body !== j.body || c.space_id !== (j.space_id || null); };

  // Autosave quietly a moment after typing stops, and when leaving the page. Saves run one
  // after another, so a blur and a page change at the same moment cannot store the entry twice.
  const opened = location.hash;
  let timer, closed = false, left = false, queue = Promise.resolve();
  const persist = () => queue = queue.then(async () => {
    clearTimeout(timer);
    if (closed || !dirty()) return;
    const next = current();
    if (!stored && !next.title && !next.body.trim()) return;
    if (!(await save('journals', next, { quiet: true }))) return;
    j = state.journals.find(x => x.id === next.id) || next;
    if (!stored) {
      stored = true;
      // The address changes before hashchange is heard, so look at the address itself.
      if (!left && location.hash === opened) history.replaceState(null, '', '#/journal/' + encodeURIComponent(next.id));
    }
    // Already on another page: redraw it with the text that was just saved.
    if (left) renderUnlessEditing();
  });
  const later = () => { clearTimeout(timer); timer = setTimeout(persist, 1200); };
  title.addEventListener('input', later);
  body.addEventListener('input', () => { later(); fit(); });
  select.addEventListener('change', () => persist());
  title.addEventListener('blur', () => persist());
  body.addEventListener('blur', () => persist());
  window.addEventListener('hashchange', () => { left = true; persist(); }, { once: true });

  const fromThis = isNew ? [] : state.items.filter(i => i.journal_id === id);
  // As soon as the page is drawn, so that no key pressed right away is lost.
  if (isNew) queueMicrotask(() => body.focus());
  return h('div', { class: 'editor' },
    h('button', { class: 'link', onclick: () => history.back() }, '← Back'),
    title,
    h('div', { class: 'small muted' }, new Date(j.created_at).toLocaleString([], { dateStyle: 'full', timeStyle: 'short' }), count, ' · saves automatically'),
    h('label', { class: 'small muted' }, 'Space', select),
    body,
    h('div', { class: 'toolbar' },
      h('button', { class: 'primary', onclick: () => go('#/') }, 'Done'),
      isNew ? null : h('button', { onclick: () => { if (confirm('Delete this entry?')) { closed = true; clearTimeout(timer); save('journals', { ...j, deleted: true, title: '', body: '' }); go('#/'); } } }, 'Delete')),
    fromThis.length ? h('div', { class: 'card' }, h('h2', {}, 'From this entry'),
      h('ul', { class: 'items' }, fromThis.map(i => h('li', {}, h('span', { class: 'chip' }, KINDS.find(k => k.id === i.kind)?.one || i.kind), h('span', { class: 'text' }, i.text))))) : null,
    ideasFor(isNew ? null : id));
}

// The ideas a journal entry moves, as the iPhone linked them.
function ideasFor(journalID) {
  const s = journalID && state.atlas.snippets.find(x => x.journal_id === journalID);
  const ideas = s ? (s.page_ids || []).map(atlasPage).filter(Boolean) : [];
  if (!ideas.length) return null;
  return h('div', { class: 'card' }, h('h2', {}, 'Ideas · ' + (STEP[s.type] || s.type)),
    h('ul', { class: 'ideas' }, ideas.map(p => ideaRow(p))));
}

function todosView() {
  const spaces = sortedSpaces();
  if (!spaces.length) return h('div', {}, h('h1', {}, 'To-dos'), h('p', { class: 'muted' }, 'Create a space first.'));
  let last = '';
  try { last = localStorage.getItem('slowclaw.todos.space') || ''; } catch {}
  const select = h('select', { 'aria-label': 'Space for the new to-do' }, spaces.map(s => h('option', { value: s.id }, s.name)));
  select.value = spaceById(last) ? last : spaces[0].id;
  select.addEventListener('change', () => { try { localStorage.setItem('slowclaw.todos.space', select.value); } catch {} });
  const add = addBox('todo', 'Add a to-do…', () => ({ space_id: select.value, kind: 'todo' }));
  const groups = spaces.map(s => [s, state.items.filter(i => i.space_id === s.id && i.kind === 'todo' && !i.done)
    .sort((a, b) => b.created_at.localeCompare(a.created_at))]).filter(([, list]) => list.length);
  return h('div', {},
    h('h1', {}, 'To-dos'),
    h('div', { class: 'add-row' }, add.input, select, add.button),
    groups.length
      ? groups.map(([s, list]) => h('div', { class: 'card' },
          h('h2', {}, h('button', { class: 'link', onclick: () => go('#/space/' + encodeURIComponent(s.id)) }, s.name)),
          h('ul', { class: 'items' }, list.map(itemRow))))
      : h('p', { class: 'muted empty' }, 'Nothing to do. To-dos from your recordings show up here.'));
}

// ---------- book ----------
const PALETTE = ['#2563eb', '#ea580c', '#16a34a', '#db2777', '#9333ea', '#0d9488', '#dc2626', '#4f46e5', '#a16207', '#059669'];
const chapterColor = n => PALETTE[Math.abs(n) % PALETTE.length];

const isPassage = n => (n.kind || 'passage') === 'passage';

function bookChapters() {
  const all = [...state.book].filter(n => !n.deleted).sort((a, b) => a.position - b.position);
  const path = all.filter(isPassage);
  const chapters = [];
  for (const n of all) {
    const last = chapters[chapters.length - 1];
    if (last && last.id === n.chapter) last.nodes.push(n);
    else chapters.push({ id: n.chapter, title: n.chapter_title, nodes: [n] });
  }
  return { path, chapters };
}

function bookView() {
  const { path, chapters } = bookChapters();
  if (!path.length) return h('div', {}, h('h1', {}, 'Book'),
    h('p', { class: 'muted empty' }, 'Your book grows on your iPhone as you journal: the passages worth keeping, arranged so that each one leads to the next.'));
  const jump = id => document.getElementById(id)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  const journal = id => state.journals.find(j => j.id === id);
  return h('div', { class: 'book' },
    h('h1', {}, 'Book'),
    h('p', { class: 'muted small' }, `${path.length} passages in ${chapters.length} chapters, arranged on your iPhone so that each passage leads to the next.`),
    h('div', { class: 'card' }, h('h2', {}, 'Contents'),
      h('ol', { class: 'toc' }, chapters.map(c => h('li', {},
        h('button', { class: 'link', onclick: () => jump('c-' + c.id) },
          h('span', { class: 'dot', style: 'background:' + chapterColor(c.id) }), c.title || 'Chapter ' + (c.id + 1)),
        h('span', { class: 'muted small' }, ' · ' + c.nodes.filter(isPassage).length))))),
    chapters.map(c => h('section', { class: 'chapter', id: 'c-' + c.id },
      h('div', { class: 'muted small caps' }, 'Chapter ' + (c.id + 1)),
      h('h2', {}, c.title || 'Untitled'),
      c.nodes.map((n, i) => {
        // A gap marker from the iPhone: the book jumps here. Never shown as the author's words.
        if (!isPassage(n)) return h('p', { class: 'book-line ' + n.kind }, n.text);
        // Passages said in one sitting read as one stretch: the source is named once, after the last.
        const next = c.nodes[i + 1];
        const endsRun = !next || !isPassage(next) || next.journal_id !== n.journal_id;
        const j = endsRun && n.journal_id && journal(n.journal_id);
        return h('div', { class: 'passage' + (endsRun ? '' : ' run'), id: 'p-' + n.id },
          h('p', {}, n.text),
          j ? h('button', { class: 'link small', onclick: () => go('#/journal/' + encodeURIComponent(j.id)) },
            'From “' + journalTitle(j) + '”, ' + dayLabel(j.created_at)) : null);
      }))));
}

// ---------- idea atlas: ideas, and the journal moments that moved them (made on the iPhone) ----------
const STATUS = { spark: 'Spark', exploring: 'Exploring', building: 'Building', shipped: 'Done', parked: 'Parked', 'dead-end': 'Tested: not feasible' };
const STEP = { progress: 'Progress', learning: 'Learning', 'dead-end': 'Dead end', note: 'Note' };
const atlasPage = id => state.atlas.pages.find(p => p.id === id);
const ideaPath = id => state.atlas.snippets.filter(s => (s.page_ids || []).includes(id)).sort((a, b) => b.at.localeCompare(a.at));
const ideaKids = id => state.atlas.pages.filter(p => p.parent_id === id && p.id !== id).sort((a, b) => a.title.localeCompare(b.title));
const safeLinks = p => (Array.isArray(p.links) ? p.links : []).filter(l => l && /^https:\/\//i.test(l.url || ''));

function ideaRow(p, child) {
  const steps = ideaPath(p.id).length;
  return h('li', { class: child ? 'child' : '' }, h('button', { onclick: () => go('#/idea/' + encodeURIComponent(p.id)) },
    h('span', { class: 'status-dot ' + p.status, title: STATUS[p.status] || p.status }),
    h('span', {}, p.title),
    h('span', { class: 'muted small' }, (STATUS[p.status] || p.status) + (steps ? ` · ${steps} ${steps === 1 ? 'entry' : 'entries'}` : ''))));
}

function atlasView() {
  const { domains, pages } = state.atlas;
  const top = d => pages.filter(p => (p.domain_id || null) === d && !atlasPage(p.parent_id)).sort((a, b) => a.title.localeCompare(b.title));
  const sections = [...domains].sort((a, b) => a.sort_order - b.sort_order || a.title.localeCompare(b.title))
    .map(d => ({ title: d.title || d.id, list: top(d.id) }));
  const known = new Set(domains.map(d => d.id));
  const loose = pages.filter(p => !known.has(p.domain_id) && !atlasPage(p.parent_id));
  if (loose.length) sections.push({ title: 'Not in an area', list: loose });
  return h('div', { class: 'atlas' },
    h('h1', {}, 'Idea atlas'),
    h('p', { class: 'muted small' }, `${pages.length} ideas. Your iPhone links each new journal entry to the ideas it moves: progress, a learning, or a dead end.`),
    sections.filter(s => s.list.length).map(s => h('section', { class: 'card' },
      h('h2', {}, s.title),
      h('ul', { class: 'ideas' }, s.list.flatMap(p => [ideaRow(p), ...ideaKids(p.id).map(k => ideaRow(k, true))])))));
}

function ideaView(id) {
  const p = atlasPage(id);
  if (!p) return h('div', {}, h('h1', {}, 'Idea atlas'), h('p', { class: 'muted' }, 'This idea is not here any more.'),
    h('button', { class: 'link', onclick: () => go('#/atlas') }, 'Back to the atlas'));
  const parent = atlasPage(p.parent_id);
  const domain = state.atlas.domains.find(d => d.id === p.domain_id);
  const path = ideaPath(id);
  const journal = jid => state.journals.find(j => j.id === jid);
  return h('div', { class: 'atlas' },
    h('button', { class: 'link small', onclick: () => go('#/atlas') }, '← Idea atlas'),
    h('h1', {}, p.title),
    h('p', { class: 'muted small' }, [STATUS[p.status] || p.status, p.kind, domain?.title].filter(Boolean).join(' · ')),
    parent ? h('p', { class: 'small' }, 'Part of ', h('button', { class: 'link', onclick: () => go('#/idea/' + encodeURIComponent(parent.id)) }, parent.title)) : null,
    p.summary ? h('p', {}, p.summary) : null,
    safeLinks(p).length ? h('p', { class: 'links' }, safeLinks(p).map(l => h('a', { href: l.url, target: '_blank', rel: 'noopener noreferrer' }, l.label || l.url))) : null,
    ideaKids(id).length ? h('section', { class: 'card' }, h('h2', {}, 'Pieces'), h('ul', { class: 'ideas' }, ideaKids(id).map(k => ideaRow(k)))) : null,
    h('section', { class: 'card' }, h('h2', {}, path.length ? `Path · ${path.length}` : 'Path'),
      path.length ? h('ol', { class: 'path' }, path.map(s => {
        const j = s.journal_id && journal(s.journal_id);
        return h('li', { class: 'step ' + s.type },
          h('div', { class: 'muted small' }, (STEP[s.type] || s.type) + ' · ' + dayLabel(s.at)),
          h('p', {}, s.text),
          s.reflection && s.reflection !== 'Linked by hand.' ? h('p', { class: 'muted small' }, s.reflection) : null,
          j ? h('button', { class: 'link small', onclick: () => go('#/journal/' + encodeURIComponent(j.id)) }, 'Open “' + journalTitle(j) + '”') : null);
      })) : h('p', { class: 'muted' }, 'Journal entries that move this idea will show here.')));
}

// ---------- feed: the finished blocks your journaling produced (written by the works agent) ----------
const LOOKED_KEY = 'slowclaw.feed.looked';
const SINCE_KEY = 'slowclaw.feed.since-last-look';
const workByID = id => state.works.works.find(w => w.id === id && !w.deleted);
const changedAt = b => (b.revised_at > b.updated_at ? b.revised_at : b.updated_at) || b.updated_at;
const feedBlocks = () => state.works.blocks.filter(b => !b.deleted && workByID(b.work_id)).sort((a, b) => changedAt(b).localeCompare(changedAt(a)));
const workBlocks = id => state.works.blocks.filter(b => b.work_id === id && !b.deleted)
  .sort((a, b) => (a.position - b.position) || a.created_at.localeCompare(b.created_at));
const reactionsFor = id => state.works.reactions.filter(r => r.block_id === id && !r.deleted).sort((a, b) => a.created_at.localeCompare(b.created_at));
const thumbOf = id => reactionsFor(id).filter(r => r.kind === 'up' || r.kind === 'down').pop()?.kind;
const safeImage = s => typeof s === 'string' && /^data:image\/(png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(s) ? s : null;
// Same rule as the database check (supabase/migrations/20261220140000_blocks_svg.sql). Drawn as an
// <img>, an SVG can neither run scripts nor load anything.
const safeSvg = s => typeof s === 'string' && s.length <= 60000 && /^\s*<svg[\s>]/i.test(s)
  && !/(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)/i
    .test(s.replace(/xmlns(:xlink)?\s*=\s*"http:\/\/www\.w3\.org\/[0-9]{4}\/(svg|xlink)"/gi, '')) ? s : null;
const pictureOf = b => safeSvg(b.svg) ? 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(b.svg) : safeImage(b.image);
// A short film of the block, in the owner's private bucket; same rule as the check on blocks.video.
const safeClip = s => typeof s === 'string' && /^[0-9a-f-]{36}\/[A-Za-z0-9_-]{1,120}\.mp4$/.test(s) ? s : null;
const safeHttps = s => typeof s === 'string' && /^https:\/\//i.test(s) ? s : null;
const lastLook = () => localStorage.getItem(LOOKED_KEY) || '';
const newSinceLook = () => { const l = lastLook(); return feedBlocks().filter(b => !l || changedAt(b) > l).length; };
let feedSince = null; // captured when the feed opens, so highlights stay put while reading

// Which words of a block arrived when; mirrors BlockDiff in ios-app/SlowClawApp/Works/Works.swift.
const tokensOf = s => s.match(/\S+\s*|^\s+/g) || [];
function lcsPairs(a, b) {
  const n = a.length, m = b.length, t = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--) t[i][j] = a[i] === b[j] ? t[i + 1][j + 1] + 1 : Math.max(t[i + 1][j], t[i][j + 1]);
  const pairs = []; let i = 0, j = 0;
  while (i < n && j < m) { if (a[i] === b[j]) { pairs.push([i, j]); i++; j++; } else if (t[i + 1][j] >= t[i][j + 1]) i++; else j++; }
  return pairs;
}
function attribute(versions) {
  if (!versions.length) return [];
  let words = tokensOf(versions[0].body).map(w => [w, versions[0].at]);
  for (const v of versions.slice(1)) {
    const next = tokensOf(v.body), old = words.map(w => w[0].trim()), neu = next.map(w => w.trim());
    let start = 0; while (start < old.length && start < neu.length && old[start] === neu[start]) start++;
    let eo = old.length, en = neu.length; while (eo > start && en > start && old[eo - 1] === neu[en - 1]) { eo--; en--; }
    const stamps = next.map(() => v.at);
    for (let k = 0; k < start; k++) stamps[k] = words[k][1];
    for (let k = 0; k < neu.length - en; k++) stamps[en + k] = words[eo + k][1];
    const a = old.slice(start, eo), b = neu.slice(start, en);
    if (a.length && b.length && a.length * b.length <= 1e6) for (const [i, j] of lcsPairs(a, b)) stamps[start + j] = words[start + i][1];
    words = next.map((w, k) => [w, stamps[k]]);
  }
  const pieces = [];
  for (const [w, at] of words) { const last = pieces[pieces.length - 1]; if (last && last.at === at) last.text += w; else pieces.push({ text: w, at }); }
  return pieces;
}
const versionsOf = b => [...(Array.isArray(b.history) ? b.history : []).filter(v => v && typeof v.body === 'string' && v.at), { at: b.revised_at || b.created_at, body: b.body || '' }];
function freshness(at, since) {
  if (since != null) return at > since ? 'today' : '';
  const age = Date.now() - new Date(at).getTime();
  return age < 864e5 ? 'today' : age < 3 * 864e5 ? 'recent' : '';
}
const sinceMode = () => localStorage.getItem(SINCE_KEY) === '1';
function blockText(b) {
  const since = sinceMode() ? (feedSince ?? lastLook()) : null;
  const script = workByID(b.work_id)?.kind === 'script';
  return h('div', { class: 'block-text' + (script ? ' script' : '') }, attribute(versionsOf(b)).map(p => {
    const f = freshness(p.at, since);
    return f ? h('mark', { class: f, title: 'Added ' + dayLabel(p.at) }, p.text) : p.text;
  }));
}
function legend() {
  return h('p', { class: 'legend small muted' },
    sinceMode() ? [h('mark', { class: 'today' }, 'new since you last looked')] : [h('mark', { class: 'today' }, 'today'), ' ', h('mark', { class: 'recent' }, 'last 3 days')],
    ' · ', h('button', { class: 'link', onclick: () => { localStorage.setItem(SINCE_KEY, sinceMode() ? '0' : '1'); render(); } },
      sinceMode() ? 'Highlight by age' : 'Highlight what is new since I last looked'));
}
async function react(b, kind, note = '') {
  if (MODE === 'local') { flash('React on your iPhone, or on slowclaw.social.'); return; }
  const now = new Date().toISOString();
  if (kind === 'up' || kind === 'down') {
    const current = thumbOf(b.id);
    for (const r of reactionsFor(b.id).filter(r => r.kind === 'up' || r.kind === 'down')) await saveReaction({ ...r, deleted: true, updated_at: now });
    if (current === kind) { render(); return; }
  }
  await saveReaction({ id: uid('react'), block_id: b.id, work_id: b.work_id, kind, note, created_at: now, updated_at: now, deleted: false });
  flash(kind === 'approve' ? 'It goes out on the agent’s next run' : 'Saved');
  render();
}
async function saveReaction(row) {
  try {
    const saved = (await rest('POST', 'block_reactions?on_conflict=user_id,id', [row]))[0] || row;
    const list = state.works.reactions, i = list.findIndex(r => r.id === saved.id);
    if (i >= 0) list[i] = saved; else list.push(saved);
  } catch (e) { flash(e.message, { sticky: true }); }
}
// A picture to share must be a PNG: draw the SVG onto a canvas.
function svgToPng(svg) {
  return new Promise(resolve => {
    const im = new Image();
    im.onload = () => {
      const c = document.createElement('canvas');
      c.width = im.naturalWidth || 960; c.height = im.naturalHeight || 540;
      c.getContext('2d').drawImage(im, 0, 0, c.width, c.height);
      resolve(c.toDataURL('image/png'));
    };
    im.onerror = () => resolve(null);
    im.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
  });
}
async function shareBlock(b) {
  const text = [b.title, b.body].filter(Boolean).join('\n\n');
  try {
    const img = safeImage(b.image) || (safeSvg(b.svg) ? await svgToPng(b.svg) : null);
    if (img && navigator.canShare) {
      const blob = await (await fetch(img)).blob();
      const file = new File([blob], (b.title || 'block').replace(/[^\w-]+/g, '-') + (blob.type === 'image/png' ? '.png' : '.jpg'), { type: blob.type });
      if (navigator.canShare({ files: [file] })) { await navigator.share({ files: [file], title: b.title, text: b.caption || b.title }); return; }
    }
    if (navigator.share) { await navigator.share({ title: b.title, text }); return; }
    await navigator.clipboard.writeText(text); flash('Copied');
  } catch (e) { if (e.name !== 'AbortError') flash('Could not share: ' + e.message); }
}
// The film's player, kept across renders so that a reaction does not restart it.
const players = new Map();
function clipView(b, poster) {
  const path = b.video;
  if (players.has(path)) return players.get(path);
  if (MODE === 'local') return h('div', {}, poster, h('p', { class: 'muted small' }, 'This scene has a video: watch it on your iPhone, or on slowclaw.social.'));
  return h('button', { class: 'clip', 'aria-label': 'Play video', onclick: async e => {
    const button = e.currentTarget;
    button.disabled = true;
    try {
      const url = await clipURL(path);
      const v = h('video', { src: url, controls: true, playsinline: true, class: 'clip-player' });
      players.set(path, v);
      button.replaceWith(v);
      v.play().catch(() => {});
    } catch (err) { button.disabled = false; flash('Could not load the video: ' + err.message, { sticky: true }); }
  } }, poster || h('span', { class: 'clip-blank' }), h('span', { class: 'clip-play', 'aria-hidden': 'true' }, '▶'));
}
// A link to a private clip that works for six hours.
async function clipURL(path) {
  const res = await fetch(SUPABASE_URL + '/storage/v1/object/sign/slowclaw-works/' + path, {
    method: 'POST', headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + (await token()), 'Content-Type': 'application/json' },
    body: JSON.stringify({ expiresIn: 21600 }),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok || typeof data.signedURL !== 'string') throw new Error(data.message || 'request failed (' + res.status + ')');
  return SUPABASE_URL + '/storage/v1' + data.signedURL;
}
function reactionBar(b) {
  const t = thumbOf(b.id), approved = reactionsFor(b.id).some(r => r.kind === 'approve');
  const done = safeHttps(b.done_url);
  const mail = b.action === 'send' ? 'mailto:' + encodeURIComponent((b.action_to || '').trim()) + '?subject=' + encodeURIComponent(b.title || '') + '&body=' + encodeURIComponent(b.body || '') : null;
  return h('div', { class: 'reactions' },
    h('button', { class: 'icon' + (t === 'up' ? ' on' : ''), title: 'Good', 'aria-label': 'Good', onclick: () => react(b, 'up') }, '👍'),
    h('button', { class: 'icon' + (t === 'down' ? ' on' : ''), title: 'Not right', 'aria-label': 'Not right', onclick: () => react(b, 'down') }, '👎'),
    h('button', { class: 'link small', onclick: () => { const n = prompt('What should change?'); if (n && n.trim()) react(b, 'note', n.trim().slice(0, 4000)); } }, 'Say what to change'),
    h('span', { class: 'grow' }),
    b.action !== 'none' ? h('button', { class: 'link small', onclick: () => shareBlock(b) }, 'Share') : null,
    mail ? h('a', { class: 'button', href: mail }, 'Send') : null,
    b.action === 'publish' ? (done ? h('a', { href: done, target: '_blank', rel: 'noopener noreferrer' }, 'Published ✓')
      : b.done_at ? h('span', { class: 'muted small' }, 'Published ✓')
      : approved ? h('span', { class: 'muted small' }, 'Publishing soon')
      : h('button', { class: 'primary', onclick: () => { if (confirm('Publish “' + (b.title || 'this') + '”? It goes out on the agent’s next run.')) react(b, 'approve'); } }, 'Publish')) : null);
}
function blockCard(b, inFeed) {
  const w = workByID(b.work_id), img = pictureOf(b);
  const picture = img ? h('img', { src: img, alt: b.caption || b.title || '', loading: 'lazy' }) : null;
  const notes = reactionsFor(b.id).filter(r => r.kind === 'note');
  return h('article', { class: 'block' + (inFeed ? ' card' : ''), id: 'b-' + b.id },
    inFeed && w ? h('button', { class: 'link small muted', onclick: () => go('#/work/' + encodeURIComponent(w.id) + '/' + encodeURIComponent(b.id)) },
      w.title + ' · ' + ({ text: 'Text', image: 'Picture', '3d': '3D', video: 'Video' }[b.stage] || b.stage) + ' · ' + dayLabel(changedAt(b)) + ' →') : null,
    b.title ? h('h2', {}, b.title) : null,
    safeClip(b.video) ? clipView(b, picture) : picture,
    b.body ? blockText(b) : null,
    b.caption ? h('p', { class: 'muted small caption' }, b.caption) : null,
    !inFeed && notes.length ? h('ul', { class: 'notes small muted' }, notes.map(n => h('li', {}, n.note + ' · ' + dayLabel(n.created_at)))) : null,
    !inFeed && (b.history || []).length ? h('details', { class: 'small' }, h('summary', { class: 'muted' }, `${b.history.length + 1} versions`),
      versionsOf(b).reverse().map(v => h('div', { class: 'version' }, h('div', { class: 'muted' }, dayLabel(v.at)), h('p', {}, v.body)))) : null,
    reactionBar(b));
}
function feedView() {
  if (feedSince == null) { feedSince = lastLook(); localStorage.setItem(LOOKED_KEY, new Date().toISOString()); }
  const list = feedBlocks();
  return h('div', { class: 'feed' },
    h('h1', {}, 'Feed'),
    agentStatus(),
    list.length ? [legend(), ...list.map(b => blockCard(b, true))]
      : h('p', { class: 'muted' }, 'Nothing made yet. Keep journaling: when an entry turns into something real, like a scene, a passage or a picture, it appears here.'));
}
function workView(id) {
  const w = workByID(id);
  if (!w) return h('div', {}, h('h1', {}, 'Feed'), h('p', { class: 'muted' }, 'This work is not here any more.'), h('button', { class: 'link', onclick: () => go('#/feed') }, 'Back to the feed'));
  const idea = atlasPage(w.page_id), pub = safeHttps(w.published_url);
  const focus = decodeURIComponent(location.hash.split('/')[3] || '');
  if (focus) setTimeout(() => document.getElementById('b-' + focus)?.scrollIntoView({ block: 'start' }), 0);
  return h('div', { class: 'feed work' },
    h('button', { class: 'link small', onclick: () => go('#/feed') }, '← Feed'),
    h('h1', {}, w.title),
    w.summary ? h('p', { class: 'muted' }, w.summary) : null,
    h('p', { class: 'small' }, idea ? h('button', { class: 'link', onclick: () => go('#/idea/' + encodeURIComponent(idea.id)) }, idea.title) : null,
      pub ? [' · ', h('a', { href: pub, target: '_blank', rel: 'noopener noreferrer' }, 'Published version')] : null),
    legend(),
    workBlocks(id).map(b => blockCard(b, false)));
}

// When the works agent last ran, what it did, and a link to its Claude session.
function agentStatus() {
  const run = [...(state.works.runs || [])].sort((a, b) => (b.started_at || '').localeCompare(a.started_at || ''))[0];
  if (!run) return null;
  const url = typeof run.session_url === 'string' && /^https:\/\/claude\.ai\/code\/session_[A-Za-z0-9]+$/.test(run.session_url) ? run.session_url : null;
  return h('div', { class: 'agent-run small' },
    h('strong', {}, 'Agent ran ' + dayLabel(run.started_at).toLowerCase() + ' at ' + new Date(run.started_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })),
    url ? [' · ', h('a', { href: url, target: '_blank', rel: 'noopener noreferrer' }, 'Open session')] : null,
    run.summary ? h('p', { class: 'muted' }, run.summary) : null);
}

// ---------- projects: every work as a thumbnail, grouped by the top idea it belongs to ----------
const coverOf = w => safeSvg(w.cover) ? 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(w.cover)
  : workBlocks(w.id).map(pictureOf).find(Boolean) || null;
function topIdea(pageID) {
  let p = atlasPage(pageID);
  const seen = new Set();
  while (p && p.parent_id && atlasPage(p.parent_id) && !seen.has(p.id)) { seen.add(p.id); p = atlasPage(p.parent_id); }
  return p || null;
}
// When anything in a work last changed: the work itself or any of its blocks.
const lastActivity = w => workBlocks(w.id).map(changedAt).reduce((m, t) => t > m ? t : m, w.updated_at);
const whenLabel = iso => iso ? dayLabel(iso).replace(/^(Today|Yesterday)$/, m => m.toLowerCase()) : '';
// Projects, the most recently worked-on first (works with no idea last).
function projectGroups() {
  const groups = new Map();
  for (const w of state.works.works.filter(w => !w.deleted).map(w => [w, lastActivity(w)]).sort((a, b) => b[1].localeCompare(a[1])).map(x => x[0])) {
    const top = topIdea(w.page_id), key = top ? top.id : '_other';
    if (!groups.has(key)) groups.set(key, { key, title: top ? top.title : 'Other works', works: [] });
    groups.get(key).works.push(w);
  }
  return [...groups.values()].sort((a, b) => (a.key === '_other') - (b.key === '_other'));
}
const KIND_MARK = { script: '🎬', book: '📖', essay: '📝', email: '✉️', post: '💬', video: '▶️', game: '🎮' };
function thumb(src, title, subtitle, mark, onclick) {
  return h('button', { class: 'thumb', onclick },
    h('div', { class: 'thumb-pic' }, src ? h('img', { src, alt: '' }) : h('span', {}, mark || '📄')),
    h('div', { class: 'thumb-title' }, title),
    h('div', { class: 'muted small' }, subtitle));
}
function projectsView() {
  const groups = projectGroups();
  return h('div', {},
    h('h1', {}, 'Projects'),
    groups.length ? h('div', { class: 'thumbs' }, groups.map(g => thumb(coverOf(g.works[0]), g.title,
      `${g.works.length} ${g.works.length === 1 ? 'work' : 'works'} · ${whenLabel(lastActivity(g.works[0]))}`, KIND_MARK[g.works[0].kind], () => go('#/project/' + encodeURIComponent(g.key)))))
      : h('p', { class: 'muted' }, 'No works yet.'));
}
function projectView(key) {
  const g = projectGroups().find(g => g.key === key);
  const idea = key !== '_other' ? atlasPage(key) : null;
  return h('div', {},
    h('button', { class: 'link small', onclick: () => go('#/projects') }, '← Projects'),
    h('h1', {}, g ? g.title : (idea?.title || 'Other works')),
    idea ? h('p', { class: 'small' }, h('button', { class: 'link', onclick: () => go('#/idea/' + encodeURIComponent(idea.id)) }, 'Open the idea in the atlas')) : null,
    g ? h('div', { class: 'thumbs' }, g.works.map(w => { const n = workBlocks(w.id).length;
      return thumb(coverOf(w), w.title, `${n} ${n === 1 ? 'part' : 'parts'} · ${whenLabel(lastActivity(w))}`, KIND_MARK[w.kind], () => go('#/work/' + encodeURIComponent(w.id))); }))
      : h('p', { class: 'muted' }, 'Nothing here any more.'));
}

// ---------- discover: things from outside, chosen for the ideas in the atlas (written by the works agent) ----------
const ROLES = { gap: 'Fill a gap', extend: 'Go further', challenge: 'Think again' };
let findFilter = 'all';
const findReactions = id => state.discover.reactions.filter(r => r.find_id === id && !r.deleted);
const findHas = (id, kind) => findReactions(id).some(r => r.kind === kind);
const visibleFinds = () => state.discover.finds.filter(f => !f.deleted && ROLES[f.role] && safeHttps(f.url) && !findHas(f.id, 'down'))
  .sort((a, b) => (a.rank ?? 1e9) - (b.rank ?? 1e9) || b.created_at.localeCompare(a.created_at));
const formatName = f => (f.format || 'article').replace(/^./, c => c.toUpperCase());

async function saveFindReaction(row) {
  const list = state.discover.reactions;
  const saved = (await rest('POST', 'find_reactions?on_conflict=user_id,id', [row]))[0] || row;
  const i = list.findIndex(r => r.id === saved.id);
  if (i >= 0) list[i] = saved; else list.push(saved);
}
async function reactToFind(f, kind, note = '') {
  if (MODE === 'local') { if (kind !== 'opened') flash('React on your iPhone, or on slowclaw.social.'); return; }
  const now = new Date().toISOString(), had = findHas(f.id, kind);
  if (kind === 'opened' && had) return;
  try {
    if (kind === 'up' || kind === 'down') {
      for (const r of findReactions(f.id).filter(r => r.kind === 'up' || r.kind === 'down')) await saveFindReaction({ ...r, deleted: true, updated_at: now });
    }
    if (!(had && (kind === 'up' || kind === 'down'))) {
      await saveFindReaction({ id: uid('react'), find_id: f.id, kind, note, seconds: 0, created_at: now, updated_at: now, deleted: false });
    }
    if (kind === 'down' && !had) flash('Hidden. Your agent will bring less like this.', { undo: () => reactToFind(f, 'down') });
    if (kind === 'note') flash('Saved. Your agent reads this before it looks again.');
  } catch (e) { flash(e.message, { sticky: true }); }
  render();
}

function findCard(f) {
  const date = f.published_on ? new Date(f.published_on + 'T12:00:00Z').toLocaleDateString(undefined, { month: 'short', year: 'numeric' }) : '';
  const length = f.minutes ? f.minutes + (['video', 'podcast'].includes(f.format) ? ' min' : ' min read') : '';
  const kept = findHas(f.id, 'up'), opened = findHas(f.id, 'opened');
  const ideas = (f.page_ids || []).map(atlasPage).filter(Boolean);
  const link = (cls, ...children) => h('a', { class: cls, href: f.url, target: '_blank', rel: 'noopener noreferrer', onclick: () => { reactToFind(f, 'opened'); } }, ...children);
  return h('article', { class: 'card find ' + f.role + (opened ? ' opened' : '') },
    h('div', { class: 'find-role small' }, ROLES[f.role]),
    h('h2', {}, link('', f.title)),
    h('p', { class: 'muted small' }, [f.source, f.author === f.source ? '' : f.author, formatName(f), length, date].filter(Boolean).join(' · ')),
    f.gist ? h('p', {}, f.gist) : null,
    ideas.length || f.why ? h('div', { class: 'find-why' },
      ideas.length ? h('div', { class: 'small' }, ideas.flatMap((p, i) => [i ? ' · ' : '', h('button', { class: 'link', onclick: () => go('#/idea/' + encodeURIComponent(p.id)) }, p.title)])) : null,
      f.why ? h('p', {}, f.why) : null) : null,
    f.question ? h('p', { class: 'find-question' }, f.question) : null,
    h('div', { class: 'reactions' },
      h('button', { class: 'link small', 'aria-pressed': String(kept), onclick: () => reactToFind(f, 'up') }, kept ? 'Kept ✓' : 'Keep'),
      h('button', { class: 'link small', onclick: () => reactToFind(f, 'down') }, 'Not for me'),
      h('button', { class: 'link small', onclick: () => { const n = prompt('What would you rather see?'); if (n && n.trim()) reactToFind(f, 'note', n.trim().slice(0, 4000)); } }, 'Steer'),
      h('span', { class: 'grow' }),
      link('button', f.format === 'video' ? 'Watch' : f.format === 'podcast' ? 'Listen' : f.format === 'book' ? 'See the book' : 'Read')));
}

function discoverView() {
  const all = visibleFinds();
  const list = findFilter === 'all' ? all : findFilter === 'kept' ? all.filter(f => findHas(f.id, 'up')) : all.filter(f => f.role === findFilter);
  const isOld = f => findFilter !== 'kept' && findHas(f.id, 'opened');
  const old = list.filter(isOld), fresh = list.filter(f => !isOld(f));
  const run = [...state.discover.runs].sort((a, b) => (b.started_at || '').localeCompare(a.started_at || ''))[0];
  return h('div', { class: 'feed discover' },
    h('h1', {}, 'Discover'),
    h('p', { class: 'muted small' }, 'From the outside world, for the ideas in your atlas. The most important come first.'),
    all.length ? h('div', { class: 'filters' }, [['all', 'All'], ...Object.entries(ROLES), ['kept', 'Kept']].map(([key, label]) =>
      h('button', { class: findFilter === key ? 'on' : '', 'aria-pressed': String(findFilter === key), onclick: () => { findFilter = key; render(); } }, label))) : null,
    list.length ? null : h('p', { class: 'muted' }, findFilter === 'kept' ? 'Nothing kept yet.' : 'Nothing here right now.'),
    fresh.map(findCard),
    old.length ? [h('h3', { class: 'muted' }, 'Opened'), ...old.map(findCard)] : null,
    run ? h('div', { class: 'agent-run small' },
      h('strong', {}, 'Last looked ' + whenLabel(run.started_at)),
      run.summary ? h('p', { class: 'muted' }, run.summary) : null,
      (run.searches || []).length ? h('details', {}, h('summary', {}, `Searches sent to the web (${run.searches.length})`),
        h('ul', {}, run.searches.map(q => h('li', {}, '“' + q + '”')))) : null) : null);
}

// ---------- actions ----------
function newJournal() {
  go('#/new');
}

async function addSpace() {
  const name = prompt('Name of the new space');
  if (!name || !name.trim()) return;
  const now = new Date().toISOString();
  const order = Math.max(0, ...state.spaces.map(s => s.sort_order)) + 1;
  await save('spaces', { id: uid('space'), name: name.trim(), icon: 'tray', summary: '', sort_order: order, created_at: now, deleted: false });
}

async function renameSpace(space) {
  const name = prompt('Rename space', space.name);
  if (name && name.trim()) await save('spaces', { ...space, name: name.trim() });
}

async function deleteSpace(space) {
  if (!confirm(`Delete “${space.name}”? Its journals become unsorted and its lists are removed.`)) return;
  await save('spaces', { ...space, deleted: true });
  for (const j of state.journals.filter(j => j.space_id === space.id)) await save('journals', { ...j, space_id: null });
  for (const i of state.items.filter(i => i.space_id === space.id)) await save('space_items', { ...i, deleted: true });
  go('#/');
}

// ---------- keyboard ----------
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') document.querySelector('.side.open')?.classList.remove('open');
  if (!state.session || typing() || e.metaKey || e.ctrlKey || e.altKey) return;
  if (e.key === '/') { const box = document.querySelector('input.search'); if (box) { e.preventDefault(); box.focus(); } }
  if (e.key === 'n') { e.preventDefault(); newJournal(); }
});

// ---------- start ----------
(function start() {
  // Email confirmation and password recovery links land here with tokens in the hash.
  const params = new URLSearchParams(location.hash.replace(/^#/, ''));
  if (MODE === 'cloud' && params.get('access_token')) {
    adopt({
      access_token: params.get('access_token'),
      refresh_token: params.get('refresh_token'),
      expires_in: params.get('expires_in'),
      user: { email: '' },
    });
    history.replaceState(null, '', location.pathname + (params.get('type') === 'recovery' ? '#/set-password' : '#/'));
  } else {
    state.session = loadSession();
  }
  render();
  if (state.session && route().view !== 'set-password') loadAll();
  document.addEventListener('visibilitychange', () => { if (!document.hidden && state.session) loadAll(); });
  // The phone is the source of truth in local mode; pick up its changes now and then.
  if (MODE === 'local') setInterval(() => { if (!document.hidden && state.session && !editorOpen()) loadAll(); }, 30000);
})();
