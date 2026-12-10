/// One published release, as described by the version.json attached to it.
///
/// The APK URL is deliberately absent: it is built from the repository in
/// [releaseApkUrl], so a tampered manifest cannot redirect the download.
class ReleaseInfo {
  const ReleaseInfo({
    required this.versionCode,
    required this.versionName,
    required this.sha256,
    required this.size,
  });

  final int versionCode;
  final String versionName;
  final String sha256;
  final int size;

  static final _shaPattern = RegExp(r'^[0-9a-f]{64}$');

  bool isNewerThan(int installedVersionCode) => versionCode > installedVersionCode;

  /// Throws [FormatException] on anything unexpected. The manifest is read over
  /// the network, so every field is treated as untrusted until it checks out.
  factory ReleaseInfo.parse(Object? json) {
    if (json is! Map) throw const FormatException('version.json is not an object');
    final code = json['versionCode'];
    final name = json['versionName'];
    final sha = json['sha256'];
    final size = json['size'];
    if (code is! int || code <= 0) {
      throw const FormatException('versionCode is missing');
    }
    if (name is! String || name.isEmpty || name.length > 32) {
      throw const FormatException('versionName is missing');
    }
    if (sha is! String || !_shaPattern.hasMatch(sha.toLowerCase())) {
      throw const FormatException('sha256 is not a hex digest');
    }
    if (size is! int || size <= 0) {
      throw const FormatException('size is missing');
    }
    return ReleaseInfo(
      versionCode: code,
      versionName: name,
      sha256: sha.toLowerCase(),
      size: size,
    );
  }
}
