# Skills and memory — scope

> Status: built; the original v1 shipped in 0.5.0. The add/edit memory sheet,
> custom skill editor and Browse screen use the existing sheet/list patterns.
> The bundled
> catalogue is twelve skills: four system skills (always on, locked) —
> home-layout, home-design, home-question, harness-guide — and eight bundled
> skills — morning-brief, flight-finder, code-review, expense-report,
> meeting-prep, inbox-triage, research-brief, weekly-review. The "40+" copy is
> not used.

Source of truth for the screens: Figma `gwIcJDLk8EckJ6mUgfL8dt`, page “Screens”,
frames `44:2 Memory` and `44:72 Skills`. Both are 384×832 and use the existing
`Pd` tokens, so they should be built with the same card/list/header patterns as
Settings and Connectors.

## What the design actually contains

**Memory** (frame 44:2)

- Header: “Memory” / “what Chief keeps between conversations”.
- Intro: “Chief saves what you tell it, not what it guesses. Tap a line to edit it
  or make Chief forget it.”
- Toggle “Remember across chats”, subtitle “Off means every chat starts fresh.”
- Search field, then grouped rows: `ABOUT YOU · 4`, `PROJECTS · 2`.
- Each row: the fact, then provenance (“from Chat · 2 Dec”, “from Settings · 28
  Nov”, “from Tasks · 9 Dec”), and a chevron.
- Footer: “Forget everything” in accent.
- No add button, no edit sheet, no empty state, no confirmation dialog.

**Skills** (frame 44:72)

- Header: “Skills” / “what Chief knows how to do”, with a `+` action.
- Intro: “Skills are instructions Chief loads when a task calls for them. Switch
  one off and Chief stops reaching for it.”
- `ON · 3`: Morning brief, Flight finder, Code review. Each has a tinted icon
  badge, name, description, and a switch.
- `OFF · 1`: Expense report.
- “Browse skills” row with “40+ skills” and a chevron.
- No Browse screen, no skill detail, no create/edit screen, no empty state.

The built screens follow these frames: `MemoryScreen` adds the edit/add sheet
and confirmation dialog, and `SkillsScreen` adds a `BUILT IN` section for the
locked system skills, a `BrowseSkillsScreen` and a custom skill editor. Those
four surfaces reuse the existing sheet/dialog style rather than a new visual
language.

## What Pi already gives us

Pi 1.8.0 is already the right substrate; neither feature needs a new runtime.

- **Skills are native.** Pi implements the Agent Skills spec: a directory with
  `SKILL.md` (name + description frontmatter) under `~/.pi/agent/skills/` is
  advertised by name/description at startup and the full body is loaded only when
  the task matches. Malformed files are skipped. This is exactly the design's
  on/off list, and scripts/references can live beside `SKILL.md`.
- **Memory has a native injection point.** Pi reads context files from the agent
  directory; `<agent-dir>/AGENTS.md` applies across every working directory and
  is read at process start. The app can generate it from its own memory store.
- **The agent can write memory with a small Pi extension.** Pi loads TypeScript
  extensions from `~/.pi/agent/extensions/` and `pi.registerTool()` adds a tool the
  model can call. The app already writes files into the guest at launch, so
  shipping one small extension is less work than running an MCP server.
- **Pi sessions are not the memory feature.** Pi's session history and compaction
  are per-chat; the design is cross-chat, user-visible, editable facts. Keep the
  two separate.

## Architecture (as built)

Two app-owned stores, one generated guest context, one tiny Pi extension.

```
app support dir                         guest (rootfs, rewritten at launch)
  memory.json   ── render ────────────►  /root/.pi/agent/AGENTS.md
  skills.json   ── copy enabled ──────►  /root/.pi/agent/skills/pocket/<name>/SKILL.md
  memory inbox  ◄── append ────────────  /root/.pi/agent/extensions/pocket-memory.ts
```

- `MemoryStore` (ChangeNotifier) owns the canonical entries. Fields:
  `id`, `text`, `kind` (`about` | `project`, exposed as `category` by the
  extension tool), `source` (`chat` | `settings` | `tasks` | `improvement`),
  `createdAt`, `updatedAt`, and `rememberAcrossChats` for the global toggle.
  Atomic JSON
  writes, corrupt file loads empty, same style as `ChatStore`.
- `SkillStore` owns the catalogue, the enabled set, and custom skills. A bundled
  skill is metadata + a `SKILL.md` body; a custom skill is the same shape the user
  creates in the app.
- `PiContextWriter.write` (called from `buildHarness` after the runtime is
  known ready) writes:
  - `AGENTS.md` with the app's operating rules on every build. When “Remember
    across chats” is on it also appends the “What you remember” section and the
    instruction to call the memory tool when the user states a durable fact;
    when off it writes the rules only.
  - `skills/pocket/<name>/SKILL.md` for enabled skills plus the system skills. Clear
    the app's generated skills directory first so a disabled or deleted skill
    cannot linger.
  - The memory extension (`remember` and `recall`), only when memory is on.
- **Memory capture (built):** the extension registers `remember` with parameters
  `{text, category}`, appends one JSON line to a workspace inbox, and returns the
  saved text. Chat drains the inbox when a turn settles and on app resume (and
  the Memory screen drains it on open), validates/dedupes, stamps `source: chat`
  and the date, and saves the canonical store. The extension never rewrites the
  canonical file, so a malformed write costs one line, not the memory.
- **Skills capture:** the agent does not need a tool. Pi discovers the generated
  `SKILL.md` files. The app's `+` creates a custom skill from the UI.
- **Applying changes (built):** Pi reads AGENTS.md and the skill list once per
  process. `ChatScreen._harnessSignature` includes `MemoryStore.revision` and
  `SkillStore.revision`, so `_resolveIfChanged` rebuilds the harness before the
  next send when memory or skills change. MCP has its own restart path:
  `_syncMcp` restarts when the config changed and `AgentMcp.refreshIfNeeded`
  restarts before a send when sessions are close to expiry. Do not restart
  mid-turn.

### Why an extension over the alternatives

| Capture path | Effort | Risk |
|---|---|---|
| Pi extension + inbox (recommended) | ~1–2 days | one small TS file to keep compatible with Pi |
| App-side MCP server | ~2–3 days | must implement streamable HTTP MCP + per-launch token; standard, but more moving parts |
| File protocol via `AGENTS.md` instructions | ~1 day | the model writes the canonical file; one bad write can corrupt memory |
| No capture, manual entries only | ~0 | the design's “Chief saves what you tell it” is missing |

The extension is the smallest path that keeps the app as the source of truth and
does not invent a second protocol. If Pi extensions turn out to be too unstable,
fall back to the MCP server; the UI and stores do not change.

## Screens and interactions

**Memory** (matches 44:2)

- List with `ABOUT YOU` and `PROJECTS` sections, newest first in each.
- Search filters text and provenance locally.
- Tap a row opens a sheet: editable fact, category, provenance (read-only),
  Delete. This is the missing detail surface; use the existing dialog/sheet style.
- Add: a `+` in the header (parity with Skills) opens the same sheet empty.
  This is an addition to the design; the design only implies editing.
- “Forget everything” asks for confirmation, then clears the store; the next
  harness build rewrites the guest `AGENTS.md` so the next process starts clean.
- Toggle off: keep the entries, stop injecting them and stop capture. The copy
  “every chat starts fresh” is about the prompt, not about deleting the list.
- Empty state: one sentence and the add action.

**Skills** (matches 44:72)

- `ON` and `OFF` sections, switches, tinted badges. Toggle writes the enabled set
  and the guest skills directory.
- `+` opens the custom skill editor: name, description, instructions. Validate
  the Agent Skills rules (lowercase/hyphen name ≤64, description ≤1024) before
  writing; show the same validation as an inline error.
- Browse skills: a list of the bundled catalogue with descriptions and switches.
  This screen does not exist in Figma; the Skills page style is enough. The
  Browse row shows the actual catalogue count instead of “40+ skills”.
- Tapping an existing custom skill opens the editor; bundled skills are
  read-only except for their switch.
- Empty state: “No skills yet” plus Browse.

Both screens are real routes from the drawer (`_openMemory` and
`_openSkills` in `AppDrawer`). They are app chrome, not agent-composed, like
Settings and Connectors.

## Content: where skills come from

- **Shipped:** twelve bundled skills defined in `bundledSkills` in
  `lib/skills/skill_store.dart` (four system, three on by default, five off by
  default), written as real `SKILL.md` files by `PiContextWriter`. The
  design's “40+” is still content work, not code.
- **Not built:** a reviewed subset of the Pi/Anthropic skill collections,
  vendored at build time. Do not download arbitrary skills at runtime: a skill
  is executable instructions plus optional scripts, and the rootfs is the only
  boundary today.
- Custom skills are instructions only. Bundled skills can carry scripts and
  references; a file picker in the custom form is not built.

## Security and limits

- Memory is sensitive. The app-private JSON is not encrypted (the Keystore path is
  only for the provider key); say so in the UI if that matters. The rendered
  `AGENTS.md` is readable by the guest, which is the point.
- The guest can edit generated files during a session. The app overwrites them at
  the next launch; a prompt-injected write can affect the current session only.
  The approval gate is the real fix, not file permissions.
- Memory injection is capped at 80 entries / 4000 characters (`MemoryStore`);
  a cap on the number of enabled skills is not built. The UI can hold more than
  the prompt does.
- The memory extension and generated files live under the rootfs; a runtime
  reinstall wipes them, and the next harness build writes them again. The stores
  live in app support, so nothing the user wrote is lost.

## Milestones: shipped and remaining

1. **Stores + renderer — built.** Memory/skills JSON, `PiContextWriter`, tests
   for load/save/corrupt/AGENTS.md/skills filtering
   (`memory_store_test.dart`, `skill_store_test.dart`, `pi_context_test.dart`).
2. **Memory screen — built.** List, search, toggle, edit sheet, add, forget
   (`MemoryScreen`).
3. **Skills screen + browse + custom editor — built.** List, switches,
   validation, bundled content wiring (`SkillsScreen`, `BrowseSkillsScreen`).
4. **Capture — built.** Pi extension (`remember` and `recall`), inbox drain on
   settle and app resume, dedupe, revision restart in Chat.
5. **Content + polish — partly built.** Twelve bundled skills and empty states
   are in; more catalogue content beyond the twelve is not built.

## Decisions and what remains

1. Capture path: the Pi extension plus inbox is built; the MCP fallback was not
   needed.
2. The add/edit memory sheet, custom skill editor and Browse screen are built
   beyond the original Figma frames.
3. Catalogue size: twelve skills ship (four system) and the “40+” copy is not
   used. Whether to grow the catalogue toward a larger launch count remains
   open.
4. Memory stays plaintext in app support. Whether it needs Keystore/file
   encryption is still open.
5. The agent can add and recall memories but has no direct delete or update
   tool; the user edits and deletes in the UI. Improvement proposals can
   auto-apply memory updates and stage memory removals and custom-skill changes
   for Chat approval via `resolve_improvement`; system and bundled skills are
   never editable. Whether the agent itself should get delete/update remains
   open.
6. Injected memory is capped at 80 entries / 4000 characters
   (`MemoryStore`). A cap on the number of enabled skills in the prompt is not
   built.
