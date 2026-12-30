# Discover (v4)

Discover brings in what the reader's own thinking cannot produce. Every item is a **find** with one
job: **Fill a gap** in an idea, take it **further**, or give a good reason to **think again**. The
open model on the iPhone chooses them for the reader's ideas (`OpenDiscover`), from three places: what people published in the commons, a shared
pool of cards about pages on the web that the scheduled works agent makes for everybody (`docs/discovery-agent.md`), and web searches of its own: once a day for all ideas, and soon after
a new entry for exactly what was said (at most twice a day, one subject).
The app shows them with what they say, why they matter to a named idea, and a question to journal about.

A find is a card like those in the Feed: the idea it is for, a picture, a hook, three lines and "more", and the same row of buttons.

- **Picture:** drawn by the agent on cards from the pool. A long read has its main points as slides. A YouTube video shows its still and plays inside the
  card, from the second where the useful part begins (`starts_at`). A find without a picture shows its hook as one.
- **Reply** records a journal entry. It is an entry like any other and moves the ideas. The card it answers is kept beside the words, in
  `journals.about`: title, link, source, summary and question. Whoever reads the entry for the ideas or the Feed is told that these are
  not the owner's words.
- **The end:** first the finds that were not on the screen yet, then "You're caught up" and a button to journal. Earlier cards are
  one tap away. What was seen is remembered on each device only.
- Accounts that stay on the phone get the same cards. Those from `commons_finds`, and pieces from the commons, come with their pictures and slides. For the rest the open model draws one picture from the card's public words.
- **Disliked** cards are listed under History on the iPhone and at the end of Discover on the website, with the reason, and can be brought back.

**Finds for everyone.** A card is made once. Its public half (what the page says, the picture, the slides, the source) goes into
`commons_finds` and is shown on [slowclaw.social/commons/finds](https://slowclaw.social/commons/finds/), under nobody's name. Why it
matters and the question are made for one reader and stay in that reader's Discover.

```
journal ──► atlas ──► what is known, assumed, asked, missing ──► search ──► read ──► finds ──► Discover
   ▲                                                                                              │
   └────────── a reply as a journal entry; like / dislike / a comment / time spent ◄──────────────┘
```

**What is sent out.** Search queries on public subjects, never journal text, and every query is listed
at the bottom of Discover. Opening a find opens its own page. A video's
still comes from YouTube when its card is shown, and its player loads after a tap; the local view shows neither, because nothing goes online there.

## Why v3 was replaced

v3 had News, Videos and Reads, all matched on the phone by similarity (MiniLM) to the chapters of the
book: Google News searches built from repeated phrases, a list of YouTube channels, and essays from a
list of Nostr writers. It was private and cheap, but similarity can only return *more of the same*:

- It could not tell what a reader already knows, so close matches were often things they knew best.
- A counter-argument, or the same idea in another field, uses other words and scored low by design.
- Its reach was one news feed and two fixed lists.
- It could not say why something was shown beyond the name of a chapter.

v4 was first tried by hand on the owner's real atlas: queries phrased in the vocabulary of the field,
each page read before it was kept. That gave six finds from six searches, each tied to one assumption
or open question, before anything was built.

Reading history from v3 is still listed under History in the app.
