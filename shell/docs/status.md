# Shell status: milestones 0 to 2

Last updated 14 December 2026. These were built and tested in a Linux container with no Mac, Xcode, watch, Whisper model or API key. Anything that needs one of those is marked **untested**. Nothing here is reported as live unless it ran live.

## Your next three steps

1. On the Mac: `shell/scripts/test.sh`, then open `shell/watch/Shell.xcodeproj`, choose the **Shell** scheme and a watchOS simulator, and press ⌘B. Send the build output if it fails.
2. Set up Tailscale Funnel (`docs/network.md`, about 30 minutes), check the health address from the iPhone on cellular, then pair the simulator and the Ultra.
3. Run the first demonstration below on the Ultra with fixtures and the mock. Then switch on whisper.cpp, and only after that, Claude.

## Status

| Area | Check | Result |
| --- | --- | --- |
| Service | 76 automated tests (pytest) | **Passed** |
| Service | Lint and format (ruff) | **Passed** |
| Service | OpenAPI contract matches the code | **Passed** (test) |
| Service | Live HTTP: pair, PUT audio, review, ask, ready, 401 without token | **Passed** (uvicorn and curl, fixture transcriber, mock) |
| Service | HTTPS with a trusted CA; untrusted CA rejected; refuses LAN without TLS | **Passed** (local test CA) |
| Service | ffmpeg decode of AAC/M4A and WAV; silence, damaged and over-90 s rejected | **Passed** (synthetic tone clips) |
| Service | Invalid credentials, revoked device, code expiry, attempt limit, cross-device | **Passed** |
| Service | Duplicate Ask, lost acknowledgement, conflicting retry (409), stale revision | **Passed** |
| Service | Interrupted worker, malformed provider replies, delete while working, deleted job | **Passed** |
| Service | No tools and no live writes (request shape and call manifest) | **Passed** |
| Service | 24 h expiry, server audio deleted after transcript, Clear history | **Passed** |
| Service | Routing: named agent, lane, Splinter default, unavailable agent, addressee conflict | **Passed** |
| Service | Thread isolation, follow-up history, four-exchange cap, Unicode, $125,000 | **Passed** |
| Service | whisper.cpp adapter (fake `whisper-cli`: real WAV, prompt hints, curly quotes kept) | **Passed**. Real model **untested** |
| Service | Anthropic adapter request shape and error mapping (fake client) | **Passed**. Real API call **untested** |
| Speed | whisper-server adapter: loaded model, hints as prompt, curly quotes kept, CLI fallback when down, start, warm-up and stop (fake server) | **Passed**. Real whisper-server **untested** |
| Speed | Claude system prompt cached for 1 hour; token and cache counts logged | **Passed** (fake client). Real cache hits **untested** |
| Speed | Watch checks every second for 30 s, then every 2 s, then 5 s | **Passed** |
| Benchmark | Harness end to end on fixtures (WER, entities, critical tokens, timings) | **Passed**. Real recordings **untested** |
| ShellCore | 30 Swift tests on Linux (Swift 6.1.2) against captured service responses | **Passed** |
| ShellCore | Pairing address: bare `…ts.net` host gets `https://`; `http://` and paths refused | **Passed** |
| ShellCore | Offline clip survives relaunch; Retry sends once; lost ack doesn't duplicate | **Passed** |
| ShellCore | Offline Ask resends with the same Idempotency-Key after relaunch | **Passed** |
| ShellCore | Crown: Splinter default, one step to Donatello; favourites first | **Passed** |
| Xcode project | `project.yml` generates `Shell.xcodeproj` with the shared Shell scheme | **Passed** (XcodeGen 2.44.1 on Linux) |
| Watch app | SwiftUI target compiles | **Untested**: no watchOS SDK here. Written against the watchOS 10 APIs. |
| Watch app | Simulator run and screenshots (Home, Review, Answer, Offline) | **Untested** |
| Watch app | Microphone permission, recording, level meter, 80 s warning and 90 s stop | **Untested** (needs a device) |
| Watch app | Interruption and wrist-down saves a partial clip labelled incomplete | **Untested** (real Ultra) |
| Watch app | Background file upload completion | **Untested** (real Ultra) |
| Service | Daily Claude call cap stops before the model call; Retry works once raised | **Passed** |
| Service | Example config parses for Tailscale (loopback, no TLS, public URL); `pair` prints it | **Passed** |
| Network | Tailscale Funnel commands | **Untested** (checked against Tailscale's CLI source; not run on a Mac) |
| Network | Physical Ultra reaches the Mac over trusted HTTPS, at home and on the iPhone hotspot | **Untested** |
| Agents with tools | `claude_code` provider: Claude Code on the Mac with the claude.ai login (API keys stripped), Dojo folder as working dir, JSON schema, read-only hook (lookups allowed; send/edit/delete/Bash/writes denied) | **Passed** (stand-in `claude`). Real Claude Code and real connectors **untested** |
| Live progress | Job `progress` field ("Checking Asana"), streamed from Claude Code; shown on charm (firmware 0.3.0, with seconds counter), Desk and watch | **Passed** (stand-in `claude`, fake charm, ShellCore decode). Not seen on real hardware |
| Claude setup | `setup-claude.sh` finds a key (env, Keychain, sign-in), switches only `[llm] provider` after a typed yes with a backup; `try-claude` makes one call end to end | **Passed** (stand-in Keychain and mock Claude). Real call **untested** |
| Service | Bad or missing Claude credentials show "sign-in didn't work" (not "edit your question"); 402 shows a billing message | **Passed** (fake client) |
| Voice setup | `setup-voice.sh` writes a config the service loads (real paths, whisper_server, mock Claude), never edits an existing one | **Passed** (stand-in whisper programs) |
| Voice setup | Model download from Hugging Face and a real transcription | **Untested** (Hugging Face is blocked here) |
| Desk | `/desk` page, CSS and JS served with a strict content policy; nothing else under `/desk`; not in the API contract | **Passed** |
| Desk | Portraits only for paired devices; bad names refused | **Passed** |
| Desk | Headless Chromium with a fake microphone: pair, hold Space to record, transcript, edit, Ask, mock answer, history, follow-up in the same conversation, Done starts a new one, still paired after reload, no page errors | **Passed** (demo service, mock) |
| Desk | Speed line under each answer (browser waits + server steps); timing is private to the device | **Passed** |
| Speed | Desk checks every 0.3 s for 10 s (was 1 s): about 1.4 s less waiting per question in the browser run; charm bridge 0.25 s (was 0.5 s) | **Passed** (measured on mock) |
| Desk | Real microphone in Safari or Chrome on the Mac | **Untested** |
| Charm | Bridge: 22 tests (protocol, audio, full flow against the real service in-process, conflict, retry, discard, unpaired, portraits, status, follow-ups with history) | **Passed** (fixture transcriber, mock) |
| Charm | Portraits from `~/ShellService/art/` shown on the board | **Untested** on the board |
| Charm | `protocol.h` compiled with g++ and checked against the Python codec | **Passed** |
| Charm | Firmware compiles for ESP32-S3 (arduino-esp32 3.3.11), no warnings in our code | **Passed** |
| Charm | Backup, flash and restore script refuses to flash without a backup or with bad checksums | **Passed** (no board attached) |
| Charm | Runs on the board: screen, touch, mic level, USB link | **Untested** (board is on Neil's Mac) |
| Gate 2 | First paid Claude call, Splinter plus one approved specialist, measured latency | **Untested** (needs an API key and approved files) |

Failed: none. No check was skipped silently. Everything marked untested needs hardware, signing, a credential or a private file.

## Build output summary

```
shell/scripts/test.sh
  ruff check:   All checks passed!
  ruff format:  33 files already formatted
  pytest:       76 passed in 6.7s
  swift test:   Executed 30 tests, with 0 failures
xcodegen generate (2.44.1): Created project at shell/watch/Shell.xcodeproj
Live smoke (fixture + mock): upload→review 0.29 s; transcribed ms=151; answered ms=3
```

Those timings come from the fixture transcriber and the mock. They aren't the latency targets. Real timings need whisper.cpp on the Mac and the Ultra on Wi-Fi.

## First demonstration (run on the Ultra)

Start with fixtures and the mock (`provider = "fixture"` and `"mock"`). Every reply shows **Demo reply**.

1. [ ] Open Shell. Splinter is selected. Turn the crown one step to Donatello, or tap the name to choose from the list.
2. [ ] Tap the mic and say the Donnie line, then tap Stop. With the fixture transcriber, use **Settings → Sample clips → donnie-cpl** (debug builds) in place of the mic.
3. [ ] Review shows the exact text. Tap Ask, lower your wrist, then raise it and reopen Shell. The reply is under Donatello. It offers checks and makes no claims about the account.
4. [ ] Tap Follow up and use the **which-first** clip. The answer continues the same thread. Pick Raphael and ask something. Nothing from the Donatello thread appears.
5. [ ] Select Splinter and use **splinter-hooks**. The answer says Splinter assigned it to Michelangelo.
6. [ ] Stop the service, record, and see "Saved on watch. Mac unavailable." Start the service and tap Retry. Exactly one job appears (check `GET /v1/jobs`).

Then repeat steps 1 to 4 with `transcriber.provider = "whisper_cpp"` and your own voice. That is gate 1. Repeat once more with `llm.provider = "anthropic"` and approved files. That is gate 2: record the latency here.

## Checklist for Neil

- [ ] Mac: confirm macOS, Xcode version and the installed watchOS SDKs. Confirm the Ultra's watchOS version.
- [ ] Set `DEVELOPMENT_TEAM` and the bundle ID prefix in `shell/watch/project.yml`, then run `xcodegen generate`.
- [ ] Simulator build (⌘B) and test (⌘U). Report any compile errors.
- [ ] HTTPS hostname, certificate and local DNS (`docs/network.md`). Run `curl` without `-k` from another device.
- [ ] `brew install ffmpeg whisper-cpp`. Point `whisper_model` at the existing `ggml-large-v3-turbo.bin`.
- [ ] Physical checks: mic permission denied, then allowed; a silent clip; wrist down while recording; Mac asleep; relaunch mid-job.
- [ ] Record the 30 consented benchmark clips (`docs/benchmark.md`) and run `bench`.
- [ ] Approve a real workspace: put a read-only copy of approved exports (SPLINTER.md, OPERATIONS.md, one specialist and `roster.json`) in its own folder.
- [ ] Set up API access and billing separately from claude.ai. Run `scripts/setup-claude.sh` on the Mac; its test call is the one deliberate Ask.
- [ ] Screenshots: Home, Review, Answer and Offline from the simulator, then the Ultra.

## Not in this build

- Spoken replies, an open microphone, automatic approval, autonomous actions, connected data, Drive, Ledger, briefings and training proposals. The ShellOS USB kit (`ShellOS/Mac/shell.py`) wasn't in this workspace. The whisper adapter follows the brief's description of it (raw 16 kHz mono s16 PCM, wrapped in WAV in an isolated temporary folder, Unicode kept), and nothing from the charm firmware was touched. The new USB charm lives in `shell/charm/` and is separate from ShellOS.
- Remote endpoint and APNs (gate 3), complication and Action button (gate 4).
