import 'dart:convert';
import 'dart:io';

/// A failure from Nango that the UI should say out loud rather than swallow.
class NangoException implements Exception {
  NangoException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  bool get isAuthFailure => statusCode == 401 || statusCode == 403;

  @override
  String toString() => 'Nango $statusCode: $message';
}

class NangoConnection {
  const NangoConnection({
    required this.id,
    required this.providerConfigKey,
    this.createdAt,
    this.tags = const {},
  });

  final String id;
  final String providerConfigKey;
  final DateTime? createdAt;
  final Map<String, String> tags;

  /// What the Connectors screen shows: the integration, not the raw id.
  String get integration => providerConfigKey;
}

/// A short-lived agent session: the MCP URL Pi connects to and the token it uses.
class NangoAgentSession {
  const NangoAgentSession({
    required this.sessionId,
    required this.sessionToken,
    required this.mcpUrl,
    required this.expiresAt,
  });

  final String sessionId;
  final String sessionToken;
  final String mcpUrl;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt.subtract(const Duration(minutes: 1)));
}

/// A hosted connect session: the link a user opens to authorize an integration.
class NangoConnectSession {
  const NangoConnectSession({required this.token, this.connectLink, required this.expiresAt});

  final String token;
  final String? connectLink;
  final DateTime expiresAt;
}

/// Nango's HTTP API, callable from the app so the API key never enters the guest.
///
/// Four calls is the whole of what the Connectors screens need: prove the key, list
/// what is connected, mint an agent session for Pi, mint a connect session for the
/// user. Everything else Nango offers is somebody else's problem until it is not.
class NangoClient {
  NangoClient({
    required String baseUrl,
    required this.apiKey,
    HttpClient? http,
  })  : baseUrl = Uri.parse(baseUrl.trim().replaceAll(RegExp(r'/+$'), '')),
        _http = http ?? HttpClient();

  final Uri baseUrl;
  final String apiKey;
  final HttpClient _http;

  /// Proves the key works. A saved key that does not is the worst state this
  /// screen can be in, so the first save calls this and refuses to store a failure.
  Future<void> validateKey() async {
    await _send('GET', '/connections', query: {'limit': '1'});
  }

  Future<List<NangoConnection>> connections({int limit = 200}) async {
    final body = await _send('GET', '/connections', query: {'limit': '$limit'});
    final raw = body['connections'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, Object?>>().map(_connection).toList(growable: false);
  }

  /// One session per connected integration is how the agent ends up calling
  /// `github` rather than `nango`: the scoping happens here.
  Future<NangoAgentSession> createAgentSession({
    Map<String, String> tags = const {},
    Map<String, Object?>? toolset,
    List<String>? integrations,
  }) async {
    final body = await _send('POST', '/sessions', payload: {
      if (tags.isNotEmpty)
        'tenant': {
          'connections': {
            'any': [
              {'tags': tags},
            ],
          },
        },
      'toolset': ?toolset,
      'integrations': ?integrations,
    });
    final data = body['data'];
    if (data is! Map<String, Object?>) {
      throw NangoException(200, 'session response had no data');
    }
    return NangoAgentSession(
      sessionId: (data['session_id'] ?? '').toString(),
      sessionToken: (data['session_token'] ?? '').toString(),
      mcpUrl: (data['mcp_url'] ?? '').toString(),
      expiresAt: DateTime.tryParse((data['expires_at'] ?? '').toString()) ??
          DateTime.now().add(const Duration(minutes: 10)),
    );
  }

  Future<NangoConnectSession> createConnectSession({
    Map<String, String> tags = const {},
    List<String>? allowedIntegrations,
  }) async {
    final body = await _send('POST', '/connect/sessions', payload: {
      if (tags.isNotEmpty) 'tags': tags,
      'allowed_integrations': ?allowedIntegrations,
    });
    final data = body['data'];
    if (data is! Map<String, Object?>) {
      throw NangoException(200, 'connect session response had no data');
    }
    return NangoConnectSession(
      token: (data['token'] ?? '').toString(),
      connectLink: data['connect_link']?.toString(),
      expiresAt: DateTime.tryParse((data['expires_at'] ?? '').toString()) ??
          DateTime.now().add(const Duration(minutes: 10)),
    );
  }

  NangoConnection _connection(Map<String, Object?> json) {
    final tags = json['tags'];
    return NangoConnection(
      id: (json['id'] ?? json['connection_id'] ?? '').toString(),
      providerConfigKey: (json['provider_config_key'] ?? json['provider'] ?? '').toString(),
      createdAt: DateTime.tryParse((json['created'] ?? json['created_at'] ?? '').toString()),
      tags: tags is Map
          ? {for (final entry in tags.entries) entry.key.toString(): entry.value.toString()}
          : const {},
    );
  }

  Future<Map<String, Object?>> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? payload,
  }) async {
    final uri = baseUrl.replace(
      path: baseUrl.path + path,
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final request = await _http.openUrl(method, uri);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (payload != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(payload)));
    }

    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NangoException(response.statusCode, _message(text));
    }
    if (text.trim().isEmpty) return const {};
    final decoded = jsonDecode(text);
    return decoded is Map<String, Object?> ? decoded : const {};
  }

  /// Nango's error bodies are JSON with a message or an `error`; anything else is
  /// still worth showing rather than replacing with 'request failed'.
  static String _message(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final message = decoded['message'] ?? decoded['error'];
        if (message != null) return message.toString();
      }
    } on FormatException {
      // fall through to the raw body
    }
    final trimmed = body.trim();
    if (trimmed.isEmpty) return 'no response body';
    return trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
  }

  void close() => _http.close(force: true);
}
