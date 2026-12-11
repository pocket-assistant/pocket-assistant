# Proactive Chief

Proactive Chief is the loop that decides whether the day is worth a Home update.
It reads the clock, the calendar the user allowed, weather for a saved city and
what it remembers, then either composes a board or does nothing. Doing nothing
is a valid, successful result.

The loop runs in the foreground only. It checks on launch, on resume, and every
15 minutes while the app is open. There is no background service, no WorkManager
job and no notification in this release: if the app is closed, Chief is not
running.

```
launch / resume / 15-min tick / Run now
        │
        ▼
budget: enabled · quiet hours · daily cap · cooldown
        │
        ▼
pick a signal: morning · event within 2h · stale board · manual
        │
        ▼
DayContext: time · calendar · weather · memory · last outcome
        │
        ▼
one Pi turn in the pocket-proactive session (read-only)
        │
        ▼
render_home → Home reloads, or nothing changes
```

## Triggers

| Trigger | Where it lives | Notes |
|---|---|---|
| Launch | `Shell.initState` → `ProactiveController.load()` then `maybeRun()` | one check after the store loads |
| Resume | `Shell.didChangeAppLifecycleState` | reloads Home and calls `maybeRun()` |
| Foreground tick | `Timer.periodic(const Duration(minutes: 15))` in `Shell` | catches a calendar item that comes into range |
| Manual | `ProactiveController.runNow()` | `force: true`, bypasses the signal and budget checks |

Two guards run before anything else: a run already in flight is skipped
(`_running`), and a run is skipped while Chat is busy (`isChatBusy`), so a user
turn always wins. The 15-minute tick is not an exact alarm and makes no promise
about time while the process is dead.

## Signals

`ProactiveController._signal` returns the first candidate that has not been seen,
in this order:

| Signal | Rule | Stable id |
|---|---|---|
| Morning | local time is 05:00–11:00 and no morning run today | `morning:<year>-<month>-<day>` |
| Calendar soon | a non-all-day event starts within the next 2 hours (and not more than 5 minutes in the past) | `event:<event id>` |
| Stale board | no run for 2 hours or more, including never | `stale:<year>-<month>-<day>-<two-hour bucket>` |
| Manual | **Run now** was tapped | `manual` |

A candidate is only a proposal. The budget decides whether it may run:

- **Enabled.** The switch on the Proactivity screen must be on.
- **Quiet hours.** 22:00–07:00 local is closed to automatic runs, at every
  level. **Run now** is the explicit exception.
- **Daily cap.** Runs per local day are capped by the level.
- **Cooldown.** The minimum gap since the last run is set by the level.
- **Seen signals.** `recordRun` adds the signal id to a set capped at 60 ids,
  dropping the oldest. A seen signal is never selected again, which is what
  stops the same calendar event or morning from returning.

On an automatic run the budget is checked once before reading the calendar and
again after, because reading the device calendar is asynchronous and the clock
moves. A manual run skips both checks and the signal, and records `manual`.

| Level | Runs per day | Cooldown |
|---|---|---|
| Quiet | 1 | 6 hours |
| Normal (default) | 3 | 45 minutes |
| Eager | 6 | 15 minutes |

A dismiss is a snooze for the whole loop: it sets the last run to now with the
outcome `dismissed`, so the cooldown applies to every signal, not just the card
that was dismissed.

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
| `trigger` | the signal id that started this run, or `chat` for a Chat-written snapshot |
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
| `level` | `quiet`, `normal` or `eager`; supplies cap and cooldown |
| `city` | the saved weather city, trimmed; empty means no weather |
| `fahrenheit` | the chosen unit |
| `lastRunAt` | when the last run was recorded, also the cooldown clock |
| `lastOutcome` | `updated`, `ran`, `failed` or `dismissed` |
| `runsToday` / `runsDate` | the daily counter, rolled over at local midnight |
| `seen` | signal ids already used, capped at 60 |

`canRun(now)` answers only the budget question: on, outside quiet hours, under
the daily cap, past the cooldown. Whether a signal exists is a separate
decision.

`dismiss()` sets `lastRunAt` to now and the outcome to `dismissed`; it does not
clear the board (the dismiss action in Home does that separately). `clearHistory()`
resets the seen set, the run counter and the last run/outcome — it does not
delete Home.

## ProactiveRunner

`lib/proactive/proactive_runner.dart` performs exactly one agent turn.

- It builds a harness with `sessionId: 'pocket-proactive'`. Proactive runs never
  write into the user's Chat transcript.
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
this run is read-only — do not send, pay, delete, book or change anything; if
nothing is worth showing, do not call `render_home` and reply exactly `NOTHING`.

Read-only is a rule in the prompt, not a sandbox. The run uses the same Pi tool
allowlist as Chat, and there is no approval gate yet: the rule rests on what the
model is told, and the app's only delivery path for a run is Home.

## ProactiveController

`lib/proactive/proactive_controller.dart` owns selection, context, the run and
the outcome. `maybeRun` works in this order:

1. Skip if a run is in flight or Chat is busy.
2. Check `store.canRun(now)` unless forced.
3. Read the calendar through `CalendarAccess`.
4. Pick the first unseen signal; stop if there is none.
5. Re-check the budget, because time passed during the calendar read.
6. Set `running` and status `Reading your day…`.
7. Build the `DayContext`, fetching weather with the 30-minute cache.
8. Write `day.json`, then run one turn.
9. Reload Home; a successful run may have written a board.
10. Record the run and its outcome, then publish a status.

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
| Proactivity | level chips | quiet / normal / eager, with the cap shown in the subtitle |
| The day | weather city | `store.setCity` on submit or tap-outside; a name is enough |
| The day | °C / °F | `store.setFahrenheit`; the default follows the locale |
| The day | Calendar | probes `CalendarAccess.status()` on open and resume; **Allow** requests `READ_CALENDAR` |
| Activity | status / last run | live `controller.status`, or `no run yet`; then date, 12-hour time and outcome |
| Activity | **Run now** | `controller.runNow()`, disabled while a run is in flight |
| Activity | **Clear Home** | deletes the board through `HomeController.clear()` and snoozes the loop |
| Activity | **Reset** | `store.clearHistory()`: seen signals, today's count, last run and outcome |

The header reads "Proactivity — what Chief may do on its own", and the intro
states the sources and the limit: it may update Home on its own, but it cannot
send, pay, book or delete anything.

## Safety and limits

- **Read-only.** No send, pay, delete, book or irreversible action. Anything
  consequential becomes a question on Home; the user answers, and Chat carries
  the action with them present.
- **One question, no duplicates.** The prompt asks for at most one
  `QuestionCard`; the store enforces quiet hours, the daily cap, the cooldown and
  the seen-signal set.
- **No invented facts.** Every time, name, place and forecast must come from
  `read_day` / the day snapshot. If the calendar is not allowed, the prompt says
  so; it never fills the gap with a plausible event.
- **Sensitive data.** A Home card may say that a finance or health item needs a
  decision. The payload stays on the device until the model call; the Proactivity
  screen states the sources.
- **Home only.** A proactive run does not send a notification and does not
  interrupt. It writes Home, or it leaves it alone.
- **Failure is contained.** A failed turn is recorded and does not retry in a
  loop. The previous board stays.

What is not built yet:

- **Closed-app scheduling.** WorkManager, exact alarms for calendar events,
  notifications and battery/data budgets are the next slice. Today the loop
  exists only while the app process is alive.
- **Tasks.** The Tasks screen is a placeholder, so due and overdue items are not
  a signal yet.
- **Mail and messages.** Nango connectors exist, but proactive runs do not use
  them; a second harness racing Chat over `mcp.json` and the git/gh proxy is not
  worth the risk until a run can be isolated properly.
- **An approval gate.** There is no gate for consequential actions, which is why
  the loop is read-only by contract.
- **Learned signal weights.** Selection is a fixed, app-side rule set, not a
  model judgement about relevance.