#!/usr/bin/env python3
"""Local stdio MCP server for Pocket Assistant's device tools.

Speaks the Model Context Protocol over stdio (one JSON-RPC object per line)
and forwards each call to the phone's pocketd server over HTTP. Every command
runs on the phone as the shell user through Shizuku; this process only carries
the request.

Environment:
  PHONE_URL    pocketd base URL (default http://100.84.241.53:5040)
  PHONE_TOKEN  bearer token from Pocket Assistant > Settings > Developer tools

No secret is stored in this file. Writes are refused by the phone unless
"Allow remote writes" is on.
"""
import base64
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

URL = os.environ.get("PHONE_URL", "http://100.84.241.53:5040").rstrip("/")
TOKEN = os.environ.get("PHONE_TOKEN", "")
if not TOKEN:
    token_file = os.environ.get("PHONE_TOKEN_FILE", "")
    if token_file:
        try:
            with open(token_file, encoding="utf-8") as handle:
                TOKEN = handle.read().strip()
        except OSError:
            TOKEN = ""
PROTOCOL = "2024-11-05"


def http(method, path, data=None, content_type="application/json"):
    request = urllib.request.Request(URL + path, data=data, method=method)
    request.add_header("Authorization", "Bearer " + TOKEN)
    if data is not None:
        request.add_header("Content-Type", content_type)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status, response.read(), response.headers.get_content_type()
    except urllib.error.HTTPError as error:
        return error.code, error.read(), "text/plain"
    except Exception as error:  # noqa: BLE001 - reported to the agent
        return 0, str(error).encode("utf-8"), "text/plain"


def _pump_client_to_process(client, stdin):
    try:
        while True:
            data = client.recv(65536)
            if not data:
                break
            stdin.write(data)
            stdin.flush()
    except OSError:
        pass
    finally:
        try:
            stdin.close()
        except OSError:
            pass


def _pump_process_to_client(stdout, client):
    try:
        while True:
            data = stdout.read(65536)
            if not data:
                break
            client.sendall(data)
    except OSError:
        pass
    finally:
        try:
            client.close()
        except OSError:
            pass


def start_tunnel(host, port):
    """Userspace-only transports (no tun) reach the tailnet through
    `tailscale nc`; this exposes one loopback port that urllib can speak HTTP
    to. Each HTTP request gets its own nc process, which is cheap compared to a
    device command."""
    global URL
    import socket
    import subprocess
    import threading

    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", 0))
    listener.listen(16)
    URL = "http://127.0.0.1:%d" % listener.getsockname()[1]

    tailscale = os.environ.get(
        "TAILSCALE_BIN", "/workspace/.tailscale/tailscale_1.106.5_amd64/tailscale"
    )
    control = os.environ.get("TAILSCALE_SOCKET", "/workspace/.tailscale/tailscaled.sock")

    def accept_loop():
        while True:
            client, _ = listener.accept()
            try:
                process = subprocess.Popen(
                    [tailscale, "--socket=" + control, "nc", host, str(port)],
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
            except OSError:
                client.close()
                continue
            threading.Thread(
                target=_pump_client_to_process, args=(client, process.stdin), daemon=True
            ).start()
            threading.Thread(
                target=_pump_process_to_client, args=(process.stdout, client), daemon=True
            ).start()

    threading.Thread(target=accept_loop, daemon=True).start()

def text(value):
    return {"content": [{"type": "text", "text": value}], "isError": False}


def failure(value):
    return {"content": [{"type": "text", "text": value}], "isError": True}


def json_call(method, path, payload=None):
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    status, body, _ = http(method, path, data)
    text_body = body.decode("utf-8", "replace").strip()
    if status == 0:
        return failure("Phone unreachable: " + text_body)
    if status >= 400:
        return failure("HTTP %d: %s" % (status, text_body))
    return text(text_body)


def as_text(value):
    return value if isinstance(value, str) else json.dumps(value)


def call(name, args):
    args = args or {}
    if name == "phone_info":
        return json_call("GET", "/info")
    if name == "phone_battery":
        return json_call("GET", "/battery")
    if name == "phone_activity":
        return json_call("GET", "/activity")
    if name == "phone_logcat":
        query = urllib.parse.urlencode(
            {k: v for k, v in {"lines": args.get("lines", 200), "tag": args.get("tag")}.items() if v}
        )
        return json_call("GET", "/logcat?" + query)
    if name == "phone_dumpsys":
        return json_call("GET", "/dumpsys?" + urllib.parse.urlencode({"service": args.get("service", "battery")}))
    if name == "phone_packages":
        return json_call("GET", "/packages?" + urllib.parse.urlencode({"thirdParty": "1" if args.get("third_party") else "0"}))
    if name == "phone_screenshot":
        status, body, _ = http("GET", "/screenshot")
        if status != 200:
            return failure("Screenshot failed: HTTP %d %s" % (status, body.decode("utf-8", "replace")))
        return {
            "content": [{"type": "image", "data": base64.b64encode(body).decode("ascii"), "mimeType": "image/png"}],
            "isError": False,
        }
    if name == "phone_input":
        return json_call("POST", "/input", {k: v for k, v in args.items() if v is not None})
    if name == "phone_exec":
        return json_call("POST", "/exec", {"command": args.get("command", ""), "timeoutMs": args.get("timeout_ms", 30000)})
    if name == "phone_settings":
        if "value" in args and args["value"] is not None:
            return json_call("POST", "/settings", {k: args.get(k) for k in ("namespace", "key", "value")})
        return json_call("GET", "/settings?" + urllib.parse.urlencode({"namespace": args.get("namespace", "global"), "key": args.get("key", "")}))
    if name == "phone_am":
        return json_call("POST", "/am", {"args": args.get("args", [])})
    if name == "phone_pull":
        return json_call("GET", "/pull?" + urllib.parse.urlencode({"path": args.get("path", "")}))
    if name == "phone_push":
        try:
            payload = base64.b64decode(args.get("content_base64", ""))
        except Exception:
            return failure("content_base64 is not valid base64")
        status, body, _ = http("PUT", "/push?" + urllib.parse.urlencode({"path": args.get("path", "")}), payload, "application/octet-stream")
        return failure("HTTP %d: %s" % (status, body.decode("utf-8", "replace"))) if status != 200 else text("pushed %d bytes" % len(payload))
    if name == "phone_install":
        try:
            payload = base64.b64decode(args.get("apk_base64", ""))
        except Exception:
            return failure("apk_base64 is not valid base64")
        status, body, _ = http("POST", "/install", payload, "application/vnd.android.package-archive")
        return failure("HTTP %d: %s" % (status, body.decode("utf-8", "replace"))) if status != 200 else text(body.decode("utf-8", "replace"))
    return failure("unknown tool " + name)


TOOLS = [
    ("phone_info", "Device model, Android version, build, battery and focused app.", {}),
    ("phone_battery", "Battery level, status and temperature.", {}),
    ("phone_activity", "The focused activity and the top of the activity stack.", {}),
    ("phone_logcat", "Recent logcat lines, optionally filtered by tag.", {"lines": ("integer", "Line count, default 200"), "tag": ("string", "Optional log tag")}),
    ("phone_dumpsys", "dumpsys for one service (battery, window, activity, wifi, ...).", {"service": ("string", "Service name")}),
    ("phone_packages", "Installed packages.", {"third_party": ("boolean", "Only third-party apps")}),
    ("phone_screenshot", "A PNG screenshot of the phone, returned as an image.", {}),
    ("phone_input", "Inject input: {action: tap|swipe|text|key, x, y, x2, y2, duration, text, key}.", {"action": ("string", "tap, swipe, text or key"), "x": ("integer", "tap/swipe start x"), "y": ("integer", "tap/swipe start y"), "x2": ("integer", "swipe end x"), "y2": ("integer", "swipe end y"), "duration": ("integer", "swipe duration ms"), "text": ("string", "text to type"), "key": ("integer", "key code")}),
    ("phone_exec", "Run a shell command on the phone as the shell user.", {"command": ("string", "Shell command"), "timeout_ms": ("integer", "Timeout, default 30000")}),
    ("phone_settings", "Read or write an Android setting; omit value to read.", {"namespace": ("string", "global, system or secure"), "key": ("string", "Setting name"), "value": ("string", "New value; omit to read")}),
    ("phone_am", "Run `am` with the given arguments (for example start -n pkg/.Activity).", {"args": ("array", "Arguments after am")}),
    ("phone_pull", "Read a file from the phone as text or base64.", {"path": ("string", "Absolute path on the phone")}),
    ("phone_push", "Write a base64 file to the phone.", {"path": ("string", "Absolute path on the phone"), "content_base64": ("string", "File content, base64")}),
    ("phone_install", "Install an APK from base64 bytes.", {"apk_base64": ("string", "APK bytes, base64")}),
]


def schema():
    tools = []
    for name, description, properties in TOOLS:
        schema_properties = {}
        for prop, (kind, note) in properties.items():
            schema_properties[prop] = {"type": kind, "description": note}
        tools.append({"name": name, "description": description, "inputSchema": {"type": "object", "properties": schema_properties}})
    return tools


def reply(message_id, result=None, error=None):
    message = {"jsonrpc": "2.0", "id": message_id}
    if error is not None:
        message["error"] = {"code": -32603, "message": error}
    else:
        message["result"] = result
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def main():
    host = os.environ.get("PHONE_TS_HOST", "")
    if host:
        start_tunnel(host, int(os.environ.get("PHONE_TS_PORT", "5040")))
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except json.JSONDecodeError:
            continue
        method = message.get("method")
        message_id = message.get("id")
        if message_id is None:
            continue
        if method == "initialize":
            reply(message_id, {
                "protocolVersion": PROTOCOL,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "pocket-phone", "version": "1.0"},
            })
        elif method == "ping":
            reply(message_id, {})
        elif method == "tools/list":
            reply(message_id, {"tools": schema()})
        elif method == "tools/call":
            params = message.get("params") or {}
            try:
                reply(message_id, call(params.get("name", ""), params.get("arguments") or {}))
            except Exception as error:  # noqa: BLE001 - never drop the reply
                reply(message_id, failure(str(error)))
        else:
            reply(message_id, error="unknown method " + str(method))
        sys.stderr.write("phone-mcp: %s\n" % method)
        sys.stderr.flush()


if __name__ == "__main__":
    main()