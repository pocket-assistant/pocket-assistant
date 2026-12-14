# Git and gh access without handing the agent the token

As built: **opt-in per install**, all repositories the Nango GitHub app is
authorized for, one account in v1, and **gh included** using the same proxy. The
GitHub token is cached in app memory for the life of the proxy and re-fetched
from Nango when the first request goes through a new proxy, and again after a
401; the guest gets a per-launch proxy token and a local certificate, never the
GitHub credential. The switch is
**Git & gh access** on the Connectors screen.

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
  directions. Requests up to 1 MB with a known content length are buffered so a
  retry can replay them; larger bodies stream directly.
- On a 401, the proxy clears the cached token, refreshes it from Nango once and
  retries a replayable request. Socket and timeout failures also retry once
  after a short delay when the request is replayable.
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

- `/api/v3/<rest>` and `/api/<rest>` → `https://api.github.com/<rest>`
- `/api/graphql` and `/api/v3/graphql` → `https://api.github.com/graphql`
- `/api/uploads/<rest>` → `https://uploads.github.com/<rest>`
- anything else (git smart HTTP) → `https://github.com/<path>` with Basic auth

gh sees a logged-in enterprise host; the app replaces the launch token with the
real one. The guest never holds the real token.

The certificate is a self-signed cert for `127.0.0.1` bundled with the app. The
guest gets only the certificate (public), via `SSL_CERT_FILE`. Git is rewritten
to the plain-HTTP listener by `.gitconfig`, so no `GIT_SSL_CAINFO` is set. The
key stays in the app.

Known quirks to verify on device:

- gh treats the host as GitHub Enterprise. Most API commands work through the
  path mappings, but dotcom-only behaviour may still differ.
- `gh repo clone` may resolve through the API and then invoke git against the
  local HTTPS host; the proxy handles that path too. Direct `git clone` uses the
  HTTP git proxy.
- `gh release upload` uses an upload URL from the API response. The proxy maps
  `/api/uploads/*` to `uploads.github.com`, but an absolute
  `uploads.github.com` URL in that response is not rewritten and would bypass
  the loopback host; it is not device-validated yet.

## Opt-in per install

- Connectors row: **"Git & gh access"**, off by default and shown only when a
  `github` connection exists. Turning it on shows a confirmation warning that
  the agent can clone and push to every repository this account can reach.
- Turning it on:
  1. `GitHubAccess.verifyToken` proves the Nango key may read the GitHub access
     token (`GET /connections/{id}?provider_config_key=github`); a failure here
     stops before anything is installed.
  2. apt-installs `git`, `gh` and `ca-certificates` through the app-side apt
     proxy (once; re-done after a runtime reinstall), extracting the debs with
     `tar --hard-dereference`.
  3. Checks `/usr/bin/git` and `/usr/bin/gh` exist and runs
     `/usr/bin/git --version` and `/usr/bin/gh --version` inside the guest.
     That is the smoke test; there is no `git ls-remote` or `gh auth status` at
     enable time.
  4. `setGitAccess(true)` persists the preference. The next harness build starts
     `GitHubProxy`, writes `.gitconfig` and the local cert, and sets
     `GH_HOST`/`GH_ENTERPRISE_TOKEN`/`SSL_CERT_FILE` in Pi's environment.
- `GitHubAccess.warm` pre-installs the binaries in the background as soon as the
  app loads or the connection list loads with a ready runtime and a `github`
  connection; the switch joins the same install future. Finishing bumps
  `gitRevision`, which is part of Chat's harness signature.
- Turning it off: the next harness build stops the proxy and removes the
  app-owned `.gitconfig` (only one carrying the proxy marker) and certificate.
- The setting persists in app storage, not the guest. Without a `github`
  connection no proxy starts and the switch is not shown.
- The warning is explicit: while enabled, the agent can clone and push to every
  repository this account can reach. It cannot read the token.

## Security

Protected: the GitHub credential. The guest can print `GH_ENTERPRISE_TOKEN` or
the git launch token, but both only open the loopback proxy. The real token is
cached in app memory for the life of the proxy, refreshed on a 401, and dropped
when the proxy stops; it is injected on the way out.

Not protected: the data. The agent can clone private code and push commits; that
is the capability being granted. A prompt-injected model can exfiltrate repository
contents through any allowed tool or the network. The approval gate is the real
answer. The proxy is also the natural place to log clone/push/API targets and,
later, require approval for pushes.

Multiple accounts: one proxy instance maps to one Nango connection in v1.
Multiple accounts would need one host path and token pair per connection.

## Remaining decisions

1. Do we log every clone/push/API call app-side for audit? Recommended yes; not
   built.
2. Is `gh release upload` in v1? The `/api/uploads/*` mapping is built; it
   still needs device validation for absolute upload URLs.

## Pre-install and speed

The tools are installed in the background, not when the switch is flipped. As
soon as the app has a GitHub connection and a ready runtime, it downloads the
Ubuntu packages through the app-side apt proxy and unpacks their data with
`tar --hard-dereference`. Flipping the switch is then a file check plus the
Nango token check.

dpkg itself cannot unpack on Android: it creates backup hardlinks, and `link()`
inside app data is denied. The installer therefore downloads the debs with apt
and extracts their data directly; maintainer scripts are skipped, `ldconfig`
and `update-ca-certificates` are run by hand. This is the `shortcut:` in
`github_access.dart`; a prebuilt rootfs is the upgrade if apt is ever needed
for more than git and gh.
