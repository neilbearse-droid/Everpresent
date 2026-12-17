"""Contract edge cases: credentials, idempotency, conflicts, limits, deletion,
interruption, malformed replies, expiry and no live writes."""

from __future__ import annotations

import json
import sqlite3
import uuid
from datetime import timedelta
from pathlib import Path

from conftest import Harness, clip

from shell_service import auth
from shell_service.config import MAX_UPLOAD_BYTES, default_settings
from shell_service.db import iso, now
from shell_service.llm import AnthropicLLM, ProviderError
from shell_service.service import build

# --- credentials ---------------------------------------------------------------


def test_requests_need_a_valid_device_token(hx: Harness):
    for headers in ({}, {"Authorization": "Bearer nope"}, {"Authorization": "Basic abc"}):
        r = hx.client.get("/v1/jobs", headers=headers)
        assert r.status_code == 401
        assert r.json()["error"]["code"] == "unauthorized"


def test_revoked_device_is_locked_out(hx: Harness):
    dev = auth.list_devices(hx.svc.db)[0]
    assert auth.revoke_device(hx.svc.db, dev["id"])
    assert hx.client.get("/v1/jobs", headers=hx.h()).status_code == 401


def test_pairing_code_is_single_use(hx: Harness):
    code = auth.create_pairing_code(hx.svc.db, 300)
    assert hx.client.post("/v1/pair", json={"code": code}).status_code == 200
    r = hx.client.post("/v1/pair", json={"code": code})
    assert r.status_code == 401


def test_pairing_code_burns_after_attempt_limit(hx: Harness):
    code = auth.create_pairing_code(hx.svc.db, 300)
    for _ in range(hx.settings.pairing_max_attempts):
        assert hx.client.post("/v1/pair", json={"code": "WRONGCOD"}).status_code == 401
    assert hx.client.post("/v1/pair", json={"code": code}).status_code == 401


def test_pairing_code_expires(hx: Harness):
    code = auth.create_pairing_code(hx.svc.db, 300)
    with hx.svc.db.tx() as conn:
        conn.execute(
            "UPDATE pairing_codes SET expires_at = ?", (iso(now() - timedelta(seconds=1)),)
        )
    assert hx.client.post("/v1/pair", json={"code": code}).status_code == 401


def test_pairing_accepts_dashes_and_lowercase(hx: Harness):
    code = auth.create_pairing_code(hx.svc.db, 300)
    r = hx.client.post("/v1/pair", json={"code": f"{code[:4].lower()}-{code[4:]}"})
    assert r.status_code == 200


def test_tokens_are_stored_hashed(hx: Harness):
    conn = sqlite3.connect(hx.settings.db_path)
    stored = [r[0] for r in conn.execute("SELECT token_hash FROM devices")]
    assert hx.token not in stored and len(stored[0]) == 64


def test_cross_device_requests_look_missing(hx: Harness):
    other = hx.pair("Other watch")
    job_id, _ = hx.upload("donnie-cpl.m4a")
    for method, path in [("get", f"/v1/jobs/{job_id}"), ("delete", f"/v1/jobs/{job_id}")]:
        r = getattr(hx.client, method)(path, headers=hx.h(other))
        assert r.status_code == 404
    _, r = hx.upload("donnie-cpl.m4a", job_id=job_id, token=other)
    assert r.status_code == 409
    assert hx.client.get("/v1/jobs", headers=hx.h(other)).json()["items"] == []


# --- uploads ---------------------------------------------------------------------


def test_same_id_same_audio_returns_existing_job(hx: Harness):
    job_id, r1 = hx.upload("donnie-cpl.m4a")
    _, r2 = hx.upload("donnie-cpl.m4a", job_id=job_id)  # lost acknowledgement, resend
    assert r1.status_code == r2.status_code == 202
    assert r2.json()["id"] == job_id
    rows = hx.svc.db.all("SELECT id FROM jobs")
    assert len(rows) == 1


def test_same_id_different_audio_conflicts(hx: Harness):
    job_id, _ = hx.upload("donnie-cpl.m4a")
    _, r = hx.upload("which-first.m4a", job_id=job_id)
    assert r.status_code == 409 and r.json()["error"]["code"] == "id_conflict"


def test_upload_limits_and_types(hx: Harness):
    _, r = hx.upload("x", body=b"\0" * (MAX_UPLOAD_BYTES + 1))
    assert r.status_code == 413
    _, r = hx.upload("donnie-cpl.m4a", ctype="audio/ogg")
    assert r.status_code == 415
    _, r = hx.upload("donnie-cpl.m4a", agent="metalhead")
    assert r.status_code == 422  # patrols can't be chat targets
    _, r = hx.upload("donnie-cpl.m4a", agent="shredder")
    assert r.status_code == 422
    r = hx.client.put(
        "/v1/jobs/not-a-uuid/audio",
        content=clip("donnie-cpl.m4a"),
        headers=hx.h(**{"Content-Type": "audio/mp4"}),
    )
    assert r.status_code == 400


def test_rejected_audio_has_useful_messages(hx: Harness):
    cases = {
        "silence.m4a": "silence",
        "damaged.m4a": "damaged_audio",
        "too-long.m4a": "too_long",
    }
    for name, code in cases.items():
        job_id, r = hx.upload(name)
        assert r.status_code == 202
        hx.drain()
        j = hx.job(job_id)
        assert j["state"] == "failed", name
        assert j["error"]["code"] == code
        assert j["error"]["message"]
        assert j["error"]["retryable"] is False
    # WAV bytes labelled as M4A are refused, not decoded as something else.
    job_id, _ = hx.upload("wav-fallback.wav", ctype="audio/mp4")
    hx.drain()
    assert hx.job(job_id)["error"]["code"] == "unsupported_audio"
    assert hx.llm.requests == []


def test_server_audio_is_deleted_after_transcription(hx: Harness):
    hx.to_review("donnie-cpl.m4a")
    assert list(hx.settings.audio_dir.iterdir()) == []


def test_incomplete_flag_is_kept(hx: Harness):
    job_id = str(uuid.uuid4())
    r = hx.client.put(
        f"/v1/jobs/{job_id}/audio",
        content=clip("donnie-cpl.m4a"),
        headers=hx.h(**{"Content-Type": "audio/mp4", "X-Shell-Incomplete": "1"}),
    )
    assert r.json()["incomplete"] is True


# --- ask -------------------------------------------------------------------------


def test_discard_never_calls_claude(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    r = hx.client.delete(f"/v1/jobs/{j}", headers=hx.h())
    assert r.status_code == 200 and r.json()["processing_started"] is False
    hx.drain()
    assert hx.llm.requests == []
    assert hx.job(j)["state"] == "cancelled"
    assert hx.ask(j, text="ask anyway", agent="splinter", revision=1).status_code == 409


def test_duplicate_ask_is_one_paid_call(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    key = str(uuid.uuid4())
    assert hx.ask(j, key=key).status_code == 202
    assert hx.ask(j, key=key).status_code == 202  # retried after a lost ack
    hx.drain()
    assert hx.ask(j, key=key).status_code == 202  # even after it finished
    assert len(hx.llm.requests) == 1
    r = hx.ask(j, key=str(uuid.uuid4()))
    assert r.status_code == 409 and r.json()["error"]["code"] == "already_asked"


def test_same_key_different_body_conflicts(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    key = str(uuid.uuid4())
    hx.ask(j, key=key)
    r = hx.ask(j, key=key, text="Something else")
    assert r.status_code == 409 and r.json()["error"]["code"] == "idempotency_conflict"


def test_ask_needs_key_and_review_state(hx: Harness):
    job_id, _ = hx.upload("donnie-cpl.m4a")
    r = hx.ask(job_id, text="hi", agent="splinter", revision=0)
    assert r.status_code == 409 and r.json()["error"]["code"] == "invalid_state"
    hx.drain()
    r = hx.client.post(
        f"/v1/jobs/{job_id}/ask",
        headers=hx.h(),
        json={"text": "x", "selected_agent": "splinter", "transcript_revision": 1},
    )
    assert r.status_code == 400


def test_stale_revision_and_bad_agent(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    r = hx.ask(j, revision=0)
    assert r.status_code == 409 and r.json()["error"]["code"] == "stale_revision"
    r = hx.ask(j, agent="shredder")
    assert r.status_code == 422
    r = hx.ask(j, agent="ancient_one")
    assert r.status_code == 422
    r = hx.ask(j, text="   ")
    assert r.status_code == 422


def test_spoken_addressee_conflict_needs_clarifying(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a", agent="leonardo")
    r = hx.ask(j)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "addressee_conflict"
    assert r.json()["error"]["addressee"] == "donatello"
    assert hx.ask(j, agent="donatello").status_code == 202  # chose Donatello on Review
    hx.drain()
    assert hx.job(j)["assigned_agent"] == "donatello"
    k = hx.to_review("donnie-cpl.m4a", agent="leonardo")
    assert hx.ask(k, confirmed=True).status_code == 202  # kept Leonardo deliberately
    hx.drain()
    assert hx.job(k)["assigned_agent"] == "leonardo"


# --- provider failures, interruption, deletion -------------------------------------


def test_malformed_provider_reply_is_never_rendered(hx: Harness):
    for raw in [
        "not json",
        '{"summary": ""}',
        json.dumps({"summary": "x", "action_status": "done"}),
    ]:
        hx.llm.script.append(raw)
        j = hx.to_review("donnie-cpl.m4a")
        hx.ask(j)
        hx.drain()
        out = hx.job(j)
        assert out["state"] == "failed"
        assert out["error"]["code"] == "provider_malformed"
        assert out["summary"] is None


def test_ambiguous_timeout_offers_explicit_retry_once(hx: Harness):
    hx.llm.script.append(ProviderError("unconfirmed"))
    j = hx.to_review("donnie-cpl.m4a")
    hx.ask(j)
    hx.drain()
    out = hx.job(j)
    assert out["state"] == "failed"
    assert out["error"]["message"].startswith("Couldn't confirm completion")
    assert out["error"]["retryable"] is True
    assert len(hx.llm.requests) == 1  # no silent second call
    key = str(uuid.uuid4())
    r = hx.client.post(f"/v1/jobs/{j}/retry", headers=hx.h(**{"Idempotency-Key": key}))
    assert r.status_code == 202 and r.json()["state"] == "queued"
    r = hx.client.post(f"/v1/jobs/{j}/retry", headers=hx.h(**{"Idempotency-Key": key}))
    assert r.status_code == 202
    hx.drain()
    assert hx.job(j)["state"] == "ready"
    assert len(hx.llm.requests) == 2


def test_interrupted_worker_recovers_without_replaying_paid_work(hx: Harness):
    a = hx.to_review("donnie-cpl.m4a")
    hx.ask(a)
    b, _ = hx.upload("which-first.m4a")
    # Simulate a crash mid-flight: one job in each in-progress state.
    with hx.svc.db.tx() as conn:
        conn.execute("UPDATE jobs SET state='working', processing_started=1 WHERE id=?", (a,))
        conn.execute("UPDATE jobs SET state='transcribing' WHERE id=?", (b,))
    hx.svc.jobs.recover()
    assert hx.job(a)["state"] == "failed"
    assert hx.job(a)["error"]["code"] == "unconfirmed"
    assert hx.job(b)["state"] == "received"
    hx.drain()
    assert hx.job(b)["state"] == "review"
    assert hx.llm.requests == []


def test_queued_job_deleted_before_work_is_cancelled(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    hx.ask(j)
    r = hx.client.delete(f"/v1/jobs/{j}", headers=hx.h())
    assert r.json()["processing_started"] is False
    hx.drain()
    assert hx.llm.requests == []


def test_delete_while_working_suppresses_the_late_result(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    hx.ask(j)
    jobs = hx.svc.jobs
    original = hx.llm.complete

    def complete_then_discard(req):
        r = hx.client.delete(f"/v1/jobs/{j}", headers=hx.h())
        assert r.json()["processing_started"] is True  # disclosed to the watch
        return original(req)

    hx.llm.complete = complete_then_discard  # type: ignore[method-assign]
    assert jobs.process_next()
    out = hx.job(j)
    assert out["state"] == "cancelled" and out["summary"] is None
    assert hx.svc.db.all("SELECT * FROM exchanges") == []
    _, r = hx.upload("donnie-cpl.m4a", job_id=j)
    assert r.status_code == 409 and r.json()["error"]["code"] == "job_deleted"


def test_no_tools_and_no_live_writes(hx: Harness):
    llm = AnthropicLLM("claude-opus-5-5", client=object())
    j = hx.to_review("donnie-cpl.m4a", agent="donatello")
    hx.ask(j)
    hx.drain()
    params = llm.params(hx.llm.requests[-1])
    assert "tools" not in params and "tool_choice" not in params
    assert params["output_config"]["format"]["type"] == "json_schema"
    assert params["messages"][-1]["content"].startswith("Donnie")
    manifest = hx.svc.db.all("SELECT * FROM call_manifest")
    assert len(manifest) == 1 and manifest[0]["tools_enabled"] == 0
    assert json.loads(manifest[0]["files"]) == ["SPLINTER.md", "OPERATIONS.md", "DONATELLO.md"]
    assert hx.job(j)["action_status"] in ("advice_only", "draft")


def test_history_is_capped_at_four_exchanges(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a", agent="donatello")
    thread = hx.job(j)["thread_id"]
    hx.ask(j)
    hx.drain()
    for _ in range(5):
        k = hx.to_review("which-first.m4a", agent="donatello", thread=thread)
        hx.ask(k)
        hx.drain()
    assert len(hx.llm.requests[-1].history) == 4


# --- retention -----------------------------------------------------------------


def test_unsent_audio_and_conversations_expire(hx: Harness):
    review = hx.to_review("donnie-cpl.m4a")
    unsent, _ = hx.upload("which-first.m4a")  # never transcribed (Mac busy)
    old = iso(now() - timedelta(hours=25))
    with hx.svc.db.tx() as conn:
        conn.execute("UPDATE jobs SET created_at=?", (old,))
    counts = hx.svc.jobs.cleanup()
    assert counts["expired"] == 2
    for j in (review, unsent):
        out = hx.job(j)
        assert out["state"] == "expired" and out["transcript"] is None
    assert list(hx.settings.audio_dir.iterdir()) == []
    with hx.svc.db.tx() as conn:
        conn.execute("UPDATE jobs SET updated_at=?", (iso(now() - timedelta(hours=25)),))
    hx.svc.jobs.cleanup()
    assert hx.svc.db.all("SELECT * FROM jobs") == []


def test_restart_keeps_queue(tmp_path: Path):
    hx = Harness(tmp_path)
    j = hx.to_review("donnie-cpl.m4a")
    hx.ask(j)
    # New process over the same data directory.
    svc2 = build(default_settings(tmp_path / "data"), hx.transcriber, hx.llm)
    svc2.jobs.recover()
    assert svc2.jobs.process_next()
    assert hx.job(j)["state"] == "ready"
