# Skills and memory — scope

> Status: v1 implemented and shipped in 0.5.0. The four undesigned surfaces use
> the existing sheet/list patterns. The bundled catalogue is eight skills; the
> "40+" copy is not used until there is content to back it.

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

The two screens are enough for the list/toggle experience. Four surfaces still
need a design decision: memory edit, add memory, browse skills, create a custom
skill. I would reuse the existing sheet/dialog style rather than add new visual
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

## Proposed architecture

Two app-owned stores, one generated guest context, one tiny Pi extension.

```
app support dir                         guest (rootfs, rewritten at launch)
  memory.json   ── render ────────────►  /root/.pi/agent/AGENTS.md
  skills.json   ── copy enabled ──────►  /root/.pi/agent/skills/<name>/SKILL.md
  memory inbox  ◄── append ────────────  /root/.pi/agent/extensions/pocket-memory.ts
```

- `MemoryStore` (ChangeNotifier) owns the canonical entries. Fields:
  `id`, `text`, `category` (`about` | `project`), `source` (`chat` | `settings` |
  `tasks`), `createdAt`, `updatedAt`, and a `remember` bool for the global toggle.
  Atomic JSON writes, corrupt file loads empty, same style as `ChatStore`.
- `SkillStore` owns the catalogue, the enabled set, and custom skills. A bundled
  skill is metadata + a `SKILL.md` body; a custom skill is the same shape the user
  creates in the app.
- A `PiContext` writer (extend `PiConfig`, called from `buildHarness` after the
  runtime is known ready) writes:
  - `AGENTS.md` containing a “What you remember” section and the instruction to
    call the memory tool when the user states a durable fact. Omit it when
    “Remember across chats” is off.
  - `skills/<name>/SKILL.md` for enabled skills only. Clear the generated skills
    directory first so a disabled or deleted skill cannot linger.
  - The memory extension, when memory is on.
- **Memory capture:** the extension registers `remember` with parameters
  `{text, category}`, appends one JSON line to a workspace inbox, and returns the
  saved text. Chat drains the inbox when a turn settles (and on app resume),
  validates/dedupes, stamps `source: chat` and the date, and saves the canonical
  store. The extension never rewrites the canonical file, so a malformed write
  costs one line, not the memory.
- **Skills capture:** the agent does not need a tool. Pi discovers the generated
  `SKILL.md` files. The app's `+` creates a custom skill from the UI.
- **Applying changes:** Pi reads AGENTS.md and the skill list once per process.
  Chat already restarts Pi for MCP expiry; reuse that: stores expose a revision,
  and `_send` restarts the harness before the turn when memory/skills changed.
  Do not restart while busy.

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
- “Forget everything” asks for confirmation, then clears the store and rewrites
  the guest `AGENTS.md` so the next process starts clean.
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
  “40+ skills” number must match what is actually bundled or be changed.
- Tapping an existing custom skill opens the editor; bundled skills are
  read-only except for their switch.
- Empty state: “No skills yet” plus Browse.

Both screens live behind the drawer items that currently call `_soon`. They are
app chrome, not agent-composed, like Settings and Connectors.

## Content: where skills come from

- **v1:** bundle a small curated pack (6–10) with attribution, written as real
  `SKILL.md` files in `assets/skills/`. Start with the four in the design
  (Morning brief, Flight finder, Code review, Expense report) plus a few safe
  general ones. The design's “40+” is content work, not code.
- **Later:** a reviewed subset of the Pi/Anthropic skill collections, vendored at
  build time. Do not download arbitrary skills at runtime: a skill is executable
  instructions plus optional scripts, and the rootfs is the only boundary today.
- Custom skills are instructions only for v1. Bundled skills may carry scripts
  and references; the custom form can grow a file picker later.

## Security and limits

- Memory is sensitive. The app-private JSON is not encrypted (the Keystore path is
  only for the provider key); say so in the UI if that matters. The rendered
  `AGENTS.md` is readable by the guest, which is the point.
- The guest can edit generated files during a session. The app overwrites them at
  the next launch; a prompt-injected write can affect the current session only.
  The approval gate is the real fix, not file permissions.
- Cap the injected memory (e.g. 80 entries or 4k characters) and the number of
  enabled skills (e.g. 12) so the system prompt stays useful. The UI can hold more
  than the prompt does.
- The memory extension and generated files live under the rootfs; a runtime
  reinstall wipes them, and the next harness build writes them again. The stores
  live in app support, so nothing the user wrote is lost.

## Milestones

1. **Stores + renderer** (1–2 days): memory/skills JSON, PiContext writer, tests
   for load/save/corrupt/AGENTS.md/skills filtering.
2. **Memory screen** (1 day): list, search, toggle, edit sheet, add, forget.
3. **Skills screen + browse + custom editor** (2 days): list, switches, validation,
   bundled content wiring.
4. **Capture** (1–2 days): Pi extension, inbox drain on settle, dedupe, revision
   restart in Chat.
5. **Content + polish** (1 day): 6–10 skills, empty states, visual pass against
   Figma.

A lean first cut (Memory screen + built-in Skills toggles, no agent capture or
custom skills) is about 3 days and proves the surfaces.

## Decisions needed before code

1. Approve the Pi-extension capture path, or choose the MCP server.
2. Approve extending the design for add/edit/browse/create; or design those
   frames first.
3. How many skills ship in v1, and whether “40+” is a launch promise.
4. Memory storage plaintext in app support: acceptable, or does it need the
   Keystore/file encryption?
5. Does the agent get to delete or update memories, or only add (the user deletes
   in the UI)? Recommend add-only in v1.
6. How many memories/skills before the injected context is capped.
