# Proactive Chief

Goal: Chief wakes on its own, decides whether anything is worth putting on Home,
and asks a good question there. It should not spam, should not act on anything
consequential without the user, and should be inspectable.

This is a design record of what exists, not only a sketch: the loop runs on an
interval and the user's off hours, and the model decides what deserves a Home
update. It says plainly what shipped and what is still an open question.

## What the others do

**Meta Muse** runs on its own computer (filesystem, terminal, browser), keeps one
persistent conversation, and works on scheduled and event-driven tasks while the
app is closed. It decides whether a new result is worth a notification. There is
a Goals tab, interactive Artifacts, an activity log, editable Memory, approval
cards, and a control to reduce, increase or disable proactive messages. Critical
actions pause for human review.

**Claude Duet** runs on a cloud VM, watches connected accounts (mail, calendar,
finance, support), and delivers a morning brief. It follows up on quiet threads
and surfaces what needs a decision, then pauses for approval before sending,
paying or signing. Trades and transfers are hard-blocked, and a sensitive-data
classifier guards leaks.

**OpenAI Dots** are named always-on agents with their own cloud computer, a goal,
and a feedback loop. Background proactive research is read-only by construction:
it cannot send, change app content, or control a browser or computer. User rules
say allow, require approval, or block. Work is inspectable, and the user can stop
it.

**Nous Hermes** has cron schedules and webhook endpoints feeding the same agent
loop, with a persistent gateway and session memory. Its proposed proactive loop
is signal detection -> context injection -> engagement, with the missing pieces
being durable state and a real listener. Its production guidance is a loop
charter: owner, purpose, schedule, data scope, output contract, destination,
approval rule, stop condition, success metric.

## The loop that ships

```
launch / resume / 15-minute timer / WorkManager / Run now
        │
        ▼
ProactiveStore.canRun: enabled · outside today's off hours · interval passed
        │
        ▼
provider key + model present, or skip silently
        │
        ▼
DayContext: time · calendar · weather · memory · last outcome · trigger
        │
        ▼
write day.json · one read-only Pi turn in a fresh session
        │
        ▼
render_home → Home updates · optional single post_to_chat · or nothing
```

The output of a run is allowed to be **nothing**. "Nothing needs you" is a
successful result, not an empty screen to fill.

## Pocket's constraints

- One phone, on-device agent, no cloud VM. The model is the only cloud call.
- The runtime is a PRoot guest. It is reachable only while the app process is
  alive; background work needs Android scheduling, not an always-on server.
- The credential proxies protect provider and GitHub tokens. Proactive runs use
  no connectors and never hold a GitHub token.
- **Proactive runs are read-only, and the approval gate enforces it.** The gate
  blocks consequential calls from the proactive origin with a reason to file a
  task. `create_task` is the only task tool in its allowlist, so the run can
  dispatch consequential work; only that task subagent can park a call on the
  approval card above Chat. The proactive turn itself never sends, pays,
  deletes, purchases or messages; a decision for the user can stay a question on
  Home.
- Home is the delivery surface and it does not interrupt. Approval
  notifications are built (`ApprovalChannel`, `ApprovalPlatform`); proactive
  runs themselves do not post notifications.

## Architecture

### Sessions and Chat

Chat keeps its `Conversation` and owns the user session
(`--session-id pocket`). Home actions reach it through a `GlobalKey` on
`ChatScreenState`: the action's `context.prompt` becomes a visible user turn,
after an answered `QuestionCard` is removed from the rendered board.

A proactive run never sees the Chat transcript. In the app it borrows a warm
worker from the shared pool; the worker starts Pi with
`--no-session` and starts a fresh session (`new_session`) inside the live
process for every run. The WorkManager isolate has no pool, so
`ProactiveRunner` cold-starts its own read-only Pi with the named
`pocket-proactive` session. Either way the turn stays out of the transcript;
`post_to_chat` is the only way it speaks to Chat. Chat cancels a live
proactive run before a user turn, both in-process and in the background
isolate, because both may write Home.

Proactive and task harnesses deliberately receive no connectors, so they never
get the git/gh proxy. They share the app-wide `ProviderProxy`; the proxy belongs
to the app, not to a harness, so a run cannot leave Chat pointing at a dead port.

### Proactive pieces

- **`DayContext`** (shipped): the complete set of facts a proactive turn may
  use.
  - `now`: the local DateTime of the run;
  - `events` and `calendarGranted`: the next 24 hours of device calendar,
    read-only;
  - `weather`: a `WeatherSnapshot`, or null when no city is saved or the fetch
    failed;
  - `memories`: the text of the app's memory entries;
  - `lastOutcome`: `updated`, `ran`, `failed` or `dismissed` from the
    previous run;
  - `trigger`: `scheduled`, `manual`, or `chat` for a Chat-written snapshot;
  - `daypart`: `night` (<5), `morning` (<12), `afternoon` (<17),
    `evening` (<21), else `night`.

  Tasks and recent Chat are not in `DayContext`.
- **`ProactiveStore`** (shipped): persists `proactive.json`.
  - `enabled`: master switch, defaults to on;
  - `intervalMinutes`: default 60, clamped to 15 minutes–24 hours;
  - `offHours`: one window per weekday, default 10:00 PM–7:00 AM; a window that
    starts later than it ends crosses midnight, and a missing weekday is never
    off;
  - `city` and `fahrenheit`: weather place and unit;
  - `lastRunAt` and `lastOutcome`: when the last run was recorded and its result;
  - `runs` / `runsDate`: the persisted run counter for the current day.

  `canRun(now)` is the whole due check: enabled, not in today's (or
  yesterday's cross-midnight) off hours, and at least `intervalMinutes` since
  `lastRunAt`. There is no daily cap, cooldown or seen-signal set. `dismiss()`
  sets `lastRunAt` to now and `lastOutcome` to `dismissed`, which snoozes the
  loop for one interval; it does not clear Home. `clearHistory()` resets
  `runsToday`/`runsDate` and clears `lastRunAt` and `lastOutcome`; it does not
  delete Home.
- **`ProactiveController`** (shipped): owns the gate, context, run and outcome.
  `maybeRun` skips an in-flight run; checks `canRun` unless forced; skips
  silently when there is no provider key or chosen model; reads the calendar;
  re-checks `canRun` in case the read crossed a boundary; writes `day.json`;
  runs one turn; drains `chat-post.jsonl`; reloads Home; and records the run
  and status. An `unavailable` run returns before Home reload and before
  recording, so a missing runtime or worker lease does not advance the interval
  clock.
- **`ProactiveRunner`** (shipped): one turn, time-boxed to two minutes.
  - Prompt built by `buildProactivePrompt`: now, trigger, weather, up to eight
    calendar items, up to twenty memories, last outcome, and the rules (follow
    `home-layout`, one `QuestionCard` at most, action event shape, 12-hour
    times, no invented facts, read-only, at most one short `post_to_chat` line,
    and reply exactly `NOTHING` without calling `render_home` when nothing is
    worth showing).
  - On the cold `proactiveToolNames` path, read-only is enforced by Pi's
    tool allowlist: `read`, `grep`, `find`, `ls`, `codemode`,
    `render_home`, `read_day`, `preview_home`, `read_docs`,
    `read_changelog`, `post_to_chat` and `create_task`; no shell, edits,
    writes or device tools. The warm worker from the shared pool is built with
    writer and device tools (it is shared with tasks), so for that path
    enforcement is the approval gate's origin policy: it blocks every
    consequential call from the proactive origin.
  - Returns `ran`, `failed` or `unavailable`. `unavailable` means no real
    harness or no worker lease; a timeout, thrown error or `AgentFailed` marks
    the turn failed, then the worker is released or the cold harness disposed.
- **Scheduling** (shipped): launch, resume, a 15-minute in-app timer, and a
  WorkManager periodic wake for a closed app. WorkManager cannot run faster than
  15 minutes and may delay a wake; the store's interval and off hours still
  decide whether a run starts. **Run now** forces a run immediately. There are
  no exact alarms.
- **Delivery and feedback** (shipped):
  - Home updates through the same `render_home` path as Chat; Home polls the
    file every two seconds and also reloads after a run.
  - One question card with choices; a choice is an A2UI action that routes to
    Chat as a visible prompt. Answering removes the card from the rendered board
    at once; the file is untouched until the next board is written.
  - `dismiss_home` clears the board and snoozes the loop for one interval.
  - `post_to_chat` writes at most one short line per run; the app drains it
    into Chat labelled `[proactive]` and includes it once in the next Chat
    prompt.
  - The Proactivity screen shows live status and last run, and lets the user
    pause, choose the interval, edit off hours, save a city and unit, request
    calendar access, **Run now**, **Clear Home** and **Reset**.

## The proactive Home page

A run may produce a Home with:

- the date and a short greeting;
- weather if known;
- the next one or two calendar items and the gaps;
- one question worth asking now, with two or three choices and a primary
  action, in the "Chief is asking" card from the design;
- a quiet, low-confidence update is a single card, no question;
- if nothing matters, leave the previous Home alone or show "Nothing needs
  you." Never manufacture a card to fill space.

The asking card is the important one. A good question is specific, grounded in
the observed day, and answerable in one tap: "The 9:30 AM with Dana overlaps the
school run. Move it, ask Dana to 10:30 AM, or skip the run?" It is not "How can
I help today?"

## Safety rules

- **Read-only background, gated.** No send, pay, delete, book, or irreversible
  action from the proactive turn. The tool allowlist and the approval gate
  enforce read-only; consequential work is dispatched with `create_task`, and
  only a task subagent may park a call on the approval card (`Allow`,
  `Always allow` or `Deny`).
- **One question card per board.** The prompt enforces it. There is no daily
  cap, cooldown or duplicate-signal machinery.
- **No invented facts.** Every time, name, place and forecast must come from
  `read_day` or the day snapshot. If the calendar is not allowed, the prompt
  says so; it never fills the gap with a plausible event.
- **Sensitive data.** A Home card may say that a finance or health item needs a
  decision. The payload stays on the device until the model call; the
  Proactivity screen states the sources.
- **Home, or one line.** A proactive run does not send a notification and does
  not interrupt. It writes Home, or it leaves it alone; `post_to_chat` can add
  one short message.
- **Failure is contained.** A failed turn is recorded and does not retry in a
  loop; the previous board stays.
- **The user is in control.** Pause, interval, off hours, city, units, calendar
  permission, Run now, Clear Home and Reset are all on the Proactivity screen;
  dismiss snoozes the loop for one interval.

## Data sources

Shipped:

1. **Device calendar** through `CalendarContract` (`READ_CALENDAR`), read-only:
   next 24 hours, title, start/end, location, all-day. The Proactivity screen
   asks for the permission; the app never writes an event. `CalendarAccess`
   wraps `calendarStatus`, `requestCalendar` and `readCalendar` in a 5-second
   timeout; a stalled channel falls back to false or an empty day. The Chat
   snapshot path wraps the calendar read in a 2-second timeout and the weather
   fetch in a 3-second timeout.
2. **Weather** from Open-Meteo for a city saved on the Proactivity screen.
   Geocoding and the forecast are keyless, and no location permission is used.
   The unit comes from the Proactivity screen, defaulting from the device locale
   (a `_US` locale starts in Fahrenheit, everyone else Celsius). The controller
   caches the last snapshot for 30 minutes while the city and unit match.
3. **Memory** entries, already app-owned. Up to twenty are included in the
   proactive prompt; `AGENTS.md` also carries memory inside the guest.

Before every proactive run, and before every Chat turn, the app writes
`workspace/.pocket/day.json` with `writeDayContext` (temp file + rename). The
snapshot contains `now`, `nowLabel`, `utcOffsetMinutes`, `daypart`, the
calendar (granted flag and events with `timeLabel`) and the weather. Memory is
deliberately not in `day.json`: `AGENTS.md` already carries it, and this file
is the day, not the person. The `pocket-day.ts` extension exposes `read_day`,
which returns that snapshot verbatim, so "what does today look like?" in Chat
uses the same calendar and weather the board was built from. The guest never
gets the calendar permission; it reads the app's result.

Calendar times are epoch millis converted to the device's local zone, and the
snapshot carries a `timeLabel` computed in 12-hour local form
(`9:30 AM–10:30 AM`, or `all day`) so the agent does not convert them again.
The resolved weather place is the city name plus region and country code.

## What shipped

- The Pocket A2UI catalog, Home host, `render_home` extension, the
  `home-layout`/`home-design`/`home-question` skills, Home-to-Chat actions,
  answered-question card removal, and dismiss/snooze.
- The proactive loop: launch, resume and a 15-minute in-app tick plus WorkManager
  closed-app wakes; interval and per-weekday off hours; a read-only turn on a
  warm worker or a cold WorkManager Pi; `day.json` and `read_day`; a single
  `post_to_chat` line; the no-key/model skip; 5-second calendar timeout.
- The Proactivity screen: on/off, interval, per-weekday off hours, city, units,
  calendar permission, last run, Run now, Clear Home and Reset.
- Read-only runs enforced by the Pi tool allowlist and the approval gate; a run
  may only `create_task` among consequential tools.

## What it does not do yet

- **Signals.** There are no app-side signal rules (morning window, calendar
  soon, board age), no seen-signal set and no learned relevance weights. The
  loop wakes on the interval and the model judges from the day snapshot.
- **Daily cap.** There is none; the interval is the only limit.
- **User-defined prompts.** The proactive prompt is app-owned.
- **Notifications.** This release updates Home only; it never posts a system
  notification, so a quiet board does not interrupt.
- **Mail and messages.** Nango connectors exist, but proactive runs do not use
  them; a second harness racing Chat over `mcp.json` and the git/gh proxy is not
  worth the risk until a run can be isolated properly.
- **Tasks as a day source.** The Tasks screen exists, but task items are not in
  `DayContext` or the proactive prompt.
- **Exact timing.** WorkManager may delay a run, and there are no exact alarms
  for calendar events or notification triggers.

## Open questions

- Should proactive runs gain event signals (calendar soon, unread mail) or stay
  a periodic model judgement?
- Can connectors or mail be exposed to a proactive run without racing Chat over
  `mcp.json` and the git/gh proxy?
- Should notifications and exact alarms exist, and what is urgent enough to
  interrupt?
- What should a user-defined proactive prompt expose, and how is it bounded?
- Should task items join `DayContext` as a read-only source?

## Decisions taken

1. **Calendar:** device permission, not a Nango connector. Faster, private, and
   works without setup.
2. **Weather:** a city saved on the Proactivity screen, not device location;
   Open-Meteo with no key or location permission.
3. **Scheduling:** a periodic WorkManager wake for a closed app plus a 15-minute
   foreground tick; the store's interval and off hours decide due, not the
   scheduler.
4. **Default:** interval 60 minutes, off hours 10:00 PM–7:00 AM, no daily cap.
5. **One question card per board.** The prompt enforces it; the catalog does not
   need to.
6. **Sessions:** a warm worker starts a fresh session per run; the named
   `pocket-proactive` session is only the no-pool WorkManager cold path. Chat
   cancels a live run before a user turn.
7. **No signals yet:** the loop wakes on the interval and the model decides
   whether anything is worth Home; the output may be nothing.
8. **Read-only:** no send, pay, delete, book or irreversible action from the
   proactive turn; the tool allowlist and the approval gate enforce it, and
   consequential work goes to a task via `create_task`.

Cloud/VM parity is not a goal; this is an on-device assistant.
