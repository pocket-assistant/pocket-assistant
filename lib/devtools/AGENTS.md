# lib/devtools + lib/pocketd — the device API

- One loopback HTTP API (`PocketdServer`) with a token, exposed to the guest and to a desktop agent. Loopback may write; a tailnet caller needs `allowRemoteWrites`.
- Every call is audited without the token. Nothing logs a key, a prompt or a session token.
- `adb_bridge.dart` drives the adb payload bundled into the APK (pairing, connect, shell). It is the only route to the device; do not add a second one.
- Install a shell command only through a whitelisted route. `dumpsys` is a fixed list and only `gfxinfo` takes a package (`gfxinfo <pkg> framestats`).
- Perfetto runs in its own SELinux domain: it cannot create files in `/data/local/tmp` even though the shell user can. Write to `/data/misc/perfetto-traces`, fall back to `/data/local/tmp`, and report both commands if both are refused.
- `perf_deep` and `perf_report` are written into the extension only when Developer Tools is on; traces land in `workspace/.pocket/perf/` and are device-wide, not just this app.

Tests: `test/pocketd_test.dart`, `test/remote_adb_relay_test.dart`, `test/devtools_settings_test.dart`.
