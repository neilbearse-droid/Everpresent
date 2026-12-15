# Transcription benchmark

Review stays mandatory whatever the score. The benchmark measures how often Review catches something, so it can be made rarer. It doesn't replace Review.

## Recording the set (Neil, opt-in)

1. Record 30 clips on the Ultra with Shell: 10 in a quiet office, 10 walking outdoors and 10 with ordinary kitchen noise. To export them, temporarily keep the clips from the service `data_dir` before transcription, or capture them with the same settings in Voice Memos. Note which was used.
2. Keep them in a private folder outside git, such as `~/ShellService/bench/{quiet,walking,kitchen}/`.
3. Copy `fixtures/benchmark/manifest.example.json` next to them. Add every clip and hand-label each `reference` and its `entities`. The five required cases are already in the template.

## Running

```bash
cd shell/service
.venv/bin/python -m shell_service --config ~/ShellService/config.toml bench \
  --manifest ~/ShellService/bench/manifest.json --out ~/ShellService/bench/out
```

Each clip runs with and without vocabulary hints. The report (`report.md`, `results.json`) gives, overall and per setting:

- **WER:** word-level edit distance over reference words, after light normalisation ("per cent" = "percent", curly = straight apostrophes).
- **Exact entities:** each labelled entity must appear with the same characters and punctuation (case-insensitive, whole word). `MMA` inside `MMAI` doesn't count.
- **Critical mistakes:** clips where any number, percentage, amount, negation, day or month in the reference is missing or added.
- **Median and P95 seconds** from decode to transcript.

Targets: at least 95% exact entities, and zero critical mistakes on the acceptance set. Report misses as they are. The harness has been proven end to end on the synthetic tone clips with the fixture transcriber (`manifest.fixture.json`). That proves the harness only, not whisper.

## Latency targets (to measure, not promise)

- Ten-second clip, local Wi-Fi: median Stop to Review under 5 s.
- Ask to first readable result under 15 s.

The service logs `event=transcribed ms=…`, `event=llm_usage …` and `event=answered ms=…` per job. Watch-side timing needs the Ultra. The speed changes and how to check them are in `docs/speed.md`. With `provider = "whisper_server"`, the benchmark loads the model before timing anything.
