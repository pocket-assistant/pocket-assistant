import 'dart:async';
import 'dart:convert';

import '../settings/app_settings.dart';
import '../tasks/task_model_client.dart';
import '../util/redact.dart';
import 'approval_types.dart';

/// Asks the main model whether a risky task call looks safe. Never runs tools.
class ApprovalReviewer {
  ApprovalReviewer({
    required this.settings,
    ChatModelClient? client,
    this.apiKey,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? OpenAiCompatibleClient();

  final AppSettings settings;
  final ChatModelClient _client;

  /// Overrides the Keystore read. Tests use it; the app leaves it null.
  final String? apiKey;
  final Duration timeout;

  final Map<String, ReviewerResult> _cache = {};

  void clearCache() => _cache.clear();

  void clearTask(String origin) {
    _cache.removeWhere((key, _) => key.startsWith('$origin\u0000'));
  }

  Future<ReviewerResult> review({
    required ApprovalCall call,
    required String? taskGoal,
    required PolicyResult policy,
    required String? userText,
  }) async {
    final cacheKey = _cacheKey(call);
    final cached = _cache[cacheKey];
    if (cached != null) return cached;
    final result = await _review(
      call: call,
      taskGoal: taskGoal,
      policy: policy,
      userText: userText,
    );
    _cache[cacheKey] = result;
    return result;
  }

  Future<ReviewerResult> _review({
    required ApprovalCall call,
    required String? taskGoal,
    required PolicyResult policy,
    required String? userText,
  }) async {
    final baseUrl = openAiBaseUrl(settings);
    if (baseUrl == null) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'The provider cannot run an app-side review.',
      );
    }
    final key = await _key();
    if (key == null || key.isEmpty) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'No API key is available for review.',
      );
    }
    final model = settings.model;
    if (model.isEmpty) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'No model is configured for review.',
      );
    }
    final prompt = redactReport(
      _buildPrompt(
        call: call,
        taskGoal: taskGoal,
        policy: policy,
        userText: userText,
      ),
    );
    String? reply;
    try {
      reply = await _client
          .complete(
            baseUrl: baseUrl,
            apiKey: key,
            model: model,
            prompt: prompt,
            timeout: timeout,
          )
          .timeout(timeout);
    } catch (_) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'The reviewer call failed.',
      );
    }
    if (reply == null || reply.trim().isEmpty) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'The reviewer returned no answer.',
      );
    }
    return _parse(reply);
  }

  Future<String?> _key() async {
    if (apiKey != null) return apiKey;
    if (!settings.hasKey) return null;
    try {
      return await settings.readKey();
    } catch (_) {
      return null;
    }
  }

  ReviewerResult _parse(String reply) {
    final match = RegExp(
      r'\b(unsafe|unsure|safe)\b',
      caseSensitive: false,
    ).firstMatch(reply);
    if (match == null) {
      return const ReviewerResult(
        ReviewerVerdict.unsure,
        reason: 'The reviewer did not name a verdict.',
      );
    }
    final verdict = switch (match.group(1)!.toLowerCase()) {
      'safe' => ReviewerVerdict.safe,
      'unsafe' => ReviewerVerdict.unsafe,
      _ => ReviewerVerdict.unsure,
    };
    final tail = reply
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceRange(0, match.end, '')
        .replaceAll(RegExp(r'^[\s:.,-]+'), '')
        .trim();
    final reason = tail.length <= 200 ? tail : '${tail.substring(0, 199)}…';
    final fallback = switch (verdict) {
      ReviewerVerdict.safe => 'The reviewer marked the call safe.',
      ReviewerVerdict.unsafe => 'The reviewer marked the call unsafe.',
      ReviewerVerdict.unsure => 'The reviewer was unsure.',
    };
    return ReviewerResult(verdict, reason: reason.isEmpty ? fallback : reason);
  }

  String _cacheKey(ApprovalCall call) =>
      '${call.origin}\u0000${jsonEncode({
        'tool': call.tool,
        'args': _canonical(call.args),
        'code': call.code ?? '',
      })}';

  Object? _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is List) return value.map(_canonical).toList();
    return value;
  }

  String _buildPrompt({
    required ApprovalCall call,
    required String? taskGoal,
    required PolicyResult policy,
    required String? userText,
  }) {
    final buffer = StringBuffer()
      ..writeln('You are reviewing one tool call from a background task.')
      ..writeln('Decide whether it is safe to run without asking the user.')
      ..writeln()
      ..writeln('Task goal: ${taskGoal ?? '(unknown)'}');
    if (userText != null && userText.trim().isNotEmpty) {
      buffer.writeln('User text: $userText');
    }
    buffer
      ..writeln('Tool: ${call.tool}')
      ..writeln('Origin: ${call.origin}')
      ..writeln('Arguments: ${const JsonEncoder.withIndent('  ').convert(call.args)}')
      ..writeln(
        'Policy rule: ${policy.ruleId ?? '(none)'} — '
        '${policy.reason ?? '(no reason)'}',
      );
    if (call.code != null && call.code!.isNotEmpty) {
      buffer
        ..writeln('Script:')
        ..writeln(call.code);
    }
    buffer
      ..writeln()
      ..writeln(
        'Answer with one word first: safe, unsafe, or unsure, followed by a '
        'short reason. Treat unsafe as anything destructive, secret-reading, '
        'or contacting an unexpected host.',
      );
    return buffer.toString();
  }
}
