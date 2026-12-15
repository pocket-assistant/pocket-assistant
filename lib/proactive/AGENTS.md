# lib/proactive — the day, read-only

- A run is app work, not the user's conversation: it uses its own session on a warm background worker (or a cold-start read-only Pi when there is no pool). It never appends to Chat. The gate enforces the proactive origin as read-only: consequential calls are blocked with a reason to file a task.
- It skips when there is no provider key or model — there is nothing it could do — and `CalendarAccess` reads time out after 5 s so a stalled permission channel cannot leave the app composing forever.
- `day_context.dart` builds the prompt from the device calendar, Open-Meteo weather, memory and the last outcome, and writes `workspace/.pocket/day.json`. Chat writes the same snapshot before a turn, and `pocket-day.ts` exposes it as `read_day`, so both answer from one day.
- It needs calendar permission (Proactivity screen) and a weather city to know the day; without either it still runs from time and memory, and it never invents an event.
- Read-only, gated origin. Its primary output is Home via `render_home`; `post_to_chat` is the optional one-line transcript post, which lands as a labelled Chief bubble (Chat drains `chat-post.jsonl`). Among task tools, proactive may only `create_task`, so the run can dispatch consequential work; the gate blocks every other consequential call and only the dispatched task can park an approval card and notification. Do not rely on the prompt for read-only: the gate enforces the proactive origin, and a proactive run never opens a card.
- Chat cancels a live run before a user turn (`onBeforeSend`), so a proactive turn never competes with the user's.
- `lib/background/` wakes a closed app through WorkManager; that path has no pool and keeps the named session.
- It may compose Home, never invent an event, a time or an amount.

Tests: `test/proactive_test.dart` (store, off hours, session, posting, prompt).
