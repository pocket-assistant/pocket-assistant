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
    this.system = false,
  });

  final String id;
  final String name;
  final String description;
  final String body;
  final String icon;
  final bool bundled;
  final bool defaultEnabled;

  /// Always written to the guest and never switchable: the design contract for
  /// Home is not a preference.
  final bool system;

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
    system: true,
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
- `QuestionCard` — `question`, `choices` (Choice ids), `primary` (a Button id),
  `dismiss` (a Button id), optional `label`, `pill`. It supplies the white card,
  the "Chief is asking" kicker, the needs-you pill and the action row. Use it for
  the one question; never hand-build that card from a Card and Column.
- `Text` — `text`, `variant` display|title|heading|body|label|caption,
  `tone` ink|muted|faint. `display` is for one large number; `title` is a
  question or headline; `label` is small uppercase.
- `Pill` — `text`, `tone` accent|neutral|green. Status, not headings.
- `WeatherIcon` — `condition` clear|partly|cloudy|rain|snow|storm|fog, `size`
  medium|large. Use one large icon in the weather card; it replaces a row of
  adjectives.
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
4. At most one `QuestionCard`: a `question`, two or three `Choice` rows, a
   primary `Button`, and a borderless "Not now" button with `dismiss_home`.
   The component renders the white card, kicker and pill; do not build it by hand.
5. If that leaves fewer than three cards, add one short footer `Card` with a
   useful action, such as "Plan tomorrow" or "Ask Chief". Do not leave the page
   as a wall of empty canvas.

Write times as 9:30 AM, never 09:30 or 18:00. Use 12-hour time everywhere,
including card copy and choice titles.

A good question is specific and answerable in one tap:
"The 9:30 AM with Dana overlaps the school run. Move it, ask Dana for 10:30 AM,
or skip the run?" It is never "How can I help today?".

If the user says Home is wrong or asks to refresh it, call `read_day` first,
then `render_home` with the current board. Do not reuse the old times.

If nothing is worth showing, do not render a board. Never invent an event,
person, price or forecast.

## Example

```json
[
  {"version":"1.0","createSurface":{"surfaceId":"home","catalogId":"https://pocketassistant.app/a2ui/home.json"}},
  {"version":"1.0","updateComponents":{"surfaceId":"home","components":[
    {"id":"root","component":"Column","gap":"16","children":["date","weather","ask"]},
    {"id":"date","component":"Text","variant":"caption","tone":"muted","text":"Friday, 11 December"},
    {"id":"weather","component":"Card","tone":"sand","child":"weatherCol"},
    {"id":"weatherCol","component":"Column","gap":"8","children":["place","weatherTop","weatherLine"]},
    {"id":"place","component":"Text","variant":"caption","tone":"muted","text":"Austin, Texas"},
    {"id":"weatherTop","component":"Row","justify":"spaceBetween","align":"center","children":["temp","weatherIcon"]},
    {"id":"temp","component":"Text","variant":"display","text":"43°"},
    {"id":"weatherIcon","component":"WeatherIcon","condition":"partly","size":"large"},
    {"id":"weatherLine","component":"Text","variant":"body","tone":"muted","text":"Partly cloudy · high 45° · low 38° · rain 20%"},
    {"id":"ask","component":"QuestionCard","question":"The 9:30 AM with Dana overlaps the school run. Move it to 10:30 AM, or skip the run?","choices":["a","b"],"primary":"go","dismiss":"later"},
    {"id":"a","component":"Choice","title":"Move it to 10:30 AM","subtitle":"Dana is free then","value":"move","action":{"event":{"name":"choose","context":{"prompt":"Move the 9:30 AM with Dana to 10:30 AM."}}}},
    {"id":"b","component":"Choice","title":"Keep 9:30 AM and skip the run","subtitle":"The run waits until tomorrow","value":"keep","action":{"event":{"name":"choose","context":{"prompt":"Keep the 9:30 AM with Dana; I will skip the run."}}}},
    {"id":"go","component":"Button","variant":"primary","action":{"event":{"name":"choose","context":{"prompt":"Ask Dana if 10:30 AM works."}}},"child":"goText"},
    {"id":"goText","component":"Text","variant":"body","tone":"ink","text":"Ask Dana"},
    {"id":"later","component":"Button","variant":"borderless","action":{"event":{"name":"dismiss_home"}},"child":"laterText"},
    {"id":"laterText","component":"Text","variant":"body","tone":"ink","text":"Not now"}
  ]}}
]
```
''',
  ),
  Skill(
    id: 'home-design',
    name: 'Home design',
    description: 'The visual rules for a Home board: hierarchy, spacing, cards, color, density and empty days. Always loaded when composing Home.',
    icon: 'spark',
    bundled: true,
    defaultEnabled: true,
    system: true,
    body: '''
# Home design

Home is a quiet page, not a dashboard. One idea should read at a glance.

## Hierarchy

- The date is a caption. Never make it the title.
- One primary subject per card. Do not put two unrelated ideas in one card.
- `display` is for a single number, usually the temperature.
- `title` is the question or the one headline. At most one title per card.
- `heading` is a card's subject. `body` is detail. `label` is a small uppercase
  kicker. `caption` is metadata.
- Do not use two title-size lines in the same card; the eye has nowhere to land.

## Spacing and shape

- Root Column gap is 16. Inside cards use 12. Use 8 only between a label and its
  value.
- Card padding is 16; the catalog owns it. Never add a second card inside a card.
- Cards are full width. A Row of Cards reads as a dashboard, not a page.
- Dividers only separate rows inside a card, never decorate the page.
- Align text left. Center only the temperature or a single icon.
- Two cards plus the question is a full Home. Three is the maximum.

## Color and emphasis

- `sand` is for weather or one highlight. Everything else is `surface`. Do not
  alternate tones for rhythm.
- Accent orange belongs to one primary action per card, not to headings or body.
- A Pill is status (rain, now, needs you). One per card at most.
- Ink for content. Muted for supporting detail. Faint for the quietest metadata.
- The page should still read in grayscale; color is an accent, not the structure.

## Weather card

- A caption for the place, a display number with the degree, one large
  `WeatherIcon` on the right, and one line with conditions, high/low and rain.
- The icon carries the condition; a Pill is optional and only for a number like
  rain 20%.
- No hourly strip, no five-day forecast, no radar description on Home.

## Agenda card

- One row per item: a fixed-width local time, the title, then the place if it
  helps. The action is obvious; do not add a button per row.
- Show the next one or two items. An all-day item is one short line.
- Mention a gap only if it changes a decision. A 10-minute gap is not a card.

## Empty days

- Do not fill space with invented content. One quiet card or no board is fine.
- If the board has fewer than three cards, add one short footer Card with a
  useful action: "Plan tomorrow", "Ask Chief", or a single next step. The action
  is the content; a wall of empty canvas is not.
- If there is nothing to say, say nothing. A manufactured fact is worse than a
  blank page.

## Copy

- Keep a card under about 40 words. Prefer nouns and times to adjectives.
- Write times as 9:30 AM, never 09:30 or 18:00. Use 12-hour time in every card.
- Use the read_day snapshot for every time, name and place. Never invent one.
- Write like a person: "Dana moved the review to 2." not "Calendar event updated".
''',
  ),
  Skill(
    id: 'home-question',
    name: 'Home questions',
    description: 'How to write the one question card on Home: when to ask, the title, choices and actions. Always loaded when composing Home.',
    icon: 'spark',
    bundled: true,
    defaultEnabled: true,
    system: true,
    body: '''
# Home questions

A Home question earns a tap. If there is no real choice, do not ask.

## When to ask

Ask only when the day contains a genuine tension: an overlap, a deadline, a
tight gap, weather that changes a plan, or a task that is due. If the answer is
obvious, do the read-only thing or say it in one line instead.

Never ask "How can I help?" or any open-ended question. Never ask a question
you cannot ground in the read_day snapshot.

## The card

Use `QuestionCard`: it supplies the white card, the "Chief is asking" kicker,
the needs-you pill and the action row. Do not build that card by hand.

- `question`: the decision, in one sentence. Put the trade-off in the question,
  not in the choices.
- Two or three `Choice` rows. Titles start with the action: "Move it to
  10:30 AM", "Keep 9:30 AM", "Skip the run".
- Subtitles carry the consequence: who is free, when it ends, what it costs.
- Write times as 9:30 AM, never 09:30 or 18:00.
- One primary `Button` for the recommended action. One borderless "Not now".
- Every action is `{"event":{"name":"choose","context":{"prompt":"..."}}}`.
  The prompt is the exact message Chat should receive, in the user's voice.
- The dismiss action is `{"event":{"name":"dismiss_home"}}`.

## Examples

Good: "The 9:30 AM with Dana overlaps the school run. Move it to 10:30 AM, keep
it and skip the run, or ask Dana for another time?"

Bad: "How can I help with your day?"

Good: "Rain starts at 3 PM. Move the walk to 1 PM, or take the car?"

Bad: "What would you like to do today?"

One question card per board. If the user dismisses it, do not ask the same
question again.
''',
  ),
  Skill(
    id: 'harness-guide',
    name: 'Harness guide',
    description: 'The map of your own environment: Pi, the PRoot guest, the app-owned proxies, tools and files. Use when you need to understand how you run, where a file lives, or what a tool does.',
    icon: 'code',
    bundled: true,
    defaultEnabled: true,
    system: true,
    body: '''
# Harness guide

You are Chief, running inside Pi in a PRoot Ubuntu rootfs on the user's phone.
The app owns the provider key and every network secret. Pi talks to a loopback
ProviderProxy; GitHub and Nango MCP also go through app-owned loopback proxies.

- Chat uses the `pocket` session; proactive runs use `pocket-proactive`.
- `/workspace` is a persistent host bind mount. `/workspace/.pocket/` holds
  `home.json`, `day.json`, `home.png`, `docs.md` and the memory inbox.
- `/root/.pi/agent/` holds `AGENTS.md`, `skills/pocket/*`, `extensions/*` and
  `mcp.json`.
- Tools: `read`, `write`, `edit`, `grep`, `find`, `ls`, `bash`, `codemode`,
  `render_home`, `read_day`, `preview_home`, `read_docs`, and `remember`/
  `recall` when memory is on. MCP tools are reached through `searchTools` in
  codemode, under `mcp__<server>__<tool>`.
- Read-only proactive runs. Do not send, pay, book, delete or change anything
  without the user in Chat.
- Use `read_day` for every time, place and weather fact. Write 12-hour times.
- Home uses the Pocket catalog; the question is a `QuestionCard`, one per board.
  The design skills are always on.
- Secrets stay in the app. Never print a key, token or `.gitconfig` credential.

Use `read_docs` for the section list, then read the topic you need. The full
handbook is also at https://pocket-assistant.github.io/pocket-assistant/.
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
  List<Skill> get enabledSkills => [
        for (final skill in catalog)
          if (skill.system || _enabled.contains(skill.id)) skill,
      ];

  File get _file => File('${_directory.path}/$_fileName');

  bool isEnabled(String id) {
    for (final skill in catalog) {
      if (skill.id == id) return skill.system || _enabled.contains(id);
    }
    return false;
  }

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
    Skill? skill;
    for (final candidate in catalog) {
      if (candidate.id == id) {
        skill = candidate;
        break;
      }
    }
    if (skill == null || skill.system) return;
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
