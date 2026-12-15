# android/ — the shell

- `minSdk = 37`: Android 17 only. The release is `app.pocketassistant`; debug is `.debug` with `-debug` in the version name, its own data, runtime and key, and no updater.
- `useLegacyPackaging = true` and `keepDebugSymbols` are load-bearing: jniLibs must extract to `nativeLibraryDir` or PRoot cannot execute the runtime. Do not "modernise" them.
- Kotlin is a thin bridge, one channel per concern: `RuntimeChannel` (native lib dir, install), `UpdateChannel` (APK install), `DevToolsChannel` (adb/pairing), `PairingChannel`, `BackgroundChannel` (WorkManager), `ApprovalChannel` (approval notifications), and the inline `pocketassistant/permissions` channel in `MainActivity` (notifications and calendar permissions). Keep logic in Dart.
- `ApprovalChannel` uses the `pocketassistant/approvals` method channel and the high-importance `approvals` notification channel. Its `PendingIntent` targets `MainActivity` with `EXTRA_APPROVAL`; `MainActivity` handles it for a cold start (in `configureFlutterEngine`) and a warm tap (in `onNewIntent`), then forwards it to Dart. A tap opens Chat; for a missing request the screen shows expired.
- `AgentService` owns the agent's process lifetime; `ProactiveScheduler`/`ProactiveWorker` and `ImprovementScheduler`/`ImprovementWorker` wake a closed app. A change there needs a device check, not a widget test.
- `android:allowBackup="false"`: the provider key lives in the Keystore and must not be restored onto a device without it.
- Release signing comes from `android/key.properties` (gitignored) or the CI secrets; `flutter build apk --debug` must keep working without it.
