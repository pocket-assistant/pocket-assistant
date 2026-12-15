# lib/agent — harness, sessions, workers

`agent_harness.dart` is the only seam (status / delta / settled / failed). A new transport implements it; nothing else learns a second one.

- `harness_factory.buildHarness` gates in this order: provider key, then model, then runtime. Never start Pi without the key — that turns a Settings omission into a process that fails later and less clearly. The reason string is what Chat shows.
- `RpcHarness` speaks Pi's JSONL RPC over stdio: subscribe to stdout once per process, one controller per turn, reset the text buffer per send, and surface `response success:false`, `message_end` errors and process exit. `freshSession: true` sends `new_session` + `get_state` before each prompt and updates `sessionId` for audit and perf; `ephemeral: true` passes `--no-session`. Its 15-minute turn timeout suspends while an approval is pending.
- A refused or timed-out session switch kills the process and fails the run. Reusing old context silently is worse than a visible failure.
- `pi_worker.dart` + `worker_pool.dart`: two warm background workers carrying the read-only tools plus `bash`/`edit`/`write`, built lazily, one build at a time (they share the provider route and the guest context files). FIFO waiters, idempotent `release()`. Chat never touches the pool and the pool never blocks Chat; the pool size is the only background concurrency limit. The gate enforces origin: chat, proactive and review consequential calls are blocked, and only task origins can park for approval.
- Chat is read-only (no `bash`, `edit` or `write`) and keeps the task dispatch tools plus `report_bug`. Sessions: Chat is one session; `pocket-proactive` and `pocket-review` are separate constants; a task runs `task-<id>` or a fresh session on a warm worker. Nothing app-driven appends to the Chat session, which is why no restart is needed before the user's next turn.
- Attachments are prompt strings: copy the pick to `workspace/.pocket/attachments/`, put `@/workspace/…` in the prompt, and keep the display copy in the transcript and `chat.json`.
- `ChatMessage.source` (`you`, `chief`, `proactive`, `task`, `review`) is persisted; an app post is a Chief bubble with a label, and `Conversation` adds one `[proactive] …`-style line to the next prompt, clipped and never repeated.

Tests: `test/rpc_harness_test.dart` (fake process), `test/worker_pool_test.dart`, `test/worker_concurrency_test.dart`.
