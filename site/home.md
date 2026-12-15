# Home and A2UI

Home is not a screen the app designs. It is one A2UI v1.0 surface that the agent
composes, rendered with the app's own catalog and design tokens. The app supplies
the frame, the header, the tab bar, the action bridge and a screenshot; every
card below the header was written by Chief.

```
agent ── render_home ──> /workspace/.pocket/home.json
                                │  read on load, resume and every 2s
                                ▼
                        HomeController   bounds + pins ids
                                │
                                ▼
               SurfaceHost ── Pocket catalog ── Pd tokens
                                │
                                ▼
                        HomeScreen / HomePreviewSurface
```

The board is replaced, not patched. A run sends the complete surface; there is
no incremental editing API on Home.

## The Pocket catalog

`lib/a2ui/pocket_catalog.dart` is the only vocabulary Home may use. Its id is:

```
https://pocketassistant.app/a2ui/home.json
```

The catalog is a `CatalogImplementation` at protocol version 1.0. It reuses the
basic catalog's functions and definitions (`common_types.json` for `Child`,
`ChildList`, `Action` and `DynamicString`) and adds the Pocket components.

| Component | Props | What it renders |
|---|---|---|
| `Column` / `Row` | `children`, `gap` 8/12/16/24, `justify`, `align`, `weight` | flex layout with the design gap |
| `List` | `children`, `direction` vertical/horizontal, `gap`, `align`, `weight` | the same flex, with an explicit direction |
| `Card` | `child`, `tone` surface/sand | 16 radius, hairline border, 16 padding, no elevation |
| `QuestionCard` | `question`, `choices`, `primary`, `dismiss`, `label`, `pill` | the white asking card with kicker, pill and action row |
| `Text` | `text`, `variant` display/title/heading/body/label/caption, `tone` ink/muted/faint | the Inter scale; `label` is small uppercase |
| `Pill` | `text`, `tone` accent/neutral/green | a small status capsule |
| `Choice` | `title`, `subtitle`, `value`, `selected`, `action` | a radio row, accent when selected |
| `Button` | `child`, `variant` primary/borderless, `action` | accent filled or text-only |
| `WeatherIcon` | `condition` clear/partly/cloudy/rain/snow/storm/fog, `size` medium/large | 28px or 64px condition icon |
| `Divider` | basic schema | a one-pixel hairline |
| `Icon` | `name` from a fixed set | 20px muted icon; unknown names fall back to a circle |
| `Image` | https `url`, basic variant | rounded image; non-https urls render nothing |

Everything is semantic. The agent cannot set a colour, font, radius, shadow or
arbitrary pixel size. `gap` is an enum, text sizes come from `variant`, weights
come from `tone`, and images are https-only. That is what keeps a model-composed
page inside the design system.

## HomeController

`lib/a2ui/home_controller.dart` owns the file and the bounds. The guest writes
`workspace/.pocket/home.json` under the app data directory; this class never
trusts its shape.

- **Caps:** the file is rejected above 256 KB, and only the first 100 messages
  are kept. Non-object entries are dropped.
- **Pinning:** each `createSurface` gets `surfaceId: "home"` and
  `catalogId: <Pocket id>`; each `updateComponents` gets `surfaceId: "home"`;
  every envelope is stamped `version: "1.0"`. The surface and catalog are app
  decisions, because a wrong id renders a blank page with no explanation.
- **A board must have components.** A list with no non-empty `updateComponents`
  is treated as empty and reports an error, not as a valid blank surface.
- **Invalid content never replaces a good board.** Too large, not a list, or
  unparseable content sets `error` and leaves the previous messages in place. If
  there was no previous board, Home shows the empty state with that error.
- **Polling:** `reloadIfChanged()` hashes the file's bytes with a 32-bit
  FNV-1a hash and reloads only when the hash changes; it does not use the
  modified time or size, so a same-length rewrite inside the mtime tick is
  still seen. If the file disappeared, the board is cleared. The shell calls it
  every two seconds, so Chat can write Home without a tab switch.

`revision` increments on every accepted load and is the identity of a board. It
is what forces a new renderer rather than a replay.

`clear()` deletes `home.json` and empties the in-memory board. Dismiss and
Clear Home use this path, so a cleared Home is an absent file, not a file with an
empty array.

## SurfaceHost

`lib/a2ui/surface_host.dart` is the only widget that knows how to apply A2UI
envelopes. It owns a `MessageProcessor` with `pocketCatalog()` as its single
catalog, subscribes to surface created/deleted events, and rebuilds when the
model changes.

- `messages` is applied on mount, in order.
- A new list is applied in `didUpdateWidget` only when the list instance
  changed.
- `apply()` is safe for a surface that does not exist yet, and ignores an empty
  list.
- If the surface is missing, it renders an empty box.
- Renderer actions are forwarded through `onAction` as an
  `A2uiRendererAction`.

A new board replaces the processor: `HomeScreen` gives `SurfaceHost` a
`ValueKey(controller.revision)`, so replaying `createSurface` into a live surface
is never treated as an update. `AnimatedSwitcher` (220 ms) cross-fades the old
board out and the new one in.

## HomeScreen layout

`lib/screens/home_screen.dart` owns the frame, and nothing else.

- `SafeArea(bottom: false)` for the status bar and notch.
- `ScreenMenu(center: ChiefPill())` as the top bar: the drawer button on the
  left and the white Chief pill with its live dot in the centre.
- A `SingleChildScrollView` with page padding `16, 8, 16, 24` (left, top,
  right, bottom). The small top inset is deliberate: the header already supplies
  its own spacing.
- The board itself is the agent's Column; Home adds no card, label or container
  around it.

When there is no board, the empty state shows the date (`Friday, 11 December`),
then one card:

| State | Kicker | Body |
|---|---|---|
| composing (`proactive.running`) | `CHIEF IS COMPOSING YOUR DAY` | "Reading the calendar, weather and what it remembers." plus a 2px progress bar |
| no error | `NOTHING NEEDS YOU YET` | "Chief will build this page when something is worth your attention." plus **Ask Chief** |
| error | `HOME IS UNAVAILABLE` | the controller's error ("Home surface is too large", and so on) plus **Ask Chief** |

The composing state only appears while Home is empty. An existing board stays on
screen during a proactive run; the Proactivity screen shows that work is in
flight.

Home reloads when its tab is selected and when the app resumes, so a board
written while Chat was open is visible on return.

## The render_home extension

`lib/runtime/pi_context.dart` writes `pocket-home.ts` into the guest's
`/root/.pi/agent/extensions/` on every harness build — for Chat and for the
proactive run. It registers one tool:

| Tool | Input | Effect |
|---|---|---|
| `render_home` | `messages`: an array of A2UI envelopes | normalizes and writes the complete board to `/workspace/.pocket/home.json` |

The tool normalizes the surface and catalog ids itself before writing, and it
stamps `version: "1.0"`. The app pins them again on read; neither side is allowed
to break the other.

- **Size guard:** the encoded JSON string may not exceed 200,000 characters
  (about 200 KB). Above that the tool refuses with "Home is too large; send a
  shorter board." and leaves the current file alone.
- **One write:** the array is written with a single `writeFileSync`. If the app
  happens to read mid-write and cannot parse it, `HomeController` keeps the
  previous board.
- **Always available:** `render_home` is in Pi's `--tools` allowlist on every
  build, independent of memory and skill settings. A fresh install can compose
  Home before anything has been remembered.
- **Clear:** an empty array is accepted and writes an empty board. The app's own
  Dismiss and Clear Home delete the file instead.

The tool description tells the agent to send the whole board in one call. The
model-facing contract lives in the `home-layout` skill, not in the schema.

## The QuestionCard contract

The asking card is the most important thing on Home, so it is a component, not a
pattern the agent assembles. `QuestionCard` always renders:

- a white card (`Pd.surface`, 16 radius, hairline border, 16 padding);
- a kicker, uppercase and letterspaced, defaulting to `CHIEF IS ASKING`;
- a `needs you` pill on the right, accent tone, unless `pill` is set to an empty
  string;
- the question as a `title` line;
- the choices, one `Choice` row each, 8px apart;
- an action row: the required `primary` child (normally a primary `Button`),
  then an 8px gap, then the required `dismiss` child (normally a borderless
  "Not now").

`question`, `choices`, `primary` and `dismiss` are required by the schema. The
`label` and `pill` are optional overrides. The catalog instructions are explicit
that this card must not be hand-built from a `Card` and a `Column`.

```json
[
  {"version":"1.0","createSurface":{"surfaceId":"home","catalogId":"https://pocketassistant.app/a2ui/home.json"}},
  {"version":"1.0","updateComponents":{"surfaceId":"home","components":[
    {"id":"root","component":"Column","gap":"16","children":["ask"]},
    {"id":"ask","component":"QuestionCard",
     "question":"The 9:30 AM with Dana overlaps the school run. Move it to 10:30 AM, or skip the run?",
     "choices":["move","keep"],"primary":"go","dismiss":"later"},
    {"id":"move","component":"Choice","title":"Move it to 10:30 AM",
     "subtitle":"Dana is free then","value":"move",
     "action":{"event":{"name":"choose","context":{"prompt":"Move the 9:30 AM with Dana to 10:30 AM."}}}},
    {"id":"keep","component":"Choice","title":"Keep 9:30 AM and skip the run",
     "subtitle":"The run waits until tomorrow","value":"keep",
     "action":{"event":{"name":"choose","context":{"prompt":"Keep the 9:30 AM with Dana; I will skip the run."}}}},
    {"id":"go","component":"Button","variant":"primary",
     "action":{"event":{"name":"choose","context":{"prompt":"Ask Dana if 10:30 AM works."}}},"child":"goText"},
    {"id":"goText","component":"Text","variant":"body","tone":"ink","text":"Ask Dana"},
    {"id":"later","component":"Button","variant":"borderless",
     "action":{"event":{"name":"dismiss_home"}},"child":"laterText"},
    {"id":"laterText","component":"Text","variant":"body","tone":"ink","text":"Not now"}
  ]}}
]
```

## Actions and the Chat hand-off

An A2UI action is an event object, not a bare name:

```json
{"event":{"name":"choose","context":{"prompt":"Ask Dana if 10:30 AM works."}}}
```

The renderer turns it into an `A2uiRendererAction` with `name` and `context`,
and `SurfaceHost` forwards it to `Shell._onHomeAction` in `lib/app.dart`. The
routing rule:

- If `context.prompt` is a non-empty string, that text is sent to Chat as a
  visible user turn.
- Otherwise the prompt becomes `From Home: <name>` with ` (value)` appended when
  `context.value` is present.
- The shell switches to the Chat tab and calls `ChatScreenState.ask(prompt)`
  after the next frame, so the message lands in the existing conversation.

Before any other action reaches Chat, `Shell._onHomeAction` calls
`HomeController.dismissAnsweredQuestion(action.sourceComponentId)`. It walks
from the tapped component up to its `QuestionCard` and drops the card with
every reference to it, so an answered question leaves the rendered board at
once. The file is untouched: the next board replaces what remains. A full
`load()` still rereads that unchanged file on a tab switch, resume or
proactive refresh, so the card can return until the agent writes a new board.

`dismiss_home` is the one action that does not wake the model. It calls
`HomeController.clear()` and `ProactiveController.dismiss()`, which deletes the
board and snoozes the loop for one interval. Dismissing the card is a snooze for
the whole loop, not just that card.

## Seeing the board: preview_home

The agent should not guess what its JSON looks like. `lib/a2ui/home_preview.dart`
captures the real painted surface and hands it back as an image.

- `HomePreviewController` holds a `GlobalKey` on a `RepaintBoundary` and captures
  it at `pixelRatio: 2`, then writes `workspace/.pocket/home.png` and its sidecar
  `home.png.meta.json` through a temp file and rename.
- The boundary is in the hidden `HomePreviewSurface` behind the opaque tab
  stack, not a headless renderer: the actual layout, wrapping, padding and safe
  area are what the user sees, even while Chat is in front.
- `HomePreviewSurface` is a second copy of the board, painted behind the opaque
  tab stack at 1% opacity inside an `IgnorePointer`. It listens to the
  `HomeController` with the same width, padding and safe area. `TabStack` keeps
  the real Home offstage in a `Stack` of `Offstage`/`IgnorePointer` pages (not
  an `IndexedStack`) when Chat is open, so this copy is the one with a live
  painted layer.
- Every accepted load notifies `HomeController`; the shell captures on the next
  frame. The 2-second `reloadIfChanged()` tick is what keeps that flow moving
  while the app is open with Chat in front. It uses the same 32-bit FNV-1a hash
  of the bytes, so a rewrite with the same length inside the mtime tick is still
  seen.
- `preview_home` does not just read the PNG. It writes
  `workspace/.pocket/preview-request.json` with an id, and the app's
  `HomePreviewRequest` ticker (250 ms) forces a load, waits for the frame and
  captures. The meta file carries that id, so the extension can tell a fresh
  capture from the previous board.

The `pocket-preview.ts` extension exposes `preview_home`. It asks for a capture
and polls `home.png.meta.json` for its own id (100 ms, up to 4 s), then returns
two content parts: a text line with the capture time, revision and path, and the
PNG itself as an image. If the app does not answer in time it still returns the
image, but the text starts with `stale:` so the agent does not describe an old
board as current. If no preview exists it says so and asks the user to open Home
once. A capture failure is swallowed: a design aid must never fail a turn.

This closes the visual loop. The agent renders the real surface, looks at the
screenshot, and fixes hierarchy, spacing, wrapping and empty space — rather than
reasoning about its own JSON or a second approximation of the UI.

## The design skills

Three skills carry the Home contract. They are `Skill.system` entries in
`lib/skills/skill_store.dart`:

| Skill | What it carries |
|---|---|
| `home-layout` | the component table, the board order, one question card, 12-hour times, a worked example |
| `home-design` | hierarchy, spacing, card count, colour, weather card, agenda rows, empty days, copy |
| `home-question` | when a question is earned, how to write it, choice titles and subtitles, good and bad examples |

A fourth system skill, `harness-guide`, carries the environment map (proxies,
tools, files, rules); it is not a Home design skill.

System skills are always written to the guest by `PiContextWriter`, and the
Skills screen lists them under `BUILT IN` with a locked switch. `SkillStore`
ignores any attempt to disable one: the design contract is not a preference. A
skills file written before `home-layout` existed gets it enabled once on load,
then respects the toggle — but it is a system skill, so in practice it is always
on.

The guidance that matters in practice:

- **Weather:** one `Card` with `tone: "sand"`, a caption for the place, one
  `display` temperature, one large `WeatherIcon`, and one line with conditions,
  high/low and rain. No hourly strip, no five-day forecast, no row of adjectives.
- **Quiet days:** never manufacture a card. If the board has fewer than three
  cards, add one short footer `Card` with a real action ("Plan tomorrow", "Ask
  Chief", one next step). If there is nothing to say, say nothing. A blank page
  is better than an invented fact.
- **Density:** two cards plus the question is a full Home. Three is the maximum.
  Root gap is 16, inside cards 12, and a label sits 8 from its value. One
  primary action per card.

## Limits and tests

- Nested cards, raw style props, unknown components and non-https images do not
  render. The catalog is exactly what the table above lists.
- Invalid or oversized content leaves the previous board in place; with no
  previous board, Home shows the empty state and the error.
- `test/pocket_catalog_test.dart` renders the date, weather card, question card
  and a button action through the Pocket catalog.
- `test/home_controller_test.dart` covers id pinning and a corrupt file.
- `test/app_test.dart` covers the shell and the Home empty state.
- Widget tests inject settings and a harness instead of touching path_provider
  or secure storage.