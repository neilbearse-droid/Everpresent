"""Decode once, on the Mac, to 16 kHz mono signed 16-bit PCM.

The watch uploads AAC in M4A (or PCM WAV as a fallback). ffmpeg decodes it a
single time; everything downstream sees raw PCM plus its measurements. A
compressed file or a WAV header is never handed on as PCM.
"""

from __future__ import annotations

import array
import io
import math
import subprocess
import tempfile
import wave
from dataclasses import dataclass
from pathlib import Path

from .config import DECODE_SAMPLE_RATE, MAX_DECODED_BYTES

ALLOWED_CONTENT_TYPES = {
    "audio/mp4": "m4a",
    "audio/m4a": "m4a",
    "audio/x-m4a": "m4a",
    "audio/aac": "aac",
    "audio/wav": "wav",
    "audio/x-wav": "wav",
    "audio/wave": "wav",
}


class AudioRejected(Exception):
    """A clip that can't be transcribed. `code` is a job error code."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


@dataclass(frozen=True)
class DecodedAudio:
    pcm: bytes  # raw s16le mono at DECODE_SAMPLE_RATE, no header
    source_sha256: str
    duration_seconds: float
    rms: float
    peak: int


def sniff_container(data: bytes) -> str | None:
    """Cheap magic-number check so a mislabelled body is caught before ffmpeg."""
    if len(data) >= 12 and data[0:4] == b"RIFF" and data[8:12] == b"WAVE":
        return "wav"
    if len(data) >= 8 and data[4:8] == b"ftyp":
        return "m4a"
    if len(data) >= 2 and data[0] == 0xFF and (data[1] & 0xF6) == 0xF0:
        return "aac"  # ADTS
    return None


def check_container(content_type: str, data: bytes) -> None:
    expected = ALLOWED_CONTENT_TYPES.get(content_type)
    if expected is None:
        raise AudioRejected("unsupported_audio")
    actual = sniff_container(data)
    if actual is None:
        raise AudioRejected("damaged_audio")
    if actual != expected:
        raise AudioRejected("unsupported_audio")


def measure(pcm: bytes) -> tuple[float, int]:
    samples = array.array("h")
    samples.frombytes(pcm[: len(pcm) - (len(pcm) % 2)])
    if not samples:
        return 0.0, 0
    total = 0
    peak = 0
    for s in samples:
        total += s * s
        a = -s if s < 0 else s
        if a > peak:
            peak = a
    return math.sqrt(total / len(samples)), peak


def decode(
    data: bytes,
    source_sha256: str,
    ffmpeg: str = "ffmpeg",
    silence_rms_threshold: float = 120.0,
    timeout: float = 30.0,
) -> DecodedAudio:
    """Decode with ffmpeg to raw PCM, enforcing size, duration and silence."""
    # MP4 keeps its index (moov) at the end, so ffmpeg needs a seekable file,
    # not a pipe. Each decode gets its own private temporary folder.
    tmpdir = tempfile.TemporaryDirectory(prefix="shell-decode-")
    src = Path(tmpdir.name) / "input"
    src.write_bytes(data)
    cmd = [
        ffmpeg,
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(src),
        "-vn",
        "-ac",
        "1",
        "-ar",
        str(DECODE_SAMPLE_RATE),
        "-f",
        "s16le",
        "-acodec",
        "pcm_s16le",
        "pipe:1",
    ]
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=timeout, check=False)
    except FileNotFoundError as exc:
        raise AudioRejected("transcriber_unavailable") from exc
    except subprocess.TimeoutExpired as exc:
        raise AudioRejected("damaged_audio") from exc
    finally:
        tmpdir.cleanup()
    if proc.returncode != 0 or not proc.stdout:
        raise AudioRejected("damaged_audio")
    pcm = proc.stdout
    if len(pcm) > MAX_DECODED_BYTES + DECODE_SAMPLE_RATE * 2 // 10:  # 0.1 s slack for codec padding
        raise AudioRejected("too_long")
    pcm = pcm[:MAX_DECODED_BYTES]
    duration = len(pcm) / (DECODE_SAMPLE_RATE * 2)
    if duration < 0.3:
        raise AudioRejected("silence")
    rms, peak = measure(pcm)
    if rms < silence_rms_threshold:
        raise AudioRejected("silence")
    return DecodedAudio(
        pcm=pcm, source_sha256=source_sha256, duration_seconds=duration, rms=rms, peak=peak
    )


def pcm_to_wav(pcm: bytes) -> bytes:
    """Wrap raw PCM in a WAV header for tools that need a file."""
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(DECODE_SAMPLE_RATE)
        w.writeframes(pcm)
    return buf.getvalue()
