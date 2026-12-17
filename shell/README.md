# Shell

Speak to the Dojo from an Apple Watch Ultra, check what the watch heard, and read the reply. No iPhone needed.

Shell lives in its own folder in this repo and shares nothing with EverPresent. It has three parts:

| Folder | What it is |
| --- | --- |
| `watch/` | A watch-only SwiftUI app (`Shell/`) plus `ShellCore`, a Swift package with the state machine, storage and API client. ShellCore builds and tests on macOS and Linux. `project.yml` generates the Xcode project. |
| `service/` | The Mac service: FastAPI, SQLite and one durable worker. It handles pairing, upload, ffmpeg decoding, whisper.cpp, Dojo routing and Claude. Everything is mocked until you turn it on. |
| `contracts/` | `openapi.json`, generated from the service. A test fails if it drifts. |
| `fixtures/` | Synthetic Dojo profiles, vocabulary, tone clips (no voices), scripted transcripts, captured API responses and benchmark manifests. |
| `docs/` | Network setup, Claude API notes, the benchmark and the status and checklist. |

## Two commands

```bash
shell/scripts/test.sh                      # lint, service tests, contract drift, ShellCore tests
shell/scripts/run-service.sh               # the Mac service, using ~/ShellService/config.toml
shell/scripts/run-service.sh --demo        # no config: fixtures + mock, http://127.0.0.1:8443 (curl only)
```

`test.sh` builds a virtualenv from `service/requirements.lock` the first time. ShellCore tests run when `swift` is on PATH.

## Mac startup

1. Install the tools: `brew install python@3.12 ffmpeg whisper-cpp xcodegen`.
2. Run `scripts/setup-voice.sh`. It downloads a Whisper model (about 550 MB) into `~/ShellService/models/`, tests it on a sample clip, and writes `~/ShellService/config.toml` with real transcription, mock Claude and this repo's paths filled in. (Copying `service/config.example.toml` by hand works too, but replace its `/path/to/…` placeholders.)
3. Set up Tailscale Funnel by following `docs/network.md`. It gives the Mac a trusted `https://…ts.net` address that works at home and on the iPhone hotspot. The watch only talks to a trusted certificate that matches the hostname.
4. Run `shell/scripts/run-service.sh`.
5. Pair the watch. On the Mac, run `cd shell/service && .venv/bin/python -m shell_service pair`. It prints a code like `GX2Y-NW49`. On the watch, type the Watch address it prints (`https://` is optional) and the code. The code lasts 5 minutes, works once and burns after 5 wrong tries.
6. Manage devices with `python -m shell_service devices`. Revoke one with `python -m shell_service revoke <device-id>`.
7. Point Shell at your real Dojo: `scripts/setup-dojo.sh "/path/to/your/Dojo"` (the folder with `SPLINTER.md`). It makes a read-only copy in `~/ShellService/dojo/real`, never touches the originals, adds a `real` workspace and makes it the default. Run it again after you edit the originals.
8. Optional: `scripts/autostart.sh on` starts the service and the charm bridge when you log in and restarts them if they stop (`off`, `status`, `logs`). Logs go to `~/ShellService/logs`.
9. To let the agents look things up in your real tools (Asana, Gmail, Drive, ...): install Claude Code, sign in with your claude.ai account, then run `scripts/setup-agents.sh`. Read-only for now (see `docs/claude-api.md`).
10. When you want real answers, run `scripts/setup-claude.sh`. It stores your key in the Mac Keychain (or uses `ant auth login`), switches Claude on, and makes one paid test call so you see it work before the watch does.

`[llm] daily_call_limit` (default 100) caps Claude calls per 24 hours.

For speed, use `transcriber.provider = "whisper_server"` (see `docs/speed.md`).

Everything defaults to safe settings: `transcriber.provider = "fixture"` and `llm.provider = "mock"`. To go live, set `transcriber.provider = "whisper_cpp"` with the model path, then `llm.provider = "anthropic"` (see `docs/claude-api.md`). These are two separate, deliberate switches.

## Simulator

```bash
cd shell/watch && xcodegen generate && open Shell.xcodeproj
```

1. Pick the **Shell** scheme and a watchOS simulator, then Run. The **Shell** scheme also runs the ShellCore tests under Test (⌘U).
2. The simulator also needs HTTPS. Make a `localhost` certificate with mkcert, trust its root in the simulator, then run the service on `127.0.0.1` (see `docs/network.md`, "Simulator").
3. Pair the simulator with `https://localhost:8443`.
4. Debug builds have **Settings → Sample clips**. These inject the fixture clips in place of the microphone. With the fixture transcriber, each one returns its scripted transcript.

The simulator only proves the flow on screen. Microphone quality, wrist-down behaviour and network reachability can only be checked on the Ultra.

## Physical watch

1. In `project.yml`, set `DEVELOPMENT_TEAM` and your own `bundleIdPrefix`. Run `xcodegen generate`.
2. Confirm the Ultra's watchOS version. The deployment target is 10.0, so raise it if Xcode offers newer APIs you want.
3. Put the watch and an awake Mac on the same trusted Wi-Fi. The watch must resolve the certificate's hostname to the Mac (see `docs/network.md`). Simulator `localhost` proves nothing here.
4. Build to the watch from Xcode, pair it, and run the first demonstration in `docs/status.md`.

## Desk (browser)

Shell in the Mac's browser, using its microphone: pick an agent, hold Space (or
click Talk), check and edit the transcript, Ask, read the answer. Recent
answers stay in the right-hand column for 24 hours.

- `scripts/desk.sh demo`: one command. A demo service (any recording gets a
  sample transcript, replies are marked MOCK), a pairing code, and the page.
- `scripts/desk.sh`: with the real service already running.

The page lives at `/desk` on the service. It pairs like a device, remembers its
pairing in the browser, and shows portraits from `~/ShellService/art/` to
paired devices only. Browsers allow the microphone on the Mac itself
(`127.0.0.1`) or over https, such as your Tailscale address.

## USB charm

The Waveshare ESP32-S3 board can be a second device over USB. Back up, flash, pair and run with `scripts/charm.sh`; see [`charm/README.md`](charm/README.md).

## Artwork (private, optional)

Keep agent portraits and the app icon in `~/ShellService/art/` (`splinter.png`,
`leonardo.png`, … and `shell.png` for the icon). They never go in git.

- **Charm:** the bridge sends them over USB when the charm connects.
- **Watch:** run `scripts/watch-art.sh` once before building in Xcode. It copies
  them into the app's asset catalog as git-ignored files. Without it the watch
  shows initials, and Xcode warns that the app icon is missing.

## Recovery

| Symptom | Fix |
| --- | --- |
| "Saved on watch. Mac unavailable." | Wake the Mac and start the service, then tap **Retry**. The same job ID is resent and the Mac returns the job it already has, so a retry never duplicates. |
| "This watch isn't paired." | Run `pair` on the Mac and enter the new code. Old tokens stay revoked. |
| "Couldn't confirm completion." | The Claude call may or may not have finished. Nothing resends on its own. Tap **Retry** to send it once more. |
| Service crashed mid-job | On restart, transcriptions redo themselves. A paid call that was in flight is marked "Couldn't confirm completion" and is never replayed automatically. |
| Want everything gone | **Inbox → Clear history** removes it locally at once and on the Mac. You can also delete `data_dir` on the Mac. |
| Agent shows Unavailable | A profile file is missing from that workspace's Dojo folder. `GET /v1/agents` lists `missing_dependencies`. |

## Data handling

- Audio goes to the Mac only. The Mac deletes it once a transcript is stored, or when you discard. The watch deletes its copy once the Mac has a transcript, or when you discard.
- Unsent audio expires after 24 hours, and conversations are kept for 24 hours on both sides. Cleanup runs at startup and every 10 minutes.
- Confirmed text, the last four exchanges in that thread and the relevant approved Dojo files leave the Mac for Claude. Deleting locally can't guarantee deletion at the provider.
- Logs hold opaque IDs, timings and error categories only. They never hold transcripts or answers.
- Recordings, databases, local config, keys and private Dojo exports stay outside git (see `.gitignore`).
