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


class WhisperServerTranscriber:
    """whisper.cpp's `whisper-server`, which keeps the model loaded between
    clips, so each clip skips the model load that `whisper-cli` pays.

    The server listens on this Mac only. When `server_bin` is set, the service
    starts it and stops it. If the server can't be reached, the clip goes to
    `fallback` (normally whisper-cli) instead, so a crashed server costs speed,
    never a transcript.
    """

    name = "whisper_server"

    def __init__(
        self,
        url: str,
        language: str = "en",
        timeout: float = 60.0,
        fallback: Transcriber | None = None,
        server_bin: str | None = None,
        model: Path | None = None,
        threads: int = 4,
        client: object | None = None,
    ):
        self.url = url.rstrip("/")
        self.language = language
        self.timeout = timeout
        self.fallback = fallback
        self.server_bin = server_bin
        self.model = model
        self.threads = threads
        self._client = client
        self._proc: subprocess.Popen | None = None
        self.used_fallback = 0

    @property
    def client(self):
        if self._client is None:
            import httpx

            self._client = httpx.Client(timeout=self.timeout)
        return self._client

    # --- lifecycle (called by `serve`) -----------------------------------
    def server_command(self) -> list[str]:
        from urllib.parse import urlsplit

        parts = urlsplit(self.url)
        return [
            str(self.server_bin),
            "-m",
            str(self.model),
            "--host",
            parts.hostname or "127.0.0.1",
            "--port",
            str(parts.port or 8178),
            "-t",
            str(self.threads),
            "-l",
            self.language,
            "-nt",
        ]

    def healthy(self) -> bool:
        try:
            return self.client.get(self.url + "/health", timeout=2.0).status_code == 200
        except Exception:
            return False

    def start(self, wait_seconds: float = 60.0) -> bool:
        """Start whisper-server if it isn't already answering, then wait for
        the model to load and run one warm-up clip. Returns True when ready."""
        import time

        if not self.healthy() and self.server_bin and self.model:
            self._proc = subprocess.Popen(
                self.server_command(),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,  # it can echo transcripts: keep them out of logs
                stderr=subprocess.DEVNULL,
            )
        deadline = time.monotonic() + wait_seconds
        while time.monotonic() < deadline:
            if self.healthy():
                self._warm_up()
                return True
            if self._proc is not None and self._proc.poll() is not None:
                return False
            time.sleep(0.25)
        return False

    def stop(self) -> None:
        if self._proc is not None and self._proc.poll() is None:
            self._proc.terminate()
            try:
                self._proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self._proc.kill()
        self._proc = None

    def _warm_up(self) -> None:
        # The first inference after loading is slower (GPU setup). Spend it on
        # one second of silence instead of Neil's first clip.
        try:
            self._post(pcm_to_wav(b"\x00\x00" * 16_000), None)
        except Exception:
            pass

    # --- transcription ---------------------------------------------------
    def _post(self, wav: bytes, hints: str | None):
        data = {
            "response_format": "json",
            "language": self.language,
            "no_timestamps": "true",
            "temperature": "0.0",
        }
        if hints:
            data["prompt"] = hints
        return self.client.post(
            self.url + "/inference",
            files={"file": ("clip.wav", wav, "audio/wav")},
            data=data,
        )

    def transcribe(self, audio: DecodedAudio, hints: str | None) -> str:
        import httpx

        try:
            resp = self._post(pcm_to_wav(audio.pcm), hints)
        except httpx.TimeoutException as exc:
            raise TranscriptionFailed("transcriber_failed") from exc
        except httpx.TransportError as exc:
            if self.fallback is None:
                raise TranscriptionFailed("transcriber_unavailable") from exc
            self.used_fallback += 1
            return self.fallback.transcribe(audio, hints)
        if resp.status_code != 200:
            raise TranscriptionFailed("transcriber_failed")
        try:
            text = resp.json()["text"]
        except (ValueError, KeyError, TypeError) as exc:
            raise TranscriptionFailed("transcriber_failed") from exc
        if not isinstance(text, str):
            raise TranscriptionFailed("transcriber_failed")
        return clean_transcript(text)
