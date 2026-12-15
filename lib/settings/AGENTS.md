# lib/settings — provider, model, key

- The key lives only in `flutter_secure_storage` and is never written to `provider.json` or any log. `provider.json` stores the provider and model choice, no secret.
- Everyone reads secure storage through the 5 s timeout; never add an un-timed read or write on a startup path, because a restored preferences file without its Keystore key wedges the plugin.
- OpenCode Go and OpenCode Zen models are fetched live from the provider's `baseUrl`; built-in providers use hardcoded model IDs. A refresh failure keeps the cached list and surfaces the error.
- `hasKey` and `model` are what gate a real harness (and a proactive run). If you add a provider, add its key environment name in `harness_factory.dart` too.
- Provider or key changes start a new `ProviderProxy` and rewrite the route; no harness starts or stops the proxy itself.
- A debug build has no updater, so the release-channel switch is hidden there.

Tests: `test/models_test.dart`, `test/provider_proxy_test.dart`, and the settings sheet in `test/app_test.dart`.
