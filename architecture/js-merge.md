# Architecture Study Note: `js/merge.js`

- **Source file**: `js/merge.js` (`79` lines)
- **Date documented**: `2026-12-15`

## Purpose & Responsibilities
`js/merge.js` implements pure, DOM-free three-way merge logic for GitaSaarthi's client-server account synchronization. For a single synced storage item, it reconciles:
- `base`: the snapshot last synced with the server,
- `local`: the current value in browser `localStorage`, and
- `server`: the value returned by the server.

It uses a UMD-style wrapper (`lines 3–6`) so the same code runs in both browsers (attaching `window.GSMerge`) and Node.js tests (`module.exports`).

Verified consumers in the codebase:
- **`js/account.js`** (`lines 65–67`, `101`, `183`): Wraps `window.GSMerge.merge3(item, base, local, server)` and calls it in two places:
  - `hydrate()` (`line 183`): merges unsaved local changes (`pending[item]`) with the server payload from `/api/me/data`.
  - `putItem()` (`line 101`): resolves `409` `conflict` responses from `PUT /api/me/data/<item>` using the server's returned `value` and stored sync base, retrying up to 3 attempts.
- **HTML pages**: Loaded via `<script src="js/merge.js?v=1"></script>` before `js/account.js?v=5` in `index.html` (`line 420`), `dashboard.html` (`line 80`), and `admin.html` (`line 77`).

## Key Exported Function & Internal Helpers

The module exports a single public function (`line 78`):

- **`merge3(key, base, local, server)`** (`lines 63–77`):
  Validates `local`, `server`, and `base` against `VALID[key]` (`{ journal: Array.isArray, practice: Array.isArray, moods: isObj, last: isObj }`, or a pass-through validator for unknown keys), coercing invalid inputs to `null`. Returns `copy(local)` when `server == null` and `copy(server)` when `local == null`, then dispatches per `key`:
  - `"journal"` -> `journal(base, local, server)`
  - `"practice"` -> `practice(local, server)`
  - `"moods"` -> `moods(base, local, server)`
  - `"last"` -> `copy(lastAt(server) > lastAt(local) ? server : local)`
  - `default` -> `copy(eq(local, base) ? server : local)`

Internal helpers (`lines 8–61`):
- **`copy(v)`** (`line 8`): Deep-clones via `JSON.parse(JSON.stringify(v))` (returning `null` for `undefined`) so inputs are never mutated and returned values are detached.
- **`eq(a, b)`** (`line 9`): Structural equality via `JSON.stringify` comparison, normalizing `undefined` to `null`.
- **`isObj(v)`** (`line 10`): Checks `v !== null && typeof v === "object" && !Array.isArray(v)`.
- **`stamp(e)`** (`lines 11–16`): Reads `e.updatedAt` as a `number` or parses a date `string` via `Date.parse`, returning `null` otherwise.
- **`entries(a)` / `byId(a)`** (`lines 17–18`): Filters an array to plain objects with `e.id != null` and indexes them by `e.id`.
- **`later(l, s)`** (`line 19`): Picks `s` only when both `stamp(l)` and `stamp(s)` are non-null and `stamp(s) > stamp(l)`; otherwise picks `l` (local wins ties and missing/unparseable timestamps).
- **`lastAt(v)`** (`line 59`): Extracts numeric `v.at`, defaulting to `-Infinity`.

## State, Data Flow & Edge Cases

- **No internal state**: Every function is pure and stateless; sync state (`rev` and `base`) is persisted outside this module by `js/account.js`.
- **Per-item merge rules**:
  - **`journal` (`lines 21–44`)**:
    - Iterates `entries(server)` in server order (deduplicating via `seen[id]`):
      - If present in both `local` and `server` and in `base`: keeps whichever side changed from `base`; if both changed, chooses `later(l, s)`.
      - If present in both `local` and `server` without `base` (first hydrate or concurrent creation of the same `id`): returns `s` if equal, else `later(l, s)`.
      - If deleted locally (`!l && b`): stays deleted (`null`) when server is unchanged (`eq(s, b)`), or keeps `s` if edited on the server.
      - If new on server (`!l && !b`): keeps `s`.
    - Iterates `entries(local)` for entries absent from `server` (`!S[l.id] && !seen[l.id]`): keeps `l` in `mine` only if new (`!b`) or edited locally (`!eq(l, b)`); unchanged entries deleted on the server are dropped.
    - Concatenates `mine.concat(out)` so locally added/edited entries appear at the front (matching app order) while preserving server order for `out`.
  - **`practice` (`lines 46–50`)**:
    - Ignores `base`; builds a deduplicated, lexicographically sorted array of all string entries from `local` and `server` (e.g., ISO date strings).
  - **`moods` (`lines 51–58`)**:
    - Copies all keys from `server`, then overlays keys from `local` that are either missing on `server` or modified relative to `base` (`!eq(local[k], B[k])`). Keys deleted on one side are retained from the other side's map.
  - **`last` (`line 74`)**:
    - Picks whichever object has the strictly larger numeric `at` timestamp (`lastAt(server) > lastAt(local)`), breaking ties or missing `at` values in favor of `local`.
  - **Unknown keys (`line 75`)**:
    - Takes `server` if `local` equals `base`; otherwise keeps `local`.
- **Edge cases & caveats**:
  - `VALID` sanitization (`lines 61–67`) prevents throws on malformed inputs (numbers, strings, `undefined`, arrays without `id`, etc.).
  - `eq()` uses `JSON.stringify`, so plain objects with identical keys in different insertion orders are treated as unequal.
  - `byId()` overwrites earlier items if duplicate `id`s exist inside a single input array; `seen[id]` likewise prevents duplicates from entering `out`/`mine`.
  - If `local` is `null` and `server` is non-null (or vice versa), `merge3` short-circuits (`lines 68–69`) and returns a clone of the non-null side without consulting `base`.

## Related Tests
Verified via `node --test tests/merge.test.js tests/merge_wiring.test.js` (`21 pass, 0 fail`):
- **`tests/merge.test.js`** (`96` lines, 17 tests): Covers `null`/`undefined` handling, `journal` ordering (local new entries prepended, server order preserved), first hydrate (`base = null`), single-side edits, concurrent edits with `updatedAt` resolution and tie-breaking to `local`, deletion preservation vs. edit-beats-delete in both directions, concurrent same-`id` creation, `practice` sorted union, `moods` key-level merge, `last` timestamp comparison, idempotency across all item types, input immutability, and fuzzing with malformed/"junk" inputs.
- **`tests/merge_wiring.test.js`** (`20` lines, 4 tests): Verifies `js/merge.js` loads before `js/account.js` in `index.html`, `dashboard.html`, and `admin.html`, and that `js/app.js`, `js/plate.js`, and `js/dashboard-boot.js` listen for `"gs:hydrated"` to redraw after merges.
- **`tests/e2e_two_devices.mjs`**: Two-device end-to-end sync verification referenced in project documentation (not executed in this note's unit test run).
