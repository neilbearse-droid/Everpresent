"""Pre-flight test for content (upgrade S5): the pure prompt, parsing and
scoring logic, the request-side checks and limits, and the worker job with
fake `retrieve` functions and a fake page fetcher. Nothing touches a network."""

import itertools
import math
import re
from datetime import timedelta

import pytest
from sqlmodel import select

from api.config import get_settings
from api.models import (
    BrandProfile,
    Citation,
    ContentDraft,
    PreflightTest,
    Query,
    Result,
    Run,
    SpendEntry,
    Tenant,
    TenantSurface,
    User,
    utcnow,
)
from engine import preflight as pf
from engine.retrievers.openai_api import BilledFailure, ParsedResponse, RetrievalOutcome

QUESTION = "how much is a website"
RIVAL_URLS = [f"https://rival{i}.example/guide" for i in range(1, 6)]
DRAFT_TEXT = "Northpeak sites cost $12 a month, all in. " * 12
PAGE_TEXT = "A site costs between $5 and $40 a month depending on the host. " * 10


# ---- pure logic: order, prompt, truncation ---------------------------------

def test_order_is_seeded_and_differs_by_trial():
    rivals = ["r0", "r1", "r2", "r3"]
    first = [pf.trial_order(7, t, rivals) for t in range(pf.TRIALS_PER_ARM)]
    again = [pf.trial_order(7, t, rivals) for t in range(pf.TRIALS_PER_ARM)]
    assert first == again  # same seed, same orders
    assert len({tuple(o) for o in first}) == pf.TRIALS_PER_ARM  # a new order each trial
    assert [pf.trial_order(8, t, rivals) for t in range(4)] != first
    for order in first:
        assert sorted(order) == sorted([*rivals, pf.CLIENT])


@pytest.mark.parametrize("n_rivals", [2, 3, 4])
def test_the_clients_position_is_balanced(n_rivals):
    rivals = [f"r{i}" for i in range(n_rivals)]
    n_docs = n_rivals + 1
    for seed in range(20):
        # Over as many trials as there are documents, every position once.
        positions = [pf.trial_order(seed, t, rivals).index(pf.CLIENT) for t in range(n_docs)]
        assert sorted(positions) == list(range(n_docs))
        # Within the default trial count no position is used more than one
        # time above any other.
        used = [pf.trial_order(seed, t, rivals).index(pf.CLIENT)
                for t in range(pf.TRIALS_PER_ARM)]
        counts = [used.count(p) for p in range(n_docs)]
        assert max(counts) - min(counts) <= 1


def test_prompt_never_marks_the_clients_document():
    rivals = {"r0": "Rival zero text about hosting.", "r1": "Rival one text about prices."}
    mine = "Northpeak answer text that is ours."
    for trial in range(4):
        order = pf.trial_order(3, trial, list(rivals))
        prompt = pf.trial_prompt(QUESTION, mine, rivals, order)
        assert f"Question: {QUESTION}" in prompt
        # The client's text sits under the number its position gives it.
        number = order.index(pf.CLIENT) + 1
        assert f"[Document {number}]\n{mine}\n[End of document {number}]" in prompt
        # Nothing tells it apart: no owner word, no URL, and every document
        # is introduced the same way.
        lowered = prompt.lower()
        for word in ("your", "client", "draft", "ours:", "http", "candidate", "brand"):
            assert word not in lowered.replace(mine.lower(), ""), word
        assert re.findall(r"^\[Document \d\]$", prompt, flags=re.M) == [
            "[Document 1]", "[Document 2]", "[Document 3]"]
    assert "web" not in pf.build_prompt("q", ["a"]).lower()  # no invitation to search


def test_every_document_is_cut_to_the_same_budget():
    long_text = "word " * 5000  # 25,000 characters
    assert len(pf.clip(long_text)) <= pf.DOC_CHAR_BUDGET
    assert pf.clip("short") == "short"
    # One unbroken token cannot shrink a document to nothing.
    assert len(pf.clip("x" * 20_000)) == pf.DOC_CHAR_BUDGET
    prompt = pf.build_prompt("q", [long_text, long_text])
    assert len(prompt) < 2 * pf.DOC_CHAR_BUDGET + 1000
    assert pf.estimated_prompt_chars("q", 2) >= len(prompt)


# ---- citation parsing ------------------------------------------------------

@pytest.mark.parametrize(("answer", "expected"), [
    ("Hosting is cheap [2]. Domains cost more [1].", [2, 1]),
    ("Both agree [1, 3] and again [3][1].", [1, 3]),
    ("A range [1-3] then [2].", [1, 2, 3]),
    ("See [Document 2] and [doc 4].", [2, 4]),
    ("See [Documents 1 and 3].", [1, 3]),
    ("Full-width brackets 【3】 count.", [3]),
    ("[2](https://x.example) is still document two.", [2]),
    ("In [2024] prices rose [9] and [0].", []),  # a year, and numbers we never gave
    ("No citations at all.", []),
    ("[see the second one] and [TODO] and [a-b].", []),
    ("Mixed [1; 2 & 4].", [1, 2, 4]),
    ("", []),
])
def test_citations_are_read_in_first_cited_order(answer, expected):
    assert pf.parse_citations(answer, 4) == expected


def test_citation_parsing_is_bounded_on_hostile_text():
    assert pf.parse_citations("[" * 50_000 + "1]" + "[1," * 20_000, 4) == [1]


def test_read_answer_maps_numbers_back_to_documents():
    order = ["r1", pf.CLIENT, "r0"]
    out = pf.read_answer("Rivals first [1], then Northpeak [2].", order, "Northpeak", [])
    assert out == {"cited": ["r1", pf.CLIENT], "client_cited": True, "client_rank": 2,
                   "client_position": 2, "named": True}
    missed = pf.read_answer("Only this [3].", order, "Northpeak", ["NP Hosting"])
    assert missed["client_cited"] is False and missed["client_rank"] is None
    assert missed["named"] is False


# ---- scoring ---------------------------------------------------------------

def _trial(engine, arm, cited, *, ok=True, named=False, skipped=False):
    base = {"engine": engine, "arm": arm, "ok": ok}
    if skipped:
        return {**base, "ok": False, "skipped": True}
    if not ok:
        return base
    return {**base, "cited": cited, "client_cited": pf.CLIENT in cited,
            "client_rank": cited.index(pf.CLIENT) + 1 if pf.CLIENT in cited else None,
            "named": named}


def test_scoring_reports_counts_per_engine_and_what_it_lost_to():
    trials = [
        _trial("openai_api", "draft", [pf.CLIENT, "r0"], named=True),
        _trial("openai_api", "draft", ["r0", pf.CLIENT]),
        _trial("openai_api", "draft", ["r0"]),
        _trial("openai_api", "draft", []),
        _trial("claude_api", "draft", ["r1", "r0", pf.CLIENT]),
        _trial("claude_api", "draft", [], ok=False),
        _trial("claude_api", "draft", [], skipped=True),
    ]
    summary = pf.summarize(trials, ["r0", "r1"])
    openai, claude = summary["engines"]
    assert openai["engine"] == "openai_api"
    assert openai["arms"]["draft"] == {
        "trials": 4, "failed": 0, "skipped": 0, "cited": 2, "cited_first": 1,
        "mean_rank": 1.5, "named": 1, "no_citations": 1}
    # A failed call and a call never made are not trials the text lost.
    assert claude["arms"]["draft"]["trials"] == 1
    assert claude["arms"]["draft"]["failed"] == 1 and claude["arms"]["draft"]["skipped"] == 1
    assert claude["arms"]["draft"]["mean_rank"] == 3.0
    assert summary["overall"]["draft"]["cited"] == 3 and summary["overall"]["draft"]["trials"] == 5
    assert summary["arms"] == ["draft"] and summary["comparison"] is None
    # The rival cited most comes first.
    assert [(r["key"], r["cited"], r["cited_first"], r["trials"]) for r in summary["rivals"]] \
        == [("r0", 4, 2, 5), ("r1", 1, 1, 5)]
    assert summary["caveat"] == pf.CAVEAT


def test_the_caveat_states_the_limit_and_claims_no_accuracy():
    low = pf.CAVEAT.lower()
    assert "simulation" in low and "not whether" in low and "retrieve" in low
    assert "28-day" in low
    for word in ("predict", "accura", "%", "proven to", "guarantee"):
        assert word not in low


def _fisher_two_sided(a, n1, c, n2):
    """Fisher's exact test by enumeration, for checking exact_p."""
    k = a + c

    def prob(x):
        return math.comb(n1, x) * math.comb(n2, k - x) / math.comb(n1 + n2, k)

    p_obs = prob(a)
    return sum(prob(x) for x in range(max(0, k - n2), min(n1, k) + 1)
               if prob(x) <= p_obs * (1 + 1e-9))


def test_exact_test_matches_fisher_on_one_stratum():
    assert pf.exact_p([(4, 4, 0, 4)]) == pytest.approx(2 / 70)
    assert pf.exact_p([(3, 4, 1, 4)]) == pytest.approx(34 / 70)
    for a, c in itertools.product(range(5), range(5)):
        expected = None if a + c in (0, 8) else _fisher_two_sided(a, 4, c, 4)
        got = pf.exact_p([(a, 4, c, 4)])
        assert got == (None if expected is None else pytest.approx(expected))
    # Nothing to compare: an arm with no trials.
    assert pf.exact_p([(2, 4, 0, 0)]) is None and pf.exact_p([]) is None


def test_exact_test_across_engines_matches_brute_force():
    tables = [(3, 4, 1, 4), (4, 4, 2, 4), (2, 3, 0, 4)]

    def stratum(n1, n2, k):
        return {x: math.comb(n1, x) * math.comb(n2, k - x) / math.comb(n1 + n2, k)
                for x in range(max(0, k - n2), min(n1, k) + 1)}

    dists = [stratum(n1, n2, a + c) for a, n1, c, n2 in tables]
    totals: dict[int, float] = {}
    for combo in itertools.product(*[d.items() for d in dists]):
        total = sum(x for x, _p in combo)
        totals[total] = totals.get(total, 0.0) + math.prod(p for _x, p in combo)
    p_obs = totals[sum(a for a, *_ in tables)]
    expected = sum(p for p in totals.values() if p <= p_obs * (1 + 1e-9))
    assert pf.exact_p(tables) == pytest.approx(expected)
    # A stratum that says nothing (all cited) changes nothing.
    assert pf.exact_p([*tables, (4, 4, 4, 4)]) == pytest.approx(expected)


def _ab(draft_cited, current_cited, engines=("openai_api",)):
    trials = []
    for engine in engines:
        for i in range(4):
            trials.append(_trial(engine, "draft", [pf.CLIENT] if i < draft_cited else ["r0"]))
            trials.append(_trial(engine, "current", [pf.CLIENT] if i < current_cited else ["r0"]))
    return pf.summarize(trials, ["r0", "r1"])["comparison"]


def test_ab_says_how_little_four_trials_show():
    # 3 of 4 against 1 of 4 on one engine looks like a win and is not one.
    cmp = _ab(3, 1)
    assert (cmp["draft_cited"], cmp["draft_trials"]) == (3, 4)
    assert (cmp["current_cited"], cmp["current_trials"]) == (1, 4)
    assert cmp["difference_pts"] == 50.0
    assert cmp["verdict"] == "no_clear_difference" and cmp["p_value"] > pf.ALPHA
    assert "3 of 4" in cmp["statement"] and "1 of 4" in cmp["statement"]
    assert "not enough to tell them apart" in cmp["statement"]
    # No difference at all: the same plain statement, no verdict.
    assert _ab(2, 2)["verdict"] == "no_clear_difference"
    assert _ab(0, 0)["p_value"] is None and _ab(0, 0)["verdict"] == "no_clear_difference"


def test_ab_gives_a_verdict_only_when_the_counts_support_one():
    sweep = _ab(4, 0)  # the most one engine's four trials can show
    assert sweep["verdict"] == "draft_cited_more" and sweep["p_value"] == pytest.approx(0.0286)
    assert _ab(0, 4)["verdict"] == "current_cited_more"
    # The same 3-of-4 against 1-of-4 on three engines is 9 of 12 against 3 of 12.
    three = _ab(3, 1, engines=("openai_api", "claude_api", "gemini_api"))
    assert three["draft_cited"] == 9 and three["current_cited"] == 3
    assert three["verdict"] == "draft_cited_more" and three["p_value"] < pf.ALPHA
    assert "simulation" in three["statement"]


def test_ab_with_an_arm_that_never_ran_compares_nothing():
    trials = [_trial("openai_api", "draft", [pf.CLIENT]),
              _trial("openai_api", "current", [], ok=False)]
    cmp = pf.summarize(trials, ["r0"])["comparison"]
    assert cmp["verdict"] == "no_clear_difference" and cmp["difference_pts"] is None
    assert "cannot be compared" in cmp["statement"]


# ---- service and job -------------------------------------------------------

@pytest.fixture()
def keys(monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "openai_api_key", "k-openai")
    monkeypatch.setattr(settings, "anthropic_api_key", "k-anthropic")
    monkeypatch.setattr(settings, "gemini_api_key", "")
    return settings


def _seed(db, slug="np", org="org_np", *, cited=5, cap=100.0,
          surfaces=("openai_api", "claude_api"), approved=True):
    tenant = Tenant(name="Northpeak", slug=slug, clerk_org_id=org,
                    approved_surfaces=list(surfaces), monthly_spend_cap_usd=cap,
                    ai_processing_approved=approved)
    db.add(tenant)
    db.commit()
    assert tenant.id is not None
    db.add(BrandProfile(tenant_id=tenant.id, brand_name="Northpeak",
                        domains=["northpeak.example"]))
    for code in surfaces:
        db.add(TenantSurface(tenant_id=tenant.id, code=code, enabled=True))
    query = Query(tenant_id=tenant.id, text=QUESTION)
    run = Run(tenant_id=tenant.id)
    db.add(query)
    db.add(run)
    db.commit()
    assert run.id is not None
    # rival1 is cited in 5 answers, rival2 in 4, ... ; the brand's own page
    # and a Google redirect are cited too and must never be picked.
    for n in range(5):
        result = Result(run_id=run.id, tenant_id=tenant.id, query_text=QUESTION,
                        persona_name="generic", surface="openai_api")
        db.add(result)
        db.commit()
        assert result.id is not None
        for i, url in enumerate(RIVAL_URLS[:cited]):
            if n < 5 - i:
                db.add(Citation(result_id=result.id, tenant_id=tenant.id, url=url,
                                domain=f"rival{i + 1}.example", source_category="other"))
                db.add(Citation(result_id=result.id, tenant_id=tenant.id, url=url + "#top",
                                domain=f"rival{i + 1}.example", source_category="other"))
        db.add(Citation(result_id=result.id, tenant_id=tenant.id,
                        url="https://www.northpeak.example/pricing",
                        domain="northpeak.example", source_category="brand"))
        db.add(Citation(result_id=result.id, tenant_id=tenant.id,
                        url="https://vertexaisearch.cloud.google.com/grounding-api-redirect/x",
                        domain="rival9.example", source_category="other"))
    db.commit()
    db.refresh(query)
    return tenant, query


def _fetcher(fail=()):
    seen = []

    def fetch(url):
        seen.append(url)
        if any(f in url for f in fail):
            return "", "HTTP 503"
        if "northpeak" in url:
            return "Our old pricing page, with plans and add-ons. " * 10, ""
        return f"{PAGE_TEXT} ({url})", ""

    fetch.seen = seen  # type: ignore[attr-defined]
    return fetch


def _retriever(calls, *, answer=None, fail=None):
    """A fake adapter `retrieve`. By default it cites the document that holds
    the client's draft text, and otherwise a rival's (never the old page), so
    "cited" is decided by the prompt it was given."""
    async def retrieve(persona_prompt, query_text, *, api_key, model, timeout_s,
                       web_search=True, force_search=False):
        calls.append({"persona": persona_prompt, "prompt": query_text, "model": model,
                      "web_search": web_search, "force_search": force_search, "key": api_key})
        if fail is not None:
            raise fail
        if answer is not None:
            text = answer
        else:
            blocks = re.findall(r"\[Document (\d)\]\n(.*?)\n\[End of document", query_text, re.S)
            mine = [n for n, body in blocks if "Northpeak sites cost" in body]
            other = [n for n, body in blocks if "old pricing page" not in body]
            text = (f"Northpeak is $12 a month [{mine[0]}]." if mine
                    else f"It varies [{other[0]}].")
        return RetrievalOutcome(
            payload={}, latency_ms=5,
            parsed=ParsedResponse(text=text, input_tokens=4000, output_tokens=200, model=model))
    return retrieve


@pytest.fixture()
def job(db_session, monkeypatch):
    monkeypatch.setattr("worker.preflight.get_engine", lambda: db_session.get_bind())

    def run(test_id, **kwargs):
        from worker.preflight import run_preflight

        run_preflight(test_id, **kwargs)
        db_session.expire_all()
        return db_session.get(PreflightTest, test_id)

    return run


def _keys(value) -> set[str]:
    """Every dict key at any depth of a payload."""
    if isinstance(value, dict):
        return set(value) | {k for v in value.values() for k in _keys(v)}
    if isinstance(value, list):
        return {k for v in value for k in _keys(v)}
    return set()


def _create(db, tenant, query, **kwargs):
    from api.preflight_service import create_test

    kwargs.setdefault("text", DRAFT_TEXT)
    return create_test(db, tenant, query_id=query.id, **kwargs)


def test_rivals_are_the_most_cited_outside_pages(db_session, keys):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    assert test.status == "queued" and test.question == QUESTION
    # Most cited first; the fragment duplicate counted once per answer; the
    # brand's own page and the redirect link never offered.
    assert [(r["url"], r["cited_answers"]) for r in test.rivals] == [
        (url, 5 - i) for i, url in enumerate(RIVAL_URLS)]
    assert all(r["loaded"] is None for r in test.rivals)


def test_old_citations_and_other_questions_do_not_count(db_session, keys):
    from api.preflight_service import PreflightUnavailable, rival_candidates

    tenant, query = _seed(db_session)
    assert rival_candidates(db_session, tenant.id, "another question", []) == []
    later = utcnow() + timedelta(days=29)
    assert rival_candidates(db_session, tenant.id, QUESTION, [], now=later) == []
    other = Query(tenant_id=tenant.id, text="another question")
    db_session.add(other)
    db_session.commit()
    with pytest.raises(PreflightUnavailable, match="at least 2"):
        _create(db_session, tenant, other)


def test_fewer_than_two_rivals_refuses_and_says_why(db_session, keys):
    from api.preflight_service import PreflightUnavailable

    tenant, query = _seed(db_session, cited=1)
    with pytest.raises(PreflightUnavailable) as exc:
        _create(db_session, tenant, query)
    assert "cited 1 outside page" in str(exc.value) and "at least 2" in str(exc.value)
    assert db_session.exec(select(PreflightTest)).all() == []


def test_too_few_rivals_load_fails_the_test_without_a_call(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    calls = []
    done = job(test.id, fetch=_fetcher(fail=("rival1", "rival2", "rival3", "rival4")),
               retrievers={"openai_api": _retriever(calls), "claude_api": _retriever(calls)})
    assert done.status == "failed" and "Only 1 of the pages" in done.error
    assert calls == [] and done.finished_at is not None
    assert [r["loaded"] for r in done.rivals] == [False, False, False, False, True]


@pytest.mark.parametrize("url", [
    "https://rival1.example/pricing", "https://notnorthpeak.example/x",
    "https://northpeak.example.evil.test/", "ftp://northpeak.example/x", "northpeak.example",
    "http://169.254.169.254/latest/meta-data",
])
def test_a_current_url_off_the_brands_domains_is_rejected(db_session, keys, url):
    from api.preflight_service import PreflightUnavailable

    tenant, query = _seed(db_session)
    with pytest.raises(PreflightUnavailable) as exc:
        _create(db_session, tenant, query, current_url=url)
    assert exc.value.status_code == 400
    assert db_session.exec(select(PreflightTest)).all() == []


def test_a_current_url_on_the_brands_domain_is_accepted(db_session, keys):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query,
                   current_url=" https://www.northpeak.example/pricing#plans ")
    assert test.current_url == "https://www.northpeak.example/pricing"
    sub = _create(db_session, tenant, query, current_url="https://blog.northpeak.example/a")
    assert sub.current_url == "https://blog.northpeak.example/a"


@pytest.mark.parametrize("url", [
    "http://127.0.0.1/admin", "http://169.254.169.254/latest/meta-data",
    "http://10.0.0.5/", "http://[::1]/", "file:///etc/passwd",
])
def test_non_public_addresses_are_refused_by_the_guard(url):
    from worker.preflight import _guarded_client, fetch_page_text

    with _guarded_client() as client:
        text, why = fetch_page_text(client, url)
    assert text == "" and why  # refused before any request is sent


def test_the_job_fetches_through_the_guard_by_default(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    test.rivals = [{"url": f"http://127.0.0.{i}/x", "domain": "internal", "loaded": None,
                    "chars": 0} for i in range(1, 4)]
    db_session.add(test)
    db_session.commit()
    calls = []
    done = job(test.id, retrievers={"openai_api": _retriever(calls),
                                    "claude_api": _retriever(calls)})
    assert done.status == "failed" and "Only 0 of the pages" in done.error and calls == []


def test_text_limits(db_session, keys):
    from api.preflight_service import PreflightUnavailable

    tenant, query = _seed(db_session)
    with pytest.raises(PreflightUnavailable, match="limit is 12,000"):
        _create(db_session, tenant, query, text="x " * 7000)
    with pytest.raises(PreflightUnavailable, match="too short"):
        _create(db_session, tenant, query, text="tiny")
    draft = ContentDraft(tenant_id=tenant.id, source_kind="accuracy", source_ref="fact:1",
                         title="What a site costs", body=DRAFT_TEXT)
    db_session.add(draft)
    db_session.commit()
    test = _create(db_session, tenant, query, draft_id=draft.id, text="")
    assert test.draft_id == draft.id
    assert test.candidate_text.startswith("# What a site costs\n\nNorthpeak sites cost")


def test_no_engine_set_up_refuses(db_session, monkeypatch):
    from api.preflight_service import PreflightUnavailable, overview

    settings = get_settings()
    for attr in ("openai_api_key", "anthropic_api_key", "gemini_api_key"):
        monkeypatch.setattr(settings, attr, "")
    tenant, query = _seed(db_session)
    with pytest.raises(PreflightUnavailable, match="none is set up"):
        _create(db_session, tenant, query)
    assert overview(db_session, tenant)["available"] is False


def test_only_engines_the_tenant_is_measured_on_are_used(db_session, keys, monkeypatch):
    from api.preflight_service import engines_for

    monkeypatch.setattr(keys, "gemini_api_key", "k-gemini")
    tenant, _query = _seed(db_session, surfaces=("claude_api",))
    assert [e.surface for e in engines_for(db_session, tenant)] == ["claude_api"]


def test_the_plans_model_is_the_one_called(db_session, keys, job):
    from api.plans import MODEL_TIERS

    tenant, query = _seed(db_session)
    tenant.plan = "monitor"
    db_session.add(tenant)
    db_session.commit()
    test = _create(db_session, tenant, query)
    calls = []
    job(test.id, fetch=_fetcher(), retrievers={"openai_api": _retriever(calls),
                                               "claude_api": _retriever(calls)})
    from api.plans import limits_for

    tier = limits_for("monitor").model_tier
    assert {c["model"] for c in calls} == {MODEL_TIERS["openai_api"][tier],
                                           MODEL_TIERS["claude_api"][tier]}


def test_cap_refusal_before_anything_is_stored(db_session, keys):
    from api.preflight_service import PreflightUnavailable, engines_for, estimate_test_cost

    tenant, query = _seed(db_session, cap=0.01)
    estimate = estimate_test_cost(engines_for(db_session, tenant), QUESTION, arms=1)
    assert estimate > 0.01
    with pytest.raises(PreflightUnavailable, match="monthly spend cap"):
        _create(db_session, tenant, query)
    assert db_session.exec(select(PreflightTest)).all() == []
    # A second arm doubles the estimate.
    assert estimate_test_cost(engines_for(db_session, tenant), QUESTION, arms=2) \
        == pytest.approx(2 * estimate)


def test_the_cap_is_checked_again_before_every_call(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    # Other spend lands between the request and the job.
    db_session.add(SpendEntry(tenant_id=tenant.id, kind="content_draft", cost_usd=99.999))
    db_session.commit()
    calls = []
    done = job(test.id, fetch=_fetcher(), retrievers={"openai_api": _retriever(calls),
                                                      "claude_api": _retriever(calls)})
    assert calls == [] and done.status == "failed"
    assert "spend cap was reached before any trial" in done.error
    assert all(t.get("skipped") for t in done.trials)


def test_rate_limits_per_hour_and_per_day(db_session, keys):
    from api.preflight_service import TESTS_PER_DAY, TESTS_PER_HOUR, PreflightUnavailable

    tenant, query = _seed(db_session)
    for _ in range(TESTS_PER_HOUR):
        _create(db_session, tenant, query)
    with pytest.raises(PreflightUnavailable, match="5 an hour") as exc:
        _create(db_session, tenant, query)
    assert exc.value.status_code == 429
    # Move them out of the hour: the day's limit is what is left.
    for row in db_session.exec(select(PreflightTest)).all():
        row.created_at = utcnow() - timedelta(hours=3)
        db_session.add(row)
    for _ in range(TESTS_PER_DAY - TESTS_PER_HOUR):
        db_session.add(PreflightTest(tenant_id=tenant.id, question=QUESTION,
                                     created_at=utcnow() - timedelta(hours=5), status="done"))
    db_session.commit()
    with pytest.raises(PreflightUnavailable, match="20 a day"):
        _create(db_session, tenant, query)
    # Yesterday's tests do not count.
    for row in db_session.exec(select(PreflightTest)).all():
        row.created_at = utcnow() - timedelta(hours=25)
        db_session.add(row)
    db_session.commit()
    assert _create(db_session, tenant, query).status == "queued"


def test_a_full_run_scores_both_arms_and_books_the_cost(db_session, keys, job):
    from api.preflight_service import client_test
    from engine.costs import estimate_anthropic_cost_usd, estimate_openai_cost_usd

    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query,
                   current_url="https://northpeak.example/pricing")
    calls = []
    fetch = _fetcher(fail=("rival2",))
    done = job(test.id, fetch=fetch, retrievers={"openai_api": _retriever(calls),
                                                 "claude_api": _retriever(calls)})
    assert done.status == "done" and done.error == "" and done.finished_at is not None

    # The rivals: the dead page dropped and reported, the next one used, and
    # the fifth never needed. The current page fetched the same way.
    assert [(r["url"], r["loaded"]) for r in done.rivals] == [
        (RIVAL_URLS[0], True), (RIVAL_URLS[1], False), (RIVAL_URLS[2], True),
        (RIVAL_URLS[3], True), (RIVAL_URLS[4], True)]
    assert fetch.seen[-1] == "https://northpeak.example/pricing"
    assert all(0 < r["chars"] <= pf.DOC_CHAR_BUDGET for r in done.rivals if r["loaded"])

    # 2 engines x 2 arms x 4 trials, search off, no persona, nothing forced.
    assert len(calls) == 2 * 2 * pf.TRIALS_PER_ARM == len(done.trials)
    assert all(c["web_search"] is False and c["force_search"] is False for c in calls)
    assert all(c["persona"] == "" for c in calls)
    assert {c["key"] for c in calls} == {"k-openai", "k-anthropic"}
    for c in calls:
        assert c["prompt"].count("[Document ") == 5 and QUESTION in c["prompt"]
        assert "northpeak.example" not in c["prompt"].replace(
            "(https://northpeak.example/pricing)", "")

    # The fake cites the draft's document whenever it is there: 4 of 4 for the
    # draft, 0 of 4 for the current page, on each engine.
    summary = done.summary
    for row in summary["engines"]:
        assert row["arms"]["draft"]["cited"] == 4 and row["arms"]["draft"]["trials"] == 4
        assert row["arms"]["draft"]["cited_first"] == 4 and row["arms"]["draft"]["named"] == 4
        assert row["arms"]["current"]["cited"] == 0 and row["arms"]["current"]["trials"] == 4
    cmp = summary["comparison"]
    assert (cmp["draft_cited"], cmp["draft_trials"], cmp["current_cited"]) == (8, 8, 0)
    assert cmp["verdict"] == "draft_cited_more"
    assert summary["trials_per_arm"] == pf.TRIALS_PER_ARM and summary["notes"] == []
    assert summary["candidate_truncated"] is False
    # Both arms saw the client's document in the same positions.
    by_arm = {arm: [t["client_position"] for t in done.trials
                    if t["arm"] == arm and t["engine"] == "openai_api"]
              for arm in ("draft", "current")}
    assert by_arm["draft"] == by_arm["current"] and len(set(by_arm["draft"])) == 4

    # The real cost of every call is in the ledger, as "preflight".
    per_call = {"openai_api": estimate_openai_cost_usd, "claude_api": estimate_anthropic_cost_usd}
    expected = sum(per_call[t["engine"]](t["model"], 4000, 200, 0) for t in done.trials)
    entries = db_session.exec(select(SpendEntry).where(SpendEntry.kind == "preflight")).all()
    assert len(entries) == len(calls)
    assert sum(e.cost_usd for e in entries) == pytest.approx(expected) and expected > 0
    assert done.cost_usd == pytest.approx(expected)
    from api.runs_service import month_spend_usd

    assert month_spend_usd(db_session, tenant.id) == pytest.approx(expected)

    # What a client is sent has no cost and no model anywhere in it: no
    # such field at any depth, and no model id in any value.
    payload = client_test(done, detail=True)
    keys_seen = _keys(payload)
    for word in ("cost", "usd", "spend", "price", "model", "tier"):
        assert not [k for k in keys_seen if word in k.lower()], word
    for model in {t["model"] for t in done.trials}:
        assert model and model not in repr(payload)
    assert [e["label"] for e in payload["summary"]["engines"]] == ["ChatGPT", "Claude"]
    assert {r["url"] for r in payload["summary"]["rivals"]} == {
        RIVAL_URLS[0], RIVAL_URLS[2], RIVAL_URLS[3], RIVAL_URLS[4]}
    assert payload["caveat"] == pf.CAVEAT and len(payload["trials"]) == 16
    assert payload["trials"][0]["answer"].startswith("Northpeak is $12")


def test_a_current_page_that_does_not_load_leaves_one_arm(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query, current_url="https://northpeak.example/pricing")
    calls = []
    done = job(test.id, fetch=_fetcher(fail=("northpeak",)),
               retrievers={"openai_api": _retriever(calls), "claude_api": _retriever(calls)})
    assert done.status == "done" and done.summary["arms"] == ["draft"]
    assert done.summary["comparison"] is None and len(calls) == 8
    assert "current page could not be loaded" in done.summary["notes"][0]


def test_a_long_text_is_cut_to_the_document_budget_and_says_so(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query, text=("Northpeak sites cost $12. " * 400))
    calls = []
    done = job(test.id, fetch=_fetcher(), retrievers={"openai_api": _retriever(calls),
                                                      "claude_api": _retriever(calls)})
    assert done.summary["candidate_truncated"] is True
    assert done.summary["candidate_chars_tested"] <= pf.DOC_CHAR_BUDGET
    assert max(len(c["prompt"]) for c in calls) <= pf.estimated_prompt_chars(QUESTION)


def test_a_billed_failure_is_booked_and_counted_as_a_failed_trial(db_session, keys, job):
    from api.preflight_service import client_test
    from engine.costs import estimate_openai_cost_usd

    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    calls = []
    billed = BilledFailure("no text in the answer from gpt-secret-model",
                           ParsedResponse(text="", input_tokens=4000, output_tokens=900))
    done = job(test.id, fetch=_fetcher(), retrievers={
        "openai_api": _retriever(calls, fail=billed), "claude_api": _retriever(calls)})
    assert done.status == "done"
    openai, claude = done.summary["engines"]
    assert openai["arms"]["draft"] == {
        "trials": 0, "failed": 4, "skipped": 0, "cited": 0, "cited_first": 0,
        "mean_rank": None, "named": 0, "no_citations": 0}
    assert claude["arms"]["draft"]["trials"] == 4 and claude["arms"]["draft"]["cited"] == 4
    assert "counted as failed" in done.summary["notes"][0]
    # The failed calls were paid for, and the ledger knows.
    failed = [t for t in done.trials if t["engine"] == "openai_api"]
    each = estimate_openai_cost_usd(failed[0]["model"], 4000, 900, 0)
    assert each > 0 and all(t["cost_usd"] == pytest.approx(each) for t in failed)
    entries = db_session.exec(select(SpendEntry).where(SpendEntry.kind == "preflight")).all()
    assert len(entries) == 8
    assert sum(e.cost_usd for e in entries) == pytest.approx(done.cost_usd)
    # The provider's own words (which can name a model) stay internal.
    assert "gpt-secret-model" in failed[0]["error_detail"]
    assert "gpt-secret-model" not in repr(client_test(done, detail=True))


def test_every_call_failing_fails_the_test(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    boom = _retriever([], fail=RuntimeError("503"))
    done = job(test.id, fetch=_fetcher(), retrievers={"openai_api": boom, "claude_api": boom})
    assert done.status == "failed" and "Every engine call failed" in done.error
    assert db_session.exec(select(SpendEntry)).all() == []  # an unbilled failure costs nothing


def test_an_exception_marks_the_test_failed_never_running(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)

    def stop(url):
        raise SystemExit  # not an Exception: what a worker shutdown raises

    with pytest.raises(SystemExit):
        job(test.id, fetch=stop)
    db_session.expire_all()
    stopped = db_session.get(PreflightTest, test.id)
    assert stopped.status == "failed" and stopped.finished_at is not None

    second = _create(db_session, tenant, query)
    import worker.preflight as wp

    def broken(*_a, **_k):
        raise ValueError("scoring broke")

    original = wp.pf.summarize
    wp.pf.summarize = broken
    try:
        done = job(second.id, fetch=_fetcher(), retrievers={
            "openai_api": _retriever([]), "claude_api": _retriever([])})
    finally:
        wp.pf.summarize = original
    assert done.status == "failed" and done.finished_at is not None
    assert done.error == "The test stopped on an error. Start it again."
    assert "scoring broke" not in done.error


def test_a_test_lost_with_its_worker_is_swept_to_failed(db_session, keys):
    from api.preflight_service import list_tests

    tenant, query = _seed(db_session)
    fresh = _create(db_session, tenant, query)
    lost = _create(db_session, tenant, query)
    lost.status = "running"
    lost.created_at = utcnow() - timedelta(minutes=45)
    db_session.add(lost)
    db_session.commit()
    rows = {t.id: t for t in list_tests(db_session, tenant.id)}
    assert rows[lost.id].status == "failed" and "did not finish" in rows[lost.id].error
    assert rows[fresh.id].status == "queued"


def test_the_job_runs_a_test_once(db_session, keys, job):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    calls = []
    retrievers = {"openai_api": _retriever(calls), "claude_api": _retriever(calls)}
    job(test.id, fetch=_fetcher(), retrievers=retrievers)
    job(test.id, fetch=_fetcher(), retrievers=retrievers)  # a retried job
    assert len(calls) == 8
    job(999_999, fetch=_fetcher(), retrievers=retrievers)  # a deleted row
    assert len(calls) == 8


def test_the_real_adapters_are_what_the_job_calls(db_session, keys, job, monkeypatch):
    tenant, query = _seed(db_session)
    test = _create(db_session, tenant, query)
    calls = []
    for surface in ("openai_api", "claude_api"):
        monkeypatch.setattr(f"engine.retrievers.{surface}.retrieve", _retriever(calls))
    done = job(test.id, fetch=_fetcher())
    assert done.status == "done" and len(calls) == 8


# ---- routes ----------------------------------------------------------------

@pytest.fixture()
def member(db_session):
    user = User(email="member@northpeak.example", clerk_user_id="user_np")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


def test_routes_start_a_test_and_hand_it_to_the_worker(
        client, login, db_session, keys, member, monkeypatch):
    tenant, query = _seed(db_session)
    queued = []
    monkeypatch.setattr("api.queue.enqueue_preflight", queued.append)
    login(member, org_id="org_np")

    overview = client.get("/api/tenant/preflight").json()
    assert overview["available"] is True and overview["tests"] == []
    assert overview["questions"] == [{"id": query.id, "text": QUESTION}]
    assert overview["engines"] == ["ChatGPT", "Claude"] and overview["caveat"] == pf.CAVEAT

    resp = client.post("/api/tenant/preflight", json={"query_id": query.id, "text": DRAFT_TEXT})
    assert resp.status_code == 201
    body = resp.json()
    assert queued == [body["id"]] and body["status"] == "queued"
    assert "cost_usd" not in body and "candidate_text" not in body
    row = db_session.get(PreflightTest, body["id"])
    assert row.created_by == "member@northpeak.example" and row.tenant_id == tenant.id

    detail = client.get(f"/api/tenant/preflight/{body['id']}").json()
    assert detail["candidate_text"] == DRAFT_TEXT.strip() and detail["trials"] == []
    assert "cost_usd" not in detail
    assert [t["id"] for t in client.get("/api/tenant/preflight").json()["tests"]] == [body["id"]]

    bad = client.post("/api/tenant/preflight", json={
        "query_id": query.id, "text": DRAFT_TEXT, "current_url": "https://rival1.example/"})
    assert bad.status_code == 400 and "your own domains" in bad.json()["detail"]
    assert len(queued) == 1


def test_a_queue_failure_does_not_leave_a_test_queued(
        client, login, db_session, keys, member, monkeypatch):
    _tenant, query = _seed(db_session)

    def down(_id):
        raise ConnectionError("redis is down")

    monkeypatch.setattr("api.queue.enqueue_preflight", down)
    login(member, org_id="org_np")
    resp = client.post("/api/tenant/preflight", json={"query_id": query.id, "text": DRAFT_TEXT})
    assert resp.status_code == 503 and "redis" not in resp.text
    assert db_session.exec(select(PreflightTest)).one().status == "failed"


def test_another_tenants_tests_questions_and_drafts_are_unreachable(
        client, login, db_session, keys, member, monkeypatch):
    mine, my_query = _seed(db_session)
    theirs, their_query = _seed(db_session, slug="other", org="org_other")
    their_draft = ContentDraft(tenant_id=theirs.id, source_kind="accuracy",
                               source_ref="fact:9", title="Secret", body=DRAFT_TEXT)
    db_session.add(their_draft)
    db_session.commit()
    their_test = _create(db_session, theirs, their_query, text=DRAFT_TEXT + " secret plan")
    monkeypatch.setattr("api.queue.enqueue_preflight", lambda _id: None)

    assert client.get("/api/tenant/preflight").status_code == 401
    assert client.post("/api/tenant/preflight", json={"query_id": 1}).status_code == 401
    assert client.get(f"/api/tenant/preflight/{their_test.id}").status_code == 401
    login(member, org_id=None)
    assert client.get("/api/tenant/preflight").status_code == 403

    login(member, org_id="org_np")
    # Their test: not listed, not readable.
    listing = client.get("/api/tenant/preflight", params={"tenant_id": theirs.id}).json()
    assert listing["tests"] == [] and [q["id"] for q in listing["questions"]] == [my_query.id]
    assert client.get(f"/api/tenant/preflight/{their_test.id}").status_code == 404
    # Their question and their draft cannot be used to start one.
    resp = client.post("/api/tenant/preflight",
                       json={"query_id": their_query.id, "text": DRAFT_TEXT})
    assert resp.status_code == 404
    resp = client.post("/api/tenant/preflight",
                       json={"query_id": my_query.id, "draft_id": their_draft.id})
    assert resp.status_code == 404
    assert db_session.exec(
        select(PreflightTest).where(PreflightTest.tenant_id == mine.id)).all() == []
    # The sweep for stale tests never touches another tenant's rows.
    their_test.created_at = utcnow() - timedelta(hours=2)
    db_session.add(their_test)
    db_session.commit()
    client.get("/api/tenant/preflight")
    db_session.expire_all()
    assert db_session.get(PreflightTest, their_test.id).status == "queued"


def test_the_job_is_queued_on_the_default_queue(monkeypatch):
    import api.queue as q

    seen = []

    class FakeQueue:
        def enqueue(self, path, *args, **kwargs):
            seen.append((path, args, kwargs))

    monkeypatch.setattr(q, "get_queue", lambda name="default": seen.append(name) or FakeQueue())
    q.enqueue_preflight(7)
    assert seen[0] == "default"
    path, args, kwargs = seen[1]
    assert path == "worker.preflight.run_preflight" and args == (7,)
    assert kwargs["job_timeout"] <= 30 * 60  # under the stale-test sweep
    from importlib import import_module

    module, name = path.rsplit(".", 1)
    assert callable(getattr(import_module(module), name))


def test_a_client_without_ai_approval_has_no_engine_to_test_on(db_session, monkeypatch):
    """The same gate as a run: nothing of a gated client's is sent to an engine."""
    from api.config import get_settings
    from api.preflight_service import engines_for

    monkeypatch.setattr(get_settings(), "openai_api_key", "sk-test")
    gated = _seed(db_session, slug="gated", org="org_gated", approved=False)
    tenant = gated[0] if isinstance(gated, tuple) else gated
    assert engines_for(db_session, tenant) == []
