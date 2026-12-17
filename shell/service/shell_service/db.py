"""SQLite storage. Every state transition runs inside one BEGIN IMMEDIATE
transaction, so a crash leaves either the old state or the new one."""

from __future__ import annotations

import sqlite3
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    token_hash TEXT NOT NULL UNIQUE,
    created_at TEXT NOT NULL,
    last_seen_at TEXT,
    revoked_at TEXT
);
CREATE TABLE IF NOT EXISTS pairing_codes (
    code_hash TEXT PRIMARY KEY,
    created_at TEXT NOT NULL,
    expires_at TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    used_at TEXT
);
CREATE TABLE IF NOT EXISTS pairing_failures (
    at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS threads (
    id TEXT PRIMARY KEY,
    device_id TEXT NOT NULL,
    workspace_id TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS jobs (
    id TEXT PRIMARY KEY,
    device_id TEXT NOT NULL,
    workspace_id TEXT NOT NULL,
    thread_id TEXT NOT NULL,
    selected_agent TEXT NOT NULL,
    assigned_agent TEXT,
    addressee TEXT,
    state TEXT NOT NULL,
    audio_path TEXT,
    audio_sha256 TEXT NOT NULL,
    audio_bytes INTEGER NOT NULL,
    content_type TEXT NOT NULL,
    incomplete INTEGER NOT NULL DEFAULT 0,
    duration_seconds REAL,
    transcript TEXT,
    transcript_revision INTEGER NOT NULL DEFAULT 0,
    confirmed_text TEXT,
    ask_key TEXT,
    ask_fingerprint TEXT,
    retry_key TEXT,
    summary TEXT,
    details TEXT,
    data_gaps TEXT,
    snapshot_date TEXT,
    action_status TEXT,
    provider TEXT,
    profile_revision TEXT,
    error_code TEXT,
    error_stage TEXT,
    retryable INTEGER NOT NULL DEFAULT 0,
    processing_started INTEGER NOT NULL DEFAULT 0,
    received_at TEXT NOT NULL,
    transcribed_at TEXT,
    asked_at TEXT,
    answered_at TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS jobs_device_created ON jobs(device_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS jobs_state ON jobs(state);
CREATE TABLE IF NOT EXISTS exchanges (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    thread_id TEXT NOT NULL,
    job_id TEXT NOT NULL,
    agent_id TEXT NOT NULL,
    user_text TEXT NOT NULL,
    assistant_text TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS exchanges_thread ON exchanges(thread_id, id);
-- What was actually sent to a provider: agent, files and revision, never text.
CREATE TABLE IF NOT EXISTS call_manifest (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id TEXT NOT NULL,
    agent_id TEXT NOT NULL,
    provider TEXT NOT NULL,
    model TEXT,
    files TEXT NOT NULL,
    profile_revision TEXT NOT NULL,
    history_exchanges INTEGER NOT NULL,
    tools_enabled INTEGER NOT NULL DEFAULT 0,
    started_at TEXT NOT NULL,
    finished_at TEXT,
    outcome TEXT
);
"""


def now() -> datetime:
    return datetime.now(UTC)


def iso(dt: datetime) -> str:
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def parse_iso(s: str) -> datetime:
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=UTC)


class Database:
    def __init__(self, path: Path):
        self.path = path
        with self.connect() as conn:
            conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript(SCHEMA)
            # Columns added after the first release; SQLite has no ADD COLUMN IF NOT EXISTS.
            cols = {r["name"] for r in conn.execute("PRAGMA table_info(jobs)")}
            if "progress" not in cols:
                conn.execute("ALTER TABLE jobs ADD COLUMN progress TEXT")

    def connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.path, timeout=30, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys=ON")
        conn.execute("PRAGMA synchronous=FULL")
        return conn

    @contextmanager
    def tx(self) -> Iterator[sqlite3.Connection]:
        conn = self.connect()
        try:
            conn.execute("BEGIN IMMEDIATE")
            try:
                yield conn
            except BaseException:
                conn.execute("ROLLBACK")
                raise
            conn.execute("COMMIT")
        finally:
            conn.close()

    def one(self, sql: str, params: tuple = ()) -> sqlite3.Row | None:
        conn = self.connect()
        try:
            return conn.execute(sql, params).fetchone()
        finally:
            conn.close()

    def all(self, sql: str, params: tuple = ()) -> list[sqlite3.Row]:
        conn = self.connect()
        try:
            return conn.execute(sql, params).fetchall()
        finally:
            conn.close()
