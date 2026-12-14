# Proactive Chief

Proactive Chief is the loop that decides whether the day is worth a Home update.
It reads the clock, the calendar the user allowed, weather for a saved city and
what it remembers, then either composes a board or does nothing. Doing nothing
is a valid, successful result. The run is read-only; consequential work can be
dispatched as a task with `create_task`, and that task asks for approval on the
card above Chat.

The loop wakes on launch, on resume, on an in-app timer while the app is open,
and from WorkManager while it is closed. The interval and the per-day off hours
are the whole policy: there is no daily cap. WorkManager cannot schedule faster
than 15 minutes and may delay a wake; the run decides for itself whether the
interval has passed.

```
launch / resume / timer / WorkManager / Run now
        │
        ▼
budget: enabled · today's off hours · interval since the last run
        │
        ▼
DayContext: time · calendar · weather · memory · last outcome
        │
        ▼
one Pi turn in a fresh session on a warm background worker (read-only origin)
        │
        ▼
render_home → Home reloads, or nothing changes
```

## Triggers

| Trigger | Where it lives | Notes |
|---|---|---|
| Launch | `Shell.initState` → `ProactiveController.load()` then `maybeRun()` | one check after the store loads |
| Resume | `Shell.didChangeAppLifecycleState` | reloads Home and calls `maybeRun()` |
| Foreground timer | `Timer.periodic` in `Shell`, every `intervalMinutes` | catches a run that came due while the app was open |
| WorkManager | `ProactiveWorker` → `BackgroundProactive.runTick()` | wakes a closed app; the platform floor is 15 minutes |
| Manual | `ProactiveController.runNow()` | `force: true`, bypasses enabled, off hours and the interval |

One guard runs before anything else: a run already in flight is skipped. The
pool's two workers bound the work, not Chat: a proactive run can overlap a task
or a Chat turn. Chat still cancels a live proactive run before a user turn,
because both may write Home. A WorkManager wake is not an exact alarm: the
platform may delay it, and the run itself decides whether the interval has
passed.

## Interval and off hours

The interval is `intervalMinutes`, clamped to 15 minutes–24 hours; the
Proactivity screen offers 15m, 30m, 1h, 2h and 4h. A run may start when:

- **Enabled.** The switch on the Proactivity screen must be on. **Run now** is
  the explicit exception.
- **Off hours.** Each weekday has its own window, default 10:00 PM–7:00 AM. A
  window that starts later than it ends crosses midnight; a day can have no
  window at all.
- **Interval.** At least `intervalMinutes` must have passed since the last
  recorded run. A dismiss updates that clock, so it snoozes the loop for one
  interval.

There is no daily cap: the interval is the cap. `runsToday` is recorded for the
Activity line, not enforced.

A manual run skips every check and records `manual`, which is also the trigger
the prompt sees.

## The day snapshot

`lib/proactive/day_context.dart` defines `DayContext`, the complete set of facts a
proactive turn may use.

| Field | Contents |
|---|---|
| `now` | the local `DateTime` of the run |
| `events` | the next 24 hours of device calendar, read-only |
| `calendarGranted` | whether the user allowed calendar access |
| `weather` | a `WeatherSnapshot`, or null when no city is saved or the fetch failed |
| `memories` | the text of the app's memory entries |
| `lastOutcome` | `updated`, `ran`, `failed` or `dismissed` from the previous run |
| `trigger` | `scheduled`, `manual`, or `chat` for a Chat-written snapshot |
| `daypart` | `night` (<05), `morning` (<12), `afternoon` (<17), `evening` (<21), else `night` |

### day.json and read_day

Before every proactive run, and before every Chat turn, the app writes
`workspace/.pocket/day.json` with `writeDayContext` (temp file + rename). The
`pocket-day.ts` extension exposes `read_day`, which returns that snapshot
verbatim, so "what does today look like?" in Chat uses exactly the calendar and
weather the board was built from.

The snapshot contains `now`, a human `nowLabel`, `utcOffsetMinutes`, `daypart`,
the calendar (granted flag and events) and the weather. Memory is deliberately
not in it: `AGENTS.md` already carries memory, and this file is the day, not the
person. The guest never gets the calendar permission or a weather key; it reads
the app's result.

### Calendar

`CalendarAccess` talks to the Android side over the
`pocketassistant/permissions` method channel (`calendarStatus`,
`requestCalendar`, `readCalendar`) and reads `CalendarContract` with
`READ_CALENDAR`. Access is read-only; the app never writes an event and asks for
only the next 24 hours.

The Proactivity screen asks for the permission. If it is denied, the prompt says
so and the agent is told not to guess: a day with no calendar is valid, an
invented meeting is not.

Each event carries an id, title, start/end, location and an all-day flag.
`CalendarEvent.fromMap` prefers CalendarContract's epoch millis and converts to
the device's local zone — parsing the debug ISO string as UTC was what made times
wrong. `timeLabel` is computed once, in 12-hour local form:

```
9:30 AM–10:30 AM        // timed event
all day                 // all-day event
```

The agent never converts epochs or formats a clock itself; it copies `timeLabel`
or `formatClock`'s style (`9:30 AM`, never `09:30` or `18:00`).

### Weather

`WeatherClient` uses Open-Meteo: a geocoding lookup for the saved city, then a
one-day forecast. Both endpoints are keyless, and no location permission is
used. The resolved place is the city name plus region and country code.

The unit comes from the Proactivity screen. It defaults from the device locale
(a `_US` locale starts in Fahrenheit, everyone else Celsius) and is an explicit
choice after that. The controller caches a snapshot for 30 minutes per city and
unit, so several runs in a morning do not refetch the same forecast.

The weather line reads like `43°F, partly cloudy · high 45° · rain 20%`, and the
snapshot's `summary` is what the agent maps to a `WeatherIcon` condition
(`clear`, `partly`, `cloudy`, `rain`, `snow`, `storm`, `fog`).

## ProactiveStore

`lib/proactive/proactive_store.dart` persists everything the loop remembers in
`proactive.json` under the app data directory.

| Field | Meaning |
|---|---|
| `enabled` | the master switch; defaults to on |
| `intervalMinutes` | how often a run may start, 15–1440 |
| `offHours` | weekday → window; a missing weekday is never off |
| `city` | the saved weather city, trimmed; empty means no weather |
| `fahrenheit` | the chosen unit |
| `lastRunAt` | when the last run was recorded; also the interval clock |
| `lastOutcome` | `updated`, `ran`, `failed` or `dismissed` |
| `runsToday` / `runsDate` | the run counter, shown on Activity and not enforced |

`canRun(now)` answers only the budget question: on, outside today's off hours,
past the interval.

`dismiss()` sets `lastRunAt` to now and the outcome to `dismissed`; it does not
clear the board (the dismiss action in Home does that separately). `clearHistory()`
resets the seen set, the run counter and the last run/outcome — it does not
delete Home.

## ProactiveRunner

`lib/proactive/proactive_runner.dart` performs exactly one agent turn.

- It takes a worker from the background pool and starts a fresh session in it
  (`new_session`), so a run does not inherit the Chat conversation or a previous
  run's context, and its turn never lands in the transcript; `post_to_chat` is
  the only way it speaks to the user, and `create_task` can dispatch work for a
  task subagent. The same split is why nothing has to restart Pi after a run:
  the Chat session was never touched. Without a pool (the WorkManager isolate),
  it cold-starts its own read-only Pi instead.
- It shares the app's memory, skills and generated extensions, and it is built
  without connectors, so it never receives the git/gh proxy.
- It shares the app-wide `ProviderProxy`. The proxy belongs to the app, not to a
  harness: `acquire` reuses the running proxy (repointing the provider route if a
  short-lived session moved it) and never stops it, so a run cannot leave Chat
  pointing at a dead port. There is no post-run restore step.
- It sends one prompt built by `buildProactivePrompt`, with the day, up to eight
  calendar items, up to twenty memories, the last outcome, and the rules.
- It is time-boxed to two minutes. A timeout, a thrown error or an
  `AgentFailed` event mark the turn failed; the harness is disposed in `finally`.
- It returns `ran`, `failed` or `unavailable`. `unavailable` means the harness was
  not real: no model, no key, or no installed runtime.

The prompt is the safety boundary. It says: compose Home for right now; use
`QuestionCard` for at most one question; every action is
`{"event":{"name":"choose","context":{"prompt":"..."}}}` with the exact message
to send; use two or three choices and a primary button; add a borderless "Not
now" with `dismiss_home`; never invent an event, person, time, price or forecast;
this run is read-only — do not send, pay, delete, book or change anything
yourself; if consequential work is needed, call `create_task` and it will ask
for approval; if nothing is worth showing, do not call `render_home` and reply
exactly `NOTHING`.

Read-only is enforced by origin, not only by the prompt: the approval gate
blocks consequential calls from a proactive run with a reason to file a task, so
its outputs are Home, one optional `post_to_chat` line and `create_task`
dispatch. Only the dispatched task may park a call for the approval card; the
proactive run itself never shows a card or notification.

## ProactiveController

`lib/proactive/proactive_controller.dart` owns selection, context, the run and
the outcome. `maybeRun` works in this order:

1. Skip if a run is already in flight.
2. Check `store.canRun(now)` unless forced.
3. Read the calendar through `CalendarAccess`.
4. Set `running` and status `Reading your day…`.
5. Build the `DayContext`, fetching weather with the 30-minute cache.
6. Write `day.json`, then borrow a worker and run one turn.
7. Drain `chat-post.jsonl` into Chat; nothing posts unless the run called
   `post_to_chat`. The post is labelled `[proactive]` in the transcript, and the
   next Chat prompt carries it once so "what about that?" has a referent.
8. Reload Home; a successful run may have written a board.
9. Record the run and its outcome, then publish a status.

The status values the UI can show:

| Situation | Status |
|---|---|
| in flight | `Reading your day…` |
| no real harness | `Add an API key and install the runtime to use proactive Home.` |
| failure | `The run failed; Home is unchanged.` |
| board present after the run | `Home updated.` |
| turn finished with no board | `Nothing needed you.` |

An `unavailable` run returns before Home is reloaded and before the run is
recorded, so a missing key does not burn a card or start a cooldown. Any other
outcome is recorded, and a failed turn leaves the previous board untouched. Home
is reloaded through `HomeController.load()`, so a new board replaces the old one
with the same revision-keyed renderer Chat uses.

A status is not stored as history: `lastRunAt` and `lastOutcome` are. The
Proactivity screen composes the last-run line from those.

## The Proactivity screen

`lib/screens/proactive_screen.dart` is the control panel. It is deliberately
read-only in spirit: it can pause and tune the loop, not let it act.

| Section | Control | Effect |
|---|---|---|
| Proactivity | switch | `store.setEnabled`; off shows `paused` |
| Proactivity | interval chips | 15m / 30m / 1h / 2h / 4h; `setInterval` also reschedules WorkManager |
| Off hours | one row per weekday | a switch and a start/end time picker; the default window is 10:00 PM–7:00 AM |
| The day | weather city | `store.setCity` on submit or tap-outside; a name is enough |
| The day | °C / °F | `store.setFahrenheit`; the default follows the locale |
| The day | Calendar | probes `CalendarAccess.status()` on open and resume; **Allow** requests `READ_CALENDAR` |
| Activity | status / last run | live `controller.status`, or `no run yet`; then date, 12-hour time and outcome |
| Activity | **Run now** | `controller.runNow()`, disabled while a run is in flight |
| Activity | **Clear Home** | deletes the board through `HomeController.clear()` and snoozes the loop |
| Activity | **Reset** | `store.clearHistory()`: today's count, last run and outcome |

The header reads "Proactivity — what Chief may do on its own", and the intro
states the sources and the limit: it may update Home on its own, but it cannot
send, pay, book or delete anything; consequential work is dispatched as a task
and approved on the card.

## Safety and limits

- **Read-only.** No send, pay, delete, book or irreversible action in the
  proactive run. Consequential work is filed with `create_task`; the task, not
  the proactive run, can park it on the approval card above Chat. Consent is
  `Allow` or a scoped `Always allow` (no Deny button; stop the task from Tasks
  to refuse). A waiting task suspends its turn timeouts and waits indefinitely.
- **One question, no duplicates.** The prompt asks for at most one
  `QuestionCard`; the store enforces the off hours and the interval.
- **No invented facts.** Every time, name, place and forecast must come from
  `read_day` / the day snapshot. If the calendar is not allowed, the prompt says
  so; it never fills the gap with a plausible event.
- **Sensitive data.** A Home card may say that a finance or health item needs a
  decision. The payload stays on the device until the model call; the Proactivity
  screen states the sources.
- **Home, or one line.** A proactive run does not send a notification and does
  not interrupt. It writes Home, or it leaves it alone; `post_to_chat` can add
  one short message.
- **Failure is contained.** A failed turn is recorded and does not retry in a
  loop. The previous board stays.

What is not built yet:

- **Exact timing.** WorkManager may delay a run, and there are no exact alarms
  for calendar events or notification triggers yet.
- **Mail and messages.** Nango connectors exist, but proactive runs do not use
  them; a second harness racing Chat over `mcp.json` and the git/gh proxy is not
  worth the risk until a run can be isolated properly.
- **Learned signal weights.** Selection is a fixed, app-side rule set, not a
  model judgement about relevance.