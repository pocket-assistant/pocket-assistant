# Dictation

Local speech to text in the Chat and Tasks composers. The microphone is
recorded to a WAV, whisper.cpp transcribes it inside the PRoot guest, and the
words land in the message field for editing. Nothing is sent, and no audio or
text leaves the phone: there is no cloud speech API in this path. Tasks reuses
the same take and transcriber and appends to its own quick-add field.

## The model

`ggml-base.en-q5_1.bin` from the whisper.cpp project: 59,721,011 bytes
(~57 MB), English only, 5-bit quantised. Pinned in `runtime/pins.json` with its
SHA-256 and verified at fetch time by `tool/fetch_runtime.sh`.

base.en q5_1 is the smallest model whose dictated prompts hold up. `tiny.en`
q5_1 is about 32 MB, but it drops names and punctuation, which is exactly what a
prompt needs; `small.en` q5_1 is about 190 MB and roughly three times slower for
no gain on short sentences. The model is loaded per run: whisper-cli exits when
the text is written, so the ~60 MB does not sit in RAM beside Pi for the rest of
the session.

## Packaging

All of it is inside the existing rootfs, so the APK does not grow:

| File | Where |
| --- | --- |
| `whisper-cli` | `/usr/local/bin` |
| `libwhisper.so.1`, `libggml.so.1`, `libggml-base.so.1`, `libggml-cpu.so` | `/usr/local/lib/whisper` |
| `libgomp.so.1` | `/usr/local/lib/whisper` |
| `ggml-base.en-q5_1.bin` | `/usr/local/lib/whisper` |
| `LICENSE` | `/usr/local/lib/whisper` |

The binaries come from the official `whisper-bin-ubuntu-arm64.tar.gz` comparison
build, release `b5907` — the newest tag that publishes it. They need at most
GLIBC 2.34 and GLIBCXX 3.4.29; the Ubuntu base rootfs provides 2.39 and 3.4.33,
so no extra runtime is installed.

Three details are load-bearing:

- whisper-cli's `RUNPATH` is rewritten from `$ORIGIN` to
  `$ORIGIN/../lib/whisper`, because the CLI is in `bin` and its libraries are
  not. `tool/fetch_runtime.sh` checks the result.
- `libgomp.so.1` is shipped from Ubuntu's `libgomp1`. ggml links OpenMP,
  ubuntu-base does not include libgomp, and without it the loader stops before
  `main`. The fetch script checks every `DT_NEEDED` against what it ships.
- The transcriber starts the CLI with
  `GGML_BACKEND_PATH=/usr/local/lib/whisper/libggml-cpu.so`. whisper-cli calls
  `ggml_backend_load_all()`, which scans only its own directory and the working
  directory; without the pointer the model loads with zero backends and
  initialization aborts.

`libggml.so.1` loads `libggml-cpu.so` with `dlopen`, so that file has no
`DT_NEEDED` entry pointing at it; deleting it fails only at transcription time,
as an aborted init rather than a missing-library message.

`RuntimeLayout.hasWhisper` is deliberately not part of `isReady`: an install
made before dictation existed keeps chatting, and only the mic reports that the
runtime needs installing.

## Recording

`record` (^7.2.0) captures through `AudioRecord` to a 16 kHz mono 16-bit WAV,
the only format whisper.cpp accepts. The file is written under
`workspace/.pocket/dictation/`, because the guest only sees paths under
`/workspace`; the transcriber translates the host path to the guest path and
back.

A take is a one-shot file. The WAV and whisper's `.txt` output are deleted in a
`finally` block, success or failure, so the workspace does not accumulate audio
nobody asked to keep.

## States

The composer's mic sits between the field and Send and is hidden while the field
has text or a turn is running.

| State | What is drawn | Tap does |
| --- | --- | --- |
| idle | mic, 36 px | asks for the microphone, then records |
| listening | elapsed, stop | stops, then transcribes |
| transcribing | elapsed, cancel | kills whisper-cli and deletes the take |

The result is inserted at the end of whatever is already in the field, with the
caret after it and the keyboard focused. It is never sent.

Refusals are one snackbar each: microphone denied, runtime missing, nothing
recorded, no speech recognised, transcription failed or timed out. A refused
take is deleted.

whisper labels non-speech with tags instead of words — `[BLANK_AUDIO]`,
`[SILENCE]`, `[Music]`, `[Applause]`, `(silence)`, `*coughing*`,
`*laughs*`, `*sighs*` — and a quiet take can come back as nothing else.
A transcript made only of those tags is treated as empty: the refusals above
say no speech was recognised and nothing is inserted. A tag beside real words
is kept as whisper wrote it.

## Limits

- **Two minutes** per take. At 120 s the recording stops and the take is
  transcribed; anything longer than 120 s is refused by the transcriber.
- **0.4 s** minimum. Shorter is a fumbled tap, refused before the model loads.
- **Silence** (peak below -54 dBFS) is refused with the same prompt: check the
  microphone.
- **Three minutes** of process time. Past that the transcriber kills whisper-cli
  and reports a timeout. That is generous for a two-minute clip; whether it is
  enough on the S26 is a device check.
- Four threads. More threads on a big.LITTLE phone mostly buy heat.

## Device checks

The tests use a shell stand-in for whisper-cli and fake the recorder, so none of
this has been exercised on the S26 yet. It needs:

1. Recording: a granted `RECORD_AUDIO`, and a WAV whose header says 16000 Hz.
   If `AudioRecord` silently uses 48 kHz the transcriber says "not 16 kHz
   audio" instead of handing whisper a file it cannot read.
2. PRoot execution: whisper-cli actually starting under the loader, loading the
   model, and writing the transcript beside the WAV.
3. Time and heat for 5 s, 30 s and 120 s takes.
4. The keyboard and the mic button together on a phone with the new header
   collapsed.
