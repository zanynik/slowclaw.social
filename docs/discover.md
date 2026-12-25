# Discover (v4)

Discover brings in what the reader's own thinking cannot produce. Every item is a **find** with one
job: **Fill a gap** in an idea, take it **further**, or give a good reason to **think again**. The
scheduled works agent chooses articles, news and videos from the idea atlas and ranks them again as it
goes, the most important on top (`docs/discovery-agent.md`); the app and the website
show them with what they say, why they matter to a named idea, and a question to journal about.

The agent looks in two places: the commons, where other people publish from SlowClaw, and the web.

```
journal ──► atlas ──► what is known, assumed, asked, missing ──► search ──► read ──► finds ──► Discover
   ▲                                                                                              │
   └────────── a question to journal about; keep / not for me / a note / time spent ◄─────────────┘
```

**What is sent out.** Search queries on public subjects, never journal text, and every query is listed
at the bottom of Discover. Opening a find opens its own page.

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
