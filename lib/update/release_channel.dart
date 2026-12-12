/// Where the updater looks for a release.
///
/// Stable uses GitHub's "latest" release, which deliberately excludes
/// prereleases. Canary uses one rolling prerelease with the fixed tag
/// `canary`; its two assets are replaced on every main build, so its download
/// URLs never change and the stable latest release is untouched.
enum ReleaseChannel {
  stable(
    'Stable',
    'one feature-packed release a day',
    'https://github.com/pocket-assistant/pocket-assistant/releases/latest/download/version.json',
    'https://github.com/pocket-assistant/pocket-assistant/releases/latest/download/pocket-assistant.apk',
    'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/latest',
  ),
  canary(
    'Canary',
    'builds from main, updated on every push',
    'https://github.com/pocket-assistant/pocket-assistant/releases/download/canary/version.json',
    'https://github.com/pocket-assistant/pocket-assistant/releases/download/canary/pocket-assistant.apk',
    'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/tags/canary',
  );

  const ReleaseChannel(this.label, this.detail, this.versionUrl, this.apkUrl, this.notesUrl);

  final String label;
  final String detail;
  final String versionUrl;
  final String apkUrl;
  final String notesUrl;

  bool get isCanary => this == ReleaseChannel.canary;

  static ReleaseChannel fromName(Object? value) => ReleaseChannel.values.firstWhere(
        (channel) => channel.name == value,
        orElse: () => ReleaseChannel.stable,
      );
}
