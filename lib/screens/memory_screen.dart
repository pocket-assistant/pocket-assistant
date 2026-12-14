import 'dart:async';

import 'package:flutter/material.dart';

import '../memory/memory_store.dart';
import '../theme/tokens.dart';

/// The app-owned list of what Chief keeps between conversations. Matches
/// Figma frame 44:2; the add action is the one addition, because the design
/// only implies editing.
class MemoryScreen extends StatefulWidget {
  const MemoryScreen({required this.memory, super.key});

  final MemoryStore memory;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    // A turn killed before it settled can leave remembered facts in the inbox.
    unawaited(widget.memory.drainInbox());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: widget.memory,
          builder: (context, _) {
            final query = _search.text.trim().toLowerCase();
            final entries = widget.memory.entries
                .where((entry) => query.isEmpty || entry.text.toLowerCase().contains(query))
                .toList(growable: false);
            final about = entries.where((entry) => entry.kind == MemoryKind.about).toList(growable: false);
            final projects = entries.where((entry) => entry.kind == MemoryKind.project).toList(growable: false);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Header(onAdd: () => _edit()),
                const Divider(height: 1, color: Pd.hairline),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    children: [
                      const Text(
                        'Chief saves what you tell it, not what it guesses. Tap a line to edit it or make Chief forget it.',
                        style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
                      ),
                      const SizedBox(height: 16),
                      _RememberCard(memory: widget.memory),
                      const SizedBox(height: 14),
                      _SearchField(controller: _search, onChanged: (_) => setState(() {})),
                      const SizedBox(height: 18),
                      if (widget.memory.entries.isEmpty)
                        const _Empty()
                      else if (entries.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 28),
                          child: Center(
                            child: Text('No memories match that search.',
                                style: TextStyle(fontSize: 12.5, color: Pd.muted)),
                          ),
                        )
                      else ...[
                        if (about.isNotEmpty) ...[
                          _Section('ABOUT YOU · ${about.length}'),
                          _Rows(entries: about, onTap: _edit),
                        ],
                        if (projects.isNotEmpty) ...[
                          if (about.isNotEmpty) const SizedBox(height: 18),
                          _Section('PROJECTS · ${projects.length}'),
                          _Rows(entries: projects, onTap: _edit),
                        ],
                        if (widget.memory.entries.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Center(
                            child: TextButton(
                              onPressed: _forgetEverything,
                              child: const Text('Forget everything',
                                  style: TextStyle(fontSize: 12.5, color: Pd.accentInk)),
                            ),
                          ),
                        ],
                      ],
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

  Future<void> _forgetEverything() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        title: const Text('Forget everything?', style: TextStyle(fontSize: 16)),
        content: const Text(
          'This deletes every remembered fact. Chief will start the next conversation fresh.',
          style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Forget', style: TextStyle(color: Pd.accentInk)),
          ),
        ],
      ),
    );
    if (confirmed == true) widget.memory.forgetEverything();
  }

  Future<void> _edit([MemoryEntry? entry]) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pd.canvas,
      builder: (_) => _MemoryEditor(memory: widget.memory, entry: entry),
    );
  }
}

class _MemoryEditor extends StatefulWidget {
  const _MemoryEditor({required this.memory, this.entry});

  final MemoryStore memory;
  final MemoryEntry? entry;

  @override
  State<_MemoryEditor> createState() => _MemoryEditorState();
}

class _MemoryEditorState extends State<_MemoryEditor> {
  late final TextEditingController _text;
  late MemoryKind _kind;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.entry?.text ?? '');
    _kind = widget.entry?.kind ?? MemoryKind.about;
  }

  @override
  void dispose() {
    _text.dispose();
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
            Text(widget.entry == null ? 'Add a memory' : 'Edit memory',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              autofocus: true,
              maxLines: 3,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(hintText: 'A fact or preference to keep'),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              children: [
                for (final option in MemoryKind.values)
                  ChoiceChip(
                    label: Text(option == MemoryKind.about ? 'About you' : 'Project',
                        style: const TextStyle(fontSize: 12)),
                    selected: _kind == option,
                    onSelected: (_) => setState(() => _kind = option),
                    selectedColor: Pd.accentSoft,
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (widget.entry != null)
                  TextButton(
                    onPressed: _forget,
                    child: const Text('Forget', style: TextStyle(color: Pd.accentInk)),
                  ),
                const Spacer(),
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 6),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Pd.accent),
                  onPressed: _text.text.trim().isEmpty ? null : _save,
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _save() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    if (widget.entry == null) {
      widget.memory.add(text, kind: _kind);
    } else {
      widget.memory.update(widget.entry!.id, text: text, kind: _kind);
    }
    Navigator.of(context).pop();
  }

  void _forget() {
    widget.memory.remove(widget.entry!.id);
    Navigator.of(context).pop();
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
              Text('Memory', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
              Text('what Chief keeps between conversations',
                  style: TextStyle(fontSize: 11.5, color: Pd.muted)),
            ],
          ),
          const Spacer(),
          IconButton(onPressed: onAdd, icon: const Icon(Icons.add, color: Pd.ink)),
        ],
      ),
    );
  }
}

class _RememberCard extends StatelessWidget {
  const _RememberCard({required this.memory});

  final MemoryStore memory;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Remember across chats', style: TextStyle(fontSize: 13.5)),
                SizedBox(height: 2),
                Text('Off means every chat starts fresh.',
                    style: TextStyle(fontSize: 11, color: Pd.muted)),
              ],
            ),
          ),
          Switch(
            value: memory.rememberAcrossChats,
            onChanged: memory.setRememberAcrossChats,
            thumbColor: const WidgetStatePropertyAll(Colors.white),
            trackColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected) ? Pd.accent : Pd.sand,
            ),
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          ),
        ],
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Row(
        children: [
          const Icon(Icons.search, size: 18, color: Pd.faint),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              autocorrect: false,
              style: const TextStyle(fontSize: 13, color: Pd.ink),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 13),
                hintText: 'Search memory',
                hintStyle: TextStyle(fontSize: 13, color: Pd.muted),
              ),
            ),
          ),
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
              fontSize: 9.5, letterSpacing: 0.9, color: Pd.muted, fontWeight: FontWeight.w500),
        ),
      );
}

class _Rows extends StatelessWidget {
  const _Rows({required this.entries, required this.onTap});

  final List<MemoryEntry> entries;
  final ValueChanged<MemoryEntry> onTap;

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
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
            InkWell(
              onTap: () => onTap(entries[i]),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(entries[i].text, style: const TextStyle(fontSize: 13.5)),
                          const SizedBox(height: 2),
                          Text(_provenance(entries[i]),
                              style: const TextStyle(fontSize: 11, color: Pd.muted)),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 18, color: Pd.faint),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _provenance(MemoryEntry entry) {
    final source = switch (entry.source) {
      MemorySource.chat => 'Chat',
      MemorySource.settings => 'Settings',
      MemorySource.tasks => 'Tasks',
      MemorySource.improvement => 'Improvement',
    };
    return 'from $source · ${_shortDate(entry.createdAt)}';
  }

  static String _shortDate(DateTime date) {
    final now = DateTime.now();
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      return 'today';
    }
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${date.day} ${months[date.month - 1]}';
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 36),
      child: Column(
        children: [
          Icon(Icons.bookmarks_outlined, size: 28, color: Pd.faint),
          SizedBox(height: 12),
          Text('Nothing remembered yet.',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
          SizedBox(height: 6),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 28),
            child: Text(
              'Chief adds facts here when you ask it to remember something. You can also add one with the plus button.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, height: 1.45, color: Pd.muted),
            ),
          ),
        ],
      ),
    );
  }
}
