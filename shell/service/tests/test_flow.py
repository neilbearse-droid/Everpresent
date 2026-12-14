"""The first demonstration, end to end, against fixtures and the mock provider."""

from __future__ import annotations

import uuid

from conftest import Harness


def test_first_demonstration(hx: Harness):
    # 1-2. Donatello selected, clip uploaded, 202 after durable receipt.
    job_id, r = hx.upload("donnie-cpl.m4a", agent="donatello")
    assert r.status_code == 202
    assert r.json()["state"] == "received"
    hx.drain()

    # 3. Review shows the exact transcript; nothing was sent to the model.
    j = hx.job(job_id)
    assert j["state"] == "review"
    assert j["transcript"] == "Donnie, give me three checks for a jump in MMA cost per lead."
    assert j["addressee"] == "donatello"
    assert hx.llm.requests == []

    r = hx.ask(job_id)
    assert r.status_code == 202 and r.json()["state"] == "queued"
    hx.drain()
    j = hx.job(job_id)
    assert j["state"] == "ready"
    assert j["assigned_agent"] == "donatello"
    assert j["summary"].startswith("Check whether lead tracking changed")
    assert len(j["summary"].split()) <= 50
    assert "No account data connected" in j["data_gaps"]
    assert j["action_status"] == "advice_only"
    assert j["provider"] == "mock"  # a mock never passes for a live answer

    # 4. Follow up in the same thread.
    follow, r = hx.upload("which-first.m4a", agent="donatello", thread=j["thread_id"])
    assert r.status_code == 202
    assert r.json()["thread_id"] == j["thread_id"]
    hx.drain()
    hx.ask(follow)
    hx.drain()
    f = hx.job(follow)
    assert f["state"] == "ready"
    req = hx.llm.requests[-1]
    assert len(req.history) == 1
    assert req.history[0].user.startswith("Donnie, give me three checks")
    assert "tracking" in f["summary"]

    # Switching agent starts a new conversation: no history crosses over.
    other, _ = hx.upload("raph-unicode.m4a", agent="raphael")
    hx.drain()
    assert hx.job(other)["thread_id"] != j["thread_id"]
    hx.ask(other)
    hx.drain()
    assert hx.llm.requests[-1].history == []
    assert hx.llm.requests[-1].agent_id == "raphael"


def test_splinter_routes_by_name_and_by_lane(hx: Harness):
    named = hx.to_review("donnie-cpl.m4a", agent="splinter")
    hx.ask(named)
    lane = hx.to_review("splinter-hooks.m4a", agent="splinter")
    hx.ask(lane)
    plain = hx.to_review("splinter-coaching.m4a", agent="splinter")
    hx.ask(plain)
    hx.drain()
    assert hx.job(named)["assigned_agent"] == "donatello"
    assert hx.job(lane)["assigned_agent"] == "michelangelo"
    p = hx.job(plain)
    assert p["assigned_agent"] == "splinter"
    # Coaching and workload questions load the Splinter library after the root files.
    assert hx.llm.requests[-1].files == ["SPLINTER.md", "OPERATIONS.md", "SPLINTER-LIBRARY.md"]
    assert hx.llm.requests[0].files == ["SPLINTER.md", "OPERATIONS.md", "DONATELLO.md"]


def test_unavailable_named_agent_falls_back_to_splinter(hx: Harness):
    j = hx.to_review("karai-pacing.m4a", agent="splinter")
    hx.ask(j)
    hx.drain()
    assert hx.job(j)["assigned_agent"] == "splinter"


def test_unicode_and_amounts_survive(hx: Harness):
    j = hx.to_review("raph-unicode.m4a", agent="raphael")
    text = hx.job(j)["transcript"]
    assert "what’s" in text and "Queen’s" in text and "$125,000" in text
    edited = text.replace("Smith", "Smith EMBA Americas")
    assert hx.ask(j, text=edited).status_code == 202
    hx.drain()
    assert hx.llm.requests[-1].user_text == edited
    assert hx.job(j)["confirmed_text"] == edited


def test_wav_fallback(hx: Harness):
    j, r = hx.upload("wav-fallback.wav", agent="leonardo", ctype="audio/wav")
    assert r.status_code == 202
    hx.drain()
    assert hx.job(j)["transcript"].startswith("Leo, what are my top three")


def test_agents_endpoint(hx: Harness):
    r = hx.client.get("/v1/agents", headers=hx.h())
    assert r.status_code == 200
    body = r.json()
    ids = [a["id"] for a in body["agents"]]
    assert ids[0] == "splinter"
    assert "metalhead" not in ids and "ancient_one" not in ids  # patrols aren't chat agents
    karai = next(a for a in body["agents"] if a["id"] == "karai")
    assert karai["available"] is False and karai["missing_dependencies"] == ["KARAI.md"]
    assert all(a["demo"] for a in body["agents"])
    assert body["profile_revision"].startswith("fixture-")
    assert next(a for a in body["agents"] if a["id"] == "donatello")["aliases"][0] == "Donnie"


def test_inbox_lists_newest_first_with_cursor(hx: Harness):
    ids = [hx.upload("donnie-cpl.m4a")[0] for _ in range(3)]
    r = hx.client.get("/v1/jobs?limit=2", headers=hx.h())
    page = r.json()
    assert [i["id"] for i in page["items"]] == list(reversed(ids))[:2]
    r2 = hx.client.get(f"/v1/jobs?limit=2&cursor={page['next_cursor']}", headers=hx.h())
    assert [i["id"] for i in r2.json()["items"]] == [ids[0]]
    assert r2.json()["next_cursor"] is None


def test_clear_history(hx: Harness):
    j = hx.to_review("donnie-cpl.m4a")
    r = hx.client.post("/v1/history/clear", headers=hx.h())
    assert r.json() == {"cleared": 1}
    assert hx.client.get("/v1/jobs", headers=hx.h()).json()["items"] == []
    assert hx.job(j)["transcript"] is None


def test_unknown_thread_is_rejected(hx: Harness):
    _, r = hx.upload("donnie-cpl.m4a", thread=str(uuid.uuid4()))
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "thread_not_found"


def test_daily_call_limit_stops_before_the_model_call(hx: Harness):
    hx.settings.llm.daily_call_limit = 1
    first = hx.to_review("donnie-cpl.m4a", agent="donatello")
    assert hx.ask(first).status_code == 202
    hx.drain()
    assert hx.job(first)["state"] == "ready"
    calls = len(hx.llm.requests)

    second = hx.to_review("which-first.m4a")
    assert hx.ask(second).status_code == 202
    hx.drain()
    j = hx.job(second)
    assert j["state"] == "failed"
    assert j["error"]["code"] == "daily_limit"
    assert j["error"]["retryable"] is True
    assert len(hx.llm.requests) == calls  # nothing was sent, nothing billed

    # Raising the cap lets the same job go through on Retry.
    hx.settings.llm.daily_call_limit = 0
    r = hx.client.post(
        f"/v1/jobs/{second}/retry", headers=hx.h(**{"Idempotency-Key": "retry-after-cap"})
    )
    assert r.status_code == 202, r.text
    hx.drain()
    assert hx.job(second)["state"] == "ready"
