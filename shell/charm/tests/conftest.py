from __future__ import annotations

import json
import math
import socket
import struct
import sys
import threading
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve()
sys.path.insert(0, str(HERE.parents[1]))  # shell_charm
sys.path.insert(0, str(HERE.parents[2] / "service"))  # shell_service, for the live service

from shell_charm import protocol  # noqa: E402

SPOKEN = "Donnie, give me three checks for a jump in MMA cost per lead."


def tone_stereo(seconds: float = 1.0, mic_on_right: bool = False) -> bytes:
    """A tone on one slot and silence on the other, like the codec's mic."""
    out = bytearray()
    for i in range(int(16_000 * seconds)):
        v = int(4000 * math.sin(2 * math.pi * 440 * i / 16_000))
        out += struct.pack("<hh", 0, v) if mic_on_right else struct.pack("<hh", v, 0)
    return bytes(out)


def audio_frames(stereo: bytes) -> list[protocol.Frame]:
    step = 2048
    return [
        protocol.Frame(protocol.AUDIO, stereo[i : i + step]) for i in range(0, len(stereo), step)
    ]


def msg(*fields: str) -> protocol.Frame:
    return protocol.Parser().feed(protocol.message(*fields))[0]


class LiveService:
    """The real Shell service on 127.0.0.1 with a fixture transcriber and the mock model."""

    def __init__(self, tmp: Path, transcript: str | None = SPOKEN):
        import uvicorn

        from shell_service import auth
        from shell_service.config import default_settings
        from shell_service.llm import MockLLM
        from shell_service.service import build
        from shell_service.transcribe import FixtureTranscriber

        tmp.mkdir(parents=True, exist_ok=True)
        fixtures = tmp / "transcripts.json"
        fixtures.write_text(json.dumps({"by_sha256": {}, "default": transcript}), encoding="utf-8")
        self.settings = default_settings(tmp / "data")
        self.llm = MockLLM()
        self.svc = build(self.settings, FixtureTranscriber(fixtures), self.llm)
        self.svc.worker.start()
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        config = uvicorn.Config(self.svc.app, host="127.0.0.1", port=self.port, log_level="error")
        self.server = uvicorn.Server(config)
        self.thread = threading.Thread(target=self.server.run, daemon=True)
        self.thread.start()
        deadline = time.monotonic() + 10
        while not self.server.started and time.monotonic() < deadline:
            time.sleep(0.02)
        self.code = auth.create_pairing_code(self.svc.db, 300)

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def close(self) -> None:
        self.server.should_exit = True
        self.thread.join(timeout=5)
        self.svc.worker.stop()


@pytest.fixture
def live(tmp_path: Path):
    s = LiveService(tmp_path)
    yield s
    s.close()


@pytest.fixture(autouse=True)
def no_real_art(tmp_path: Path, monkeypatch):
    """Tests never read ~/ShellService/art."""
    folder = tmp_path / "art"
    folder.mkdir()
    monkeypatch.setenv("SHELL_CHARM_ART", str(folder))
    return folder
