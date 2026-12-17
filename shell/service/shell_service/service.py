"""Wire settings to concrete providers. Mocks unless configured otherwise."""

from __future__ import annotations

import logging
from dataclasses import dataclass

from fastapi import FastAPI

from .app import create_app
from .config import Settings
from .db import Database
from .jobs import JobService, Worker
from .llm import LLM, AnthropicLLM, ClaudeCodeLLM, MockLLM
from .transcribe import (
    FixtureTranscriber,
    Transcriber,
    WhisperCppTranscriber,
    WhisperServerTranscriber,
)


@dataclass
class Service:
    settings: Settings
    db: Database
    jobs: JobService
    app: FastAPI
    worker: Worker


def make_transcriber(settings: Settings) -> Transcriber:
    t = settings.transcriber
    if t.provider == "whisper_cpp":
        if t.whisper_model is None:
            raise ValueError("transcriber.whisper_model is required for whisper_cpp")
        return WhisperCppTranscriber(
            t.whisper_cli, t.whisper_model, t.language, t.threads, t.timeout_seconds
        )
    if t.provider == "whisper_server":
        # whisper-cli stays as the fallback when the server is down.
        fallback = (
            WhisperCppTranscriber(
                t.whisper_cli, t.whisper_model, t.language, t.threads, t.timeout_seconds
            )
            if t.whisper_model is not None
            else None
        )
        return WhisperServerTranscriber(
            t.whisper_server_url,
            t.language,
            t.timeout_seconds,
            fallback=fallback,
            server_bin=t.whisper_server_bin,
            model=t.whisper_model,
            threads=t.threads,
        )
    if t.provider == "fixture":
        return FixtureTranscriber(t.fixture_transcripts)
    raise ValueError(f"unknown transcriber {t.provider}")


def make_llm(settings: Settings) -> LLM:
    c = settings.llm
    if c.provider == "anthropic":
        return AnthropicLLM(
            c.model, c.effort, c.max_tokens, c.timeout_seconds, c.fallbacks, cache_ttl=c.cache_ttl
        )
    if c.provider == "claude_code":
        ws = settings.workspaces.get(settings.default_workspace)
        return ClaudeCodeLLM(
            c.model,
            c.claude_timeout_seconds,
            c.claude_bin or None,
            cwd=ws.dojo_dir if ws else None,
            effort=c.effort,
        )
    if c.provider == "mock":
        return MockLLM()
    raise ValueError(f"unknown llm provider {c.provider}")


def build(
    settings: Settings,
    transcriber: Transcriber | None = None,
    llm: LLM | None = None,
) -> Service:
    settings.ensure_dirs()
    db = Database(settings.db_path)
    jobs = JobService(
        settings, db, transcriber or make_transcriber(settings), llm or make_llm(settings)
    )
    app = create_app(settings, db, jobs)
    worker = Worker(jobs, settings.cleanup_interval_seconds)
    return Service(settings, db, jobs, app, worker)


def configure_logging() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    # Request lines contain only methods, paths and opaque IDs; bodies are never logged.
