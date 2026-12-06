# Architecture Study Note: `js/dialogue.js`

- **Source file**: `js/dialogue.js` (`420` lines)
- **Date documented**: `2026-12-06`

## Purpose & Responsibilities
`js/dialogue.js` is GitaSaarthi's offline, DOM-free conversation state machine and turn router. It runs in both the browser (`window.Dialogue`, loaded before `js/app.js`) and Node.js (`module.exports`) using a caller-supplied wisdom library (`{ archetypes, dailyShlokas }`).

Its core responsibilities are:
1. **Crisis pre-screening**: Evaluates every text turn for self-harm or suicidal language before any aside, intent, or archetype routing runs.
2. **Aside interception**: Answers app/account/UI questions (renaming, name lookup, sign out, account deletion, password change, data export, theme toggle, audio volume, bare greetings/thanks, and app help) in one line with no verse and without mutating session state—unless paired with a feeling opener and a matched feeling archetype.
3. **Pedagogical phase orchestration**: Drives sessions through `phase 0` (start/closed) → `phase 1` (acknowledgment, two reflective questions, quick pills) → `phase 2` (user-answer echo, synthesis, shloka, and CBT practice) → `phase 3` follow-ups (unseen verses ranked by relevance + rotating CBT steps) → `close` (resets `phase` to `0` and offers `"breathe"` / `"journal"`).
4. **Conversational intent routing & disambiguation**: Delegates NLU classification to `Understand` (`./understand.js`) and Gita/verse Q&A to `GitaKnowledge` (`./gita_knowledge.js`) when loaded, while retaining built-in fallbacks (`scoreArchetype`, `CRISIS` regexes, `explainLastVerse`, and direct-match turn routing) when optional modules are absent.
5. **Non-repetition**: Tracks `shownLines`, `shownParts`, and `offered` per session so opening lines, small-talk responses, clarification options, and verses are not repeated.

Downstream consumer verified in `js/`:
- `js/app.js` (lines 18, 206, 1370): Initializes/resets `state.session` with `window.Dialogue.createSession()` and routes every turn through `window.Dialogue.nextTurn(state.session, input, wisdomLib)`.

## Key Exported Functions & Constants

Exported via `api` (lines 417–419) as `module.exports` in CommonJS or `window.Dialogue` in browsers:

- **`createSession()`** (lines 101–103): Returns a fresh mutable session state object:
  `{ phase: 0, archetypeId: null, shownParts: [], shownLines: [], offered: [], followups: 0, clarifies: 0, stepIdx: 0, lastAnswer: "", lastVerse: null, talk: 0 }`.
- **`nextTurn(s, input, lib)`** (lines 364–396): Main entry point accepting `input` (`{ text } | { reaction: "calm"|"ask" } | { archetypeId }`) and `lib` (`{ archetypes, dailyShlokas }`). Returns `{ kind, payload }` (plus optional `action` on asides, or `switched: true` when switching archetypes after `phase >= 2`). Possible `kind` values: `"crisis"`, `"aside"`, `"phase1"`, `"phase2"`, `"followup"`, `"clarify"`, `"smalltalk"`, `"redirect"`, `"answer"`, `"close"`.
- **`detectCrisis(text)`** (lines 37–40): Lowercases `text`, strips straight/curly apostrophes, tests against 13 `CRISIS` regexes (lines 31–36), and ORs with `U.isCrisis(text)` when `Understand` is loaded.
- **`detectAside(text, lib)`** (lines 351–361): Normalizes and trims trailing punctuation/whitespace, matches against 10 `ASIDES` rules (lines 328–350), suppresses the aside if `matchArchetype(t, lib.archetypes).archetype` hits *and* `FEELING_OPENER` (`/\b(i feel|i am|im|i have|ive|i keep|i cant|feeling)\b/`) matches, and returns `{ kind: "aside", payload: { message }, action? }` (where `action` may be `"open-settings"` or `"say-name"`) or `null`.
- **`matchArchetype(text, archetypes)`** (lines 62–74): Returns `{ archetype, score, ranked }`. Uses `U.rank(text, indexFor(archetypes))` with threshold `U.MIN_SCORE` when `Understand` is loaded; otherwise falls back to `scoreArchetype()` (lines 44–51) using `contentStems()` (`STOP` words at lines 12–14, `stem()` at lines 17–22), adding `kw.length` for each keyword whose content stems all appear in the message (`score > 0`).
- **`verseParts(ref)`** (lines 78–83) & **`verseKey(ref)`** (line 84): Extracts normalized chapter/verse tokens from `"Chapter X, Verse Y"` or `\d+\.[\d\-–]+` strings (replacing en-dash `–` with `-`) and joins them with `"&"` (e.g., `"Bhagavad Gita 6.26 & 6.19"` → `["6.26", "6.19"]` / `"6.26&6.19"`).

## State, Data Flow & Edge Cases

- **Turn precedence in `nextTurn()`**:
  1. **Crisis first**: If `input.text` triggers `detectCrisis(text)`, immediately returns `{ kind: "crisis", payload: { text } }` regardless of `s.phase`.
  2. **Asides second**: If `input.text` is present without `archetypeId` or `reaction`, `detectAside(text, lib)` runs and returns early without mutating `s` (`phase`, `shownLines`, etc. stay intact). The `"say-name"` aside returns `"{name}"` in `payload.message` for the UI layer to interpolate from the user's account.
  3. **Explicit selection / reactions**: `input.archetypeId` starts phase 1 for that archetype; `input.reaction === "calm"` calls `close(s)` (`s.phase = 0`, `offers: ["breathe", "journal"]`); `input.reaction === "ask"` calls `followup(s, current, "", lib, s.lastAnswer)` if `current` is set (passing `""` as `echoText` so the previous answer is not re-quoted, while using `s.lastAnswer` to rank the next verse) or `talk(s, "unclear")` if not.
  4. **Text routing**: Calls `routeText(s, text, lib, current)` when `U && U.intent` is available; otherwise uses the legacy exact-match branch (lines 385–395).
- **`Understand`-backed routing (`routeText()` + `routeConversation()`, lines 296–315, 398–415)**:
  - `routeConversation()` handles `greeting` (time-of-day `PREFIX` + `BANK.hello` or `BANK.howareyou`), `gratitude`, `good_news`, `offtopic` (`kind: "redirect"`), `verse_question` (`G.answer` with `explainLastVerse(s)` fallback), `gita_question` (`G.answer` if present, otherwise `null` so feeling routing can still evaluate it), and `affirm`/`deny`/`filler` (returns `null` during `s.phase === 1` so short replies advance to `phase2`, and uses `_on` banks when `s.phase >= 2`).
  - During `s.phase === 1`, `affirm`/`deny`/`filler` replies pass `""` as the answer to `phase2()`, yielding the fallback intro `"You have looked at <title> honestly."`.
  - During `s.phase >= 2`, only `feeling` or `gita_question` with a matched archetype advances: switching to a different archetype returns `startPhase1()` with `t.switched = true`; staying on the same archetype calls `followup()`. Non-feeling/unmatched inputs return `talk(s, "unclear")` without consuming a verse.
  - At `s.phase === 0`, a matched feeling checks `ambiguous(m)` (lines 206–209: `a.score >= U.MIN_SCORE && b.score >= 0.95 * a.score`). Close ties trigger `clarify()` (top 3 archetypes, preferring IDs not yet in `s.offered`); clear winners trigger `startPhase1()`.
- **Follow-up verse selection (`followup()`, lines 165–192)**:
  - `versePool(lib)` (lines 86–98) combines every archetype's `phase2.shloka` (`owner: a.id`) with `lib.dailyShlokas` (`owner: null`).
  - Filters out any verse where any element of `verseParts(v.reference)` is in `s.shownParts`.
  - Ranks candidates by `+50` if `v.owner === a.id` plus `+3` per stemmed content word overlap between `v.translation + " " + v.insight` and `rankText` + `a.keywords` + `a.title`, tie-breaking by pool index.
  - Cycles `a.phase2.cbtPractice.steps` via `s.stepIdx++`. When all pool verses are exhausted, returns `verse: null` with a closing breath/journal prompt.
- **Caching & fallback caveats**:
  - `indexCache` (`WeakMap`, lines 56–61) caches `U.buildIndex(archetypes)` by `archetypes` array reference; mutating `archetypes` in place without replacing the array reference would retain stale index vectors.
  - `explainLastVerse(s)` (lines 289–293) reads `s.lastVerse` directly, assuming `verse_question` only fires when `s.lastVerse` is set (enforced by `Understand.intent`).
  - `say()` (lines 275–284) rotates through `BANK[key]` via `s.talk++` skipping `s.shownLines`; once every entry in a bank has been used with a given prefix, `line.trim()` strips the trailing space fallback and cycles deterministically. `FOLLOW_INTROS` disambiguates repeats by appending `(${n + 1})`, and `phase1Payload` falls back to `` `${a.title}: we begin again.` `` after `RETURN_LINES` are exhausted.

## Related Tests
Verified via `node --test`:
- **`tests/dialogue.test.js`** (`203` lines; `node --test tests/dialogue.test.js` → `20 pass, 0 fail`):
  - Multi-turn `phase1` → `phase2` → `followup` progression with non-repeating verses (`verseKey`), `reaction: "calm"` closing, `reaction: "ask"` not re-quoting `lastAnswer`, and switching archetypes after `phase 2` (`switched: true`).
  - Non-repeating opening lines across a 10-turn conversation, crisis detection at every phase (with safe negative `"I want to end my day with a walk"`), stem/negation matching (`"comparing myself to my friends"` vs `"I have no friends at all"`), and comprehensive `aside` behavior (rename/delete/password/export/dark mode/volume/greetings/help/`say-name`, session immutability mid-conversation, and crisis/feeling overrides).
- **`tests/intent.test.js`** (`189` lines; `node --test tests/intent.test.js` → `15 pass, 0 fail`):
  - End-to-end `U.intent` + `D.nextTurn` coverage across all intent types, short replies in `phase 0` / `phase 1` / `phase 2`, `redirect` preserving `s.phase`, `clarify` top-3 options, non-consumption of verses on off-topic/unclear turns after `phase 2`, and deterministic multi-turn routing.
- **Cross-module consumers**: `tests/understand.test.js` verifies `D.matchArchetype()` delegates to `Understand` when loaded, and `tests/gita_knowledge.test.js` exercises `D.createSession()` and `D.nextTurn()` for `verse_question` explanations and post-phase-2 doubts.
