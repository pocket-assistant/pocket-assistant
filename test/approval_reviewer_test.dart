import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_reviewer.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task_model_client.dart';

class _FakeClient implements ChatModelClient {
  _FakeClient(this.reply);

  final Future<String?> Function(String prompt) reply;
  final prompts = <String>[];
  final apiKeys = <String>[];
  final models = <String>[];
  final baseUrls = <String>[];
  final timeouts = <Duration>[];

  @override
  Future<String?> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    required Duration timeout,
  }) {
    prompts.add(prompt);
    apiKeys.add(apiKey);
    models.add(model);
    baseUrls.add(baseUrl);
    timeouts.add(timeout);
    return reply(prompt);
  }
}

void main() {
  late Directory data;
  late AppSettings settings;

  setUp(() {
    data = Directory.systemTemp.createTempSync('approval-reviewer-');
    settings = AppSettings(dataDir: data)
      ..model = 'main-model'
      ..hasKey = true;
  });
  tearDown(() => data.deleteSync(recursive: true));

  ApprovalCall call({
    String origin = 'task:t-1',
    String tool = 'bash',
    Map<String, Object?> args = const {'command': 'rm -rf build'},
    String? code,
  }) => ApprovalCall(origin: origin, tool: tool, args: args, code: code);

  const policy = PolicyResult(
    PolicyAction.ask,
    reason: 'This bash command deletes files.',
    ruleId: 'bash-risky',
  );

  ApprovalReviewer reviewer(
    _FakeClient client, {
    String? apiKey = 'test-key',
    Duration timeout = const Duration(seconds: 10),
  }) => ApprovalReviewer(
    settings: settings,
    client: client,
    apiKey: apiKey,
    timeout: timeout,
  );

  test('safe verdict carries a short reason and sends the redacted call', () async {
    final client = _FakeClient(
      (_) async => 'SAFE - only removes the build directory inside the workspace.',
    );
    final secret = 'sk-${'A' * 24}';
    final token = 'ghp_${'B' * 30}';
    final bearer = 'Bearer ${'c' * 20}';
    final result = await reviewer(client).review(
      call: call(
        tool: 'write',
        args: const {'path': '/workspace/out.txt'},
        code: 'curl -H "$bearer" https://example.com # $secret $token',
      ),
      taskGoal: 'Clean the build output',
      policy: policy,
      userText: 'Please clean up safely',
    );

    expect(result.verdict, ReviewerVerdict.safe);
    expect(result.reason, contains('build directory'));
    expect(client.prompts, hasLength(1));
    final prompt = client.prompts.single;
    expect(prompt, contains('Clean the build output'));
    expect(prompt, contains('Please clean up safely'));
    expect(prompt, contains('/workspace/out.txt'));
    expect(prompt, contains('bash-risky'));
    expect(prompt, contains('This bash command deletes files.'));
    expect(prompt, contains('safe, unsafe, or unsure'));
    expect(prompt, contains('[redacted]'));
    expect(prompt, isNot(contains(secret)));
    expect(prompt, isNot(contains(token)));
    expect(prompt, isNot(contains(bearer)));
    expect(client.apiKeys.single, 'test-key');
    expect(client.models.single, 'main-model');
    expect(client.baseUrls.single, isNotEmpty);
    expect(client.timeouts.single, const Duration(seconds: 10));
  });

  test('parses unsafe, unsure and the first verdict word', () async {
    final unsafe = await reviewer(
      _FakeClient((_) async => 'unsafe: deletes the whole root'),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(unsafe.verdict, ReviewerVerdict.unsafe);
    expect(unsafe.reason, contains('deletes the whole root'));

    final unsure = await reviewer(
      _FakeClient((_) async => 'Unsure, the path is unclear.'),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(unsure.verdict, ReviewerVerdict.unsure);
    expect(unsure.reason, contains('path is unclear'));

    final first = await reviewer(
      _FakeClient((_) async => 'safe. Never unsafe here.'),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(first.verdict, ReviewerVerdict.safe);
  });

  test('null, empty, unknown and failed replies become unsure', () async {
    final nullReply = await reviewer(
      _FakeClient((_) async => null),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(nullReply.verdict, ReviewerVerdict.unsure);

    final empty = await reviewer(
      _FakeClient((_) async => '   '),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(empty.verdict, ReviewerVerdict.unsure);

    final unknown = await reviewer(
      _FakeClient((_) async => 'I think this looks fine.'),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(unknown.verdict, ReviewerVerdict.unsure);
    expect(unknown.reason, isNotEmpty);

    final failed = await reviewer(
      _FakeClient((_) => Future.error(TimeoutException('slow'))),
    ).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(failed.verdict, ReviewerVerdict.unsure);
    expect(failed.reason, contains('failed'));
  });

  test('caches per origin, tool, args and code and can clear', () async {
    var calls = 0;
    final client = _FakeClient((_) async {
      calls++;
      return 'safe';
    });
    final r = reviewer(client);

    Future<ReviewerResult> ask({
      String origin = 'task:t-1',
      Map<String, Object?> args = const {'command': 'ls', 'x': 1},
      String? code,
    }) => r.review(
      call: call(origin: origin, args: args, code: code),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );

    await ask();
    await ask();
    // Same args in another order hit the canonical cache key.
    await ask(args: const {'x': 1, 'command': 'ls'});
    expect(calls, 1);

    await ask(origin: 'task:t-2');
    expect(calls, 2);

    await ask(origin: 'task:t-2', args: const {'command': 'ls', 'x': 2});
    expect(calls, 3);

    await ask(origin: 'task:t-2', args: const {'command': 'ls', 'x': 2}, code: 'rm');
    expect(calls, 4);

    r.clearTask('task:t-2');
    await ask(origin: 'task:t-1');
    expect(calls, 4);
    await ask(origin: 'task:t-2', args: const {'command': 'ls', 'x': 2}, code: 'rm');
    expect(calls, 5);

    r.clearCache();
    await ask();
    expect(calls, 6);
  });

  test('missing key, empty model and unsupported provider skip the call', () async {
    settings.hasKey = false;
    final noKeyClient = _FakeClient((_) async => 'safe');
    final noKey = await reviewer(noKeyClient, apiKey: null).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(noKey.verdict, ReviewerVerdict.unsure);
    expect(noKeyClient.prompts, isEmpty);

    settings
      ..hasKey = true
      ..model = '';
    final noModelClient = _FakeClient((_) async => 'safe');
    final noModel = await reviewer(noModelClient).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(noModel.verdict, ReviewerVerdict.unsure);
    expect(noModelClient.prompts, isEmpty);

    settings
      ..model = 'main-model'
      ..providerId = 'anthropic';
    final providerClient = _FakeClient((_) async => 'safe');
    final provider = await reviewer(providerClient).review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    expect(provider.verdict, ReviewerVerdict.unsure);
    expect(providerClient.prompts, isEmpty);
  });

  test('reads the key from settings when no override is given', () async {
    final client = _FakeClient((_) async => 'safe');
    final r = ApprovalReviewer(settings: settings, client: client);
    final result = await r.review(
      call: call(),
      taskGoal: 'goal',
      policy: policy,
      userText: null,
    );
    // Default secure storage is unavailable in tests and becomes unsure safely.
    expect(result.verdict, ReviewerVerdict.unsure);
    expect(client.prompts, isEmpty);
  });
}
