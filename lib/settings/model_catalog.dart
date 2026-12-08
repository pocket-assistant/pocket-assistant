import 'dart:convert';
import 'dart:io';

/// One model as the provider reports it.
class ModelInfo {
  const ModelInfo({required this.id, required this.name, this.description});

  final String id;
  final String name;
  final String? description;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        if (description != null) 'description': description,
      };

  static ModelInfo fromJson(Map<String, Object?> json) => ModelInfo(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? (json['id'] as String?) ?? '',
        description: json['description'] as String?,
      );
}

/// Fetches the model list from an OpenAI-compatible `/models` endpoint.
///
/// Nothing is hardcoded: a model list copied into the app is wrong the week after
/// it is written, and a wrong model id fails at the first request rather than at
/// selection time where it could be caught.
class ModelCatalog {
  ModelCatalog({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  Future<List<ModelInfo>> fetch({
    required String baseUrl,
    String? apiKey,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse('${baseUrl.replaceAll(RegExp(r'/+\$'), '')}/models');
    final request = await _client.getUrl(uri).timeout(timeout);
    if (apiKey != null && apiKey.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    }
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');

    final response = await request.close().timeout(timeout);
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != 200) {
      throw HttpException(
        '${response.statusCode} from $uri$bodyPreview(body)',
      );
    }

    final decoded = jsonDecode(body);
    final list = decoded is Map ? decoded['data'] : decoded;
    if (list is! List) throw const FormatException('/models did not return a list');

    final models = <ModelInfo>[];
    for (final entry in list) {
      if (entry is Map<String, Object?>) {
        final info = ModelInfo.fromJson(entry);
        if (info.id.isEmpty) continue;
        // chat models only: an image or embedding id in a chat picker is a trap
        final type = entry['type'];
        if (type is String && type != 'chat') continue;
        models.add(info);
      }
    }
    models.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return models;
  }

  void close() => _client.close(force: true);

  static String bodyPreview(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '';
    return ': ${trimmed.length > 160 ? '${trimmed.substring(0, 160)}…' : trimmed}';
  }
}
