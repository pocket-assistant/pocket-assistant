> **SUPERSEDED — historical reference, do not follow.** This is the old Mac +
> Tailscale Serve design, where the Mac published its loopback adb on
> `tcp:5037`. The live path is the phone's Pocket Assistant relay on
> `tcp:5038`, driven by `tool/remote_adb_la.sh` over userspace `tailscale nc`.
> The ACL example in step 4 allow-lists `tag:mac-relay:5037` and would block
> the phone path. Kept for history; the body below is unmaintained.

# Remote adb: Fresno Mac side

The phone is USB-attached to the Mac. The Mac keeps an adb server on
`127.0.0.1:5037` and publishes **only that port** through Tailscale Serve as raw
TCP. The LA container joins the same tailnet with userspace `tailscaled`
(separate unit, `tool/remote_adb_la.sh`), dials the Mac's tailnet address on
5037 and forwards it to a local port, where the LA `adb` client connects.

No Tailscale SSH, no OpenSSH, no `adb -a`, no Funnel, no adb over Wi-Fi.

Values used below:

| Name | Meaning |
| --- | --- |
| `MAC_TS_HOST` | the Mac's tailnet IPv4, `100.x.y.z` |
| `SERIAL` | the phone's adb serial, from `adb devices -l` |

Run every step on the Mac, as your own user, in Terminal. Do not publish the
port (step 5) before the ACL (step 4) is in force.

## 1. Tailscale, standalone build

Install the **standalone** macOS package from `tailscale.com/download/mac` (the
`.pkg`). Not the Mac App Store build, not `brew install tailscale`: only the
standalone build ships the CLI this guide uses, at
`/Applications/Tailscale.app/Contents/MacOS/Tailscale`.

```sh
ls -l /Applications/Tailscale.app/Contents/MacOS/Tailscale
```

Sign in from the menu-bar app (`Log in…`), then let your user drive it without
sudo:

```sh
TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
sudo "$TS" set --operator="$USER"
"$TS" status
```

`status` must end with `Backend: Running` and list your nodes. Turn on **Start on
Login** in the Tailscale menu-bar menu, log out and back in once, and check
`"$TS" status` again. If it is not running after login, the LaunchAgent in step 3
never starts.

## 2. Pin platform-tools 37.0.3

The LA sandbox client is platform-tools **37.0.3**. The Mac server must be the
same build, or the client prints `adb server version ... doesn't match this
client` and kills the server.

```sh
mkdir -p ~/opt
curl -fL -o ~/opt/platform-tools_r37.0.3-darwin.zip \
  https://dl.google.com/android/repository/platform-tools_r37.0.3-darwin.zip
unzip -q -o ~/opt/platform-tools_r37.0.3-darwin.zip -d ~/opt
rm -rf ~/opt/platform-tools-37.0.3
mv ~/opt/platform-tools ~/opt/platform-tools-37.0.3
~/opt/platform-tools-37.0.3/adb version | grep -F 'Version 37.0.3'
```

That `grep` must print a line containing `Version 37.0.3` (build string like
`37.0.3-<rev>`); nothing printed means the wrong archive and the relay will
serve the wrong server. Compare with the LA sandbox:

```sh
adb version   # on the LA container, inside the sandbox
```

Do not use a Homebrew `adb`, an IDE-managed SDK copy, or
`~/Library/Android/sdk/platform-tools`. Check nothing else wins on PATH:

```sh
which -a adb
```

GUIs on macOS do not read your shell PATH, which is why the relay below uses the
absolute path.

## 3. Keep adb alive over USB

Quit Android Studio and scrcpy before starting anything: each ships its own adb
and will claim 5037. Then confirm the port is free — this must print nothing:

```sh
sudo lsof -nP -iTCP:5037 -sTCP:LISTEN
```

If it lists a process, that is a foreign adb server. Stop that program, and if
`adb` itself is the one holding it, `~/opt/platform-tools-37.0.3/adb kill-server`
on the Mac, then re-check.

`adb server nodaemon` stays in the foreground, so it is parented by something
that also keeps the Mac awake. `caffeinate -s -i` does both: no idle system
sleep, no idle sleep, and it dies with adb so KeepAlive restarts the pair.

```sh
mkdir -p ~/opt/bin ~/Library/Logs
cat > ~/opt/bin/adb-relay <<'EOF'
#!/bin/bash
set -euo pipefail
ADB="$HOME/opt/platform-tools-37.0.3/adb"
exec /usr/bin/caffeinate -s -i "$ADB" -L tcp:127.0.0.1:5037 server nodaemon
EOF
chmod +x ~/opt/bin/adb-relay
```

The `-L tcp:127.0.0.1:5037` is what keeps adb loopback-only. Never start it with
`-a` or with `0.0.0.0`.

### Recommended: pin the relay to this phone

Without the flag, the Mac's adb key serves **any** USB device plugged in later,
and the LA node has full adb control of it. Verify the serial, then add
`--one-device SERIAL` to the `exec` line. Remove it deliberately only if you
want the relay to serve a different or additional phone.

```sh
~/opt/platform-tools-37.0.3/adb devices -l
# then in ~/opt/bin/adb-relay:
# exec /usr/bin/caffeinate -s -i "$ADB" -L tcp:127.0.0.1:5037 --one-device SERIAL server nodaemon
```

A wrong serial makes the server serve no device at all, so re-run
`adb devices -l` after the change.

### LaunchAgent

Log in to the GUI first: a LaunchAgent only runs inside a logged-in GUI session
and stops at logout or at the login window. Replace `USERNAME` with your short
user name — launchd does not expand `~`.

```sh
cat > ~/Library/LaunchAgents/com.pocket.adb-relay.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.pocket.adb-relay</string>
  <key>ProgramArguments</key>
  <array><string>/Users/USERNAME/opt/bin/adb-relay</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/Users/USERNAME/Library/Logs/adb-relay.log</string>
  <key>StandardErrorPath</key><string>/Users/USERNAME/Library/Logs/adb-relay.log</string>
</dict>
</plist>
EOF

launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pocket.adb-relay.plist
launchctl kickstart -k gui/$(id -u)/com.pocket.adb-relay
launchctl print gui/$(id -u)/com.pocket.adb-relay | grep -E 'state|pid'
tail -f ~/Library/Logs/adb-relay.log
```

`state = running` plus an `adb server started` log line means it works.
KeepAlive also recovers the server if a mismatched client kills it, and
`ThrottleInterval` stops a crash loop from burning CPU.

From LA, never run `adb kill-server` against the forwarded port: it sends
`host:kill` and kills this relay, not a local one. Restart it on the Mac with
`launchctl kickstart -k gui/$(id -u)/com.pocket.adb-relay`.

### If the Mac must relay at the login window

A LaunchDaemon runs before any GUI login, but it is a plain launchd job: no
shell, no `~`, no GUI session. Put it in
`/Library/LaunchDaemons/com.pocket.adb-relay.plist` with everything absolute,
add:

```xml
  <key>UserName</key><string>USERNAME</string>
  <key>EnvironmentVariables</key>
  <dict><key>HOME</key><string>/Users/USERNAME</string></dict>
```

point `ProgramArguments` at `/Users/USERNAME/opt/bin/adb-relay`, then
`sudo launchctl bootstrap system /Library/LaunchDaemons/com.pocket.adb-relay.plist`
and remove the LaunchAgent so two servers do not fight for 5037.

## 4. Lock it down

Serve accepts any tailnet node the ACL allows, and an adb server is full control
of the phone (`shell`, `install`, `pull`). Do this **before** step 5, so the
port is never published under the default allow-all rule.

The LA node can also run `adb tcpip <port>`, which moves the phone onto its own
Wi-Fi, outside the tailnet and outside this ACL. Never do that over the tunnel;
if the phone must leave USB, undo it and re-plan instead.

Admin console → Access controls. Give the LA node a tag, tag the Mac, and
**replace** the default allow-all rule
(`{"action":"accept","src":["*"],"dst":["*:*"]}`) — if it stays, every node in
the tailnet reaches 5037.

```json
{
  "tagOwners": {
    "tag:la-sandbox": ["autogroup:admin"],
    "tag:mac-relay": ["autogroup:admin"]
  },
  "acls": [
    { "action": "accept", "src": ["tag:la-sandbox"], "dst": ["tag:mac-relay:5037"] }
  ]
}
```

This policy is deny-by-default: removing the default allow-all rule also cuts
off every other device in the tailnet unless you keep or add its rules. If you
have other nodes, merge only their specific rules into `acls` before saving;
never re-add the allow-all rule.

The LA script logs in interactively and advertises `tag:la-sandbox`; no auth
key is stored. Tag the Mac with:

```sh
"$TS" set --advertise-tags=tag:mac-relay
"$TS" status --json | grep -A2 '"Tags"'
```

The output must show `tag:mac-relay` under `Self.Tags`. Tagged nodes never expire,
which also covers key expiry. If you would rather pre-authorize the LA node,
create an auth key carrying `tag:la-sandbox` and pass it to `tailscale up`
instead.

If the tailnet uses device approval or Tailnet Lock, approve the LA node there
first. Until it is approved it cannot connect at all, and every symptom looks
like an ACL miss.

If you keep either node untagged instead, disable expiry by hand on both: admin
console → Machines → node → `⋯` → **Disable key expiry**. An expired Mac drops
off the tailnet and the LA forward dies with no useful error.

## 5. Tailscale Serve, raw TCP 5037

**Hard gate.** Do not run `serve` until all of these are true, or the port is
open to the whole tailnet:

- `tagOwners` and `acls` are saved in the admin console.
- The default allow-all rule is gone; only the specific rules you kept remain.
- The Mac carries `tag:mac-relay`: `"$TS" status --json` shows it under
  `Self.Tags`.
- The LA node carries the `src` tag in the policy (step 4).

Then publish loopback only:

```sh
"$TS" serve --bg --tcp=5037 tcp://127.0.0.1:5037
"$TS" serve status
"$TS" ip -4
```

`serve status` must show `tcp://<mac-name>:5037 -> tcp://127.0.0.1:5037` and no
`https://` entries. `--bg` persists the config across `tailscaled` restarts.
`"$TS" ip -4` prints the `100.x.y.z` to use as `MAC_TS_HOST`; use the IP, not
the MagicDNS name, because the LA container's tailnet DNS may not be set up.

If the first `serve` prints a consent URL for HTTPS certificates, open it once
and enable **HTTPS Certificates** for the tailnet (admin console → DNS). Raw TCP
does not use that certificate, but some versions gate `serve` on the setting.
Re-run the command after enabling it.

Never run `"$TS" funnel ...`: Funnel publishes to the public internet.
`"$TS" funnel status` must be empty. To undo Serve: `"$TS" serve reset`.

Confirm adb is loopback-only and Tailscale is the only other listener:

```sh
sudo lsof -nP -iTCP:5037 -sTCP:LISTEN
```

Expected, and nothing else:

```text
adb            412 USER    5u  IPv4 ...  TCP 127.0.0.1:5037 (LISTEN)
IPNExtension   918 USER   10u  IPv4 ...  TCP 100.x.y.z:5037 (LISTEN)
```

`adb ... *:5037` or `0.0.0.0:5037` means `adb -a` or a stray `adb start-server`:
`adb kill-server`, then restart the relay. On newer builds Serve may run as
`Tailscale` rather than `IPNExtension`; any Tailscale process on the `100.x`
address is correct.

## 6. Sleep

The relay's `caffeinate -s -i` covers idle sleep only. Closing the lid still
sleeps the Mac (clamshell mode needs power plus an external display), and then
the LA forward hangs instead of failing fast.

Keep the Mac on power, and for a run that needs the lid shut:

```sh
sudo pmset -a disablesleep 1   # temporary: ignore the lid
pmset -g | grep SleepDisabled  # 1
```

Revert as soon as you are done, before the Mac goes in a bag:

```sh
sudo pmset -a disablesleep 0
pmset -g | grep SleepDisabled  # 0
```

This also disables thermal protection; a shut lid on battery with no airflow can
cook the machine. Never leave it set.

## 7. Verify, then troubleshoot

On the Mac:

```sh
~/opt/platform-tools-37.0.3/adb devices -l
```

The phone line must end in `device`, with `model:` and `transport_id:`:

```text
R5CT1234567      device product:e3q model:SM_S928B device:e3q transport_id:1
```

`unauthorized` means the RSA prompt is unanswered: look at the phone and tap
**Allow** (and **Always allow from this computer**). `offline` is a stale
server: on the Mac, `adb kill-server`, then
`launchctl kickstart -k gui/$(id -u)/com.pocket.adb-relay`, and replug USB.

**Revoke USB debugging authorizations** (Developer options) deletes the phone's
keys. The relay then shows `unauthorized` until you answer the prompt again;
this is expected and needs no relay restart.

| Symptom | Cause and fix |
| --- | --- |
| `adb server version (41) doesn't match this client (40); killing...` | One side is not platform-tools 37.0.3 (Homebrew, IDE-managed, or stale). Both report server version 41 at 37.0.3, so a mismatch means different builds. Run `adb version` on both sides; both must be 37.0.3. KeepAlive restarts the server after this kill, but fix the version. |
| `cannot bind 'tcp:127.0.0.1:5037'` in `~/Library/Logs/adb-relay.log` | Another adb holds 5037 — Android Studio, scrcpy, or a manual `adb start-server`. Quit them, confirm with `sudo lsof -nP -iTCP:5037 -sTCP:LISTEN`, then `launchctl kickstart -k gui/$(id -u)/com.pocket.adb-relay`. |
| From LA, connect to `100.x.y.z:5037` times out while `tailscale ping` works | ACL. Confirm the LA node's tag is the `src` and the Mac's is the `dst`, and that the default allow-all rule is gone. If the LA node is unapproved or Tailnet Lock is not signed, fix that first. |
| `tailscale status` shows the Mac `offline` or `expired` | Key expiry, or the Mac slept or logged out. Disable expiry; see step 6. |
| `serve status` empty after a reboot | `--bg` was not used, or Serve was reset. Re-run step 5. |
| `serve: access denied` / `must be run as root` | `set --operator` was not applied. Run `sudo "$TS" set --operator="$USER"`, or prefix the command with `sudo`. |
| Serve prints a certificate consent URL and fails | HTTPS certificates are not enabled for the tailnet. Open the URL once, enable them, re-run. |
| LA `adb devices` is empty but the Mac sees the phone | LA is talking to its own local server, not the forward. Use `adb -H 127.0.0.1 -P <forwarded-port> devices -l`, or match `ANDROID_ADB_SERVER_PORT` to the forwarded port. |
| Everything dies when the lid closes | Sleep. Step 6, then retest. |

Two checks after every reboot:
`launchctl print gui/$(id -u)/com.pocket.adb-relay | grep state` and
`"$TS" serve status`.

## 8. What to send back to LA

Two facts, nothing else:

```text
MAC_TS_HOST=100.x.y.z
phone: SERIAL device
```

`100.x.y.z` is the exact output of `"$TS" ip -4` on the Mac. `device` is the
state column of `adb devices -l` on the Mac — not `unauthorized`, not `offline`.
The LA side then forwards to `127.0.0.1:<port>` and runs
`adb -H 127.0.0.1 -P <port> devices -l`, which must print the same serial as
`device`. A different serial means the Mac is serving another phone: recheck
`--one-device`.