import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_version.dart';
import '../theme/tokens.dart';
import 'github_report.dart';

/// Files an issue in the app's repository through GitHub's device flow.
/// Nothing is sent without the user tapping File.
class ReportBugScreen extends StatefulWidget {
  const ReportBugScreen({super.key});

  @override
  State<ReportBugScreen> createState() => _ReportBugScreenState();
}

class _ReportBugScreenState extends State<ReportBugScreen> {
  final _summary = TextEditingController();
  final _steps = TextEditingController();
  final _expected = TextEditingController();
  final _actual = TextEditingController();
  String? _token;
  DeviceCode? _code;
  bool _busy = false;
  String? _error;
  int? _filed;
  String _area = 'app';

  @override
  void initState() {
    super.initState();
    storedGithubToken().then((token) {
      if (mounted) setState(() => _token = token);
    });
  }

  @override
  void dispose() {
    _summary.dispose();
    _steps.dispose();
    _expected.dispose();
    _actual.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
      _filed = null;
    });
    try {
      final code = await startDeviceFlow();
      if (!mounted) return;
      setState(() => _code = code);
      final token = await waitForDeviceToken(code);
      await storeGithubToken(token);
      if (!mounted) return;
      setState(() {
        _token = token;
        _code = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    final token = _token;
    if (token == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _filed = null;
    });
    try {
      final number = await createGithubIssue(
        token: token,
        report: BugReport(
          summary: _summary.text,
          steps: _steps.text,
          expected: _expected.text,
          actual: _actual.text,
          version: appVersion,
          device: Platform.operatingSystemVersion,
          area: _area,
        ),
      );
      if (!mounted) return;
      setState(() {
        _filed = number;
        _summary.clear();
        _steps.clear();
        _expected.clear();
        _actual.clear();
      });
    } on HttpException catch (e) {
      if (e.message.contains('expired')) await clearGithubToken();
      if (mounted) {
        setState(() {
          _error = e.message;
          if (e.message.contains('expired')) _token = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final token = _token;
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: Column(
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
                      Text(
                        'Report a bug',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        'sends an issue to GitHub',
                        style: TextStyle(fontSize: 11.5, color: Pd.muted),
                      ),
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
                  if (token == null)
                    _SignInCard(
                      code: _code,
                      busy: _busy,
                      onSignIn: _busy ? null : _signIn,
                    )
                  else ...[
                    _areaField(),
                    const SizedBox(height: 12),
                    _field(_summary, 'Summary', 'One line: what broke?'),
                    const SizedBox(height: 12),
                    _field(
                      _steps,
                      'What were you doing?',
                      'Steps, in order',
                      lines: 4,
                    ),
                    const SizedBox(height: 12),
                    _field(
                      _expected,
                      'Expected',
                      'What should have happened',
                      lines: 2,
                    ),
                    const SizedBox(height: 12),
                    _field(
                      _actual,
                      'Actual',
                      'What happened instead',
                      lines: 2,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Version, channel, area and device are attached automatically. Images and logs are not included yet.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: Pd.muted,
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Pd.accent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _busy ? null : _submit,
                        child: _busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'File issue',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                      ),
                    ),
                  ],
                  if (_filed != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Filed as #$_filed. Thank you.',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Pd.liveGreen,
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: Pd.stuckAmber,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _areaField() {
    return _labeled(
      'Area',
      DropdownButtonFormField<String>(
        initialValue: _area,
        isDense: true,
        decoration: _decoration(),
        style: const TextStyle(fontSize: 13, color: Pd.ink),
        items: [
          for (final area in reportAreas)
            DropdownMenuItem(value: area, child: Text(area)),
        ],
        onChanged: _busy
            ? null
            : (area) {
                if (area != null) setState(() => _area = area);
              },
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint, {
    int lines = 1,
  }) {
    return _labeled(
      label,
      TextField(
        controller: controller,
        minLines: 1,
        maxLines: lines,
        style: const TextStyle(fontSize: 13),
        decoration: _decoration(hint: hint),
      ),
    );
  }

  Widget _labeled(String label, Widget child) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, color: Pd.ink)),
        const SizedBox(height: 6),
        child,
      ],
    );
  }

  InputDecoration _decoration({String? hint}) => InputDecoration(
    isDense: true,
    filled: true,
    fillColor: Pd.surface,
    hintText: hint,
    hintStyle: const TextStyle(fontSize: 12.5, color: Pd.faint),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Pd.hairline),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Pd.hairline),
    ),
  );
}

class _SignInCard extends StatelessWidget {
  const _SignInCard({
    required this.code,
    required this.busy,
    required this.onSignIn,
  });

  final DeviceCode? code;
  final bool busy;
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Sign in with GitHub',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 6),
          const Text(
            'The app files the issue as you. The token stays in the Android Keystore and can create issues only.',
            style: TextStyle(fontSize: 12, height: 1.45, color: Pd.muted),
          ),
          const SizedBox(height: 14),
          if (code == null)
            FilledButton.tonal(
              onPressed: onSignIn,
              child: const Text('Start sign-in'),
            )
          else ...[
            SelectableText(
              code!.userCode,
              style: const TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w600,
                letterSpacing: 3,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Enter this code at',
              style: TextStyle(fontSize: 12, color: Pd.muted),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => launchUrl(
                Uri.parse(code!.verificationUri),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new, size: 14),
              label: Text(
                code!.verificationUri,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Pd.accent,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 10),
                Text(
                  'Waiting for GitHub…',
                  style: TextStyle(fontSize: 12, color: Pd.muted),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
