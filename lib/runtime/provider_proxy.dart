import 'credential_proxy.dart';
import 'pi_config.dart';

/// One loopback credential proxy for every Pi process in the app.
///
/// Chat and the proactive run used to each start their own proxy and rewrite
/// the global models.json route. Whichever one stopped left the other's next
/// request pointing at a dead port, which surfaced as ECONNREFUSED. The proxy
/// is cheap to share and has no per-session state.
class ProviderProxy {
  ProviderProxy._(this.proxy, this.providerId, this.upstream, this.key);

  final CredentialProxy proxy;
  final String providerId;
  final Uri upstream;
  final String key;

  static ProviderProxy? _current;

  static Future<CredentialProxy> acquire({
    required String providerId,
    required Uri upstream,
    required String key,
    required PiConfig config,
  }) async {
    final current = _current;
    if (current != null &&
        current.providerId == providerId &&
        current.upstream == upstream &&
        current.key == key) {
      // A short-lived harness may have rewritten the route; put ours back
      // without touching the proxy process.
      if (config.providerBaseUrl(providerId) != current.proxy.baseUrl) {
        config.routeProviderTo(providerId, current.proxy.baseUrl);
      }
      return current.proxy;
    }

    await current?.proxy.stop();
    final proxy = CredentialProxy(upstreamBaseUrl: upstream, apiKey: key);
    await proxy.start();
    config.routeProviderTo(providerId, proxy.baseUrl);
    _current = ProviderProxy._(proxy, providerId, upstream, key);
    return proxy;
  }

  /// Tests and a real key/provider change; the next acquire starts fresh.
  static Future<void> reset() async {
    await _current?.proxy.stop();
    _current = null;
  }
}
