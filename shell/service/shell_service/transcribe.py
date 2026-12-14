"""Speech-to-text providers.

`WhisperCppTranscriber` adapts the ShellOS kit's transcribe(data): it takes
raw 16 kHz mono s16 PCM, wraps it in a WAV inside an isolated temporary
folder and runs whisper-cli. Unicode output is kept exactly as produced; no
ASCII folding, no substitutions. Vocabulary goes in only as a prompt hint.

`FixtureTranscriber` returns scripted transcripts for known clips, so the
whole loop runs without a model and without anyone's voice.
"""

from __future__ import annotations

import json
import subprocess
import tempfile
import unicodedata
from pathlib import Path
from typing import Protocol

from .audio import DecodedAudio, pcm_to_wav


class TranscriptionFailed(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


class Transcriber(Protocol):
    name: str

    def transcribe(self, audio: DecodedAudio, hints: str | None) -> str: ...


def clean_transcript(text: str) -> str:
    """Trim whitespace and normalise to NFC. Nothing else changes."""
    text = unicodedata.normalize("NFC", text)
    lines = [ln.strip() for ln in text.splitlines()]
    return " ".join(ln for ln in lines if ln).strip()


class FixtureTranscriber:
    name = "fixture"

    def __init__(self, path: Path):
        data = json.loads(path.read_text(encoding="utf-8"))
        self.by_sha256: dict[str, str] = data.get("by_sha256", {})
        self.default: str | None = data.get("default")
        self.calls: list[str | None] = []

    def transcribe(self, audio: DecodedAudio, hints: str | None) -> str:
        self.calls.append(hints)
        text = self.by_sha256.get(audio.source_sha256, self.default)
        if text is None:
            raise TranscriptionFailed("transcriber_failed")
        return clean_transcript(text)


class WhisperCppTranscriber:
    name = "whisper_cpp"

    def __init__(
        self,
        cli: str,
        model: Path,
        language: str = "en",
        threads: int = 4,
        timeout: float = 60.0,
    ):
        self.cli = cli
        self.model = model
        self.language = language
        self.threads = threads
        self.timeout = timeout

    def command(self, wav: Path, out_prefix: Path, hints: str | None) -> list[str]:
        cmd = [
            self.cli,
            "-m",
            str(self.model),
            "-f",
            str(wav),
            "-l",
            self.language,
            "-t",
            str(self.threads),
            "--no-timestamps",
            "-otxt",
            "-of",
            str(out_prefix),
        ]
        if hints:
            cmd += ["--prompt", hints]
        return cmd

    def transcribe(self, audio: DecodedAudio, hints: str | None) -> str:
        if not self.model.exists():
            raise TranscriptionFailed("transcriber_unavailable")
        with tempfile.TemporaryDirectory(prefix="shell-stt-") as tmp:
            tmpdir = Path(tmp)
            wav = tmpdir / "clip.wav"
            wav.write_bytes(pcm_to_wav(audio.pcm))
            out_prefix = tmpdir / "out"
            try:
                proc = subprocess.run(
                    self.command(wav, out_prefix, hints),
                    capture_output=True,
                    timeout=self.timeout,
                    check=False,
                )
            except FileNotFoundError as exc:
                raise TranscriptionFailed("transcriber_unavailable") from exc
            except subprocess.TimeoutExpired as exc:
                raise TranscriptionFailed("transcriber_failed") from exc
            if proc.returncode != 0:
                raise TranscriptionFailed("transcriber_failed")
            txt = out_prefix.with_suffix(".txt")
            if txt.exists():
                raw = txt.read_text(encoding="utf-8", errors="strict")
            else:
                raw = proc.stdout.decode("utf-8", errors="strict")
        return clean_transcript(raw)
