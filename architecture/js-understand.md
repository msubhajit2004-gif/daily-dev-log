# Architecture Study Note: `js/understand.js`

- **Source file**: `js/understand.js` (`365` lines)
- **Date documented**: `2026-12-03`

## Purpose & Responsibilities
`js/understand.js` is GitaSaarthi's offline, deterministic natural-language understanding (NLU) layer. It runs identically in the browser (`window.Understand`) and Node.js (`module.exports`) with zero network calls or external dependencies.

Its core responsibilities are:
1. **Text normalization, stemming & typo tolerance**: Normalizes English and Hinglish user input, removes conversational stop words, applies a lightweight rule-based stemmer, drops directly negated feeling words, and performs bounded edit-distance typo correction against the known vocabulary.
2. **Feeling / archetype ranking (`rank`)**: Combines TF-IDF cosine similarity over `WISDOM_ARCHETYPES` with a hand-curated English/Hinglish synonym table (`SYNONYMS`) and relational regex patterns (`PATTERNS`) to rank all curated wisdom archetypes in `[0, 1]`.
3. **Crisis detection (`isCrisis`)**: Screens raw input for explicit self-harm/suicidal ideation, passive ideation, and Hindi/Hinglish crisis expressions before any conversational routing runs.
4. **Message intent routing (`intent`)**: Classifies a user turn into one of 12 intent types (`crisis`, `aside`, `verse_question`, `greeting`, `gratitude`, `affirm`, `deny`, `filler`, `good_news`, `gita_question`, `offtopic`, `feeling`, `unclear`) using deterministic precedence rules.

Downstream consumers verified in `js/`:
- `js/dialogue.js`: Calls `U.isCrisis`, `U.buildIndex`, `U.rank`, `U.MIN_SCORE`, and `U.intent` (caching built indices in a `WeakMap` per `archetypes` array).
- `js/gita_knowledge.js`: Calls `U.buildIndex`, `U.rank`, and `U.MIN_SCORE` to map a topic query to the closest archetype when applicable.

## Key Exported Symbols & Constants

Exported via `api` (lines 362–364) as `module.exports` in CommonJS or `window.Understand` in browsers:

- **`MIN_SCORE`** (line 11): `0.12` — minimum `rank()` score required for a message to be treated as expressing a feeling (`feels = top.score >= MIN_SCORE`).
- **`SYNONYMS`** (lines 61–142): Object mapping lowercase English and Hinglish words/phrases (e.g., `"fight"`, `"cant sleep"`, `"dukh"`, `"pareshan"`, `"dil toot"`, `"thak gaya"`, `"galti"`) to ordered arrays of archetype IDs, where earlier IDs receive higher weight via `WEIGHTS = [0.5, 0.32, 0.2]` (line 159).
- **`normalize(text)`** (lines 21–23): Lowercases `text`, strips straight and curly apostrophes (`'` / `’`), collapses non-alphanumeric sequences to single spaces, and trims.
- **`stem(w)`** (lines 24–35): Pure rule-based stemmer; preserves tokens `<= 3` chars, converts trailing `ies` (`length > 4`) to `y`, strips at most one suffix from `["ness", "ful", "ing", "ed", "ly", "es", "s"]` (requiring remaining length `>= 3` and guarding `ss`/`us`/`is`/`ous` for `-s`), collapses trailing doubled consonants (except `ll`, `ss`, `ff`), and strips trailing `e` if `length > 3`.
- **`tokens(text)`** (lines 37–39): Splits `normalize(text)` on spaces, filters out empty strings, `STOP` words (lines 14–18), and bare numbers (`/^\d+$/`), and applies `stem()`.
- **`buildIndex(archetypes)`** (lines 171–199): Builds a weighted TF-IDF index over `archetypes`:
  - Term weights per archetype: `keywords` (`4`), `title` (`3`), `phase1` fields (`acknowledgment`, `question1`, `question2`, `quickPills`) (`1`), and `phase2` fields (`synthesis`, `vedicDiagnosis.meaning`, `shloka.translation`, `shloka.insight`) (`1`).
  - IDF formula: `Math.log(1 + N / df)`.
  - Document vector weights: `(1 + Math.log(n)) * idf`, L2-normalized (`norm || 1`).
  - Returns `{ vectors, idf, vocab, strong, ids }`, where `vocab` merges `idf` keys and stemmed `SYNONYMS` words, and `strong` marks terms coming from `keywords`, `title`, or `SYNONYMS`.
- **`rank(text, index)`** (lines 225–250): Scores every archetype in `index.vectors` against `text`, returning `[{ id, score }, ...]` sorted descending with scores rounded to 3 decimal places and clamped to `<= 1`.
- **`isCrisis(text)`** (lines 269–272): Lowercases `text`, removes apostrophes, and checks against `CRISIS` (lines 253–268) covering active self-harm, passive ideation (e.g., `"what is the point of living"`), and Hinglish phrases (`"mar jana"`, `"jeene ka mann nahi"`, `"khud ko khatam"`, `"apni jaan"`).
- **`intent(text, session, index)`** (lines 316–350): Classifies `text` given optional `session` (`{ lastVerse, phase }`) and optional `index` (falling back to lazy `defaultIndex()` at lines 353–360). Returns `{ type, detail }`.

## State, Data Flow & Edge Cases

- **Module state**: All exported functions are pure except `defaultIndex()` (lines 352–360), which lazily memoizes `cachedIndex` from `require("./curated_wisdom.js").WISDOM_ARCHETYPES` (Node) or `root.WISDOM_ARCHETYPES` (browser) when `intent()` is called without an explicit `index`. `synKeys` (line 164) is precomputed once at module load from `SYNONYMS`.
- **Scoring pipeline in `rank()`**:
  1. `dropNegated()` (lines 217–223) scans `normalize(text).split(" ")` and drops any `FEELING_WORDS` entry (27 words, lines 160–162) immediately preceded by a token in `NEG` (lines 19, e.g., `"not"`, `"never"`, `"nahi"`, `"mat"`). Thus `"I am not sad"` drops `"sad"` while `"I have no friends"` keeps `"friends"`.
  2. `correct()` (lines 202–214) checks unknown tokens of `length >= 5` against `index.vocab` entries (`length >= 4`) sharing the same first character via bounded Levenshtein `editDistance()` (lines 42–56; `max = 1` for length 5–7, `max = 2` for length `>= 8`).
  3. Query terms not in `index.strong` (prose-only words) receive half weight (`0.5`), and if neither `qt` hits a `strong` term nor `boost` is non-empty, cosine similarity is halved (`hasStrong ? 1 : 0.5`).
  4. `SYNONYMS` matching operates on `" " + clean.split(" ").map(stem).join(" ") + " "` (keeping stop words and negations so multi-word phrases like `"cant sleep"` or `"no one"` still match), while `PATTERNS` (lines 145–158) match unstemmed `clean`. Total boost is capped at `0.85`, and `score = Math.min(1, cos * 1.6 + Math.min(0.85, boost[d.id] || 0))`.
- **Intent precedence & edge cases in `intent()`**:
  - **Crisis & asides first**: Empty normalized text returns `unclear`; `isCrisis(raw)` overrides everything (including jokes/questions); `ASIDE_HINT` (account/theme/password/export/volume commands) precedes greetings and feelings.
  - **Session-aware `verse_question`**: Requires `session.lastVerse` to be truthy; matches `VERSE_Q`, or `DOUBT` when `(session.phase || 0) >= 2`.
  - **Greeting + how-are-you**: `GREET` returns `detail.sub` (`"morning"`, `"afternoon"`, `"evening"`, `"night"`, or `"hello"`); otherwise `rest` strips leading greeting prefixes before testing `HOWARE` (`detail.sub: "howareyou"`).
  - **Length & negation guards**: `GRATITUDE` requires `words <= 8 && !BUT`; `GOOD_NEWS` requires `!BUT && !NOT && words <= 14`.
  - **Question disambiguation**: `gita_question` triggers on `GITA_REF` or (`GITA_TERM_RE && GITA_CUE`), *except* when `PERSONAL` matches (e.g., `"why am I..."`, `"what should I..."`) or `FEEL_OPENER` matches without a leading wh/explain/tell/define cue—preserving personal distress questions as `feeling`.
  - **Off-topic override threshold**: `OFFTOPIC` wins when `!feels || top.score < 0.3` (so weak incidental word overlaps do not hijack clearly off-topic queries like weather, math, cricket, or coding), and `GENERAL_Q` falls back to `offtopic` when `!feels && !PERSONAL && !GITA_TERM_RE`.
- **Typo-correction constraint**: `correct()` requires an exact first-letter match (`w[0] === t[0]`), so typos in the initial character are not corrected.

## Related Tests
Verified in `tests/understand.test.js` (68 lines) and `tests/intent.test.js` (189 lines); running `node --test tests/understand.test.js tests/intent.test.js` passes all 22 tests (`22 pass, 0 fail`):

- **`tests/understand.test.js`**:
  - `rank()` returns every archetype once, sorted descending, with scores in `[0, 1]`, `MIN_SCORE` in `(0, 1)`, and `SYNONYMS` exported.
  - Paraphrases, Hindi/Hinglish phrases (`"bahut tension hai"`, `"pareshan hoon yaar"`, `"mera dil toot gaya"`, `"main thak gaya hoon"`), and typos (`"anxius"`, `"nervus"`, `"depresed"`) rank to the expected archetypes.
  - Unrelated queries, empty strings, and negated feelings (`"I am not sad at all"`) stay below `MIN_SCORE`, while `"I have no friends at all"` still maps to `"loneliness"`.
  - `dialogue.js`'s `matchArchetype()` delegates to `Understand` when loaded.
- **`tests/intent.test.js`**:
  - Covers every `intent()` type (`crisis`, `aside`, `greeting`, `gratitude`, `affirm`, `deny`, `filler`, `good_news`, `gita_question`, `verse_question`, `offtopic`, `feeling`, `unclear`).
  - Verifies personal distress questions stay `feeling`, passive ideation inside questions routes to `crisis` without false positives on `"what is the point of this exam"` or `"end my day with a walk"`, negated/hedged good news does not route to `good_news`, and `nextTurn` routing with `Understand` is deterministic across turns.
