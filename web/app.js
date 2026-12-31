// SlowClaw web: read and tend your journals, to-dos and projects.
// Plain JavaScript, no build step. Two modes, set by mode.js:
//   cloud  (slowclaw.social): Supabase Auth + PostgREST; row-level security keeps rows private.
//   local  (served by the iPhone over Wi-Fi): talks only to the phone; nothing goes online.

const MODE = window.SLOWCLAW_MODE === 'local' ? 'local' : 'cloud';
const SUPABASE_URL = 'https://docmtelcjyvfyjlujibb.supabase.co';
const SUPABASE_KEY = 'sb_publishable_w9ZdQLfwKjo56BDs24ziag_tt2_X_Z3';
const SESSION_KEY = MODE === 'local' ? 'slowclaw.local.v1' : 'slowclaw.session.v2';
const state = { session: null, journals: [], items: [], atlas: { domains: [], pages: [], snippets: [] }, works: { works: [], blocks: [], reactions: [], runs: [] }, discover: { finds: [], reactions: [], runs: [] }, author: null, films: [], loading: false, error: null, query: '' };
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
    throw Object.assign(new Error(known[data.error_code] || data.msg || data.error_description || data.message || 'Request failed.'), { status: res.status });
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

let refreshing = null;
async function token() {
  const s = state.session;
  if (!s) throw new Error('Not signed in.');
  if (s.expires < Date.now() / 1000 + 60) {
    // A page loads many tables at once: they share one refresh, because a refresh token works once.
    refreshing ||= auth('/auth/v1/token?grant_type=refresh_token', { refresh_token: s.refresh }).then(adopt).finally(() => { refreshing = null; });
    try { await refreshing; } catch (e) {
      // Being offline is no reason to sign out; a refused token is.
      if (![400, 401, 403].includes(e.status)) throw new Error('Could not reach the server. Check your connection.');
      if (state.session) { saveSession(null); render(); }
      throw e;
    }
  }
  if (!state.session) throw new Error('Not signed in.');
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
  Object.assign(state, { journals: [], items: [], atlas: { domains: [], pages: [], snippets: [] }, works: { works: [], blocks: [], reactions: [], runs: [] }, discover: { finds: [], reactions: [], runs: [] }, author: null, films: [], error: null, query: '' });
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

// Background refreshes must not rebuild the editor under the cursor, or a video that plays.
const editorOpen = () => !!document.querySelector('.editor');
const renderUnlessEditing = () => { if (!editorOpen() && !document.querySelector('.find iframe')) render(); };

const AUTHOR = /^[a-z0-9][a-z0-9-]*$/;
async function loadAll() {
  state.loading = true; state.error = null; renderUnlessEditing();
  try {
    if (MODE === 'local') {
      const d = await phone('GET', 'api/data');
      state.atlas = { domains: d.atlas_domains || [], pages: d.atlas_pages || [], snippets: d.atlas_snippets || [] };
      state.works = { works: d.works || [], blocks: d.blocks || [], reactions: d.block_reactions || [], runs: d.works_agent_runs || [] };
      Object.assign(state, { journals: d.journals, items: d.space_items, discover: { finds: d.finds || [], reactions: d.find_reactions || [], runs: d.discover_runs || [] } });
    } else {
      if (!state.session.email) {
        const res = await fetch(SUPABASE_URL + '/auth/v1/user', { headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + (await token()) } });
        const user = await res.json().catch(() => ({}));
        if (user.email) saveSession({ ...state.session, email: user.email });
      }
      // The atlas tables are newer: an account without them still loads everything else.
      const optional = table => fetchAll(table).catch(() => []);
      const [journals, items, domains, pages, snippets, works, blocks, reactions, runs, finds, findReacts, findRuns, author] = await Promise.all([fetchAll('journals'),
        fetchAll('space_items'), optional('atlas_domains'), optional('atlas_pages'), optional('atlas_snippets'),
        optional('works'), optional('blocks'), optional('block_reactions'),
        rest('GET', 'works_agent_runs?select=id,started_at,finished_at&order=started_at.desc&limit=10').catch(() => []),
        optional('finds'), optional('find_reactions'),
        rest('GET', 'discover_runs?select=id,started_at,summary,searches&order=started_at.desc&limit=5').catch(() => []),
        rest('POST', 'rpc/commons_my_page', {}).catch(() => null)]);
      Object.assign(state, { journals, items, atlas: { domains, pages, snippets }, works: { works, blocks, reactions, runs }, discover: { finds, reactions: findReacts, runs: findRuns }, author });
      // Clips made on the iPhone are only here once they are published: then the commons has them.
      state.films = AUTHOR.test(author || '') ? await rest('GET', `commons_pieces?select=id,title,published_at&author=eq.${author}&has_film=is.true&order=published_at.desc&limit=100`).catch(() => []) : [];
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
// `why`: reasons to pick one of, as chips.
function flash(text, { sticky = false, undo = null, why = null } = {}) {
  const el = document.getElementById('status');
  clearTimeout(flashTimer);
  const hide = () => { el.hidden = true; el.replaceChildren(); };
  el.replaceChildren(text, undo ? h('button', { class: 'link', onclick: () => { hide(); undo(); } }, 'Undo') : '',
    why ? h('span', { class: 'why' }, why.reasons.map(r => h('button', { onclick: () => { hide(); why.pick(r); } }, r))) : '');
  el.hidden = !text;
  if (!sticky) flashTimer = setTimeout(hide, why ? 8000 : undo ? 6000 : 1500);
}

// ---------- routing ----------
function route() {
  const parts = location.hash.replace(/^#\/?/, '').split('/');
  return { view: parts[0] || 'journals', id: decodeURIComponent(parts[1] || '') };
}
const go = hash => { location.hash = hash; };
window.addEventListener('hashchange', () => {
  document.querySelector('.side')?.classList.remove('open');
  closeComments();
  justPublished.clear();
  render();
});

// ---------- helpers ----------
// Only to-dos are shown; the table also holds lines of other kinds from earlier versions.
const todos = () => state.items.filter(i => i.kind === 'todo');
const openTodos = () => todos().filter(i => !i.done).sort((a, b) => b.created_at.localeCompare(a.created_at));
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
const TITLES = { feed: 'Feed', projects: 'Projects', journals: 'Journal', todos: 'To-dos', atlas: 'Idea atlas', discover: 'Discover', new: 'New entry' };
const FRONT_TITLE = document.title;
function pageTitle() {
  const r = route();
  if (!state.session) return MODE === 'local' ? 'SlowClaw' : 'Sign in · SlowClaw';
  const name = r.view === 'journal' ? (j => j && journalTitle(j))(state.journals.find(j => j.id === r.id))
    : r.view === 'idea' ? atlasPage(r.id)?.title
    : r.view === 'work' ? workByID(r.id)?.title
    : r.view === 'singles' ? (SINGLES[r.id] || 'Single pieces')
    : TITLES[r.view];
  return name ? name + ' · SlowClaw' : 'SlowClaw';
}

function render() {
  stopPairing();
  // Adding several things in a row: the box you typed in keeps the cursor after the redraw.
  const focused = document.activeElement?.dataset?.add;
  // A visitor at the plain address sees the front page, which is in index.html; #/signin and old links ask to sign in.
  const front = MODE === 'cloud' && !state.session && !location.hash.replace(/^#\/?/, '');
  document.documentElement.classList.toggle('in-app', !front);
  if (front) { app.replaceChildren(); document.title = FRONT_TITLE; return; }
  if (state.session && route().view === 'signin') history.replaceState(null, '', location.pathname + '#/');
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
    h('p', { class: 'muted' }, 'Your journals, the to-dos in them, and what they grow into.'),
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
      note,
      h('p', { class: 'small muted' }, h('a', { href: 'support/' }, 'Help'), ' · ', h('a', { href: 'privacy/' }, 'Privacy'), ' · ', h('a', { href: 'terms/' }, 'Rules and terms')),
      h('p', { class: 'small' }, h('a', { href: '#/' }, '← What SlowClaw is')));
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
  const navItem = (label, hash, count, active) =>
    h('li', {}, h('button', { class: active ? 'active' : '', onclick: () => go(hash) }, h('span', {}, label), count ? h('span', { class: 'count' }, count) : null));
  side.append(
    h('div', { class: 'brand' }, 'SlowClaw', h('button', { class: 'icon', title: 'Refresh', 'aria-label': 'Refresh', onclick: loadAll }, '↻')),
    h('ul', { class: 'nav' },
      cards().length || phoneFilms().length ? navItem('Feed', '#/feed', newSinceLook() || '', r.view === 'feed' || r.view === 'work') : null,
      navItem('Journal', '#/journals', state.journals.length, r.view === 'journals'),
      navItem('To-dos', '#/todos', openTodos().length, r.view === 'todos'),
      state.works.works.some(w => !w.deleted) ? navItem('Projects', '#/projects', '', ['projects', 'singles', 'disliked'].includes(r.view)) : null,
      state.atlas.pages.length ? navItem('Idea atlas', '#/atlas', state.atlas.pages.length, r.view === 'atlas' || r.view === 'idea') : null,
      state.discover.finds.length ? navItem('Discover', '#/discover', visibleFinds().filter(isNewFind).length || '', r.view === 'discover') : null),
    h('div', { class: 'side-foot' },
      MODE === 'local' ? h('span', {}, 'Local view · nothing goes online') : h('a', { href: '/commons/' }, 'The commons'),
      h('span', {}, /@phone\.slowclaw\.invalid$/.test(state.session.email || '') ? 'Signed in with your iPhone' : state.session.email),
      h('button', { class: 'link', onclick: signOut }, 'Sign out')));

  let content;
  if (state.loading && !state.journals.length) content = h('p', { class: 'muted' }, 'Loading…');
  else if (r.view === 'journal') content = journalView(r.id);
  else if (r.view === 'new') content = journalView(null, r.id);
  else if (r.view === 'todos') content = todosView();
  else if (r.view === 'atlas') content = atlasView();
  else if (r.view === 'idea') content = ideaView(r.id);
  else if (r.view === 'feed') content = feedView();
  else if (r.view === 'work') content = workView(r.id);
  else if (r.view === 'disliked') content = dislikedView();
  else if (r.view === 'projects') content = projectsView();
  else if (r.view === 'singles') content = singlesView(r.id);
  else if (r.view === 'discover') content = discoverView();
  else content = journalsView();

  const backdrop = h('div', { class: 'backdrop', onclick: () => side.classList.remove('open') });
  const main = h('main', {},
    h('button', { class: 'menu-btn', 'aria-label': 'Open menu', onclick: () => side.classList.add('open') }, '☰ Menu'),
    state.error ? h('div', { class: 'notice', role: 'alert' }, state.error, ' ', h('button', { class: 'link', onclick: loadAll }, 'Try again')) : null,
    content);
  return h('div', { class: 'shell' }, side, backdrop, main);
}

function journalsView() {
  const search = h('input', { type: 'search', class: 'search', placeholder: 'Search  ( / )', 'aria-label': 'Search journals', value: state.query || '' });
  const list = h('div');
  const draw = () => {
    const q = (state.query || '').toLowerCase();
    const shown = [...state.journals]
      .filter(j => !q || (j.title + ' ' + j.body).toLowerCase().includes(q))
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
    h('h1', {}, 'Journal'),
    h('div', { class: 'toolbar' }, search, h('button', { onclick: newJournal }, '+ New entry')),
    list);
}

function journalRow(j) {
  return h('li', {}, h('button', { onclick: () => go('#/journal/' + encodeURIComponent(j.id)) },
    h('span', { class: 'title' }, journalTitle(j)),
    j.body ? h('span', { class: 'snippet' }, j.body) : null,
    h('span', { class: 'small muted' },
      new Date(j.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }))));
}

// One to-do: tick it, click the text to edit it, or remove it.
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
    h('input', { type: 'checkbox', checked: item.done, 'aria-label': 'Done: ' + item.text, onchange: e => toggle(e.target.checked) }),
    text,
    item.journal_id && state.journals.some(j => j.id === item.journal_id)
      ? h('button', { class: 'icon', title: 'Open the entry this came from', 'aria-label': 'Open the entry this came from', onclick: () => go('#/journal/' + encodeURIComponent(item.journal_id)) }, '↗')
      : null,
    h('button', { class: 'icon', title: 'Remove', 'aria-label': 'Remove: ' + item.text, onclick: remove }, '×'));
}

function journalView(id, findID = null) {
  // id === null is a new entry that is only stored once it has some text.
  let j = id === null ? null : state.journals.find(x => x.id === id);
  if (id !== null && !j) return h('p', { class: 'muted' }, 'This entry was not found.');
  const isNew = !j;
  if (isNew) j = { id: uid('journal'), title: '', body: '', created_at: new Date().toISOString(), deleted: false };
  const answers = isNew && findID ? state.discover.finds.find(f => f.id === findID) : null;
  if (answers) j.about = aboutFind(answers);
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
  const current = () => ({ ...j, title: title.value.trim(), body: body.value });
  const dirty = () => { const c = current(); return c.title !== j.title || c.body !== j.body; };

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
  title.addEventListener('blur', () => persist());
  body.addEventListener('blur', () => persist());
  window.addEventListener('hashchange', () => { left = true; persist(); }, { once: true });

  const fromThis = isNew ? [] : todos().filter(i => i.journal_id === id);
  // As soon as the page is drawn, so that no key pressed right away is lost.
  if (isNew) queueMicrotask(() => body.focus());
  return h('div', { class: 'editor' },
    h('button', { class: 'link', onclick: () => history.back() }, '← Back'),
    title,
    h('div', { class: 'small muted' }, new Date(j.created_at).toLocaleString([], { dateStyle: 'full', timeStyle: 'short' }), count, ' · saves automatically'),
    answeredCard(j.about),
    body,
    h('div', { class: 'toolbar' },
      h('button', { class: 'primary', onclick: () => go('#/') }, 'Done'),
      isNew ? null : h('button', { onclick: () => { if (confirm('Delete this entry?')) { closed = true; clearTimeout(timer); save('journals', { ...j, deleted: true, title: '', body: '', about: null }); go('#/'); } } }, 'Delete')),
    fromThis.length ? h('div', { class: 'card' }, h('h2', {}, 'To-dos'),
      h('ul', { class: 'items' }, fromThis.map(i => h('li', {}, h('span', { class: 'text' }, i.text))))) : null,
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
  const input = h('input', { type: 'text', placeholder: 'Add a to-do…', 'data-add': 'todo', 'aria-label': 'Add a to-do' });
  const add = () => {
    const text = input.value.trim();
    if (!text) return input.focus();
    input.value = '';
    // space_id is a leftover of the journal spaces; the column still has to be filled.
    save('space_items', { id: uid('item'), space_id: '', journal_id: null, kind: 'todo', text, done: false, created_at: new Date().toISOString(), deleted: false });
  };
  input.addEventListener('keydown', e => { if (e.key === 'Enter') add(); });
  const open = openTodos();
  const done = todos().filter(i => i.done).sort((a, b) => b.updated_at.localeCompare(a.updated_at));
  return h('div', {},
    h('h1', {}, 'To-dos'),
    h('div', { class: 'add-row' }, input, h('button', { onclick: add }, 'Add')),
    open.length ? h('div', { class: 'card' }, h('ul', { class: 'items' }, open.map(itemRow)))
      : h('p', { class: 'muted empty' }, 'Nothing to do. To-dos from your recordings show up here.'),
    done.length ? h('details', {}, h('summary', { class: 'small muted' }, `Done (${done.length})`), h('ul', { class: 'items' }, done.map(itemRow))) : null);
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
    h('p', { class: 'muted small' }, `${pages.length} ideas. Each new journal entry is linked to the ideas it moves: progress, a learning, or a dead end.`),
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
    p.thinking ? h('section', { class: 'card' }, h('h2', {}, 'Where my thinking stands'), h('p', { class: 'thinking' }, p.thinking)) : null,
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
const workByID = id => state.works.works.find(w => w.id === id && !w.deleted);
// When it last deserved the top of the Feed: made, really rewritten, filmed, or changed after a comment. Kept by the database.
const shownAt = b => b.surfaced_at || b.revised_at || b.created_at;
const changedAt = b => (b.revised_at > b.updated_at ? b.revised_at : b.updated_at) || b.updated_at;
// An idea for a short clip, which the agent makes only when asked. It is only in the Feed.
const isProposal = b => b.stage === 'video' && !b.video && !b.clip;
// An idea for a book: these pieces, in this order. Its work is the book as it would be.
const isBookIdea = b => Array.isArray(b.gathers);
// The work a piece is shown in: the collection it was gathered into, or else its own. As in Works.swift.
const homeOf = b => b.book_id || b.work_id;
const placeOf = b => b.book_id ? b.book_position ?? b.position : b.position;
const isCollection = w => !['card', 'post', 'video'].includes(w.kind);
const cards = () => state.works.blocks.filter(b => !b.deleted && workByID(b.work_id)).sort((a, b) => Date.parse(shownAt(b)) - Date.parse(shownAt(a)));
// A thumbs-down takes a piece out of the Feed. Projects still has it, under Disliked.
// Publishing it does too, once the Feed is opened again. Until then a line stands in its place.
const feedBlocks = () => cards().filter(b => thumbOf(b) !== 'down' && (justPublished.has(b.id) || !hasLeft(b)));
const justPublished = new Set();
// Published, or on its way out, and not really rewritten since. As in Works.swift.
const hasLeft = b => {
  if (publishState(b) === 'draft') return false;
  const times = [...reactionsFor(b.id).filter(r => r.kind === 'approve').map(r => r.updated_at), b.done_at].filter(Boolean).map(Date.parse);
  return !times.length || Math.max(...times) >= Date.parse(shownAt(b));
};
const dislikedBlocks = () => cards().filter(b => thumbOf(b) === 'down');
const workBlocks = id => state.works.blocks.filter(b => homeOf(b) === id && !b.deleted && !isProposal(b) && !isBookIdea(b))
  .sort((a, b) => (placeOf(a) - placeOf(b)) || a.created_at.localeCompare(b.created_at));
const reactionsFor = id => state.works.reactions.filter(r => r.block_id === id && !r.deleted).sort((a, b) => a.created_at.localeCompare(b.created_at));
// A thumbs-down is about the version it was given to: a new one that the owner asked for starts without it.
const thumbOf = b => {
  const r = reactionsFor(b.id).filter(r => r.kind === 'up' || r.kind === 'down').pop();
  return r && !(r.kind === 'down' && Date.parse(r.updated_at) < Date.parse(shownAt(b))) ? r.kind : undefined;
};
const safeImage = s => typeof s === 'string' && /^data:image\/(png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(s) ? s : null;
// Same rule as the database check (supabase/migrations/20261220140000_blocks_svg.sql). Drawn as an
// <img>, an SVG can neither run scripts nor load anything.
const safeSvg = s => typeof s === 'string' && s.length <= 60000 && /^\s*<svg[\s>]/i.test(s)
  && !/(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)/i
    .test(s.replace(/xmlns(:xlink)?\s*=\s*"http:\/\/www\.w3\.org\/[0-9]{4}\/(svg|xlink)"/gi, '')) ? s : null;
const pictureOf = b => safeSvg(b.svg) ? 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(b.svg) : safeImage(b.image);
// A piece told in several pictures: the first is b.svg, the others are b.slides. All or none, as in Works.swift.
const slidesOf = b => safeSvg(b.svg) && Array.isArray(b.slides) && b.slides.length && b.slides.length <= 9 && b.slides.every(safeSvg) && !b.clip && !safeClip(b.video) ? [b.svg, ...b.slides] : null;
// The words written in a drawing, for people who cannot see it.
const wordsIn = svg => [...new DOMParser().parseFromString(svg, 'image/svg+xml').querySelectorAll('text')].map(t => t.textContent.trim()).filter(Boolean).join(' ');
// Which slide each piece shows, kept across renders.
const turned = new Map();
function slidesView(b, slides) {
  const [wide, high] = (b.svg.match(/viewBox\s*=\s*"([^"]*)"/) || [, ''])[1].trim().split(/[\s,]+/).slice(2).map(Number);
  const strip = h('div', { class: 'strip' + (wide < high ? ' upright' : ''), tabindex: '0', role: 'group', 'aria-label': `${slides.length} slides` }, slides.map((s, i) =>
    h('img', { src: 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(s), alt: `Slide ${i + 1} of ${slides.length}. ${wordsIn(s)}` })));
  return slideControls(strip, turned.get(b.id) || 0, i => turned.set(b.id, i));
}
// A short film of the block, in the owner's private bucket; same rule as the check on blocks.video.
const safeClip = s => typeof s === 'string' && /^[0-9a-f-]{36}\/[A-Za-z0-9_-]{1,120}\.mp4$/.test(s) ? s : null;
const safeHttps = s => typeof s === 'string' && /^https:\/\//i.test(s) ? s : null;
const lastLook = () => localStorage.getItem(LOOKED_KEY) || '';
const newSinceLook = () => { const l = lastLook(); return feedBlocks().filter(b => !l || Date.parse(shownAt(b)) > Date.parse(l)).length; };

// What is new in a piece since it was published, or else since it was last seen here: the text in sentences, the new ones
// marked. As PieceChanges in Changes.swift.
const LOOKS_KEY = 'slowclaw.feed.looks';
const looks = () => { try { return JSON.parse(localStorage.getItem(LOOKS_KEY) || '[]'); } catch { return []; } };
function rememberLook() {
  const all = looks(), now = Date.now();
  if (now - (all[all.length - 1] || 0) > 60000) localStorage.setItem(LOOKS_KEY, JSON.stringify([...all.slice(-299), now]));
}
const sentencesOf = text => text.match(/[^.!?…\n]*[.!?…]+["”’')\]]*\s*|[^.!?…\n]+\s*|\s+/g) || [];
function baseOf(b) {
  const all = versionsOf(b), at = all.map(v => Date.parse(v.at));
  if (all.length < 2 || isProposal(b) || isBookIdea(b)) return null;
  if (isPublished(b)) {
    if (publishState(b) !== 'improved') return null;
    const tap = Math.max(...reactionsFor(b.id).filter(r => r.kind === 'approve').map(r => Date.parse(r.updated_at)));
    return all.slice(0, -1).filter((v, i) => at[i] <= tap).pop() || null;
  }
  if (!isRenewed(b)) return null;
  const seen = looks();
  for (let i = all.length - 2; i >= 0; i--) if (seen.some(t => t >= at[i] && t < at[i + 1])) return all[i];
  return all[all.length - 2];
}
function changesOf(b) {
  const base = baseOf(b);
  if (!base || base.body === (b.body || '')) return null;
  const old = sentencesOf(base.body).map(s => s.trim()), parts = sentencesOf(b.body || ''), now = parts.map(s => s.trim());
  // The longest common run of sentences stays plain.
  const n = old.length, m = now.length, len = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--) len[i][j] = old[i] === now[j] ? len[i + 1][j + 1] + 1 : Math.max(len[i + 1][j], len[i][j + 1]);
  const fresh = now.map(() => true);
  for (let i = 0, j = 0; i < n && j < m;) { if (old[i] === now[j]) { fresh[j] = false; i++; j++; } else if (len[i + 1][j] >= len[i][j + 1]) i++; else j++; }
  const added = fresh.filter(Boolean).length, removed = Math.max(0, n - len[0][0] - added);
  if (!added && !removed) return null;
  const size = parts.reduce((sum, s) => sum + s.length, 0), newSize = parts.reduce((sum, s, i) => sum + (fresh[i] ? s.length : 0), 0);
  const said = reactionsFor(b.id).filter(r => r.kind === 'note' && r.created_at > base.at && Date.parse(r.created_at) <= Date.parse(b.revised_at)).pop();
  const entry = (b.journal_ids || []).map(id => state.journals.find(j => j.id === id)).filter(j => j && Date.parse(j.created_at) > Date.parse(base.at)).sort((x, y) => y.created_at.localeCompare(x.created_at))[0];
  return { parts, fresh, removed, before: base.body, hasNew: added > 0, isRewrite: newSize > size * .7,
    why: said ? 'After your comment: “' + (said.note.length > 120 ? said.note.slice(0, 120) + '…' : said.note) + '”'
      : entry ? 'After your journal on ' + new Date(entry.created_at).toLocaleDateString(undefined, { day: 'numeric', month: 'long' }) : null };
}
const marked = s => [h('mark', {}, s.trimEnd()), s.slice(s.trimEnd().length)];
const allMarked = c => c.parts.flatMap((s, i) => c.fresh[i] && !c.isRewrite ? marked(s) : [s]);
function onlyNew(c) {
  const out = [];
  let gap = false;
  c.parts.forEach((s, i) => {
    if (!c.fresh[i]) { gap = out.length > 0; return; }
    if (gap) { out.push('\n⋯\n'); gap = false; }
    out.push(...marked(c.fresh[i + 1] ? s : s.trimEnd()));
  });
  return out;
}
function changesHeader(b, c) {
  return h('div', { class: 'changes small' },
    h('strong', {}, (c.isRewrite ? 'Mostly rewritten' : c.hasNew ? 'What changed' : 'Shortened') + (isPublished(b) ? ' since you published it' : ' since you last saw it')),
    c.why ? h('div', { class: 'muted' }, c.why) : null,
    c.removed && !c.isRewrite ? h('div', { class: 'muted' }, c.removed === 1 ? 'One sentence was taken out.' : c.removed + ' sentences were taken out.') : null);
}
const versionsOf = b => [...(Array.isArray(b.history) ? b.history : []).filter(v => v && typeof v.body === 'string' && v.at), { at: b.revised_at || b.created_at, body: b.body || '' }];
function blockText(b, cut = false, text = [b.body]) {
  return h('div', { class: 'block-text' + (cut ? ' cut' : '') + (workByID(b.work_id)?.kind === 'script' && !isProposal(b) ? ' script' : '') }, text);
}
async function react(b, kind, note = '') {
  if (MODE === 'local') { flash('React on your iPhone, or on slowclaw.social.'); return; }
  let now = new Date().toISOString();
  if (kind === 'up' || kind === 'down') {
    // Never older than the version it is about, also when this computer's clock is behind.
    now = new Date(Math.max(Date.now(), Date.parse(shownAt(b)) + 1)).toISOString();
    const current = thumbOf(b);
    for (const r of reactionsFor(b.id).filter(r => r.kind === 'up' || r.kind === 'down')) await saveReaction({ ...r, deleted: true, updated_at: now });
    if (current === kind) { render(); return; }
  }
  await saveReaction({ id: uid('react'), block_id: b.id, work_id: b.work_id, kind, note, created_at: now, updated_at: now, deleted: false });
  if (kind === 'approve') justPublished.add(b.id);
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
      // Sized by the viewBox: a drawing without a width has no size of its own.
      const [w, h] = (svg.match(/viewBox\s*=\s*"([^"]*)"/) || [, ''])[1].trim().split(/[\s,]+/).slice(2).map(Number);
      c.width = w < h ? 1080 : 1920; c.height = Math.round(c.width * (w > 0 && h > 0 ? h / w : 9 / 16));
      c.getContext('2d').drawImage(im, 0, 0, c.width, c.height);
      resolve(c.toDataURL('image/png'));
    };
    im.onerror = () => resolve(null);
    im.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
  });
}
async function shareBlock(b) {
  // A post goes out as it is written; its title is only a label here.
  const post = workByID(b.work_id)?.kind === 'post';
  const text = post && b.body ? b.body : [b.title, b.body].filter(Boolean).join('\n\n');
  try {
    const slides = slidesOf(b);
    if (slides && navigator.canShare) {
      const files = [];
      for (const [i, s] of slides.entries()) files.push(new File([await (await fetch(await svgToPng(s))).blob()], `${(b.title || 'slide').replace(/[^\w-]+/g, '-')}-${i + 1}.png`, { type: 'image/png' }));
      if (navigator.canShare({ files })) { await navigator.share({ files, title: b.title }); return; }
    }
    const img = safeImage(b.image) || (safeSvg(b.svg) ? await svgToPng(b.svg) : null);
    if (img && navigator.canShare) {
      const blob = await (await fetch(img)).blob();
      const file = new File([blob], (b.title || 'block').replace(/[^\w-]+/g, '-') + (blob.type === 'image/png' ? '.png' : '.jpg'), { type: blob.type });
      if (navigator.canShare({ files: [file] })) { await navigator.share({ files: [file], title: b.title, ...(isCard(b) ? {} : { text: post ? text : b.caption || b.title }) }); return; }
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
// The film of a published piece, from its public address. The player is kept, as above.
function publicFilm(id, title) {
  const src = SUPABASE_URL + '/functions/v1/commons-film/' + id + '.mp4';
  if (!players.has(src)) players.set(src, h('video', { src, controls: true, playsinline: true, preload: 'metadata', class: 'clip-player', 'aria-label': title || 'Clip' }));
  return players.get(src);
}
// Published clips that have no card of their own here, because the piece itself is only on the iPhone.
const phoneFilms = () => state.films.filter(f => commonsURL(f.id) && !state.works.blocks.some(b => b.commons_id === f.id && !b.deleted));
const phoneFilmCard = f => h('article', { class: 'block card', id: 'film-' + f.id }, publicFilm(f.id, f.title), f.title ? h('h2', {}, f.title) : null,
  h('p', { class: 'small muted' }, 'Published ' + dayLabel(f.published_at).replace(/^(Today|Yesterday)$/, m => m.toLowerCase()) + ' from your iPhone · ', h('a', { href: commonsURL(f.id) }, 'Its public page')));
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
// ---------- the commons: published pieces, open to everyone ----------
const commonsURL = id => /^[a-z0-9]+(-[a-z0-9]+)*$/.test(id || '') ? 'https://slowclaw.social/commons/' + id + '/' : null;
async function withdraw(b) {
  if (!confirm('Take “' + (b.title || 'this') + '” out of the commons? Its page goes away within a few hours. Copies elsewhere, such as your own website, stay.')) return;
  try {
    if (!(await rest('POST', 'rpc/commons_withdraw', { p_piece: b.commons_id }))) throw new Error('It is not in the commons any more.');
    b.commons_id = null;
    // Published nowhere else: a draft again, as commons_withdraw made it on the server.
    if (!b.done_url) { b.done_at = null; reactionsFor(b.id).filter(r => r.kind === 'approve').forEach(r => { r.deleted = true; }); }
    flash('Taken out of the commons.');
  } catch (e) { flash(e.message, { sticky: true }); }
  render();
}
async function reportPiece(f) {
  const note = prompt('What is wrong with this piece?');
  if (!note || !note.trim()) return;
  try { await rest('POST', 'rpc/commons_report', { p_piece: f.commons_id, p_reason: 'other', p_note: note.trim().slice(0, 1000) }); }
  catch (e) { flash(e.message, { sticky: true }); return; }
  if (!findHas(f.id, 'down')) await reactToFind(f, 'down');
  flash('Reported and hidden. It will be reviewed.');
}
async function muteAuthor(f) {
  if (!confirm('Block ' + (f.author || 'this author') + '? You will not see anything of theirs in Discover again.')) return;
  try {
    await rest('POST', 'rpc/commons_mute', { p_piece: f.commons_id });
    flash('Blocked.');
    loadAll();
  } catch (e) { flash(e.message, { sticky: true }); }
}
// Where a block is on its way out, as in Works.swift: a tap on Publish counts for the text it was made on, so a
// published block that was improved since then stays public as it was until the next tap.
function publishState(b) {
  const tap = Math.max(...reactionsFor(b.id).filter(r => r.kind === 'approve').map(r => Date.parse(r.updated_at)));
  const current = tap >= Date.parse(b.revised_at || b.created_at);
  if (!isPublished(b)) return current ? 'queued' : 'draft';
  if (tap === -Infinity) return 'out';
  if (!current) return 'improved';
  return b.done_at && tap > Date.parse(b.done_at) ? 'updating' : 'out';
}
// The same row under every card, as ReactionBar in WorksViews.swift: like, dislike, comment, share, and on the right
// the one step that is left to the owner.
// The reason stays with the dislike. The agent reads it, and it asks for no new version.
async function sayWhy(list, save, reason) {
  const r = list.filter(r => r.kind === 'down').pop();
  if (!r) return;
  await save({ ...r, note: reason, updated_at: new Date(Math.max(Date.now(), Date.parse(r.updated_at) + 1)).toISOString() });
  flash('Noted: ' + reason.charAt(0).toLowerCase() + reason.slice(1) + '.');
}
// Comments open in a low panel, and the card moves up so that it stays in view above it.
const closeComments = () => document.querySelector('.comments')?.remove();
function openComments(card, { prompt, earlier, send }) {
  if (MODE === 'local') { flash('React on your iPhone, or on slowclaw.social.'); return; }
  closeComments();
  const text = h('textarea', { rows: '2', maxlength: '4000', placeholder: prompt, 'aria-label': 'Comment' });
  const submit = () => { const note = text.value.trim(); if (!note) return; closeComments(); send(note); };
  document.body.append(h('div', { class: 'comments', role: 'dialog', 'aria-label': 'Comments', onkeydown: e => {
    if (e.key === 'Escape') closeComments();
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) submit();
  } },
    h('div', { class: 'comments-top' }, h('strong', {}, 'Comments'), h('button', { class: 'icon', title: 'Close', 'aria-label': 'Close', onclick: closeComments }, '✕')),
    earlier.length ? h('ul', { class: 'notes small muted' }, earlier.map(n => h('li', {}, n.note + ' · ' + dayLabel(n.created_at)))) : null,
    h('div', { class: 'comments-row' }, text, h('button', { class: 'primary', onclick: submit }, 'Send'))));
  text.focus({ preventScroll: true });
  document.getElementById(card)?.scrollIntoView({ block: 'start', behavior: 'smooth' });
}
const heart = (on, onclick) => h('button', { class: 'icon heart' + (on ? ' on' : ''), title: 'Like', 'aria-label': 'Like: more like this', 'aria-pressed': String(on), onclick }, on ? '♥\uFE0E' : '♡');
function reactionBar(b) {
  const t = thumbOf(b);
  const mail = b.action === 'send' ? 'mailto:' + encodeURIComponent((b.action_to || '').trim()) + '?subject=' + encodeURIComponent(b.title || '') + '&body=' + encodeURIComponent(b.body || '') : null;
  return h('div', { class: 'reactions' },
    heart(t === 'up', () => react(b, 'up')),
    h('button', { class: 'icon' + (t === 'down' ? ' on' : ''), title: 'Dislike', 'aria-label': 'Dislike', onclick: async () => {
      await react(b, 'down');
      if (thumbOf(b) === 'down') flash('Out of your Feed. It is in Projects, under Disliked.', { undo: () => react(b, 'down'),
        why: { reasons: ['Not my voice', 'Boring', 'Wrong idea'], pick: r => sayWhy(reactionsFor(b.id), saveReaction, r) } });
    } }, '👎'),
    h('button', { class: 'icon', title: 'Comment', 'aria-label': 'Comment', onclick: () => openComments('b-' + b.id, { prompt: 'What should change?', earlier: reactionsFor(b.id).filter(r => r.kind === 'note'), send: n => react(b, 'note', n) }) }, '💬'),
    h('button', { class: 'link small', onclick: () => shareBlock(b) }, 'Share'),
    mail ? h('a', { class: 'small', href: mail }, 'Send as email') : null,
    h('span', { class: 'grow' }),
    isBookIdea(b) ? bookStep(b) : isProposal(b) ? filmStep(b) : publishStep(b));
}
// Nothing is made of a clip idea until the owner asks for it.
function filmStep(b) {
  const asked = reactionsFor(b.id).filter(r => r.kind === 'film');
  if (!asked.length) return h('button', { class: 'primary', onclick: () => react(b, 'film') }, 'Make clip');
  return [h('span', { class: 'muted small' }, 'Making it soon'),
    h('button', { class: 'link small', onclick: async () => {
      if (MODE === 'local') { react(b, 'film'); return; }
      for (const r of asked) await saveReaction({ ...r, deleted: true, updated_at: new Date().toISOString() });
      render();
    } }, 'Undo')];
}
// Making a book is private, unless pieces of it are public already.
const PUBLIC_BOOK = 'Some of its pieces are published. Your public page then shows them as this book, with its title and cover.';
function bookStep(b) {
  return h('button', { class: 'primary', onclick: async e => {
    if (MODE === 'local') { flash('Make it on your iPhone, or on slowclaw.social.'); return; }
    if (state.works.blocks.some(x => b.gathers.includes(x.id) && x.commons_id) && !confirm('Make this book? ' + PUBLIC_BOOK)) return;
    e.target.disabled = true;
    try {
      const id = await rest('POST', 'rpc/book_save', { p_work: b.work_id, p_title: workByID(b.work_id).title, p_blocks: b.gathers });
      await loadAll();
      go('#/work/' + encodeURIComponent(id));
    } catch (err) { flash('The book was not made: ' + err.message, { sticky: true }); render(); }
  } }, 'Make book');
}
// Always asks before anything goes out.
function publishStep(b) {
  const state = publishState(b), commons = commonsURL(b.commons_id), own = safeHttps(b.done_url);
  const name = '“' + (b.title || 'this') + '”';
  if (isPublished(b)) return [
    state === 'updating' ? h('span', { class: 'muted small' }, 'Update goes out soon') : null,
    commons && MODE === 'cloud' ? h('button', { class: 'link small muted', onclick: () => withdraw(b) }, 'Take out') : null,
    commons || own ? h('a', { class: 'small', href: commons || own, target: '_blank', rel: 'noopener noreferrer' }, 'Published ✓') : h('span', { class: 'muted small' }, 'Published ✓'),
    state === 'improved' && !b.clip ? h('button', { class: 'primary', onclick: () => { if (confirm('Update ' + name + '? On the agent’s next run, this version takes the place of the public one.')) react(b, 'approve'); } }, 'Update') : null];
  // The recording is only on the phone, so a voice clip goes out from there.
  if (b.clip && !safeClip(b.video)) return h('button', { class: 'primary', onclick: () => flash('Publish this one in the iPhone app: the recording is only there.') }, 'Publish');
  if (state === 'queued') return h('span', { class: 'muted small' }, 'Publishing soon');
  const part = placement(b);
  const letter = workByID(b.work_id)?.kind === 'email' ? 'This was written as a letter to someone. ' : '';
  return h('button', { class: 'primary', onclick: () => { if (confirm('Publish ' + name + '? ' + letter + 'It goes to the commons, where anyone can read it, on the agent’s next run.' + (part ? ` It appears there as part of “${part.work.title}”, with its title, description and cover.` : ''))) react(b, 'approve'); } }, 'Publish');
}
// What a card is and where it comes from, as in WorksViews.swift.
const KIND_NAME = { script: 'Scene', book: 'Chapter', essay: 'Essay', email: 'Letter', post: 'Short post', card: 'Quote card', game: 'Game' };
const PART = /^((chapter|scene|part|act|episode) \d+|(prologue|epilogue|foreword|afterword|preface|introduction)\b)/i;
// "Zero Profit" and "Chapter 3", for a piece in a collection. A title that says its own number is believed.
function placement(b) {
  const w = workByID(homeOf(b));
  if (!w || !isCollection(w) || isProposal(b) || isBookIdea(b)) return null;
  const said = PART.exec(b.title || '');
  if (said) return { work: w, part: said[0] };
  if (w.kind !== 'book' && w.kind !== 'script') return { work: w, part: null };
  // Counts on from the last piece that says its own number.
  let n = 0;
  for (const x of workBlocks(w.id)) {
    n = Number(/^(?:chapter|scene) (\d+)/i.exec(x.title || '')?.[1] ?? n + 1);
    if (x.id === b.id) break;
  }
  return { work: w, part: (w.kind === 'book' ? 'Chapter ' : 'Scene ') + n };
}
function topLine(b, w) {
  const kind = isProposal(b) ? 'Clip idea' : b.clip ? 'Voice clip' : safeClip(b.video) ? 'Short film' : w.kind === 'card' && slidesOf(b) ? 'Picture story' : KIND_NAME[w.kind] || 'Document';
  const entries = (b.journal_ids || []).map(id => state.journals.find(j => j.id === id)).filter(Boolean);
  const day = iso => { const d = new Date(iso); return d.toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: d.getFullYear() === new Date().getFullYear() ? undefined : 'numeric' }); };
  const from = entries.length === 1 ? 'from your journal on ' + day(entries[0].created_at) : entries.length ? `from ${entries.length} journal entries` : null;
  // Single pieces lie in one big work for each kind, whose name says nothing new.
  const place = placement(b);
  return [place?.work.title, place?.part || kind, from].filter(Boolean).join(' · ');
}
// Back in the Feed with a new text, and not only with the film it was waiting for.
const isRenewed = b => Date.parse(shownAt(b)) - Date.parse(b.created_at) > 60000 && (!safeClip(b.video) || !!b.clip);
const isLong = text => text.length > 140 || (text.match(/\n/g) || []).length > 2;
const opened = new Set();
// A quote card says it all in its picture, so its words are not repeated under it.
const isCard = b => workByID(b.work_id)?.kind === 'card' && !!pictureOf(b);
// An idea for a book: its cover, what it would hold and what is still missing.
function bookIdeaCard(b, inFeed) {
  const w = workByID(b.work_id), pieces = b.gathers.map(id => state.works.blocks.find(x => x.id === id && !x.deleted)).filter(Boolean);
  return h('article', { class: 'block' + (inFeed ? ' card' : ''), id: 'b-' + b.id },
    h('div', { class: 'top-line small muted' }, 'Book idea'),
    h('div', { class: 'book-idea' }, coverView(w),
      h('div', {}, h('h2', {}, `You have ${pieces.length} pieces that belong together. Make them a book?`),
        b.body ? h('p', {}, b.body) : null,
        h('ol', {}, pieces.map(x => h('li', {}, x.title || (x.body || '').slice(0, 60)))),
        w.gaps ? h('p', {}, h('span', { class: 'muted' }, 'Still missing: '), w.gaps) : null)),
    reactionBar(b));
}
function blockCard(b, inFeed) {
  if (isBookIdea(b)) return bookIdeaCard(b, inFeed);
  const w = workByID(homeOf(b)), img = pictureOf(b);
  const slides = slidesOf(b);
  const picture = slides ? slidesView(b, slides) : img ? h('img', { src: img, alt: (isCard(b) ? b.body : b.caption) || b.title || '', loading: 'lazy', class: isCard(b) ? 'upright' : '' }) : null;
  const notes = reactionsFor(b.id).filter(r => r.kind === 'note');
  // Three lines are enough to decide whether to read on.
  const cut = inFeed && !opened.has(b.id) && isLong(b.body || '');
  const changes = changesOf(b);
  // In the Feed only what is new, until the whole piece is asked for.
  const news = inFeed && !opened.has(b.id) && !isCard(b) && changes?.hasNew && !changes.isRewrite;
  const whole = () => { opened.add(b.id); render(); };
  const like = e => {
    if (e.target.closest('button, a, video, summary')) return;
    getSelection()?.removeAllRanges();
    if (thumbOf(b) !== 'up') react(b, 'up');
  };
  return h('article', { class: 'block' + (inFeed ? ' card' : ''), id: 'b-' + b.id, ondblclick: like },
    inFeed && w ? h('div', { class: 'top-line' },
      h('button', { class: 'link small muted', onclick: () => { workFilter = { id: null, filter: 'all' }; go('#/work/' + encodeURIComponent(w.id) + '/' + encodeURIComponent(b.id)); } }, topLine(b, w) + ' →'),
      isRenewed(b) ? h('span', { class: 'small renewed' }, 'Updated') : null) : null,
    safeClip(b.video) ? clipView(b, picture) : b.clip && MODE === 'cloud' && commonsURL(b.commons_id) ? publicFilm(b.commons_id, b.title) : news && !b.clip ? null : picture,
    b.clip && !safeClip(b.video) && !(MODE === 'cloud' && commonsURL(b.commons_id)) ? h('p', { class: 'muted small' }, '🎧 A clip in your own voice. Play, share and publish it in the iPhone app: the recording is only there. Once it is published, it also plays here.') : null,
    b.title && !isCard(b) ? h('h2', {}, b.title) : null,
    changes ? changesHeader(b, changes) : null,
    changes && isCard(b) ? h('p', { class: 'muted' }, 'Before: “' + changes.before + '”') : null,
    b.body && !isCard(b) ? (news ? blockText(b, false, onlyNew(changes)) : blockText(b, cut, changes ? allMarked(changes) : [b.body])) : null,
    news ? h('button', { class: 'link small muted', onclick: whole }, 'See the whole piece')
      : cut && !isCard(b) ? h('button', { class: 'link small muted', 'aria-label': 'Show the whole text', onclick: whole }, 'more') : null,
    b.caption && !isCard(b) && (!cut || isProposal(b)) && !news ? h('p', { class: 'muted small caption' }, b.caption) : null,
    !inFeed && notes.length ? h('ul', { class: 'notes small muted' }, notes.map(n => h('li', {}, n.note + ' · ' + dayLabel(n.created_at)))) : null,
    !inFeed && (b.history || []).length ? h('details', { class: 'small' }, h('summary', { class: 'muted' }, `${b.history.length + 1} versions`),
      versionsOf(b).reverse().map(v => h('div', { class: 'version' }, h('div', { class: 'muted' }, dayLabel(v.at)), h('p', {}, v.body)))) : null,
    reactionBar(b));
}
// What is left of a card after Publish, until the Feed is opened again.
function publishedLine(b) {
  const state = publishState(b);
  return h('article', { class: 'block card published-line', id: 'b-' + b.id },
    h('span', {}, { queued: 'Publishing soon', updating: 'The update goes out soon' }[state] || 'Published ✓'), ' · ',
    h('button', { class: 'link', onclick: () => { workFilter = { id: null, filter: 'all' }; go('#/work/' + encodeURIComponent(homeOf(b)) + '/' + encodeURIComponent(b.id)); } }, 'See it in Projects'));
}
// The newest published clips, small and side by side: what was made on the iPhone has no card in this Feed.
function publishedClips() {
  const films = phoneFilms();
  return films.length ? h('section', { class: 'clip-row' }, h('div', { class: 'clip-row-top' }, h('h2', {}, 'Clips you published'),
    films.length > 3 ? h('button', { class: 'link small', onclick: () => { projectFilter = 'all'; go('#/singles/video'); } }, `All ${films.length}`) : null),
    h('ul', {}, films.slice(0, 3).map(f => h('li', { id: 'film-' + f.id }, publicFilm(f.id, f.title), h('a', { href: commonsURL(f.id) }, f.title || 'Clip'))))) : null;
}
function feedView() {
  localStorage.setItem(LOOKED_KEY, new Date().toISOString());
  rememberLook();
  const list = feedBlocks();
  return h('div', { class: 'feed' },
    h('h1', {}, 'Feed'),
    agentStatus(),
    publishedClips(),
    list.length ? list.map(b => hasLeft(b) ? publishedLine(b) : blockCard(b, true))
      : cards().length ? h('p', { class: 'muted' }, 'Nothing new. What you published or disliked is in Projects.')
      : h('p', { class: 'muted' }, 'Nothing made yet. Keep journaling: when an entry turns into something real, like a scene, a passage or a picture, it appears here.'));
}
// What a thumbs-down took out of the Feed.
function dislikedView() {
  const list = dislikedBlocks();
  return h('div', { class: 'feed' },
    h('button', { class: 'link small', onclick: () => go('#/projects') }, '← Projects'),
    h('h1', {}, 'Disliked'),
    h('p', { class: 'muted small' }, list.length ? 'Press 👎 again to bring a piece back to the Feed, or comment to ask for another version.' : 'Nothing here. A piece you dislike moves here from the Feed.'),
    list.map(b => blockCard(b, true)));
}
function workView(id) {
  const w = workByID(id);
  if (!w) return h('div', {}, h('h1', {}, 'Feed'), h('p', { class: 'muted' }, 'This work is not here any more.'), h('button', { class: 'link', onclick: () => go('#/feed') }, 'Back to the feed'));
  const idea = atlasPage(w.page_id), pub = safeHttps(w.published_url);
  const filter = workFilter.id === id ? workFilter.filter : 'all', all = workBlocks(id), shown = all.filter(PIECES[filter].shows);
  const focus = decodeURIComponent(location.hash.split('/')[3] || '');
  if (focus) setTimeout(() => document.getElementById('b-' + focus)?.scrollIntoView({ block: 'start' }), 0);
  return h('div', { class: 'feed work' },
    h('button', { class: 'link small', onclick: () => go('#/feed') }, '← Feed'),
    isCollection(w) ? coverView(w) : null,
    h('h1', {}, w.title),
    w.summary ? h('p', { class: 'muted' }, w.summary) : null,
    h('p', { class: 'small' }, idea ? h('button', { class: 'link', onclick: () => go('#/idea/' + encodeURIComponent(idea.id)) }, idea.title) : null,
      pub ? [' · ', h('a', { href: pub, target: '_blank', rel: 'noopener noreferrer' }, 'Published version')] : null),
    w.gaps ? h('p', {}, h('span', { class: 'muted' }, 'Still missing: '), w.gaps) : null,
    filter !== 'all' || new Set(all.map(isPublished)).size > 1 ? filterBar(filter, f => { workFilter = { id, filter: f }; render(); }) : null,
    shown.length || !all.length ? shown.map(b => blockCard(b, false)) : nothingFiltered(filter));
}

// One line: when the works agent last ran.
function agentStatus() {
  const run = [...(state.works.runs || [])].sort((a, b) => (b.started_at || '').localeCompare(a.started_at || ''))[0];
  if (!run) return null;
  const at = run.finished_at || run.started_at;
  return h('p', { class: 'updated small muted' }, 'Updated ' + dayLabel(at).replace(/^(Today|Yesterday)$/, m => m.toLowerCase()) + ' at ' + new Date(at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }));
}

// ---------- projects: the collections as covers, then the single pieces ----------
const coverOf = w => safeSvg(w.cover) ? 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(w.cover)
  : workBlocks(w.id).map(pictureOf).find(Boolean) || null;
// When anything in a work last changed: the work itself or any of its blocks.
const lastActivity = w => workBlocks(w.id).map(changedAt).reduce((m, t) => t > m ? t : m, w.updated_at);
const whenLabel = iso => iso ? dayLabel(iso).replace(/^(Today|Yesterday)$/, m => m.toLowerCase()) : '';
// Which pieces Projects shows. Published: in the commons, on the owner's website, or both.
const isPublished = b => !!(b.done_at || commonsURL(b.commons_id));
const PIECES = {
  all: { label: 'All', shows: () => true, count: (n, part = 'piece') => `${n} ${part}${n === 1 ? '' : 's'}` },
  drafts: { label: 'Drafts', shows: b => !isPublished(b), count: n => `${n} ${n === 1 ? 'draft' : 'drafts'}` },
  published: { label: 'Published', shows: isPublished, count: n => `${n} published` },
};
let projectFilter = 'all', workFilter = { id: null, filter: 'all' };
const filterBar = (now, pick) => h('div', { class: 'filters' }, Object.entries(PIECES).map(([key, { label }]) =>
  h('button', { class: now === key ? 'on' : '', 'aria-pressed': String(now === key), onclick: () => pick(key) }, label)));
const projectFilterBar = () => filterBar(projectFilter, f => { projectFilter = f; render(); });
const nothingFiltered = f => h('p', { class: 'muted' }, f === 'published' ? 'Nothing published yet. Press Publish on a piece you like.' : 'No drafts here: everything is published.');
const piecesOf = w => workBlocks(w.id).filter(PIECES[projectFilter].shows);
const PART_NAME = { script: 'scene', book: 'chapter', essay: 'essay' };
const SINGLES = { card: 'Cards and picture stories', post: 'Short posts', video: 'Clips' };
// The collections that have such a piece, the most recently worked-on first.
const collections = () => state.works.works.filter(w => !w.deleted && isCollection(w) && piecesOf(w).length)
  .map(w => [w, lastActivity(w)]).sort((a, b) => b[1].localeCompare(a[1])).map(x => x[0]);
// The pieces that belong to no collection, by kind of work, the newest first.
const singles = kind => state.works.works.filter(w => !w.deleted && w.kind === kind).flatMap(piecesOf).sort((a, b) => b.created_at.localeCompare(a.created_at));
// A collection as it stands on a shelf, as CoverView in BookViews.swift.
function coverView(w) {
  const src = coverOf(w);
  return h('span', { class: 'cover' + (src ? '' : ' plain') }, src ? h('img', { src, alt: '' }) : null, h('span', { class: 'cover-title' }, w.title));
}
function projectsView() {
  const shelf = collections(), loose = Object.keys(SINGLES).map(kind => [kind, singles(kind).length + (kind === 'video' && projectFilter !== 'drafts' ? phoneFilms().length : 0)]).filter(x => x[1]);
  return h('div', {},
    h('h1', {}, 'Projects'),
    MODE === 'cloud' && AUTHOR.test(state.author || '')
      ? h('p', {}, h('a', { href: '/commons/by/' + state.author + '/' }, 'My public page'), h('span', { class: 'muted small' }, ' · what others see of you in the commons')) : null,
    state.works.works.some(w => !w.deleted) ? projectFilterBar() : null,
    shelf.length ? h('ul', { class: 'shelf' }, shelf.map(w => h('li', {}, h('button', { onclick: () => { workFilter = { id: w.id, filter: projectFilter }; go('#/work/' + encodeURIComponent(w.id)); } },
      coverView(w), h('span', { class: 'muted small' }, `${PIECES[projectFilter].count(piecesOf(w).length, PART_NAME[w.kind] || 'part')} · ${whenLabel(lastActivity(w))}`))))) : null,
    loose.length ? [h('h2', {}, 'Single pieces'), h('ul', { class: 'singles' }, loose.map(([kind, n]) =>
      h('li', {}, h('button', { class: 'link', onclick: () => go('#/singles/' + kind) }, SINGLES[kind]), h('span', { class: 'muted small' }, ' · ' + PIECES[projectFilter].count(n)))))] : null,
    shelf.length || loose.length ? null : projectFilter === 'all' ? h('p', { class: 'muted' }, 'Nothing made yet.') : nothingFiltered(projectFilter),
    dislikedBlocks().length ? h('p', {}, h('button', { class: 'link', onclick: () => go('#/disliked') }, 'Disliked'), h('span', { class: 'muted small' }, ` · taken out of your Feed: ${dislikedBlocks().length}`)) : null);
}
function singlesView(kind) {
  const list = SINGLES[kind] ? singles(kind) : [], films = kind === 'video' && projectFilter !== 'drafts' ? phoneFilms() : [];
  return h('div', { class: 'feed' },
    h('button', { class: 'link small', onclick: () => go('#/projects') }, '← Projects'),
    h('h1', {}, SINGLES[kind] || 'Single pieces'),
    projectFilterBar(),
    films.map(phoneFilmCard),
    list.length ? list.map(b => blockCard(b, true)) : films.length ? null : nothingFiltered(projectFilter));
}

// ---------- discover: things from outside, chosen for the ideas in the atlas (written by the works agent) ----------
const ROLES = { gap: 'Fill a gap', extend: 'Go further', challenge: 'Think again' };
let findFilter = 'all';
const findReactions = id => state.discover.reactions.filter(r => r.find_id === id && !r.deleted);
const findHas = (id, kind) => findReactions(id).some(r => r.kind === kind);
const dislikedFinds = () => state.discover.reactions.filter(r => r.kind === 'down' && !r.deleted).sort((a, b) => b.updated_at.localeCompare(a.updated_at))
  .map(r => ({ why: r.note, find: state.discover.finds.find(f => f.id === r.find_id && !f.deleted && safeHttps(f.url)) })).filter(x => x.find);
let showDisliked = false;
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
  let hides = kind === 'down';
  try {
    if (kind === 'up' || kind === 'down') {
      for (const r of findReactions(f.id).filter(r => r.kind === 'up' || r.kind === 'down')) await saveFindReaction({ ...r, deleted: true, updated_at: now });
    }
    if (!(had && (kind === 'up' || kind === 'down'))) {
      await saveFindReaction({ id: uid('react'), find_id: f.id, kind, note, seconds: 0, created_at: now, updated_at: now, deleted: false });
    }
    if (kind === 'down' && !had) flash('Hidden. Your agent will bring less like this.', { undo: () => reactToFind(f, 'down'),
      why: { reasons: ['Not my subject', 'Too basic', 'Knew it already'], pick: r => sayWhy(findReactions(f.id), saveFindReaction, r) } });
    if (kind === 'note') flash('Saved. Your agent reads this before it looks again.');
  } catch (e) { flash(e.message, { sticky: true }); hides = true; }
  // Only the row of buttons changes with a like, so that a video goes on playing.
  const row = document.querySelector(`#f-${CSS.escape(f.id)} .reactions`);
  if (hides || !row || findFilter === 'kept') render(); else row.replaceWith(findBar(f));
}

// The video's id, from the addresses YouTube uses. As in Discover.swift.
function youTubeID(address) {
  let u; try { u = new URL(address); } catch { return null; }
  const parts = u.pathname.split('/').filter(Boolean);
  const id = u.protocol !== 'https:' ? null : u.hostname === 'youtu.be' ? parts[0]
    : !['youtube.com', 'www.youtube.com', 'm.youtube.com'].includes(u.hostname) ? null
    : u.pathname === '/watch' ? u.searchParams.get('v') : parts.length === 2 && ['shorts', 'embed', 'live'].includes(parts[0]) ? parts[1] : null;
  return /^[A-Za-z0-9_-]{11}$/.test(id || '') ? id : null;
}
const clock = s => (s >= 3600 ? Math.floor(s / 3600) + ':' + String(Math.floor(s / 60) % 60).padStart(2, '0') : Math.floor(s / 60)) + ':' + String(s % 60).padStart(2, '0');
const headline = f => f.hook || f.title;

// The video's own still; a tap puts YouTube's player in its place, at the part that matters. One plays at a time.
let stopVideo = null;
function videoView(f, id) {
  const start = Number.isInteger(f.starts_at) && f.starts_at > 0 ? f.starts_at : 0;
  const box = h('div', { class: 'video' });
  const still = h('button', { class: 'still', 'aria-label': 'Play ' + f.title, onclick: () => {
    stopVideo?.();
    stopVideo = () => { box.replaceChildren(still); stopVideo = null; };
    box.replaceChildren(h('iframe', { src: `https://www.youtube-nocookie.com/embed/${id}?autoplay=1&playsinline=1&rel=0&start=${start}`, title: f.title,
      // YouTube refuses to play for a page that does not say who it is.
      referrerpolicy: 'strict-origin-when-cross-origin', allow: 'autoplay; encrypted-media; picture-in-picture; fullscreen', allowfullscreen: true }));
    reactToFind(f, 'opened');
  } },
    h('img', { src: `https://i.ytimg.com/vi/${id}/hqdefault.jpg`, alt: '', loading: 'lazy' }),
    h('span', { class: 'play', 'aria-hidden': 'true' }, '▶'),
    start ? h('span', { class: 'starts' }, 'Starts at ' + clock(start)) : null);
  box.append(still);
  return box;
}

function findPicture(f) {
  const video = youTubeID(f.url), slides = slidesOf(f), img = safeSvg(f.svg) && pictureOf(f);
  // The local view promises that nothing goes online, and YouTube's pictures would.
  if (video && MODE === 'cloud') return videoView(f, video);
  if (slides) return slidesView(f, slides);
  if (img) return h('img', { class: 'picture', src: img, alt: wordsIn(f.svg), loading: 'lazy' });
  return h('div', { class: 'words-cover' }, headline(f));
}

function findBar(f) {
  const liked = findHas(f.id, 'up');
  const share = async () => {
    if (navigator.share) { try { await navigator.share({ title: f.title, url: f.url }); } catch {} return; }
    try { await navigator.clipboard.writeText(f.url); flash('Link copied'); } catch { flash('Copying was not allowed here'); }
  };
  return h('div', { class: 'reactions' },
    heart(liked, () => reactToFind(f, 'up')),
    h('button', { class: 'icon', title: 'Dislike', 'aria-label': 'Dislike', onclick: () => reactToFind(f, 'down') }, '👎'),
    h('button', { class: 'icon', title: 'Comment', 'aria-label': 'Comment', onclick: () => openComments('f-' + f.id, { prompt: 'More like this, less of that?', earlier: findReactions(f.id).filter(r => r.kind === 'note'), send: n => reactToFind(f, 'note', n) }) }, '💬'),
    h('button', { class: 'link small', onclick: share }, 'Share'),
    f.commons_id && MODE === 'cloud' ? [h('button', { class: 'link small muted', onclick: () => reportPiece(f) }, 'Report'),
      h('button', { class: 'link small muted', onclick: () => muteAuthor(f) }, 'Block author')] : null,
    h('span', { class: 'grow' }),
    h('button', { class: 'primary', onclick: () => replyTo(f) }, 'Reply'));
}

// A reply is a journal entry of the owner's, with the card kept next to it. As JournalContext in Models.swift.
const aboutFind = f => ({ find_id: f.id, title: f.title, url: f.url, source: f.source || '', gist: f.gist || '', question: f.question || '' });
const replyTo = f => { reactToFind(f, 'opened'); go('#/new/' + encodeURIComponent(f.id)); };
const repliesTo = id => state.journals.filter(j => !j.deleted && j.about?.find_id === id).sort((a, b) => b.created_at.localeCompare(a.created_at));
function answeredCard(about) {
  if (!about?.title) return null;
  return h('aside', { class: 'answers' },
    h('div', { class: 'muted small' }, 'Your reply to'),
    h('strong', {}, safeHttps(about.url) ? h('a', { href: about.url, target: '_blank', rel: 'noopener noreferrer' }, about.title) : about.title),
    about.source ? h('div', { class: 'muted small' }, about.source) : null,
    about.gist ? h('p', { class: 'small' }, about.gist) : null,
    about.question ? h('p', { class: 'find-question' }, about.question) : null);
}

function findCard(f) {
  const date = f.published_on ? new Date(f.published_on + 'T12:00:00Z').toLocaleDateString(undefined, { month: 'short', year: 'numeric' }) : '';
  const length = f.minutes ? f.minutes + (['video', 'podcast'].includes(f.format) ? ' min' : ' min read') : '';
  const idea = (f.page_ids || []).map(atlasPage).find(Boolean);
  const verb = f.format === 'video' ? 'Watch' : f.format === 'podcast' ? 'Listen' : f.format === 'book' ? 'See the book' : 'Read';
  const cut = !opened.has(f.id) && (f.why || isLong(f.gist || ''));
  const plain = !safeSvg(f.svg) && !(youTubeID(f.url) && MODE === 'cloud');
  const reply = repliesTo(f.id)[0];
  const like = e => {
    if (e.target.closest('button, a, iframe')) return;
    getSelection()?.removeAllRanges();
    if (!findHas(f.id, 'up')) reactToFind(f, 'up');
  };
  const card = h('article', { class: 'card find ' + (f.surprise ? 'surprise' : f.role), id: 'f-' + f.id, ondblclick: like },
    h('div', { class: 'find-top small' },
      h('span', { class: 'find-role' }, f.surprise ? 'Today’s surprise' : ROLES[f.role]),
      idea ? h('button', { class: 'link muted', onclick: () => go('#/idea/' + encodeURIComponent(idea.id)) }, '· ' + idea.title + ' →')
        : f.surprise ? h('span', { class: 'muted' }, '· outside your usual subjects') : null),
    findPicture(f),
    plain ? null : h('h2', {}, headline(f)),
    f.gist ? h('p', { class: 'block-text' + (cut ? ' cut' : '') }, f.gist) : null,
    // In place, so that a video goes on playing.
    cut ? h('button', { class: 'link small muted', 'aria-label': 'Show the whole text', onclick: e => {
      opened.add(f.id);
      e.target.previousElementSibling?.classList.remove('cut');
      e.target.replaceWith(whyHere(f) || '');
    } }, 'more') : whyHere(f),
    h('a', { class: 'source-line', href: f.url, target: '_blank', rel: 'noopener noreferrer', onclick: () => { reactToFind(f, 'opened'); } },
      h('span', {}, headline(f) !== f.title ? h('span', { class: 'original' }, f.title) : null,
        h('span', { class: 'muted small' }, [f.source, f.author === f.source ? '' : f.author, formatName(f), length, date].filter(Boolean).join(' · '))),
      h('span', { class: 'small' }, verb + ' ↗')),
    f.question ? h('button', { class: 'link find-question', onclick: () => replyTo(f) }, f.question) : null,
    reply ? h('button', { class: 'link small', onclick: () => go('#/journal/' + encodeURIComponent(reply.id)) }, '↩ You replied: ' + journalTitle(reply)) : null,
    findBar(f));
  watchFind?.observe(card);
  return card;
}
const whyHere = f => f.why ? h('div', { class: 'find-why' }, h('div', { class: 'small find-role' }, 'Why it is here'), h('p', {}, f.why)) : null;

// Finds that were on this screen in this browser. What is not in here, and was not opened anywhere, is new.
const SEEN_KEY = 'slowclaw.discover.seen';
const seenFinds = () => { try { return new Set(JSON.parse(localStorage.getItem(SEEN_KEY) || '[]')); } catch { return new Set(); } };
const isNewFind = f => !seenFinds().has(f.id) && !findHas(f.id, 'opened');
const watchFind = 'IntersectionObserver' in window ? new IntersectionObserver(entries => {
  const now = entries.filter(e => e.isIntersecting).map(e => e.target.id.slice(2));
  entries.filter(e => e.isIntersecting || !e.target.isConnected).forEach(e => watchFind.unobserve(e.target));
  if (!now.length) return;
  const there = new Set(state.discover.finds.map(f => f.id));
  try { localStorage.setItem(SEEN_KEY, JSON.stringify([...new Set([...seenFinds(), ...now])].filter(id => there.has(id)))); } catch {}
}, { threshold: 0.4 }) : null;
// What was seen before this visit. Held still during a visit, so that no card moves away while someone looks.
let seenBefore = null, showEarlier = false;
window.addEventListener('hashchange', () => { if (route().view !== 'discover') { seenBefore = null; showEarlier = false; stopVideo = null; } });

function caughtUp(first) {
  return h('div', { class: 'caught-up' },
    h('div', { class: 'tick', 'aria-hidden': 'true' }, '✓'),
    h('strong', {}, "You're caught up"),
    h('p', { class: 'muted' }, first ? 'Nothing new since your last visit. What is on your mind?' : 'That was everything new. What stayed with you?'),
    h('button', { onclick: newJournal }, 'Write a journal'));
}

function discoverView() {
  const all = visibleFinds();
  if (!seenBefore && state.discover.finds.length) seenBefore = new Set(state.discover.finds.filter(f => !isNewFind(f)).map(f => f.id));
  const list = findFilter === 'all' ? all : findFilter === 'kept' ? all.filter(f => findHas(f.id, 'up')) : all.filter(f => f.role === findFilter);
  const fresh = list.filter(f => !seenBefore?.has(f.id)), earlier = list.filter(f => seenBefore?.has(f.id));
  const run = [...state.discover.runs].sort((a, b) => (b.started_at || '').localeCompare(a.started_at || ''))[0];
  return h('div', { class: 'feed discover' },
    h('h1', {}, 'Discover'),
    h('p', { class: 'muted small' }, 'From the outside world, for the ideas in your atlas. The most important come first.'),
    all.length ? h('div', { class: 'filters' }, [['all', 'All'], ...Object.entries(ROLES), ['kept', 'Liked']].map(([key, label]) =>
      h('button', { class: findFilter === key ? 'on' : '', 'aria-pressed': String(findFilter === key), onclick: () => { findFilter = key; render(); } }, label))) : null,
    !all.length ? h('p', { class: 'muted' }, 'Nothing here right now.')
      : findFilter === 'kept' ? (list.length ? list.map(findCard) : h('p', { class: 'muted' }, 'Nothing liked yet. Like a card to keep it here.'))
      : [...fresh.map(findCard), caughtUp(!fresh.length),
        earlier.length ? h('button', { class: 'link earlier', 'aria-expanded': String(showEarlier), onclick: () => { showEarlier = !showEarlier; render(); } },
          showEarlier ? 'Hide earlier cards' : `Show earlier cards (${earlier.length})`) : null,
        ...(showEarlier ? earlier.map(findCard) : [])],
    dislikedFinds().length ? h('details', { class: 'disliked-finds small', open: showDisliked, ontoggle: e => { showDisliked = e.target.open; } },
      h('summary', {}, `Disliked (${dislikedFinds().length})`),
      h('ul', {}, dislikedFinds().map(({ find, why }) => h('li', {}, headline(find) + (why ? ' · ' + why : '') + ' ',
        h('button', { class: 'link small', onclick: () => reactToFind(find, 'down') }, 'Bring back'))))) : null,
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
