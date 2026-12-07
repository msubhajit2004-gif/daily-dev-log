# Architecture Study Note: `js/gita_knowledge.js`

- **Source file**: `js/gita_knowledge.js` (`213` lines)
- **Date documented**: `2026-12-08`

## Purpose & Responsibilities
`js/gita_knowledge.js` is GitaSaarthi's offline, deterministic Bhagavad Gita Q&A and verse-lookup module. It runs in both the browser (`window.GitaKnowledge`, loaded in `index.html` line 426 after `js/understand.js` and before `js/dialogue.js`) and Node.js (`module.exports`).

Its core responsibilities are:
1. **Reference parsing & curated verse lookup**: Parses chapter/verse references across common formats and resolves them strictly against the caller-supplied wisdom library (`{ archetypes, dailyShlokas }` from `curated_wisdom.js`), falling back to the nearest verse in the same chapter rather than inventing references.
2. **Factual glossary answering**: Provides 19 concise, plain-prose explanations of Gita concepts and figures (`karma`, `dharma`, `atman`, `krishna`, `gita`, etc.) without quoting scripture inline, attaching a verse object only when the configured reference exists in the supplied library.
3. **Follow-up & topic routing**: Explains or reassures on `session.lastVerse` (when the user asks what a verse means or expresses doubt), maps `"what does the Gita/Krishna say about <topic>"` queries to matching archetypes via `Understand`, and serves an unseen verse on explicit verse requests.

Downstream consumer verified in `js/`:
- `js/dialogue.js` (lines 55, 302–309): Requires `./gita_knowledge.js` (or reads `root.GitaKnowledge`) as `G`, and calls `G.answer(text, lib, s)` inside `routeConversation()` when `Understand.intent()` classifies a message as `"verse_question"` or `"gita_question"`.

## Key Exported Functions & Constants

Exported via `api` (lines 210–212) as `module.exports` in CommonJS or `root.GitaKnowledge` in browsers:

- **`answer(text, lib, session)`** (lines 179–208): Main Q&A entry point. Normalizes `text`, defaults `lib` to `{ archetypes: [], dailyShlokas: [] }` and `session` to `{}`, and returns `{ message, verse }` (where `verse` is formatted by `publicVerse(e)` at line 37 as `{ reference, sanskrit, translation }` or `null`) or `null` if nothing matches so `Dialogue` can fall back.
- **`findVerse(refText, lib)`** (lines 72–77): Parses `refText` with `parseRef()`, requires a verse number (`ref.v != null`), and calls `lookup(ref, lib)`. Unlike `publicVerse()` in `answer()`, returns `{ reference, sanskrit, translation, insight }` on a hit, or `null` on a miss or chapter-only reference.
- **`parseRef(text)`** (lines 40–51): Lowercases `text` and extracts `{ ch, v, v2 }` (single verse or range), `{ ch }` (chapter-only), or `null`. Matches four patterns in order:
  1. `chapter <ch> <verse|shloka|sloka|v> <v>[-–<v2>]` or `\b(?:ch|adhyay|adhyaya)\.?\s*<ch>\W+(?:v|verse)\.?\s*<v>[-–<v2>]`
  2. `(?:verse|shloka|sloka) <v> (?:of|in|from) chapter <ch>` (sets `v2 = v`)
  3. Numeric `<ch>.<v>[-–<v2>]` or `<ch>:<v>[-–<v2>]` bounded against decimal digits (`(?:^|[^\d.]) ... (?!\d)`)
  4. Chapter-only `chapter <ch>\b` (`{ ch }`)
- **`GLOSSARY`** (lines 82–121): Array of 19 entry objects (`{ id, ask, re, verse, text, generic? }`):
  - 17 specific entries (`karma`, `dharma`, `atman`, `yoga`, `bhakti`, `jnana`, `moksha`, `maya`, `gunas`, `arjuna`, `kurukshetra`, `mahabharata`, `detachment`, `surrender`, `equanimity`, `ego`, `desire`), 13 with a target `verse` string and 4 (`moksha`, `maya`, `kurukshetra`, `mahabharata`) with `verse: null`.
  - 2 generic entries (`krishna`, `gita`) flagged with `generic: true` and `verse: null`.

## State, Data Flow & Edge Cases

- **Library verse indexing & lookup (`rangesOf`, `entries`, `lookup`, `nearest`, lines 16–71)**:
  - `rangesOf(ref)` converts `"Chapter X, Verse Y[-Z]"` or all `\d+\.\d+(?:[-–]\d+)?` tokens into `[{ ch, a, b }]`.
  - `entries(lib)` builds a fresh list per call from `lib.archetypes` (`a.phase2.shloka`, `owner: a.id`) and `lib.dailyShlokas` (`d.chapterVerse`, formatting `"Bhagavad Gita " + ...` joined with `" & "` and mapping `d.meditation` to `insight`, `owner: null`).
  - `lookup(ref, lib)` filters entries containing a range where `r.ch === ref.ch && ref.v >= r.a && ref.v <= r.b`, ranking candidates by `(exact ? 2 : 0) + (e.ranges.length === 1 ? 1 : 0)` (ties keep input order) so exact single-verse entries beat multi-verse or broader ranges.
  - `nearest(ref, lib)` scans `entries(lib)` for the same `ref.ch` and picks the entry with minimum verse-number distance to `ref.v`, or `null` if the library holds no verse in that chapter.
- **Resolution precedence in `answer(text, lib, session)`**:
  1. **Normalization**: `norm(text)` (line 124) lowercases, strips straight/curly apostrophes, collapses non-`[a-z0-9.:\-–]` runs to spaces, and trims. Empty normalized input returns `null`.
  2. **Explicit verse/chapter reference (`parseRef(text)` → `explainRef(ref, lib)`, lines 132–145)**: Note that `parseRef` receives raw `text` rather than `t`. Chapters outside `1..18` return an 18-chapter bounds message with `verse: null`. Chapter-only references (`ref.v == null`) return the first matching entry in that chapter (noting the app keeps a selection, not whole chapters) or a missing-chapter message. Verse references return the `lookup` hit with `e.insight`, or `nearest(ref, lib)` without echoing the missing verse reference, or a plain library-miss message.
  3. **Specific glossary match (`!e.generic`, lines 188–189)**: Tests `e.re` against `t`. `glossaryAnswer(entry, lib)` (lines 158–166) attaches a `verse` only if `entry.verse` resolves in `lib` via `parseRef` + `lookup`; with an empty library, `verse` is `null`. (Line 161 contains a no-op `entry.verse.replace("-", "-")`.)
  4. **Last-verse follow-up or doubt (`s.lastVerse && (VERSE_REF_Q || DOUBT_Q)`, lines 125–126, 147–156, 191)**: `explainLast(s, text)` increments `s.explained = (s.explained || 0) + 1` and selects one of three phrasings based on `DOUBT_Q.test(t) && !VERSE_REF_Q.test(t)`, `n > 1`, or first explanation (`n === 1`), returning `s.lastVerse` through `publicVerse()`.
  5. **Topic lookup (`SAY_ABOUT`, lines 127, 168–177, 193–197)**: Captures the topic in `about[5]` for phrases like `"what does the gita say about <topic>"`. Lazily loads `Understand` via `U()` (`require("./understand.js")` in Node, `root.Understand` in browser), runs `u.rank(topic, u.buildIndex(lib.archetypes))[0]`, and if `score >= u.MIN_SCORE`, returns that archetype's `phase2.shloka` and `insight`. Note that `u.buildIndex(lib.archetypes)` is recomputed on each `feelingTopic` hit rather than cached.
  6. **Explicit verse request (`GIVE_VERSE`, lines 128, 198–205)**: Picks the first entry in `entries(lib)` whose ranges do not match any `r.ch + "." + r.a` in `s.shownParts || []`. If `s.shownParts` is an array, it pushes `r.ch + "." + r.a` for each range of the picked entry (caveat: for range entries like `6.16-17`, only `r.ch + "." + r.a` is recorded here, whereas `Dialogue.verseParts` records `"6.16-17"`).
  7. **Generic glossary fallback (`e.generic`, lines 206–207)**: Deferred until after `SAY_ABOUT` and `GIVE_VERSE` so queries containing `"Krishna"` or `"Gita"` (e.g., `"what does the gita say about anger"`) resolve to topic/verse answers before hitting the generic `"who is krishna"` / `"what is the bhagavad gita"` entries.
- **Session mutation caveat**: `answer()` mutates `session.explained` (line 149) and `session.shownParts` (line 202) when a `session` object with those fields is passed; if `session` is omitted, mutations land on the ephemeral `{}` object.

## Related Tests
Verified via `node --test tests/gita_knowledge.test.js` (`11 pass, 0 fail`):
- **`tests/gita_knowledge.test.js`** (`151` lines):
  - `findVerse()` parsing across `"2.47"`, `"chapter 2 verse 47"`, `"BG 2.47"`, `"Bhagavad Gita 2.47"`, `"Chapter 2, Verse 47"`, `"gita 2:47"`, in-range hits (`"9.31"`), and `null` on missing/invalid inputs (`"2.46"`, `"nonsense"`).
  - Glossary answers for `karma`, `dharma`, `atman`, `yoga`, `bhakti`, `detachment`, `surrender` citing expected library verses in `<= 3` sentences, and verse-less answers for `who is Krishna` and `what is the Bhagavad Gita` (including `"how many chapters are in the gita"`).
  - Explicit reference lookup (`"explain chapter 2 verse 47"`), missing-verse nearest fallback (`"explain chapter 3 verse 21"` without echoing `"3.21"`), and out-of-range chapter handling (`"chapter 40 verse 1"`).
  - Session integration via `Dialogue.createSession()` / `Dialogue.nextTurn()`: explaining `lastVerse` using the library's `insight`, holding the verse across follow-up doubts (`"but what if I still fail?"`), feeling-topic lookup (`"what does the gita say about anger"` → `2.62`), `null` return on unknown/empty inputs, and property checks across all `GLOSSARY` entries (sentence count `<= 3`, no `"Pranama"`, no hidden numeric citations in prose, no unverified verse references, and `verse: null` when `lib` is empty).
