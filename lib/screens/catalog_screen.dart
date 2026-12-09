import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../connectors/connector_settings.dart';
import '../connectors/nango_client.dart';
import '../theme/tokens.dart';

/// Nango's catalog, searchable, with the connect step attached.
///
/// Connecting is two Nango calls: make sure an integration exists for the provider,
/// then mint a connect session and open the hosted link. The app never sees the
/// provider's credentials at any point.
class CatalogScreen extends StatefulWidget {
  const CatalogScreen({required this.settings, super.key});

  final ConnectorSettings settings;

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  final _search = TextEditingController();
  List<NangoCatalogProvider>? _providers;
  String? _error;
  String? _busyKey;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = await widget.settings.client();
    if (client == null) return;
    setState(() { _error = null; });
    try {
      final providers = await client.catalog(search: _search.text.trim(), limit: 60);
      if (mounted) setState(() => _providers = providers);
    } on NangoException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      client.close();
    }
  }

  Future<void> _connect(NangoCatalogProvider provider) async {
    setState(() { _busyKey = provider.key; _error = null; });
    final client = await widget.settings.client();
    if (client == null) return;
    try {
      await client.ensureIntegration(provider.key);
      final session = await client.createConnectSession(
        endUserId: widget.settings.installId,
        allowedIntegrations: [provider.key],
      );
      final link = session.connectLink;
      if (link == null || link.isEmpty) {
        throw NangoException(200, 'Nango returned no connect link');
      }
      final uri = Uri.parse(link);
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) throw NangoException(200, 'Could not open the browser');
    } on NangoException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not reach Nango: $e');
    } finally {
      client.close();
      if (mounted) setState(() => _busyKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final providers = _providers;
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
                  IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.chevron_left, color: Pd.ink)),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Catalog', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                      Text('every app Nango can connect', style: TextStyle(fontSize: 11.5, color: Pd.muted)),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
                child: Row(
                  children: [
                    const Icon(Icons.search, size: 18, color: Pd.faint),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _search,
                        autocorrect: false,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _load(),
                        style: const TextStyle(fontSize: 13, color: Pd.ink),
                        decoration: const InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(vertical: 13),
                          hintText: 'Search 1,600 apps',
                          hintStyle: TextStyle(fontSize: 13, color: Pd.faint),
                        ),
                      ),
                    ),
                    IconButton(onPressed: _load, icon: const Icon(Icons.arrow_forward, size: 18, color: Pd.muted)),
                  ],
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFF6EBDD), borderRadius: BorderRadius.circular(12)),
                  child: Text(_error!, style: const TextStyle(fontSize: 12, height: 1.4, color: Pd.stuckAmber)),
                ),
              ),
            Expanded(
              child: providers == null
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent))
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: providers.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        final provider = providers[i];
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(provider.displayName,
                                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                                    const SizedBox(height: 2),
                                    Text(provider.subtitle,
                                        style: const TextStyle(fontSize: 11, color: Pd.muted)),
                                  ],
                                ),
                              ),
                              _busyKey == provider.key
                                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent))
                                  : TextButton(
                                      onPressed: _busyKey == null ? () => _connect(provider) : null,
                                      child: const Text('Connect',
                                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Pd.accentInk)),
                                    ),
                            ],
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
