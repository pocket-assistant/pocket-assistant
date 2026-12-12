/// The app's public version. Release workflows override it from the build so
/// Settings and the changelog marker match the installed APK.
const String appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.11.1');