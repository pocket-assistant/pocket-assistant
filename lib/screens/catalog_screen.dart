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
/// Nango's order is not alphabetical; people read this list as an A-Z index.
int _byName(NangoCatalogProvider a, NangoCatalogProvider b) =>
    a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());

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
  int _page = 0;
  bool _hasMore = false;
  bool _loadingMore = false;

  /// On by default: the point of the catalogue is apps that work without you
  /// registering an OAuth app somewhere first.
  bool _onlyReady = true;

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
    if (client == null) {
      if (mounted) setState(() => _error = 'Add a Nango key first.');
      return;
    }
    setState(() { _error = null; });
    try {
      final providers = await client.catalog(search: _search.text.trim(), limit: 60)
        ..sort(_byName);
      if (mounted) {
        setState(() {
          _providers = providers;
          _page = 0;
          _hasMore = providers.length == 60;
        });
      }
    } on NangoException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      // A socket failure is not a NangoException; without this the screen keeps
      // spinning with no explanation.
      if (mounted) setState(() => _error = 'Could not reach Nango: $e');
    } finally {
      client.close();
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    final client = await widget.settings.client();
    if (client == null) return;
    setState(() => _loadingMore = true);
    try {
      final next = _page + 1;
      final providers = await client.catalog(search: _search.text.trim(), limit: 60, page: next);
      if (mounted) {
        setState(() {
          _providers = [...?_providers, ...providers]..sort(_byName);
          _page = next;
          _hasMore = providers.length == 60;
        });
      }
    } on NangoException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not reach Nango: $e');
    } finally {
      client.close();
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _connect(NangoCatalogProvider provider) async {
    // Refuse before the browser: Nango's connect page would say "missing client ID,
    // secret and/or scopes", which is accurate and useless from here.
    if (!provider.connectsAsIs) {
      setState(() {
        _error = '${provider.displayName} needs its own OAuth app registered in Nango first. '
            'Turn on "Works out of the box" to see apps that connect without that.';
      });
      return;
    }
    debugPrint('nango connect: ${provider.key} setup=${provider.setupType} managed=${provider.usesNangoManagedApp}');
    final client = await widget.settings.client();
    if (client == null) {
      setState(() => _error = 'Add a Nango key first.');
      return;
    }
    setState(() { _busyKey = provider.key; _error = null; });
    try {
      await client.ensureIntegration(provider.key, nangoManaged: provider.usesNangoManagedApp);
      final session = await client.createConnectSession(
        endUserId: widget.settings.installId,
        // Tagged at birth with the same selector the agent session uses; without it
        // the connection exists but no session can reach it.
        tags: {'device': widget.settings.installId},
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
            if (providers != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${providers.where((p) => p.connectsAsIs).length} of these work without setup',
                        style: const TextStyle(fontSize: 11, color: Pd.muted),
                      ),
                    ),
                    _Toggle(
                      label: 'Works out of the box',
                      value: _onlyReady,
                      onChanged: (value) => setState(() => _onlyReady = value),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: providers == null
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent))
                  : Builder(builder: (context) {
                      final visible = _onlyReady
                          ? providers.where((p) => p.connectsAsIs).toList(growable: false)
                          : providers;
                      if (visible.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(32),
                          child: Text(
                            'Nothing here works without setup. Turn the filter off to see the ones that need an OAuth app.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
                          ),
                        );
                      }
                      return ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: visible.length + (_hasMore ? 1 : 0),
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        if (i == visible.length) {
                          return Center(
                            child: _loadingMore
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent),
                                    ),
                                  )
                                : TextButton(
                                    onPressed: _loadMore,
                                    child: const Text('Load more',
                                        style: TextStyle(fontSize: 12, color: Pd.accentInk)),
                                  ),
                          );
                        }
                        final provider = visible[i];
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
                              !provider.connectsAsIs
                                  ? const Padding(
                                      padding: EdgeInsets.only(right: 6),
                                      child: Text('Needs setup',
                                          style: TextStyle(fontSize: 11, color: Pd.faint)),
                                    )
                                  : _busyKey == provider.key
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
                      );
                    }),
            ),
          ],
        ),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            Icon(value ? Icons.check_box : Icons.check_box_outline_blank,
                size: 16, color: value ? Pd.accent : Pd.faint),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 11, color: Pd.muted)),
          ],
        ),
      ),
    );
  }
}
