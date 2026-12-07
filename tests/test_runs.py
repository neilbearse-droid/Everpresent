"""M2 run pipeline: trigger governance, dispatch job, spend cap, raw storage,
and run-read isolation. No live provider calls — the retriever is faked with
the recorded fixture (§11.5)."""

import json
from pathlib import Path

import pytest
from sqlmodel import Session, select

from api.models import (
    Citation,
    Persona,
    Query,
    Result,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
    TenantSurface,
    User,
)
from api.runs_service import create_run
from engine.retrievers.openai_api import RetrievalOutcome, parse_responses_payload

FIXTURE = json.loads(
    (Path(__file__).parent / "fixtures" / "openai_responses_web_search.json").read_text()
)


def make_tenant(
    db_session: Session,
    slug: str = "smith",
    *,
    approved: bool = True,
    org: str | None = "org_smith",
    queries: int = 2,
    personas: int = 2,
) -> Tenant:
    tenant = Tenant(
        name=slug.title(),
        slug=slug,
        clerk_org_id=org,
        ai_processing_approved=approved,
        approved_surfaces=[SurfaceCode.openai_api.value],
    )
    db_session.add(tenant)
    db_session.commit()
    assert tenant.id is not None
    db_session.add(TenantSurface(tenant_id=tenant.id, code=SurfaceCode.openai_api, enabled=True))
    for i in range(queries):
        db_session.add(Query(tenant_id=tenant.id, text=f"{slug} query {i}"))
    for i in range(personas):
        db_session.add(
            Persona(
                tenant_id=tenant.id,
                name=f"persona {i}",
                prompt_text=f"You are persona {i}.",
                segment_tag=f"seg{i}",
            )
        )
    db_session.commit()
    return tenant


@pytest.fixture()
def superadmin(db_session):
    user = User(email="neil@example.com", clerk_user_id="user_sa", is_superadmin=True)
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


@pytest.fixture()
def as_superadmin(login, superadmin):
    login(superadmin)
    return superadmin


@pytest.fixture()
def enqueue_spy(monkeypatch):
    # trigger_run imports these from api.queue at call time.
    calls: list[int] = []
    monkeypatch.setattr("api.queue.enqueue_run", calls.append)
    monkeypatch.setattr("api.queue.enqueue_run_mode_b", lambda run_id: None)
    return calls


@pytest.fixture()
def job_env(db_session, monkeypatch, tmp_path):
    """Point the worker job at the test DB, a temp raw-storage dir, and a
    fake API key; restore the settings cache afterwards."""
    from api.config import get_settings

    monkeypatch.setenv("OPENAI_API_KEY", "sk-test-not-real")
    monkeypatch.setenv("RAW_STORAGE_DIR", str(tmp_path / "raw"))
    get_settings.cache_clear()
    monkeypatch.setattr("worker.jobs.get_engine", lambda: db_session.get_bind())
    yield tmp_path / "raw"
    get_settings.cache_clear()


NOSEARCH_PAYLOAD = {
    "model": "gpt-4o-2024-08-06",
    "output": [
        {
            "type": "message",
            "role": "assistant",
            "content": [
                {
                    "type": "output_text",
                    "text": "From general knowledge, strong Canadian MBA options include "
                    "Rotman, Ivey, and Schulich; program fit matters most.",
                    "annotations": [],
                }
            ],
        }
    ],
    "usage": {"input_tokens": 900, "output_tokens": 120},
}


@pytest.fixture()
def fake_retrieve(monkeypatch):
    async def _fake(persona_prompt, query_text, *,
        api_key, model, timeout_s, web_search=True, force_search=True):
        payload = FIXTURE if web_search else NOSEARCH_PAYLOAD
        return RetrievalOutcome(
            payload=payload, parsed=parse_responses_payload(payload), latency_ms=42
        )

    monkeypatch.setattr("engine.retrievers.openai_api.retrieve", _fake)


# --- trigger governance -----------------------------------------------------


def test_gated_tenant_run_is_recorded_not_skipped(client, as_superadmin, enqueue_spy, db_session):
    make_tenant(db_session, approved=False)
    resp = client.post("/api/admin/tenants/smith/runs")
    assert resp.status_code == 201
    assert resp.json()["status"] == "gated"
    assert "governance" in resp.json()["error"]
    assert enqueue_spy == []  # recorded, never dispatched
    assert db_session.exec(select(Run)).one().status == RunStatus.gated


def test_approved_tenant_run_enqueues(client, as_superadmin, enqueue_spy, db_session):
    make_tenant(db_session, approved=True)
    resp = client.post("/api/admin/tenants/smith/runs")
    assert resp.status_code == 201
    body = resp.json()
    assert body["status"] == "pending"
    assert body["surface_set"] == ["openai_api"]
    assert enqueue_spy == [body["id"]]


def test_approved_but_no_eligible_surface(client, as_superadmin, enqueue_spy, db_session):
    tenant = make_tenant(db_session, approved=True)
    surface = db_session.exec(
        select(TenantSurface).where(TenantSurface.tenant_id == tenant.id)
    ).one()
    surface.enabled = False
    db_session.add(surface)
    db_session.commit()
    resp = client.post("/api/admin/tenants/smith/runs")
    assert resp.json()["status"] == "failed"
    assert enqueue_spy == []


# --- the job -----------------------------------------------------------------


def _pending_run(db_session, tenant) -> int:
    run = create_run(db_session, tenant)
    db_session.commit()
    db_session.refresh(run)
    assert run.status == RunStatus.pending and run.id is not None
    return run.id


def test_job_stores_results_citations_and_raw(db_session, job_env, fake_retrieve):
    from worker.jobs import run_mode_a

    tenant = make_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    run = db_session.get(Run, run_id)
    assert run is not None and run.status == RunStatus.complete
    # Per-engine cost counters are checked in test_run_cost_breakdown.
    assert {k: v for k, v in run.counts.items()
            if not k.startswith(("cost:", "kind_cost:", "kind_n:"))} == {
        # 2 queries × 2 personas × 1 surface, plus one nosearch twin per
        # (query, surface) for the classifier diff
        "planned": 6,
        "completed": 6,
        "failed": 0,
        "withheld_by_cap": 0,
        "citations": 8,  # search-variant results only
        # processing (§6.4), chained after the run
        "mentions": 4,  # brand "Smith" found in each search result
        "classified_queries": 2,
        "citations_categorized": 8,
        "accuracy_findings": 0,  # no brand facts on file → nothing to contradict
        "sponsored_units": 0,
        "untracked_mentions": 0,  # extraction opt-in, off for this tenant
        # Brand mentioned everywhere: no query gaps (§6.4); the one open play is
        # the "connect your server logs" setup step.
        "recommendations": 1,
    }
    assert run.cost_usd > 0
    assert run.started_at is not None and run.finished_at is not None

    results = db_session.exec(select(Result).where(Result.run_id == run_id)).all()
    assert len(results) == 6
    assert sum(1 for r in results if r.variant == "nosearch") == 2
    # The model the provider actually served is stamped on every API answer.
    assert {r.served_model for r in results} == {"gpt-4o-2024-08-06"}
    for result in results:
        assert result.tenant_id == tenant.id
        assert result.response_hash and result.latency_ms == 42
        assert result.query_text and result.persona_name  # snapshot by value
        envelope_path = job_env / result.raw_uri
        assert envelope_path.is_file()
        envelope = json.loads(envelope_path.read_text())
        if result.variant == "search":
            assert envelope["response"] == FIXTURE
            assert "Smith School of Business" in envelope["parsed_text"]

    citations = db_session.exec(select(Citation)).all()
    assert len(citations) == 8
    assert {c.domain for c in citations} == {"ft.com", "smith.queensu.ca"}
    # categorized during processing: smith.queensu.ca is the tenant's domain
    # only if a brand profile exists — this tenant has none, so "other"
    assert {c.source_category for c in citations} == {"other"}


def test_job_respects_spend_cap_pre_dispatch(db_session, job_env, fake_retrieve):
    from worker.jobs import run_mode_a

    tenant = make_tenant(db_session)
    tenant.monthly_spend_cap_usd = 0.0
    db_session.add(tenant)
    db_session.commit()
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    run = db_session.get(Run, run_id)
    assert run is not None and run.status == RunStatus.capped
    assert run.counts["withheld_by_cap"] == 6
    assert run.counts["completed"] == 0
    assert db_session.exec(select(Result)).all() == []  # nothing dispatched


def test_job_fails_loudly_without_api_key(db_session, job_env, fake_retrieve, monkeypatch):
    from api.config import get_settings
    from worker.jobs import run_mode_a

    monkeypatch.setenv("OPENAI_API_KEY", "")
    get_settings.cache_clear()
    tenant = make_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)
    run = db_session.get(Run, run_id)
    assert run is not None and run.status == RunStatus.failed
    assert "OPENAI_API_KEY" in (run.error or "")


def test_failed_calls_are_data_not_crashes(db_session, job_env, monkeypatch):
    from worker.jobs import run_mode_a

    async def _boom(persona_prompt, query_text, *,
        api_key, model, timeout_s, web_search=True, force_search=True):
        raise RuntimeError("provider exploded")

    monkeypatch.setattr("engine.retrievers.openai_api.retrieve", _boom)
    tenant = make_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    run = db_session.get(Run, run_id)
    assert run is not None and run.status == RunStatus.failed
    results = db_session.exec(select(Result).where(Result.run_id == run_id)).all()
    assert len(results) == 6
    assert all(r.status == "error" and "provider exploded" in (r.error or "") for r in results)


# --- read isolation ----------------------------------------------------------


def test_run_reads_are_tenant_scoped(client, login, db_session, job_env, fake_retrieve):
    from worker.jobs import run_mode_a

    tenant_a = make_tenant(db_session, "tenant-a", org="org_a")
    tenant_b = make_tenant(db_session, "tenant-b", org="org_b", queries=1, personas=1)
    run_a = _pending_run(db_session, tenant_a)
    run_b = _pending_run(db_session, tenant_b)
    run_mode_a(run_a)
    run_mode_a(run_b)

    member = User(email="m@a.example", clerk_user_id="user_m")
    db_session.add(member)
    db_session.commit()
    db_session.refresh(member)
    login(member, org_id="org_a")

    runs = client.get("/api/tenant/runs").json()
    assert [r["id"] for r in runs] == [run_a]

    assert client.get(f"/api/tenant/runs/{run_a}").status_code == 200
    assert client.get(f"/api/tenant/runs/{run_b}").status_code == 404

    result_b = db_session.exec(select(Result).where(Result.run_id == run_b)).first()
    assert result_b is not None
    assert client.get(f"/api/tenant/results/{result_b.id}/raw").status_code == 404

    detail = client.get(f"/api/tenant/runs/{run_a}").json()
    first_result = detail["results"][0]["result"]
    raw = client.get(f"/api/tenant/results/{first_result['id']}/raw")
    assert raw.status_code == 200
    assert raw.json()["response"]["model"] == "gpt-4o-2024-08-06"


def test_double_click_gets_a_clear_409(client, as_superadmin, enqueue_spy, db_session):
    make_tenant(db_session, approved=True)
    first = client.post("/api/admin/tenants/smith/runs")
    assert first.status_code == 201
    second = client.post("/api/admin/tenants/smith/runs")
    assert second.status_code == 409
    assert f"Run #{first.json()['id']}" in second.json()["detail"]


def test_run_progress_is_published_while_calls_run(db_session, job_env):
    """The Runs page shows calls finishing, not 0 until the very end."""
    import asyncio

    from worker import jobs

    tenant = make_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run = db_session.get(Run, run_id)
    assert run is not None
    run.status = RunStatus.running
    run.counts = {"planned": 302, "completed": 0, "failed": 0}
    db_session.add(run)
    db_session.commit()

    def counts() -> dict:
        db_session.expire_all()
        fresh = db_session.get(Run, run_id)
        assert fresh is not None
        return fresh.counts

    publish = jobs._progress_publisher(run_id)
    asyncio.run(publish(40, 2))
    assert counts() == {"planned": 302, "completed": 40, "failed": 2}
    asyncio.run(publish(41, 2))  # throttled: within PROGRESS_EVERY_S, skipped
    assert counts()["completed"] == 40

    # A finished run is never rewritten by a late progress tick.
    run.status = RunStatus.complete
    db_session.add(run)
    db_session.commit()
    asyncio.run(jobs._progress_publisher(run_id)(99, 0))
    assert counts()["completed"] == 40
