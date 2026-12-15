# lib/screens + lib/app.dart — the shell and its design language

- `app.dart` owns the shell: three tabs kept alive in `TabStack` (`Home`, `Chat`, `Tasks`; a `Stack` of `Offstage` pages, not an `IndexedStack`) with a short cross-slide on a horizontal swipe of the page or the bar (`Shell._select`/`_swipeEnd`), and the bottom bar's oval on the current tab. Proactivity and Settings (which opens Providers) are reached from the menu, not the bar.
- Home is the agent-composed A2UI surface. Its actions route through `Shell._onHomeAction` into `ChatScreenState.ask`; `dismiss_home` is the one action that clears and snoozes instead of waking the model.
- Chat is one session: status line and a final answer, no tool cards. Chat is read-only and dispatches work as tasks. The composer holds attachments and dictation, and Send bounces. The app-owned approval card sits above it (see below).
- Home reloads when its tab is selected, and shows a composing state while a proactive run is in flight, so a Chat-written board is visible on return.
- Design language: `Pd` tokens from `lib/theme/tokens.dart`, the white cards on canvas, the small kickers and pills, 12-hour times (`2:34 PM`, never 24-hour), no new colours. `ScreenMenu` is the shared top bar; Chat adds the Chief identity in its centre.
- The update pill sits above the Chat and Tasks composers; the tab-bar banner belongs to Home. Reference implementation: `ComposerUpdatePill`/`UpdateBanner` in `lib/widgets/update_banner.dart`.
- Dictation records locally and transcribes on-device with whisper.cpp; a transcript of only whisper sound tags is silence, not speech.
- The approval card is app-owned and sits above the Chat composer, fed by `ApprovalController` (FIFO queue, one request at a time with a count). It shows `Allow`, `Always allow` and `Deny`; Deny refuses that one call while the task continues. It previews tool/args/script and the reviewer reason, and is not a Home `QuestionCard` (a Home action becomes a new Chat turn and cannot answer a blocking task). Stopping or cancelling the task from Tasks still aborts it and clears its card. Settings → Permissions lists and revokes scoped `Always allow` rules; a notification tap for a missing request shows expired.
- Screens observe controllers; they do not own timers or business rules that belong in `lib/agent`, `lib/tasks`, `lib/proactive`, `lib/approvals` or `lib/a2ui`.

Tests: `test/app_test.dart`, `test/chat_test.dart`, `test/chat_composer_test.dart`, `test/tasks_screen_test.dart`.
