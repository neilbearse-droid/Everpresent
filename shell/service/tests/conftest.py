from __future__ import annotations

import uuid
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from shell_service import auth
from shell_service.config import FIXTURES_DIR, default_settings
from shell_service.llm import MockLLM
from shell_service.service import build
from shell_service.transcribe import FixtureTranscriber

AUDIO = FIXTURES_DIR / "audio"


def clip(name: str) -> bytes:
    return (AUDIO / name).read_bytes()


class Harness:
    def __init__(self, tmp: Path):
        self.settings = default_settings(tmp / "data")
        self.transcriber = FixtureTranscriber(self.settings.transcriber.fixture_transcripts)
        self.llm = MockLLM()
        self.svc = build(self.settings, self.transcriber, self.llm)
        self.client = TestClient(self.svc.app)
        self.token = self.pair("Test Ultra")

    def pair(self, name: str) -> str:
        code = auth.create_pairing_code(self.svc.db, 300)
        r = self.client.post("/v1/pair", json={"code": code, "device_name": name})
        assert r.status_code == 200, r.text
        return r.json()["token"]

    def h(self, token: str | None = None, **extra) -> dict:
        headers = {"Authorization": f"Bearer {token or self.token}"}
        headers.update(extra)
        return headers

    def upload(
        self,
        name: str,
        agent: str = "splinter",
        thread: str | None = None,
        job_id: str | None = None,
        token: str | None = None,
        ctype: str = "audio/mp4",
        body: bytes | None = None,
    ):
        job_id = job_id or str(uuid.uuid4())
        headers = self.h(token, **{"Content-Type": ctype, "X-Shell-Agent": agent})
        if thread:
            headers["X-Shell-Thread"] = thread
        r = self.client.put(
            f"/v1/jobs/{job_id}/audio",
            content=body if body is not None else clip(name),
            headers=headers,
        )
        return job_id, r

    def drain(self) -> None:
        while self.svc.jobs.process_next():
            pass

    def job(self, job_id: str, token: str | None = None) -> dict:
        r = self.client.get(f"/v1/jobs/{job_id}", headers=self.h(token))
        assert r.status_code == 200, r.text
        return r.json()

    def ask(
        self,
        job_id: str,
        text: str | None = None,
        agent: str | None = None,
        key: str | None = None,
        revision: int | None = None,
        confirmed: bool = False,
    ):
        j = self.job(job_id)
        body = {
            "text": text if text is not None else j["transcript"],
            "selected_agent": agent or j["selected_agent"],
            "transcript_revision": revision if revision is not None else j["transcript_revision"],
            "addressee_confirmed": confirmed,
        }
        return self.client.post(
            f"/v1/jobs/{job_id}/ask",
            json=body,
            headers=self.h(**{"Idempotency-Key": key or str(uuid.uuid4())}),
        )

    def to_review(self, name: str, agent: str = "splinter", thread: str | None = None) -> str:
        job_id, r = self.upload(name, agent=agent, thread=thread)
        assert r.status_code == 202, r.text
        self.drain()
        assert self.job(job_id)["state"] == "review"
        return job_id


@pytest.fixture
def hx(tmp_path: Path) -> Harness:
    return Harness(tmp_path)
