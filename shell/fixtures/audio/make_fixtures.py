"""Regenerate the synthetic fixture clips and fixtures/transcripts.json.

The clips are tones, not speech: nobody's voice is in the repo. The fixture
transcriber maps each clip's SHA-256 to a scripted transcript, so the whole
loop (upload, decode, review, ask) runs end to end without a model.

    python3 shell/fixtures/audio/make_fixtures.py   # needs ffmpeg
"""

import hashlib
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / "transcripts.json"

CLIPS = {
    "donnie-cpl.m4a": (440, 3.5, "Donnie, give me three checks for a jump in MMA cost per lead."),
    "which-first.m4a": (523, 2.0, "Which one first?"),
    "splinter-hooks.m4a": (
        349,
        3.0,
        "Give me three hooks for the Botnia spring launch. No discount.",
    ),
    "raph-unicode.m4a": (
        392,
        4.0,
        "Raph, what’s the risk in moving $125,000 from Queen’s to Smith? Don’t change anything.",
    ),
    "splinter-coaching.m4a": (
        294,
        3.0,
        "How do I raise workload with a teammate who keeps saying yes to everything?",
    ),
    "karai-pacing.m4a": (330, 3.0, "Karai, pacing is fifteen per cent behind, not fifty."),
}
BITEXACT = ["-fflags", "+bitexact", "-flags:a", "+bitexact", "-map_metadata", "-1"]


def ffmpeg(args):
    subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *args], check=True)


def tone(freq, seconds, out, codec=("-c:a", "aac", "-b:a", "48k")):
    # A tone with a slow tremolo: loud enough to pass the silence check.
    src = f"sine=frequency={freq}:sample_rate=44100:duration={seconds}"
    ffmpeg(
        [
            "-f",
            "lavfi",
            "-i",
            src,
            "-af",
            "tremolo=f=4:d=0.6,volume=0.5",
            "-ac",
            "1",
            *codec,
            *BITEXACT,
            str(out),
        ]
    )


def main():
    by_sha = {}
    for name, (freq, secs, text) in CLIPS.items():
        tone(freq, secs, HERE / name)
        by_sha[hashlib.sha256((HERE / name).read_bytes()).hexdigest()] = text
    # PCM WAV fallback path.
    tone(262, 2.0, HERE / "wav-fallback.wav", codec=("-c:a", "pcm_s16le", "-ar", "16000"))
    by_sha[hashlib.sha256((HERE / "wav-fallback.wav").read_bytes()).hexdigest()] = (
        "Leo, what are my top three priorities this week?"
    )
    # Silence, a truncated (damaged) file and an over-long clip.
    ffmpeg(
        [
            "-f",
            "lavfi",
            "-i",
            "anullsrc=r=44100:cl=mono",
            "-t",
            "2",
            "-c:a",
            "aac",
            *BITEXACT,
            str(HERE / "silence.m4a"),
        ]
    )
    data = (HERE / "donnie-cpl.m4a").read_bytes()
    (HERE / "damaged.m4a").write_bytes(data[:400])
    tone(200, 95, HERE / "too-long.m4a", codec=("-c:a", "aac", "-b:a", "16k"))
    OUT.write_text(
        json.dumps({"by_sha256": by_sha, "default": None}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"wrote {len(by_sha)} transcripts to {OUT}")


if __name__ == "__main__":
    main()
