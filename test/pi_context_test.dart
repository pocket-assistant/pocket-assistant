import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/memory/memory_store.dart';
import 'package:pocketassistant/runtime/pi_context.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';
import 'package:pocketassistant/skills/skill_store.dart';

void main() {
  late Directory data;
  late RuntimeLayout layout;

  setUp(() {
    data = Directory.systemTemp.createTempSync('pi-context-');
    Directory('${data.path}/rootfs').createSync(recursive: true);
    layout = RuntimeLayout(dataDir: data, nativeLibraryDir: '/libs');
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('writes memory, enabled skills and the remember extension', () async {
    final memory = MemoryStore(dataDir: data);
    await memory.load();
    memory.add('Lives in Austin, TX', kind: MemoryKind.about);
    final skills = SkillStore(dataDir: data);
    await skills.load();

    PiContextWriter(layout).write(memory: memory, skills: skills);

    final agents = File('${data.path}/rootfs/root/.pi/agent/AGENTS.md');
    expect(agents.existsSync(), isTrue);
    expect(agents.readAsStringSync(), contains('Lives in Austin, TX'));
    expect(agents.readAsStringSync(), contains('pocket-assistant-memory'));
    // The operating rules ride along with every write, memory or not.
    expect(agents.readAsStringSync(), contains('Operating rules'));
    expect(agents.readAsStringSync(), contains('[proactive]'));
    expect(agents.readAsStringSync(), contains('[improvement]'));
    expect(agents.readAsStringSync(), contains('approval card'));
    expect(agents.readAsStringSync(), contains('resolve_improvement'));
    expect(
      agents.readAsStringSync(),
      contains('Chat, proactive, review and improvement runs are read-only'),
    );
    expect(agents.readAsStringSync(), contains('create_task'));
    expect(agents.readAsStringSync(), contains('approval gate'));
    expect(agents.readAsStringSync(), contains('improvement traces'));
    expect(agents.readAsStringSync(), contains('safety rail, not a sandbox'));
    expect(
      agents.readAsStringSync(),
      contains('never edits code, system prompts, or system or bundled'),
    );

    final skillsDir = Directory('${data.path}/rootfs/root/.pi/agent/skills/pocket');
    expect(File('${skillsDir.path}/morning-brief/SKILL.md').existsSync(), isTrue);
    expect(File('${skillsDir.path}/expense-report/SKILL.md').existsSync(), isFalse);

    final extension = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-memory.ts');
    expect(extension.existsSync(), isTrue);
    expect(extension.readAsStringSync(), contains('registerTool'));

    final home = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-home.ts');
    expect(home.existsSync(), isTrue);
    expect(home.readAsStringSync(), contains('render_home'));

    final day = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-day.ts');
    expect(day.existsSync(), isTrue);
    expect(day.readAsStringSync(), contains('read_day'));

    final preview = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-preview.ts');
    expect(preview.existsSync(), isTrue);
    expect(preview.readAsStringSync(), contains('preview_home'));
    expect(preview.readAsStringSync(), contains('preview-request.json'));
    expect(preview.readAsStringSync(), contains('home.png.meta.json'));

    final docs = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-docs.ts');
    expect(docs.existsSync(), isTrue);
    expect(docs.readAsStringSync(), contains('read_docs'));

    final changelog = File(
      '${data.path}/rootfs/root/.pi/agent/extensions/pocket-changelog.ts',
    );
    expect(changelog.existsSync(), isTrue);
    expect(changelog.readAsStringSync(), contains('read_changelog'));
    expect(changelog.readAsStringSync(), contains('changelog.md'));

    final tasks = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-tasks.ts');
    expect(tasks.existsSync(), isTrue);
    expect(tasks.readAsStringSync(), contains('create_task'));
    expect(tasks.readAsStringSync(), contains('complete_task'));
    expect(tasks.readAsStringSync(), contains('approval card'));
    expect(tasks.readAsStringSync(), contains('bash, edit, write'));
    expect(tasks.readAsStringSync(), isNot(contains('Writes are refused')));

    final gate = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-gate.ts');
    expect(gate.existsSync(), isTrue);
    final gateSource = gate.readAsStringSync();
    expect(gateSource, contains('tool_call'));
    expect(gateSource, contains('POCKET_GATE_FILE'));
    expect(gateSource, contains('setTimeout(0)'));
    expect(gateSource, contains('node:http'));
    expect(gateSource, contains('/check'));

    final improvement = File(
      '${data.path}/rootfs/root/.pi/agent/extensions/pocket-improvement.ts',
    );
    expect(improvement.existsSync(), isTrue);
    expect(improvement.readAsStringSync(), contains('propose_improvement'));
    expect(improvement.readAsStringSync(), contains('resolve_improvement'));
    expect(improvement.readAsStringSync(), contains('improvement-inbox.jsonl'));
    expect(improvement.readAsStringSync(), contains('improvement-commands.jsonl'));

    // Perf is Developer Tools only, so a normal build has neither file.
    final perf = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-perf.ts');
    expect(perf.existsSync(), isFalse);
    expect(
      File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-devtools.ts')
          .existsSync(),
      isFalse,
    );
  });

  test('the perf extension follows the Developer Tools switch', () {
    final writer = PiContextWriter(layout);
    final perf = File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-perf.ts');

    writer.write(devtools: true);
    expect(perf.existsSync(), isTrue);
    expect(perf.readAsStringSync(), contains('perf_report'));
    expect(perf.readAsStringSync(), contains('perf.1.jsonl'));
    // Tool durations come from the audit log, not a second copy in perf.jsonl.
    expect(perf.readAsStringSync(), contains('calls.jsonl'));
    expect(perf.readAsStringSync(), contains('layer: "tool"'));

    final devtools = File(
      '${data.path}/rootfs/root/.pi/agent/extensions/pocket-devtools.ts',
    );
    expect(devtools.existsSync(), isTrue);
    expect(devtools.readAsStringSync(), contains('perf_deep'));
    expect(devtools.readAsStringSync(), contains('gfxinfo'));

    writer.write();
    expect(perf.existsSync(), isFalse);
  });

  test('the rules are written even when memory was never passed', () {
    PiContextWriter(layout).write();

    final agents = File('${data.path}/rootfs/root/.pi/agent/AGENTS.md');
    expect(agents.existsSync(), isTrue);
    expect(agents.readAsStringSync(), contains('Operating rules'));
    expect(agents.readAsStringSync(), contains('pocket-assistant-memory'));
  });

  test('memory off keeps the rules and drops the remembered facts', () async {
    final memory = MemoryStore(dataDir: data);
    await memory.load();
    memory.add('Lives in Austin, TX');
    final skills = SkillStore(dataDir: data);
    await skills.load();
    final writer = PiContextWriter(layout);
    writer.write(memory: memory, skills: skills);

    memory.setRememberAcrossChats(false);
    writer.write(memory: memory, skills: skills);

    final agents = File('${data.path}/rootfs/root/.pi/agent/AGENTS.md');
    expect(agents.readAsStringSync(), contains('Operating rules'));
    expect(agents.readAsStringSync(), isNot(contains('Lives in Austin, TX')));
    expect(File('${data.path}/rootfs/root/.pi/agent/extensions/pocket-memory.ts').existsSync(), isFalse);
    expect(File('${data.path}/rootfs/root/.pi/agent/skills/pocket/morning-brief/SKILL.md').existsSync(), isTrue);
  });

  test('a user-written AGENTS.md without the marker is left alone', () async {
    final memory = MemoryStore(dataDir: data);
    await memory.load();
    memory.setRememberAcrossChats(false);
    final skills = SkillStore(dataDir: data);
    await skills.load();
    final file = File('${data.path}/rootfs/root/.pi/agent/AGENTS.md');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('my own instructions');

    PiContextWriter(layout).write(memory: memory, skills: skills);

    expect(file.readAsStringSync(), 'my own instructions');
  });
}
