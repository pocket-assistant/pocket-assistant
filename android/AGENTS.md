# android/ — the shell

- `minSdk = 37`: Android 17 only. The release is `app.pocketassistant`; debug is `.debug` with `-debug` in the version name, its own data, runtime and key, and no updater.
- `useLegacyPackaging = true` and `keepDebugSymbols` are load-bearing: jniLibs must extract to `nativeLibraryDir` or PRoot cannot execute the runtime. Do not "modernise" them.
- Kotlin is a thin bridge, one channel per concern: `RuntimeChannel` (native lib dir, install), `UpdateChannel` (APK install), `DevToolsChannel` (adb/pairing), `PairingChannel`, `BackgroundChannel` (WorkManager), and the approval-notification bridge. Keep logic in Dart.
- Approval notifications use the `pocketassistant/approvals` channel at high importance. The `PendingIntent` carries `EXTRA_APPROVAL` and opens Chat for both a cold start (read in `configureFlutterEngine`) and a warm tap (`onNewIntent`), then forwards it to Dart; a tap for a missing request shows expired.
- `AgentService` owns the agent's process lifetime; `ProactiveScheduler`/`ProactiveWorker` wake a closed app. A change there needs a device check, not a widget test.
- `android:allowBackup="false"`: the provider key lives in the Keystore and must not be restored onto a device without it.
- Release signing comes from `android/key.properties` (gitignored) or the CI secrets; `flutter build apk --debug` must keep working without it.
