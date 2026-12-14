import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../settings/app_settings.dart';
import '../tasks/task_model_client.dart';
import 'approval_controller.dart';
import 'approval_policy.dart';
import 'approval_reviewer.dart';
import 'approval_types.dart';
import 'permission_store.dart';

class GateSession {
  GateSession({
    required this.token,
    required this.url,
    required this.origin,
    this.devtoolsWrites = false,
    Set<String> allowedMcpServers = const {},
    ApprovalController? approvals,
    void Function(GateSession session)? onClose,
  }) : allowedMcpServers = {...allowedMcpServers},
       // ignore: prefer_initializing_formals
       _approvals = approvals,
       // ignore: prefer_initializing_formals
       _onClose = onClose;

  final String token;
  final String url;
  String origin;
  bool devtoolsWrites;
  Set<String> allowedMcpServers;

  final ApprovalController? _approvals;
  final void Function(GateSession session)? _onClose;
  final Set<String> _pending = {};
  bool _closed = false;

  bool get hasPending => _pending.isNotEmpty;

  void cancelPending() {
    if (_pending.isEmpty) return;
    final ids = _pending.toList();
    _pending.clear();
    _approvals?.cancelIds(ids);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    cancelPending();
    _onClose?.call(this);
  }
}

typedef TaskGoalLookup = String? Function(String origin);

/// Loopback HTTP endpoint that the guest's approval hook calls before a tool.
class ApprovalGate {
  ApprovalGate({
    required AppSettings settings,
    required this.approvals,
    required this.rules,
    ChatModelClient? modelClient,
    this.goalFor,
    Duration reviewerTimeout = const Duration(seconds: 10),
  }) : policy = const ApprovalPolicy(),
       _reviewer = ApprovalReviewer(
         settings: settings,
         client: modelClient,
         timeout: reviewerTimeout,
       );

  final ApprovalController approvals;
  final PermissionStore rules;
  ApprovalPolicy policy;
  TaskGoalLookup? goalFor;

  final ApprovalReviewer _reviewer;
  final Random _random = Random.secure();
  final Map<String, GateSession> _sessions = {};
  HttpServer? _server;
  Future<HttpServer>? _starting;
  int _seq = 0;

  Future<GateSession> openSession({
    required String origin,
    bool devtoolsWrites = false,
    Set<String> allowedMcpServers = const {},
  }) async {
    final server = await _ensureServer();
    String token;
    do {
      final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
      token = base64UrlEncode(bytes);
    } while (_sessions.containsKey(token));
    final session = GateSession(
      token: token,
      url: 'http://127.0.0.1:${server.port}',
      origin: origin,
      devtoolsWrites: devtoolsWrites,
      allowedMcpServers: allowedMcpServers,
      approvals: approvals,
      onClose: _removeSession,
    );
    _sessions[token] = session;
    return session;
  }

  Future<void> close() async {
    final sessions = _sessions.values.toList();
    for (final session in sessions) {
      session.close();
    }
    _sessions.clear();
    final starting = _starting;
    if (starting != null) {
      try {
        await starting;
      } catch (_) {
        // The bind already failed; nothing to close.
      }
    }
    final server = _server;
    _server = null;
    if (server != null) await server.close(force: true);
  }

  Future<HttpServer> _ensureServer() {
    final existing = _server;
    if (existing != null) return Future.value(existing);
    return _starting ??= _bind();
  }

  Future<HttpServer> _bind() async {
    try {
      final bound = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = bound;
      bound.listen(_handle, onError: (_) {});
      return bound;
    } finally {
      _starting = null;
    }
  }

  void _removeSession(GateSession session) {
    if (identical(_sessions[session.token], session)) {
      _sessions.remove(session.token);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.uri.path != '/check') {
        await _respond(request, HttpStatus.notFound, 'block', 'Unknown path.');
        return;
      }
      if (request.method != 'POST') {
        await _respond(
          request,
          HttpStatus.methodNotAllowed,
          'block',
          'Use POST.',
        );
        return;
      }
      final String body;
      try {
        body = await utf8.decoder.bind(request).join();
      } catch (_) {
        return;
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        await _respond(
          request,
          HttpStatus.badRequest,
          'block',
          'Malformed JSON.',
        );
        return;
      }
      if (decoded is! Map) {
        await _respond(
          request,
          HttpStatus.badRequest,
          'block',
          'Expected a JSON object.',
        );
        return;
      }
      final json = Map<String, Object?>.from(decoded);
      final token = json['token'];
      if (token is! String || token.isEmpty) {
        await _respond(
          request,
          HttpStatus.badRequest,
          'block',
          'Missing token.',
        );
        return;
      }
      final session = _sessions[token];
      if (session == null || session._closed) {
        await _respond(
          request,
          HttpStatus.forbidden,
          'block',
          'Unknown token.',
        );
        return;
      }
      final tool = json['tool'];
      if (tool is! String || tool.isEmpty) {
        await _respond(
          request,
          HttpStatus.badRequest,
          'block',
          'Missing tool.',
        );
        return;
      }
      final Map<String, Object?> args;
      try {
        args = _parseArgs(json['args']);
      } catch (_) {
        await _respond(
          request,
          HttpStatus.badRequest,
          'block',
          'Malformed args.',
        );
        return;
      }
      final rawCall = json['call'];
      final rawParent = json['parent'];
      final rawCode = json['code'];
      final call = ApprovalCall(
        origin: session.origin,
        tool: tool,
        args: args,
        callId: rawCall is String ? rawCall : '',
        parentId: rawParent is String ? rawParent : null,
        code: rawCode is String ? rawCode : null,
        devtoolsWrites: session.devtoolsWrites,
        allowedMcpServers: session.allowedMcpServers,
      );
      final remembered = call.taskId == null
          ? null
          : rules.match(call.tool, call.args);
      final result = policy.evaluate(call, remembered: remembered);
      switch (result.action) {
        case PolicyAction.allow:
          await _respond(
            request,
            HttpStatus.ok,
            'allow',
            result.reason,
            remember: false,
          );
          return;
        case PolicyAction.block:
          await _respond(
            request,
            HttpStatus.ok,
            'block',
            result.reason,
            remember: false,
          );
          return;
        case PolicyAction.ask:
          await _ask(
            request: request,
            session: session,
            call: call,
            result: result,
          );
          return;
      }
    } catch (_) {
      await _respond(
        request,
        HttpStatus.internalServerError,
        'block',
        'Approval check failed.',
      );
    }
  }

  Future<void> _ask({
    required HttpRequest request,
    required GateSession session,
    required ApprovalCall call,
    required PolicyResult result,
  }) async {
    final goal = goalFor?.call(session.origin);
    final review = await _reviewer.review(
      call: call,
      taskGoal: goal,
      policy: result,
      userText: goal,
    );
    if (session._closed || !identical(_sessions[session.token], session)) {
      await _respond(
        request,
        HttpStatus.ok,
        'block',
        'The session is closed.',
        remember: false,
      );
      return;
    }
    switch (review.verdict) {
      case ReviewerVerdict.safe:
        await _respond(
          request,
          HttpStatus.ok,
          'allow',
          review.reason ?? result.reason,
          remember: false,
        );
        return;
      case ReviewerVerdict.unsafe:
        await _respond(
          request,
          HttpStatus.ok,
          'block',
          review.reason ?? 'The reviewer marked the call unsafe.',
          remember: false,
        );
        return;
      case ReviewerVerdict.unsure:
        break;
    }
    final id = 'a-${DateTime.now().microsecondsSinceEpoch}-${_seq++}';
    final approvalRequest = ApprovalRequest(
      id: id,
      origin: session.origin,
      tool: call.tool,
      argsPreview: _clip(_safeJson(call.args), 1000),
      scriptExcerpt: call.code == null || call.code!.isEmpty
          ? null
          : _clip(call.code!, 1500),
      reason: review.reason ?? result.reason,
      ruleId: result.ruleId,
      suggestedRule: ApprovalRule.suggest(call.tool, call.args),
      createdAt: DateTime.now().toUtc(),
    );
    session._pending.add(id);
    final ApprovalDecision decision;
    try {
      decision = await approvals.ask(approvalRequest);
    } finally {
      session._pending.remove(id);
    }
    final allow = decision != ApprovalDecision.deny;
    await _respond(
      request,
      HttpStatus.ok,
      allow ? 'allow' : 'block',
      allow
          ? (result.reason ?? 'Approved by the user.')
          : 'The user denied this call.',
      remember: decision == ApprovalDecision.allowAlways,
    );
  }

  Map<String, Object?> _parseArgs(Object? raw) {
    if (raw == null) return const {};
    final Object? value = raw is String
        ? (raw.trim().isEmpty ? null : jsonDecode(raw))
        : raw;
    if (value == null) return const {};
    if (value is! Map) throw const FormatException('args must be an object');
    return {for (final entry in value.entries) '${entry.key}': entry.value};
  }

  String _safeJson(Map<String, Object?> value) {
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }

  String _clip(String text, int max) {
    if (text.length <= max) return text;
    return '${text.substring(0, max - 1)}…';
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    String decision,
    String? reason, {
    bool remember = false,
  }) async {
    try {
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'decision': decision,
          'reason': reason,
          'remember': remember,
        }),
      );
      await request.response.close();
    } catch (_) {
      // A closed client is not allowed to take the gate down.
    }
  }
}
