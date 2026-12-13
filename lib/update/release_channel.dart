/// Where the updater looks for a release.
///
/// Stable uses GitHub's "latest" release, which deliberately excludes
/// prereleases. Canary resolves the newest prerelease at check time: every push
/// to main publishes a new prerelease tagged `v<versionName>`, so its manifest
/// and APK URLs move with each build and are built from the resolved tag.
enum ReleaseChannel {
  stable(
    'Stable',
    'one feature-packed release a day',
    'https://github.com/pocket-assistant/pocket-assistant/releases/latest/download/version.json',
    'https://github.com/pocket-assistant/pocket-assistant/releases/latest/download/pocket-assistant.apk',
  ),
  canary(
    'Pre-release',
    'newest pre-release from main',
    null,
    null,
    releasesApi: 'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases?per_page=10',
  );

  const ReleaseChannel(
    this.label,
    this.detail,
    this.versionUrl,
    this.apkUrl, {
    this.releasesApi,
  });

  final String label;
  final String detail;

  /// The manifest to read; null on canary, where the resolved tag decides it.
  final String? versionUrl;
  final String? apkUrl;

  /// The releases list to resolve the newest prerelease from; canary only.
  final String? releasesApi;

  bool get isCanary => this == ReleaseChannel.canary;

  /// Notes for one published build: every release is tagged `v<versionName>`.
  String notesUrlFor(String version) =>
      'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/tags/v$version';

  static ReleaseChannel fromName(Object? value) => ReleaseChannel.values.firstWhere(
        (channel) => channel.name == value,
        orElse: () => ReleaseChannel.stable,
      );
}
