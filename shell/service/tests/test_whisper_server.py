"""whisper-server adapter against a fake server: no model, no voice."""

from __future__ import annotations

import json
import socket
import stat
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import pytest

from shell_service.audio import DecodedAudio
from shell_service.transcribe import TranscriptionFailed, WhisperServerTranscriber

AUDIO = DecodedAudio(
    pcm=b"\x01\x00" * 16_000, source_sha256="x", duration_seconds=1.0, rms=1.0, peak=1
)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Fake:
    def __init__(self, reply: dict | None = None, status: int = 200):
        self.reply = reply if reply is not None else {"text": " Donnie’s CPL is up 12%. \n"}
        self.status = status
        self.bodies: list[bytes] = []
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                self.send_response(200 if self.path == "/health" else 404)
                self.end_headers()
                self.wfile.write(b'{"status":"ok"}')

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                fake.bodies.append(body)
                self.send_response(fake.status)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(fake.reply).encode())

        self.port = free_port()
        self.server = HTTPServer(("127.0.0.1", self.port), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class FallbackStub:
    name = "whisper_cpp"

    def __init__(self):
        self.calls = 0

    def transcribe(self, audio, hints):
        self.calls += 1
        return "from whisper-cli"


@pytest.fixture
def fake():
    f = Fake()
    yield f
    f.close()


def test_transcribes_through_the_loaded_model(fake):
    t = WhisperServerTranscriber(fake.url)
    assert (
        t.transcribe(AUDIO, "Donatello, CPL, MMA") == "Donnie’s CPL is up 12%."
    )  # curly quote kept
    body = fake.bodies[-1]
    assert b'name="file"; filename="clip.wav"' in body and b"RIFF" in body
    assert b"Donatello, CPL, MMA" in body  # vocabulary goes in as a prompt hint only
    assert b'name="no_timestamps"' in body and b'name="response_format"' in body


def test_server_down_falls_back_to_whisper_cli():
    stub = FallbackStub()
    t = WhisperServerTranscriber(f"http://127.0.0.1:{free_port()}", fallback=stub)
    assert t.transcribe(AUDIO, None) == "from whisper-cli"
    assert stub.calls == 1 and t.used_fallback == 1

    no_fallback = WhisperServerTranscriber(f"http://127.0.0.1:{free_port()}")
    with pytest.raises(TranscriptionFailed) as e:
        no_fallback.transcribe(AUDIO, None)
    assert e.value.code == "transcriber_unavailable"


@pytest.mark.parametrize(
    ("reply", "status"), [({"error": "failed to process audio"}, 500), ({"nope": 1}, 200)]
)
def test_bad_server_replies_fail_cleanly(reply, status):
    f = Fake(reply, status)
    try:
        with pytest.raises(TranscriptionFailed) as e:
            WhisperServerTranscriber(f.url).transcribe(AUDIO, None)
        assert e.value.code == "transcriber_failed"
    finally:
        f.close()


def test_serve_starts_and_stops_the_server(tmp_path: Path):
    # A stand-in for whisper-server: answers /health and /inference on --port.
    script = tmp_path / "whisper-server"
    script.write_text(
        f"#!{sys.executable}\n"
        "import sys, json\n"
        "from http.server import BaseHTTPRequestHandler, HTTPServer\n"
        "args = sys.argv[1:]\n"
        "assert args[args.index('--host') + 1] == '127.0.0.1'\n"
        "port = int(args[args.index('--port') + 1])\n"
        "class H(BaseHTTPRequestHandler):\n"
        "    def log_message(self, *a): pass\n"
        "    def do_GET(self):\n"
        "        self.send_response(200); self.end_headers()\n"
        "    def do_POST(self):\n"
        "        self.rfile.read(int(self.headers['Content-Length']))\n"
        "        self.send_response(200); self.end_headers()\n"
        "        self.wfile.write(json.dumps({'text': 'warm'}).encode())\n"
        "HTTPServer(('127.0.0.1', port), H).serve_forever()\n",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    model = tmp_path / "ggml-test.bin"
    model.write_bytes(b"model")
    t = WhisperServerTranscriber(
        f"http://127.0.0.1:{free_port()}", server_bin=str(script), model=model, threads=2
    )
    cmd = t.server_command()
    assert cmd[cmd.index("-m") + 1] == str(model) and "-nt" in cmd
    try:
        assert t.start(wait_seconds=10)
        assert t.transcribe(AUDIO, None) == "warm"
    finally:
        t.stop()
    assert not t.healthy()


def test_config_builds_server_with_cli_fallback(tmp_path: Path):
    from shell_service.config import load_settings
    from shell_service.service import make_transcriber
    from shell_service.transcribe import WhisperCppTranscriber

    cfg = tmp_path / "config.toml"
    cfg.write_text(
        '[service]\ndata_dir = "var"\n'
        '[transcriber]\nprovider = "whisper_server"\n'
        'whisper_model = "models/ggml-large-v3-turbo.bin"\n'
        'whisper_server_bin = "/opt/homebrew/bin/whisper-server"\n',
        encoding="utf-8",
    )
    t = make_transcriber(load_settings(cfg))
    assert isinstance(t, WhisperServerTranscriber)
    assert t.url == "http://127.0.0.1:8178"  # this Mac only
    assert t.server_bin == "/opt/homebrew/bin/whisper-server"
    assert isinstance(t.fallback, WhisperCppTranscriber)
    assert t.model == tmp_path / "models" / "ggml-large-v3-turbo.bin"
