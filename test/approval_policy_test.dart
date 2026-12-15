import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_policy.dart';
import 'package:pocketassistant/approvals/approval_types.dart';

ApprovalCall call(
  String tool, {
  String origin = 'task:t-1',
  Map<String, Object?> args = const {},
  String? code,
  bool devtoolsWrites = false,
  Set<String> allowedMcpServers = const {},
}) => ApprovalCall(
  origin: origin,
  tool: tool,
  args: args,
  code: code,
  devtoolsWrites: devtoolsWrites,
  allowedMcpServers: allowedMcpServers,
);

void main() {
  const policy = ApprovalPolicy();

  test('a remembered rule allows a task call and reads its rule id', () {
    const rule = ApprovalRule(
      id: 'r-1',
      tool: 'bash',
      scope: 'command:rm -rf build',
      label: 'Allow rm',
    );
    final result = policy.evaluate(
      call('bash', args: const {'command': 'rm -rf build'}),
      remembered: rule,
    );
    expect(result.action, PolicyAction.allow);
    expect(result.ruleId, 'r-1');
    // A different command does not match the remembered rule.
    expect(
      policy.evaluate(
        call('bash', args: const {'command': 'rm -rf /'}),
        remembered: rule,
      ).action,
      PolicyAction.ask,
    );
    // Remembered rules never apply outside a task.
    expect(
      policy.evaluate(
        call('bash', origin: 'chat', args: const {'command': 'rm -rf build'}),
        remembered: rule,
      ).action,
      PolicyAction.block,
    );
  });

  test('task read and inside-workspace writes are allowed', () {
    for (final tool in [
      'read',
      'grep',
      'find',
      'ls',
      'codemode',
      'render_home',
      'read_day',
      'preview_home',
      'read_docs',
      'read_changelog',
      'post_to_chat',
      'remember',
      'recall',
      'check_tasks',
      'complete_task',
      'block_task',
      'report_bug',
      'perf_report',
      'device_info',
      'device_logcat',
      'device_dumpsys',
      'device_screenshot',
      'device_packages',
      'device_activity',
      'perf_deep',
    ]) {
      expect(policy.evaluate(call(tool)).action, PolicyAction.allow, reason: tool);
      expect(
        policy.evaluate(call(tool, origin: 'chat')).action,
        PolicyAction.allow,
        reason: 'chat read-only $tool',
      );
    }
    expect(
      policy.evaluate(call('write', args: const {'path': 'lib/a.dart'})).action,
      PolicyAction.allow,
    );
    for (final key in ['path', 'file_path', 'file', 'target']) {
      expect(
        policy.evaluate(
          call('edit', args: {key: '/workspace/lib/a.dart'}),
        ).action,
        PolicyAction.allow,
        reason: key,
      );
    }
    expect(
      policy.evaluate(call('write', args: const {'path': '/workspace'})).action,
      PolicyAction.allow,
    );
    expect(
      policy.evaluate(call('write')).action,
      PolicyAction.allow,
    );
  });

  test('task writes outside /workspace ask', () {
    for (final path in [
      '/etc/passwd',
      '/tmp/out.txt',
      '/workspace2/a',
      '/workspace-evil/a',
      '/workspace/../etc/passwd',
    ]) {
      final result = policy.evaluate(
        call('write', args: {'path': path}),
      );
      expect(result.action, PolicyAction.ask, reason: path);
      expect(result.ruleId, 'write-outside-workspace');
    }
    expect(
      policy.evaluate(
        call('edit', args: const {'file_path': '/root/.bashrc'}),
      ).ruleId,
      'write-outside-workspace',
    );
  });

  test('task bash is risky for deletion, sudo, chmod, pipes and remote net', () {
    for (final command in [
      'rm -rf build',
      'echo hi && rm file',
      'sudo apt install foo',
      'chmod 777 script.sh',
      'chmod -R 777 /workspace',
      'echo x | sh',
      'cat file | sudo bash',
      'curl https://example.com/data',
      'wget http://evil.test/a',
      'curl http://127.0.0.1:8080 && curl http://example.com',
      'curl example.com',
    ]) {
      final result = policy.evaluate(call('bash', args: {'command': command}));
      expect(result.action, PolicyAction.ask, reason: command);
      expect(result.ruleId, 'bash-risky', reason: command);
    }
    for (final command in [
      'ls -la',
      'echo hello',
      'curl http://127.0.0.1:8080/health',
      'curl http://localhost:3000/api',
      'curl [::1]:8080/health',
      'wget http://127.0.0.1:1/file',
      'curl --version',
    ]) {
      final result = policy.evaluate(call('bash', args: {'command': command}));
      expect(result.action, PolicyAction.allow, reason: command);
    }
    // A single string argument still yields the command.
    expect(
      policy.evaluate(call('bash', args: const {'cmd': 'rm x'})).ruleId,
      'bash-risky',
    );
  });

  test('task bash redirections outside /workspace ask', () {
    for (final command in [
      'echo x > /etc/motd',
      'echo x >> /root/.bashrc',
      'cat a 1> /tmp/out',
      'cat a 1>>/tmp/out',
      'cat a 2> /var/log/x',
      'cat a 2>> /var/log/x',
      'echo x &> /tmp/all',
      'echo x &>> /tmp/all',
      'tee /etc/hosts',
      'echo x | tee -a /root/log',
      'echo x > /workspace/../etc/passwd',
      'echo x > "/etc/quoted path"',
    ]) {
      final result = policy.evaluate(call('bash', args: {'command': command}));
      expect(result.action, PolicyAction.ask, reason: command);
      expect(result.ruleId, 'bash-redirect-outside-workspace', reason: command);
      expect(result.reason, isNotEmpty);
    }
    final named = policy.evaluate(
      call('bash', args: const {'command': 'echo x > /etc/motd'}),
    );
    expect(named.reason, contains('/etc/motd'));

    for (final command in [
      'echo x > /dev/null',
      'cat a 2>/dev/null',
      'echo x >> /dev/null',
      'echo x > out.txt',
      'echo x > /workspace/out.txt',
      'echo x >> /workspace/out.txt',
      'echo x | tee /workspace/out.txt',
      'tee -a /workspace/out.txt',
      'tee /dev/null',
      'echo "a > b"',
      "echo 'x >> /etc/y'",
      'echo hi 2>&1',
      'echo hi >&2',
      'echo hi 1>&2',
      'echo hi &>-',
      'echo "a > /etc/b" | tee /workspace/c',
    ]) {
      final result = policy.evaluate(call('bash', args: {'command': command}));
      expect(result.action, PolicyAction.allow, reason: command);
    }
  });

  test('improvement tools are safe outside tasks', () {
    for (final tool in ['resolve_improvement', 'propose_improvement']) {
      expect(
        policy.evaluate(call(tool, origin: 'chat')).action,
        PolicyAction.allow,
        reason: tool,
      );
    }
  });

  test('models scripts ask in tasks and block outside', () {
    for (final c in [
      call('models.list'),
      call('read', code: 'const x = models.chat("hi")'),
      call('codemode', code: 'models .call()'),
    ]) {
      final result = policy.evaluate(c);
      expect(result.action, PolicyAction.ask);
      expect(result.ruleId, 'models-script');
    }
    for (final c in [
      call('models.list', origin: 'chat'),
      call('read', origin: 'proactive', code: 'models.foo()'),
      call('codemode', origin: 'review', code: 'models.foo()'),
    ]) {
      final result = policy.evaluate(c);
      expect(result.action, PolicyAction.block);
      expect(result.reason, isNotEmpty);
    }
    // A dot without models is harmless.
    expect(policy.evaluate(call('read', code: 'model.a')).action, PolicyAction.allow);
  });

  test('device writes ask unless the task allows devtools writes', () {
    for (final tool in [
      'input',
      'install',
      'push',
      'device_input',
      'device_install',
      'device_push',
    ]) {
      final result = policy.evaluate(call(tool));
      expect(result.action, PolicyAction.ask, reason: tool);
      expect(result.ruleId, 'device-write');
      expect(
        policy.evaluate(call(tool, devtoolsWrites: true)).action,
        PolicyAction.allow,
      );
      expect(
        policy.evaluate(call(tool, origin: 'chat', devtoolsWrites: true)).action,
        PolicyAction.block,
      );
    }
  });

  test('MCP servers ask only when unlisted in tasks', () {
    final unlisted = policy.evaluate(call('mcp__github__list_issues'));
    expect(unlisted.action, PolicyAction.ask);
    expect(unlisted.ruleId, 'mcp-unlisted');

    expect(
      policy.evaluate(
        call(
          'mcp__github__list_issues',
          allowedMcpServers: const {'github'},
        ),
      ).action,
      PolicyAction.allow,
    );
    // Server names can contain underscores or hyphens.
    for (final name in [
      'mcp__google_drive__list_files',
      'mcp__google-drive__list_files',
    ]) {
      final server = name.split('__')[1];
      expect(
        policy.evaluate(
          call(name, allowedMcpServers: {server}),
        ).action,
        PolicyAction.allow,
        reason: name,
      );
      expect(
        policy.evaluate(
          call(name, allowedMcpServers: const {'mcp'}),
        ).action,
        PolicyAction.ask,
        reason: name,
      );
    }
    // Legacy bare server__tool names still work.
    expect(
      policy.evaluate(
        call('github__search', allowedMcpServers: const {'github'}),
      ).action,
      PolicyAction.allow,
    );
    expect(
      policy.evaluate(call('github__search')).action,
      PolicyAction.ask,
    );
    // No second separator: unlisted, not a crash.
    final malformed = policy.evaluate(
      call('mcp__github', allowedMcpServers: const {'github'}),
    );
    expect(malformed.action, PolicyAction.ask);
    expect(malformed.ruleId, 'mcp-unlisted');
    expect(
      policy.evaluate(
        call('mcp__github__list_issues', origin: 'chat'),
      ).action,
      PolicyAction.block,
    );
    expect(
      policy.evaluate(
        call(
          'mcp__github__list_issues',
          origin: 'chat',
          allowedMcpServers: const {'github'},
        ),
      ).action,
      PolicyAction.allow,
    );
  });

  test('chat can dispatch tasks but not consequential tools', () {
    for (final tool in [
      'create_task',
      'start_task',
      'check_tasks',
      'clear_tasks',
      'delete_task',
      'cancel_task',
      'retask',
    ]) {
      expect(
        policy.evaluate(call(tool, origin: 'chat')).action,
        PolicyAction.allow,
        reason: tool,
      );
    }
    for (final c in [
      call('write', origin: 'chat', args: const {'path': 'a'}),
      call('edit', origin: 'chat', args: const {'path': 'a'}),
      call('bash', origin: 'chat', args: const {'command': 'ls'}),
      call('input', origin: 'chat'),
      call('github__search', origin: 'chat'),
      call('models.list', origin: 'chat'),
      call('mystery_tool', origin: 'chat'),
    ]) {
      final result = policy.evaluate(c);
      expect(result.action, PolicyAction.block, reason: c.tool);
      expect(result.reason, contains('create_task'), reason: c.tool);
    }
  });

  test('proactive may only create tasks plus read tools', () {
    for (final tool in ['read', 'grep', 'check_tasks', 'create_task']) {
      expect(
        policy.evaluate(call(tool, origin: 'proactive')).action,
        PolicyAction.allow,
        reason: tool,
      );
    }
    for (final tool in [
      'start_task',
      'clear_tasks',
      'delete_task',
      'cancel_task',
      'retask',
    ]) {
      final result = policy.evaluate(call(tool, origin: 'proactive'));
      expect(result.action, PolicyAction.block, reason: tool);
      expect(result.reason, contains('create_task'), reason: tool);
    }
    final write = policy.evaluate(
      call('write', origin: 'proactive', args: const {'path': 'a'}),
    );
    expect(write.action, PolicyAction.block);
    expect(write.reason, contains('create_task'));
  });

  test('review is read-only and cannot mutate tasks', () {
    for (final tool in [
      'read',
      'grep',
      'check_tasks',
      'post_to_chat',
      'complete_task',
    ]) {
      expect(
        policy.evaluate(call(tool, origin: 'review')).action,
        PolicyAction.allow,
        reason: tool,
      );
    }
    for (final c in [
      call('write', origin: 'review', args: const {'path': 'a'}),
      call('bash', origin: 'review', args: const {'command': 'ls'}),
      call('input', origin: 'review'),
      call('github__search', origin: 'review'),
      call('create_task', origin: 'review'),
      call('delete_task', origin: 'review'),
    ]) {
      final result = policy.evaluate(c);
      expect(result.action, PolicyAction.block, reason: c.tool);
      expect(result.reason, contains('read-only'), reason: c.tool);
    }
  });

  test('tasks cannot run task mutation dispatch tools', () {
    for (final tool in [
      'create_task',
      'start_task',
      'clear_tasks',
      'delete_task',
      'cancel_task',
      'retask',
    ]) {
      final result = policy.evaluate(call(tool));
      expect(result.action, PolicyAction.block, reason: tool);
    }
    // But the task's own completion tools stay allowed.
    expect(policy.evaluate(call('complete_task')).action, PolicyAction.allow);
    expect(policy.evaluate(call('block_task')).action, PolicyAction.allow);
  });
}
