# Agent guidance

## Project overview

This project manages temporary DNS pins for Antigravity and native Gemini on macOS. The current Antigravity implementation is AG DNS v3. Read the root README and, for Gemini work, `gemini_unlocker/README.md` before changing behavior.

- `ag_dns.py`: Antigravity DNS wire parsing, DoH discovery, TLS/API probes, route checks, hosts transactions, session ownership, watch loop, and regional-error log monitoring.
- `ag_unlocker_mac.sh`: interactive CLI wrapper, legacy argument handling, and privilege elevation.
- `Start Antigravity DNS.command`: Finder launcher for watch mode.
- `tests/test_dns.py`: offline Antigravity regression tests.
- `gemini_unlocker/`: portable Gemini implementation with its own Python engine, shell wrapper, Finder launchers, README, and tests.
- `archive/` and `ag_unlocker_mac.sh.before-2.26`: historical implementations; keep them out of current execution paths.
- Dated Markdown reports and diagnostic logs record past investigations. Treat their network results as historical observations.

## Development workflow

Use Python 3.10+ and the standard library; there is no dependency installation or build step. Live operation requires macOS system tools, including `/usr/bin/curl` with HTTP/2 support. Keep the shell wrappers beside their Python engines and preserve execution from directories other than the project root.

Run these checks from the project root for affected components:

```sh
bash -n ag_unlocker_mac.sh
bash -n 'Start Antigravity DNS.command'
python3 -m py_compile ag_dns.py
python3 -m unittest discover -s tests -v

bash -n gemini_unlocker/gemini_unlocker_mac.sh
bash -n 'gemini_unlocker/Start Gemini DNS.command'
bash -n 'gemini_unlocker/Recover Gemini DNS.command'
python3 -m py_compile gemini_unlocker/gemini_dns.py
python3 -m unittest discover -s gemini_unlocker/tests -v
```

Run both test suites when changing hosts handling, locking, or behavior shared by the engines. Gemini tests import the neighboring Antigravity engine to verify interoperability, but Gemini runtime code must remain standalone. Use targeted unittest coverage with temporary files and mocked network/system calls for behavioral changes.

## Implementation constraints

- Preserve unrelated hosts content, file metadata, atomic replacement, backups, and rejection of malformed managed blocks or symlinks.
- Keep Antigravity and Gemini managed blocks and session/watch state separate. Their short-lived hosts mutation lock is intentionally shared (`.ag-v3.lock`); preserve cross-manager coordination.
- Preserve session cancellation: recovery must prevent an in-flight discovery from reapplying pins, and an old session must not clear a newer session's pins.
- Withdraw unhealthy pins before rediscovery, validate the complete plan and routes before applying, and clean up owned pins on normal exit and handled termination signals.
- Keep bounded DNS parsing, CNAME validation, public IPv4 filtering, reference-address filtering, TLS certificate checks, and expected-peer validation intact.
- Store resolver bootstrap addresses in provider definitions; discover proxy IPs through DNS. Provider changes should include source and verification context in the relevant README or report.
- Treat successful transport probes as endpoint reachability only. They do not establish account eligibility, regional access, or successful generation. Gemini and Antigravity deliberately use different probe criteria; Gemini has no regional-error log switching.
- Current operation manages DNS pins only. Do not reintroduce archived binary/JavaScript patches, application signing, system route changes, or persistent watchdogs as incidental fixes.

## Validation and documentation

Default to offline validation. Do not use privileged watch/recover commands against the real system hosts file as routine tests. For isolated hosts checks, use an existing temporary file with `--hosts`; mock network calls where needed. The Antigravity wrapper supports `AG_NO_ELEVATE=1` for tests; the Gemini wrapper does not.

Follow existing Python indentation, descriptive names, standard-library patterns, and thin Bash wrappers with `set -eu`. Keep user-facing messages and README additions consistent with the existing Russian text. Update the relevant README when changing CLI options, providers, launch behavior, recovery, or limitations. Avoid editing generated caches, diagnostic logs, backups, and historical reports for unrelated tasks.
