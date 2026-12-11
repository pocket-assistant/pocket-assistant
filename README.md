# Pocket Assistant

An agent that lives on your phone. Android today; the iOS project is in-tree but not
built.

**Handbook:** <https://pocket-assistant.github.io/pocket-assistant/> — architecture,
harness, Home, proactive loop, connectors, releases, development and troubleshooting.
The same chapters ship in the APK and are readable by the agent through `read_docs`.

Pi, the agent, runs **on the device** inside a PRoot Ubuntu rootfs, reached over Pi's
RPC mode. No virtual machine, no server, no network round trip to a box you own: the
phone is the computer.

## How it fits together

```
Flutter app ── RpcHarness ──stdin/stdout JSONL──> PRoot ──> Pi ──> provider
      │                                            │
      │                                            └── /workspace  (host bind mount)
      └── CredentialProxy 127.0.0.1:port  ── the provider key lives here, not in the guest
```

- **Home** is agent-composed: an A2UI v1.0 surface the agent writes with tool calls.
  Codemode runs in `only` mode, so every tool is a `tools.*` call inside a script.
- **Chat** is one persistent session: a status line while the agent works, then the
  final answer. Tool calls never render there.
- **Tasks** is shared: the agent files work, the user completes it.
- **Drawer** is the user's authority: Settings, providers, memory, connectors.

## Repository layout

| Path | What it is |
|---|---|
| `lib/agent/` | The harness seam (`AgentHarness`), the RPC client, the conversation model, the persisted transcript, the background service bridge |
| `lib/a2ui/` | The Pocket Home catalog, the Home surface host, and the board file reader |
| `lib/proactive/` | Day context (calendar, weather), the proactive store/runner/controller |
| `lib/runtime/` | PRoot runtime: layout and readiness, installer, DNS, argv/env, and the credential proxy |
| `lib/screens/` | Home, Chat, Tasks, Proactivity, Settings, Providers |
| `lib/settings/` | Provider selection, the Keystore-held key, the live model catalogue |
| `android/` | Kotlin: runtime channel, background service, asset plumbing |
| `tool/` | `fetch_runtime.sh`, `bundle_runtime.sh`, `verify_runtime.sh` |
| `runtime/` | `pins.json` — the checksums the runtime is assembled from |
| `docs/` | `ARCHITECTURE.md`: decisions taken and the questions still open |

## Building

Requires Flutter 3.47.2, Android platform 37, and — for a *functional* build — the
runtime payload, which is gitignored because it is ~150 MB of third-party binaries:

```sh
bash ./tool/fetch_runtime.sh /tmp/rt      # download + verify (python3, patchelf, dpkg-deb/bsdtar)
bash ./tool/bundle_runtime.sh /tmp/rt     # into jniLibs + assets, and verify the ELF layout
flutter build apk --release
```

Without those two scripts the app still builds and launches: Chat simply says the
runtime is not installed and uses the fake harness. That is deliberate — a silent
fake that looks real would be the worst outcome available.

## The runtime rules that are load-bearing

Each of these was a device failure, not a theory:

- **jniLibs for anything executable.** Android only executes from `nativeLibraryDir`,
  and only for files shipped as `jniLibs/*.so`. `proot` ships as `libproot.so`; so do
  its loaders. `useLegacyPackaging = true` and `keepDebugSymbols` are what let them
  extract there at all.
- **`libtalloc.so` and `libandroid-shmem.so` beside it**, with proot's `DT_NEEDED`
  retargeted to `libtalloc.so`: the termux build points at a prefix that does not
  exist in our app. `loader32` is intentionally not shipped — it is 32-bit, and
  arm64-v8a cannot load it.
- **`PROOT_LOADER`, `LD_LIBRARY_PATH`, `PROOT_TMP_DIR`, and a guest `PATH`.** Without
  the PATH the runtime works and every command inside says `not found`.
- **Absolute symlinks rewritten relative to the rootfs root**, with an escape guard:
  toybox `tar` rejects any link whose resolved target leaves the destination, and an
  Ubuntu rootfs is full of them. Resolving against the *host* path silently climbs
  out of the tree, which is how this shipped once.
- **`--hard-dereference` when tarring the rootfs**: Android denies `link()` inside
  app data, so the Ubuntu base image's hard links (perl, gunzip) cannot be created.
- **Assets must not be re-encoded**: aapt2 decompressed `rootfs.tar.gz` into
  `rootfs.tar` and dropped the extension. The archive is `rootfs.bin` and
  `androidResources.noCompress` covers it.

`tool/verify_runtime.sh` checks the shipped jniLibs (NEEDED, AArch64, 16 KB `PT_LOAD`).

## Credentials

The provider key lives in the Android Keystore and never enters the guest. Pi is
pointed at a loopback proxy (`CredentialProxy`) with a placeholder key; the app adds
the real `Authorization` header as the request leaves. PRoot leaves the guest on the
phone's network stack, which is what makes `127.0.0.1` work — and why the guest still
has general network access, which is the open question in `docs/ARCHITECTURE.md`.

## Tests

```sh
flutter analyze --fatal-infos   # CI gate; infos are fatal
flutter test                    # 42 tests, no device or runtime needed
```

Widget tests inject `settingsOverride` and a harness; nothing in the suite needs a
phone, and nothing in it pretends to test the device path.

## Status

Working on a physical device (Galaxy S26 Ultra, Android 17), and these are measured
rather than believed:

- **A tool call through codemode `only`.** Asked for the kernel version, the model
  wrote a script that called `tools.bash`, and the answer contained
  `6.12.69-android16-...` — the phone's own kernel, from inside the rootfs. That one
  string proves the script lane, the tool bridge, and the guest in a single value.
- **The provider credential never enters the guest.** The turn above was served
  through the loopback proxy with a placeholder key in the environment.
- Persisted transcript and Pi session, and a foreground service while a turn is in
  flight.

- **A connected app reaches the agent under its own name.** Nango holds the
  authorization, the app mints one agent session per integration with its tools
  pinned, and writes `~/.pi/agent/mcp.json` inside the guest — so the model reaches for
  `mcp__github__*`, not a Nango tool. Measured by asking the agent what it can see,
  after connecting GitHub through the catalogue.

Not yet: the approval gate, an egress policy for the guest, and iOS.

## License

Apache-2.0. See [LICENSE](LICENSE).
