import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/harness_factory.dart';
import 'package:pocketassistant/settings/app_settings.dart';

void main() {
  test('built-in providers get the key; proxied providers get the placeholder', () {
    expect(
      providerEnvironment(providerId: 'openai', key: 'sk-real', proxied: false),
      {'OPENAI_API_KEY': 'sk-real'},
    );
    expect(
      providerEnvironment(
        providerId: 'opencode-go',
        key: 'sk-real',
        proxied: true,
        placeholder: 'proxy-token',
      ),
      {'OPENCODE_API_KEY': 'proxy-token'},
    );
    expect(
      providerEnvironment(providerId: 'custom', key: 'sk-real', proxied: false),
      isEmpty,
    );
  });

  test('Pi starts with the built-in tools and codemode enabled', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    final args = buildPiArgs(settings);

    expect(args, isNot(contains('--no-tools')));
    expect(args, isNot(contains('--no-session')));
    expect(args[args.indexOf('--session-dir') + 1], '/workspace/.pi/sessions');
    expect(args[args.indexOf('--session-id') + 1], 'pocket');
    final index = args.indexOf('--tools');
    expect(index, isNonNegative);
    expect(
      args[index + 1].split(','),
      containsAll(['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls', 'codemode', 'render_home', 'read_day', 'preview_home', 'read_docs', 'read_changelog']),
    );
    final proactive = buildPiArgs(settings, sessionId: 'pocket-proactive');
    expect(proactive[proactive.indexOf('--session-id') + 1], 'pocket-proactive');
  });

  test('perf_report exists only while Developer Tools is on', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    List<String> toolsOf(List<String> args) =>
        args[args.indexOf('--tools') + 1].split(',');

    for (final args in [
      buildPiArgs(settings),
      buildPiArgs(settings, readOnly: true),
      buildPiArgs(settings, readOnly: true, onlyTools: const ['read', 'perf_report']),
    ]) {
      expect(toolsOf(args), isNot(contains('perf_report')));
      expect(toolsOf(args), isNot(contains('perf_deep')));
    }

    expect(
      toolsOf(buildPiArgs(settings, devtools: true)),
      containsAll(['perf_report', 'perf_deep']),
    );
    expect(
      toolsOf(buildPiArgs(settings, readOnly: true, devtools: true)),
      contains('perf_report'),
    );
  });

  test('read-only runs get no write tools', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    final args = buildPiArgs(settings, readOnly: true);
    expect(args[args.indexOf('--session-id') + 1], 'pocket');
    final tools = args[args.indexOf('--tools') + 1].split(',');
    expect(tools, isNot(contains('bash')));
    expect(tools, isNot(contains('edit')));
    expect(tools, isNot(contains('write')));
    expect(tools, containsAll(['read', 'grep', 'find', 'ls', 'codemode', 'render_home', 'read_docs', 'read_changelog', 'post_to_chat']));
  });

  test('a task can narrow the read-only tools but never escape them', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    final args = buildPiArgs(
      settings,
      readOnly: true,
      onlyTools: const ['read', 'grep', 'bash', 'write'],
      extraTools: const ['complete_task', 'block_task'],
    );
    final tools = args[args.indexOf('--tools') + 1].split(',');
    expect(tools, containsAll(['read', 'grep', 'complete_task', 'block_task']));
    expect(tools, isNot(contains('bash')));
    expect(tools, isNot(contains('write')));
    expect(tools, isNot(contains('render_home')));
  });

  test('improvement tools follow the profile allowlist', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    List<String> toolsOf(List<String> args) =>
        args[args.indexOf('--tools') + 1].split(',');

    expect(toolsOf(buildPiArgs(settings)), contains('resolve_improvement'));
    expect(
      toolsOf(buildPiArgs(settings, readOnly: true)),
      isNot(contains('resolve_improvement')),
    );
    expect(
      toolsOf(buildPiArgs(settings, readOnly: true)),
      isNot(contains('propose_improvement')),
    );
    final improvement = buildPiArgs(
      settings,
      readOnly: true,
      extraTools: const ['propose_improvement'],
    );
    expect(toolsOf(improvement), contains('propose_improvement'));
  });

  test('remember is only in the allowlist when memory is on', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    final off = buildPiArgs(settings);
    expect(off[off.indexOf('--tools') + 1].split(','), isNot(contains('remember')));

    final on = buildPiArgs(settings, memoryTool: true);
    expect(on[on.indexOf('--tools') + 1].split(','), containsAll(['remember', 'recall']));
  });

  test('a task run appends its tools and overrides the chat model', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'chat-model';

    final args = buildPiArgs(
      settings,
      readOnly: true,
      sessionId: 'task-t-1',
      extraTools: const ['complete_task', 'block_task'],
      model: 'task-model',
    );

    expect(args[args.indexOf('--session-id') + 1], 'task-t-1');
    expect(args[args.indexOf('--model') + 1], 'task-model');
    final tools = args[args.indexOf('--tools') + 1].split(',');
    expect(tools, containsAll(['complete_task', 'block_task']));

    final chat = buildPiArgs(settings);
    final chatTools = chat[chat.indexOf('--tools') + 1].split(',');
    expect(chatTools, containsAll(['create_task', 'start_task', 'check_tasks']));
    expect(chatTools, isNot(contains('complete_task')));

    final proactive = buildPiArgs(settings, readOnly: true);
    expect(
      proactive[proactive.indexOf('--tools') + 1].split(','),
      isNot(contains('create_task')),
    );
  });

  test('no stored key returns a harness that fails before Pi starts', () async {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'some-model'
      ..hasKey = false;

    final choice = await buildHarness(settings);

    expect(choice.real, isFalse);
    expect(choice.reason, contains('Add an API key in Settings'));
    final events = await choice.harness.send('hello').toList();
    expect(
      events.whereType<AgentFailed>().single.message,
      contains('Add an API key in Settings'),
    );
  });

  test(
    'a provider without a key mapping fails rather than starting Pi',
    () async {
      final settings = AppSettings(dataDir: Directory.systemTemp)
        ..providerId = 'custom'
        ..model = 'some-model'
        ..hasKey = true;

      final choice = await buildHarness(settings);

      expect(choice.real, isFalse);
      final events = await choice.harness.send('hello').toList();
      expect(
        events.whereType<AgentFailed>().single.message,
        contains('Add an API key in Settings'),
      );
    },
  );
}
