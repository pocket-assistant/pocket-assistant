import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import '../update/updater.dart';

/// Makes the one [Updater] reachable from any route without threading it
/// through every screen constructor.
class UpdateScope extends InheritedNotifier<Updater> {
  const UpdateScope({required Updater updater, required super.child, super.key})
      : super(notifier: updater);

  static Updater? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}

/// A slim bar above the tab bar: the only place an update appears unprompted.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final updater = UpdateScope.maybeOf(context);
    if (updater == null || updater.release == null) return const SizedBox.shrink();
    if (updater.stage == UpdateStage.idle || updater.stage == UpdateStage.checking) {
      return const SizedBox.shrink();
    }
    final release = updater.release!;
    final downloading = updater.stage == UpdateStage.downloading;
    final ready = updater.stage == UpdateStage.downloaded;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(
          color: Pd.accentSoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Pd.hairline),
        ),
        child: Row(
          children: [
            const Icon(Icons.system_update_alt, size: 20, color: Pd.accentInk),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Version ${release.versionName} is available',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 2),
                  if (downloading)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: LinearProgressIndicator(
                        value: updater.progress == 0 ? null : updater.progress,
                        minHeight: 3,
                        backgroundColor: Pd.sand,
                        color: Pd.accent,
                      ),
                    )
                  else
                    Text(
                      updater.error ??
                          (ready
                              ? 'Verified and ready to install'
                              : '${_megabytes(release.size)} download'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: updater.error == null ? Pd.muted : Pd.stuckAmber,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _action(context, updater),
          ],
        ),
      ),
    );
  }

  Widget _action(BuildContext context, Updater updater) {
    if (updater.stage == UpdateStage.downloading) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Text(
          '${(updater.progress * 100).round()}%',
          style: const TextStyle(fontSize: 12, color: Pd.accentInk),
        ),
      );
    }
    if (updater.stage == UpdateStage.installing) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent),
        ),
      );
    }
    final ready = updater.stage == UpdateStage.downloaded;
    return TextButton(
      onPressed: () => startUpdate(context, updater),
      style: TextButton.styleFrom(
        foregroundColor: Pd.accentInk,
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
      child: Text(ready ? 'Install' : (updater.error == null ? 'Update' : 'Retry')),
    );
  }
}

/// Download (if needed), verify, then hand the file to the system installer.
/// The installer confirmation is the only remaining tap.
Future<void> startUpdate(BuildContext context, Updater updater) async {
  if (updater.stage != UpdateStage.downloaded) {
    await updater.download();
    if (!context.mounted) return;
    if (updater.stage != UpdateStage.downloaded) {
      final message = updater.error;
      if (message != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
      return;
    }
  }
  final result = await updater.install();
  if (!context.mounted) return;
  if (result == 'permission') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Allow installs from Pocket Assistant to update.'),
        action: SnackBarAction(
          label: 'Settings',
          onPressed: () => updater.openInstallSettings(),
        ),
      ),
    );
  } else if (result != 'started') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(updater.error ?? 'The installer did not open.')),
    );
  }
}

String _megabytes(int bytes) => '${(bytes / (1024 * 1024)).round()} MB';
