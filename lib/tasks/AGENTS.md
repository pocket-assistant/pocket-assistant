# lib/tasks — schedule, run, review

- The scheduler must never add a future that is already complete. `_startReviews`/`_startRuns` run inside `while (pending.isNotEmpty) { Future.any(...) }`, so an instantly-completed future wins the race, is removed, refilled with the same instant future, and spins in microtasks until Android kills the app (issue #23). `_unreviewed()` skips `_reviewing`; `_run()` guards `_running`; keep both.
- Capacity is the worker pool size (1 without a pool). Reviews start before runs; a freed slot refills immediately, and `pump()` during a run wakes the round instead of waiting for the slowest.
- Agent commands arrive as JSONL in `task-commands.jsonl` (`create`, `done`, `blocked`, `clear`, `delete`, `cancel`, `retask`). `clear` names ids but the app re-checks every one: a `todo` or `running` task is never removed by a stale or hostile command.
- `TaskStore` bounds the file on every write and on load (writing the smaller list back): newest 20 finished tasks, each result's tail in 2,000 characters. Open tasks are never dropped. A plan or review that outlives a delete must not `upsert` the task back.
- Each subagent runs read-only with `complete_task`/`block_task` and a per-worker `POCKET_TASK_FILE`, so two subagents cannot complete each other's task. Its brief says it does not see the chat: block with the missing fact instead of guessing.
- The review is a separate `pocket-review` session (constant kept for the no-pool path) that only reaches the transcript through `post_to_chat`. The Review model's narrower tool list is advisory on a warm worker; `strictTaskTools` cold-starts when it must be enforced.
- A task is delivered when the user sees it, not when the turn ends.

Tests: `test/task_controller_test.dart` (including "a review in flight is not scheduled again", which hangs without the guard), `test/task_store_test.dart`, `test/task_commands_test.dart`, `test/tasks_screen_test.dart`.
