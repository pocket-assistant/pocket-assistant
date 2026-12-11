import 'package:flutter/material.dart';

import '../skills/skill_store.dart';
import '../theme/tokens.dart';
import '../widgets/skill_row.dart';

/// What Chief knows how to do. Matches Figma frame 44:72; the plus creates a
/// custom SKILL.md and Browse opens the full catalogue.
class SkillsScreen extends StatelessWidget {
  const SkillsScreen({required this.skills, super.key});

  final SkillStore skills;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: skills,
          builder: (context, _) {
            final builtIn = [for (final skill in skills.catalog) if (skill.system) skill];
            final on = [
              for (final skill in skills.catalog)
                if (!skill.system && skills.isEnabled(skill.id)) skill,
            ];
            final off = [
              for (final skill in skills.catalog)
                if (!skill.system && !skills.isEnabled(skill.id)) skill,
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Header(onAdd: () => _edit(context)),
                const Divider(height: 1, color: Pd.hairline),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    children: [
                      const Text(
                        'Skills are instructions Chief loads when a task calls for them. Switch one off and Chief stops reaching for it.',
                        style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
                      ),
                      const SizedBox(height: 18),
                      if (builtIn.isNotEmpty) ...[
                        _Section('BUILT IN · ${builtIn.length}'),
                        _SkillCard(skills: skills, rows: builtIn, onTap: _edit),
                        const SizedBox(height: 18),
                      ],
                      if (on.isNotEmpty) ...[
                        _Section('ON · ${on.length}'),
                        _SkillCard(skills: skills, rows: on, onTap: _edit),
                        const SizedBox(height: 18),
                      ],
                      if (off.isNotEmpty) ...[
                        _Section('OFF · ${off.length}'),
                        _SkillCard(skills: skills, rows: off, onTap: _edit),
                        const SizedBox(height: 18),
                      ],
                      _BrowseRow(
                        count: skills.catalog.length,
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => BrowseSkillsScreen(skills: skills),
                        )),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, [Skill? skill]) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pd.canvas,
      builder: (_) => _SkillEditor(skills: skills, skill: skill),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 12),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, color: Pd.ink),
          ),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Skills', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
              Text('what Chief knows how to do', style: TextStyle(fontSize: 11.5, color: Pd.muted)),
            ],
          ),
          const Spacer(),
          IconButton(onPressed: onAdd, icon: const Icon(Icons.add, color: Pd.ink)),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          label,
          style: const TextStyle(
              fontSize: 9.5, letterSpacing: 0.9, color: Pd.faint, fontWeight: FontWeight.w500),
        ),
      );
}

class _SkillCard extends StatelessWidget {
  const _SkillCard({required this.skills, required this.rows, required this.onTap});

  final SkillStore skills;
  final List<Skill> rows;
  final void Function(BuildContext, [Skill?]) onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
            SkillRow(
              skill: rows[i],
              enabled: skills.isEnabled(rows[i].id),
              locked: rows[i].system,
              onChanged: (value) => skills.setEnabled(rows[i].id, value),
              onTap: rows[i].bundled ? null : () => onTap(context, rows[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _BrowseRow extends StatelessWidget {
  const _BrowseRow({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 16, 12, 16),
          child: Row(
            children: [
              const Icon(Icons.grid_view, size: 20, color: Pd.accentInk),
              const SizedBox(width: 12),
              const Text('Browse skills', style: TextStyle(fontSize: 13.5)),
              const Spacer(),
              Text('$count skills', style: const TextStyle(fontSize: 11, color: Pd.faint)),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right, size: 18, color: Pd.faint),
            ],
          ),
        ),
      ),
    );
  }
}

class BrowseSkillsScreen extends StatelessWidget {
  const BrowseSkillsScreen({required this.skills, super.key});

  final SkillStore skills;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: skills,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.chevron_left, color: Pd.ink),
                    ),
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Browse skills', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                        Text('everything Chief can load', style: TextStyle(fontSize: 11.5, color: Pd.muted)),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Pd.hairline),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  children: [
                    const Text(
                      'Turn a skill on to make it available. Chief only reads the full instructions when the task matches.',
                      style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
                    ),
                    const SizedBox(height: 18),
                    _Section('ALL · ${skills.catalog.length}'),
                    Container(
                      decoration: BoxDecoration(
                        color: Pd.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Pd.hairline),
                      ),
                      child: Column(
                        children: [
                          for (var i = 0; i < skills.catalog.length; i++) ...[
                            if (i > 0)
                              const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
                            SkillRow(
                              skill: skills.catalog[i],
                              enabled: skills.isEnabled(skills.catalog[i].id),
                              locked: skills.catalog[i].system,
                              onChanged: (value) => skills.setEnabled(skills.catalog[i].id, value),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkillEditor extends StatefulWidget {
  const _SkillEditor({required this.skills, this.skill});

  final SkillStore skills;
  final Skill? skill;

  @override
  State<_SkillEditor> createState() => _SkillEditorState();
}

class _SkillEditorState extends State<_SkillEditor> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _body;
  String? _error;

  bool get _creating => widget.skill == null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.skill?.id ?? '');
    _description = TextEditingController(text: widget.skill?.description ?? '');
    _body = TextEditingController(text: widget.skill?.body ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_creating ? 'New skill' : 'Edit skill',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 4),
            const Text('A name, when to use it, and the instructions.',
                style: TextStyle(fontSize: 11.5, color: Pd.muted)),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              readOnly: !_creating,
              autocorrect: false,
              textCapitalization: TextCapitalization.none,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'trip-planner',
                helperText: 'Lowercase letters, numbers and hyphens.',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              maxLines: 2,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                labelText: 'When to use it',
                hintText: 'Plans a trip and compares routes. Use when the user asks to plan travel.',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _body,
              maxLines: 6,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                labelText: 'Instructions',
                hintText: 'What Chief should do, in order.',
                alignLabelWithHint: true,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(fontSize: 11.5, color: Pd.stuckAmber)),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                if (!_creating)
                  TextButton(
                    onPressed: _delete,
                    child: const Text('Delete', style: TextStyle(color: Pd.accentInk)),
                  ),
                const Spacer(),
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 6),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Pd.accent),
                  onPressed: _save,
                  child: Text(_creating ? 'Add' : 'Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _save() {
    final nameError = SkillStore.validateName(_name.text);
    if (_creating && nameError != null) {
      setState(() => _error = nameError);
      return;
    }
    if (!SkillStore.isValidDescription(_description.text)) {
      setState(() => _error = 'Say when Chief should use this skill (up to 1024 characters).');
      return;
    }
    if (_body.text.trim().isEmpty) {
      setState(() => _error = 'The instructions cannot be empty.');
      return;
    }
    if (_creating) {
      final skill = widget.skills.addCustom(
        name: _name.text,
        description: _description.text,
        body: _body.text,
      );
      if (skill == null) {
        setState(() => _error = 'That name is already used, or is not a valid name.');
        return;
      }
    } else {
      widget.skills.updateCustom(
        widget.skill!.id,
        description: _description.text,
        body: _body.text,
      );
    }
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        title: const Text('Delete this skill?', style: TextStyle(fontSize: 16)),
        content: Text('"${widget.skill!.name}" will be removed from the agent.',
            style: const TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted)),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete', style: TextStyle(color: Pd.accentInk)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    widget.skills.removeCustom(widget.skill!.id);
    Navigator.of(context).pop();
  }
}
