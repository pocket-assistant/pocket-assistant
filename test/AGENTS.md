# test/ — how these tests are built

- Widget tests inject `settingsOverride` and a fake harness. They never touch `path_provider`, `flutter_secure_storage`, a camera or the runtime; if you do, expect `MissingPluginException` and fake HTTP 400s.
- Runtime, store and proxy tests use temp directories (`Directory.systemTemp.createTempSync`), a fake `DeviceExecutor` or a loopback `HttpServer`. No device, no network.
- The RPC layer is tested with a fake process (`test/rpc_harness_test.dart`); Chat with a fake `ComposerPicker`; the app shell with `PocketAssistantApp(settingsOverride: …)`.
- A test that builds the whole app must not `pumpAndSettle`: the shell starts real background work that a fake-async test cannot finish. Use bounded pumps and take the tree down before the test ends (`settleShell` in `app_test.dart`).
- Assert behaviour, not timings, commit hashes or log text. Do not `sleep` to win a race — fix the scheduling or use a `Completer`.
- Every fixed bug keeps the test that would have caught it; a test that cannot fail without the fix is the point.

Run: `flutter test`, `flutter test test/task_controller_test.dart`, `flutter test --plain-name "…"`.
