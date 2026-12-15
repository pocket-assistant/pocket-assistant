import 'approval_types.dart';

/// Decides what a call needs: allowed outright, asked, or blocked by role.
class ApprovalPolicy {
  const ApprovalPolicy();

  static const _safeTools = {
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
  };

  static const _taskMutations = {
    'create_task',
    'start_task',
    'clear_tasks',
    'delete_task',
    'cancel_task',
    'retask',
  };

  static const _deviceWriteTools = {
    'input',
    'install',
    'push',
    'device_input',
    'device_install',
    'device_push',
  };

  static final _modelsRef = RegExp(r'\bmodels\s*\.');
  static final _rm = RegExp(r'\brm\b');
  static final _sudo = RegExp(r'\bsudo\b');
  static final _chmod = RegExp(r'\bchmod\s+(?:-\S+\s+)*777\b');
  static final _pipeShell = RegExp(r'\|\s*(?:sudo\s+)?(?:sh|bash)\b');
  static final _networkTool = RegExp(r'\b(?:curl|wget)\b');
  static final _url = RegExp(
    r'''[a-zA-Z][a-zA-Z0-9+.-]*://[^\s'";|)]+''',
  );

  // Options that consume the next token, so a file name is not read as a host.
  static const _networkValueFlags = {
    '-o',
    '--output',
    '-X',
    '--request',
    '-H',
    '--header',
    '-d',
    '--data',
    '--data-raw',
    '--data-binary',
    '-u',
    '--user',
    '-A',
    '--user-agent',
    '-e',
    '--referer',
    '--connect-timeout',
    '--max-time',
    '-T',
    '--upload-file',
  };

  PolicyResult evaluate(ApprovalCall call, {ApprovalRule? remembered}) {
    final task = call.taskId != null;
    if (task && remembered != null && remembered.matches(call.tool, call.args)) {
      return PolicyResult(
        PolicyAction.allow,
        reason: 'Remembered rule: ${remembered.label}.',
        ruleId: remembered.id,
      );
    }

    final tool = call.tool;
    final modelsScript =
        tool.startsWith('models.') ||
        _modelsRef.hasMatch(call.code ?? '');
    if (modelsScript) {
      if (task) {
        return const PolicyResult(
          PolicyAction.ask,
          reason: 'This script calls the models helper directly.',
          ruleId: 'models-script',
        );
      }
      return _blockNonTask(call.origin, 'scripting the models helper');
    }

    if (tool == 'write' || tool == 'edit') {
      final path = approvalCallPath(call.args);
      if (!task) {
        return _blockNonTask(
          call.origin,
          path == null ? 'changing files' : 'changing $path',
        );
      }
      final inside = path == null || _isInsideWorkspace(path);
      if (inside) return const PolicyResult(PolicyAction.allow);
      return PolicyResult(
        PolicyAction.ask,
        reason: 'Writing outside /workspace needs approval: $path',
        ruleId: 'write-outside-workspace',
      );
    }

    if (tool == 'bash') {
      if (!task) return _blockNonTask(call.origin, 'running shell commands');
      final command = approvalCallCommand(call.args);
      if (_isRiskyBash(command)) {
        return const PolicyResult(
          PolicyAction.ask,
          reason:
              'This bash command deletes, escalates privileges, touches the '
              'network, sets 777 permissions, or pipes into a shell.',
          ruleId: 'bash-risky',
        );
      }
      return const PolicyResult(PolicyAction.allow);
    }

    if (_deviceWriteTools.contains(tool)) {
      if (!task) {
        return _blockNonTask(call.origin, 'changing the device with $tool');
      }
      if (call.devtoolsWrites) {
        return const PolicyResult(PolicyAction.allow);
      }
      return PolicyResult(
        PolicyAction.ask,
        reason: 'This changes the device and needs approval: $tool',
        ruleId: 'device-write',
      );
    }

    if (tool.contains('__')) {
      final server = tool.substring(0, tool.indexOf('__'));
      if (!call.allowedMcpServers.contains(server)) {
        if (task) {
          return PolicyResult(
            PolicyAction.ask,
            reason: 'MCP server "$server" is not on this task allowlist.',
            ruleId: 'mcp-unlisted',
          );
        }
        return _blockNonTask(call.origin, 'calling MCP server "$server"');
      }
      return const PolicyResult(PolicyAction.allow);
    }

    if (_taskMutations.contains(tool)) {
      if (task || call.origin == 'review') {
        return PolicyResult(
          PolicyAction.block,
          reason: call.origin == 'review'
              ? 'Review is read-only: task management ($tool) is not allowed.'
              : 'Tasks cannot create or manage other tasks ($tool).',
        );
      }
      if (call.origin == 'proactive' && tool != 'create_task') {
        return PolicyResult(
          PolicyAction.block,
          reason:
              'Proactive runs may only create tasks with create_task; $tool '
              'is not allowed here.',
        );
      }
      return const PolicyResult(PolicyAction.allow);
    }

    if (task) return const PolicyResult(PolicyAction.allow);
    if (_safeTools.contains(tool)) return const PolicyResult(PolicyAction.allow);
    return _blockNonTask(
      call.origin,
      'calling tool "$tool" which is not on the read-only allowlist',
    );
  }

  PolicyResult _blockNonTask(String origin, String action) {
    if (origin == 'review') {
      return PolicyResult(
        PolicyAction.block,
        reason:
            'Review is read-only: $action is not allowed. Return findings '
            'instead of changing anything.',
      );
    }
    return PolicyResult(
      PolicyAction.block,
      reason:
          'Blocked: $action is not allowed outside a task. File a task with '
          'create_task for writes, deletions, commands, or other '
          'consequential work.',
    );
  }

  bool _isInsideWorkspace(String path) {
    if (!path.startsWith('/')) return true;
    final parts = <String>[];
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isEmpty) return false;
        parts.removeLast();
      } else {
        parts.add(segment);
      }
    }
    return parts.isNotEmpty && parts.first == 'workspace';
  }

  bool _isRiskyBash(String command) {
    if (_rm.hasMatch(command)) return true;
    if (_sudo.hasMatch(command)) return true;
    if (_chmod.hasMatch(command)) return true;
    if (_pipeShell.hasMatch(command)) return true;
    if (_networkTool.hasMatch(command) && _hasNonLoopbackTarget(command)) {
      return true;
    }
    return false;
  }

  bool _hasNonLoopbackTarget(String command) {
    final urls = _url.allMatches(command).toList();
    if (urls.isNotEmpty) {
      for (final match in urls) {
        final uri = Uri.tryParse(match.group(0)!);
        final host = uri?.host ?? '';
        if (host.isEmpty || !_isLoopbackHost(host)) return true;
      }
      return false;
    }
    final tokens = command.trim().split(RegExp(r'\s+'));
    for (var i = 0; i < tokens.length; i++) {
      var token = tokens[i].replaceAll(RegExp(r'''^["']+|["',;]+$'''), '');
      if (token.isEmpty) continue;
      if (_networkValueFlags.contains(token)) {
        i++;
        continue;
      }
      if (token.startsWith('-')) continue;
      if (token == 'curl' || token == 'wget') continue;
      if (token == 'sudo') continue;
      if (!token.contains('.') && !token.contains(':')) continue;
      if (token.startsWith('/') || token.startsWith('./')) continue;
      final String host;
      if (token.startsWith('[')) {
        final end = token.indexOf(']');
        host = end > 1 ? token.substring(1, end) : token;
      } else {
        host = token.contains(':') ? token.split(':').first : token;
      }
      if (!_isLoopbackHost(host)) return true;
    }
    return false;
  }

  bool _isLoopbackHost(String host) {
    final h = host
        .toLowerCase()
        .replaceAll('[', '')
        .replaceAll(']', '');
    return h == 'localhost' ||
        h == '::1' ||
        h == '0.0.0.0' ||
        h == '127.0.0.1' ||
        h.startsWith('127.') ||
        h.endsWith('.localhost');
  }
}
