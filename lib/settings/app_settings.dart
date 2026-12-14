import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../update/release_channel.dart';
import 'model_catalog.dart';

/// One entry in the provider list. Pi ships the ids; we decide which are surfaced.
class ProviderOption {
  const ProviderOption({
    required this.id,
    required this.label,
    this.models = const [],
    this.baseUrl,
    this.note,
  });

  final String id;
  final String label;

  /// Only for providers whose model list we have not fetched yet; OpenCode's is
  /// always fetched, never listed here.
  final List<String> models;

  /// OpenAI-compatible base URL. When present, the model list is fetched from
  /// `\$baseUrl/models` rather than assumed.
  final String? baseUrl;
  final String? note;

  bool get canFetchModels => baseUrl != null;
}

const providerCatalog = <ProviderOption>[
  ProviderOption(
    id: 'opencode-go',
    label: 'OpenCode Go',
    baseUrl: 'https://opencode.ai/inference/go/openai/v1',
    note: 'OpenAI-compatible · model list fetched live',
  ),
  ProviderOption(
    id: 'opencode',
    label: 'OpenCode Zen',
    baseUrl: 'https://opencode.ai/inference/openai/v1',
    note: 'OpenAI-compatible · model list fetched live',
  ),
  ProviderOption(
    id: 'anthropic',
    label: 'Anthropic',
    models: ['claude-sonnet-4-5'],
  ),
  ProviderOption(id: 'openai', label: 'OpenAI', models: ['gpt-5.4']),
  ProviderOption(id: 'google', label: 'Google', models: ['gemini-3-pro']),
  ProviderOption(
    id: 'openrouter',
    label: 'OpenRouter',
    models: ['openrouter/auto'],
  ),
  ProviderOption(
    id: 'radius',
    label: 'Radius',
    models: ['radius/auto'],
    note: 'Pi\'s own gateway',
  ),
];

/// The chosen provider, the fetched model list, and the key — which never appears
/// in this file's JSON. Only its presence is recorded here.
class AppSettings extends ChangeNotifier {
  AppSettings({
    required Directory dataDir,
    FlutterSecureStorage? storage,
    ModelCatalog? catalog,
  }) : _directory = dataDir,
       _storage = storage ?? const FlutterSecureStorage(),
       _catalog = catalog ?? ModelCatalog();

  static const _keyName = 'provider.apiKey';
  static const _fileName = 'provider.json';

  final Directory _directory;
  final FlutterSecureStorage _storage;
  final ModelCatalog _catalog;

  String providerId = 'opencode-go';
  String model = '';

  /// The model a task subagent runs on. Empty means the Chat model, which is
  /// slower but always exists.
  String taskModel = '';

  /// The model that chooses a task's read-only tools. Empty means the Chat
  /// model, the same fallback as the Task model.
  String reviewModel = '';
  String? baseUrl;
  bool hasKey = false;
  List<ModelInfo> models = const [];
  DateTime? modelsFetchedAt;
  String? lastFetchError;
  ReleaseChannel releaseChannel = ReleaseChannel.stable;

  Directory get dataDir => _directory;

  ProviderOption get provider => providerCatalog.firstWhere(
    (p) => p.id == providerId,
    orElse: () => providerCatalog.first,
  );

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      if (_file.existsSync()) {
        final decoded = jsonDecode(_file.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          providerId = (decoded['providerId'] as String?) ?? providerId;
          model = (decoded['model'] as String?) ?? model;
          taskModel = (decoded['taskModel'] as String?) ?? taskModel;
          reviewModel = (decoded['reviewModel'] as String?) ?? reviewModel;
          baseUrl = decoded['baseUrl'] as String?;
          releaseChannel = ReleaseChannel.fromName(decoded['releaseChannel']);
          final raw = decoded['models'];
          if (raw is List) {
            models = raw
                .whereType<Map<String, Object?>>()
                .map(ModelInfo.fromJson)
                .toList(growable: false);
          }
          final at = decoded['modelsFetchedAt'] as String?;
          if (at != null) modelsFetchedAt = DateTime.tryParse(at);
        }
      }
    } on FormatException {
      // A corrupt settings file is not worth failing startup over.
    }
    // A provider that no longer exists (the removed custom option) would show the
    // default's label while still failing its key lookup; reset it instead.
    if (!providerCatalog.any((p) => p.id == providerId)) {
      providerId = providerCatalog.first.id;
      model = '';
      taskModel = '';
      reviewModel = '';
      baseUrl = null;
    }
    // A model we did not fetch is a guess, and a guessed id fails at the first
    // request. If this provider can fetch, an empty cache means no model yet.
    if (provider.canFetchModels && models.isEmpty) {
      model = '';
      taskModel = '';
      reviewModel = '';
    }
    try {
      final stored = await _storage
          .read(key: _keyName)
          .timeout(const Duration(seconds: 5));
      hasKey = stored?.isNotEmpty ?? false;
    } catch (_) {
      hasKey = false;
    }
    notifyListeners();
  }

  Future<void> selectProvider(ProviderOption option) async {
    // Tapping the provider that is already selected is a no-op: resetting here
    // would silently wipe the chosen model and break Chat.
    if (option.id == providerId) return;
    providerId = option.id;
    baseUrl = option.baseUrl;
    model = option.models.isNotEmpty ? option.models.first : '';
    // The old provider's task and review model ids mean nothing here.
    taskModel = '';
    reviewModel = '';
    models = const [];
    modelsFetchedAt = null;
    lastFetchError = null;
    notifyListeners();
    await _save();
    if (option.canFetchModels) await refreshModels();
  }

  Future<void> selectModel(String value) async {
    model = value;
    notifyListeners();
    await _save();
  }

  Future<void> selectTaskModel(String value) async {
    taskModel = value;
    notifyListeners();
    await _save();
  }

  Future<void> selectReviewModel(String value) async {
    reviewModel = value;
    notifyListeners();
    await _save();
  }

  Future<void> setReleaseChannel(ReleaseChannel value) async {
    if (releaseChannel == value) return;
    releaseChannel = value;
    notifyListeners();
    await _save();
  }

  Future<void> setKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _keyName).timeout(_keystoreTimeout);
      hasKey = false;
    } else {
      await _storage
          .write(key: _keyName, value: trimmed)
          .timeout(_keystoreTimeout);
      hasKey = true;
    }
    notifyListeners();
    // The point of the key is to talk to the provider, so fetching the list is
    // the proof it works — not a separate step the user has to guess at.
    if (hasKey && provider.canFetchModels) await refreshModels();
  }

  static const _keystoreTimeout = Duration(seconds: 5);

  Future<String?> readKey() =>
      _storage.read(key: _keyName).timeout(_keystoreTimeout);

  /// Runtime installation lives outside this file, but it decides whether Chat
  /// can start Pi. Screens call this so Chat re-resolves without an app restart.
  void runtimeChanged() => notifyListeners();

  /// Fetches the provider's model list. Failures are kept on the object rather
  /// than thrown, so the screen can show why instead of an empty list.
  Future<void> refreshModels() async {
    final option = provider;
    final url = option.baseUrl;
    if (url == null) return;
    lastFetchError = null;
    notifyListeners();
    try {
      final key = await readKey();
      final fetched = await _catalog.fetch(baseUrl: url, apiKey: key);
      models = fetched;
      modelsFetchedAt = DateTime.now();
      // Do not auto-pick: the first model alphabetically is not a decision the
      // app should make on the user's behalf.
      await _save();
    } catch (e) {
      lastFetchError = e.toString();
    }
    notifyListeners();
  }

  Future<void> _save() async {
    _directory.createSync(recursive: true);
    _file.writeAsStringSync(
      jsonEncode({
        'providerId': providerId,
        'model': model,
        'taskModel': taskModel,
        'reviewModel': reviewModel,
        'releaseChannel': releaseChannel.name,
        if (baseUrl != null) 'baseUrl': baseUrl,
        if (modelsFetchedAt != null)
          'modelsFetchedAt': modelsFetchedAt!.toIso8601String(),
        'models': models.map((m) => m.toJson()).toList(),
      }),
    );
  }
}
