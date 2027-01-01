"""The statistics sweep: what the dashboards call a rate, a change, steady,
still changing, a winning-page pattern and "named first".

Each block covers one finding from the consultant review (DECISIONS.md M76):
the AI Overview denominator, the repeated-looks change test, the visibility
score's rank term, the stability label, contestability, the winning-pages
comparison, the agent-prompt panel and the AI Overview type."""

import hashlib
import random
from datetime import UTC, datetime, timedelta

import pytest
from sqlmodel import select

from api.dashboards.action_plan import _citability_diff, _contestability
from api.dashboards.measurement import (
    AIO_FAULT_MIN_SEARCHES,
    EMPTY_TEXT_HASH,
    alerts,
    kpi_scorecard,
    mention_rates,
)
from api.dashboards.overview import aio_summary, overview
from api.models import (
    Mention,
    PagePresence,
    Query,
    QueryClassification,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
    VisibilityDaily,
)
from engine.audit.presence import (
    FEATURES_VERSION,
    count_statistics,
    extract_features,
    outside_sources,
)
from engine.processing.aio import AIOSourceType, classify_aio_capture
from engine.processing.scoring import SCORER_VERSION, ResultSignals, score_entity
from engine.processing.stats import (
    ROLLING_ALPHA,
    Z95,
    Z_ROLLING,
    answers_needed,
    change_verdict,
    chi_square_sf,
    cmh,
    detectable_change,
    spread_verdict,
    stratified_change_verdict,
    weighted_stratified_change_verdict,
)
from engine.retrievers.google_aio import AIOCaptureSummary

NOW = datetime.now(UTC)
SHOWN = hashlib.sha256(b"An overview about registrars.").hexdigest()


def _tenant(db, name="Acme"):
    t = Tenant(name=name, slug=name.lower())
    db.add(t)
    db.commit()
    return t.id


def _run(db, tid, finished=None):
    run = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete,
              finished_at=finished or NOW)
    db.add(run)
    db.commit()
    return run.id


def _answer(db, tid, run_id, query, surface="openai_api", named=(), *, when=None,
            rhash="x", segment="", brand="Acme"):
    """One ok search answer naming `named` (in order; the brand by its name)."""
    r = Result(run_id=run_id, tenant_id=tid, query_text=query, persona_name="p",
               persona_segment=segment, surface=SurfaceCode(surface),
               variant=ResultVariant.search, status=ResultStatus.ok, response_hash=rhash,
               created_at=when or NOW - timedelta(hours=1))
    db.add(r)
    db.flush()
    for rank, name in enumerate(named, start=1):
        db.add(Mention(result_id=r.id, tenant_id=tid,
                       entity_type="brand" if name == brand else "competitor",
                       entity_name=name, position=rank, rank=rank))
    return r


# --- 1. A search with no AI Overview is not "brand not named" -----------------

def test_overview_shown_and_named_when_shown_are_two_numbers(db_session):
    tid = _tenant(db_session)
    run = _run(db_session, tid)
    # Ten Google searches: four showed an Overview, two of those name the brand.
    for i in range(10):
        shown = i < 4
        _answer(db_session, tid, run, f"q{i}", "google_aio",
                named=("Acme",) if i < 2 else (), rhash=SHOWN if shown else EMPTY_TEXT_HASH)
    db_session.commit()

    rates = mention_rates(db_session, tid)
    [aio] = [e for e in rates["engines"] if e["surface"] == "google_aio"]
    # Named when an Overview was shown: 2 of 4, not 2 of 10.
    assert (aio["mentioned"], aio["answers"], aio["rate"]) == (2, 4, 50.0)
    assert aio["low"] < 50.0 < aio["high"]
    o = aio["overview"]
    assert (o["searches"], o["shown"], o["shown_rate"]) == (10, 4, 40.0)
    assert o["low"] < 40.0 < o["high"] and not o["capture_fault"]
    assert (o["questions"], o["questions_shown"]) == (10, 4)
    # The pooled headline takes the second number.
    assert rates["overall"]["rate"] == 50.0 and rates["overall"]["answers"] == 4
    # Other engines carry no Overview block.
    assert all(e["overview"] is None for e in rates["engines"] if e["surface"] != "google_aio")


def test_overview_denominator_reaches_the_pooled_headline_and_scorecard(db_session):
    tid = _tenant(db_session)
    run = _run(db_session, tid)
    for i in range(4):  # ChatGPT names the brand in 2 of 4
        _answer(db_session, tid, run, f"q{i}", "openai_api", named=("Acme",) if i < 2 else ())
    # Google: one Overview, naming the brand; three searches with none.
    _answer(db_session, tid, run, "q0", "google_aio", named=("Acme",), rhash=SHOWN)
    for i in range(1, 4):
        _answer(db_session, tid, run, f"q{i}", "google_aio", rhash=EMPTY_TEXT_HASH)
    db_session.commit()

    rates = mention_rates(db_session, tid)
    by = {e["surface"]: e for e in rates["engines"]}
    assert by["google_aio"]["rate"] == 100.0 and by["google_aio"]["answers"] == 1
    assert by["openai_api"]["rate"] == 50.0
    # Pooled by audience weight over 50% and 100%: above ChatGPT's own rate.
    # With the no-Overview searches counted as misses Google read 25% and
    # pulled the headline below 50.
    assert rates["overall"]["rate"] > 50.0
    assert rates["overall"]["equal"]["answers"] == 5
    # The scorecard's presence rate counts the same answers.
    card = kpi_scorecard(db_session, tid)
    assert card["prominence"]["measured"] == 5 and card["prominence"]["present"] == 3


def test_no_overview_anywhere_is_a_capture_fault_not_zero_percent(db_session):
    tid = _tenant(db_session)
    run = _run(db_session, tid)
    for i in range(AIO_FAULT_MIN_SEARCHES):
        _answer(db_session, tid, run, f"q{i}", "google_aio", rhash=EMPTY_TEXT_HASH)
        db_session.add(QueryClassification(
            tenant_id=tid, query_text=f"q{i}", surface=SurfaceCode.google_aio,
            web_search_likelihood="", google_aio_signals={"cited_domains": []}))
    db_session.commit()

    rates = mention_rates(db_session, tid)
    [aio] = rates["engines"]
    assert aio["answers"] == 0 and aio["overview"]["capture_fault"] is True
    assert rates["overall"]["answers"] == 0          # nothing pooled as a 0% engine
    [fault] = [a for a in alerts(db_session, tid) if a["kind"] == "capture_fault"]
    assert f"none of the {AIO_FAULT_MIN_SEARCHES} searches" in fault["text"]
    tile = aio_summary(db_session, tid)
    assert tile["capture_fault"] is True and "source_types" not in tile

    # One Overview in the run and it is a low rate again, not a fault.
    _answer(db_session, tid, run, "q0", "google_aio", rhash=SHOWN)
    db_session.commit()
    assert not [a for a in alerts(db_session, tid) if a["kind"] == "capture_fault"]


def test_a_few_searches_without_an_overview_raise_no_fault(db_session):
    tid = _tenant(db_session)
    run = _run(db_session, tid)
    for i in range(AIO_FAULT_MIN_SEARCHES - 1):
        _answer(db_session, tid, run, f"q{i}", "google_aio", rhash=EMPTY_TEXT_HASH)
    db_session.commit()
    assert not [a for a in alerts(db_session, tid) if a["kind"] == "capture_fault"]


# --- 2. "Real change": stratified, and robust to looking every run ------------

# Admission by sex in six Berkeley departments (Bickel et al. 1975; R's
# UCBAdmissions): (women admitted, women applied, men admitted, men applied).
BERKELEY = [(89, 108, 512, 825), (17, 25, 353, 560), (202, 593, 120, 325),
            (131, 375, 138, 417), (94, 393, 53, 191), (24, 341, 22, 373)]
# Smoking and lung cancer in eight Chinese cities (Agresti, Categorical Data
# Analysis, table 6.9): (cases among non-smokers, non-smokers, cases among
# smokers, smokers).
AGRESTI = [(35, 96, 126, 226), (497, 1304, 908, 1596), (336, 934, 913, 1660),
           (58, 179, 235, 407), (121, 336, 402, 710), (72, 170, 182, 338),
           (11, 54, 60, 159), (21, 57, 104, 193)]


def test_cmh_matches_textbook_examples():
    t = cmh(BERKELEY)
    # Pooled, men are admitted far more often; within departments, not.
    assert t["statistic"] == pytest.approx(1.5246, abs=1e-4)
    assert t["p_value"] == pytest.approx(0.2169, abs=1e-4)
    assert t["odds_ratio"] == pytest.approx(0.9047, abs=1e-4)
    t = cmh(AGRESTI)
    assert t["statistic"] == pytest.approx(280.1, abs=0.1)
    assert t["odds_ratio"] == pytest.approx(2.17, abs=0.01)


def test_cmh_ignores_strata_seen_on_one_side_and_handles_empty_input():
    assert cmh([])["p_value"] == 1.0
    one_sided = cmh([(5, 10, 0, 0), (0, 0, 9, 10)])
    assert one_sided["strata"] == 0 and one_sided["p_value"] == 1.0
    base = cmh([(10, 40, 20, 40)])
    assert cmh([(10, 40, 20, 40), (7, 9, 0, 0)])["statistic"] == base["statistic"]


def test_a_change_in_question_mix_is_not_a_change():
    # An easy question (90%) and a hard one (10%), both steady. The second
    # half asks the easy one more often, so the pooled rate rises 40 points.
    strata = [(90, 100, 360, 400), (40, 400, 10, 100)]
    pooled = change_verdict(130, 500, 370, 500, alpha=ROLLING_ALPHA)
    assert pooled["verdict"] == "up" and pooled["delta"] == 48.0
    held = stratified_change_verdict(strata)
    assert held["verdict"] == "no real change" and held["delta"] == 0.0


def test_a_real_within_question_move_is_still_called():
    strata = [(6, 30, 18, 30)] * 6          # 20% -> 60% on every question
    v = stratified_change_verdict(strata)
    assert v["verdict"] == "up" and v["delta"] == 40.0 and v["p_value"] < ROLLING_ALPHA
    assert stratified_change_verdict([(18, 30, 6, 30)] * 6)["verdict"] == "down"
    # Too few answers in questions asked on both sides: no verdict at all.
    assert stratified_change_verdict([(1, 5, 4, 5)] * 3)["verdict"] == "not enough data"


def test_weighted_stratified_verdict_reduces_to_cmh_for_one_family():
    strata = [(6, 30, 14, 30), (10, 40, 15, 35), (3, 25, 9, 30)]
    one = weighted_stratified_change_verdict([(100.0, strata)], alpha=0.05)
    assert one["p_value"] == pytest.approx(stratified_change_verdict(strata, 0.05)["p_value"])
    # A family with weight 0 is measured but does not move the pooled verdict.
    with_zero = weighted_stratified_change_verdict(
        [(100.0, strata), (0.0, [(0, 50, 50, 50)])], alpha=0.05)
    assert with_zero["delta"] == one["delta"]


def _steady_year(rng: random.Random, alpha: float, *, questions=20, engines=2,
                 runs_per_week=3, weeks=52) -> bool:
    """One simulated year of a brand whose rates never move: 40 answers a run
    (20 questions on two engines, each with its own fixed rate averaging 30%),
    three runs a week. After every run the dashboard's test is applied to the
    rolling 28-day window split in half. True when any look says up or down."""
    rates = [min(0.95, max(0.02, rng.gauss(0.30, 0.15))) for _ in range(questions * engines)]
    mean = sum(rates) / len(rates)
    rates = [r * 0.30 / mean for r in rates]
    runs = [(week * 7 + day, [rng.random() < r for r in rates])
            for week in range(weeks) for day in (0, 2, 4)[:runs_per_week]]
    for i, (day, _hits) in enumerate(runs):
        before = [[0, 0] for _ in rates]
        after = [[0, 0] for _ in rates]
        for d, hits in runs[max(0, i - 14):i + 1]:
            if d <= day - 28:
                continue
            side = before if d <= day - 14 else after
            for j, hit in enumerate(hits):
                side[j][0] += hit
                side[j][1] += 1
        strata = [(b[0], b[1], a[0], a[1]) for b, a in zip(before, after, strict=True)]
        if stratified_change_verdict(strata, alpha)["verdict"] in ("up", "down"):
            return True
    return False


def test_steady_brand_rarely_shows_a_false_change_over_a_year():
    rng = random.Random(20270101)
    years = 300
    at_rolling = sum(_steady_year(rng, ROLLING_ALPHA) for _ in range(years)) / years
    assert at_rolling <= 0.10, at_rolling
    # The 5% level this replaced: a false verdict in nearly every year.
    rng = random.Random(20270101)
    at_five = sum(_steady_year(rng, 0.05) for _ in range(40)) / 40
    assert at_five >= 0.85, at_five


def test_mention_rates_holds_the_question_mix_fixed(db_session):
    tid = _tenant(db_session)
    run = _run(db_session, tid)
    early, late = NOW - timedelta(days=20), NOW - timedelta(days=3)
    # "easy" names the brand 9 times in 10, "hard" 1 in 10, in both halves;
    # the second half just asks "easy" four times as often.
    plan = [("easy", early, 10, 9), ("hard", early, 40, 4),
            ("easy", late, 40, 36), ("hard", late, 10, 1)]
    for query, when, n, k in plan:
        for i in range(n):
            _answer(db_session, tid, run, query, named=("Acme",) if i < k else (), when=when)
    db_session.commit()

    rates = mention_rates(db_session, tid)
    [engine] = rates["engines"]
    assert engine["change"]["verdict"] == "no real change"
    assert engine["change"]["delta"] == 0.0
    assert rates["overall"]["change"]["verdict"] == "no real change"
    assert rates["overall"]["prompts"] == 2 and engine["prompts"] == 2
    # The pooled halves differ by 48 points, which the old test called "up".
    assert change_verdict(13, 50, 37, 50)["verdict"] == "up"


def test_sample_plan_uses_the_dashboard_level():
    assert Z_ROLLING > Z95
    strict = answers_needed(0.30, 0.10, z_alpha=Z_ROLLING)
    assert strict > 1.5 * answers_needed(0.30, 0.10)
    # What the plan calls detectable, the stricter test can call.
    pts = detectable_change(0.30, 240, z_alpha=Z_ROLLING)
    assert pts is not None and pts > (detectable_change(0.30, 240) or 0)
    assert answers_needed(0.30, pts / 100, z_alpha=Z_ROLLING) <= 240


def test_sample_plan_service_plans_at_the_rolling_level(db_session):
    from api.sample_plan_service import TARGET_CHANGE, sample_plan

    tid = _tenant(db_session)
    run = _run(db_session, tid)
    for i in range(20):
        _answer(db_session, tid, run, f"q{i}", named=("Acme",) if i < 6 else ())
    # Searches with no Overview are not answers, so they are not planned on.
    for i in range(5):
        _answer(db_session, tid, run, f"q{i}", "google_aio", rhash=EMPTY_TEXT_HASH)
    db_session.commit()
    plan = sample_plan(db_session, tid)
    by = {e["surface"]: e for e in plan["engines"]}
    assert by["openai_api"]["needed_per_half_window"] == answers_needed(
        0.30, TARGET_CHANGE, z_alpha=Z_ROLLING)
    assert by["openai_api"]["answers_per_run"] == 20.0
    assert by["google_aio"]["answers_per_run"] == 0.0


# --- 3. The visibility score's rank term, and what the trend chart plots ------

def test_rank_term_counts_every_answer():
    def score(named: int, rank: int, total: int = 100) -> float:
        signals = [ResultSignals(mention_rank=rank, cited=False)] * named
        signals += [ResultSignals(mention_rank=None, cited=False)] * (total - named)
        return score_entity(signals).score

    assert score(0, 1) == 0.0
    # One first-place mention in 100: 0.6 + 0.25 points, not 25.6.
    assert score(1, 1) == pytest.approx(0.85)
    # Thirty third-place mentions: 18 + 2.5.
    assert score(30, 3) == pytest.approx(20.5)
    assert score(30, 3) > 20 * score(1, 1)
    assert score(100, 1) == pytest.approx(85.0)
    assert SCORER_VERSION == "v3.1.0"


def test_trend_plots_the_mention_rate_with_its_range(db_session):
    tid = _tenant(db_session)
    day1, day2 = NOW - timedelta(days=3), NOW - timedelta(days=1)
    for day, k in ((day1, 2), (day2, 6)):
        run = _run(db_session, tid, finished=day)
        for i in range(10):
            _answer(db_session, tid, run, f"q{i}",
                    named=("Acme", "Globex") if i < k else ("Globex",), when=day)
        # A persona answer is not part of the headline population.
        _answer(db_session, tid, run, "q0", named=("Acme",), when=day, segment="founder")
        _answer(db_session, tid, run, "q1", named=(), when=day, segment="generic")
        db_session.add(VisibilityDaily(
            tenant_id=tid, date=day.date().isoformat(), surface=SurfaceCode.openai_api,
            brand_score=12.3, competitor_scores={"Globex": 45.6},
            extras={"mention_rate": 0.0, "result_count": 0}))
    db_session.commit()

    trend = overview(db_session, tid)["trend"]
    assert [t["mention_rate"]["answers"] for t in trend] == [11, 11]
    assert [t["mention_rate"]["mentioned"] for t in trend] == [2, 6]
    first, last = trend
    assert first["mention_rate"]["rate"] == pytest.approx(18.2)
    assert first["mention_rate"]["low"] < 18.2 < first["mention_rate"]["high"]
    assert last["competitor_mention_rates"] == {"Globex": pytest.approx(90.9)}
    # The composite stays in the payload as a secondary value.
    assert first["brand_score"] == 12.3 and first["competitors"] == {"Globex": 45.6}


def test_trend_day_without_answers_on_record_has_no_rate(db_session):
    tid = _tenant(db_session)
    db_session.add(VisibilityDaily(
        tenant_id=tid, date=(NOW - timedelta(days=2)).date().isoformat(),
        surface=SurfaceCode.openai_api, brand_score=40.0))
    db_session.commit()
    [point] = overview(db_session, tid)["trend"]
    assert point["mention_rate"] is None and point["brand_score"] == 40.0


# --- 4. Stability is a test, not a swing --------------------------------------

def test_chi_square_tail_matches_reference_values():
    assert chi_square_sf(3.841459, 1) == pytest.approx(0.05, abs=1e-6)
    assert chi_square_sf(14.06714, 7) == pytest.approx(0.05, abs=1e-6)
    assert chi_square_sf(18.30704, 10) == pytest.approx(0.05, abs=1e-6)
    assert chi_square_sf(0.0, 4) == 1.0 and chi_square_sf(500.0, 4) < 1e-90


def test_sampling_noise_reads_steady():
    rng = random.Random(8)
    labels = []
    swings = []
    for _ in range(400):
        runs = [(sum(rng.random() < 0.30 for _ in range(50)), 50) for _ in range(8)]
        swings.append(max(k for k, _n in runs) - min(k for k, _n in runs))
        labels.append(spread_verdict(runs)["verdict"])
    # Sampling alone swings these runs by about 18 points (9 answers of 50):
    # "Some volatility" under the old 10-point cut-off.
    assert 14 <= 2 * sum(swings) / len(swings) <= 22
    assert labels.count("varies") / len(labels) <= 0.03
    assert spread_verdict([(15, 50)] * 8) == {
        "verdict": "steady", "p_value": 1.0, "dispersion": 0.0, "noise_sd": 6.5, "runs": 8}


def test_a_real_shift_between_runs_reads_as_varying():
    runs = [(10, 50)] * 4 + [(30, 50)] * 4
    v = spread_verdict(runs)
    assert v["verdict"] == "varies" and v["p_value"] < 0.001 and v["dispersion"] > 3


def test_too_few_runs_or_answers_is_not_enough_data():
    assert spread_verdict([(1, 1), (0, 1)])["verdict"] == "not enough data"
    assert spread_verdict([(10, 50)] * 3)["verdict"] == "not enough data"
    # Runs with a handful of answers are not counted toward the minimum.
    assert spread_verdict([(10, 50)] * 3 + [(1, 2)] * 5)["verdict"] == "not enough data"
    assert spread_verdict([(0, 50)] * 5)["verdict"] == "steady"


def test_scorecard_stability_label_comes_from_the_test(db_session):
    tid = _tenant(db_session)
    rng = random.Random(3)
    for _ in range(6):
        run = _run(db_session, tid)
        for i in range(40):
            _answer(db_session, tid, run, f"q{i}", named=("Acme",) if rng.random() < 0.3 else ())
    db_session.commit()
    st = kpi_scorecard(db_session, tid)["stability"]
    # A swing the old cut-offs called "Some volatility" or worse.
    assert st["swing"] >= 10
    assert st["label"] == "Steady" and st["runs_tested"] == 6
    assert st["noise_sd"] == pytest.approx(7.2, abs=0.6) and st["p_value"] > 0.01


# --- 5. Contestability: across runs, beyond within-run noise -------------------

def _contest_runs(db, tid, query, sets_by_run, surface="openai_api", segment=""):
    for i, samples in enumerate(sets_by_run):
        when = NOW - timedelta(days=30 - i)
        run = _run(db, tid, finished=when)
        for named in samples:
            _answer(db, tid, run, query, surface, named=named, when=when, segment=segment)
    db.commit()


def test_repeat_sample_noise_is_not_an_answer_changing(db_session):
    tid = _tenant(db_session)
    db_session.add(QueryClassification(tenant_id=tid, query_text="noisy",
                                       surface=SurfaceCode.openai_api,
                                       web_search_likelihood="very_likely"))
    # Every run's two samples disagree with each other in the same way, run
    # after run: the old rule (any difference between consecutive rows) read
    # this as 100% volatile.
    _contest_runs(db_session, tid, "noisy", [[("A", "B"), ("A",)]] * 5)
    c = _contestability(db_session, tid, {"noisy"})["noisy"]
    assert c["volatility"] == 0.0 and c["score"] == 0
    assert (c["label"], c["display"]) == ("locked in", "settled")
    assert "Our reasoning, not a measured effect" in c["basis"]


def test_named_brands_changing_between_runs_reads_as_still_changing(db_session):
    tid = _tenant(db_session)
    db_session.add(QueryClassification(tenant_id=tid, query_text="open",
                                       surface=SurfaceCode.openai_api,
                                       web_search_likelihood="very_likely"))
    # Samples agree inside a run; the set is different every run.
    _contest_runs(db_session, tid, "open",
                  [[("A",), ("A",)], [("B",), ("B",)], [("C",), ("C",)], [("D",), ("D",)]])
    c = _contestability(db_session, tid, {"open"})["open"]
    assert c["volatility"] == 1.0 and c["score"] == 100
    assert (c["label"], c["display"]) == ("winnable now", "still changing")


def test_contestability_needs_runs_a_baseline_and_generic_answers(db_session):
    tid = _tenant(db_session)
    # Three runs: below the minimum.
    _contest_runs(db_session, tid, "short", [[("A",), ("A",)], [("B",), ("B",)], [("C",), ("C",)]])
    # Five runs with one sample each on an engine with no repeat samples
    # anywhere: nothing to compare the between-run change with.
    _contest_runs(db_session, tid, "single", [[("A",)], [("B",)], [("C",)], [("D",)], [("E",)]],
                  surface="claude_api")
    out = _contestability(db_session, tid, {"short", "single"})
    for q in ("short", "single"):
        assert out[q]["score"] is None and out[q]["label"] == "needs history"

    # A question with one sample a run borrows its engine's within-run noise.
    _contest_runs(db_session, tid, "borrow", [[("A",)], [("B",)], [("C",)], [("D",)]])
    assert _contestability(db_session, tid, {"short", "borrow"})["borrow"]["score"] is not None


def test_contestability_ignores_persona_answers(db_session):
    tid = _tenant(db_session)
    # The generic answer is the same every run; a persona's answer differs.
    for i in range(5):
        when = NOW - timedelta(days=20 - i)
        run = _run(db_session, tid, finished=when)
        for _ in range(2):
            _answer(db_session, tid, run, "q", named=("A",), when=when, segment="generic")
        _answer(db_session, tid, run, "q", named=(f"P{i}",), when=when, segment="founder")
    db_session.commit()
    c = _contestability(db_session, tid, {"q"})["q"]
    assert c["volatility"] == 0.0 and c["display"] == "settled"


# --- 6. Winning pages: detectors and what counts as a pattern -----------------

PAGE = """<html><head>
<link rel="canonical" href="https://www.acme.com/guide">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter">
<link rel="preload" href="https://cdn.example.net/app.css">
<script src="https://cdn.example.net/app.js"></script>
</head><body>
<nav><a href="https://acme.com/pricing">Pricing</a>
<a href="https://twitter.com/acme">Twitter</a></nav>
<header><a href="https://partner.example.org/">Partner</a></header>
<article>
<h1>Domain registrars compared</h1>
<p>In 2026 we tested 12 registrars. Renewal prices rose 14% since 2024, and the cheapest
.com costs $9.98. See the <a href="https://www.icann.org/resources/pages/registrars">ICANN
list</a> and <a href="https://blog.acme.com/method">our method</a>.</p>
<p>Share on <a href="https://www.facebook.com/sharer.php?u=x">Facebook</a>. Logo:
<a href="https://cdn.example.net/logo.png">download</a>.
Data: <a href="https://data.example.com/report">the report</a>.</p>
</article>
<footer><a href="https://legal.example.com/terms">Terms</a></footer>
<div data-note="seamless unlock empower"></div>
</body></html>"""


def test_sources_are_links_in_the_body_to_other_sites_pages():
    assert outside_sources(PAGE) == {"icann.org", "data.example.com"}
    # Passing the URL does the same as the canonical link.
    bare = PAGE.replace('<link rel="canonical" href="https://www.acme.com/guide">', "")
    assert outside_sources(bare, "https://acme.com/guide") == {"icann.org", "data.example.com"}
    f = extract_features(PAGE)
    assert f["citation_count"] == 2 and f["features_version"] == FEATURES_VERSION


def test_years_are_not_statistics():
    assert count_statistics("In 2026 we tested 12 registrars; prices rose 14% since 2024.") == 2
    assert count_statistics("Founded 1998. Updated 2027.") == 0
    # A year-shaped number with a unit or a currency sign is still a figure.
    assert count_statistics("$2,026 a year, 2026 million rows, 2026%") == 3
    assert extract_features(PAGE)["statistic_count"] == 3   # 12, 14%, $9.98


def test_promo_phrases_are_counted_in_visible_text_only():
    assert extract_features(PAGE)["promotional_tone_score"] == 0.0
    salesy = PAGE.replace("In 2026 we tested", "Our seamless, world-class team tested")
    assert extract_features(salesy)["promotional_tone_score"] > 0


def test_front_loaded_needs_figures_near_the_top():
    filler = "word " * 200
    one_year = f"<p>Since 2019 we have written about registrars. {filler}</p>"
    assert extract_features(one_year)["front_loaded"] is False
    one_number = f"<p>Here are 10 tips. {filler}</p>"
    assert extract_features(one_number)["front_loaded"] is False
    up_top = f"<p>A .com costs $9.98 and renews at $14.98, up 12%. {filler}</p>"
    assert extract_features(up_top)["front_loaded"] is True
    at_the_end = f"<p>{filler} A .com costs $9.98 and renews at $14.98, up 12%.</p>"
    assert extract_features(at_the_end)["front_loaded"] is False


def _page(url, **features):
    base = {"features_version": FEATURES_VERSION, "word_count": 900}
    return PagePresence(tenant_id=1, url=url, domain=url.split("/")[2], status="ok",
                        features={**base, **features})


def test_one_or_two_winning_pages_are_not_a_pattern():
    winners = [_page(f"https://w{i}.com/a", has_price=True, has_answer_capsule=True,
                     statistic_count=20) for i in range(2)]
    mine = _page("https://acme.com/a")
    diff = _citability_diff(winners, mine)
    assert diff["ready"] and diff["pattern_ready"] is False
    assert diff["gaps"] == [] and diff["observations"] == []
    assert "Only 2 cited pages" in diff["note"] and "3" in diff["note"]


def test_three_winning_pages_split_steps_from_observations():
    winners = [
        _page("https://w1.com/a", has_price=True, has_updated_date=True, has_answer_capsule=True,
              quotation_count=2, statistic_count=20, citation_count=6, json_ld=True),
        _page("https://w2.com/a", has_price=True, has_answer_capsule=True, quotation_count=1,
              statistic_count=18, citation_count=5, json_ld=True),
        _page("https://w3.com/a", has_updated_date=True, statistic_count=2, citation_count=0),
    ]
    mine = _page("https://acme.com/a", statistic_count=1, word_count=120)
    diff = _citability_diff(winners, mine)
    assert diff["pattern_ready"] and diff["note"] == ""
    steps, seen = " ".join(diff["gaps"]), " ".join(diff["observations"])
    # Levers with a controlled test behind them are steps...
    for phrase in ("state prices", "last updated", "statistics/data points", "outside sources"):
        assert phrase in steps, phrase
    # ...everything else is an observation, never a step.
    for phrase in ("answer capsule", "quote named sources", "JSON-LD", "under 250 words"):
        assert phrase in seen and phrase not in steps, phrase


def test_a_feature_on_exactly_half_the_winners_is_not_common():
    winners = [_page(f"https://w{i}.com/a", has_price=i < 2) for i in range(4)]
    diff = _citability_diff(winners, _page("https://acme.com/a"))
    assert diff["spec"]["has_price"] is False
    assert not any("prices" in g for g in diff["gaps"])


def test_counts_from_the_old_detectors_are_not_compared():
    old = [PagePresence(tenant_id=1, url=f"https://w{i}.com/a", domain=f"w{i}.com", status="ok",
                        features={"statistic_count": 40, "citation_count": 12, "word_count": 900,
                                  "has_price": True})
           for i in range(3)]
    mine = _page("https://acme.com/a", statistic_count=2)
    diff = _citability_diff(old, mine)
    assert diff["counts_comparable"] is False
    assert not any("statistics" in g or "outside sources" in g for g in diff["gaps"])
    assert any("state prices" in g for g in diff["gaps"])   # yes/no facts still compare


# --- 7. Agent prompts: "named first", no range ---------------------------------

def test_agent_panel_says_named_first_and_carries_no_range(db_session):
    from api.agent_picks_service import agent_picks

    tid = _tenant(db_session)
    db_session.add(Query(tenant_id=tid, text="register a domain", corpus_tag="agent_task"))
    run = _run(db_session, tid)
    _answer(db_session, tid, run, "register a domain", named=("Acme", "Globex"))
    _answer(db_session, tid, run, "register a domain", named=("Globex", "Acme"))
    _answer(db_session, tid, run, "register a domain", named=("Globex",))
    _answer(db_session, tid, run, "register a domain", named=())
    db_session.commit()

    o = agent_picks(db_session, tid)["overall"]
    assert o["named_first"] == {"rate": 25.0, "answers": 4, "mentioned": 1}
    assert o["named"] == {"rate": 50.0, "answers": 4, "mentioned": 2}
    assert o["none_named"] == 25.0
    assert o["top_rival"] == {"name": "Globex", "rate": 50.0}


# --- 8. The AI Overview type is not a finding -----------------------------------

def test_aio_classifier_reports_triggered_and_no_confidence():
    shown = classify_aio_capture(
        AIOCaptureSummary(aio_present=True, aio_position_index=0, aio_text_len=2000,
                          expanded=True),
        ["https://www.acme.com/a", "https://g2.com/b"])
    assert shown.triggered and shown.confidence == 0.0
    assert shown.cited_domains == ["acme.com", "g2.com"]
    assert "uncalibrated" in shown.classifier_version
    absent = classify_aio_capture(AIOCaptureSummary(aio_present=False), [])
    assert not absent.triggered and absent.confidence == 0.0
    assert absent.source_type == AIOSourceType.no_aio
    not_run = classify_aio_capture(AIOCaptureSummary(ran=False), [])
    assert not not_run.triggered and not_run.classifier_version == ""


# --- The composite score across a scorer version change -------------------------

def test_movers_are_withheld_across_a_scorer_version_change(db_session):
    tid = _tenant(db_session)
    for days_ago, version, score in ((2, "v3.0.0", 50.0), (1, SCORER_VERSION, 30.0)):
        db_session.add(VisibilityDaily(
            tenant_id=tid, date=(NOW - timedelta(days=days_ago)).date().isoformat(),
            surface=SurfaceCode.openai_api, brand_score=score, scorer_version=version))
    db_session.commit()
    # A 20-point "drop" that is only the formula changing.
    assert overview(db_session, tid)["movers"] == []
    for row in db_session.exec(select(VisibilityDaily)).all():
        row.scorer_version = SCORER_VERSION
    db_session.commit()
    [mover] = overview(db_session, tid)["movers"]
    assert mover["delta"] == -20.0
