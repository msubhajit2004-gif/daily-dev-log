# Architecture Study Note: `server.py`

- **Source file**: `server.py` (`1688` lines)
- **Date documented**: `2026-11-30`

## Purpose & Responsibilities
`server.py` is the core Python backend for GitaSaarthi (standard library only on Python 3.8+, with an optional conditional import of `db_turso` when `TURSO_DATABASE_URL` is configured). It serves two roles:
1. **Standalone local server & CLI**: Launches a multi-threaded HTTP server (`GitaServer`) backed by local SQLite (`data/gitasaarthi.db` in WAL mode), plus maintenance flags (`--make-admin`, `--reset-password`, `--backup`, `--db`).
2. **Shared runtime imported by `api/index.py`**: Provides `Handler`, schema initialization, session/cookie auth, rate limiting, optimistic-concurrency user data storage, encrypted per-user Gemini API key storage/proxying, and admin analytics for Vercel serverless execution.

## Key Exported Functions, Classes & Routes

### Server & Lifecycle
- **`GitaServer(socketserver.ThreadingMixIn, http.server.HTTPServer)`** (lines 1569–1572): Threaded server with `daemon_threads = True`, `allow_reuse_address = True`, and `request_queue_size = 64`.
- **`build_server(port, db_path=None, host=None)`** (lines 1575–1584): Calls `require_runtime_env()`, `init_db(db_path)`, `purge_expired_sessions(db_path)`, instantiates `GitaServer`, and attaches `httpd.db_path` and `httpd.throttle = Throttle(db_path)`.
- **`install_sigterm(httpd)`** (lines 1587–1591) & **`run_server(db=None)`** (lines 1633–1671): Binds the first available port in `PORT..PORT+9` (default `8000` on `127.0.0.1`), opens the browser unless `GITASAARTHI_NO_BROWSER=1`, and shuts down cleanly on `SIGTERM`/`SIGINT`.
- **CLI commands** (`cli_make_admin`, `cli_reset_password`, `cli_backup`, lines 1595–1631): Promote a user to `admin`, reset a password (revoking existing sessions), or take a `sqlite3` online backup (`backup_db`).

### Database, Auth, Crypto & Utilities
- **`connect(db_path)` / `init_db(db_path)`** (lines 267–294): Routes to `db_turso.TursoConnection` when `TURSO_DATABASE_URL` is set, otherwise `sqlite3.connect(..., timeout=10)` with `sqlite3.Row`. Enables `PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, creates tables (`users`, `sessions`, `user_data`, `user_secrets`, `events`, `throttle_events`), migrates legacy `user_data` by adding `rev INTEGER NOT NULL DEFAULT 0`, and sets `PRAGMA user_version = 2`.
- **`hash_password(password)` / `verify_password(password, stored)`** (lines 297–315): Uses `hashlib.scrypt` (`n=2**14, r=8, p=1, dklen=32`) bounded by `HASH_SEM = threading.BoundedSemaphore(4)` and `hmac.compare_digest`. `_DUMMY_HASH` (line 319) keeps login timing uniform for unknown emails.
- **`Throttle`** (lines 414–536): Sliding-window rate limiter using either the `throttle_events` DB table (`Throttle(db_path)`) or an in-memory map (`Throttle()` — disallowed when `VERCEL` is set). Exposes `reserve(email, ip)`, `release(email, ip)`, and `reserve_signup(ip)`.
- **`require_runtime_env()` / `load_master_key()` / `encrypt_secret()` / `decrypt_secret()`** (lines 612–693): Validates hosted env vars (`HOSTED_REQUIRED`) on Vercel and `GITASAARTHI_MASTER_KEY` (base64 of 32 bytes) everywhere; locally falls back to generating a `0o600` `data/secret.key` (with `icacls` restriction on Windows). Encrypts per-user secrets (`v1:` prefix + 16-byte nonce + HMAC-SHA256 keystream XOR + 32-byte HMAC-SHA256 tag).
- **`gemini_request()` / `get_gemini()` / `gemini_view()` / `normalize_gemini_model()`** (lines 80–84, 696–749): Decrypts per-user Gemini config, masks keys as `…<last4>`, scrubs raw API keys from upstream HTTP responses, and maps retired/unusable models (`GEMINI_UNUSABLE_MODELS`) to `gemini-3-flash-preview`.
- **Network & validation helpers**: `pick_client_ip()`, `normalize_throttle_ip()` (IPv6 `/64` bucketing), `allowed_origins()`, `safe_next()`, `strict_loads()` (rejects `NaN`/`Infinity`), `valid_shape()`, `page_params()`, `parse_range()`, `file_etag()`, `practice_streak()`, `audit()`, and `ApiError`.

### `Handler(http.server.BaseHTTPRequestHandler)` Routes (lines 796–1559)
- **Pages & static assets (`GET`/`HEAD` only; other verbs return `405`)**:
  - `/healthz`: Executes `SELECT 1`; returns `200 {"ok": true}` or `503`.
  - `/`: Redirects (`302`) to `/dashboard.html` if authenticated, else `/login.html`.
  - `PUBLIC_PAGES` (`/login.html`, `/safe-harbor.html`, `/privacy.html`) and `/favicon.ico` (serves `/images/favicon.svg` with `static=True`).
  - `SIGNED_IN_PAGES` (`/index.html`, `/dashboard.html`): Redirects unauthenticated users to `/login.html?next=...`.
  - `ADMIN_PAGES` (`/admin.html`): Requires session and `role == "admin"` (returns `403` `FORBIDDEN_PAGE` otherwise).
  - `/css/*`, `/js/*`, `/images/*`, `/audio/*`: Served with `ETag` (`304 Not Modified`) and single-range `Range` (`206`/`416`) support for `/audio/*`.
- **API routes (`POST`/`PUT`/`PATCH`/`DELETE` enforce `check_csrf()`)**:
  - Auth: `POST /api/signup`, `POST /api/login`, `POST /api/logout`.
  - Account (`current_user` required): `GET /api/me`, `PATCH /api/me`, `DELETE /api/me`, `POST /api/me/password`, `POST /api/me/sessions/revoke`.
  - User data: `GET /api/me/data`, `PUT /api/me/data/<key>` (`key` in `{"practice", "moods", "journal", "last"}`).
  - Telemetry: `POST /api/events` (`type` in `{"conversation", "crisis_shown"}`, optional `topic` matching `^[a-z_]{1,40}$`).
  - Gemini proxy: `GET|PUT|DELETE /api/me/gemini`, `POST /api/gemini/test`, `GET /api/gemini/models`, `POST /api/gemini/generate`.
  - Admin (`user["role"] == "admin"`): `GET /api/admin/stats`, `GET /api/admin/users`, `GET /api/admin/reviews`, `POST /api/admin/reviews/<id>`.

## State, Data Flow & Edge Cases
- **Session lifecycle**: `start_session()` issues a 32-byte URL-safe token, stores its SHA-256 hex digest in `sessions`, purges expired sessions, caps active sessions per user at `MAX_SESSIONS_PER_USER = 10`, and sets `gs_session` (`HttpOnly`, `SameSite=Lax`, `Path=/`, plus `Secure` when `GITASAARTHI_SECURE_COOKIE=1` or `VERCEL` is set). `current_user()` enforces both `SESSION_IDLE` (7 days) and `SESSION_ABSOLUTE` (30 days), throttling `last_seen_at` / `last_active_at` DB writes to once per minute.
- **CSRF & origin checks**: Mutating API calls require `Content-Type: application/json` and either `Origin` matching `Host` or an exact normalized origin in `GITASAARTHI_PUBLIC_ORIGIN`, `GITASAARTHI_ALLOWED_ORIGINS`, or `https://$VERCEL_URL`.
- **Optimistic concurrency on `user_data`**: `PUT /api/me/data/<key>` accepts an optional integer `base_rev`. When `base_rev == 0`, an `INSERT` primary-key conflict arbitrates first-save races; when `base_rev > 0`, `UPDATE ... WHERE rev = ?` performs compare-and-swap. Mismatches return `409` (`code: "conflict"`) with the server's current `value` and `rev`. Omitting `base_rev` falls back to last-write-wins while still incrementing `rev`.
- **Throttling & body draining**: Login, password change, and account deletion reserve throttle slots *before* `scrypt` verification (`5` per account and `30` per normalized IP in `15` minutes; `60` signups/IP/hour; `30` Gemini calls/user/minute) and release on success. `ApiError` triggers `drain_body()` (up to 2 MiB with a 1s socket timeout) so clients receive `401`/`403`/`413` instead of a connection reset.
- **Path & log hygiene**: `clean_path()` rejects `\`, `\x00`, and `..` segments; `send_file()` verifies `os.path.realpath()` stays under `DIRECTORY`; `log_message()` redacts `?q=`/`&q=` values from stderr logs.
- **Security headers**: Every response sets `X-Content-Type-Options: nosniff`, `Referrer-Policy: same-origin`, `X-Frame-Options: DENY`, `Permissions-Policy: microphone=(self)`, and strict `Content-Security-Policy`. Static assets use `Cache-Control: no-cache` with ETag revalidation; pages and API responses use `no-cache, no-store, must-revalidate`.

## Related Tests
Verified test suites under `tests/` importing and exercising `server.py`:
- `tests/test_server.py`: `ServerTest` (routing, auth, sessions, CSRF, static/range serving, admin endpoints), `GeminiTest` (encrypted key lifecycle and `StubGoogle` proxy tests), `MasterKeyEnvTest`, `PersistentThrottleTest`, `VercelClientIpTest`, `VercelEdgeTest`, `VercelEntryTest`, and `VercelConfigTest`.
- `tests/test_data_revisions.py`: `RevisionTest` (CAS `base_rev` updates, `409` conflict payload, legacy LWW bump, validation) and `MigrationTest` (adding `rev` column to pre-existing DBs).
- `tests/test_followups.py`: `StreakAcrossTimezones` (`practice_streak`), `ThrottleAddress` (`normalize_throttle_ip`), `ContentBasedEtag` (`file_etag`), and `GeminiModelChoice` (`normalize_gemini_model`).
- `tests/test_hosted_defaults.py` & `tests/test_turso_adapter.py`: `HostedDefaults` and `ServerConnectRoutingTest` (SQLite vs. Turso routing via `server.connect`/`init_db` and cascade deletes).
