import 'package:flutter/material.dart';

import '../settings/app_settings.dart';
import '../theme/tokens.dart';

/// The provider list. Selecting one is a single tap: the key is what needs care,
/// and that happens on Settings.
class ProvidersScreen extends StatelessWidget {
  const ProvidersScreen({required this.settings, super.key});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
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
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text('Providers', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                      Text('what Chief thinks with',
                          style: TextStyle(fontSize: 11.5, color: Pd.muted)),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                itemCount: providerCatalog.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, i) {
                  final option = providerCatalog[i];
                  final selected = option.id == settings.providerId;
                  return InkWell(
                    onTap: () async {
                      await settings.selectProvider(option);
                      if (context.mounted) Navigator.of(context).maybePop();
                    },
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                      decoration: BoxDecoration(
                        color: selected ? Pd.accentSoft : Pd.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: selected ? Pd.accent : Pd.hairline),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(option.label,
                                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                                if (option.note != null) ...[
                                  const SizedBox(height: 3),
                                  Text(option.note!,
                                      style: const TextStyle(fontSize: 11, color: Pd.muted)),
                                ],
                              ],
                            ),
                          ),
                          if (selected)
                            const Icon(Icons.check, size: 18, color: Pd.accent)
                          else
                            const Icon(Icons.chevron_right, size: 18, color: Pd.faint),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
