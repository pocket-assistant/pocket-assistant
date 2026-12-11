# Git and gh access without handing the agent the token

Decisions: **opt-in per install**, all repositories the Nango GitHub app is
authorized for, one account in v1, and **gh is included** using the same proxy.

The GitHub token stays in the app. The guest gets a per-launch proxy token and a
local certificate; it never gets the GitHub credential.

## The shape

```
git  ── HTTP loopback /github/... ──► git proxy ── HTTPS ──► github.com
gh   ── HTTPS 127.0.0.1:PORT/api/... ─► API proxy ── HTTPS ──► api.github.com
        (GH_HOST + GH_ENTERPRISE_TOKEN)      injects the real token
```

Both listeners live in one `GitHubProxy` service, started with the harness and
stopped with it. One random launch token authenticates both; it is worthless
outside loopback.

## git: smart HTTP proxy

- The guest's `.gitconfig` rewrites GitHub URLs:
  ```ini
  [url "http://127.0.0.1:PORT/github/"]
      insteadOf = https://github.com/
      insteadOf = git@github.com:
  [http "http://127.0.0.1:PORT/github/"]
      extraHeader = Authorization: Bearer <launch token>
  ```
- The proxy checks the launch token, maps `/github/<path>` to
  `https://github.com/<path>`, injects
  `Authorization: Basic base64("x-access-token:" + token)`, and streams both
  directions. Packs are large; no buffering.
- On a 401, refresh the token from Nango once and retry.
- Redirects are followed upstream so the guest never sees a `github.com` URL.

## gh: a local HTTPS host

gh does not need an HTTPS MITM proxy. It accepts a host and a port through
`GH_HOST`, treats it as an enterprise instance, and sends
`GH_ENTERPRISE_TOKEN`. Tested on the host with gh 2.45.0:

```
GH_HOST=127.0.0.1:18443
GH_ENTERPRISE_TOKEN=<launch token>
SSL_CERT_FILE=<local cert>
gh api user
→ GET /api/v3/user  Authorization: token <launch token>
```

The local HTTPS server terminates TLS with a certificate for `127.0.0.1`,
checks the launch token, and maps enterprise paths to dotcom:

- `/api/v3/<rest>` → `https://api.github.com/<rest>`
- `/api/graphql` → `https://api.github.com/graphql`
- `/api/uploads/<rest>` and other upload paths → the matching GitHub host
- anything else (git smart HTTP) → `https://github.com/<path>` with Basic auth

gh sees a logged-in enterprise host; the app replaces the launch token with the
real one. The guest never holds the real token.

The certificate is a self-signed cert for `127.0.0.1` bundled with the app. The
guest gets only the certificate (public), via `SSL_CERT_FILE`, and
`GIT_SSL_CAINFO` for any HTTPS git path. The key stays in the app.

Known quirks to verify on device:

- gh treats the host as GitHub Enterprise. Most API commands should work because
  the proxy maps the paths, but dotcom-only behavior and `uploads.github.com`
  URLs may need explicit mapping.
- `gh repo clone` may resolve through the API and then invoke git against the
  local HTTPS host; the proxy handles that path too. Direct `git clone` uses the
  HTTP git proxy.
- `gh release upload` uses an upload URL from the API response. If that URL is
  `uploads.github.com`, it bypasses the local host; map or rewrite it, or call
  uploads out of scope for v1 and use the MCP/API for releases.

## Opt-in per install

- Connectors row: **"Let the agent use git and gh"**, off by default.
- Turning it on:
  1. apt-install `git`, `ca-certificates`, and `gh` (about 40 MB, once;
     re-done after a runtime reinstall).
  2. Fetch the GitHub token from Nango
     (`GET /connections/{id}?provider_config_key=github`) into app memory.
  3. Start the proxy, write `.gitconfig`, write the local cert, set
     `GH_HOST`/`GH_ENTERPRISE_TOKEN`/`SSL_CERT_FILE` in Pi's environment.
  4. Smoke-test `git ls-remote` and `gh auth status` against a known repo.
- Turning it off: stop the proxy, remove the generated config/env.
- The setting persists in the app, not the guest. If the Nango connection is
  removed, the setting is disabled.
- The warning is explicit: while enabled, the agent can clone and push to every
  repository this account can reach. It cannot read the token.

## Security

Protected: the GitHub credential. The guest can print `GH_ENTERPRISE_TOKEN` or
the git launch token, but both only open the loopback proxy. The real token stays
in app memory and is injected on the way out.

Not protected: the data. The agent can clone private code and push commits; that
is the capability being granted. A prompt-injected model can exfiltrate repository
contents through any allowed tool or the network. The approval gate is the real
answer. The proxy is also the natural place to log clone/push/API targets and,
later, require approval for pushes.

Multiple accounts: one proxy instance maps to one Nango connection in v1.
Multiple accounts would need one host path and token pair per connection.

## Effort

- `GitHubProxy` git listener (streaming, auth, refresh): 2–3 days.
- HTTPS API listener + enterprise path mapping + cert: 2–3 days.
- apt install, config/env writer, harness lifecycle: 1–2 days.
- Opt-in row, status, retries, runtime-reinstall handling: 1 day.
- Device validation (private clone, push, gh api, gh pr, upload): 2 days.

A first cut can land git-only and add the gh HTTPS listener next; the opt-in and
proxy lifecycle are shared.

## Remaining decisions

1. Token storage: memory only (re-fetch from Nango on launch) or cached in the
   Keystore?
2. Do we log every clone/push/API call app-side for audit? Recommended yes.
3. Do we need `gh release upload` in v1, or defer it until the upload URL
   mapping is proven?

## Pre-install and speed

The tools are installed in the background, not when the switch is flipped. As
soon as the app has a GitHub connection and a ready runtime, it downloads the
Ubuntu packages through the app-side apt proxy and unpacks their data with
`tar --hard-dereference`. Flipping the switch is then a file check plus the
Nango token check, well under ten seconds.

dpkg itself cannot unpack on Android: it creates backup hardlinks, and `link()`
inside app data is denied. The installer therefore downloads the debs with apt
and extracts their data directly; maintainer scripts are skipped, `ldconfig`
and `update-ca-certificates` are run by hand. This is the `shortcut:` in
`github_access.dart`; a prebuilt rootfs is the upgrade if apt is ever needed
for more than git and gh.
