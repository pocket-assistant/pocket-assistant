import 'dart:async';

import 'package:flutter/material.dart';

import '../a2ui/home_controller.dart';
import '../background/proactive_schedule.dart';
import '../proactive/day_context.dart';
import '../proactive/proactive_controller.dart';
import '../proactive/proactive_store.dart';
import '../theme/tokens.dart';

/// The proactivity dial, the saved city, and the calendar permission. Read-only
/// by design: this screen can pause the loop, not let it act on the user's behalf.
class ProactiveScreen extends StatefulWidget {
  const ProactiveScreen({required this.controller, required this.home, super.key});

  final ProactiveController controller;
  final HomeController home;

  @override
  State<ProactiveScreen> createState() => _ProactiveScreenState();
}

class _ProactiveScreenState extends State<ProactiveScreen> with WidgetsBindingObserver {
  late final TextEditingController _city;
  bool? _calendar;

  @override
  void initState() {
    super.initState();
    _city = TextEditingController(text: widget.controller.store.city);
    WidgetsBinding.instance.addObserver(this);
    _probeCalendar();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _probeCalendar();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _city.dispose();
    super.dispose();
  }

  Future<void> _probeCalendar() async {
    final granted = await CalendarAccess.status();
    if (mounted) setState(() => _calendar = granted);
  }

  static String _intervalLabel(int minutes) {
    if (minutes % 60 == 0) {
      final hours = minutes ~/ 60;
      return hours == 1 ? '1h' : '${hours}h';
    }
    return '${minutes}m';
  }

  Future<void> _editOffHours(ProactiveStore store, int day) async {
    final current = store.offHours[day] ?? const OffHours(22 * 60, 7 * 60);
    final start = await showTimePicker(
      context: context,
      helpText: 'Off from',
      initialTime: TimeOfDay(hour: current.start ~/ 60, minute: current.start % 60),
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      helpText: 'Back on at',
      initialTime: TimeOfDay(hour: current.end ~/ 60, minute: current.end % 60),
    );
    if (end == null || !mounted) return;
    await store.setOffHours(
      day,
      OffHours(start.hour * 60 + start.minute, end.hour * 60 + end.minute),
    );
  }

  Future<void> _allowCalendar() async {
    await CalendarAccess.request();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _probeCalendar();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([controller, controller.store]),
          builder: (context, _) {
            final store = controller.store;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Header(),
                const Divider(height: 1, color: Pd.hairline),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
                    children: [
                      const Text(
                        'Chief reads the time, the calendar you allow, the weather for your city, and what it remembers. It may update Home on its own, but it cannot send, pay, book or delete anything.',
                        style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
                      ),
                      const SizedBox(height: 18),
                      const _Section('PROACTIVITY'),
                      _Card(children: [
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                          title: const Text('Update Home through the day',
                              style: TextStyle(fontSize: 15, color: Pd.ink)),
                          subtitle: Text(
                            store.enabled
                                ? 'every ${_intervalLabel(store.intervalMinutes)}'
                                : 'paused',
                            style: const TextStyle(fontSize: 12, color: Pd.muted),
                          ),
                          value: store.enabled,
                          onChanged: (value) => store.setEnabled(value),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final minutes in const [15, 30, 60, 120, 240])
                                ChoiceChip(
                                  label: Text(_intervalLabel(minutes)),
                                  selected: store.intervalMinutes == minutes,
                                  onSelected: (_) async {
                                    await store.setInterval(minutes);
                                    await scheduleProactive(store.intervalMinutes);
                                  },
                                ),
                            ],
                          ),
                        ),
                      ]),
                      const SizedBox(height: 20),
                      const _Section('OFF HOURS'),
                      _Card(children: [
                        for (var day = 1; day <= 7; day++) ...[
                          if (day > 1)
                            const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
                          _DayHours(
                            day: day,
                            hours: store.offHours[day],
                            onToggle: (on) => store.setOffHours(
                              day,
                              on ? const OffHours(22 * 60, 7 * 60) : null,
                            ),
                            onEdit: () => _editOffHours(store, day),
                          ),
                        ],
                      ]),
                      const SizedBox(height: 20),
                      const _Section('THE DAY'),
                      _Card(children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Weather city',
                                  style: TextStyle(fontSize: 13, color: Pd.ink)),
                              const SizedBox(height: 6),
                              TextField(
                                controller: _city,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (value) => store.setCity(value),
                                onTapOutside: (_) => store.setCity(_city.text),
                                decoration: const InputDecoration(
                                  isCollapsed: true,
                                  border: InputBorder.none,
                                  hintText: 'e.g. Austin',
                                  hintStyle: TextStyle(fontSize: 13, color: Pd.muted),
                                ),
                                style: const TextStyle(fontSize: 13, color: Pd.ink),
                              ),
                              const Text(
                                'A city name is enough. No location permission is used.',
                                style: TextStyle(fontSize: 11, color: Pd.muted),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  const Text('Units',
                                      style: TextStyle(fontSize: 12, color: Pd.muted)),
                                  const Spacer(),
                                  ChoiceChip(
                                    label: const Text('°C'),
                                    selected: !store.fahrenheit,
                                    onSelected: (_) => store.setFahrenheit(false),
                                  ),
                                  const SizedBox(width: 8),
                                  ChoiceChip(
                                    label: const Text('°F'),
                                    selected: store.fahrenheit,
                                    onSelected: (_) => store.setFahrenheit(true),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const Divider(height: 1, color: Pd.hairline),
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                          title: const Text('Calendar', style: TextStyle(fontSize: 13, color: Pd.ink)),
                          subtitle: Text(
                            _calendar == null
                                ? 'checking…'
                                : _calendar!
                                    ? 'read-only · next 24 hours'
                                    : 'not allowed',
                            style: const TextStyle(fontSize: 11.5, color: Pd.muted),
                          ),
                          trailing: _calendar == true
                              ? const Icon(Icons.check, size: 18, color: Pd.liveGreen)
                              : TextButton(
                                  onPressed: _allowCalendar,
                                  child: const Text('Allow'),
                                ),
                        ),
                      ]),
                      const SizedBox(height: 20),
                      const _Section('ACTIVITY'),
                      _Card(children: [
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                          title: Text(
                            controller.running
                                ? 'Working…'
                                : controller.status ??
                                    (store.lastRunAt == null ? 'No run yet' : 'Last activity'),
                            style: const TextStyle(fontSize: 13, color: Pd.ink),
                          ),
                          subtitle: Text(
                            store.lastRunAt == null
                                ? 'Chief has not run a proactive turn yet.'
                                : '${formatDayLong(store.lastRunAt!)} at ${formatClock(store.lastRunAt!)}'
                                    '${store.lastOutcome == null ? '' : ' · ${store.lastOutcome}'}',
                            style: const TextStyle(fontSize: 11.5, color: Pd.muted),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            spacing: 8,
                            children: [
                              FilledButton(
                                onPressed: controller.running ? null : controller.runNow,
                                style: FilledButton.styleFrom(
                                  backgroundColor: Pd.accent,
                                  foregroundColor: Colors.white,
                                ),
                                child: const Text('Run now'),
                              ),
                              TextButton(
                                onPressed: () async {
                                  await widget.home.clear();
                                  await store.dismiss();
                                },
                                child: const Text('Clear Home'),
                              ),
                              TextButton(
                                onPressed: store.clearHistory,
                                child: const Text('Reset'),
                              ),
                            ],
                          ),
                        ),
                      ]),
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
}

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class _DayHours extends StatelessWidget {
  const _DayHours({
    required this.day,
    required this.hours,
    required this.onToggle,
    required this.onEdit,
  });

  final int day;
  final OffHours? hours;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final name = _dayNames[day - 1];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 8, 2),
      child: Row(
        children: [
          SizedBox(
            width: 42,
            child: Text(name, style: const TextStyle(fontSize: 13, color: Pd.ink)),
          ),
          Expanded(
            child: TextButton(
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 40),
              ),
              onPressed: hours == null ? null : onEdit,
              child: Text(
                hours?.label ?? 'No off hours',
                style: TextStyle(
                  fontSize: 12.5,
                  color: hours == null ? Pd.muted : Pd.accentInk,
                ),
              ),
            ),
          ),
          Switch(
            value: hours != null,
            onChanged: onToggle,
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, color: Pd.ink),
          ),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Proactivity', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                Text('what Chief may do on its own', style: TextStyle(fontSize: 11.5, color: Pd.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 9.5,
            letterSpacing: 0.9,
            color: Pd.muted,
            fontWeight: FontWeight.w500,
          ),
        ),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Pd.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Pd.hairline),
      ),
      child: Column(children: children),
    );
  }
}