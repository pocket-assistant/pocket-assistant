# lib/runtime — the guest, its context, the proxy

- `runtime_layout.dart` owns every path and the readiness check (proot, loader, talloc, shmem, rootfs, pi). Nothing else guesses a path into the rootfs.
- `runtime_installer.dart` copies assets, wipes the partial rootfs before retrying, extracts, installs Pi, writes DNS and smoke-tests. A failed install must leave a state the next attempt can start from.
- `proot_runtime.dart` owns argv and env; `runtime_dns.dart` writes `resolv.conf`. Do not add a second place that builds proot arguments.
- `pi_context.dart` renders the guest's `AGENTS.md` on **every** build: `agentRules` first, memory only when memory is on. The app marker means "ours"; a user's own file without the marker is left byte-identical. The core extensions are written every build; memory, devtools and perf only when their switch is on. A new tool needs three things: the extension, the allowlist entry in `harness_factory.buildPiArgs`, and a line in `site/`.
- `provider_proxy.dart` is one loopback credential proxy for the whole app. Harnesses borrow it and never start or stop it, so a run that ends cannot leave another process pointing at a dead port.
- `credential_proxy.dart` logs status, `headersMs`, prompt/completion/cached tokens — never prompt text or a key. The one request mutation is `stream_options.include_usage` on streaming chat bodies.
- `lib/memory/` and `lib/skills/` own the app stores; `PiContextWriter` renders them into the guest. Store revisions are part of the harness signature, so a memory or skill change restarts Pi before the next turn. Built-in system skills (`home-layout`, `home-design`, `home-question`, `harness-guide`) are `Skill.system`: always written, no switch in the UI.
- `lib/audit/` writes every tool call to `calls.jsonl` where the guest reads it (redacted, bounded); `lib/perf/` writes `perf.jsonl`.
- Perf only exists behind Developer Tools: `PerfLog` and the deep trace write nothing when it is off.
