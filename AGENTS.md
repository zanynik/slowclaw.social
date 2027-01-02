# AGENTS.md — working on SlowClaw

SlowClaw is a daily journaling app: record → on-device transcription → on-device cleanup →
a title and the to-dos in it → text synced to a small website.
Read `README.md` first.

## Product rules

1. **Capture first.** Opening the app and recording must stay one tap. Never block saving on
   AI, network or sign-in; save first, process after.
2. **Keep it small, and quiet.** Prefer removing features to adding settings. A new screen needs a clear
   daily use. No pop-up for something that worked or that the person can see; no small grey line that explains
   a button, repeats what is on the screen or names a step of the work. Say what needs an answer, what went wrong,
   and what privacy or Apple asks for, in as few words as stay true.
3. **On-device AI, or the open model the user switched on.** Reading an entry (transcript, title, to-dos, ideas) uses
   Apple Foundation Models (`OnDeviceAI.swift`) with a rule-based fallback. Making pieces may also use an open
   model, only through `OpenModels/OpenModel.swift`, off until the user turns it on. No other
   model calls from the app, and no API keys in it. With the Feed on, the open model also links entries to ideas. It titles an entry that the phone could not (`OpenTitle.swift`), and finds the to-dos on phones without Apple Intelligence (`OpenTodos.swift`).
4. **Audio stays on the phone.** Only text rows sync. Text vectors stay on the phone too. Voice clips are cut and
   rendered on the phone, and one leaves it only when the owner shares it or taps Publish on it.
5. **Journal text never leaves for third parties.** The works agent, for Discover, sends only searches on public
   subjects, and every one is listed in Discover. Anything sent to a service other than the user's
   own Supabase rows must be shown to the user. Nothing is published to Nostr. Only a piece whose owner
   tapped Publish becomes public, in the commons (and the works agent's cards about other people's pages, `commons_finds`, which hold nothing about a reader), and only after `commons-check` passed its exact words; the journal behind it never does.
   The one exception is the open model (rule 3), after the user switched it on and was told what is sent. The Private AI switch (`OpenModel.route`, off by default) picks how:
   *hosted* goes through `open-model` and OpenRouter, only to hosts with zero data retention that do not train on it (`provider` in the
   function: never loosen it), and nothing is stored or logged on the way; *sealed* locks the text to a checked machine at Tinfoil, and nobody can read it. Never
   fall back from sealed to hosted, and never claim the second while using the first: the words in `OpenModel` follow the switch.
   A web search reaches a search company, so that request holds only general subjects, never an
   entry or an idea, and Discover lists every query. Keep `web/privacy/index.html` true.
   **Phone-only accounts** (`CloudSync.phoneOnly`, everyone who only turned on the Feed) never sync: check `syncs`, not `signedIn`, before
   anything is uploaded.
6. **Two packages.** `libsecp256k1` and `Tinfoil` (both pinned; Tinfoil brings its own) are the only dependencies; prefer Apple frameworks. The
   bundled MiniLM (`Model/`, Apache-2.0) runs on Accelerate, not a package.
7. **Prototype on real data first.** Changes to how journals are read (to-dos, idea links, Discover) are tried on
   the owner's journals (never committed) and ported only when the output reads better.

## Code map

- `ios-app/SlowClawApp/` (folders are groups only; XcodeGen picks up every file)
  - `App/` — `SlowClawApp.swift` (entry, tabs), `Models.swift`, `Store.swift` (the JSON store in
    Application Support), `SettingsView.swift`, `SyncSettings.swift` (sync, browsers and the key, one page behind Settings), `WelcomeView.swift` (first screens, invite code, Feed status), `Shortcuts.swift` ("Record a journal" App Intent),
    `DailyNote.swift` (the one local notification a day, off until turned on; fixed words only, never text of the person; call `plan()` after background work),
    `Backup.swift` (one file with everything, joined to what is there at the next start; a new data file or `UserDefaults` key that matters goes into its lists),
    `AppLock.swift` (the lock, a window above everything; recording must keep working while it is locked),
    `LegacyImport.swift` (one-time read-only import from the old `slowclaw.sqlite`).
  - `Capture/` — `RecordView.swift`, `Processor.swift` (transcribe → clean → title and to-dos),
    `OnDeviceAI.swift` (Foundation Models prompts and fallbacks), and the proven capture code:
    `AudioRecorder.swift`, `SpeechTranscriber.swift`, `TimedTranscript.swift`,
    `RecordingSilence.swift` — change with care. The words of the fast live mode are only a first version: `Processor.writeOut` hears the saved file again, and only then are quiet gaps cut. `SpokenNote.swift` is the comment panel of Feed and
    Discover (`CommentPanel`, `CardScroll`) and its mic: same recorder, but the audio is deleted and no journal entry is made.
  - `Journal/` — `JournalViews.swift`, `TodosView.swift` (one list; rows live in `space_items`, whose
    `space_id` and other kinds are leftovers of the journal spaces removed in 0.11).
  - `Atlas/` — `MiniLM.swift` (sentence embeddings on the phone), `Atlas.swift` (ideas, areas and linked entries; MiniLM shortlist, Apple
    Intelligence choice with a rule fallback; sync rows), `AtlasViews.swift`. With the Feed on, the open model links
    the entries instead and writes `thinking` (`AtlasStore.apply`); links made by hand stay. The `atlas_*` functions in the database are no longer used.
  - `Works/` — `Works.swift` (works, blocks, reactions; sync rows), `Changes.swift` (what is new in an updated piece; the same in `web/app.js`),
    `ProjectsView.swift` (Projects tab), `BookViews.swift` (covers, the idea for a book, the sheet that makes or changes one), `WorksViews.swift` (Feed tab, work reader; `ReactionBar` is the one row of buttons under every card, so keep it the same for all kinds; it needs a `BlockScroll` around it, which opens the comments), `SVGRaster.swift`
    (draws the agent's checked SVG pictures, no scripts or network), `Clips.swift` (plays the agent's
    short films, downloaded from the owner's private bucket when first played). Written by the works agent
    (`docs/works-agent.md`); the app only writes reactions. A block with stage `video`, no film and no voice clip is a clip
    idea: only in the Feed, and filmed after a `film` reaction.
    `blocks.slides` are the pictures after `svg`: `SlidesView.swift` swipes and shares them; on a voice clip the video shows them.
    A collection (any work but `card`, `post`, `video`) holds its own blocks and those gathered into it (`blocks.book_id`): use `homeID`, not `workID`, for where
    a piece is shown. A block with `gathers` is an idea for a book. Making one goes through `book_save`; one of open-model pieces (`open:book:`) stays on the phone.
    An open-model piece can also go on a book or essay series of the database: only the phone knows its place, and `commons_book_places` tells the commons.
  - `VoiceClips/` — clips in the owner's own voice. The works agent names a passage, a mood and the words at which its pictures change (`blocks.clip`);
    `ClipPlan.swift` finds the words in the timed transcript and plans the cuts, `ClipAudio.swift` mixes voice
    and music, `ClipRenderer.swift` draws the video, `ClipStage.swift` plays a clip whose video is not made yet, `VoiceClipStore.swift` makes them one at a time and shows
    them. `Music/` is made by `tools/clip-music/make.py`.
  - `OpenModels/` — what fills the Feed, the same way on every account. `OpenWriter.swift` reads each new
    entry once (ideas, then an older piece that has to change, then decide and write) and rewrites after a note; `OpenRenewal.swift` has the rules for older pieces; `OpenPiece.swift` has the
    rules, the answers and the card drawing; `OpenModel.swift` asks the model and says what the app promises; `SealedAI.swift` is the sealed route. Its blocks have ids that start with
    `open:`; they and what is said about them stay on the phone. Keep the rules in step with `docs/works-agent.md`.
    `OpenGoing.swift` is what a new entry is read against before anything is made: ideas as they stood before the entry (`OpenWriter.before`, since `updateIdeas` has already taken the entry into the thinking) and growing collections with their gaps. `Block.adds` is what a piece adds there; it stands in the Feed's top line, and nowhere else: no extra notes.
    `OpenEditor.swift` reads each finished piece once more as a strict editor, for a new entry and for a look back: it goes back to the writer once or is left out, silently. Limits on kinds (`OpenKind.limit`) are only maximums; nothing may be made to fill them.
    `OpenDraw.swift` has the picture rules and checks each drawing. `OpenStory.swift` makes picture stories, one picture after the other, and the clips "said back to you" (`OpenKind.told`); unfinished ones wait in a file of their own.
    With the hosted route an image model paints them in a look from `PictureLook.swift`; with Private AI they are drawn, and there are no told clips: never send either to the painter or the voice then.
    `MadeFiles.swift` keeps painted pictures and spoken lines as files (folder `made`); a piece only names a picture by its SHA-256 (`<image href="picture:…"/>`), which `SVGCheck`, the migration `painted_pictures` and `tools/commons/painted.mjs` allow in exactly this form.
    `OpenTitle.swift` names entries that have no title after the phone read them. `OpenTodos.swift` finds the to-dos where Apple Intelligence is missing.
    `OpenQuiet.swift` looks back at older ideas without a new entry: when, whose turn, the rules and the answer. Nobody asked for these, so failures and refusals are silent.
    `BackgroundLook` (`App/SlowClawApp.swift`) does the same work when iOS wakes the app, for about half a minute.
    `IdeaPrompt.swift` (an entry's effect on the ideas), `OpenDiscover.swift` (commons and web) serve every account. `PublishQueue.swift` publishes in the background after the tap, also pieces of the
    works agent (`commons_publish_now`) when the open model is on; its words must be in the order the database compares. It sends only what was on the screen at the tap, stops for
    a private detail, and goes on after the app was closed. `PublishSheet.swift` has the question before it, the notices when it stops, and the rules for the model.
    `OpenBook.swift` proposes books, puts new pieces into them, draws covers and tells the commons about a published one (`commons_book_mine`).
    The prompts were tried on real entries first (rule 7); try a change there again before shipping it.
  - `Discover/` — `Discover.swift` (finds, reactions, the agent's runs; sync rows),
    `DiscoverViews.swift` (cards like the Feed's), `YouTubePlayer.swift`. Chosen by `OpenDiscover`; the works agent only makes cards for the shared pool (`docs/discovery-agent.md`), and those
    in the account's own table stay out of sight. The app reports or blocks for pieces from the commons. See `docs/discover.md`.
    A reply to a card is a journal entry with `Journal.about` (`JournalContext`, column `journals.about`): the source's words. Every
    prompt that reads an entry must keep them apart from the owner's (`JournalContext.forModel`).
  - `Sync/` — `CloudSync.swift` (Supabase auth + PostgREST pull/push, dirty flags, server cursor),
    `LocalServer.swift` (Wi-Fi web server + JSON API for the local view), `QRScanner.swift`
    (browser codes), `Nostr.swift` (Keychain key, BIP-340 signing, NIP-19/NIP-98).
- `ios-app/SlowClawShare/` — the share extension ("Share → SlowClaw" for any number of recordings). It hands them
  over through a shared keychain group (`Capture/SharedInbox.swift`, which says why); `AudioImport.importShared` makes
  the entries when the app opens. In `SlowClaw.entitlements` the app's own group stays first: new keychain items go there.
- `ios-app/Tests/` — unit tests; the PR check runs them on the simulator.
- `web/` — static site, plain JS. Set text with `textContent` only (the `h()` helper does this).
  `slides.js` turns slideshows, here and in the commons. The front page is plain HTML in `index.html`, shown when nobody is
  signed in and hidden in local mode (`front.js`); sign-in is at `#/signin`. `build.mjs` adds what is new to it, and swaps "Coming soon"
  for the link once Apple lists the app. Header and footer (`site-head`, `site-foot` in `commons.css`) are the same on all public pages.
  Cloud and local mode share `app.js`; keep `LocalServer.swift`'s `/api/data` rows in the same
  shape as the Supabase tables, and `tools/web-dev/server.mjs` (sample data) in the same shape as
  `LocalServer.swift`.
- `tools/commons/` — `build.mjs` writes the public pages of the commons (pieces, collections, authors, RSS, sitemap)
  and of the finds (`finds.mjs`) from the `commons_*` tables when Pages deploys, and hourly when something changed (`pages.yml`). People
  write what it prints, so pass every value through `esc`. `check.mjs` tests it on `sample.json`.
- `tools/films/` — draws the works agent's flat clips (five styles, `docs/clip-styles.md`): `kit.js` is the stage, `render.mjs` makes
  the pictures and the mp4, `examples/` has one film per style. Voice and music come from the owner's `idea-to-video` skill.
- `supabase/functions/` — redeploy after editing (`cloud-login`, `cloud-qr`, `works-video`, `commons-film`, `commons-picture`, `commons-check`, `sealed-ai`, `open-model`, `account-delete`). `open-model` needs the secret `OPENROUTER_API_KEY` and `sealed-ai` `TINFOIL_API_KEY`; both need a row in
  `sealed_ai_access` for each person who may use it, which `sealed_ai_join` makes for anyone within the limits in `open_ai_settings`; an invite code (`sealed_ai_invites`) gives other limits. Never write a code into the repository.
- `supabase/migrations/` — never edit an applied migration; add a new one.

## Workflow

- A nightly agent turns the owner's journal ideas into small changes: see `docs/nightly-agent.md`.
  It pushes `nightly/*` branches; `nightly-release.yml` promotes them to `main` only after the
  build and unit tests pass.

- Work on a branch, open a PR. The PR runs an unsigned iOS compile check and the unit tests on
  macOS, and for website changes a browser smoke test (`node tools/web-dev/smoke.mjs`; run it
  locally too, against `node tools/web-dev/server.mjs`).
- Merging to `main` publishes: `ios-app/**` → TestFlight, `web/**` → Pages.
- Keep `CloudSync.swift` row mapping and `web/app.js` in step with the table columns.
- Never commit secrets. The Supabase URL and publishable key are public; service keys are not.
- Use neutral placeholders in examples and tests (`user_a`, `example.com`).
