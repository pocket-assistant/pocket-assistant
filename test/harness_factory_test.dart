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
      containsAll(['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls', 'codemode', 'render_home', 'read_day', 'preview_home', 'read_docs']),
    );
    final proactive = buildPiArgs(settings, sessionId: 'pocket-proactive');
    expect(proactive[proactive.indexOf('--session-id') + 1], 'pocket-proactive');
  });

  test('read-only runs share the Chat session without write tools', () {
    final settings = AppSettings(dataDir: Directory.systemTemp)
      ..providerId = 'opencode-go'
      ..model = 'deepseek-v4.1-flash';

    final args = buildPiArgs(settings, readOnly: true);
    expect(args[args.indexOf('--session-id') + 1], 'pocket');
    final tools = args[args.indexOf('--tools') + 1].split(',');
    expect(tools, isNot(contains('bash')));
    expect(tools, isNot(contains('edit')));
    expect(tools, isNot(contains('write')));
    expect(tools, containsAll(['read', 'grep', 'find', 'ls', 'codemode', 'render_home', 'read_docs', 'post_to_chat']));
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
