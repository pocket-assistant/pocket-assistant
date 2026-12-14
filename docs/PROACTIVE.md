# Proactive Chief

Goal: Chief wakes on time or on a change, decides whether anything is worth
putting on Home, and asks a good question there. It should not spam, should not
act on anything consequential without the user, and should be inspectable.

This is a design built from what the 2026 proactive agents actually ship, not a
copy of their internals. Public descriptions of Muse, Duet, Dots and Hermes are
enough to see the same loop underneath.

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

## The loop that matters

```
observe time, calendar, weather, tasks, mail, memory, last Home
   ↓
detect a candidate (schedule, change, threshold, request)
   ↓
judge relevance, urgency, confidence, repetition, quiet hours
   ↓
decide: silent Home update · ask a question · notify · do nothing
   ↓
act read-only, compose Home through the Pocket catalog
   ↓
deliver Home card / notification / Chat hand-off
   ↓
learn from accept, dismiss, edit, ignore
```

The output of a run is allowed to be **nothing**. "Nothing needs you" is a
successful result, not an empty screen to fill.

## Pocket's constraints

- One phone, on-device agent, no cloud VM. The model is the only cloud call.
- The runtime is a PRoot guest. It is reachable only while the app process is
  alive; background work needs Android scheduling, not an always-on server.
- The credential proxies protect provider and GitHub tokens. A proactive run
  should use read-only connectors and never hold a token the guest can print.
- **Proactive runs are read-only.** The gate blocks consequential proactive
  calls with a reason to file a task. To do consequential work they call
  `create_task`; only a task subagent can park a consequential call on the
  approval card above Chat.
- Home is the delivery surface and it does not interrupt. Notifications are for
  genuinely urgent, high-confidence items only.

## Architecture

### Two Pi sessions, one visible Chat

Chat keeps its `Conversation` and owns the user session
(`--session-id pocket`). Home actions reach it through a `GlobalKey` on
`ChatScreenState`: the action's `context.prompt` becomes a visible user turn.

Proactive runs use a separate Pi session (`--session-id pocket-proactive`) so
they cannot pollute the transcript. They share memory, skills and the generated
extensions. A user turn always wins: `ProactiveController` skips a run while
`ChatScreenState.busy` is true.

Proactive runs deliberately do not receive the git/gh connector. Two harnesses
would race over the guest's git config and proxy ports; the day sources below
need no GitHub token.

### Proactive pieces

- **`DayContext`** (shipped): time and daypart, the next 24 hours of device
  calendar, weather for the saved city, memory entries, the last outcome and the
  trigger. Tasks, recent Chat and connector items are not in this release.
- **`ProactiveStore`** (shipped): enabled, level (quiet/normal/eager), city,
  last run, last outcome, runs today and the seen-signal set. The cap, cooldown
  and seen signals are what stop the same question returning.
- **`ProactiveController`** (shipped): budget check, signal selection, context,
  one runner turn, Home reload and status.
- **Signal rules** (shipped, cheap and app-side):
  - morning window (05:00–11:00) and no morning run today;
  - a calendar event starts within 2 hours and its id has not been shown;
  - a board older than two hours, so a quiet day still gets refreshed;
  - a manual "Run now" from the Proactivity screen.
  Rules are rate-limited by the policy and de-duplicated by a stable signal id.
- **ProactiveRunner**: one time-boxed agent turn.
  - Builds a prompt: "You are Chief. Here is the day. Decide whether anything
    warrants a Home update. If yes, call render_home with at most one question
    card. Read-only tools only; if consequential work is needed, call
    create_task to dispatch a task, which will ask for approval. Do not send,
    pay, delete or book. If nothing is worth it, do nothing."
  - Uses the Pocket catalog skill and `render_home`.
  - Separates "Home card" from "notification": only high urgency asks for a
    notification.
  - Records the run and its outcome; backoff on failure.
- **Scheduling** (shipped): check on launch, on resume, and every 15 minutes
  while the app is open. Closed-app WorkManager runs are the next slice; there is
  no half-working always-on service in this release.
- **Delivery and feedback**:
  - Home updates through the same `render_home` path as Chat.
  - One question card with choices; a choice is an A2UI action that routes to
    Chat as a visible prompt.
  - Dismiss/snooze on the card writes the signal id and reason to the store and
    memory; the same signal is not shown again for a cooldown.
  - An Activity screen lists runs, cards, notifications, accepted/dismissed, and
    lets the user pause, lower frequency, or turn proactivity off.

## The proactive Home page

A run may produce a Home with:
- the date and a short greeting;
- weather if it changed or matters for the day;
- the next one or two calendar items and the gaps;
- tasks due or overdue;
- one question worth asking now, with two or three choices and a primary
  action, in the "Chief is asking" card from the design;
- a quiet, low-confidence update is a single card, no question;
- if nothing matters, leave the previous Home alone or show "Nothing needs
  you." Never manufacture a card to fill space.

The asking card is the important one. A good question is specific, grounded in
the observed day, and answerable in one tap: "The 9:30 with Dana overlaps the
school run. Move it, ask Dana to 10:30, or skip the run?" It is not "How can I
help today?"

## Safety rules

- Read-only background. No send, pay, delete, book or irreversible action in
  the proactive run. Consequential work is dispatched with `create_task`;
  only a task subagent may park it on the approval card, with consent given by
  `Allow` or a scoped `Always allow` (no Deny button).
- One question card at a time; no duplicate signals; quiet hours; daily cap.
- Sensitive data (health, finance, IDs) is never put in a notification body;
  the card can say "a finance item needs a decision."
- The prompt payload stays on-device until the model call; say so in Settings.
- A failed run never retries in a loop; backoff and record.
- The user can edit memory, dismiss, snooze, pause, and inspect every run.

## Data sources

Shipped in 0.7.0:

1. **Device calendar** through `CalendarContract` (`READ_CALENDAR`), read-only:
   next 24 hours, title, start/end, location, all-day. The Proactivity screen
   asks for the permission; the app never writes an event.
2. **Weather** from Open-Meteo for a city saved on the Proactivity screen.
   Geocoding and the forecast are keyless, and no location permission is used.
3. **Memory** entries, already app-owned.

Both are written to `workspace/.pocket/day.json` before a proactive run and
before a Chat turn. The `pocket-day.ts` extension exposes `read_day`, so asking
"what does today look like?" in Chat uses the same calendar and weather the
board was built from. The guest never gets the permission or the key; it reads
the app's snapshot.

Calendar times are epoch millis converted to the device's local zone, and the
snapshot carries a `timeLabel` so the agent does not convert them again. Weather
uses the unit chosen in Proactivity; the default follows the device locale
(US → °F, elsewhere → °C), and the resolved place includes region and country.

Still missing:

- **Local tasks.** The Tasks screen is still a placeholder, so due/overdue is not
  a signal yet. This is the next useful source, not a notification service.
- **Mail/messages.** Nango connectors exist, but the proactive run does not use
  them in this release. A second harness racing Chat over `mcp.json` and the
  git/gh proxy is not worth the risk until the run can be isolated properly.
- **Notifications.** This release updates Home only. A quiet board does not
  interrupt; notifications come with the closed-app scheduler.

## What shipped in 0.7.0

- The Pocket A2UI catalog, Home host, `render_home` extension, `home-layout`
  skill, Home-to-Chat actions, and dismiss/snooze.
- The foreground proactive loop: launch, resume and a 15-minute tick; morning
  and next-two-hours calendar signals; device calendar, Open-Meteo weather,
  memory; daily cap, quiet hours, cooldown, seen signals.
- The Proactivity screen: on/off, level, city, calendar permission, last run,
  Run now, Clear Home, Reset.
- Proactive runs are read-only and use a separate Pi session.

Not in this release:

- Closed-app WorkManager runs, notifications, exact alarms.
- The Tasks store.
- Mail/message sources and learned signal weights.
## Task dispatch and approvals (built)

- Proactive runs stay read-only: the gate blocks consequential calls from the
  proactive origin. They compose Home and may post one line with
  `post_to_chat`.
- `create_task` is in the proactive allowlist, so a run can file consequential
  work for a task subagent.
- Only task origins may park a consequential call for approval. The gate blocks
  consequential chat, proactive and review calls with a reason to file a task.
- Consent is the app-owned card above the Chat composer: `Allow` for this call
  or `Always allow` for a scoped tool + command/path rule stored in
  `permissions.json` (revoked in Settings → Permissions). There is no Deny
  button; stop the task from Tasks to refuse, which clears pending cards and
  aborts the turn.
- A waiting task is `TaskStatus.waiting`; the task's 10-minute cap and the
  harness's 15-minute timeout suspend while an approval is pending, so the wait
  has no software timeout. App process death fails a waiting task with
  `approval lost` and clears the card; a stale notification tap shows expired.
- Background approval requests post a high-importance notification on
  `pocketassistant/approvals`; tapping it opens Chat.

## Next

1. WorkManager/foreground runs with a notification, exact-alarm option for
   calendar events, battery and data budgets.
2. The Tasks store, so due/overdue becomes a real signal.
3. Mail/message sources through the connectors, with the same read-only rule.

Cloud/VM parity is not a goal; this is an on-device assistant.

## Decisions taken

1. **Calendar:** device permission, not a Nango connector. Faster, private, and
   works without setup.
2. **Weather:** a city saved on the Proactivity screen, not device location.
3. **Scheduling:** foreground for 0.7.0; WorkManager next.
4. **Default:** normal, at most three runs a day, quiet 22:00–07:00, 45-minute
   cooldown. Quiet is one a day, eager six.
5. **One question card per board.** The prompt enforces it; the catalog does not
   need to.
6. **Separate Pi session** for proactive runs.
7. **Tasks** wait for the next slice; memory and calendar carry this one.