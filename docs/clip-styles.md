# Clip styles

Short clips should not all look alike. This file says which kinds there are, when each one fits, and how to make them.
The works agent follows it for every clip (`docs/works-agent.md`, Videos).

## Pick what suits it

Start from what the piece *does* to someone, then take the style that does the same. Not from what is easiest.

| Style | What it is | Take it when the piece | Made with |
|---|---|---|---|
| `drawn` | A pen drawing that grows while it is explained | explains how or why something works | `tools/films` |
| `words` | Only words, as big as they go, in strong colours | is one sharp claim or line that stands without a picture | `tools/films` |
| `cutout` | A small story in cut paper, with depth | is a fable, a memory, a mood, a place | `tools/films` |
| `cards` | A stack of cards with one moving picture each | is a list, a comparison, steps, a number | `tools/films` |
| `chat` | Two people texting | is a disagreement, a doubt, a joke, a question and its answer | `tools/films` |
| clay 3D | Figures acting in a room, with voices | is a scene: people who do something to each other | the `idea-to-video` skill |

- **Vary.** Not the style of either of the last two clips, unless the piece leaves no other choice. Within a style, change
  colours, voice, music, pace and layout. The examples show what a style can do. They are not templates to fill in.
- **Something new is welcome.** `tools/films` draws anything that can be drawn as shapes and text: a map, a timeline, a
  chart that turns, a letter being written, a game screen, a news ticker. If none of the five fits, start from the look
  that is nearest and make your own.
- **It is worth sharing** when a stranger learns something, sees something differently, laughs or feels caught. If the
  best you can say is "it is a nice thought", do not make it.

## Script

- 10 to 45 seconds, 25 to 110 spoken words. `words` and `chat` are the shortest. Stop when it is said.
- The first two seconds decide. Start in the middle: with the claim, the odd fact, the first message. No greeting, no
  title page, no "in this video".
- One idea. Spoken English, short lines. End on the turn, not on a summary and not on a call to follow.
- Never invent facts, numbers or quotes. An explainer says only what is well established, and what the owner said stays an
  opinion ("I think", or shown as a question). Check facts of an explainer with a web search on the public subject.
- No real people, brands or known characters.

## Making one with tools/films

Load the `idea-to-video` skill for its voice and music and run its `scripts/setup.sh` once. `K` is the skill's `scripts`
folder, `P` a new folder under `/tmp`.

1. Read the example of the style in `tools/films/examples/<style>/`, and the comments in `tools/films/kit.js`.
2. Write `P/film.json`: `title`, `look` (one of the five), `voice`, `speed`, `lang`, `tail`, `music` (`mood`, `seed`, `bpm`), `"shots": {"A": {}}`,
   `lines` (all with `"shot": "A"`; each may have its own `voice`, `cap` and `pause`) and `sfx`, all as the skill describes. `style` changes the look:
   `bg`, `ink`, `accent`, `soft`, `font` (Patrick Hand, Anton, Bricolage, Bricolage Regular, Fraunces, Fraunces Italic), `caption` (`plain`, `words`, `none`), `captionY`, `captionSize`,
   `captionInk`, `captionBg`, `grain`.
3. `python3 K/voice.py P`, then `python3 K/music.py P`.
4. Write `P/film.js`: `build(k)` returns the SVG (1080 by 1920), `frame(t, k)` places everything for second `t`. Tie
   every move to speech with `k.L(i)` and `k.E(i)` (line `i` starts, ends), so the timing survives a changed script.
   `frame` must set each movable thing every time, because frames are rendered in any order.
5. `node tools/films/render.mjs P --stills`, and look at `P/build/stills.jpg`. Fix and repeat until it is right:
   nothing cut off, no caption over a face or over something busy, text easy to read, nothing left over from another
   moment, something moving in every line. Keep words and faces out of the lowest 15%, where other apps put their buttons.
6. `node tools/films/render.mjs P` writes the mp4 in one to three minutes.

You cannot hear it. Never say that it sounds good.
