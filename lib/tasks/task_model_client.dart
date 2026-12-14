import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../settings/app_settings.dart';

/// One app-side model call: an OpenAI-compatible chat completion, not a Pi turn.
/// It never starts the runtime, reads the guest or mints MCP.
abstract class ChatModelClient {
  /// The assistant's text, or null when the provider cannot be reached, rejects
  /// the key, or answers nothing. Implementations do not throw.
  Future<String?> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    required Duration timeout,
  });
}

/// The providers whose API the app can call itself. Anthropic and Google are not
/// OpenAI-shaped, so naming and review fall back to the agent's hint there.
const _openAiProviders = {
  'opencode-go',
  'opencode',
  'openai',
  'openrouter',
  'radius',
};

const _defaultBaseUrls = {
  'openai': 'https://api.openai.com/v1',
  'openrouter': 'https://openrouter.ai/api/v1',
  'radius': 'https://radius.pi.dev/v1',
};

/// The base URL for an app-side call, or null when this provider is unsupported.
String? openAiBaseUrl(AppSettings settings) {
  if (!_openAiProviders.contains(settings.providerId)) return null;
  return settings.baseUrl ??
      settings.provider.baseUrl ??
      _defaultBaseUrls[settings.providerId];
}

class OpenAiCompatibleClient implements ChatModelClient {
  OpenAiCompatibleClient({HttpClient? http}) : _http = http ?? HttpClient();

  final HttpClient _http;

  @override
  Future<String?> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    required Duration timeout,
  }) async {
    try {
      final uri = Uri.parse(
        '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions',
      );
      final request = await _http.postUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'model': model,
          'messages': [
            {'role': 'user', 'content': prompt},
          ],
          'stream': false,
        }),
      );
      final response = await request.close().timeout(timeout);
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode != 200) {
        debugPrint('task model: ${response.statusCode} from $uri');
        return null;
      }
      final decoded = jsonDecode(body);
      final choices = decoded is Map ? decoded['choices'] : null;
      if (choices is! List || choices.isEmpty) return null;
      final choice = choices.first;
      final message = choice is Map ? choice['message'] : null;
      final content = message is Map ? message['content'] : null;
      if (content is! String) return null;
      final trimmed = content.trim();
      return trimmed.isEmpty ? null : trimmed;
    } catch (e) {
      debugPrint('task model: $e');
      return null;
    }
  }
}
