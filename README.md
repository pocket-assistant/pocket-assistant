# Pocket Assistant

An agent that lives on your phone.

**Status: scaffold.** One screen, one test, no features. Nothing here talks to a model yet.

## Targets

| Platform | Minimum | Tested on |
|---|---|---|
| Android | 17 (API 37) | Galaxy S26 Ultra (`SM-S948U`, Android 17) — **the main test device** |
| iOS | 26 | nothing yet |
| iPadOS | 26 | nothing yet |

iOS and iPadOS ship as one universal app (`TARGETED_DEVICE_FAMILY = "1,2"`, bundle id
`app.pocketassistant`). **iOS builds are out of scope for now** — the Xcode project is
kept in-tree so it does not rot invisibly, and it is excluded from CI until that changes.

## What is in the repository

```
lib/main.dart              one screen
test/app_test.dart         one widget test, so CI tests something real
android/ ios/              platform projects (iOS not built)
docs/ARCHITECTURE.md       decisions taken and the questions still open
```

## Requirements

- Flutter **3.47.2** (stable; pinned in CI — bump deliberately)
- Android SDK with platform **37**, plus a JDK for Gradle (17 or newer)
- Only if you turn iOS on: Xcode 27+, CocoaPods, and a signing team in the Xcode project

## Run

```sh
flutter pub get
flutter run                      # attached device or emulator
flutter test                     # the widget test
flutter analyze --fatal-infos    # what CI runs
flutter build apk --debug
```

## License

Apache-2.0. See [LICENSE](LICENSE).
