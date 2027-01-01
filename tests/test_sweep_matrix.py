"""What each engine is asked (m47): the measured answer is sent unforced on
every engine, a rotating slice is sent with the search forced, the tenant's
country goes to the API engines, and a cut-off answer is asked once more.

No live provider calls: the dispatcher tests fake `retrieve`, the adapter
tests answer httpx with a mock transport."""

import asyncio
import json
from datetime import UTC, datetime
from pathlib import Path

import httpx
import pytest
from sqlmodel import select

from api.dashboards.measurement import mention_rates
from api.dashboards.overview import SERIES_BREAKS
from api.dashboards_service import engine_modes, routing_report
from api.models import (
    BrandProfile,
    Citation,
    Mention,
    Query,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
)
from api.plans import search_was_forced
from engine.costs import estimate_openai_cost_usd
from engine.retrievers import claude_api, gemini_api, meta_api, openai_api, perplexity_api
from engine.retrievers.openai_api import (
    BilledFailure,
    ParsedResponse,
    RetrievalOutcome,
    billed_attempts,
    parse_responses_payload,
)
from tests.test_runs import (  # noqa: F401
    FIXTURE,
    NOSEARCH_PAYLOAD,
    _pending_run,
    job_env,
    make_tenant,
)

FIX = Path(__file__).parent / "fixtures"


@pytest.fixture()
def forced_era(monkeypatch):
    """Rows created now read as history: from when the measured answer on
    ChatGPT and Perplexity was forced and the probe was unforced."""
    monkeypatch.setattr("api.plans.UNFORCED_HEADLINE_FROM", datetime(2999, 1, 1, tzinfo=UTC))


@pytest.fixture()
def unforced_era(monkeypatch):
    """Rows created now are after the change, whatever the clock says."""
    monkeypatch.setattr("api.plans.UNFORCED_HEADLINE_FROM", datetime(2000, 1, 1, tzinfo=UTC))


# --- The run matrix ---------------------------------------------------------


def _recording_retrieve(monkeypatch, calls: list[dict]):
    async def _fake(persona_prompt, query_text, *, api_key, model, timeout_s,
                    web_search=True, force_search=False, country=""):
        calls.append({"query": query_text, "web_search": web_search,
                      "force_search": force_search, "country": country})
        payload = FIXTURE if web_search else NOSEARCH_PAYLOAD
        return RetrievalOutcome(payload=dict(payload), parsed=parse_responses_payload(payload),
                                latency_ms=42)

    monkeypatch.setattr("engine.retrievers.openai_api.retrieve", _fake)


def _diagnose_tenant(db_session, queries: int = 6) -> Tenant:
    tenant = make_tenant(db_session, queries=queries, personas=1)
    tenant.plan = "diagnose"
    db_session.add(tenant)
    db_session.commit()
    return tenant


def _rows(db_session, run_id: int, variant: ResultVariant) -> list[Result]:
    return list(db_session.exec(select(Result).where(
        Result.run_id == run_id, Result.variant == variant)).all())


def test_forced_engine_gets_unforced_answers_and_a_rotating_forced_slice(
        db_session, job_env, monkeypatch):  # noqa: F811
    from worker.jobs import run_mode_a

    calls: list[dict] = []
    _recording_retrieve(monkeypatch, calls)
    tenant = _diagnose_tenant(db_session)

    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    search = _rows(db_session, run_id, ResultVariant.search)
    forced = _rows(db_session, run_id, ResultVariant.forced)
    # Six questions on one persona (no generic cell, so no repeat samples):
    # every one a `search` cell.
    assert len(search) == 6
    # A third of the questions, on the baseline persona, with the search forced.
    assert len(forced) == 2 and all(r.surface == SurfaceCode.openai_api for r in forced)
    assert _rows(db_session, run_id, ResultVariant.natural) == []

    # Only the diagnostic slice was sent forced; the measured answers were not.
    sent_forced = [c["query"] for c in calls if c["force_search"]]
    assert sorted(sent_forced) == sorted(r.query_text for r in forced)
    assert sum(1 for c in calls if c["web_search"] and not c["force_search"]) == 6

    # The slice is booked as its own kind of call, and the counts add up.
    run = db_session.get(Run, run_id)
    db_session.refresh(run)
    assert run.counts["kind_n:forced"] == 2 and run.counts["kind_cost:forced"] > 0
    assert "kind_n:natural" not in run.counts
    assert run.counts["planned"] == run.counts["completed"] == len(calls)
    assert run.cost_usd == pytest.approx(sum(
        v for k, v in run.counts.items() if k.startswith("kind_cost:")), abs=1e-5)

    # The next run forces a different third.
    second = _pending_run(db_session, tenant)
    run_mode_a(second)
    again = _rows(db_session, second, ResultVariant.forced)
    assert len(again) == 2
    assert {r.query_text for r in again}.isdisjoint({r.query_text for r in forced})


def test_forced_rows_keep_citations_and_mentions(db_session, job_env, monkeypatch):  # noqa: F811
    from worker.jobs import run_mode_a

    _recording_retrieve(monkeypatch, [])
    tenant = _diagnose_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    forced_ids = [r.id for r in _rows(db_session, run_id, ResultVariant.forced)]
    twin_ids = [r.id for r in _rows(db_session, run_id, ResultVariant.nosearch)]
    assert forced_ids and twin_ids
    cited = set(db_session.exec(select(Citation.result_id)).all())
    # What a forced search cites is the point of asking; the twin stays bare.
    assert set(forced_ids) <= cited
    assert cited.isdisjoint(twin_ids)
    # "Named when it searches" needs mentions on the forced answers (the
    # fixture answer names Smith, the tenant).
    named = set(db_session.exec(select(Mention.result_id).where(
        Mention.entity_type == "brand")).all())
    assert set(forced_ids) <= named


def test_resume_does_not_re_ask_the_forced_slice(db_session, job_env, monkeypatch):  # noqa: F811
    from worker.jobs import run_mode_a

    calls: list[dict] = []
    _recording_retrieve(monkeypatch, calls)
    tenant = _diagnose_tenant(db_session)
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)
    first = len(calls)

    run = db_session.get(Run, run_id)
    run.status = RunStatus.pending  # what Resume does after a killed worker
    db_session.add(run)
    db_session.commit()
    run_mode_a(run_id)

    assert len(calls) == first  # every cell, the forced ones included, is held
    assert len(_rows(db_session, run_id, ResultVariant.forced)) == 2


def test_forced_slice_is_reserved_against_the_spend_cap(db_session, job_env,  # noqa: F811
                                                        monkeypatch):
    from worker.jobs import run_mode_a

    calls: list[dict] = []
    _recording_retrieve(monkeypatch, calls)
    tenant = _diagnose_tenant(db_session)
    tenant.monthly_spend_cap_usd = 0.0001  # below one call's reservation
    db_session.add(tenant)
    db_session.commit()
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    run = db_session.get(Run, run_id)
    db_session.refresh(run)
    assert calls == [] and run.status == RunStatus.capped
    # The forced cells were planned and withheld like every other cell.
    # 6 measured answers, 2 forced, 6 no-search twins.
    assert run.counts["withheld_by_cap"] == run.counts["planned"] == 6 + 2 + 6


def test_call_kind_and_label_for_the_forced_variant():
    from api.runs_service import CALL_KIND_LABELS
    from worker.jobs import _AWorkItem, _call_kind

    item = _AWorkItem(1, "q", None, "p", "", "generic", "openai_api", ResultVariant.forced)
    assert _call_kind(item) == "forced"
    assert CALL_KIND_LABELS["forced"] == "Forced-search diagnostics"


# --- Request bodies ---------------------------------------------------------


@pytest.mark.parametrize("build", [openai_api.build_request_body,
                                   perplexity_api.build_request_body])
def test_measured_answer_is_not_forced_and_the_diagnostic_is(build):
    measured = build("", "best crm", model="perplexity/sonar")
    assert measured["tools"] == [{"type": "web_search"}] and "tool_choice" not in measured
    forced = build("", "best crm", model="perplexity/sonar", force_search=True)
    assert forced["tool_choice"] == {"type": "web_search"}
    twin = build("", "best crm", model="perplexity/sonar", web_search=False, force_search=True)
    assert "tools" not in twin and "tool_choice" not in twin


def test_user_location_is_sent_only_when_a_country_is_given():
    where = {"type": "approximate", "country": "CA"}
    for module, model in ((openai_api, "gpt-5.6-terra"), (meta_api, "muse-spark-1.3"),
                          (perplexity_api, "perplexity/sonar"),
                          (claude_api, "claude-sonnet-5")):
        with_country = module.build_request_body("", "q", model=model, country="ca")
        assert with_country["tools"][0]["user_location"] == where, module.__name__
        without = module.build_request_body("", "q", model=model)
        assert "user_location" not in without["tools"][0], module.__name__
        # Not a two-letter code: nothing is sent rather than a guess.
        junk = module.build_request_body("", "q", model=model, country="Canada")
        assert "user_location" not in junk["tools"][0], module.__name__
        twin = module.build_request_body("", "q", model=model, country="ca", web_search=False)
        assert "tools" not in twin
    # The shared tool definition is not mutated by a call that adds a location.
    assert "user_location" not in claude_api.WEB_SEARCH_TOOL


def test_gemini_sends_no_location(monkeypatch):
    sent: list[dict] = []

    def handler(request: httpx.Request) -> httpx.Response:
        sent.append(json.loads(request.content))
        return httpx.Response(200, json=json.loads((FIX / "gemini_grounding.json").read_text()))

    _mock_http(monkeypatch, handler)
    asyncio.run(gemini_api.retrieve("", "q", api_key="k", model="gemini-3.8-flash",
                                    country="CA"))
    assert "CA" not in json.dumps(sent) and "location" not in json.dumps(sent).lower()


# --- The tenant's country reaches the adapters ------------------------------


def test_country_comes_from_the_tenants_own_setting_only():
    from worker.jobs import tenant_country

    assert tenant_country(Tenant(name="a", slug="a", aio_geo={"gl": "us", "hl": "en"})) == "US"
    # A row from before the setting existed has none: no location is sent,
    # the Google-capture default is not passed off as the user's country.
    assert tenant_country(Tenant(name="b", slug="b", aio_geo=None)) == ""  # pyright: ignore[reportArgumentType]
    assert tenant_country(Tenant(name="c", slug="c", aio_geo={"hl": "en"})) == ""
    assert tenant_country(Tenant(name="d", slug="d", aio_geo={"gl": "uk-eng"})) == ""


def test_dispatcher_passes_the_country_and_records_it(db_session, job_env,  # noqa: F811
                                                      monkeypatch):
    from worker.jobs import run_mode_a

    calls: list[dict] = []
    _recording_retrieve(monkeypatch, calls)
    tenant = make_tenant(db_session, queries=1, personas=1)
    tenant.aio_geo = {"gl": "us", "hl": "en"}
    db_session.add(tenant)
    db_session.commit()
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)

    assert calls and all(c["country"] == "US" for c in calls)
    row = _rows(db_session, run_id, ResultVariant.search)[0]
    assert json.loads((job_env / row.raw_uri).read_text())["country"] == "US"

    # No stored country: the keyword is not passed at all.
    calls.clear()
    tenant.aio_geo = {}
    db_session.add(tenant)
    db_session.commit()
    second = _pending_run(db_session, tenant)
    run_mode_a(second)
    assert calls and all(c["country"] == "" for c in calls)
    row = _rows(db_session, second, ResultVariant.search)[0]
    assert json.loads((job_env / row.raw_uri).read_text())["country"] == ""


def test_a_retrieve_without_the_country_keyword_still_works(db_session, job_env,  # noqa: F811
                                                            monkeypatch):
    from worker.jobs import run_mode_a

    async def _old(persona_prompt, query_text, *, api_key, model, timeout_s,
                   web_search=True, force_search=True):
        payload = FIXTURE if web_search else NOSEARCH_PAYLOAD
        return RetrievalOutcome(payload=dict(payload), parsed=parse_responses_payload(payload),
                                latency_ms=1)

    monkeypatch.setattr("engine.retrievers.openai_api.retrieve", _old)
    tenant = make_tenant(db_session, queries=1, personas=1)  # default country: ca
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)
    rows = _rows(db_session, run_id, ResultVariant.search)
    assert rows and all(r.status == ResultStatus.ok for r in rows)


# --- Adapters over a mock transport ------------------------------------------


def _mock_http(monkeypatch, handler):
    real = httpx.AsyncClient

    def factory(*args, **kwargs):
        kwargs["transport"] = httpx.MockTransport(handler)
        return real(*args, **kwargs)

    # Every adapter uses the one httpx module.
    monkeypatch.setattr(httpx, "AsyncClient", factory)


_CLAUDE_OK = json.loads((FIX / "claude_messages_web_search.json").read_text())
_HEALING = [
    (openai_api, "gpt-5.6-terra", FIXTURE),
    (meta_api, "muse-spark-1.3", json.loads((FIX / "meta_responses_web_search.json").read_text())),
    (claude_api, "claude-sonnet-5", _CLAUDE_OK),
    (perplexity_api, "perplexity/sonar", json.loads((FIX / "perplexity_agent.json").read_text())),
]


@pytest.mark.parametrize(("module", "model", "ok"), _HEALING,
                         ids=[m.__name__.rsplit(".", 1)[-1] for m, _m, _o in _HEALING])
def test_a_rejected_user_location_is_dropped_and_the_call_retried(monkeypatch, module, model,
                                                                  ok):
    bodies: list[dict] = []

    def handler(request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content)
        bodies.append(body)
        if "user_location" in body["tools"][0]:
            return httpx.Response(400, json={"error": {
                "message": "Unknown parameter: 'tools[0].user_location'.",
                "type": "invalid_request_error"}})
        return httpx.Response(200, json=ok)

    _mock_http(monkeypatch, handler)
    outcome = asyncio.run(module.retrieve("", "best crm", api_key="k", model=model,
                                          country="CA"))

    assert len(bodies) == 2
    assert bodies[0]["tools"][0]["user_location"]["country"] == "CA"
    assert "user_location" not in bodies[1]["tools"][0]
    # The stored payload says the location was refused, and why.
    assert outcome.payload["_everpresent_no_user_location"].startswith("400: ")
    assert "user_location" in outcome.payload["_everpresent_no_user_location"]
    assert outcome.parsed.text
    # Perplexity: healed on the Agent API, not pushed to the legacy endpoint.
    assert "_everpresent_fallback" not in outcome.payload


def test_an_accepted_user_location_is_not_tagged(monkeypatch):
    _mock_http(monkeypatch, lambda request: httpx.Response(200, json=FIXTURE))
    outcome = asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra",
                                              country="CA"))
    assert "_everpresent_no_user_location" not in outcome.payload


def test_a_400_without_a_location_is_not_retried(monkeypatch):
    seen: list[int] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(1)
        return httpx.Response(400, json={"error": {"message": "bad model"}})

    _mock_http(monkeypatch, handler)
    with pytest.raises(httpx.HTTPStatusError):
        asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert len(seen) == 1


# --- Cut-off answers ---------------------------------------------------------


def _responses_body(text: str, *, cut: bool, out_tokens: int, searches: int = 1) -> dict:
    output: list[dict] = [{"type": "web_search_call", "action": {"query": "crm"}}
                          for _ in range(searches)]
    output.append({"type": "message", "role": "assistant", "content": [
        {"type": "output_text", "text": text, "annotations": []}]})
    body: dict = {"model": "gpt-5.6-terra", "output": output,
                  "status": "incomplete" if cut else "completed",
                  "usage": {"input_tokens": 1000, "output_tokens": out_tokens}}
    if cut:
        body["incomplete_details"] = {"reason": "max_output_tokens"}
    return body


def test_a_cut_off_answer_is_asked_once_more_with_double_the_cap(monkeypatch):
    bodies: list[dict] = []

    def handler(request: httpx.Request) -> httpx.Response:
        bodies.append(json.loads(request.content))
        if len(bodies) == 1:
            return httpx.Response(200, json=_responses_body(
                "1. Alpha 2. Be", cut=True, out_tokens=1200))
        return httpx.Response(200, json=_responses_body(
            "1. Alpha 2. Beta 3. Smith", cut=False, out_tokens=1500, searches=2))

    _mock_http(monkeypatch, handler)
    outcome = asyncio.run(openai_api.retrieve("", "best crm", api_key="k",
                                              model="gpt-5.6-terra"))

    assert [b["max_output_tokens"] for b in bodies] == [1200, 2400]
    parsed = outcome.parsed
    assert parsed.text == "1. Alpha 2. Beta 3. Smith" and not parsed.truncated
    # The answer's own counts describe the answer that was kept...
    assert (parsed.input_tokens, parsed.output_tokens, parsed.web_search_calls) == (1000, 1500, 2)
    # ...and the first attempt's usage rides along, because it was billed.
    assert billed_attempts(parsed) == [(1000, 1500, 2), (1000, 1200, 1)]
    assert outcome.payload["_everpresent_truncation_retry"] == "complete on retry"


def test_the_dispatcher_books_both_attempts(db_session, job_env, monkeypatch):  # noqa: F811
    from worker.jobs import A_ADAPTERS, _billed_cost, run_mode_a

    parsed = ParsedResponse(text="Smith is a fine choice.", input_tokens=1000,
                            output_tokens=1500, web_search_calls=2, model="gpt-5.6-terra",
                            extra_input_tokens=1000, extra_output_tokens=1200,
                            extra_web_search_calls=1)
    both = (estimate_openai_cost_usd("gpt-5.6-terra", 1000, 1500, 2)
            + estimate_openai_cost_usd("gpt-5.6-terra", 1000, 1200, 1))
    assert both > estimate_openai_cost_usd("gpt-5.6-terra", 1000, 1500, 2)
    assert _billed_cost(A_ADAPTERS["openai_api"], "gpt-5.6-terra", parsed) == pytest.approx(both)

    async def _fake(persona_prompt, query_text, *, api_key, model, timeout_s,
                    web_search=True, force_search=False, country=""):
        return RetrievalOutcome(payload={}, parsed=parsed, latency_ms=1)

    monkeypatch.setattr("engine.retrievers.openai_api.retrieve", _fake)
    tenant = make_tenant(db_session, queries=1, personas=1)
    tenant.plan = "monitor"  # one cell: one question, one sample, no twin
    db_session.add(tenant)
    db_session.commit()
    run_id = _pending_run(db_session, tenant)
    run_mode_a(run_id)
    run = db_session.get(Run, run_id)
    db_session.refresh(run)
    assert run.counts["completed"] == 1
    assert run.cost_usd == pytest.approx(both, abs=1e-5)
    # The stored search count is the kept answer's, not the two added up.
    assert _rows(db_session, run_id, ResultVariant.search)[0].web_search_calls == 2


def test_still_cut_off_keeps_the_longer_answer(monkeypatch):
    replies = [_responses_body("short", cut=True, out_tokens=1200),
               _responses_body("a longer answer, still cut", cut=True, out_tokens=2400)]

    _mock_http(monkeypatch, lambda request: httpx.Response(200, json=replies.pop(0)))
    outcome = asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert outcome.parsed.text == "a longer answer, still cut" and outcome.parsed.truncated
    assert outcome.parsed.extra_output_tokens == 1200
    assert replies == []  # exactly two calls: one retry, never a third


def test_a_complete_answer_is_asked_once(monkeypatch):
    seen: list[int] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(1)
        return httpx.Response(200, json=FIXTURE)

    _mock_http(monkeypatch, handler)
    outcome = asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert len(seen) == 1 and len(billed_attempts(outcome.parsed)) == 1


def test_an_answer_with_no_text_at_the_cap_is_retried_and_both_are_billed(monkeypatch):
    replies = [_responses_body("", cut=True, out_tokens=1200),
               _responses_body("Smith, then Ivey.", cut=False, out_tokens=900)]
    _mock_http(monkeypatch, lambda request: httpx.Response(200, json=replies.pop(0)))
    outcome = asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert outcome.parsed.text == "Smith, then Ivey."
    assert billed_attempts(outcome.parsed) == [(1000, 900, 1), (1000, 1200, 1)]

    # Empty both times: the failure carries both attempts' usage to the cap.
    replies[:] = [_responses_body("", cut=True, out_tokens=1200),
                  _responses_body("", cut=True, out_tokens=2400)]
    with pytest.raises(BilledFailure) as err:
        asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert billed_attempts(err.value.parsed) == [(1000, 2400, 1), (1000, 1200, 1)]


def test_a_failed_retry_keeps_the_first_answer(monkeypatch):
    replies = [httpx.Response(200, json=_responses_body("partial", cut=True, out_tokens=1200)),
               httpx.Response(401, json={"error": {"message": "no"}})]
    _mock_http(monkeypatch, lambda request: replies.pop(0))
    outcome = asyncio.run(openai_api.retrieve("", "q", api_key="k", model="gpt-5.6-terra"))
    assert outcome.parsed.text == "partial" and outcome.parsed.truncated
    assert outcome.payload["_everpresent_truncation_retry"].startswith("retry failed")


def test_the_retry_doubles_thinking_headroom_too():
    # Where thinking shares the cap, doubling only the answer part would
    # leave the retry barely larger than the first attempt.
    claude = claude_api.build_request_body("", "q", model="claude-sonnet-5", cap_scale=2)
    assert claude["max_tokens"] == 2 * (claude_api.ANSWER_MAX_TOKENS
                                        + claude_api.THINKING_HEADROOM)
    plain = claude_api.build_request_body("", "q", model="claude-sonnet-4-6", cap_scale=2)
    assert plain["max_tokens"] == 2 * claude_api.ANSWER_MAX_TOKENS
    gemini = gemini_api.build_request_body("", "q", model="gemini-3.8-flash", cap_scale=2)
    assert gemini["generationConfig"]["maxOutputTokens"] == 2 * (
        gemini_api.ANSWER_MAX_TOKENS + gemini_api.PRO_THINKING_HEADROOM)
    assert meta_api.build_request_body("", "q", model="m", cap_scale=2)[
        "max_output_tokens"] == 2400
    assert perplexity_api.build_request_body("", "q", model="sonar", cap_scale=2)[
        "max_output_tokens"] == 2400
    # The first attempt is unchanged.
    assert claude_api.build_request_body("", "q", model="claude-sonnet-4-6")[
        "max_tokens"] == claude_api.ANSWER_MAX_TOKENS


def test_claude_retries_a_cut_off_answer(monkeypatch):
    cut = {**_CLAUDE_OK, "stop_reason": "max_tokens"}
    replies = [cut, _CLAUDE_OK]
    caps: list[int] = []

    def handler(request: httpx.Request) -> httpx.Response:
        caps.append(json.loads(request.content)["max_tokens"])
        return httpx.Response(200, json=replies.pop(0))

    _mock_http(monkeypatch, handler)
    outcome = asyncio.run(claude_api.retrieve("", "q", api_key="k", model="claude-sonnet-4-6"))
    assert caps == [1024, 2048] and not outcome.parsed.truncated
    assert len(billed_attempts(outcome.parsed)) == 2


# --- What the dashboards read -----------------------------------------------


def _seed(db, tid: int, run_id: int, surface, variant, n: int, *, named: int, searched: int):
    for i in range(n):
        r = Result(run_id=run_id, tenant_id=tid, query_text=f"q{i % 3}", persona_name="p",
                   surface=surface, variant=variant, web_search_calls=1 if i < searched else 0)
        db.add(r)
        db.commit()
        db.refresh(r)
        if i < named:
            db.add(Mention(result_id=r.id, tenant_id=tid, entity_type="brand",
                           entity_name="Acme", position=0, rank=1))
    db.commit()


def _acme(db) -> tuple[int, int]:
    t = Tenant(name="Acme", slug="acme")
    db.add(t)
    db.commit()
    assert t.id is not None
    db.add(BrandProfile(tenant_id=t.id, brand_name="Acme"))
    for i in range(3):
        db.add(Query(tenant_id=t.id, text=f"q{i}"))
    run = Run(tenant_id=t.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    assert run.id is not None
    return t.id, run.id


def test_when_it_searches_reads_the_forced_rows(db_session, unforced_era):
    tid, run_id = _acme(db_session)
    # ChatGPT as users get it: named 2/10, 3 of 10 searched.
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.search, 10,
          named=2, searched=3)
    # Asked again with the search forced: named 8/10.
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.forced, 10,
          named=8, searched=10)
    _seed(db_session, tid, run_id, SurfaceCode.claude_api, ResultVariant.search, 10,
          named=5, searched=4)

    m = mention_rates(db_session, tid)
    by = {e["surface"]: e for e in m["engines"]}
    chatgpt, claude = by["openai_api"], by["claude_api"]
    # The headline is the unforced answer; forced rows never enter it.
    assert chatgpt["rate"] == 20.0 and chatgpt["answers"] == 10
    assert chatgpt["when_searching"]["rate"] == 80.0
    assert chatgpt["when_searching"]["answers"] == 10
    # The measured answer is itself what users get now, and says how often it searched.
    assert chatgpt["unforced"]["rate"] == 20.0 and chatgpt["unforced"]["searched_rate"] == 30.0
    assert chatgpt["forced"] is False
    assert claude["when_searching"] is None
    assert m["overall"]["when_searching"]["rate"] == 80.0
    assert m["overall"]["unforced_missing"] == []


def test_no_forced_answers_no_panel(db_session, unforced_era):
    tid, run_id = _acme(db_session)
    _seed(db_session, tid, run_id, SurfaceCode.claude_api, ResultVariant.search, 4,
          named=1, searched=1)
    assert mention_rates(db_session, tid)["overall"]["when_searching"] is None


def test_history_still_reads_the_old_way(db_session, forced_era):
    tid, run_id = _acme(db_session)
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.search, 10,
          named=8, searched=10)
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.natural, 10,
          named=2, searched=3)
    chatgpt = mention_rates(db_session, tid)["engines"][0]
    # Before the change the headline was the forced answer and says so.
    assert chatgpt["forced"] is True and chatgpt["rate"] == 80.0
    assert chatgpt["unforced"]["rate"] == 20.0
    assert chatgpt["when_searching"] is None


def test_search_was_forced_only_before_the_change_on_the_two_engines():
    before = datetime(2026, 12, 31, 23, 0, tzinfo=UTC)
    after = datetime(2027, 1, 1, 0, 0, tzinfo=UTC)
    assert search_was_forced("openai_api", before)
    assert search_was_forced("perplexity_api", before.replace(tzinfo=None))  # naive = UTC
    assert not search_was_forced("openai_api", after)
    assert not search_was_forced("claude_api", before)


def test_routing_reads_the_measured_answer_after_the_change(db_session, unforced_era):
    tid, run_id = _acme(db_session)
    # Three questions; the measured (unforced) answer searched on one of them.
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.search, 3,
          named=3, searched=1)
    # The forced diagnostic always searches and must not pass for routing.
    _seed(db_session, tid, run_id, SurfaceCode.openai_api, ResultVariant.forced, 3,
          named=3, searched=3)

    routing = {e["surface"]: e for e in routing_report(db_session, tid)["engines"]}
    assert routing["openai_api"]["measured"] == 3 and routing["openai_api"]["searched"] == 1
    assert routing["openai_api"]["from_probe"] is False

    modes = {e["surface"]: e for e in engine_modes(db_session, tid)["engines"]}
    assert modes["openai_api"]["search_rate"] == pytest.approx(33.3, abs=0.1)
    assert modes["openai_api"]["from_probe"] is False


def test_series_break_marks_the_change_on_both_engines():
    marked = {str(surface) for day, surface, _note in SERIES_BREAKS if day == "2027-01-01"}
    assert marked == {"openai_api", "perplexity_api"}
    note = next(n for d, s, n in SERIES_BREAKS
                if d == "2027-01-01" and s == SurfaceCode.openai_api)
    assert "forced" in note


def test_forceable_engines_match_the_worker_registry():
    from api.plans import FORCED_SEARCH_SURFACES
    from worker.jobs import A_ADAPTERS

    assert FORCED_SEARCH_SURFACES == {s for s, a in A_ADAPTERS.items() if a.forces_search}
