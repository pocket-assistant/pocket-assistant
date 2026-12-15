# Home as an A2UI surface

Shipped in 0.7.0. Home is one A2UI v1.0 surface, rendered by the app with a
Pocket catalog. The header (menu, Chief) and the tab bar stay app chrome; every
card below them was composed by the agent.

## The path

```
agent ── render_home tool ──► /workspace/.pocket/home.json
                                     │ polled every 2s (FNV-1a hash)
                                     │ read on load / resume
                                     ▼
                             HomeController (bounds + pins ids)
                                     │
                                     ▼
                       SurfaceHost ── Pocket catalog ── Pd tokens
```

- `lib/a2ui/pocket_catalog.dart` is the only catalog the Home surface may use.
  Its id is `https://pocketassistant.app/a2ui/home.json`.
- `lib/a2ui/home_controller.dart` reads the file, caps it at 256 KB / 100
  messages, and rewrites `surfaceId` to `home` and `catalogId` to the Pocket id.
  The guest writes the file, so those are app decisions, not the agent's.
  `reloadIfChanged()` polls it every 2 seconds and reloads only when the
  32-bit FNV-1a hash of its bytes changes; `load()` rereads on launch, resume
  and Home tab selection.
- `dismissAnsweredQuestion(sourceComponentId)` walks from the tapped component
  up to its `QuestionCard` and drops the card with every reference, so an
  answered question leaves the rendered board at once while the file stays
  untouched.
- `lib/a2ui/surface_host.dart` applies the envelopes. A new board gets a fresh
  processor; replaying `createSurface` into a live surface is not an update.
- `lib/screens/home_screen.dart` owns the page padding, the scroll, the empty
  state, and the date. If there is no board, it says so and offers Chat.

## The catalog

Only these components exist. The agent cannot set a colour, font, radius or raw
pixel size.

| Component | Props | Rendering |
|---|---|---|
| `Column` / `Row` | children, gap 8/12/16/24, justify, align, weight | flex with the design gap |
| `List` | children, direction, gap, align, weight | vertical or horizontal flex |
| `Card` | child, tone surface/sand | 16 radius, hairline, 16 padding, no elevation |
| `QuestionCard` | question, choices, primary, dismiss, label, pill | the white asking card, kicker, pill and action row |
| `Text` | text, variant display/title/heading/body/label/caption, tone ink/muted/faint | Inter scale; label is uppercase 9.5 |
| `Pill` | text, tone accent/neutral/green | 9.5 uppercase, accentSoft or liveSoft |
| `WeatherIcon` | condition clear/partly/cloudy/rain/snow/storm/fog, size medium/large, weight | condition icon, 28px (medium) or 64px (large) |
| `Choice` | title, subtitle, value, selected, action | radio row, accent selected |
| `Button` | child, variant primary/borderless, action | accent filled or text-only |
| `Divider`, `Icon`, `Image` | basic schemas; Image is https only | Pd hairline, fixed icon set, rounded image |

The catalog reuses the basic schemas for `Divider`, `Icon` and `Image`, and the
basic catalog's functions and `$defs`. Custom schemas use `json_schema_builder`
and reference `common_types.json` for `Child`, `ChildList`, `Action` and
`DynamicString`.

## Actions

An A2UI v1.0 action is `{"event":{"name":"...","context":{...}}}`, not a bare
`name`. Every Home action that should reach Chat carries the exact message:

```json
{"event":{"name":"choose","context":{"prompt":"Ask Dana if 10:30 works."}}}
```

For every action except `dismiss_home`, `Shell._onHomeAction` first calls
`HomeController.dismissAnsweredQuestion(action.sourceComponentId)`, removing
the card that raised it from the render. It then switches to Chat and sends
`context.prompt` as a visible user turn; a bare action without a prompt becomes
`From Home: <name>`. The one special action is
`{"event":{"name":"dismiss_home"}}`: it clears the board and snoozes the
proactive loop for one interval without waking the model.

## How the agent writes it

`lib/runtime/pi_context.dart` writes `pocket-home.ts` into Pi's extensions on
every harness build. It registers `render_home`, normalizes the surface and
catalog ids, rejects a board over 200 KB, and writes `home.json` atomically
enough for this use. The `render_home` tool is in Pi's `--tools` allowlist
always. `home-layout` carries the component table and examples; `home-design`
carries the hierarchy, spacing, card, color and density rules; `home-question`
carries the one-question contract. All three are **system skills**: always
written to the guest, never switchable in the Skills screen. The design contract
is not a preference.

The proactive loop uses the same tool. In the app it borrows a warm worker
from the shared pool that starts a fresh session per run (`new_session`); the WorkManager
isolate has no pool and cold-starts its own read-only Pi with the named
`pocket-proactive` session. Either path writes the same file, and Home picks it
up on the 2-second poll or when the controller reloads after the run.

## Seeing the board

`lib/a2ui/home_preview.dart` captures the real painted `RepaintBoundary` to
`workspace/.pocket/home.png` (with `home.png.meta.json` alongside) after Home
loads. The `pocket-preview.ts` extension exposes `preview_home`, which asks the
app for a capture through `preview-request.json`, waits for the matching meta id,
and returns the PNG as an image plus its path and capture time.
The agent can then judge hierarchy, spacing, wrapping and empty space from the
actual dashboard rather than from its JSON.

A second copy of the board is painted behind the tab stack, so the preview is
fresh even when Chat is open and Home is offstage. The app polls `home.json`
every two seconds; every change repaints the hidden copy and rewrites the PNG.

This is the 2026 visual-feedback pattern used by agent design tools: render the
real surface, screenshot it, feed it back. Web-only tools (Onlook, Magic MCP,
tweakcn) do not fit a Flutter A2UI surface; A2UI plus the app's `Pd` tokens is
the native equivalent.

## Limits and tests

- Invalid or oversized content leaves the previous board in place. If there is
  no previous board, Home shows the empty state.
- Nested cards, raw style props, unknown components and non-https images do not
  render.
- `test/pocket_catalog_test.dart` renders the date, weather-style card, question
  card and a button action through the Pocket catalog.
- `test/home_controller_test.dart` covers id pinning and a corrupt file.
- `test/app_test.dart` covers the shell and the Home empty state.