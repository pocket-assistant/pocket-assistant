# Architecture

Decisions taken and the questions still open. If it is not in this file, it is not
decided — and the "not decided" list is the reason nothing here overstates itself.

## Platform

| Decision | Value | Why |
|---|---|---|
| Framework | Flutter (Dart), single codebase | One UI for both platforms; platform channels stay available for whatever the agent needs |
| Bundle / application id | `app.pocketassistant` on both platforms | One identifier to reason about; no legacy id to upgrade over |
| Device families | One universal iOS app covering iPhone and iPad | iPadOS is a distinct OS and a distinct product target, but one binary and one store listing |
| Minimum versions | Android 17 (API 37), iOS/iPadOS 26 | Only modern devices are in scope; no compatibility branches for older releases |
| iOS builds | Out of scope for now, project kept in-tree | Enabling it should be a build, not a migration |

## The runtime

The agent runs **on the phone**, in a Linux userland, with **no virtual machine**.

| Piece | What it is | Why |
|---|---|---|
| PRoot | ptrace-based path translator, termux build | No hypervisor, no KVM, no user namespaces — which is why it runs on a stock Samsung phone where an AVF guest cannot |
| Rootfs | `ubuntu-base 24.04.3` (glibc) | Pi is linked against `/lib/ld-linux-aarch64.so.1`. Alpine is musl, so Pi does not start there at all. A fact about the artefact, not a taste |
| Pi | single-file Bun executable, bundled per release | A first-run download depends on a URL that can move, on a device that should work offline |
| Checksums | `runtime/pins.json` | Verified at fetch time *and* install time. A runtime built from a swapped binary is worse than one that refused to build |

`ProotRuntime` builds the argv (`-0`, `-r rootfs`, `-b /dev /proc /sys`, `-w /root`),
`RuntimeLayout` owns where each artefact lives and what counts as ready, and
`isReady` is the only place allowed to decide whether the app may claim an agent.

## The agent boundary

`AgentHarness` is the only seam between the app and Pi: status label, text deltas,
settled, failed. `RpcHarness` speaks Pi's RPC mode (JSONL on stdin/stdout, `prompt`
in, `message_update` / `agent_settled` out) and ignores every record it does not
need — a client that renders every event starts rendering tool calls, and Chat is
not allowed to show those.

## The screens

- **Home** is agent-composed: an A2UI v1.0 surface (`a2ui_flutter`), updated by tool
  calls. The app renders; the agent decides what is there.
- **Chat** is one persistent session: a status line while it works, then the final
  answer. No tool cards, ever.
- **Tasks** is shared: the agent files, the user completes.
- **Drawer** is the user's authority: Memory, Skills, Schedules, Connectors, Settings,
  About. None of it is agent-driven.

## Not decided

1. **Where approvals appear.** Chat is status-then-answer, so a gate that needs a
   decision has nowhere to live yet. Options: modal interruption, a card above the
   composer, or gating through Home's `question` card only. This blocks Chat's next
   step.
2. **Packaging the runtime in the APK.** Bundled assets versus first-run extraction;
   affects install size and first-launch time.
3. **The Pipedream token service.** Which host, and what authenticates the app to it.
4. **Background execution.** Android wants a foreground service with a visible
   notification; iOS has no equivalent. An always-on promise cannot be the same promise
   on both platforms.

## Absent on purpose

State management beyond `ChangeNotifier`, routing beyond a three-tab index, DI,
localisation, dark mode, and any platform channel. Each is a decision, and the runtime
above constrains all of them.
