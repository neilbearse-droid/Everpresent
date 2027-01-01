"""The Analysis screen (upgrade S2): what moved the pooled rate, how far it
generalises, API versus app agreement, and rivals on the move. The numbers
must reconcile with the headline (mention_rates), so several tests compare
the two directly."""

import random
from datetime import UTC, datetime, timedelta

import pytest
from sqlmodel import select

import api.dashboards.overview as overview_mod
import api.plans as plan_rules
from api.analysis_service import analysis
from api.dashboards.measurement import mention_rates
from api.models import (
    BrandProfile,
    Citation,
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
    User,
    utcnow,
)
from engine.processing.analysis_stats import (
    agreement,
    cluster_bootstrap,
    decompose_change,
    jaccard,
)
from engine.processing.stats import (
    _weighted,
    weighted_rate_summary,
    weighted_stratified_change_verdict,
    wilson_interval,
)

FIRST, SECOND = 20, 3  # days ago: one day in each half of the 28-day window


@pytest.fixture(autouse=True)
def _steady_calendar(monkeypatch):
    """Keep the tests independent of the date they run on: no announced
    breaks, and every stored `search` answer reads as unforced unless a test
    moves the change date itself."""
    monkeypatch.setattr(overview_mod, "SERIES_BREAKS", [])
    monkeypatch.setattr(overview_mod, "_GEO_SERIES_BREAKS", [])
    monkeypatch.setattr(plan_rules, "UNFORCED_HEADLINE_FROM",
                        datetime(2020, 1, 1, tzinfo=UTC))


def _tenant(db, slug="acme", org=None, rivals=()):
    t = Tenant(name=slug.title(), slug=slug, clerk_org_id=org)
    db.add(t)
    db.commit()
    db.add(BrandProfile(tenant_id=t.id, brand_name="Acme", domains=["acme.com"]))
    for name in rivals:
        db.add(Competitor(tenant_id=t.id, name=name))
    run = Run(tenant_id=t.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    return t, run


def _answers(db, t, run, query, *, n, named, days_ago, surface=SurfaceCode.openai_api,
             segment="generic", variant=ResultVariant.search, rivals=None, domains=()):
    """n answers to one question; the first `named` name the brand. `rivals`
    maps a rival's name to how many answers name it, counted from the END of
    the batch unless given as (count, "start"), so overlap with the brand is
    chosen by the test. Every answer cites `domains`."""
    if db.exec(select(Query).where(Query.tenant_id == t.id, Query.text == query)).first() is None:
        db.add(Query(tenant_id=t.id, text=query))
    rows = [Result(run_id=run.id, tenant_id=t.id, query_text=query,
                   persona_name=segment or "(serp)", persona_segment=segment,
                   surface=surface, variant=variant, status=ResultStatus.ok,
                   created_at=utcnow() - timedelta(days=days_ago))
            for _ in range(n)]
    db.add_all(rows)
    db.flush()
    db.add_all([Mention(result_id=r.id, tenant_id=t.id, entity_type="brand",
                        entity_name="Acme", position=0, rank=1) for r in rows[:named]])
    for name, spec in (rivals or {}).items():
        count, at = spec if isinstance(spec, tuple) else (spec, "end")
        chosen = rows[:count] if at == "start" else rows[n - count:]
        db.add_all([Mention(result_id=r.id, tenant_id=t.id, entity_type="competitor",
                            entity_name=name, position=5, rank=2) for r in chosen])
    for r in rows:
        db.add_all([Citation(result_id=r.id, tenant_id=t.id, url=f"https://{d}/p", domain=d)
                    for d in domains])
    db.commit()


# --- 1. What moved the number -------------------------------------------------


def test_decomposition_adds_up_on_unequal_mixes():
    # Two families with different weights; the second half leans on an easy
    # question and one question is asked in one half only.
    families = {
        "chatgpt": (40.0, {
            ("openai_api", "easy"): (8, 10, 36, 40),
            ("openai_api", "hard"): (4, 40, 2, 10),
            ("chatgpt_web", "easy"): (5, 10, 9, 10),
            ("openai_api", "new"): (0, 0, 10, 20),
        }),
        "perplexity": (3.0, {
            ("perplexity_api", "easy"): (10, 30, 5, 30),
            ("perplexity_api", "hard"): (0, 20, 6, 25),
        }),
    }
    d = decompose_change(families)
    # The two parts add up to the change in the pooled rate, exactly.
    assert d["within"] + d["mix"] == pytest.approx(d["change"], abs=1e-12)
    assert sum(f["total"] for f in d["families"]) == pytest.approx(d["change"], abs=1e-12)
    assert sum(f["within"] + f["mix"] for f in d["families"]) == pytest.approx(
        d["change"], abs=1e-12)
    # The questions' contributions add up to the within part.
    assert sum(d["questions"].values()) == pytest.approx(d["within"], abs=1e-12)
    assert "new" not in d["questions"]  # one half only: its effect is in the mix
    assert abs(d["mix"]) > 0.01
    # The change is the difference of the two weighted half rates.
    first = _weighted([(40.0, 17, 60), (3.0, 10, 50)])[0]
    second = _weighted([(40.0, 57, 80), (3.0, 11, 55)])[0]
    assert d["change"] == pytest.approx(second - first, abs=1e-12)
    # The within part is the headline verdict's delta.
    verdict = weighted_stratified_change_verdict(
        [(w, list(s.values())) for w, s in families.values()])
    assert round(100 * d["within"], 1) == verdict["delta"]


def test_mix_is_zero_when_both_halves_answer_the_same_questions():
    families = {
        "chatgpt": (40.0, {("openai_api", "a"): (2, 10, 7, 10),
                           ("openai_api", "b"): (9, 30, 3, 30)}),
        # Twice as many answers in the second half, in the same proportions.
        "gemini": (12.0, {("gemini_api", "a"): (1, 10, 8, 20),
                          ("gemini_api", "b"): (5, 20, 30, 40)}),
    }
    d = decompose_change(families)
    assert d["mix"] == pytest.approx(0.0, abs=1e-12)
    assert d["within"] == pytest.approx(d["change"], abs=1e-12)
    for f in d["families"]:
        assert f["mix"] == pytest.approx(0.0, abs=1e-12)


def _mixed_history(db):
    t, run = _tenant(db, rivals=("Rival", "Other"))
    # ChatGPT: "easy" rises, "hard" falls, and the second half leans on "easy".
    _answers(db, t, run, "easy", n=20, named=8, days_ago=FIRST,
             rivals={"Rival": (8, "start"), "Other": 4})
    _answers(db, t, run, "easy", n=60, named=48, days_ago=SECOND,
             rivals={"Rival": (48, "start"), "Other": 30})
    _answers(db, t, run, "hard", n=60, named=30, days_ago=FIRST,
             rivals={"Rival": (30, "start"), "Other": 6})
    _answers(db, t, run, "hard", n=20, named=2, days_ago=SECOND,
             rivals={"Rival": (2, "start"), "Other": 10})
    # Perplexity: flat.
    _answers(db, t, run, "easy", n=40, named=10, days_ago=FIRST,
             surface=SurfaceCode.perplexity_api, rivals={"Rival": (10, "start")})
    _answers(db, t, run, "easy", n=40, named=10, days_ago=SECOND,
             surface=SurfaceCode.perplexity_api, rivals={"Rival": (10, "start")})
    # Asked in the second half only.
    _answers(db, t, run, "new", n=10, named=10, days_ago=SECOND,
             rivals={"Rival": (10, "start")})
    return t, run


def test_movement_reconciles_with_the_headline(db_session):
    t, _run = _mixed_history(db_session)
    a = analysis(db_session, t.id)
    overall = mention_rates(db_session, t.id)["overall"]
    # The headline the screen explains is the dashboards' headline.
    for key in ("rate", "low", "high", "answers", "mentioned", "change", "prompts"):
        assert a["headline"][key] == overall[key], key
    m = a["movement"]
    assert m["ready"] and m["verdict"] == overall["change"]
    # Within is the verdict's delta (two decimals against one).
    assert abs(m["within"] - overall["change"]["delta"]) <= 0.051
    # The printed parts add up, and so do the family lines.
    assert round(m["within"] + m["mix"], 2) == m["change"]
    assert sum(f["total"] for f in m["families"]) == pytest.approx(m["change"], abs=0.03)
    assert sum(f["within"] for f in m["families"]) == pytest.approx(m["within"], abs=0.03)
    # The change is the move between the two pooled half rates.
    first = weighted_rate_summary([(40, 38, 80), (3, 10, 40)])
    second = weighted_rate_summary([(40, 60, 90), (3, 10, 40)])
    assert (m["first"]["rate"], m["second"]["rate"]) == (first["rate"], second["rate"])
    assert m["first"]["answers"] == 120 and m["second"]["answers"] == 130
    assert m["mix"] != 0  # the halves hold different question mixes
    assert m["questions_compared"] == 2 and m["questions_one_half_only"] == 1
    perplexity = next(f for f in m["families"] if f["family"] == "perplexity")
    assert perplexity["within"] == 0 and perplexity["change"]["verdict"] == "no real change"


def test_top_movers_carry_counts_and_their_own_test(db_session):
    t, _run = _mixed_history(db_session)
    movers = analysis(db_session, t.id)["movement"]["movers"]
    (up,) = movers["up"]
    (down,) = movers["down"]
    assert up["query"] == "easy" and up["contribution"] > 0
    # Counts over every engine: ChatGPT 8/20 + Perplexity 10/40, then 48/60 + 10/40.
    assert up["first"] == {"rate": 30.0, "mentioned": 18, "answers": 60}
    assert up["second"] == {"rate": 58.0, "mentioned": 58, "answers": 100}
    assert down["query"] == "hard" and down["contribution"] < 0
    assert down["first"] == {"rate": 50.0, "mentioned": 30, "answers": 60}
    assert down["second"] == {"rate": 10.0, "mentioned": 2, "answers": 20}
    # 20 answers in the second half: too few for the dashboard's test.
    assert down["change"]["verdict"] == "not enough data"
    assert up["change"]["verdict"] in ("up", "no real change")
    assert up["change"]["p_value"] is not None


def test_a_break_inside_the_window_is_reported(db_session, monkeypatch):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "q", n=40, named=10, days_ago=FIRST)
    _answers(db_session, t, run, "q", n=40, named=30, days_ago=SECOND)
    assert analysis(db_session, t.id)["movement"]["spans_break"] is False
    day = (utcnow() - timedelta(days=10)).date().isoformat()
    monkeypatch.setattr(overview_mod, "SERIES_BREAKS",
                        [(day, SurfaceCode.openai_api, "Model changed.")])
    m = analysis(db_session, t.id)["movement"]
    assert m["spans_break"] is True
    assert [(b["date"], b["label"]) for b in m["breaks"]] == [(day, "ChatGPT")]


# --- 2. How far the number generalises ----------------------------------------


def _width(low, high):
    return high - low


def test_cluster_bootstrap_is_wider_when_answers_cluster_by_question():
    # Half the questions always name the brand, half never: 50% overall.
    clustered = [{"chatgpt": (20 if i % 2 else 0, 20)} for i in range(20)]
    boot = cluster_bootstrap(clustered, {"chatgpt": 40.0})
    assert boot is not None
    low, high = wilson_interval(200, 400)
    assert _width(boot["low"], boot["high"]) > 3 * _width(low, high)
    assert boot["low"] < 0.5 < boot["high"]


def test_cluster_bootstrap_matches_wilson_when_answers_do_not_cluster():
    # Every answer is an independent coin flip: the question carries nothing.
    rng = random.Random(7)
    questions = [{"chatgpt": (sum(rng.random() < 0.5 for _ in range(20)), 20)}
                 for _ in range(60)]
    k = sum(q["chatgpt"][0] for q in questions)
    boot = cluster_bootstrap(questions, {"chatgpt": 40.0})
    assert boot is not None
    low, high = wilson_interval(k, 1200)
    ratio = _width(boot["low"], boot["high"]) / _width(low, high)
    assert 0.75 < ratio < 1.3


def test_cluster_bootstrap_is_deterministic_and_needs_eight_questions():
    questions = [{"chatgpt": (i % 5, 6), "gemini": (i % 3, 4)} for i in range(12)]
    weights = {"chatgpt": 40.0, "gemini": 12.0}
    assert cluster_bootstrap(questions, weights) == cluster_bootstrap(questions, weights)
    assert cluster_bootstrap(questions, weights, seed=1) != cluster_bootstrap(
        questions, weights)
    assert cluster_bootstrap(questions[:7], weights) is None


def test_generalisation_block(db_session):
    t, run = _tenant(db_session)
    for i in range(10):
        _answers(db_session, t, run, f"q{i}", n=10, named=10 if i < 5 else 0,
                 days_ago=SECOND)
    a = analysis(db_session, t.id)
    g = a["generalisation"]
    overall = mention_rates(db_session, t.id)["overall"]
    assert g["questions"] == 10 and g["answers"] == 100 and g["rate"] == overall["rate"]
    assert (g["answer_range"]["low"], g["answer_range"]["high"]) == (
        overall["low"], overall["high"])
    q = g["question_range"]
    assert q["low"] < g["answer_range"]["low"] and q["high"] > g["answer_range"]["high"]
    # Ten questions that each answer one way carry far fewer than 100 votes.
    assert g["design_effect"] > 3 and g["effective_answers"] < 40
    assert "same questions again" in g["answer_range"]["meaning"]
    assert "other questions like these" in q["meaning"]
    assert analysis(db_session, t.id)["generalisation"] == g  # same on every read


def test_generalisation_says_when_questions_are_too_few(db_session):
    t, run = _tenant(db_session)
    for i in range(7):
        _answers(db_session, t, run, f"q{i}", n=10, named=5, days_ago=SECOND)
    g = analysis(db_session, t.id)["generalisation"]
    assert g["ready"] and g["question_range"] is None and g["effective_answers"] is None
    assert "7 questions" in g["question_range_reason"]
    assert g["answer_range"]["low"] < 50 < g["answer_range"]["high"]


# --- 3. API versus app --------------------------------------------------------


def test_agreement_and_kappa_against_a_hand_computed_example():
    # 20 questions: both yes 8, first only 2, second only 3, neither 7.
    pairs = ([(True, True)] * 8 + [(True, False)] * 2 + [(False, True)] * 3
             + [(False, False)] * 7)
    a = agreement(pairs)
    assert (a["both"], a["first_only"], a["second_only"], a["neither"]) == (8, 2, 3, 7)
    assert a["rate"] == 0.75
    assert (a["low"], a["high"]) == wilson_interval(15, 20)
    # Chance agreement: 0.5 x 0.55 + 0.5 x 0.45 = 0.5; kappa = (0.75 - 0.5) / 0.5.
    assert a["kappa"] == pytest.approx(0.5)
    assert agreement(pairs[:19])["kappa"] is None          # under 20 questions
    assert agreement([(True, True)] * 25)["kappa"] is None  # no variation: undefined
    assert agreement([])["rate"] is None
    assert jaccard({"a", "b", "c"}, {"b", "c", "d"}) == 0.5
    assert jaccard(set(), set()) is None


def test_api_vs_app_compares_questions_measured_both_ways(db_session):
    t, run = _tenant(db_session)
    # q1: both name the brand; q2: only the API does; q3: API only, no web capture.
    _answers(db_session, t, run, "q1", n=3, named=1, days_ago=SECOND,
             domains=("a.com", "b.com", "www.C.com"))
    _answers(db_session, t, run, "q1", n=2, named=2, days_ago=SECOND, segment="",
             surface=SurfaceCode.chatgpt_web, domains=("b.com", "c.com", "d.com"))
    _answers(db_session, t, run, "q2", n=3, named=3, days_ago=SECOND, domains=("a.com",))
    _answers(db_session, t, run, "q2", n=2, named=0, days_ago=SECOND, segment="",
             surface=SurfaceCode.chatgpt_web, domains=("z.com",))
    _answers(db_session, t, run, "q3", n=3, named=0, days_ago=SECOND)
    block = analysis(db_session, t.id)["api_vs_app"]
    chatgpt, perplexity = block["pairs"]
    assert block["ready"] and "signed out" in block["limit"]
    assert chatgpt["questions"] == 2
    assert (chatgpt["both_named"], chatgpt["api_only"], chatgpt["web_only"],
            chatgpt["neither"]) == (1, 1, 0, 0)
    low, high = wilson_interval(1, 2)
    assert chatgpt["agreement"] == {"rate": 50.0, "low": round(100 * low, 1),
                                    "high": round(100 * high, 1)}
    assert chatgpt["kappa"] is None  # two questions
    # q1: {a,b,c} against {b,c,d} = 0.5; q2: nothing shared = 0.
    assert chatgpt["citation_overlap"] == {"mean_jaccard": 25.0, "questions": 2}
    assert (chatgpt["api_answers"], chatgpt["web_answers"]) == (6, 4)
    assert (chatgpt["api_questions"], chatgpt["web_questions"]) == (3, 2)
    assert perplexity["questions"] == 0 and perplexity["agreement"] is None


def test_forced_api_answers_are_left_out_of_the_comparison(db_session, monkeypatch):
    # The change date sits between the two batches: the older `search` answers
    # were sent with the search forced.
    monkeypatch.setattr(plan_rules, "UNFORCED_HEADLINE_FROM",
                        utcnow() - timedelta(days=10))
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "q1", n=4, named=4, days_ago=FIRST)   # forced, named
    _answers(db_session, t, run, "q1", n=3, named=0, days_ago=SECOND)  # unforced, not named
    _answers(db_session, t, run, "q1", n=2, named=0, days_ago=SECOND, segment="",
             surface=SurfaceCode.chatgpt_web)
    # q2 has only forced API answers: nothing to compare the capture with.
    _answers(db_session, t, run, "q2", n=4, named=4, days_ago=FIRST)
    _answers(db_session, t, run, "q2", n=2, named=2, days_ago=SECOND, segment="",
             surface=SurfaceCode.chatgpt_web)
    chatgpt = analysis(db_session, t.id)["api_vs_app"]["pairs"][0]
    assert chatgpt["forced_excluded"] == 8
    assert chatgpt["questions"] == 1 and chatgpt["api_answers"] == 3
    # Had the forced answers counted, q1 would read "API only".
    assert (chatgpt["both_named"], chatgpt["api_only"], chatgpt["neither"]) == (0, 0, 1)
    # Before the change date the unforced probe is what a user got.
    _answers(db_session, t, run, "q2", n=2, named=2, days_ago=FIRST,
             variant=ResultVariant.natural)
    chatgpt = analysis(db_session, t.id)["api_vs_app"]["pairs"][0]
    assert chatgpt["questions"] == 2 and chatgpt["both_named"] == 1

    # With nothing left to compare, the block says why.
    t2, run2 = _tenant(db_session, slug="other")
    _answers(db_session, t2, run2, "q1", n=4, named=4, days_ago=FIRST)
    _answers(db_session, t2, run2, "q1", n=2, named=0, days_ago=SECOND, segment="",
             surface=SurfaceCode.chatgpt_web)
    block = analysis(db_session, t2.id)["api_vs_app"]
    assert block["ready"] is False and "4 API answers" in block["reason"]


# --- 4. Rivals on the move ----------------------------------------------------


def test_rivals_use_the_headline_method(db_session):
    t, _run = _mixed_history(db_session)
    a = analysis(db_session, t.id)
    overall = mention_rates(db_session, t.id)["overall"]
    rivals = {r["name"]: r for r in a["rivals"]["rivals"]}
    # "Rival" is named in exactly the answers that name the brand, so the
    # headline method must give it the brand's numbers.
    twin = rivals["Rival"]
    for key in ("rate", "low", "high", "change"):
        assert twin[key] == overall[key], key
    assert twin["first"] == a["movement"]["first"]
    assert twin["second"] == a["movement"]["second"]
    assert twin["delta"] == round(a["movement"]["change"], 1)
    assert twin["head_to_head"]["first"] == {"answers": 120, "rival_only": 0.0,
                                             "brand_only": 0.0}
    # "Other": ChatGPT 10/80 then 40/90 (Perplexity 0), against the same stats
    # functions the headline uses.
    other = rivals["Other"]
    first = weighted_rate_summary([(40, 10, 80), (3, 0, 40)])
    second = weighted_rate_summary([(40, 40, 90), (3, 0, 40)])
    assert (other["first"]["rate"], other["second"]["rate"]) == (first["rate"],
                                                                 second["rate"])
    assert other["change"] == weighted_stratified_change_verdict([
        (40.0, [(4, 20, 30, 60), (6, 60, 10, 20), (0, 0, 0, 10)]),
        (3.0, [(0, 40, 0, 40)]),
    ])
    # Head to head, first half: the brand is named in the first 8 of "easy"
    # and the first 30 of "hard", Other in the last 4 and the last 6: no
    # overlap. 10 rival-only and 48 brand-only of 120 answers.
    assert other["head_to_head"]["first"] == {
        "answers": 120, "rival_only": round(100 * 10 / 120, 1),
        "brand_only": round(100 * 48 / 120, 1)}
    # Second half: "easy" brand 0-47, Other 30-59 (18 shared); "hard" brand
    # 0-1, Other 10-19; "new" brand only. Rival only 22, brand only 52, of 130.
    assert other["head_to_head"]["second"] == {
        "answers": 130, "rival_only": round(100 * 22 / 130, 1),
        "brand_only": round(100 * 52 / 130, 1)}
    # Sorted by the move, biggest gain first.
    deltas = [r["delta"] for r in a["rivals"]["rivals"]]
    assert deltas == sorted(deltas, reverse=True)


def test_rival_never_named_is_listed_at_zero(db_session):
    t, run = _tenant(db_session, rivals=("Quiet",))
    _answers(db_session, t, run, "q", n=40, named=10, days_ago=FIRST,
             rivals={"Untracked": 20})
    _answers(db_session, t, run, "q", n=40, named=10, days_ago=SECOND)
    (quiet,) = analysis(db_session, t.id)["rivals"]["rivals"]
    assert quiet["name"] == "Quiet" and quiet["rate"] == 0.0 and quiet["delta"] == 0.0
    assert quiet["change"]["verdict"] == "no real change"
    assert quiet["head_to_head"]["second"] == {"answers": 40, "rival_only": 0.0,
                                               "brand_only": 25.0}


# --- Population, tenancy, empty states ----------------------------------------


def test_population_is_the_headline_population(db_session):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "q", n=40, named=10, days_ago=SECOND)
    _answers(db_session, t, run, "q", n=40, named=40, days_ago=SECOND, segment="founder")
    _answers(db_session, t, run, "about acme", n=40, named=40, days_ago=SECOND)
    q = db_session.exec(select(Query).where(Query.text == "about acme")).one()
    q.branded = True
    db_session.add(q)
    db_session.commit()
    a = analysis(db_session, t.id)
    overall = mention_rates(db_session, t.id)["overall"]
    assert a["headline"]["rate"] == overall["rate"] == 25.0
    assert a["headline"]["answers"] == 40 and a["segment"] == "generic"


def _walk(value):
    if isinstance(value, dict):
        for k, v in value.items():
            yield k
            yield from _walk(v)
    elif isinstance(value, list):
        for v in value:
            yield from _walk(v)


def test_route_is_tenant_scoped_and_carries_no_cost(client, login, db_session):
    a, run_a = _tenant(db_session, slug="tenant-a", org="org_a", rivals=("RivalA",))
    b, run_b = _tenant(db_session, slug="tenant-b", org="org_b", rivals=("RivalB",))
    _answers(db_session, a, run_a, "question for A", n=40, named=10, days_ago=FIRST)
    _answers(db_session, a, run_a, "question for A", n=40, named=10, days_ago=SECOND)
    _answers(db_session, b, run_b, "question for B", n=50, named=50, days_ago=FIRST,
             rivals={"RivalB": 50})
    _answers(db_session, b, run_b, "question for B", n=50, named=50, days_ago=SECOND,
             rivals={"RivalB": 50})
    user = User(email="member@tenant-a.example", clerk_user_id="user_a")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)

    assert client.get("/api/tenant/analysis").status_code in (401, 403)
    login(user, org_id=None)
    assert client.get("/api/tenant/analysis").status_code == 403
    login(user, org_id="org_a")
    # No request-side way to reach tenant B.
    resp = client.get("/api/tenant/analysis", params={"tenant": "tenant-b", "tenant_id": b.id})
    assert resp.status_code == 200
    body = resp.json()
    assert body["headline"]["answers"] == 80 and body["headline"]["rate"] == 25.0
    text = resp.text
    assert "question for B" not in text and "RivalB" not in text
    assert [r["name"] for r in body["rivals"]["rivals"]] == ["RivalA"]
    banned = ("cost", "spend", "price", "usd", "tier")
    assert not [k for k in _walk(body) if any(word in k.lower() for word in banned)]

    # The date range narrows the window like the other dashboards.
    day = (utcnow() - timedelta(days=SECOND)).date().isoformat()
    ranged = client.get("/api/tenant/analysis", params={"start": day, "end": day}).json()
    assert ranged["headline"]["answers"] == 40
    assert ranged["window"]["start"] == day


def test_empty_states(db_session):
    t, run = _tenant(db_session)
    a = analysis(db_session, t.id)
    assert a["headline"]["answers"] == 0
    assert a["headline"]["change"]["verdict"] == "not enough data"
    for block in ("movement", "generalisation", "api_vs_app", "rivals"):
        assert a[block]["ready"] is False and a[block]["reason"], block
    assert a["rivals"]["reason"] == "No competitors are tracked."

    # Answers in one half only: nothing to compare, and it says so.
    _answers(db_session, t, run, "q", n=40, named=10, days_ago=SECOND)
    a = analysis(db_session, t.id)
    assert a["movement"]["ready"] is False and "one half" in a["movement"]["reason"]
    assert a["movement"]["second"] == {"rate": 25.0, "mentioned": 10, "answers": 40}
    assert a["generalisation"]["ready"] is True

    # Too few answers to test: the decomposition shows, the verdict does not claim.
    _answers(db_session, t, run, "q", n=5, named=5, days_ago=FIRST)
    m = analysis(db_session, t.id)["movement"]
    assert m["ready"] is True and m["verdict"]["verdict"] == "not enough data"
    assert m["movers"]["down"][0]["change"]["verdict"] == "not enough data"
