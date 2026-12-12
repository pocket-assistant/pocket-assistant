import 'dart:convert';
import 'package:flutter/foundation.dart';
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
    this.tags = const {},
  });

  final String id;
  final String providerConfigKey;
  final Map<String, String> tags;

  /// What the Connectors screen shows: the integration, not the raw id.
  String get integration => providerConfigKey;

  /// The second line of a connector row. The connection id is a UUID, so only
  /// use it when Nango gave us nothing readable.
  String get subtitle {
    for (final key in const [
      'end_user_display_name',
      'end_user_email',
      'end_user_id',
    ]) {
      final value = tags[key];
      if (value != null && value.isNotEmpty) return value;
    }
    return 'connected';
  }
}

/// One entry in Nango's catalog: the provider, not an integration yet.
class NangoCatalogProvider {
  const NangoCatalogProvider({
    required this.key,
    required this.displayName,
    required this.authMode,
    this.categories = const [],
    this.setupType = 'none',
  });

  final String key;
  final String displayName;
  final String authMode;
  final List<String> categories;

  /// Nango's own word for the setup cost: `nango-managed-app` (their OAuth app, no
  /// client id of yours), `none` (the user authorizes or pastes a token in Connect),
  /// or `required` (you must register an OAuth app first).
  final String setupType;

  /// Whether Connect can work without the user configuring anything in Nango.
  bool get connectsAsIs => setupType != 'required';

  /// Whether Nango's managed OAuth app can create this integration outright.
  bool get usesNangoManagedApp => setupType == 'nango-managed-app';

  String get subtitle {
    if (categories.isEmpty) return authMode.toLowerCase();
    return categories.take(2).join(' · ');
  }
}

/// A short-lived agent session: the MCP URL Pi connects to and the token it uses.
class NangoAgentSession {
  const NangoAgentSession({
    required this.sessionToken,
    required this.mcpUrl,
    required this.expiresAt,
  });

  final String sessionToken;
  final String mcpUrl;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt.subtract(const Duration(minutes: 1)));
}

/// A hosted connect session: the link a user opens to authorize an integration.
class NangoConnectSession {
  const NangoConnectSession({this.connectLink, required this.expiresAt});

  final String? connectLink;
  final DateTime expiresAt;
}

/// What the app needs from Nango, as an interface so screens can be tested
/// without a socket.
abstract interface class NangoApi {
  Future<void> validateKey();
  Future<List<NangoConnection>> connections({int limit});
  Future<List<NangoCatalogProvider>> catalog({String? search, int limit, int page});
  Future<List<String>> integrationTools(String integrationKey, {int limit});
  Future<String> connectionToken(String integration, String connectionId, {bool forceRefresh});
  Future<void> ensureIntegration(String provider, {bool nangoManaged});
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools,
  });
  Future<NangoConnectSession> createConnectSession({
    required String endUserId,
    Map<String, String> tags,
    List<String>? allowedIntegrations,
  });
  void close();
}

/// Nango's HTTP API, callable from the app so the API key never enters the guest.
///
/// Four calls is the whole of what the Connectors screens need: prove the key, list
/// what is connected, mint an agent session for Pi, mint a connect session for the
/// user. Everything else Nango offers is somebody else's problem until it is not.
class NangoClient implements NangoApi {
  NangoClient({
    required String baseUrl,
    required this.apiKey,
    HttpClient? http,
    this.timeout = const Duration(seconds: 10),
  })  : baseUrl = Uri.parse(baseUrl.trim().replaceAll(RegExp(r'/+$'), '')),
        _http = http ?? HttpClient() {
    _http.connectionTimeout = timeout;
  }

  final Uri baseUrl;
  final String apiKey;
  final Duration timeout;
  final HttpClient _http;

  /// Nango pages are small; this only stops a server that ignores `page`.
  static const _maxPages = 100;

  /// Proves the key works. A saved key that does not is the worst state this
  /// screen can be in, so the first save calls this and refuses to store a failure.
  @override
  Future<void> validateKey() async {
    await _send('GET', '/connections', query: {'limit': '1'});
  }

  @override
  Future<List<NangoConnection>> connections({int limit = 200}) async {
    if (limit <= 0) return const [];
    final byId = <String, NangoConnection>{};
    for (var page = 0; page < _maxPages; page++) {
      final body = await _send('GET', '/connections', query: {
        'limit': '$limit',
        'page': '$page',
      });
      final raw = body['connections'];
      if (raw is! List) break;
      var added = 0;
      for (final json in raw.whereType<Map<String, Object?>>()) {
        final connection = _connection(json);
        // A row without connection_id cannot be pinned; showing it would create a
        // connection that looks healthy and fails at the agent session.
        if (connection.id.isEmpty || byId.containsKey(connection.id)) continue;
        byId[connection.id] = connection;
        added++;
      }
      // A short page, or a page that added nothing, means the end. The second
      // condition also stops a server that ignores page.
      if (raw.length < limit || added == 0) break;
    }
    return byId.values.toList(growable: false);
  }

  /// One session per connected integration is how the agent ends up calling
  /// `github` rather than `nango`: the scoping happens here.
  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async {
    final body = await _send('POST', '/sessions', payload: {
      // Pinned by id: tagging was the other route, and a connection that predates
      // the tag is invisible to a tag selector while looking perfectly healthy.
      'tenant': {
        'connections': {
          'pinned': [
            {'integration_id': integration, 'connection_id': connectionId},
          ],
        },
      },
      'toolset': {integration: '*'},
      if (pinnedTools.isNotEmpty) 'pinned_tools': {integration: pinnedTools},
      // The meta tools are what make a session look like Nango to the model; with
      // every tool pinned we want the integration's own tool names instead.
      if (pinnedTools.isNotEmpty)
        'meta_tools': {'nango_tool_search': false, 'nango_execute': false},
    });
    final data = body['data'];
    if (data is! Map<String, Object?>) {
      throw NangoException(200, 'session response had no data');
    }
    return NangoAgentSession(
      sessionToken: (data['session_token'] ?? '').toString(),
      mcpUrl: (data['mcp_url'] ?? '').toString(),
      expiresAt: DateTime.tryParse((data['expires_at'] ?? '').toString()) ??
          DateTime.now().add(const Duration(minutes: 10)),
    );
  }

  @override
  Future<NangoConnectSession> createConnectSession({
    required String endUserId,
    Map<String, String> tags = const {},
    List<String>? allowedIntegrations,
  }) async {
    final body = await _send('POST', '/connect/sessions', payload: {
      // Nango requires an end user even though the schema calls it deprecated:
      // without it the API answers invalid_body on [end_user].
      'end_user': {'id': endUserId},
      if (tags.isNotEmpty) 'tags': tags,
      'allowed_integrations': ?allowedIntegrations,
    });
    final data = body['data'];
    if (data is! Map<String, Object?>) {
      throw NangoException(200, 'connect session response had no data');
    }
    return NangoConnectSession(
      connectLink: data['connect_link']?.toString(),
      expiresAt: DateTime.tryParse((data['expires_at'] ?? '').toString()) ??
          DateTime.now().add(const Duration(minutes: 10)),
    );
  }


  /// Nango's own word for the setup cost. Parsed defensively: guessing `none` here
  /// made the catalogue offer Connect for GitHub, and sending NANGO_MANAGED for a
  /// provider without a managed app answers invalid_union on [credentials, type].
  static String _setupTypeOf(Map<String, Object?> json) {
    final setup = json['setup'];
    if (setup is Map) {
      final type = setup['type'];
      if (type is String && type.isNotEmpty) return type;
      if (setup['nango_managed'] == true) return 'nango-managed-app';
    }
    if (setup is String && setup.isNotEmpty) return setup;
    if (json['nango_managed'] == true) return 'nango-managed-app';
    // Unknown is treated as 'needs setup': better to hide a usable app than to send
    // the user into a browser flow that cannot succeed.
    return 'required';
  }

  NangoConnection _connection(Map<String, Object?> json) {
    final tags = json['tags'];
    return NangoConnection(
      // connection_id is the id the API uses; 'id' is Nango's internal row number,
      // and patching with it answers 'Failed to find connection'.
      id: (json['connection_id'] ?? '').toString(),
      providerConfigKey: (json['provider_config_key'] ?? json['provider'] ?? '').toString(),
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

    final response = await request.close().timeout(timeout);
    final text = await response.transform(utf8.decoder).join().timeout(timeout);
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
        // validation failures carry their detail here, not in message
        final errors = decoded['errors'];
        if (errors is List && errors.isNotEmpty) {
          final first = errors.first;
          if (first is Map) {
            final detail = first['message'];
            final path = first['path'];
            if (detail != null) {
              return path == null ? detail.toString() : '$detail (${path.toString()})';
            }
          }
        }
      }
    } on FormatException {
      // fall through to the raw body
    }
    final trimmed = body.trim();
    if (trimmed.isEmpty) return 'no response body';
    return trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
  }

  @override
  Future<List<NangoCatalogProvider>> catalog({String? search, int limit = 50, int page = 0}) async {
    final body = await _send('GET', '/catalog', query: {
      if (search != null && search.isNotEmpty) 'search': search,
      'limit': '$limit',
      'page': '$page',
    });
    final raw = body['data'];
    if (raw is! List) return const [];
    if (raw.isNotEmpty && raw.first is Map<String, Object?>) {
      // One line per fetch: the catalogue's shape is the thing most likely to differ
      // from its documentation, and this is where we find out.
      debugPrint('nango catalog sample setup: ${((raw.first as Map)['setup']).toString()}');
    }
    return raw.whereType<Map<String, Object?>>().map((json) {
      return NangoCatalogProvider(
        key: (json['name'] ?? '').toString(),
        displayName: (json['display_name'] ?? json['name'] ?? '').toString(),
        authMode: (json['auth_mode'] ?? '').toString(),
        categories: (json['categories'] is List)
            ? (json['categories'] as List).map((c) => c.toString()).toList(growable: false)
            : const [],
        setupType: _setupTypeOf(json),
      );
    }).toList(growable: false);
  }

  /// The authorized access token for a connection. Kept in the app: the git and
  /// gh proxy injects it upstream, so the guest never receives it.
  @override
  Future<String> connectionToken(
    String integration,
    String connectionId, {
    bool forceRefresh = false,
  }) async {
    final body = await _send('GET', '/connections/${Uri.encodeComponent(connectionId)}', query: {
      'provider_config_key': integration,
      if (forceRefresh) 'force_refresh': 'true',
    });
    final credentials = body['credentials'];
    final token = credentials is Map ? credentials['access_token'] : null;
    if (token is! String || token.isEmpty) {
      throw NangoException(200, 'connection $connectionId has no access token');
    }
    return token;
  }

  /// The tools an integration exposes. A session lists none of them unless they
  /// are pinned by name, which is why this has to come first.
  @override
  Future<List<String>> integrationTools(String integrationKey, {int limit = 100}) async {
    if (limit <= 0) return const [];
    final names = <String>{};
    for (var page = 0; page < _maxPages; page++) {
      final body = await _send('GET', '/integrations/$integrationKey/functions', query: {
        'type': 'tool',
        'limit': '$limit',
        'page': '$page',
      });
      final raw = body['data'];
      if (raw is! List) break;
      var added = 0;
      for (final json in raw.whereType<Map<String, Object?>>()) {
        final name = (json['name'] ?? '').toString();
        if (name.isNotEmpty && names.add(name)) added++;
      }
      if (raw.length < limit || added == 0) break;
    }
    return names.toList(growable: false);
  }

  /// Creates an integration for a provider if the environment does not have one.
  /// Nango-managed OAuth apps make this one call, which is what lets the catalog
  /// behave like a store rather than a to-do list for a dashboard.
  @override
  Future<void> ensureIntegration(String provider, {bool nangoManaged = false}) async {
    final credentials = nangoManaged ? {'type': 'NANGO_MANAGED'} : null;
    try {
      await _send('POST', '/integrations', payload: {
        'unique_key': provider,
        'provider': provider,
        // Without this Nango creates the integration expecting your own OAuth app,
        // and the connect flow fails later with "missing client ID, secret and/or
        // scopes" inside the browser, where nothing here can see it.
        'credentials': ?credentials,
      });
      return;
    } on NangoException catch (e) {
      final exists = e.statusCode == 409 ||
          (e.statusCode == 400 && e.message.toLowerCase().contains('already'));
      if (!exists) rethrow;
      debugPrint('nango integration exists: $provider managed=$nangoManaged');
      if (credentials == null) return;
      // Managed credentials cannot be set on an existing integration, and one made
      // before we asked for the managed app has empty credentials forever. Delete and
      // recreate: the integration is a configuration object, not the user's data.
      try {
        await _send('PATCH', '/integrations/$provider', payload: {'credentials': credentials});
        debugPrint('nango integration patched: $provider');
      } on NangoException catch (patchError) {
        // Never delete: connections hang off the integration, so deleting it
        // can take the user's authorizations with it. Make them fix it in Nango.
        throw NangoException(
          patchError.statusCode,
          'Integration "$provider" exists but cannot be switched to the managed app '
          '(${patchError.message}). Fix or remove it in Nango; its connections were left untouched.',
        );
      }
    }
  }

  @override
  void close() => _http.close(force: true);
}
