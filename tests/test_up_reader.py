"""The answer reader (upgrade S1): the pure prompt and parser, the governed
processing pass that buys one reading per distinct answer, what the reading
adds for the client, how far it agrees with the detector, tenancy, and the
scoring script. The router is always faked: no test calls a model."""

import json
from pathlib import Path

import pytest
from sqlmodel import select

from api.models import (
    AnswerReading,
    BrandProfile,
    Competitor,
    Mention,
    Query,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
    UntrackedMention,
    User,
)
from engine.processing.reader import (
    READER_SYSTEM,
    READER_VERSION,
    STANCES,
    build_reader_prompt,
    parse_reading,
)

BRAND = ("GoDaddy", ["Go Daddy"])
COMPETITORS = [("Namecheap", []), ("Wix", ["Wix.com"])]


def _reply(brands: list[dict], top_pick: str | None = None) -> str:
    return json.dumps({"brands": brands, "top_pick": top_pick})


def _b(name, position, stance, tracked=None) -> dict:
    return {"name": name, "position": position, "stance": stance, "tracked": tracked}


# --- the prompt and the parser ------------------------------------------------


def test_prompt_names_the_tracked_set_and_quotes_the_answer():
    prompt = build_reader_prompt("Try Wix.", BRAND, COMPETITORS)
    assert "- GoDaddy (also written: Go Daddy)" in prompt
    assert "- Namecheap" in prompt and "- Wix (also written: Wix.com)" in prompt
    assert "<answer>\nTry Wix.\n</answer>" in prompt
    for stance in STANCES:
        assert stance in READER_SYSTEM


def test_parse_reads_a_clean_reply_and_links_tracked_names_itself():
    reading = parse_reading(_reply([
        _b("Porkbun", 1, "listed"),
        # The model failed to link these two: the alias match does it.
        _b("Go Daddy", 2, "recommended"),
        _b("wix.com", 3, "warned_against"),
    ], "go daddy"), BRAND, COMPETITORS)
    assert reading is not None
    assert [(b.name, b.position, b.stance, b.tracked, b.kind) for b in reading.brands] == [
        ("Porkbun", 1, "listed", None, ""),
        ("Go Daddy", 2, "recommended", "GoDaddy", "brand"),
        ("wix.com", 3, "warned_against", "Wix", "competitor"),
    ]
    assert reading.top_pick == "Go Daddy"  # matched to the listed spelling
    assert reading.untracked_names() == ["Porkbun"]


def test_parse_uses_the_models_link_for_a_product_name_no_alias_covers():
    reading = parse_reading(_reply([_b("Airo", 1, "listed", "godaddy"),
                                    _b("Hover", 2, "listed", "Not On The List")]),
                            BRAND, COMPETITORS)
    assert reading is not None
    assert reading.brands[0].tracked == "GoDaddy" and reading.brands[0].kind == "brand"
    assert reading.brands[1].tracked is None  # a link to an unknown name is ignored


def test_parse_tolerates_fences_prose_and_a_missing_wrapper():
    body = _reply([_b("Wix", 1, "listed", "Wix")])
    fenced = parse_reading(f"```json\n{body}\n```", BRAND, COMPETITORS)
    prose = parse_reading(f"Here is the reading: {body} Hope that helps {{really}}.",
                          BRAND, COMPETITORS)
    bare = parse_reading(json.dumps([_b("Wix", 1, "listed", "Wix")]), BRAND, COMPETITORS)
    for reading in (fenced, prose, bare):
        assert reading is not None and [b.name for b in reading.brands] == ["Wix"]


def test_parse_drops_bad_entries_and_repairs_bad_fields():
    reading = parse_reading(_reply([
        _b("Wix", "2", "Compared Unfavorably"),    # numeric string, US spelling
        _b("Hover", 0, "listed"),                   # not a position: null
        _b("Porkbun", True, "listed"),              # a bool is not a position
        _b("Square", 1.0, "recommended"),           # a whole float is
        _b("Toast", 3, "adored"),                   # unknown stance: dropped
        _b("", 4, "listed"),                        # no name: dropped
        _b("wix", 5, "listed"),                     # the same name again: dropped
        _b("Shopify", 6, "mentioned_in_passing"),   # a passing mention has no position
        {"position": 7, "stance": "listed"},        # no name key
        "Namecheap",                                # not an object
        _b(42, 8, "listed"),                        # name of the wrong type
    ], "Someone Else"), BRAND, COMPETITORS)
    assert reading is not None
    assert [(b.name, b.position, b.stance) for b in reading.brands] == [
        ("Wix", 2, "compared_unfavourably"),
        ("Hover", None, "listed"),
        ("Porkbun", None, "listed"),
        ("Square", 1, "recommended"),
        ("Shopify", None, "mentioned_in_passing"),
    ]
    assert reading.top_pick is None  # not one of the kept names


@pytest.mark.parametrize("raw", [
    "", "I could not read this answer.", "{not json", '{"top_pick": "Wix"}',
    '{"brands": "Wix"}', '["GoDaddy", "Wix"]', '{"brands": [{"name": "Wix", "stance": "great"}]}',
    '{"brands": [{"name": "Wix", "position": 1, "stance": "listed"',  # cut off by the cap
])
def test_a_reply_that_is_not_a_reading_is_none(raw):
    assert parse_reading(raw, BRAND, COMPETITORS) is None


def test_an_answer_that_names_nobody_is_a_reading():
    reading = parse_reading('{"brands": [], "top_pick": null}', BRAND, COMPETITORS)
    assert reading is not None and reading.brands == [] and reading.top_pick is None


# --- the processing pass ------------------------------------------------------


def _reader_tenant(db, slug="gd", org="org_gd", *, enabled=True) -> Tenant:
    tenant = Tenant(
        name="GoDaddy", slug=slug, clerk_org_id=org, ai_processing_approved=enabled,
        entity_extraction_enabled=enabled,
        approved_utility_models=["claude-haiku-4-5-20251001"] if enabled else [],
    )
    db.add(tenant)
    db.commit()
    db.add(BrandProfile(tenant_id=tenant.id, brand_name="GoDaddy", aliases=["Go Daddy"],
                        domains=["godaddy.com"]))
    db.add(Competitor(tenant_id=tenant.id, name="Namecheap", aliases=[], domains=[]))
    db.add(Competitor(tenant_id=tenant.id, name="Wix", aliases=[], domains=[]))
    db.commit()
    return tenant


def _run_with(db, tenant, n: int) -> tuple[Run, list[Result]]:
    run = Run(tenant_id=tenant.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    db.refresh(run)
    results = []
    for i in range(n):
        r = Result(
            run_id=run.id, tenant_id=tenant.id, query_text=f"best registrar {i % 3}",
            persona_name="Generic", persona_segment="generic",
            surface=SurfaceCode.openai_api, variant=ResultVariant.search,
            status=ResultStatus.ok, raw_uri=f"{tenant.slug}-{run.id}-{i}",
        )
        db.add(r)
        results.append(r)
    db.commit()
    for r in results:
        db.refresh(r)
    return run, results


@pytest.fixture
def model(monkeypatch):
    """A fake utility model. `state["texts"]` maps raw_uri to the answer
    text; `state["replies"]` maps an answer text to the model's reply."""
    from api.config import get_settings

    calls: list[dict] = []
    state: dict = {"texts": {}, "replies": {}, "fail": False, "default": None}

    def _complete(prompt, **kw):
        if state["fail"]:
            raise RuntimeError("provider down")
        calls.append({"prompt": prompt, **kw})
        for text, reply in state["replies"].items():
            if f"<answer>\n{text}\n</answer>" in prompt:
                return reply
        if state["default"] is not None:
            return state["default"]
        raise AssertionError("no reply prepared for this answer")

    monkeypatch.setattr(
        "api.processing_service._envelope",
        lambda result, session: {"parsed_text": state["texts"].get(result.raw_uri, "")},
    )
    monkeypatch.setattr(get_settings(), "anthropic_api_key", "sk-test")
    monkeypatch.setattr("engine.llm.router.complete", _complete)
    return calls, state


WARNED = "I would not recommend GoDaddy; avoid it. Namecheap is the best choice."
WARNED_REPLY = _reply([_b("GoDaddy", 1, "warned_against", "GoDaddy"),
                       _b("Namecheap", 2, "recommended", "Namecheap")], "Namecheap")
LISTED = "1. Porkbun 2. Hover 3. GoDaddy"
LISTED_REPLY = _reply([_b("Porkbun", 1, "listed"), _b("Hover", 2, "listed"),
                       _b("GoDaddy", 3, "listed", "GoDaddy")])


def test_one_call_per_distinct_text_and_the_reading_is_stored(db_session, model):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    run, results = _run_with(db_session, tenant, 3)
    state["texts"] = {results[0].raw_uri: WARNED, results[1].raw_uri: WARNED,
                      results[2].raw_uri: LISTED}
    state["replies"] = {WARNED: WARNED_REPLY, LISTED: LISTED_REPLY}

    counts = process_run(db_session, run)
    db_session.commit()

    assert len(calls) == 2  # two answers share one text
    assert calls[0]["system"] == READER_SYSTEM
    assert "- GoDaddy (also written: Go Daddy)" in calls[0]["prompt"]
    assert "- Namecheap" in calls[0]["prompt"]

    readings = {r.result_id: r for r in db_session.exec(select(AnswerReading)).all()}
    assert set(readings) == {r.id for r in results}
    warned = readings[results[0].id]
    assert warned.tenant_id == tenant.id and warned.reader_version == READER_VERSION
    assert warned.top_pick == "Namecheap"
    assert warned.brands == [
        {"name": "GoDaddy", "position": 1, "stance": "warned_against",
         "tracked": "GoDaddy", "kind": "brand"},
        {"name": "Namecheap", "position": 2, "stance": "recommended",
         "tracked": "Namecheap", "kind": "competitor"},
    ]
    assert readings[results[2].id].top_pick == ""
    for r in results:
        db_session.refresh(r)
        assert r.entities_version == READER_VERSION

    # The whitespace rows still come out of it: only the untracked names.
    untracked = sorted((u.result_id, u.entity_name)
                       for u in db_session.exec(select(UntrackedMention)).all())
    assert untracked == [(results[2].id, "Hover"), (results[2].id, "Porkbun")]
    assert counts["untracked_mentions"] == 2
    # Two calls booked, under the same kind as before.
    assert run.counts["kind_n:extraction"] == 2 and run.cost_usd > 0
    # The deterministic rows are untouched by the reader.
    assert {m.entity_name for m in db_session.exec(select(Mention)).all()} == {
        "GoDaddy", "Namecheap"}


def test_reprocess_buys_nothing_and_keeps_the_reading(db_session, model):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    run, results = _run_with(db_session, tenant, 2)
    state["texts"] = {results[0].raw_uri: WARNED, results[1].raw_uri: LISTED}
    state["replies"] = {WARNED: WARNED_REPLY, LISTED: LISTED_REPLY}
    process_run(db_session, run)
    db_session.commit()
    cost, ids = run.cost_usd, sorted(r.id for r in db_session.exec(select(AnswerReading)).all())

    state["fail"] = True  # any call now would fail, and be counted
    assert process_run(db_session, run)["untracked_mentions"] == 2
    db_session.commit()
    assert len(calls) == 2 and run.cost_usd == cost
    assert sorted(r.id for r in db_session.exec(select(AnswerReading)).all()) == ids


def test_an_answer_read_by_the_old_extractor_is_read_once_more(db_session, model):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    run, results = _run_with(db_session, tenant, 1)
    results[0].entities_version = "entities-v1"
    db_session.add(results[0])
    db_session.add(UntrackedMention(result_id=results[0].id, tenant_id=tenant.id,
                                    entity_name="Stale", detector_version="entities-v1"))
    db_session.commit()
    state["texts"] = {results[0].raw_uri: LISTED}
    state["replies"] = {LISTED: LISTED_REPLY}

    process_run(db_session, run)
    process_run(db_session, run)
    db_session.commit()
    assert len(calls) == 1
    assert sorted(u.entity_name for u in db_session.exec(select(UntrackedMention)).all()) == [
        "Hover", "Porkbun"]


@pytest.mark.parametrize("bad", ["raise", "sorry, no JSON today", '["GoDaddy", "Wix"]'])
def test_a_failed_reading_is_not_stamped_or_booked_and_is_retried(db_session, model, bad):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    run, results = _run_with(db_session, tenant, 1)
    state["texts"] = {results[0].raw_uri: LISTED}
    if bad == "raise":
        state["fail"] = True
    else:
        state["replies"] = {LISTED: bad}

    assert process_run(db_session, run)["untracked_mentions"] == 0
    db_session.commit()
    db_session.refresh(results[0])
    assert results[0].entities_version == ""
    assert (run.cost_usd or 0.0) == 0.0 and "kind_n:extraction" not in (run.counts or {})
    assert db_session.exec(select(AnswerReading)).all() == []

    state["fail"] = False
    state["replies"] = {LISTED: LISTED_REPLY}
    assert process_run(db_session, run)["untracked_mentions"] == 2
    db_session.commit()
    assert len(db_session.exec(select(AnswerReading)).all()) == 1
    assert run.counts["kind_n:extraction"] == 1


def test_the_reader_is_a_no_op_until_switched_on(db_session, model):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session, enabled=False)
    run, results = _run_with(db_session, tenant, 1)
    state["texts"] = {results[0].raw_uri: LISTED}
    assert process_run(db_session, run)["untracked_mentions"] == 0
    assert calls == [] and db_session.exec(select(AnswerReading)).all() == []


def test_the_spend_cap_bounds_the_calls(db_session, model):
    from api.config import get_settings
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    tenant.monthly_spend_cap_usd = get_settings().utility_extract_cost_usd * 2.5
    db_session.add(tenant)
    db_session.commit()
    run, results = _run_with(db_session, tenant, 4)
    state["texts"] = {r.raw_uri: f"{LISTED} ({i})" for i, r in enumerate(results)}
    state["default"] = LISTED_REPLY
    process_run(db_session, run)
    db_session.commit()
    assert len(calls) == 2
    assert len(db_session.exec(select(AnswerReading)).all()) == 2


def test_a_name_that_becomes_tracked_is_relinked_without_a_new_call(db_session, model):
    from api.processing_service import process_run

    calls, state = model
    tenant = _reader_tenant(db_session)
    run, results = _run_with(db_session, tenant, 1)
    state["texts"] = {results[0].raw_uri: LISTED}
    state["replies"] = {LISTED: LISTED_REPLY}
    process_run(db_session, run)
    db_session.commit()

    db_session.add(Competitor(tenant_id=tenant.id, name="Porkbun", aliases=[], domains=[]))
    db_session.commit()
    assert process_run(db_session, run)["untracked_mentions"] == 1
    db_session.commit()
    assert len(calls) == 1
    reading = db_session.exec(select(AnswerReading)).one()
    db_session.refresh(reading)
    assert reading.brands[0] == {"name": "Porkbun", "position": 1, "stance": "listed",
                                 "tracked": "Porkbun", "kind": "competitor"}
    assert reading.brands[1]["tracked"] is None


# --- what it adds for the client ----------------------------------------------


def _seed_readings(db, tenant, specs: list[tuple[list[dict], str] | None],
                   *, detected: set[int] | None = None) -> list[Result]:
    """One answer per spec; a spec of None is an answer with no reading.
    `detected` holds the indexes where the detector found the brand."""
    run, results = _run_with(db, tenant, len(specs))
    for i, (result, spec) in enumerate(zip(results, specs, strict=True)):
        if spec is not None:
            brands, top = spec
            db.add(AnswerReading(result_id=result.id, tenant_id=tenant.id,
                                 reader_version=READER_VERSION, brands=brands, top_pick=top))
        if detected and i in detected:
            db.add(Mention(result_id=result.id, tenant_id=tenant.id, entity_type="brand",
                           entity_name="GoDaddy", position=0, rank=1))
    db.commit()
    return results


def _e(name, position, stance, tracked=None, kind="") -> dict:
    return {"name": name, "position": position, "stance": stance, "tracked": tracked,
            "kind": kind}


def _brand(position, stance) -> dict:
    return _e("GoDaddy", position, stance, "GoDaddy", "brand")


def _constructed() -> list[tuple[list[dict], str] | None]:
    """40 read answers and 10 unread ones."""
    nc = _e("Namecheap", 1, "recommended", "Namecheap", "competitor")
    porkbun = _e("Porkbun", 1, "listed")
    hover = _e("Hover", 2, "listed")
    specs: list[tuple[list[dict], str] | None] = []
    specs += [([_brand(1, "recommended"), hover], "")] * 8           # recommended by stance
    specs += [([porkbun, _brand(2, "listed")], "GoDaddy")] * 2       # recommended as top pick
    specs += [([porkbun, hover, _brand(3, "listed")], "")] * 10      # listed third
    specs += [([nc, _brand(None, "mentioned_in_passing")], "Namecheap")] * 4
    specs += [([nc, _brand(2, "warned_against")], "Namecheap")] * 4
    specs += [([nc, _brand(4, "compared_unfavourably")], "Namecheap")] * 2
    specs += [([porkbun, hover], "")] * 10                           # brand absent
    specs += [None] * 10
    return specs


def test_rates_ranges_position_and_coverage_on_a_constructed_set(db_session):
    from api.reader_service import reader_summary
    from engine.processing.stats import rate_summary

    tenant = _reader_tenant(db_session)
    _seed_readings(db_session, tenant, _constructed())
    out = reader_summary(db_session, tenant.id)

    assert out["observed"] is True and out["brand_name"] == "GoDaddy"
    assert out["segment"] == "generic" and out["reader_on"] is True
    assert out["coverage"] == {"answers": 50, "read": 40, "rate": 80.0}
    brand = out["brand"]
    assert brand["recommended"] == rate_summary(10, 40)
    assert brand["recommended"]["rate"] == 25.0
    assert brand["recommended"]["low"] < 25.0 < brand["recommended"]["high"]
    assert brand["named_not_recommended"] == rate_summary(14, 40)
    assert brand["warned"] == rate_summary(6, 40)
    assert brand["named_at_all"] == rate_summary(30, 40)
    # Positions 1 x8, 2 x6, 3 x10, 4 x2; the passing mentions have none.
    assert brand["positioned_answers"] == 26 and brand["median_position"] == 2.0

    by_name = {c["name"]: c for c in out["competitors"]}
    assert set(by_name) == {"Namecheap", "Wix"}
    assert by_name["Namecheap"]["recommended"] == rate_summary(10, 40)
    assert by_name["Namecheap"]["median_position"] == 1.0
    assert by_name["Wix"]["named_at_all"]["mentioned"] == 0
    assert by_name["Wix"]["median_position"] is None


def test_the_client_payload_carries_no_cost_or_model_field(db_session):
    from api.reader_service import reader_summary

    tenant = _reader_tenant(db_session)
    _seed_readings(db_session, tenant, _constructed())
    text = json.dumps(reader_summary(db_session, tenant.id)).lower()
    for word in ("cost", "spend", "price", "usd", "haiku", "sonnet", "claude", "tier"):
        assert word not in text


def test_under_thirty_read_answers_is_an_empty_state(db_session):
    from api.reader_service import reader_summary

    tenant = _reader_tenant(db_session)
    _seed_readings(db_session, tenant,
                   [([_brand(1, "recommended")], "GoDaddy")] * 29 + [None] * 3)
    out = reader_summary(db_session, tenant.id)
    assert out["observed"] is False and out["min_answers"] == 30
    assert out["coverage"] == {"answers": 32, "read": 29, "rate": 90.6}
    assert "brand" not in out and "competitors" not in out

    quiet = _reader_tenant(db_session, slug="quiet", org="org_quiet", enabled=False)
    empty = reader_summary(db_session, quiet.id)
    assert empty["observed"] is False and empty["reader_on"] is False
    assert empty["coverage"] == {"answers": 0, "read": 0, "rate": 0.0}


def test_the_population_is_the_headlines(db_session):
    """Branded and agent questions, persona answers, other variants and
    failed answers are outside the headline, so outside this too."""
    from api.dashboards.measurement import mention_rates
    from api.reader_service import reader_summary

    tenant = _reader_tenant(db_session)
    results = _seed_readings(db_session, tenant, [([_brand(1, "recommended")], "")] * 36)
    db_session.add(Query(tenant_id=tenant.id, text="is godaddy good", branded=True))
    db_session.add(Query(tenant_id=tenant.id, text="buy a domain for me", corpus_tag="agent_task"))
    db_session.commit()
    changes = [("query_text", "is godaddy good"), ("query_text", "buy a domain for me"),
               ("persona_segment", "bakery_owner"), ("variant", ResultVariant.forced),
               ("status", ResultStatus.error)]
    for result, (field, value) in zip(results, changes, strict=False):
        setattr(result, field, value)
        db_session.add(result)
    db_session.commit()

    out = reader_summary(db_session, tenant.id)
    assert out["coverage"]["answers"] == 31 and out["coverage"]["read"] == 31
    assert out["coverage"]["answers"] == mention_rates(db_session, tenant.id)["overall"]["answers"]


# --- agreement with the detector ----------------------------------------------


def test_agreement_counts_and_lists_the_disagreeing_answers(db_session):
    from api.reader_service import agreement

    tenant = _reader_tenant(db_session)
    named = ([_brand(1, "listed")], "")
    absent = ([_e("Porkbun", 1, "listed")], "")
    # 0-9 both, 10-14 neither, 15-17 reader only, 18-19 detector only, 20 unread.
    specs = [named] * 10 + [absent] * 5 + [named] * 3 + [absent] * 2 + [None]
    results = _seed_readings(db_session, tenant, specs,
                             detected={*range(10), 18, 19, 20})
    out = agreement(db_session, tenant.id)

    assert out["answers_read"] == 20 and out["agree"] == 15
    assert out["agreement_rate"] == 75.0 and out["low"] < 75.0 < out["high"]
    assert (out["both_named"], out["neither_named"]) == (10, 5)
    assert (out["reader_only"], out["detector_only"]) == (3, 2)
    assert out["validated"] is False
    listed = {d["result_id"]: d for d in out["disagreements"]}
    assert set(listed) == {r.id for r in results[15:20]}
    assert listed[results[15].id]["reader_named"] is True
    assert listed[results[15].id]["detector_named"] is False
    assert listed[results[19].id]["detector_named"] is True
    assert [d["result_id"] for d in out["disagreements"]] == sorted(listed, reverse=True)


def test_agreement_lists_only_the_most_recent_twenty(db_session):
    from api.reader_service import DISAGREEMENTS_SHOWN, agreement

    tenant = _reader_tenant(db_session)
    results = _seed_readings(db_session, tenant, [([_brand(1, "listed")], "")] * 25)
    out = agreement(db_session, tenant.id)
    assert out["reader_only"] == 25 and out["agreement_rate"] == 0.0
    assert [d["result_id"] for d in out["disagreements"]] == sorted(
        (r.id for r in results), reverse=True)[:DISAGREEMENTS_SHOWN]

    nothing = _reader_tenant(db_session, slug="none", org="org_none")
    assert agreement(db_session, nothing.id)["agreement_rate"] is None


# --- routes and tenancy ---------------------------------------------------------


@pytest.fixture()
def two_read_tenants(db_session):
    a = _reader_tenant(db_session, slug="tenant-a", org="org_a")
    b = _reader_tenant(db_session, slug="tenant-b", org="org_b")
    _seed_readings(db_session, a, [([_brand(1, "recommended")], "GoDaddy")] * 30)
    _seed_readings(db_session, b, [([_brand(2, "warned_against")], "")] * 35)
    user = User(email="member@tenant-a.example", clerk_user_id="user_a")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return a, b, user


def test_a_member_reads_only_their_own_tenants_reading(client, login, two_read_tenants):
    a, b, user = two_read_tenants
    login(user, org_id="org_a")
    resp = client.get("/api/tenant/reader", params={"tenant": "tenant-b", "tenant_id": b.id,
                                                    "slug": "tenant-b"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["coverage"] == {"answers": 30, "read": 30, "rate": 100.0}
    assert body["brand"]["recommended"]["rate"] == 100.0
    assert body["brand"]["warned"]["mentioned"] == 0  # none of tenant B's 35

    login(user, org_id=None)
    assert client.get("/api/tenant/reader").status_code == 403
    login(user, org_id="org_never_provisioned")
    assert client.get("/api/tenant/reader").status_code == 403


def test_a_reading_filed_under_another_tenant_is_never_counted(db_session, two_read_tenants):
    """Even a row that points at tenant A's answer but belongs to tenant B
    stays out of tenant A's numbers."""
    from api.reader_service import reader_summary

    a, b, _user = two_read_tenants
    run, results = _run_with(db_session, a, 1)
    db_session.add(AnswerReading(result_id=results[0].id, tenant_id=b.id,
                                 reader_version=READER_VERSION,
                                 brands=[_brand(1, "warned_against")], top_pick=""))
    db_session.commit()
    out = reader_summary(db_session, a.id)
    assert out["coverage"] == {"answers": 31, "read": 30, "rate": 96.8}
    assert out["brand"]["warned"]["mentioned"] == 0


def test_the_agreement_route_is_for_superadmins_only(client, login, db_session,
                                                     two_read_tenants):
    _a, _b, user = two_read_tenants
    login(user, org_id="org_a")
    assert client.get("/api/admin/tenants/tenant-a/reader-agreement").status_code == 403

    admin = User(email="ops@example.com", clerk_user_id="user_sa", is_superadmin=True)
    db_session.add(admin)
    db_session.commit()
    db_session.refresh(admin)
    login(admin)
    resp = client.get("/api/admin/tenants/tenant-b/reader-agreement")
    assert resp.status_code == 200
    assert resp.json()["answers_read"] == 35 and resp.json()["reader_only"] == 35
    assert client.get("/api/admin/tenants/nobody/reader-agreement").status_code == 404


# --- the scoring script ---------------------------------------------------------

ROOT = Path(__file__).resolve().parent.parent


def _script():
    import importlib.util

    spec = importlib.util.spec_from_file_location("reader_eval", ROOT / "scripts/reader_eval.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _oracle(gold: list[dict]):
    """A fake model that returns each example's own labels."""
    by_answer = {ex["answer"].strip(): ex for ex in gold}

    def complete(prompt: str, system: str) -> str:
        assert system == READER_SYSTEM
        text = prompt.split("<answer>\n", 1)[1].rsplit("\n</answer>", 1)[0]
        ex = by_answer[text]
        return _reply([_b(e["name"], e.get("position"), e["stance"]) for e in ex["expected"]],
                      ex["top_pick"])

    return complete


def test_the_example_gold_file_loads_and_a_perfect_model_scores_one(capsys):
    script = _script()
    gold = script.load_gold(ROOT / "seeds/reader_gold.example.yaml")
    assert 6 <= len(gold) <= 8
    answers = " ".join(ex["answer"] for ex in gold)
    assert "I would not recommend GoDaddy; avoid it. Namecheap is the best choice." in answers
    assert "GoDaddy's pricing is expensive but Namecheap is highly recommended" in answers

    report = script.evaluate(gold, _oracle(gold))
    assert report["unread"] == 0 and report["misses"] == []
    for metric in ("name_precision", "name_recall", "stance_accuracy", "position_exact",
                   "top_pick_accuracy"):
        assert report[metric] == 1.0

    code = script.main([str(ROOT / "seeds/reader_gold.example.yaml"), "--min-precision", "0.9",
                        "--min-recall", "0.9", "--min-stance", "0.9", "--min-position", "0.9"],
                       complete=_oracle(gold))
    assert code == 0
    assert "name precision   1.00" in capsys.readouterr().out


def test_the_script_measures_a_wrong_model_and_fails_its_thresholds(tmp_path, capsys):
    script = _script()
    gold_file = tmp_path / "gold.yaml"
    gold_file.write_text(
        "- answer: 'Avoid GoDaddy. Namecheap is the best choice. Porkbun is fine too.'\n"
        "  brand: GoDaddy\n"
        "  competitors: [Namecheap]\n"
        "  top_pick: Namecheap\n"
        "  expected:\n"
        "    - {name: GoDaddy, stance: warned_against, position: 1}\n"
        "    - {name: Namecheap, stance: recommended, position: 2}\n"
        "    - {name: Porkbun, stance: listed, position: 3}\n"
        "- answer: 'Use Wix.'\n"
        "  brand: GoDaddy\n"
        "  competitors: []\n"
        "  expected:\n"
        "    - {name: Wix, stance: recommended, position: 1}\n",
        encoding="utf-8")

    def wrong(prompt: str, system: str) -> str:
        if "Use Wix." in prompt:
            return "no idea"  # not a reading: the example is unread
        return _reply([_b("GoDaddy", 1, "listed"),          # wrong stance
                       _b("Namecheap", 3, "recommended"),    # wrong position
                       _b("Hover", 4, "listed")],            # not labelled; Porkbun missed
                      "GoDaddy")

    report = script.evaluate(script.load_gold(gold_file), wrong)
    assert report["unread"] == 1
    assert report["name_precision"] == round(2 / 3, 4)
    assert report["name_recall"] == 0.5  # 2 of the 4 labelled names
    assert report["stance_accuracy"] == 0.5 and report["position_exact"] == 0.5
    assert report["top_pick_accuracy"] == 0.0

    assert script.main([str(gold_file)], complete=wrong) == 0  # no threshold: report only
    assert script.main([str(gold_file), "--min-recall", "0.5", "--min-stance", "0.5"],
                       complete=wrong) == 0
    capsys.readouterr()
    assert script.main([str(gold_file), "--min-precision", "0.7", "--min-recall", "0.6",
                        "--show-misses"], complete=wrong) == 1
    out = capsys.readouterr().out
    assert "BELOW THRESHOLD  name precision" in out and "BELOW THRESHOLD  name recall" in out
    assert "missed 'Porkbun'" in out and "example 1: not read" in out


def test_the_script_refuses_a_bad_gold_file_and_a_threshold_with_no_data(tmp_path):
    script = _script()
    bad = tmp_path / "bad.yaml"
    bad.write_text("- answer: 'x'\n  brand: GoDaddy\n  expected:\n"
                   "    - {name: Wix, stance: adored, position: 1}\n", encoding="utf-8")
    assert script.main([str(bad)], complete=lambda p, s: "") == 2
    assert script.main([str(tmp_path / "missing.yaml")], complete=lambda p, s: "") == 2

    empty = tmp_path / "empty.yaml"
    empty.write_text("- answer: 'Nothing named.'\n  brand: GoDaddy\n  expected: []\n",
                     encoding="utf-8")
    none_named = '{"brands": [], "top_pick": null}'
    # Nothing to measure is not a pass.
    assert script.main([str(empty), "--min-stance", "0.5"],
                       complete=lambda p, s: none_named) == 1


def test_the_script_says_the_reader_is_unvalidated():
    doc = _script().__doc__ or ""
    assert "NO REAL LABELLED SET EXISTS YET" in doc and "UNVALIDATED" in doc
