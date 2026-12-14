# Architecture Study Note: `js/gemini_service.js`

- **Source file**: `js/gemini_service.js` (`306` lines)
- **Date documented**: `2026-12-14`

## Purpose & Responsibilities
`js/gemini_service.js` is the browser-side client wrapper for Google Gemini in GitaSaarthi. It runs purely in the browser (loaded via `index.html` line 424 as `js/gemini_service.js?v=47`) and instantiates a global `window.geminiService` singleton (line 306).

Its core responsibilities are:
1. **Key-free server proxying**: Never holds or transmits the raw Gemini API key; the key stays on the server with the user account, and requests are proxied through `/api/gemini/generate` (`POST`) and `/api/me/gemini` (`GET`).
2. **Two-mode Krishna generation**:
   - `generateCounsel()` produces structured JSON for the 2-step Bhagavad Gita + CBT counseling flow (Phase 1 active inquiry with quick-pills; Phase 2 philosophical diagnosis, Shloka, and CBT practice).
   - `generateAnswer()` produces concise plain-text conversational answers (`<= 3` short sentences) for small talk or direct questions.
3. **Model-aware `thinkingConfig` & 400 retry**: Disables thinking (`thinkingBudget: 0`) on Flash models to avoid latency and JSON truncation, and caches 400 rejections per model so subsequent calls skip `thinkingConfig` automatically.
4. **Circuit breaker & fallback notice**: Trips a 5-minute cooldown after 2 consecutive failures (ignoring `401` and local cooldown/disabled errors) and exposes a one-shot per-episode notice (`consumeFallbackNotice()`) so `js/app.js` can fall back cleanly to the offline library.
5. **Local speech speed persistence**: Stores and reads `speechSpeed` (`0.7`–`1.3`, default `1.0`) under `localStorage` key `"gitasaarthi_speech_speed"`.

Downstream consumers verified in `js/` (`js/app.js`):
- `js/app.js` (lines 214–240, 257–262): Checks `gem.isAvailable()`, dispatches `"phase1"` / `"phase2"` turns to `gem.generateCounsel(...)` and `"smalltalk"` / `"answer"` turns to `gem.generateAnswer(...)`, and calls `consumeFallbackNotice()` on catch/skip to render at most one offline fallback note per failure episode.
- `js/app.js` (lines 591, 1190–1350): Reads `GS.config.speechSpeed`, calls `GS.refresh()`, `GS.setState(d)`, `GS.hasValidKey()`, `GS.saveConfig({ speechSpeed })`, and uses `GS._api(...)` for `/api/gemini/models`, `PUT /api/me/gemini`, and `DELETE /api/me/gemini`.

## Key Exported Class, Global Instance & Methods

The file defines `class GeminiService` (lines 6–303) and assigns `window.geminiService = new GeminiService()` (line 306). Verified methods and properties:

- **`constructor()`** (lines 7–23): Initializes `speedKey` (`"gitasaarthi_speech_speed"`), default `state` (`{ hasKey: false, keyHint: null, enabled: false, model: "gemini-3-flash-preview" }`), `config.speechSpeed` (clamped from `localStorage` to `[0.7, 1.3]`, defaulting to `1.0`), `now` (`() => Date.now()`, replaceable in tests), `FAIL_LIMIT = 2`, `COOLDOWN_MS = 5 * 60 * 1000`, and breaker tracking fields (`_fails`, `_coolUntil`, `_episode`, `_noticeShown`, `_lastFailure`).
- **`hasValidKey()`** (lines 165–167): Returns `Boolean(this.state.enabled && this.state.hasKey)`.
- **`isAvailable()`** (lines 35–37): Returns `this.hasValidKey() && !this._cooling()`.
- **`consumeFallbackNotice()`** (lines 39–44): Calls `_cooling()`, returns `true` once per failure episode (`this._episode && !this._noticeShown`), setting `_noticeShown = true`; otherwise `false`.
- **`lastFailure` getter** (lines 46–48): Returns `{ at, status, message }` of the last recorded failure, or `null`.
- **`refresh()`** (lines 149–158): Awaits `window.GSAccount.ready` if present, calls `GET /api/me/gemini`, updates `this.state`, logs a warning on error, and returns `this.state`.
- **`setState(d)`** (lines 160–163): Synchronously updates `this.state` from a server payload (`hasKey`, `keyHint`, `enabled`, `model` defaulting to `"gemini-3-flash-preview"`).
- **`saveConfig(newConfig)`** (lines 130–133): Merges `newConfig` into `this.config` and persists `this.config.speechSpeed` to `localStorage`.
- **`_api(method, path, body)`** (lines 135–146): Delegates to `window.GSAccount.api` when available; otherwise uses `fetch(path, { credentials: "same-origin", ... })`, parsing JSON and throwing an `Error` with `e.status = r.status` on non-OK responses.
- **`buildSystemPrompt(phase = 1)`** (lines 169–241): Builds the Lord Krishna counseling system instruction enforcing raw JSON output (no markdown fences) for Phase 1 (`phase`, `acknowledgment`, `question1`, `question2`, `quickPills`) or Phase 2 (`phase`, `synthesis`, `vedicDiagnosis`, `shloka`, `cbtPractice`, `closingCheckin`).
- **`generateCounsel(userMessage, conversationHistory = [], phase = 1)`** (lines 243–256): Guards on `hasValidKey()` and `!_cooling()`, delegates to `_counsel()`, and updates breaker state via `_noteSuccess()` or `_noteFailure(e)`.
- **`generateAnswer(userMessage, history = [])`** (lines 105–128): Guards on `hasValidKey()` and `!_cooling()`, sends plain-text Krishna system instruction (`temperature: 0.6`, `maxOutputTokens: 400`, no `responseMimeType`), trims `candidates[0].content.parts[0].text`, rejects empty text, and updates breaker state.

## State, Data Flow & Edge Cases

- **Backend endpoints referenced in `js/gemini_service.js`**:
  - `POST /api/gemini/generate` (via `_send()`, line 81) — sends `{ model, systemInstruction, contents, generationConfig }`.
  - `GET /api/me/gemini` (via `refresh()`, line 152) — hydrates `{ hasKey, keyHint, enabled, model }`.
- **Conversation history mapping (`_history`, lines 92–102)**:
  - Slices the last 6 entries of `conversationHistory`, mapping `turn.sender === "user"` to role `"user"` and all others to `"model"`, serializing non-string `turn.content` via `JSON.stringify`, and appends `userMessage` as the final `"user"` turn.
  - Because `userMessage` is always appended, callers must pass history excluding the current turn (as `js/app.js` does with `state.history.slice(0, -1)`).
- **`thinkingConfig` handling & 400 fallback (`_send`, lines 75–90, 115, 275)**:
  - Both `generateAnswer()` and `_counsel()` attach `thinkingConfig: { thinkingBudget: 0 }` only when `/flash/i.test(modelName)` matches, leaving Pro models untouched.
  - If `POST /api/gemini/generate` fails with `e.status === 400` while `thinkingConfig` was sent, `_send()` records `this.noThinkingConfig[modelName] = true` (in-memory on the instance) and immediately retries once without `thinkingConfig`. If that retry succeeds, neither `_noteFailure` nor the breaker is triggered.
- **Structured counsel parsing & validation (`_counsel`, lines 258–302)**:
  - Requests `temperature: 0.7`, `topP: 0.95`, `maxOutputTokens: 2048`, `responseMimeType: "application/json"`.
  - Strips leading ```` ```json ```` / ```` ``` ```` and trailing ```` ``` ```` fences before `JSON.parse`.
  - Validates required fields (`acknowledgment`, `question1`, `question2` for Phase 1; `synthesis`, `shloka.translation`, `cbtPractice.steps` array for Phase 2) and normalizes missing/non-array `quickPills` in Phase 1 to `[]`. Missing fields or empty candidate text throw errors that count toward the circuit breaker so the caller falls back visibly.
- **Circuit breaker lifecycle (`_cooling`, `_noteSuccess`, `_noteFailure`, lines 25–71)**:
  - **Open condition**: `2` consecutive failures (`FAIL_LIMIT = 2`) set `_coolUntil = this.now() + 300_000` (5 minutes). While `_cooling()` is true, `generateCounsel()` and `generateAnswer()` reject immediately with `Error("Gemini is resting for a few minutes after failing.")` (`code = "gemini_cooling_down"`, `status = 503`) without calling `_api()`.
  - **Excluded errors**: Disabled state (`"Gemini is not switched on."`), `e.status === 401` (signed out), and `e.code === "gemini_cooling_down"` do not increment `_fails`, set `_lastFailure`, or start an episode.
  - **Half-open recovery**: Once `this.now() >= this._coolUntil`, `_cooling()` clears `_coolUntil = 0`, resets `_episode = false`, and sets `_fails = this.FAIL_LIMIT - 1` (`1`). Thus a single failure after cooldown immediately re-opens the breaker for another 5 minutes, while a single success calls `_noteSuccess()` to reset `_fails = 0`, `_episode = false`, and `_noticeShown = false`.
- **Edge cases & caveats**:
  - `localStorage` access in `constructor()` and `saveConfig()` is wrapped in `try/catch` so restricted browser contexts do not throw.
  - `noThinkingConfig` is stored in memory only (not persisted across page reloads).
  - Fence stripping in `_counsel()` uses `.replace(/^```json/, "").replace(/```$/, "")`, which handles outer fences; malformed JSON still throws `SyntaxError` and increments the failure counter.

## Related Tests
Verified via `node --test tests/gemini_breaker.test.js tests/gemini_defaults.test.js tests/gemini_retry.test.js` (`23 pass, 0 fail`):
- **`tests/gemini_breaker.test.js`** (`176` lines, 15 tests): Loads `js/gemini_service.js` in a `vm` sandbox with mocked `_api` and `now` clock; verifies breaker opening after 2 failures, immediate `503` / `gemini_cooling_down` rejection during cooldown without calling `_api`, 5-minute cooldown expiry, counter reset on success, exclusion of `401` and `"Gemini is not switched on."`, non-counting of successful 400 `thinkingConfig` retries, empty-reply failures, one-shot `consumeFallbackNotice()` per episode and post-success reset, `lastFailure` shape, and `generateAnswer()` payload/retry/empty-reply behavior.
- **`tests/gemini_defaults.test.js`** (`31` lines, 3 tests): Static source checks across `js/gemini_service.js`, `js/app.js`, `index.html`, and `server.py` verifying no retired/hanging Flash model defaults (`gemini-3.8-flash`, `gemini-2.5-flash`), browser default `"gemini-3-flash-preview"` matching `GEMINI_DEFAULT_MODEL` in `server.py`, and `/flash/i.test(modelName)` gating `thinkingBudget: 0`.
- **`tests/gemini_retry.test.js`** (`61` lines, 5 tests): Verifies 400 retry without `thinkingConfig` on `gemini-3.5-flash-lite`, per-model caching of rejected `thinkingConfig`, single-call behavior on `gemini-3-flash-preview`, no retry on `401`/`429`/`500`/`502`, and omission of `thinkingConfig` on Pro models (`gemini-2.5-pro`).
