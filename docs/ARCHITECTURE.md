# Architecture

Nothing below is implemented. This page records what has been decided, so the scaffold
does not have to imply more than it is, and what has not been decided, so nobody guesses.

## Decided

| Decision | Value | Why |
|---|---|---|
| Framework | Flutter (Dart), single codebase | One UI for both platforms; native platform channels stay available for whatever the agent needs |
| Bundle / application id | `app.pocketassistant` on both platforms | One identifier to reason about; no legacy id to upgrade over |
| Device families | One universal iOS app covering iPhone and iPad | iPadOS is a distinct operating system and a distinct product target, but it is one binary and one store listing |
| Minimum versions | Android 17 (API 37), iOS/iPadOS 26 | Only modern devices are in scope; no compatibility branches for older OS releases |
| iOS builds | Out of scope for now, project kept in-tree | The Xcode project is generated and versioned so enabling it is a build, not a migration |

## Not decided

1. **Where the agent runs.** In-app native loop, a Linux userland on the device, or a
   workspace on a server the user controls (the optional add-on). Everything else waits
   on this.
2. **What the agent is.** Reusing Pi, or a harness we write. This decides whether a Linux
   userland is needed at all.
3. **Background execution.** Android wants a foreground service with a visible
   notification; iOS gives no equivalent and suspends aggressively. An always-on promise
   cannot be the same promise on both platforms.
4. **Credentials.** Where the model key lives, and whether the agent's own process can ever
   read it.
5. **Tool surface.** What the agent may do to the device, and how those actions are
   surfaced and approved.

## Absent on purpose

State management, routing, dependency injection, theming, networking, model providers,
persistence, permissions, background services, and any platform channel. Each is a
decision, and the decision above (1) constrains all of them.
