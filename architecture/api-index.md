# Architecture Study Note: `api/index.py`

- **Source file**: `api/index.py` (`55` lines)
- **Date documented**: `2026-11-29`

## Purpose & Responsibilities
`api/index.py` is the Vercel serverless Python entrypoint referenced by `vercel.json` (`routes: "/(.*)" -> "/api/index"`). It subclasses `server.Handler` directly as `handler` so routing, session gating, CSP headers, and API endpoints behave identically to local `server.py`.

## Key Components
- **`VERCEL` writable-path guard (lines 14–17)**: Sets `GITASAARTHI_DB="/tmp/gitasaarthi/unused.db"` before importing `server` because the deployment bundle directory is read-only and `init_db` ensures the directory path exists even when backed by Turso.
- **`ensure_ready()` (lines 25–38)**: Double-checked locking around `_LOCK` and `_STATE` performing one-time initialization per warm instance:
  1. `server.require_runtime_env()`
  2. `server.init_db(db_path)`
  3. `server.purge_expired_sessions(db_path)`
  4. Caches `db_path` and `server.Throttle(db_path)` in `_STATE`, setting `_STATE["ready"] = True` only at the end so failed initializations are not cached.
- **`class handler(server.Handler)` (lines 41–55)**: Overrides `parse_request()` to run `ensure_ready()`, catch `Exception` and `SystemExit` cleanly (returning `503` without crashing the worker), and attach `db_path` and `throttle` onto `self.server` for downstream handlers.
