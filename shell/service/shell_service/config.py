"""Service configuration.

Configuration lives in a TOML file outside version control (see
config.example.toml). Every provider defaults to a fixture/mock so nothing
paid or private runs until Neil turns it on explicitly.
"""

from __future__ import annotations

import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

MiB = 1024 * 1024

# Hard contract limits (brief: "Cap uploads at 8 MiB and 90 decoded seconds").
MAX_UPLOAD_BYTES = 8 * MiB
MAX_DECODED_SECONDS = 90
DECODE_SAMPLE_RATE = 16_000
MAX_DECODED_BYTES = MAX_DECODED_SECONDS * DECODE_SAMPLE_RATE * 2  # s16 mono

REPO_SHELL_DIR = Path(__file__).resolve().parents[2]
FIXTURES_DIR = REPO_SHELL_DIR / "fixtures"


@dataclass
class WorkspaceConfig:
    id: str
    display_name: str
    dojo_dir: Path
    vocabulary_file: Path | None = None
    # Synthetic workspaces carry a persistent Demo label on every agent.
    demo: bool = False


@dataclass
class TranscriberConfig:
    provider: str = "fixture"  # fixture | whisper_cpp | whisper_server
    whisper_cli: str = "whisper-cli"
    # whisper_server: keeps the model loaded. The service starts whisper_server_bin
    # itself when set; otherwise it expects a server already running at the URL.
    whisper_server_url: str = "http://127.0.0.1:8178"
    whisper_server_bin: str | None = None
    whisper_model: Path | None = None
    language: str = "en"
    threads: int = 4
    timeout_seconds: float = 60.0
    fixture_transcripts: Path = FIXTURES_DIR / "transcripts.json"
    use_hints: bool = True


@dataclass
class LLMConfig:
    provider: str = "mock"  # mock | anthropic | claude_code
    model: str = "claude-opus-5-5"
    effort: str = "medium"
    max_tokens: int = 4000
    timeout_seconds: float = 90.0
    # Server-side refusal fallback (see docs/claude-api.md). On by default.
    fallbacks: bool = True
    # Most model calls in any rolling 24 hours. Caps the bill if a device
    # token ever leaks. 0 turns the cap off.
    daily_call_limit: int = 100
    # How long Claude keeps each agent's files cached: "1h" or "5m".
    cache_ttl: str = "1h"
    # claude_code only: path to the claude CLI (found on PATH if empty), and
    # how long one answer with lookups may take.
    claude_bin: str = ""
    claude_timeout_seconds: float = 240.0


@dataclass
class TLSConfig:
    certfile: Path | None = None
    keyfile: Path | None = None


@dataclass
class Settings:
    data_dir: Path
    host: str = "127.0.0.1"
    port: int = 8443
    hostname: str = "localhost"
    # The address the watch uses, when it differs from host:port, for example
    # the Tailscale Funnel URL (see docs/network.md). Shown by `pair`.
    public_url: str | None = None
    tls: TLSConfig = field(default_factory=TLSConfig)
    workspaces: dict[str, WorkspaceConfig] = field(default_factory=dict)
    default_workspace: str = "synthetic"
    transcriber: TranscriberConfig = field(default_factory=TranscriberConfig)
    llm: LLMConfig = field(default_factory=LLMConfig)
    retention_hours: int = 24
    unsubmitted_audio_hours: int = 24
    cleanup_interval_seconds: int = 600
    pairing_code_ttl_seconds: int = 300
    pairing_max_attempts: int = 5
    history_exchanges: int = 4
    ffmpeg: str = "ffmpeg"
    # RMS below this (on a 0..32767 scale) counts as silence.
    silence_rms_threshold: float = 120.0

    @property
    def db_path(self) -> Path:
        return self.data_dir / "shell.sqlite3"

    @property
    def audio_dir(self) -> Path:
        return self.data_dir / "audio"

    def ensure_dirs(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.audio_dir.mkdir(parents=True, exist_ok=True, mode=0o700)


def synthetic_workspace() -> WorkspaceConfig:
    return WorkspaceConfig(
        id="synthetic",
        display_name="Synthetic demo",
        dojo_dir=FIXTURES_DIR / "dojo",
        vocabulary_file=FIXTURES_DIR / "vocabulary" / "synthetic.txt",
        demo=True,
    )


def default_settings(data_dir: Path) -> Settings:
    return Settings(data_dir=data_dir, workspaces={"synthetic": synthetic_workspace()})


def _path(value: str | None, base: Path) -> Path | None:
    if not value:
        return None
    p = Path(os.path.expanduser(value))
    return p if p.is_absolute() else (base / p).resolve()


def load_settings(path: Path) -> Settings:
    """Load a TOML config. Relative paths resolve against the file's folder."""
    raw = tomllib.loads(path.read_text(encoding="utf-8"))
    base = path.parent
    svc = raw.get("service", {})
    data_dir = _path(svc.get("data_dir"), base) or (base / "var")
    s = default_settings(data_dir)
    s.host = svc.get("host", s.host)
    s.port = int(svc.get("port", s.port))
    s.hostname = svc.get("hostname", s.hostname)
    s.public_url = svc.get("public_url") or None
    s.retention_hours = int(svc.get("retention_hours", s.retention_hours))
    s.ffmpeg = svc.get("ffmpeg", s.ffmpeg)
    tls = raw.get("tls", {})
    s.tls = TLSConfig(
        certfile=_path(tls.get("certfile"), base), keyfile=_path(tls.get("keyfile"), base)
    )

    ws_raw = raw.get("workspaces", {})
    if ws_raw:
        s.workspaces = {}
        for wid, w in ws_raw.items():
            dojo = _path(w.get("dojo_dir"), base)
            if dojo is None:
                raise ValueError(f"workspace {wid} needs dojo_dir")
            s.workspaces[wid] = WorkspaceConfig(
                id=wid,
                display_name=w.get("display_name", wid),
                dojo_dir=dojo,
                vocabulary_file=_path(w.get("vocabulary_file"), base),
                demo=bool(w.get("demo", False)),
            )
    s.default_workspace = svc.get("default_workspace", next(iter(s.workspaces)))

    t = raw.get("transcriber", {})
    s.transcriber.provider = t.get("provider", s.transcriber.provider)
    s.transcriber.whisper_cli = t.get("whisper_cli", s.transcriber.whisper_cli)
    s.transcriber.whisper_model = _path(t.get("whisper_model"), base)
    s.transcriber.threads = int(t.get("threads", s.transcriber.threads))
    s.transcriber.whisper_server_url = t.get("whisper_server_url", s.transcriber.whisper_server_url)
    s.transcriber.whisper_server_bin = t.get("whisper_server_bin") or None
    s.transcriber.use_hints = bool(t.get("use_hints", True))
    if t.get("fixture_transcripts"):
        s.transcriber.fixture_transcripts = _path(t["fixture_transcripts"], base)  # type: ignore[assignment]

    llm = raw.get("llm", {})
    s.llm.provider = llm.get("provider", s.llm.provider)
    s.llm.model = llm.get("model", s.llm.model)
    s.llm.effort = llm.get("effort", s.llm.effort)
    s.llm.max_tokens = int(llm.get("max_tokens", s.llm.max_tokens))
    s.llm.fallbacks = bool(llm.get("fallbacks", s.llm.fallbacks))
    s.llm.daily_call_limit = int(llm.get("daily_call_limit", s.llm.daily_call_limit))
    s.llm.cache_ttl = llm.get("cache_ttl", s.llm.cache_ttl)
    s.llm.claude_bin = llm.get("claude_bin", s.llm.claude_bin)
    s.llm.claude_timeout_seconds = float(
        llm.get("claude_timeout_seconds", s.llm.claude_timeout_seconds)
    )
    if s.llm.cache_ttl not in {"1h", "5m"}:
        raise ValueError('llm.cache_ttl must be "1h" or "5m"')
    return s
