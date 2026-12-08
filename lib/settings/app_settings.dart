import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One entry in the provider list. Pi ships the ids; we only decide which ones we
/// surface and what they are called.
class ProviderOption {
  const ProviderOption({
    required this.id,
    required this.label,
    required this.models,
    this.note,
    this.custom = false,
  });

  final String id;
  final String label;
  final List<String> models;
  final String? note;

  /// Custom endpoints take a base URL and a protocol rather than a provider id.
  final bool custom;
}

/// Pi's provider ids, plus the one endpoint we care about first.
const providerCatalog = <ProviderOption>[
  ProviderOption(
    id: 'opencode-go',
    label: 'OpenCode Go',
    models: ['opencode/space-bunny-free', 'opencode/grok-code'],
    note: 'OpenAI-compatible · free tier available',
  ),
  ProviderOption(id: 'anthropic', label: 'Anthropic', models: ['claude-sonnet-4-5', 'claude-opus-4-1']),
  ProviderOption(id: 'openai', label: 'OpenAI', models: ['gpt-5.4', 'gpt-5.4-mini']),
  ProviderOption(id: 'google', label: 'Google', models: ['gemini-3-pro', 'gemini-3-flash']),
  ProviderOption(id: 'openrouter', label: 'OpenRouter', models: ['openrouter/auto']),
  ProviderOption(id: 'radius', label: 'Radius', models: ['radius/auto'], note: 'Pi\'s own gateway'),
  ProviderOption(
    id: 'custom',
    label: 'Compatible endpoint',
    models: [],
    note: 'Any OpenAI- or Anthropic-compatible base URL',
    custom: true,
  ),
];

/// The chosen provider and model, plus the key — which never sits in this file's
/// JSON. The key lives in the platform keystore; only its presence is recorded
/// here.
class AppSettings extends ChangeNotifier {
  AppSettings({required Directory dataDir, FlutterSecureStorage? storage})
      : _directory = dataDir,
        _storage = storage ?? const FlutterSecureStorage();

  static const _keyName = 'provider.apiKey';
  static const _fileName = 'provider.json';

  final Directory _directory;
  final FlutterSecureStorage _storage;

  String providerId = 'opencode-go';
  String model = 'opencode/space-bunny-free';
  String? baseUrl;
  bool hasKey = false;

  ProviderOption get provider =>
      providerCatalog.firstWhere((p) => p.id == providerId, orElse: () => providerCatalog.first);

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      if (_file.existsSync()) {
        final decoded = jsonDecode(_file.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          providerId = (decoded['providerId'] as String?) ?? providerId;
          model = (decoded['model'] as String?) ?? model;
          baseUrl = decoded['baseUrl'] as String?;
        }
      }
    } on FormatException {
      // A corrupt settings file is not worth failing startup over.
    }
    try {
      hasKey = (await _storage.read(key: _keyName))?.isNotEmpty ?? false;
    } catch (_) {
      // No keystore available (tests, or a device that refused): treat it as
      // no key rather than failing to start.
      hasKey = false;
    }
    notifyListeners();
  }

  Future<void> selectProvider(ProviderOption option) async {
    providerId = option.id;
    model = option.models.isEmpty ? '' : option.models.first;
    notifyListeners();
    await _save();
  }

  Future<void> selectModel(String value) async {
    model = value;
    notifyListeners();
    await _save();
  }

  Future<void> setKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _keyName);
      hasKey = false;
    } else {
      await _storage.write(key: _keyName, value: trimmed);
      hasKey = true;
    }
    notifyListeners();
  }

  Future<String?> readKey() => _storage.read(key: _keyName);

  Future<void> _save() async {
    _directory.createSync(recursive: true);
    _file.writeAsStringSync(jsonEncode({
      'providerId': providerId,
      'model': model,
      if (baseUrl != null) 'baseUrl': baseUrl,
    }));
  }
}
