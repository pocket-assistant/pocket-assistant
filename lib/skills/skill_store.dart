import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class Skill {
  const Skill({
    required this.id,
    required this.name,
    required this.description,
    required this.body,
    this.icon = 'bolt',
    this.bundled = false,
    this.defaultEnabled = false,
  });

  final String id;
  final String name;
  final String description;
  final String body;
  final String icon;
  final bool bundled;
  final bool defaultEnabled;

  /// The Agent Skills format Pi reads. The body is only loaded when the task
  /// matches the description, so the description has to say when to use it.
  /// Frontmatter is one line per field; a newline in the description would break it.
  String get markdown =>
      '---\nname: $id\ndescription: ${description.replaceAll(RegExp(r'\s+'), ' ')}\n---\n\n$body\n';

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'body': body,
        'icon': icon,
      };
}

/// Bundled skills are real SKILL.md instructions, not app code. Keep the
/// descriptions routing-oriented: they decide whether the model loads the body.
const bundledSkills = <Skill>[
  Skill(
    id: 'morning-brief',
    name: 'Morning brief',
    description: 'Builds a short morning brief from the weather, calendar and tasks. Use when the user asks what today looks like or for a morning update.',
    icon: 'bolt',
    bundled: true,
    defaultEnabled: true,
    body: '''
# Morning brief

Call `read_day` first. Use its time, calendar and weather. If `calendar.granted` is
false, say it is not allowed in Proactivity and continue; never invent an event.
If the snapshot says no day is available yet, say so in one line.

Start with the date and one line on the weather.

Then, in this order:
1. The next two calendar items, with times and any preparation they need.
2. Tasks that are due today or overdue, at most five.
3. One thing worth flagging: a conflict, a tight gap, or something that will slip.

Keep it under 120 words. Do not list things that are already done. If a source is unavailable, say so in one line and continue with the rest.''',
  ),
  Skill(
    id: 'home-layout',
    name: 'Home layout',
    description: 'Composes the Home board with the Pocket A2UI catalog. Use when the user asks to change Home or when a proactive run builds the day page.',
    icon: 'home',
    bundled: true,
    defaultEnabled: true,
    body: '''
# Home layout

Home is one A2UI surface. Replace it in a single `render_home` call with the
complete board; an empty array clears it. The app pins the surface and catalog,
but send them correctly:

```json
[
  {"version":"1.0","createSurface":{"surfaceId":"home","catalogId":"https://pocketassistant.app/a2ui/home.json"}},
  {"version":"1.0","updateComponents":{"surfaceId":"home","components":[]}}
]
```

## Components

Only these exist. Never set a colour, font, radius, pixel size or raw style.

- `Column`, `Row`, `List` — `children` (component ids), `gap` "8"|"12"|"16"|"24",
  `justify` start|center|end|spaceBetween|spaceAround|spaceEvenly,
  `align` start|center|end|stretch, optional `weight`.
- `Card` — `child`, `tone` surface|sand. One subject per card. Do not nest cards.
- `Text` — `text`, `variant` display|title|heading|body|label|caption,
  `tone` ink|muted|faint. `display` is for one large number; `title` is a
  question or headline; `label` is small uppercase.
- `Pill` — `text`, `tone` accent|neutral|green. Status, not headings.
- `Choice` — `title`, optional `subtitle`, `value`, `selected`, `action`.
  One row per option.
- `Button` — `child` (a Text), `variant` primary|borderless, `action`.
- `Divider`, `Icon` (`name`), `Image` (https `url`).

Every action that should reach Chat carries the exact message in
`context.prompt`. A dismiss button uses `{"event":{"name":"dismiss_home"}}`.

## The board

1. Date as a `caption` in `muted`.
2. A `Card` `tone` sand for weather when known: temperature, summary, high and
   rain chance.
3. The next one or two calendar items with time and place, in one `Card`.
4. At most one question card: a `label` "CHIEF IS ASKING", a `title` question,
   two or three `Choice` rows, a primary `Button`, and a borderless "Not now"
   button with `dismiss_home`.

A good question is specific and answerable in one tap:
"The 9:30 with Dana overlaps the school run. Move it, ask Dana for 10:30, or skip
the run?" It is never "How can I help today?".

If the user says Home is wrong or asks to refresh it, call `read_day` first,
then `render_home` with the current board. Do not reuse the old times.

If nothing is worth showing, do not render a board. Never invent an event,
person, price or forecast.

## Example

```json
[
  {"version":"1.0","createSurface":{"surfaceId":"home","catalogId":"https://pocketassistant.app/a2ui/home.json"}},
  {"version":"1.0","updateComponents":{"surfaceId":"home","components":[
    {"id":"root","component":"Column","gap":"12","children":["date","weather","ask"]},
    {"id":"date","component":"Text","variant":"caption","tone":"muted","text":"Friday, 11 December"},
    {"id":"weather","component":"Card","tone":"sand","child":"weatherCol"},
    {"id":"weatherCol","component":"Column","gap":"8","children":["weatherTop","weatherLine"]},
    {"id":"weatherTop","component":"Row","justify":"spaceBetween","align":"center","children":["temp","pill"]},
    {"id":"temp","component":"Text","variant":"display","text":"4°"},
    {"id":"pill","component":"Pill","tone":"accent","text":"rain 60%"},
    {"id":"weatherLine","component":"Text","variant":"body","tone":"muted","text":"Overcast · high 7° · low 2°"},
    {"id":"ask","component":"Card","tone":"surface","child":"askCol"},
    {"id":"askCol","component":"Column","gap":"12","children":["label","q","choices","actions"]},
    {"id":"label","component":"Text","variant":"label","tone":"muted","text":"Chief is asking"},
    {"id":"q","component":"Text","variant":"title","text":"The 9:30 with Dana overlaps the school run."},
    {"id":"choices","component":"Column","gap":"8","children":["a","b"]},
    {"id":"a","component":"Choice","title":"Move it to 10:30","value":"move","action":{"event":{"name":"choose","context":{"prompt":"Move the 9:30 with Dana to 10:30."}}}},
    {"id":"b","component":"Choice","title":"Keep it and skip the run","value":"keep","action":{"event":{"name":"choose","context":{"prompt":"Keep the 9:30 with Dana; I will skip the run."}}}},
    {"id":"actions","component":"Row","gap":"8","children":["go","later"]},
    {"id":"go","component":"Button","variant":"primary","action":{"event":{"name":"choose","context":{"prompt":"Ask Dana if 10:30 works."}}},"child":"goText"},
    {"id":"goText","component":"Text","variant":"body","tone":"ink","text":"Ask Dana"},
    {"id":"later","component":"Button","variant":"borderless","action":{"event":{"name":"dismiss_home"}},"child":"laterText"},
    {"id":"laterText","component":"Text","variant":"body","tone":"ink","text":"Not now"}
  ]}}
]
```
''',
  ),
  Skill(
    id: 'flight-finder',
    name: 'Flight finder',
    description: 'Compares flights by total cost, timing and bags. Use when the user asks to find, compare or book a flight.',
    icon: 'flight',
    bundled: true,
    defaultEnabled: true,
    body: '''
# Flight finder

Compare at least three options before recommending one.

For every option report: departure and arrival, total travel time, number of stops, and the price with the user's usual bags and seat needs. A cheaper fare with a bad connection is not the better deal.

State the trade-off in one sentence and give one recommendation. Never book or hold a fare without an explicit confirmation from the user.''',
  ),
  Skill(
    id: 'code-review',
    name: 'Code review',
    description: 'Reviews a pull request diff for bugs, regressions and missing tests and leaves focused comments. Use when the user asks for a code review or to review a PR.',
    icon: 'code',
    bundled: true,
    defaultEnabled: true,
    body: '''
# Code review

Read the change and the code it touches before commenting. Look for behaviour changes, error paths, security boundaries and missing tests, in that order.

Leave comments only where there is something to fix or a real question. Each comment should name the line, explain the failure, and suggest the smallest change. Do not restate the diff and do not comment on style that the formatter already owns.

Finish with a one-line verdict: ready, ready with nits, or needs work.''',
  ),
  Skill(
    id: 'expense-report',
    name: 'Expense report',
    description: 'Turns receipts into a categorised expense spreadsheet. Use when the user shares receipts or asks for an expense report.',
    icon: 'receipt',
    bundled: true,
    body: '''
# Expense report

For each receipt capture the date, merchant, amount, currency and category. Keep the original file name beside the row so the user can find it later.

Group by category, total each group, and state the overall total. Flag anything that looks like a duplicate or a personal expense.

Write the result as a table the user can paste into a spreadsheet.''',
  ),
  Skill(
    id: 'meeting-prep',
    name: 'Meeting prep',
    description: 'Prepares a one-page brief before a meeting. Use when the user asks to prepare for a meeting or says a meeting is coming up.',
    icon: 'calendar',
    bundled: true,
    body: '''
# Meeting prep

Produce a one-page brief:
- Who is attending and what they care about.
- What happened since the last meeting.
- The three decisions or questions this meeting needs to settle.
- Any numbers or links that will be asked for.

Keep it scannable. If context is missing, say what is missing rather than inventing it.''',
  ),
  Skill(
    id: 'inbox-triage',
    name: 'Inbox triage',
    description: 'Sorts an inbox into needs reply, waiting and read later. Use when the user asks to triage email or clear an inbox.',
    icon: 'mail',
    bundled: true,
    body: '''
# Inbox triage

Sort the newest messages into three groups: needs a reply, waiting on someone else, and read later.

For each item in "needs a reply", give the sender, the ask, and a two-sentence draft in the user's voice. Do not send anything. Do not mark anything read or archived without confirmation.

Lead with the one message that matters most today.''',
  ),
  Skill(
    id: 'research-brief',
    name: 'Research brief',
    description: 'Researches a question with sources and writes a short brief. Use when the user asks for research, a comparison or a summary of a topic.',
    icon: 'search',
    bundled: true,
    body: '''
# Research brief

Answer the question first, in one paragraph. Then give the evidence that matters, with links and dates.

Separate what is established from what is uncertain. If sources disagree, say where and why. Prefer primary sources over summaries.

End with the one thing the user should do next.''',
  ),
  Skill(
    id: 'weekly-review',
    name: 'Weekly review',
    description: 'Summarises what was done and what is next from tasks and recent conversations. Use when the user asks for a weekly review or a recap.',
    icon: 'review',
    bundled: true,
    body: '''
# Weekly review

Cover four things: what shipped, what stalled, what is due next week, and one thing to drop.

Use the tasks and recent conversations as the source. Be concrete: names, numbers and dates, not "made progress".

End with a short list of next actions, at most five.''',
  ),
];

/// The catalogue, the enabled set, and custom skills. Enabled skills are written
/// to the guest as SKILL.md files; Pi does the loading and routing.
class SkillStore extends ChangeNotifier {
  SkillStore({required Directory dataDir, List<Skill> bundled = bundledSkills})
      : _directory = dataDir,
        _bundled = bundled {
    for (final skill in bundled) {
      if (skill.defaultEnabled) _enabled.add(skill.id);
    }
  }

  static const _fileName = 'skills.json';
  static final _namePattern = RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$');

  final Directory _directory;
  final List<Skill> _bundled;
  final List<Skill> _custom = [];
  final Set<String> _enabled = {};

  /// Bumped on every change; Chat restarts Pi before the next turn when it moves.
  int revision = 0;

  List<Skill> get catalog => [..._bundled, ..._custom];
  List<Skill> get enabledSkills =>
      [for (final skill in catalog) if (_enabled.contains(skill.id)) skill];

  File get _file => File('${_directory.path}/$_fileName');

  bool isEnabled(String id) => _enabled.contains(id);

  Future<void> load() async {
    try {
      if (!_file.existsSync()) return;
      final decoded = jsonDecode(_file.readAsStringSync());
      if (decoded is! Map) return;
      final raw = decoded['custom'];
      if (raw is List) {
        _custom
          ..clear()
          ..addAll(raw
              .whereType<Map>()
              .map((json) => _fromJson(Map<String, Object?>.from(json)))
              .whereType<Skill>());
      }
      final enabled = decoded['enabled'];
      if (enabled is List) {
        _enabled
          ..clear()
          ..addAll(enabled.whereType<String>().where((id) => catalog.any((s) => s.id == id)));
      }
      // 0.7.0 added home-layout. A file written before it has no known list;
      // enable it once so the Home tool has its catalog, then respect the toggle.
      final known = decoded['known'];
      final knownIds = known is List ? known.whereType<String>().toSet() : <String>{};
      if (!knownIds.contains('home-layout')) _enabled.add('home-layout');
    } catch (e) {
      debugPrint('skills: could not load: $e');
    }
  }

  void setEnabled(String id, bool value) {
    if (!catalog.any((skill) => skill.id == id)) return;
    if (value) {
      _enabled.add(id);
    } else {
      _enabled.remove(id);
    }
    _changed();
  }

  /// Returns null when the name or description is not valid. The caller shows
  /// the reason before writing.
  Skill? addCustom({required String name, required String description, required String body}) {
    final id = name.trim().toLowerCase();
    if (!_namePattern.hasMatch(id) || id.length > 64) return null;
    if (catalog.any((skill) => skill.id == id)) return null;
    if (description.trim().isEmpty || description.trim().length > 1024) return null;
    if (body.trim().isEmpty) return null;
    final skill = Skill(
      id: id,
      name: _displayName(id),
      description: description.trim(),
      body: body.trim(),
      icon: 'spark',
    );
    _custom.add(skill);
    _enabled.add(id);
    _changed();
    return skill;
  }

  void updateCustom(String id, {String? description, String? body}) {
    Skill? skill;
    for (final candidate in _custom) {
      if (candidate.id == id) {
        skill = candidate;
        break;
      }
    }
    if (skill == null) return;
    final nextDescription = description?.trim();
    final nextBody = body?.trim();
    if (nextDescription == null || nextDescription.isEmpty || nextDescription.length > 1024) {
      return;
    }
    if (nextBody == null || nextBody.isEmpty) return;
    final index = _custom.indexOf(skill);
    _custom[index] = Skill(
      id: skill.id,
      name: skill.name,
      description: nextDescription,
      body: nextBody,
      icon: skill.icon,
    );
    _changed();
  }

  void removeCustom(String id) {
    _custom.removeWhere((skill) => skill.id == id);
    _enabled.remove(id);
    _changed();
  }

  static String _displayName(String id) => id
      .split('-')
      .map((part) => part.isEmpty ? part : '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');

  static String? validateName(String name) {
    final id = name.trim().toLowerCase();
    if (id.isEmpty) return 'Give the skill a name.';
    if (!_namePattern.hasMatch(id) || id.length > 64) {
      return 'Use lowercase letters, numbers and single hyphens.';
    }
    return null;
  }

  static bool isValidDescription(String description) {
    final trimmed = description.trim();
    return trimmed.isNotEmpty && trimmed.length <= 1024;
  }

  static Skill? _fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final name = json['name'];
    final description = json['description'];
    final body = json['body'];
    if (id is! String || name is! String || description is! String || body is! String) {
      return null;
    }
    if (!_namePattern.hasMatch(id) || description.trim().isEmpty || body.trim().isEmpty) {
      return null;
    }
    return Skill(
      id: id,
      name: name,
      description: description,
      body: body,
      icon: (json['icon'] ?? 'spark').toString(),
    );
  }

  void _changed() {
    revision++;
    _save();
    notifyListeners();
  }

  void _save() {
    try {
      _directory.createSync(recursive: true);
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
        'enabled': _enabled.toList()..sort(),
        'known': [for (final skill in _bundled) skill.id],
        'custom': [for (final skill in _custom) skill.toJson()],
      }));
      temp.renameSync(_file.path);
    } catch (e) {
      debugPrint('skills: could not save: $e');
    }
  }
}
