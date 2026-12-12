import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'nango_client.dart';

/// Where the key lives. The app uses the platform Keystore; tests use memory, so
/// the first-run flow can be exercised without a device.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class KeystoreSecrets implements SecretStore {
  KeystoreSecrets([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  // A wedged Keystore must fail the setting, not hang the app.
  static const _timeout = Duration(seconds: 5);

  @override
  Future<String?> read(String key) => _storage.read(key: key).timeout(_timeout);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value).timeout(_timeout);

  @override
  Future<void> delete(String key) =>
      _storage.delete(key: key).timeout(_timeout);
}

/// The Nango credential, held by the app and used only from the app.
///
/// The key goes to the Keystore; the file holds the base URL and the last four
/// characters, which is enough to recognise a key without being able to use it.
class ConnectorSettings extends ChangeNotifier {
  ConnectorSettings({
    required Directory dataDir,
    SecretStore? secrets,
    NangoApi Function(String baseUrl, String apiKey)? clientFactory,
    this.validator,
  }) : _directory = dataDir,
       _secrets = secrets ?? KeystoreSecrets(),
       _clientFactory =
           clientFactory ??
           ((baseUrl, apiKey) => NangoClient(baseUrl: baseUrl, apiKey: apiKey));

  static const defaultBaseUrl = 'https://api.nango.dev';
  static const _keyName = 'nango.apiKey';
  static const _fileName = 'connectors.json';

  final Directory _directory;
  final SecretStore _secrets;
  final NangoApi Function(String baseUrl, String apiKey) _clientFactory;

  /// Injected by tests so the first-run flow can be exercised without a socket.
  final Future<void> Function(String baseUrl, String apiKey)? validator;

  String baseUrl = defaultBaseUrl;
  String? keyLast4;
  bool hasKey = false;

  /// Opt-in: let the agent use git and gh. The GitHub token still stays in the
  /// app; the proxy only gives the guest a per-launch token.
  bool gitAccess = false;

  /// Bumped when the background install finishes, so Chat rebuilds the harness
  /// and starts the proxy without another settings change.
  int gitRevision = 0;

  /// A stable id for this install. Nango needs an end user on every connection,
  /// and 'this phone' is the only identity the app honestly has today.
  String installId = '';

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      if (_file.existsSync()) {
        final decoded = jsonDecode(_file.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          baseUrl = (decoded['baseUrl'] as String?) ?? defaultBaseUrl;
          keyLast4 = decoded['keyLast4'] as String?;
          installId = (decoded['installId'] as String?) ?? '';
          gitAccess = decoded['gitAccess'] == true;
        }
      }
    } on FormatException {
      // A corrupt settings file is not worth refusing to start over.
    }
    if (installId.isEmpty) {
      installId = _newInstallId();
      _save();
    }
    try {
      hasKey = (await _secrets.read(_keyName))?.isNotEmpty ?? false;
    } catch (_) {
      hasKey = false;
    }
    notifyListeners();
  }

  Future<String?> readKey() async {
    try {
      return await _secrets.read(_keyName);
    } catch (_) {
      return null;
    }
  }

  /// A client for the stored credential, or null when there is none.
  Future<NangoApi?> client() async {
    final key = await readKey();
    if (key == null || key.isEmpty) return null;
    return _clientFactory(baseUrl, key);
  }

  /// The key is sent to this URL, so only a scheme that protects it is accepted.
  /// Loopback may use http because the request never leaves the phone.
  static void _requireSafeUrl(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host ?? '';
    final loopback =
        host == '127.0.0.1' || host == '::1' || host == 'localhost';
    final safe =
        uri != null &&
        uri.hasAuthority &&
        uri.userInfo.isEmpty &&
        (uri.scheme == 'https' || (uri.scheme == 'http' && loopback));
    if (!safe) {
      throw NangoException(
        400,
        'Use an https Nango URL. Plain http is only allowed for localhost.',
      );
    }
  }

  /// Validates before storing: a saved key that does not work is the worst state
  /// this screen can be in, and it is indistinguishable from a Nango outage.
  /// Throws [NangoException] when Nango refuses the key.
  Future<void> saveKey({required String key, required String url}) async {
    final trimmedKey = key.trim();
    final trimmedUrl = url.trim().isEmpty ? defaultBaseUrl : url.trim();
    _requireSafeUrl(trimmedUrl);

    final validate = validator;
    if (validate != null) {
      await validate(trimmedUrl, trimmedKey);
    } else {
      final probe = _clientFactory(trimmedUrl, trimmedKey);
      try {
        await probe.validateKey();
      } finally {
        probe.close();
      }
    }

    await _secrets.write(_keyName, trimmedKey);
    baseUrl = trimmedUrl;
    keyLast4 = trimmedKey.length <= 4
        ? trimmedKey
        : trimmedKey.substring(trimmedKey.length - 4);
    hasKey = true;
    _save();
    notifyListeners();
  }

  void markGitReady() {
    gitRevision++;
    notifyListeners();
  }

  void setGitAccess(bool enabled) {
    if (gitAccess == enabled) return;
    gitAccess = enabled;
    _save();
    notifyListeners();
  }

  Future<void> removeKey() async {
    try {
      await _secrets.delete(_keyName);
    } catch (_) {
      // Removing a key that is already gone is a success.
    }
    hasKey = false;
    keyLast4 = null;
    _save();
    notifyListeners();
  }

  /// Changing the URL without re-entering the key is a normal thing to do when
  /// moving from cloud to self-hosted; the key is re-validated against it.
  Future<void> saveUrl(String url) async {
    final trimmed = url.trim().isEmpty ? defaultBaseUrl : url.trim();
    _requireSafeUrl(trimmed);
    final key = await readKey();
    if (key != null && key.isNotEmpty) {
      await saveKey(key: key, url: trimmed);
      return;
    }
    baseUrl = trimmed;
    _save();
    notifyListeners();
  }

  static String _newInstallId() {
    final random = Random.secure();
    final bytes = List<int>.generate(8, (_) => random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  void _save() {
    _directory.createSync(recursive: true);
    _file.writeAsStringSync(
      jsonEncode({
        'baseUrl': baseUrl,
        'installId': installId,
        'gitAccess': gitAccess,
        if (keyLast4 != null) 'keyLast4': keyLast4,
      }),
    );
  }
}
