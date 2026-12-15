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
    'resolve_improvement',
    'propose_improvement',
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
      final outside = _outsideRedirect(command) ?? _outsideTee(command);
      if (outside != null) {
        return PolicyResult(
          PolicyAction.ask,
          reason: 'Writing outside /workspace needs approval: $outside',
          ruleId: 'bash-redirect-outside-workspace',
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
      final server = _mcpServer(tool);
      if (server == null || !call.allowedMcpServers.contains(server)) {
        final label = server == null ? 'tool "$tool"' : 'server "$server"';
        if (task) {
          return PolicyResult(
            PolicyAction.ask,
            reason: 'MCP $label is not on this task allowlist.',
            ruleId: 'mcp-unlisted',
          );
        }
        return _blockNonTask(call.origin, 'calling MCP $label');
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
    if (_safeTools.contains(tool)) {
      return const PolicyResult(PolicyAction.allow);
    }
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

  /// `mcp__<server>__<tool>` is how Pi names MCP tools; the bare
  /// `server__tool` form is kept for legacy names. Null means unparseable.
  String? _mcpServer(String tool) {
    if (tool.startsWith('mcp__')) {
      final rest = tool.substring(5);
      final end = rest.indexOf('__');
      return end <= 0 ? null : rest.substring(0, end);
    }
    final end = tool.indexOf('__');
    return end <= 0 ? null : tool.substring(0, end);
  }

  /// The first bash redirection target outside /workspace, if any. Quoted
  /// strings are skipped and fd duplications (`2>&1`, `>&2`, `&>-`) are not
  /// files; a full shell parser is out of scope, so expansions (`~`, `$VAR`)
  /// and `cd` are not modelled.
  String? _outsideRedirect(String command) {
    final n = command.length;
    var i = 0;
    while (i < n) {
      final c = command[i];
      if (c == "'" || c == '"') {
        final quote = c;
        i++;
        while (i < n && command[i] != quote) {
          if (quote == '"' && command[i] == '\\' && i + 1 < n) i++;
          i++;
        }
        i++;
        continue;
      }
      if (c == '\\' && i + 1 < n) {
        i += 2;
        continue;
      }
      var opLen = 0;
      if (c == '&' && i + 1 < n && command[i + 1] == '>') {
        opLen = i + 2 < n && command[i + 2] == '>' ? 3 : 2;
      } else if ((c == '1' || c == '2') &&
          i + 1 < n &&
          command[i + 1] == '>' &&
          (i == 0 || ' \t\r\n;|&()'.contains(command[i - 1]))) {
        opLen = i + 2 < n && command[i + 2] == '>' ? 3 : 2;
      } else if (c == '>') {
        opLen = i + 1 < n && command[i + 1] == '>' ? 2 : 1;
      }
      if (opLen == 0) {
        i++;
        continue;
      }
      var j = i + opLen;
      // `2>&1`, `>&2`, `>&-`: duplicating or closing a descriptor, not a file.
      if (j < n && command[j] == '&') {
        i = j + 1;
        continue;
      }
      while (j < n && (command[j] == ' ' || command[j] == '\t')) {
        j++;
      }
      final target = StringBuffer();
      while (j < n) {
        final ch = command[j];
        if (ch == "'" || ch == '"') {
          final quote = ch;
          j++;
          while (j < n && command[j] != quote) {
            if (quote == '"' && command[j] == '\\' && j + 1 < n) j++;
            target.write(command[j]);
            j++;
          }
          if (j < n) j++;
          continue;
        }
        if (ch == '\\' && j + 1 < n) {
          target.write(command[j + 1]);
          j += 2;
          continue;
        }
        if (' \t\r\n;|&<>()'.contains(ch)) break;
        target.write(ch);
        j++;
      }
      final path = target.toString();
      if (path == '-' || path == '&-') {
        i = j;
        continue;
      }
      if (path.isNotEmpty && path != '/dev/null' && !_isInsideWorkspace(path)) {
        return path;
      }
      i = j;
    }
    return null;
  }

  /// The first `tee` path argument outside /workspace, if any. Redirection
  /// operators and fd duplications are tokenized but not treated as commands;
  /// expansions and env prefixes are out of scope like above.
  String? _outsideTee(String command) {
    final words = _bashWords(command);
    var commandStart = true;
    var skipNext = false;
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      if (word == ';' || word == '|' || word == '&&' || word == '||') {
        commandStart = true;
        skipNext = false;
        continue;
      }
      if (word == '>' || word == '<') {
        skipNext = true;
        continue;
      }
      if (skipNext) {
        skipNext = false;
        continue;
      }
      if (!commandStart) continue;
      commandStart = false;
      if (word != 'tee') continue;
      for (var j = i + 1; j < words.length; j++) {
        final arg = words[j];
        if (arg == ';' ||
            arg == '|' ||
            arg == '&&' ||
            arg == '||' ||
            arg == '>' ||
            arg == '<') {
          break;
        }
        if (arg.isEmpty || arg.startsWith('-')) continue;
        if (arg != '/dev/null' && !_isInsideWorkspace(arg)) return arg;
      }
    }
    return null;
  }

  List<String> _bashWords(String command) {
    final words = <String>[];
    final n = command.length;
    var i = 0;
    while (i < n) {
      final c = command[i];
      if (c == ' ' || c == '\t' || c == '\r') {
        i++;
        continue;
      }
      if (c == '\n' || c == ';') {
        words.add(';');
        i++;
        continue;
      }
      if (c == '|') {
        if (i + 1 < n && command[i + 1] == '|') {
          words.add('||');
          i += 2;
        } else {
          words.add('|');
          i++;
        }
        continue;
      }
      if (c == '&') {
        if (i + 1 < n && command[i + 1] == '&') {
          words.add('&&');
          i += 2;
          continue;
        }
        if (i + 1 < n && command[i + 1] == '>') {
          i += i + 2 < n && command[i + 2] == '>' ? 3 : 2;
          words.add('>');
          continue;
        }
        words.add(';');
        i++;
        continue;
      }
      var opLen = 0;
      if (c == '<') {
        opLen = i + 1 < n && command[i + 1] == '<' ? 2 : 1;
      } else if (c == '>') {
        opLen = i + 1 < n && command[i + 1] == '>' ? 2 : 1;
      } else if ((c == '1' || c == '2') &&
          i + 1 < n &&
          command[i + 1] == '>' &&
          (i == 0 || ' \t\r\n;|&()'.contains(command[i - 1]))) {
        opLen = i + 2 < n && command[i + 2] == '>' ? 3 : 2;
      }
      if (opLen > 0) {
        i += opLen;
        if (i < n && command[i] == '&') {
          i++;
          while (i < n && !' \t\r\n;|&<>()'.contains(command[i])) {
            i++;
          }
          continue;
        }
        words.add(c == '<' ? '<' : '>');
        continue;
      }
      if (c == '(' || c == ')') {
        words.add(';');
        i++;
        continue;
      }
      final word = StringBuffer();
      while (i < n) {
        final ch = command[i];
        if (' \t\r\n;|&<>()'.contains(ch)) break;
        if (ch == "'" || ch == '"') {
          final quote = ch;
          i++;
          while (i < n && command[i] != quote) {
            if (quote == '"' && command[i] == '\\' && i + 1 < n) i++;
            word.write(command[i]);
            i++;
          }
          if (i < n) i++;
          continue;
        }
        if (ch == '\\' && i + 1 < n) {
          word.write(command[i + 1]);
          i += 2;
          continue;
        }
        word.write(ch);
        i++;
      }
      words.add(word.toString());
    }
    return words;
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
    final h = host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    return h == 'localhost' ||
        h == '::1' ||
        h == '0.0.0.0' ||
        h == '127.0.0.1' ||
        h.startsWith('127.') ||
        h.endsWith('.localhost');
  }
}
