# Speed: what's built in, and how to check it

Built 15 December 2026, before any timing on real hardware. Each change below is tested with fakes. None has been measured on the Mac or the Ultra yet.

## What's built in

| Stage | Change | Setting |
| --- | --- | --- |
| Whisper | `whisper-server` keeps the model loaded between clips. The service starts it on `127.0.0.1:8178`, runs one warm-up clip of silence, and stops it on exit. If it's down, that clip goes to `whisper-cli`, so a crash costs speed, never a transcript. | `[transcriber] provider = "whisper_server"`, `whisper_server_bin`, `whisper_model` |
| Claude | Each agent's files are cached for an hour instead of 5 minutes, so a question asked 20 minutes after the last one still hits the cache. Cache writes cost 2× instead of 1.25×; cache reads are about 0.05× of normal input. | `[llm] cache_ttl = "1h"` |
| Claude | Detail text is capped at about 150 words unless Neil asks for more or for a draft. Shorter answers come back sooner. | House rules in `llm.py` |
| Watch | Asks the Mac every second for the first 30 seconds, then every 2, then every 5. The answer shows about a second after it's ready. | `PollSchedule` in ShellCore |

Already in place: no automatic retries on paid calls, effort `medium`, one worker that picks up each job the moment it's queued, and AAC mono uploads.

- **Live progress while an agent works.** With the `claude_code` provider, Shell streams Claude Code's output and shows what the agent is doing ("Checking Asana", "Searching Gmail", "Reading the Dojo") plus a seconds counter, on the charm, the Desk page and the watch. A long lookup no longer looks like a hang.
- **Leaner Claude Code runs.** Effort comes from `[llm] effort` (default `medium`); slash commands and the per-machine parts of Claude Code's system prompt are skipped. The log line `event=claude_code` now shows `tools=` (how many different lookups) and `turns=`.

## How to check it on the Mac

The service log has one line per stage, with timings and counts only:

```
job=… event=transcribed ms=…
job=… event=llm_usage input=… cache_read=… cache_write=… output=…
job=… event=answered ms=…
```

- **Whisper:** I haven't confirmed that Homebrew's `whisper-cpp` installs `whisper-server`. Check with `ls /opt/homebrew/bin | grep whisper`. If it's missing, build it from the whisper.cpp source. `transcribed ms` should drop clearly after the first clip. If the startup line says "whisper-server isn't answering", check `whisper_server_bin` and the model path.
- **Cache:** the first question to an agent shows `cache_write` in the thousands. The next one within the hour should show a similar `cache_read` and a small `input`. If `cache_read` stays 0, the cache isn't working. Send me the line.
- **Claude time:** `answered ms` is almost all model time. `output` shows how long the answer was.

To compare Whisper models, run the benchmark (`docs/benchmark.md`) once per model.

## Not built yet, on purpose

- Sending to Claude before Ask: you'd pay for questions you then edit or cancel.
- Streaming the answer word by word to the watch: a large change, only worth it if answers still feel slow.
- Warming the cache on a timer: the structured-answer format can't be sent with a warm-up request, so we couldn't be sure the warm-up hits the same cache. Revisit if the logs show misses.

## The speed line on the Desk

Every answer on the Desk page ends with a line like:

    Speed: Transcript in 2.1 s (upload 0.2 s, transcribe 1.6 s) · answer in 7.9 s (Claude 7.4 s) · 4.0 s clip

The totals are what you waited, measured in the browser. The parts in brackets
come from the service's own timestamps (`GET /desk/timing/{job}`). A gap between
a total and its parts is time spent waiting for the next status check; the Desk
checks every 0.3 s for the first 10 seconds, so that gap stays small.
