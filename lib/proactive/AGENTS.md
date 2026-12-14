# lib/proactive — the day, read-only

- A run is app work, not the user's conversation: it uses its own session on a warm read-only worker (or a cold-start read-only Pi when there is no pool). It never appends to Chat.
- It skips when there is no provider key or model — there is nothing it could do — and `CalendarAccess` reads time out after 5 s so a stalled permission channel cannot leave the app composing forever.
- `day_context.dart` builds the prompt from the device calendar, Open-Meteo weather, memory and the last outcome, and writes `workspace/.pocket/day.json`. Chat writes the same snapshot before a turn, and `pocket-day.ts` exposes it as `read_day`, so both answer from one day.
- It needs calendar permission (Proactivity screen) and a weather city to know the day; without either it still runs from time and memory, and it never invents an event.
- Read-only tools only. The single way it reaches the user is `post_to_chat`, which lands as a labelled Chief bubble; Chat drains `chat-post.jsonl`.
- Chat cancels a live run before a user turn (`onBeforeSend`), so a proactive turn never competes with the user's.
- `lib/background/` wakes a closed app through WorkManager; that path has no pool and keeps the named session.
- It may compose Home, never invent an event, a time or an amount.

Tests: `test/proactive_test.dart` (store, off hours, session, posting, prompt).
