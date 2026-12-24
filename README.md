# SlowClaw

Open the app, tap the red button, talk. SlowClaw transcribes on the iPhone, cleans the
transcript up, and files the entry into a **space** (Work, Health, Ideas…) together with the
**to-dos, ideas, questions and notes** it contains. The passages worth keeping grow into a
**living book**, and **Discover** brings a few things from outside that fill gaps in your
ideas, take them further or make you think again. Everything syncs as text to
[slowclaw.social](https://slowclaw.social), or stays on your Wi-Fi with the local view.

## How it fits together

```
iPhone app (ios-app/)                         Supabase (supabase/)            Website (web/)
──────────────────────                        ────────────────────            ──────────────
record ─► Apple Speech (on device)            journals                        sign in
        ─► Apple Intelligence cleanup ──text──► spaces        ◄──── text ────► spaces + lists
        ─► Apple Intelligence organizer        space_items                     read / edit
audio stays on the phone                      owner-only RLS                  static files on Pages
```

- **No server-side AI.** Cleanup, organizing and space overviews use Apple's on-device
  Foundation Models (iOS 26, Apple Intelligence). Without it the app falls back to simple
  rules and still works.
- **Audio is never uploaded.** Only journal text, spaces and items sync, which keeps the
  Supabase project comfortably on the free tier.
- **Last edit wins.** Each row carries `updated_at`; the database ignores older writes.

## The app

| Tab | What it does |
| --- | --- |
| Journal | All entries by day, your to-dos (checklist button: every open to-do from every space; check things off or add one), search (text, titles and space names), big record button, write button, and an **import** button for audio files (for example from Voice Memos: select one or more, Share → SlowClaw, or Save to Files and import). Imported audio stays on the phone and is transcribed there. Tap an entry to edit it, move it to another space, replay its audio or see the original transcript. Long-press an entry to file, share or delete it. |
| Feed | What your journaling has produced: finished blocks such as a scene of a script, a passage, a storyboard frame or a short film of a scene, newest first. Text added today is highlighted strongly and the last three days faintly; or highlight "new since I last looked". Open a work to read it whole, with every earlier version. React with 👍 / 👎 or say what to change, typed or spoken (the audio of a comment is deleted once it is written out); **Share** uses the share sheet, **Send** opens your own mail app, **Publish** goes out on the works agent's next run. See `docs/works-agent.md`. |
| Discover | Articles, news and videos from the outside world, the most important on top, each chosen for one of your ideas: **Fill a gap**, **Go further** or **Think again**. Each says what it is, why it matters to that idea, and leaves you a question to record a journal about. Keep it, turn it down, or say what you would rather see; the agent reads that before it looks again. Every search it sent is listed. See `docs/discover.md`. |
| Spaces | Your **projects** as thumbnails, most recently worked on first, then the **Idea atlas** and **Journal spaces**. The book is one of the projects. Journal spaces are your areas of life: each has an on-device overview, to-dos (with checkboxes), ideas, questions, notes and its journal entries. "Organize unsorted" files older entries in one go. |
| Settings (gear on Journal) | Sync (with this iPhone's key or email), sign a browser in by QR, the local view, Nostr identity backup, capture options, export. |

Say "Record a journal in SlowClaw" to Siri, or put the **Record journal** shortcut on the Action
Button or Lock Screen, to start recording without tapping through the app. Leaving a recording
takes a confirmation once it is longer than a few seconds.

The website has the same To-dos page, and journal edits there save automatically. Click any
to-do, idea, question or note to edit it; checking off or removing one offers Undo. `/` jumps to
search and `n` starts a new entry.

### The living book

Your journals become a book of themes. A small sentence-embedding model bundled in the app
(MiniLM, the same one used to tune this on real journals) splits each entry into topics, keeps the
most substantial passage of each in your own words, drops repeats, and lays them out as one
reading path in which each passage leads to the next and thoughts said back to back stay together;
chapters are the best places to cut that path. Where the book jumps, a quiet marker invites you to
record the missing piece. Chapters are named after their own most distinctive
phrases. It appears right away; when the phone is idle Apple Intelligence tidies each passage
(keeping your words). Details in `docs/book.md`.

Continue any entry with **Continue recording**: the new words are added to the same entry.

### The feed and the works agent

You journal; things get made. A scheduled Claude session, the **works agent** (`docs/works-agent.md`),
reads new entries, the atlas and your reactions every few hours. It writes **works** (a movie script,
an essay, an email) as small **blocks**, one meaningful piece each, that grow through stages: text, then a
picture, later 3D and video. Blocks appear in the Feed. The agent never sends or posts anything. Share and
Send happen from your phone; Publish waits for your tap, then puts the block on zanynik.com/works.
Works and blocks are read-only in the apps; your reactions are the only thing they write.

Spaces shows **Projects**: each work as a thumbnail with its title, grouped by the top idea it belongs
to (for example The Moneyless World → the movie script and the book). The top of the Feed shows when
the agent last ran, what it did, and a link to that run's Claude session.

Each recording in an entry has a **re-transcribe** button: the phone transcribes that audio again
and shows the new text to check before it replaces just that recording's part of the entry.

### The idea atlas

Spaces opens the **Idea atlas**: every idea and project, grouped by area, with the pieces of a big
project under it. Each idea has a status (spark, exploring, building, shipped, parked, dead end),
links and a path: the journal entries that moved it forward, taught something, or hit a dead end.
New entries are linked on the phone: MiniLM shortlists the closest ideas and Apple Intelligence
picks the ones the entry is really about and whether it is progress, a learning, a dead end or a
note (without Apple Intelligence only a clear match is linked). Change the links by hand under
"Ideas" on any entry; older entries are linked with "Link older entries". The tables follow the
Unity Ontology layout (areas = domains, ideas = pages, linked entries = snippets), so the same
data can be exported to a Unity Catalog knowledge base. The website shows the atlas too.

### Signing in a browser

- **slowclaw.social:** the page shows a QR code. Scan it in Settings. The phone proves it holds
  its Nostr key, the server issues a session for your account, and the phone encrypts it with
  a key that only exists in the QR code; the relay in between only sees ciphertext.
- **Local view (no cloud):** turn on "View on a computer, without the cloud", open the address
  it shows on a computer on the same Wi-Fi, and scan that page's code. The phone serves the
  website and your data directly; keep SlowClaw open while you use it.

The Nostr key is created on the phone (or carried over from older builds), kept in iCloud
Keychain, and can be backed up as an `nsec` from Settings.

Journals from earlier SlowClaw builds are imported automatically on first launch (read-only;
the old database and recordings are left in place).

## Repository

| Path | Contents |
| --- | --- |
| `ios-app/` | SwiftUI app. `project.yml` is the XcodeGen spec. Sources are grouped by area under `SlowClawApp/` (`App`, `Capture`, `Journal`, `Book`, `Discover`, `Sync`; see `AGENTS.md`). One package: `libsecp256k1` for Nostr signatures. `Tests/` runs on the simulator in the PR check. |
| `web/` | Static website (`index.html`, `app.js`, `style.css`). No build step. `mode.js` picks cloud or local; the app bundles this folder and serves it for the local view. |
| `tools/web-dev/` | Work on the website without an iPhone: a sample-data server and a browser smoke test. |
| `tools/prototype/` | Where book rules are tried on real journals before they are ported. |
| `docs/` | How the book and Discover work and what was measured; the instructions of the nightly and works agents. |
| `supabase/migrations/` | Database history. `20261103094822_simple_journal_sync.sql` and `20261104090000_book_and_nostr_links.sql` define the current tables; `20261220090000_atlas.sql` adds the idea atlas (`atlas_domains`, `atlas_pages`, `atlas_snippets`); `20261220120000_works.sql` and the two after it add works, blocks, reactions and the agent's run log; `20261223130000_works_videos.sql` adds private storage for the agent's short films; `20261224140000_works_film_publishing.sql` lets the agent fetch a film you published; `20261223160000_discover_finds.sql` adds Discover's finds, reactions and run log. |
| `supabase/functions/` | `cloud-login` (Nostr-proof sign-in and key linking) and `cloud-qr` (two-minute relay for sealed browser sessions). |
| `.github/workflows/` | `pub-testflight.yml` (PR compile check and unit tests; TestFlight upload on `main`), `web-check.yml` (PR website smoke test), `pages.yml` (website deploy), `nightly-release.yml` (gate for `nightly/*` branches), `workflow-sanity.yml`. |

## Building

```sh
brew install xcodegen
cd ios-app && xcodegen generate && open SlowClaw.xcodeproj
```

Work on the website with sample data, no iPhone or account needed:

```sh
node tools/web-dev/server.mjs      # http://localhost:8787, local mode
node tools/web-dev/smoke.mjs       # clicks through it in a browser (needs playwright)
```

For the cloud sign-in page, any static server works: `cd web && python3 -m http.server`.

## Releasing

- **iPhone:** merge to `main` with changes under `ios-app/` → the TestFlight workflow signs and
  uploads (needs the App Store Connect secrets and `APPLE_DEVELOPMENT_TEAM`). It can also be run
  manually from the Actions tab.
- **Website:** merge to `main` with changes under `web/` → Pages deploys `web/` as-is.
- **Database:** add a new file in `supabase/migrations/` and apply it to the project.

## Supabase notes

- Tables: `journals`, `spaces`, `space_items`, `book_nodes`, all keyed by `(user_id, id)` with
  owner-only RLS. `cloud_private.nostr_links` maps Nostr keys to accounts (service role only).
- The client URL and publishable key are in `CloudSync.swift` and `web/app.js`; they are public
  by design. Never put a secret/service key in client code.
- The `cloud-api` and `cloud-worker` functions, older `cloud_*` tables and the private audio bucket
  belong to the previous version and are unused. `cloud-login`, `cloud-qr` and the
  `cloud_phone_*` / `cloud_qr` database functions are in use.

## License

MIT or Apache-2.0, at your option.
