# Architecture Study Note: `check.py`

- **Source file**: `check.py` (`96` lines)
- **Date documented**: `2026-12-02`

## Purpose & Responsibilities
`check.py` is the single-command local verification and CI test-gate runner for GitaSaarthi using only the Python standard library (`glob`, `os`, `subprocess`, `sys`).

It runs:
1. All Python `unittest` suites (`tests/test_*.py`) against the default SQLite backend.
2. `tests/test_server.py` a second time against the local Turso HTTP stub (`GITASAARTHI_TEST_BACKEND=turso-stub`).
3. All Node.js unit tests (`tests/*.test.js`) via `node --test`.
4. A syntax check across every `js/*.js` file using `node -e` with `new Function(...)`.
5. Optionally (when `--e2e` is passed), three Playwright browser end-to-end scripts (`tests/e2e_smoke.mjs`, `tests/e2e_two_devices.mjs`, `tests/e2e_offline_talk.mjs`).

A core responsibility of `check.py` is environment isolation: it scrubs `TURSO_*` and `GITASAARTHI_TEST_BACKEND` variables from the caller's shell so credentials exported for operational scripts (such as `scripts/copy_to_turso.py`) cannot accidentally route tests to a live database.

## Key Exported Functions & Module Globals

- **`ROOT`** (line 13): Absolute directory path containing `check.py`, used as `cwd` and the discovery root for test and JS files.
- **`results`** (line 14): Module-level list of `(label, ok)` booleans populated by `run()` and `js_syntax()` and summarized at exit.
- **`SCRUB`** (line 19): Tuple `("TURSO_DATABASE_URL", "TURSO_AUTH_TOKEN", "GITASAARTHI_TEST_BACKEND")` stripped from child environments.
- **`child_env(extra=None, base=None)`** (lines 22–25): Builds a subprocess environment dictionary by copying `os.environ` (or `base` if supplied), removing all keys in `SCRUB`, and applying `extra` on top.
- **`python_test_runs()`** (lines 28–37): Discovers all `tests/test_*.py` files (sorted, relative POSIX-style paths) and returns two `(label, cmd, extra_env)` tuples:
  - `("Python unit tests", [sys.executable, "-m", "unittest"] + suites, None)`
  - `("Python server tests on the Turso stub", [sys.executable, "-m", "unittest", "tests/test_server.py"], {"GITASAARTHI_TEST_BACKEND": "turso-stub"})`
- **`run(label, cmd, timeout=600, env=None)`** (lines 40–52): Executes `cmd` in `ROOT` with `child_env(env)` and a 600-second default timeout. Catches `FileNotFoundError` and `subprocess.TimeoutExpired`, records `(label, ok)` in `results`, and returns `ok`.
- **`js_syntax()`** (lines 55–72): Globs `js/*.js` in sorted order and parses each file via `node -e "new Function(require('fs').readFileSync(process.argv[1],'utf8'))" <file>`. On failure, prints the failing filename and the last line of `stderr`/`stdout`. Records `("JS syntax", not bad and bool(files))` in `results` (or `False` immediately if `node` is missing).
- **`main()`** (lines 74–92) & **CLI entrypoint** (lines 95–96, `sys.exit(main())`): Runs `python_test_runs()`, runs `node --test` on sorted `tests/*.test.js` files, calls `js_syntax()`, runs the three `tests/e2e_*.mjs` scripts if `"--e2e" in sys.argv[1:]`, prints `PASS`/`FAIL` per label, and returns `0` iff every check in `results` passed (else `1`).

## State, Data Flow & Edge Cases

- **Credential scrubbing order**: `child_env()` always filters out `SCRUB` *before* calling `env.update(extra or {})`. This guarantees that an inherited `TURSO_DATABASE_URL`, `TURSO_AUTH_TOKEN`, or `GITASAARTHI_TEST_BACKEND` is never passed to child runs, while allowing `python_test_runs()` to opt the second server suite run into `GITASAARTHI_TEST_BACKEND="turso-stub"` (where `tests/test_server.py`'s `setUpModule()` starts the local stub and sets temporary `TURSO_*` vars only for that process).
- **Non-fail-fast execution**: Failures, missing binaries (`FileNotFoundError`), or 600s timeouts in `run()` do not abort subsequent suites; all configured checks execute and are reported together in the final summary.
- **JS syntax check behavior**:
  - `js_syntax()` checks `not bad and bool(files)`, so an empty `js/*.js` glob fails rather than silently passing.
  - Files are wrapped in `new Function(...)`, which validates classic script syntax (matching GitaSaarthi's browser-loaded `js/*.js` scripts) rather than ES module syntax.
- **Turso stub coverage scope**: `python_test_runs()` explicitly re-runs `tests/test_server.py` against `turso-stub` (all `tests/test_*.py` suites run under the default SQLite pass).
- **Module-level `results` list**: `results` is appended to in place at module scope, assuming one `main()` invocation per process.
- **CLI flag handling**: Only `"--e2e" in sys.argv[1:]` is checked; unrecognized flags are ignored without error.

## Related Tests
Verified in `tests/test_check.py` (72 lines):
- **`ServerSuiteEnvTest.test_sqlite_run_ignores_turso_env_from_the_shell`** (lines 25–35): Runs two `tests.test_server.ServerTest` cases in a subprocess with `GITASAARTHI_TEST_BACKEND` removed and `TURSO_DATABASE_URL` pointed at a closed local port (`127.0.0.1:<closed_port>`) plus a dummy `TURSO_AUTH_TOKEN`, confirming exit code `0` and no `"Turso"` output on stderr.
- **`CheckCommandsTest.test_every_python_suite_runs`** (lines 42–48): Calls `check.python_test_runs()` and verifies every `tests/test_*.py` file on disk is included in the scheduled commands.
- **`CheckCommandsTest.test_server_suite_runs_on_both_backends_and_sqlite_run_drops_turso_env`** (lines 50–58): Verifies `test_server.py` is scheduled for both `""` (SQLite) and `"turso-stub"`, and asserts `check.child_env(env_fn, base=leak)` drops leaked `TURSO_DATABASE_URL` and `TURSO_AUTH_TOKEN` for every run.
- **`VercelRegionTest.test_function_region_is_pinned`** (lines 61–68): Validates that `vercel.json` pins `regions` to a single region matching `^[a-z]{3}\d$`.
