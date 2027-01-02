# SlowClaw

Open the app, tap the red button, talk. SlowClaw transcribes on the iPhone, cleans the
transcript up, gives it a title and picks out the **to-dos**. The **Feed** shows what your journals
grow into, and **Discover** brings a few things from outside that fill gaps in your
ideas, take them further or make you think again. What you publish goes to the **commons**
([slowclaw.social/commons](https://slowclaw.social/commons/)), where it can turn up in other people's Discover. Everything syncs as text to
[slowclaw.social](https://slowclaw.social), or stays on your Wi-Fi with the local view.

## How it fits together

```
iPhone app (ios-app/)                         Supabase (supabase/)            Website (web/)
──────────────────────                        ────────────────────            ──────────────
record ─► Apple Speech (on device)            journals                        sign in
        ─► Apple Intelligence cleanup ──text──► space_items   ◄──── text ────► journal, to-dos,
        ─► Apple Intelligence title + to-dos   works, atlas                    projects, feed
audio stays on the phone                      owner-only RLS                  static files on Pages
```

- **No server-side AI.** Cleanup, titles and to-dos use Apple's on-device
  Foundation Models (iOS 26, Apple Intelligence). Without it the app falls back to simple
  rules and still works. With the open model on, that model finds the title and the to-dos instead (`OpenTitle`, `OpenTodos`).
- **Recordings are never uploaded.** Only text syncs, and a voice clip you tap Publish on, which keeps the
  Supabase project comfortably on the free tier.
- **Last edit wins.** Each row carries `updated_at`; the database ignores older writes.

## The app

| Tab | What it does |
| --- | --- |
| Journal | All entries by day, your to-dos (checklist button: every open to-do in one list; check things off or add one), search (text and titles), big record button, write button, and an **import** button for audio files (for example from Voice Memos: select one or more, Share → SlowClaw, or Save to Files and import). Imported audio stays on the phone and is transcribed there. However old it is, it is then read like a new entry, under the date it was recorded. Tap an entry to edit it, replay its audio or see the original transcript. Long-press an entry to share or delete it. |
| Feed | What your journaling has produced: finished blocks such as a scene of a script, a passage, a storyboard frame, a short film of a scene, a **voice clip**, a **quote card**, a **picture story** or a **short post**, newest first, with one line on when it was last updated. A piece comes back to the top only when it was really rewritten, marked **Updated**, or when its film is ready. An updated card shows only the new sentences, marked, with the comment or journal that led to them; the whole piece is one tap away. The comparison is with the version you published, or else the one you last saw. Open a work to read it whole, with every earlier version. Every card has the same buttons, whatever it is: a heart (or a double tap), which means more like this, 👎, which takes it out of the Feed and into **Disliked** in Projects and offers one tap to say why, a comment that says what to change, typed or spoken, in a low panel that leaves the card in view (the audio of a comment is deleted once it is written out); **Share** uses the share sheet (or your own mail app for an email), and **Publish** asks first, then puts the piece in the commons at once (without the open model, or from the website, on the works agent's next run). The card then shrinks to a line that leads to Projects, and is gone the next time the Feed is opened. Now and then a **clip idea** appears: tap **Make clip** and the film is made on the next run; without a tap none is made. In the same way a **book idea** appears when several pieces belong together: **Make book** puts them in order under a cover. See `docs/works-agent.md`. |
| Discover | Articles, news and videos from the outside world, the most important on top, each chosen for one of your ideas: **Fill a gap**, **Go further** or **Think again**. Each says what it is, why it matters to that idea, and leaves you a question to record a journal about. The cards work like those in the Feed: a picture, a hook, like, dislike, comment and share. Long reads have their main points as slides, YouTube plays inside the card, and after the new ones you are caught up. **Reply** answers a card with a journal entry that keeps the card as its context. The open model reads all this before it looks again. Every search it sent is listed in its history (the clock). See `docs/discover.md`. |
| Projects | What your journals have grown into. First your **collections** as covers (a book, a script, a series of essays), then the **single pieces** by kind. **+** makes a book of pieces you have; **Edit** in a collection changes its title, order and pieces. **All / Drafts / Published** shows only what is still yours or what is out, and **My public page** opens your page in the commons. Then the **Idea atlas**. |
| Settings (gear on Journal) | The Feed's switches and what is sent to whom; **Sync and browsers** (with this iPhone's key or email, and the local view), signing a browser in by QR, a lock with Face ID or your passcode (off until you turn it on; recording works without unlocking), a backup of your key, a **backup of everything** in one file that you can restore on another iPhone, export as text, and a daily notification at a time you choose: off until you turn it on, one a day at most, only when a new card or an open question waits, and without words from your journals. |

Say "Record a journal in SlowClaw" to Siri, or put the **Record journal** shortcut on the Action
Button or Lock Screen, to start recording without tapping through the app. Leaving a recording
takes a confirmation once it is longer than a few seconds.

The website has the same To-dos page, and journal edits there save automatically. Click any
to-do to edit it; checking off or removing one offers Undo. `/` jumps to
search and `n` starts a new entry.

Continue any entry with **Continue recording**: the new words are added to the same entry. Deleting an entry removes all its recordings.
Without permission for speech recognition the app still records, and writes the words out once it is allowed.

### The feed and the works agent

You journal; things get made. While the app is open, an **open model** (see below) reads each new entry on the phone's behalf and makes **pieces**: a
passage, a short post, a quote card, a picture story, a voice clip. It is the same for everyone. Nothing is ever sent or posted by itself: Share and
Send happen from your phone, and Publish waits for your tap, then puts the piece in the commons.
Each entry is read against what is going on first (`OpenGoing`): the ideas it touches as they stood before it, and the books and essay series. What it takes further, or opens as a new topic, can become a piece; what only says an earlier thought again makes nothing. The line above the piece says what it adds: "Zero Profit · hours instead of a room · 2 January".
It starts from the strongest new thought of the entry and makes at most two things from it, three from a long one; most entries give none. A second request reads each piece as a strict editor
(`OpenEditor`): a weak one is rewritten once or left out.

A new entry can also change an older piece, when the thinking behind it has really moved (`OpenRenewal`). The new version comes back to the Feed, marked
**Updated**, with the new sentences highlighted; the old text stays in its history, and a published piece stays public as it was until you tap **Update**.

The Feed also moves without a new entry (`OpenQuiet`). At most every three hours the open model looks through a few older ideas, by turns, and brings one thing back
if it is good: two ideas that meet, an old thought worth another look, an older piece that misses the point by now, or a question that is still open. At most three
a day, and often nothing. It happens when you open the app, and in the background when iOS allows it.

A scheduled Claude session, the **works agent** (`docs/works-agent.md`), made the owner's Feed until 30 December 2026. It still answers comments on those
older blocks (`works` and `blocks` in the database, read-only in the apps) and publishes them after a tap, and it makes the shared cards for Discover.

**Voice clips** are short podcast-style pieces of your recordings, in your own voice. When an entry holds a
passage worth hearing by itself, or you say "make a clip of this", the agent names the passage and a
mood. Your iPhone cuts it from the recording, takes out pauses, fillers and repeated lines, adds soft music and shows the words
as you say them, with pictures that the agent drew for it and that change with your words. It plays as soon as the sound is
cut; the vertical video is made after that, and **Share** and **Publish** wait for it. **Publish** uploads that one clip
and puts it in the commons; the recording itself never leaves the phone. Signed in on slowclaw.social, published clips also play there, at the top of the Feed and under Projects, Clips. The commons lists all of them at slowclaw.social/commons/clips/.

**Quote cards** (a short message on an upright picture) and **short posts** are the quickest things to
share. A quote card is only made from a line that holds for anyone; a thought about one project becomes a short post or a picture story that says what
it is about. Small words above a card name its subject, and the line above every piece in the Feed names the idea it belongs to. At most two of each are made a day. Publish puts them in the commons only.

**Picture stories** are several upright pictures to swipe through, with dots under them: an idea explained step by step, or a scene of a
script told in pictures. At most two a day. The commons lists them on a page of their own, slowclaw.social/commons/picture-stories/. Share hands all pictures to another app in order, for example for an Instagram carousel.
The open model makes them too, straight from a journal idea and without a script: 4 to 6 pictures in one place that change with the thought, at most one a day and four a week. They come into the Feed when the last picture is there. An image model paints them in one of six looks (gouache, ink,
linocut, cut paper, clay, photograph): the open model takes the look that fits the story, the looks of the last two stories rest, and so does for longer
the look of a story that was disliked. With Private AI on, or when the painter fails, they are drawn as simple shapes. **Make video** under a story turns it into a video with music, only when it is tapped.

**Said back to you** is a clip of half a minute in which a computer voice tells one of your thoughts back to you, with 5 or 6 painted
pictures and one comparison that you did not make, introduced as its own. At most two a week, in English, Spanish, French, Hindi, Italian and Portuguese, and not with Private AI. The clip says that it is a computer voice.

**Projects** shows each collection as a cover with its title, the most recently worked on first, and the
single pieces by kind. The top of the Feed shows when the agent last ran.

While you talk, the iPhone writes along in a fast mode. After Stop it goes over the recording again in a slower, more accurate one, on the phone too, and that text
takes the place of the first before anything else reads the entry. It listens for the first language in the iPhone's settings, in the variety set there (for example English (India)).

Each recording in an entry has a **re-transcribe** button: the phone transcribes that audio again
and shows the new text to check before it replaces just that recording's part of the entry.

### The open model

**Settings → Make my Feed** turns it on: DeepSeek V4.1 Flash, on every account. It starts from your iPhone after you journal or open the app, updates the
ideas, looks at older pieces, and then makes new ones and draws a picture for each.

- The iPhone sends the entry, its ideas and a few earlier entries to `supabase/functions/open-model`, which adds the API key and
  the limits and asks the model through [OpenRouter](https://openrouter.ai). Our server, OpenRouter and the host can read the text
  while they work on it. The function stores and logs none of it, and every request asks for hosts with zero data retention that do not train on it.
  What is kept: the account, the day, and the number, size and cost of requests.
- There is a second route that nobody can read along: a sealed machine at [Tinfoil](https://tinfoil.sh), which the iPhone checks
  before it locks the text to its key (`SealedAI`, `supabase/functions/sealed-ai`). It costs several times more. The **Private AI** switch in
  Settings, off by default, picks it, and what the app says follows the switch. The limits per person count both routes.
- What it makes, and your thumbs and notes on it, stay on the iPhone. Publish sends out that one piece, from the phone.

### Without the cloud

Someone new gets three short screens instead of a sign-up form. The app makes an account from the
phone's own key, and **that account never syncs**: journals, ideas, the Feed and Discover stay on the iPhone.

1. A new entry first updates the ideas (`IdeaPrompt`): links, sometimes a new idea, where the thinking stands, and one
   question to carry on from. Then it looks whether an older piece on these ideas has to change, and new pieces are written from the entry and only the ideas it touches (`OpenWriter`).
2. Discover (`OpenDiscover`) reads the whole public list of the commons and the finds and matches it here. A find comes with its picture and slides; only why it matters and the question are written for this reader. Once a day, and soon after a new entry that moves an idea (at most twice a day), it also searches
   the web. The request that searches holds only general subjects, never an entry or an idea, and every search is shown.
3. Publish asks once, with "Don't show again", and then one tap is enough (`PublishQueue`). In the background the open model writes the public line and looks for
   private details, and the person is asked only when it finds some. Then `commons-check` reads the exact words and leaves a pass in
   `commons_checks`; triggers on `commons_pieces` and `commons_authors` refuse words from a phone without a fresh pass.
4. The website and the local view are not part of these accounts. An account that syncs (the owner's) works the same way, but its journals and ideas are also on the server.

The Feed is open to everyone, with the limits in the one row of `open_ai_settings`: a sum per person and per month for all together
(at most a tenth of it a day), and new accounts per day and per address. When the sum is used up the Feed pauses and says so.
Set `open_to_all` to false to close it to new people. Invite codes give someone their own limits, which the total does not stop. They are rows in `sealed_ai_invites`: `seats`, requests a day, searches a week and a sum per month for each person.
**Settings → Delete my account** removes everything the server has (`account-delete`). What the app promises is on
[slowclaw.social/privacy](https://slowclaw.social/privacy/); change that page when any of this changes.

### Books

There are two things: a **piece** (a post, a card, an essay, a chapter, a scene, a clip) and a **collection**, pieces that belong together in
order under one cover. A book, a script and a series of essays all work the same way. A book can start as an idea in the Feed, or you make
one in Projects. Pieces keep what they are, so a book can be taken apart again. Each chapter has its own Publish button: the
book's page in the commons appears with the first one and grows with the rest. See `supabase/migrations/20261226090000_books.sql`.

When a new piece clearly carries a book or a series of essays further, the open model puts it at the end. Books from the time of the works
agent grow this way, too: they stay in the database, while the new chapters are only on the iPhone, and on the book's page once published.
A piece that a new entry brings for a collection goes there right away, and the collection's "still missing" is brought up to date with it. Other unpublished cards, posts, picture stories and clips go into the collection they were said about, each once; the top line of a piece shows the collection with its symbol, before and after Publish. What is published never moves by itself.

### The commons

The commons holds what people published from SlowClaw. **Published pieces travel, journals never do.**

1. You tap Publish on a block. The works agent checks it for private details, writes a short description
   and the public subjects it touches, and calls `commons_publish`, which copies the block as you saw it.
2. The piece gets a page on [slowclaw.social/commons](https://slowclaw.social/commons/), in the RSS feed of
   the commons and of its author, and in the sitemap. The pages are plain HTML, built by `tools/commons/`.
3. Another reader's agent compares the commons with that reader's ideas, on the reader's side, and brings
   a piece to their Discover when it fills a gap, goes further or disagrees well. No likes, no
   follower counts, and authors are not told who was matched.

Authors can take a piece out again; one that was only in the commons is then a draft again. Readers can report a piece or block its author; a piece that three
accounts report is taken down until reviewed (`select commons_review('<piece id>', true)` puts it back,
`false` keeps it down; `select commons_ban('<author id>')` takes everything of an author down and stops new pieces). An author needs a row in `commons_authors` (public name and address) before the first piece.

**Finds** ([slowclaw.social/commons/finds](https://slowclaw.social/commons/finds/)) are something else: short cards about good things elsewhere on
the web, each linking to its source. They are the public half of the works agent's Discover cards, without the reason, the question or anything else
that is about a reader (table `commons_finds`, `docs/discovery-agent.md`). `select commons_review_find('<id>', false)` takes one off.

### The idea atlas

Projects opens the **Idea atlas**: every idea and project, grouped by area, with the pieces of a big
project under it. Each idea has a status (spark, exploring, building, shipped, parked, dead end),
links and a path: the journal entries that moved it forward, taught something, or hit a dead end.
New entries are linked on the phone: MiniLM (a small sentence-embedding model bundled in the app) shortlists the closest ideas and Apple Intelligence
picks the ones the entry is really about and whether it is progress, a learning, a dead end or a
note (without Apple Intelligence only a clear match is linked). Change the links by hand under
"Ideas" on any entry. With your Feed on, the open model does this instead (`IdeaPrompt`): it links every new entry
(never changing links made by hand), adds an idea when one is really new, and keeps **Where my thinking stands** for each
idea: what you hold now, what changed and what is still open. Pieces are made from that and from all earlier
entries on the idea, so a new entry can also improve an old essay. The tables follow the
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
| `ios-app/` | SwiftUI app. `project.yml` is the XcodeGen spec. Sources are grouped by area under `SlowClawApp/` (`App`, `Capture`, `Journal`, `Atlas`, `Works`, `Discover`, `Sync`; see `AGENTS.md`). Two packages: `libsecp256k1` for Nostr signatures and `Tinfoil` for the sealed route to the open model. `Tests/` runs on the simulator in the PR check. |
| `web/` | Static website (`index.html` with the front page, `front.css`, its pictures in `front/`, `app.js`, `style.css`). No build step. `mode.js` picks cloud or local; the app bundles this folder and serves it for the local view. |
| `tools/films/` | Draws the works agent's short clips in five styles, with an example of each. See `docs/clip-styles.md`. |
| `tools/web-dev/` | Work on the website without an iPhone: a sample-data server and a browser smoke test. |
| `tools/commons/` | Builds the public pages, RSS feeds and sitemap of the commons. |
| `tools/safety/` | `test.mjs` tries the rules for what the open model does not make (`OpenSafety.swift`) with the material in `cases.json`. Run it after a change to those rules or to the model. `pictures.mjs` does the same for the rules that finished pictures are looked at with (`supabase/functions/_shared/look.ts`), with a folder of pictures of your own. |
| `tools/store/` | The App Store pictures: `pictures.mjs` puts words above the screenshots, `upload.mjs` puts them into the listing (workflow "App Store pictures"). `listing.mjs` sets version, description, news (`whats-new.txt`), reviewer notes and build there, and starts the next version once the last one is live, or says how things stand (workflow "App Store listing"), and `submit.mjs` sends it to review. `review/` holds recordings that Apple asked for; the website serves them at `/review/`. `friends.mjs` sends a chosen or the newest build to TestFlight testers outside the team (workflow "TestFlight for friends"). |
| `tools/prototype/` | The sentence model in Python: exports the app's weights and checks them. |
| `docs/` | How Discover works; the instructions of the nightly and works agents. |
| `supabase/migrations/` | Database history. `20261103094822_simple_journal_sync.sql` defines the journal and to-do tables; `20261220090000_atlas.sql` adds the idea atlas (`atlas_domains`, `atlas_pages`, `atlas_snippets`), and `20261225080000_atlas_agent.sql` the works agent's part in it; `20261220120000_works.sql` and the two after it add works, blocks, reactions and the agent's run log; `20261223130000_works_videos.sql` adds private storage for the agent's short films; `20261224140000_works_film_publishing.sql` lets the agent fetch a film you published; `20261223160000_discover_finds.sql` adds Discover's finds, reactions and run log; `20261225030000_commons.sql` adds the commons; `20261226090000_books.sql` adds books; `20261225100000_sealed_ai.sql` counts the use of the open model. |
| `supabase/functions/` | `cloud-login` (Nostr-proof sign-in and key linking) and `cloud-qr` (two-minute relay for sealed browser sessions), `works-video` (stores the agent's films), `commons-film` (plays films of published pieces), `commons-picture` (keeps and shows the painted pictures of published pieces), `open-model` (asks the open model through OpenRouter, has pictures painted and lines read aloud), `commons-check` (reads words before they are published), `sealed-ai` (passes locked requests to a sealed machine) and `account-delete`. |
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
- **Website:** merge to `main` with changes under `web/` or `tools/commons/` → Pages deploys `web/` and the pages of the commons. It also looks every hour for pieces that came or went.
- **Database:** add a new file in `supabase/migrations/` and apply it to the project.

## Supabase notes

- Tables: `journals`, `space_items` (to-dos), the atlas, works and Discover tables, all keyed by `(user_id, id)` with
  owner-only RLS. The `commons_*` tables are public to read, without account ids, and written only through functions. `cloud_private.nostr_links` maps Nostr keys to accounts (service role only).
- The client URL and publishable key are in `CloudSync.swift` and `web/app.js`; they are public
  by design. Never put a secret/service key in client code.
- `spaces` and `book_nodes` belong to the journal spaces and the automatic book, removed in 0.11. The
  app no longer reads or writes them, nor `journals.space_id`; `space_items.space_id` is empty for new rows.
- The `cloud-api` and `cloud-worker` functions, older `cloud_*` tables and the private audio bucket
  belong to the previous version and are unused. `cloud-login`, `cloud-qr` and the
  `cloud_phone_*` / `cloud_qr` database functions are in use.

## License

MIT or Apache-2.0, at your option.
