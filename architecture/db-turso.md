# Architecture Study Note: `db_turso.py`

- **Source file**: `db_turso.py` (`476` lines)
- **Date documented**: `2026-12-02`

## Purpose & Responsibilities
`db_turso.py` is a standard-library-only (`base64`, `http.client`, `json`, `re`, `sqlite3`, `threading`, `urllib.parse`) adapter that implements the slice of Python's `sqlite3.Connection` API used by `server.py` against Turso/libSQL's Hrana-over-HTTP v2 pipeline endpoint (`POST {url}/v2/pipeline`).

`server.connect(db_path)` conditionally imports `db_turso` and returns a `TursoConnection` whenever `TURSO_DATABASE_URL` is set, passing `TURSO_DATABASE_URL` and `TURSO_AUTH_TOKEN`. The module preserves `sqlite3` legacy transaction semantics, `sqlite3.Row`-style row access, `PRAGMA` compatibility shims, and `sqlite3.Error` exception subclasses so callers (`server.py` and scripts) behave uniformly across local SQLite and hosted Turso.

## Key Exported Functions & Classes

### Exceptions & Error Mapping
- **`TursoOperationalError(sqlite3.OperationalError)`** (lines 33–36) & **`TursoIntegrityError(sqlite3.IntegrityError)`** (lines 39–42): Carry an optional `sqlite_errorname = code` attribute while remaining catchable via `except sqlite3.Error` / `except sqlite3.IntegrityError`.
- **`_error(err)`** (lines 86–91): Maps Hrana error payloads (`{"message", "code"}`) to `TursoIntegrityError` when `code` starts with `"SQLITE_CONSTRAINT"` (case-insensitive) or `"constraint failed"` appears in the message, and `TursoOperationalError` otherwise.

### URL & Wire Serialization Helpers
- **`http_url(url)`** (lines 45–52): Strips whitespace, rewrites `libsql://` and `wss://` to `https://` and `ws://` to `http://` (case-insensitive prefix check), and removes trailing `/`.
- **`encode_value(v)`** (lines 55–68): Encodes `None` (`null`), `bool` (`integer` `"0"`/`"1"`), `int` (`integer` string), `float` (`float` JSON number), `str` (`text`), and `bytes`/`bytearray`/`memoryview` (`blob` base64 ASCII); raises `sqlite3.ProgrammingError` for unsupported types.
- **`decode_value(v)`** (lines 71–83): Decodes Hrana value dicts back to Python `None`, `int`, `float`, `str`, or `bytes`; raises `TursoOperationalError` on unknown types.

### `sqlite3` Look-Alikes
- **`Row`** (lines 108–145): `__slots__ = ("_cols", "_values")`. Supports integer/slice indexing, case-insensitive column-name lookup (raising `IndexError` if missing, `TypeError` for invalid key types), `keys()`, `__len__()`, `__iter__()`, `__eq__()`, `__hash__()`, and `__repr__()`.
- **`Cursor`** (lines 148–185): Materializes rows as `Row` instances (or passes `tuple(r)` through a custom `row_factory` when `row_factory not in (None, sqlite3.Row)`). Populates `description` (7-tuple per column or `None`), `lastrowid` (`int` or `None`), and `rowcount` (defaults to `-1`; `_cursor()` sets `affected_row_count` for DML statements). Implements `fetchone()`, `fetchmany(size=1)`, `fetchall()`, `__iter__()`, and `close()`.

### `TursoConnection(url, token, timeout=15)` (lines 261–476)
- **`in_transaction` property** (lines 341–343): Exposes `self._in_tx`.
- **`execute(sql, params=())`** (lines 345–362): Dispatches `PRAGMA` shims via `_pragma()`, runs statements inside an already-open transaction on the active stream (`on_stream=True`), starts an implicit transaction via `_begin()` before DML statements (`_DML = {"INSERT", "UPDATE", "DELETE", "REPLACE"}`), and runs standalone non-DML statements as self-contained pipelines (`prefix + [stmt, {"type": "close"}]`, `on_stream=False`).
- **`executemany(sql, seq_of_params)`** (lines 384–391): Calls `execute(sql, params)` for each parameter set and returns a `Cursor` whose `rowcount` sums `max(cur.rowcount, 0)` for `_DML` statements (or `-1` otherwise).
- **`executescript(script)`** (lines 393–399): Commits any active transaction first, then executes `prefix + [{"type": "sequence", "sql": script}, {"type": "close"}]` with `on_stream=False`.
- **`commit()` / `rollback()` / `close()`** (lines 401–427): `commit()` and `rollback()` are no-ops when `not self._in_tx`; otherwise they send `COMMIT` or `ROLLBACK` plus `close` on the open stream and always call `_reset_stream()` in `finally`. `close()` is idempotent, rolls back any open transaction (ignoring exceptions), resets stream state, and sets `self._closed = True`.
- **`cursor()`** (lines 429–430): Raises `sqlite3.NotSupportedError("use conn.execute()")`.
- **`__enter__()` / `__exit__(exc_type, exc, tb)`** (lines 432–440): Commits on clean exit and rolls back on exception without suppressing it.

## State, Data Flow & Edge Cases
- **Per-thread keep-alive HTTP connection pool** (`_local = threading.local()`, `_Pool`, `_pool()`, `_drop()`, `_send()`, lines 188–250): Reuses one `http.client.HTTPConnection` / `HTTPSConnection` per `(scheme, netloc)` on each thread across short-lived `TursoConnection` instances created per request by `server.connect()`. `_send()` always reads the full response body (including error statuses) so keep-alive sockets stay synchronized, drops the socket when `r.will_close` is set, and retries once on a fresh socket if a reused connection hits `_STALE` (`RemoteDisconnected`, `ConnectionResetError`, `ConnectionAbortedError`, `BrokenPipeError`). Other `OSError`/`HTTPException` failures raise `TursoOperationalError` without retrying.
- **Stream (`baton`) & implicit transaction isolation**:
  - `_first_keyword(sql)` (lines 94–105) strips leading whitespace, `--` line comments, and `/* ... */` block comments before classifying `_DML` vs. non-DML statements.
  - Non-DML statements outside a transaction immediately close their stream in the same `/v2/pipeline` request so idle streams are not left open across slow work (noting Turso closes idle streams after ~10 s).
  - For DML outside a transaction, `execute()` builds `_stmt(sql, params)` *before* `_begin()` so invalid parameter types fail locally without opening a stream. `_begin()` (lines 364–382) opens a stream with `prefix + [_stmt("BEGIN")]` separately before the write so a failed `BEGIN` cannot let the write autocommit; if `BEGIN` fails after returning a `baton`, it closes the stream and resets state.
  - `_pipeline()` (lines 294–315) raises `sqlite3.ProgrammingError` if `self._closed`, tracks `baton` and server-directed `base_url` (`self._base`), clears `_base` and `_in_tx` when the server returns `baton=None`, and resets the stream on HTTP errors or mismatched `len(results) != len(requests)`.
- **Transport & parameter safety**: `_post()` (lines 274–292) rejects URL schemes other than `http`/`https`, sends `Authorization: Bearer <token>`, surfaces up to 200 characters of any JSON error `message` without echoing the token, and maps HTTP `>= 400` or invalid JSON to `TursoOperationalError`. `_stmt()` (lines 252–258) supports both positional (`args`) and dict (`named_args`) bindings.
- **`PRAGMA` compatibility (`_pragma()`, lines 443–476)**:
  - `PRAGMA journal_mode`: No-op returning an empty `Cursor()` (since libSQL rejects it).
  - `PRAGMA foreign_keys = <val>`: Parses truthy values (`on`, `1`, `true`, `yes`) into `self._foreign_keys` and replays `PRAGMA foreign_keys = ON|OFF` via `_fresh_prefix()` at the start of every new stream (`execute`, `_begin`, `executescript`), because Turso scopes `foreign_keys` per stream and ignores it inside a transaction.
  - `PRAGMA user_version`: Stored in a `schema_meta (version INTEGER NOT NULL)` table. Reads return `0` if `schema_meta` does not yet exist (`"no such table"`); writes create `schema_meta`, clear it, and insert `int(value)` inside an implicit `BEGIN`/`COMMIT` if not already in a transaction (keeping a pre-existing transaction open on error so `close()` rolls it back).

## Related Tests
Verified in `tests/test_turso_adapter.py`:
- **`TursoStub`** (lines 60–198): Local HTTP/1.1 keep-alive stub of `/v2/pipeline` backed by a temporary WAL SQLite database (one connection per `baton`, rejecting `PRAGMA journal_mode` by default).
- **`TursoAdapterTest`** (lines 205–421): Tests `http_url()` normalization, wire encoding/decoding for `int`/`float`/`str`/`bytes`/`bool`/`None`, `ProgrammingError` on unsupported parameter types, `Row`/`Cursor` indexing and iteration, `lastrowid`/`rowcount`, transaction isolation (own uncommitted writes visible only to self), mid-transaction error + `close()` rollback, explicit `rollback()`, `SQLITE_CONSTRAINT` -> `sqlite3.IntegrityError`, `401` errors without leaking tokens, unreachable server `OperationalError`, `executescript()` + context manager commit/rollback, `PRAGMA journal_mode`/`user_version` (with and without `schema_meta`), per-thread keep-alive socket reuse, stale keep-alive connection recovery, and keep-alive reuse after HTTP error responses.
- **`ServerConnectRoutingTest`** (lines 424–483): Tests `server.connect()` routing between `sqlite3.Connection` and `TursoConnection`, idempotent `server.init_db()`, and `PRAGMA foreign_keys = ON` cascade deletes and FK `IntegrityError` enforcement over Turso.
