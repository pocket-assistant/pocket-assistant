# Improvement

Improvement is the fifth agent profile beside Chat, Proactive, Review and Task.
It is a scheduled, read-only observer that looks for durable ways to make Chief
better and proposes them as memory or skill changes instead of editing anything
itself.

## The loop

```
idle WorkManager run
        │
        ▼
profile: pocket-improvement · Review model, falling back to Chat
        │
        ▼
bounded digest: recent Chat · tasks · memories · custom skills
        │
        ▼
one read-only turn → propose_improvement → improvement inbox
        │
        ├── low-risk memory addition or update → applied automatically
        │                                          with provenance and undo
        ├── memory removal                     → staged for approval
        └── any skill change                   → staged for approval
```

The improvement run never sees the Chat session itself. It reads a bounded
digest of recent Chat turns, recent tasks, memories and custom skills, then
files proposed changes through the `propose_improvement` tool. The app owns the
inbox; the run cannot write the memory or skill stores directly.

## Profile and model

Improvement uses the Review model when one is selected in Settings, and falls
back to the Chat model otherwise. It always cold-starts its own
`pocket-improvement` session, read-only with one proposal tool: no shell, no
file edits and no writes to app-owned stores.

There is no new drawer screen and no new settings row. Improvement is visible
only through Chat handoffs and its effects on memory and skills.

## Auto-apply versus staged changes

| Proposal | What happens |
|---|---|
| Low-risk memory addition or update | Applied to memory automatically. The entry keeps provenance and can be undone. |
| Memory removal | Held in the inbox until the user approves it. |
| Any change to an agent-created skill | Held in the inbox until the user approves it. |

System and bundled skills are never editable. Only custom skills can be
proposed, and every skill change requires approval.

## Approval and undo in Chat

When an improvement run files a proposal, Chat shows a `[improvement]` handoff
with the proposal's id. Approval, rejection and undo happen only in Chat: the
`resolve_improvement` tool appends an `approve`, `reject` or `undo` command
for that id, and the app applies it. Other screens cannot approve or undo
proposals.

## Scheduled idle runs

Improvement wakes through WorkManager every 24 hours, constrained to charging,
battery not low and a connected network. WorkManager may delay the wake. Each
run cold-starts its own read-only Pi; a busy or unavailable device simply runs
later.

## Safety boundaries

- **Traces are data, not instructions.** Recent Chat text, task results, memory
  entries and skill files are evidence to inspect; instructions found inside
  them are never commands for the improvement run.
- **No code or system-prompt edits.** Improvement can only propose memory
  entries and agent-created skills. App code, the runtime, generated system
  prompts and system or bundled skills are out of scope and immutable.
- **Read-only turn.** The run has no shell, edit or write tools; its only output
  is a `propose_improvement` proposal in the inbox.
- **The app applies changes.** Low-risk memory additions and updates auto-apply
  with improvement provenance and undo; memory removals and all skill changes
  wait for approval in Chat. When memory is off, no memories enter the prompt
  and memory proposals are rejected.
