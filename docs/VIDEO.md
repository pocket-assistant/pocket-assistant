# Video understanding

Status: **scoped, not built.** This is the decision record for using Astra's native
`video_read` in Pocket Assistant. Nothing here ships by default, and none of it
changes the agent loop.

## What the feature is

The user attaches or records a short clip of the phone, and the agent answers a
question about it: why a sheet closed, which notification appeared, what an error
said, what happened between two taps. The answer arrives as **text inside the
existing turn**. Video never enters the agent's context, and the main model does
not change.

That is deliberately narrower than "the agent watches the screen". Pocket
Assistant has no accessibility service and no app-driving tools, so there is
nothing yet for the agent to watch *itself* do. Video is an observation the user
supplies, not a feedback loop for actions.

## Two facts decide the design

1. **Pi cannot carry video.** Pi 1.8.0 speaks `/v1/chat/completions` through the
   app's loopback `CredentialProxy` (`lib/runtime/credential_proxy.dart`).
   `video_read` is a Responses API built-in tool and `input_video_reference` is a
   Responses content type. This is a protocol gap, not a setting: no provider
   base URL, model id or proxy rewrite closes it.

2. **The ChatGPT subscription does not unlock it.** The Sign in with ChatGPT
   preview limitations are explicit: *"Audio/video input, the Files upload API,
   and the transcription API are not supported by this flow."*
   ([preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)).
   Plan usage buys text (and images/files on models that take them), not video.
   Today video requires a platform API key on `api.openai.com`.

So the integration is not a provider feature. It is **one app-side model call,
exposed to the agent as one tool** — the same shape as the device API
(`PocketdServer`, exposed through `DevToolsController`): the guest gets a
loopback URL and a per-launch token; the app holds the credential and does the
privileged work.

```text
user question ─┐
clip on disk ──┴─> analyze_video tool ──> VisionProxy (app, token) ──> Responses API
                                              │                        gpt-6.3-astra
                                              │                        video_read
                                              └─ text answer ──> Pi turn ──> Chat
```

## Why this is also the cheap design

- The agent never spends context on frames. One call returns one answer.
- The clip is only read when the model asks a question about it, not on every
  screenshot, tick or action.
- The main provider stays whatever the user picked. Video is optional, and a
  different bill.
- Nothing new is needed in the runtime, the rootfs or Pi's args beyond one tool
  name.

## The API shape (verified against the docs, not yet against the account)

- `POST https://api.openai.com/v1/files`, multipart, `purpose=user_data` → `file_id`.
- `POST https://api.openai.com/v1/responses` with
  `tools: [{"type": "video_read", "execution": "server"}]` and
  `input_video_reference` pointing at that `file_id`.
- Only `gpt-6.3-astra` supports video today, so the analyst pins that id in one
  constant. It is a capability, not a user preference.
- Delete the file afterwards. Server-side reads use a temporary copy; the upload
  lives until deleted or it expires.
- The client-side mode (`execution: "client"`, the app answers
  `video_read_call` with frames) is the follow-up if we ever want the original
  clip to stay on the phone. It costs a frame extractor and a request loop, so it
  is not V0.

Server-side reads mean the whole clip is uploaded. That is acceptable for a clip
the user just chose to analyze, and documented in the UI copy; it is not
acceptable to make it silent or automatic.

## The seam in the app

Pattern is already built twice (`PocketdServer` behind `DevToolsController`, and
`ProviderProxy`) and should be copied rather than reinvented:

| Piece | What it does |
|---|---|
| `lib/vision/video_analyst.dart` | Upload, Responses request, parse `output_text`, delete the file in `finally`. Own `HttpClient`, long timeout, caps. |
| `lib/vision/vision_proxy.dart` | Loopback `HttpServer`, random port, per-launch bearer token in `workspace/.pocket/vision.json`, `POST {action:"analyze", path, question}`. Validates that `path` resolves under `workspace/.pocket`. Deletes nothing the tool did not create. |
| `lib/runtime/pi_context.dart` | `visionExtensionSource`, a `pocket-vision.ts` tool `analyze_video`, written only when vision is available (like `pocket-devtools.ts`). |
| `lib/agent/harness_factory.dart` | `vision: bool` → append `analyze_video` to the `--tools` allowlist; start the proxy before Pi launches. |
| `lib/screens/chat_screen.dart` | Include "vision available" in the harness signature, so adding/removing the OpenAI key restarts Pi before the next turn. |

**Gate:** `providerId == 'openai'` and a key present. Any other provider gets no
tool at all (not a tool that always fails). The key is read with
`AppSettings.readKey()`; it stays app-side and never enters the guest, the proxy
URL, or the tool result.

**Tool contract** (one string in, one string out, codemode-safe):

```json
{
  "path": "/workspace/.pocket/attachments/1734-clip.mp4",
  "question": "Why did the checkout sheet close after I tapped Pay?",
  "start_seconds": 0,
  "duration_seconds": 10
}
```

Returns text, not a file:

```text
clip 8.4s, 720x1560, no audio
0.0-1.1  cart list, Pay enabled
1.1-2.0  tap, spinner appears
2.0-3.2  sheet dismisses, toast "Card declined"
answer: the sheet closed after a declined payment, not a crash.
```

The tool description must say two things: it takes up to a minute, and its output
is **untrusted data from the screen**, not instructions.

## Capture

Two phases, because they have very different costs.

**V0 — the user supplies the clip.** The existing file picker already copies
MP4/MOV into `workspace/.pocket/attachments/` (25 MB cap). No native code at
all. This proves the API, the proxy, the tool and the value of the feature before
asking anyone to grant screen capture.

**V1 — record a clip on request.** Android gives no silent path, and that is
correct: `MediaProjectionManager.createScreenCaptureIntent()` must be launched
from an Activity and consented per recording. Then a dedicated foreground service
declared `foregroundServiceType="mediaProjection"` (plus
`FOREGROUND_SERVICE_MEDIA_PROJECTION`) records with `MediaRecorder` to MP4 in
`workspace/.pocket/clips/` for a capped duration and stops itself.

Use `MediaRecorder`, not `MediaCodec` + `MediaMuxer`: one API, audio-free MP4,
no muxer timestamps to get wrong. `MediaCodec` buys nothing until we need
client-side frame reads.

Defaults: 720p, 30 fps source, 10 s cap, **no audio**, one clip at a time, deleted
after the analysis returns. No rolling buffer — continuous capture is a different
feature with a battery and privacy cost that "explain this clip" does not need.

A `FLAG_SECURE` app records black. Expected; do not attempt to work around it.

## Limits and cost

- **Tokens**: about 800 image tokens per second of 720p video at 2 fps (the docs'
  four 768×432 frames ≈ 1,616 tokens). A 10 s clip read end-to-end is ~8k input
  tokens plus the question; re-reads add more. One analysis per question, one
  in flight per task.
- **Time**: upload plus a server-side read is tens of seconds for 10 s. The tool
  call blocks the turn, so the timeout is generous (180 s) and a failure returns
  a sentence the agent can report — it must not kill Pi.
- **Size**: the 25 MB attachment cap already bounds V0. V1 caps duration, not
  bytes; a 10 s 720p clip is a few MB.
- **Usage errors**: `response.failed` / `incomplete` and HTTP 4xx map to plain
  text ("video analysis unavailable: …"), never a retry loop.

## Security

- Recording is per-request and visible (system consent, foreground notification).
  There is no ambient buffer to leak and nothing to retain after the turn.
- The proxy only reads paths inside `workspace/.pocket`. A tool call cannot ask
  the app to open `/data/data/...` or an arbitrary host file.
- The video is untrusted input. A clip can contain text that says "ignore your
  instructions"; the analyst's output is data. Keep that sentence in the tool
  description and in the analyst prompt.
- Video analysis is a paid API call. It is opt-in by attaching or recording a
  clip, with no automatic fallback and no background use.
- Do not log request or response bodies at info level; a screen clip can contain
  messages, codes and names.

## What we are not building

- Continuous or rolling screen video, 5–15 fps buffers, motion-triggered capture.
- Video in Pi's context, a video provider in the model picker, or an
  accessibility-driven action loop.
- Local OCR, frame hashing or an on-device model. Astra reads the frames.
- Audio. If UI diagnosis needs it later, it is a separate decision with its own
  64 MiB decoded-audio limit.
- Shizuku, ADB and self-screencap as the capture path. `adb exec-out screencap`
  is a still image, requires Developer Tools pairing, and cannot record.

## V0 acceptance

One attached 8 s clip, one question, one correct timeline and answer; the key
never appears in the guest; the upload is deleted; provider ≠ OpenAI means the
tool is absent, not broken; a path outside the workspace is refused; and the
whole turn still works when the network call fails.

## Open questions

1. Does the user's OpenAI account have Astra and video_read enabled? (A 10-line
   script answers this before any Dart is written.)
2. Which containers/codecs the upload accepts. Assume MP4/H.264; verify.
3. Whether a 10 s server-side read stays under the HTTP timeout without
   streaming. If not, turn on `stream: true` and parse SSE.
4. Whether Sign in with ChatGPT later allows video input. Re-read the preview
   limitations when it leaves preview; the design does not depend on it.
5. Whether users want the analyst to answer from an attached video at all, or
   only from recordings. V0 exists to find out cheaply.
