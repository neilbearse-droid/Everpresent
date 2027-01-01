"""When a fix counts as proven.

The consultant sweep found that "proven" could be awarded to noise: the
control only had to be numerically smaller, the verdict was re-read after
every run, fixes with no control could be proven, two fixes on one question
were each credited with the same lift, and nothing corrected for reading
many fixes at once. These tests pin the rules that replaced that."""

import random
from datetime import UTC, date, datetime, timedelta

from sqlmodel import select

from api.models import (
    BrandProfile,
    Citation,
    Intervention,
    Mention,
    PageChange,
    Recommendation,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
)
from api.page_changes_service import diff, record_crawl
from api.proof_service import _windows, intervention_proof, shares_scope
from engine.processing.proofstats import benjamini_hochberg, did_interval, question_drift
from engine.processing.stats import change_verdict

SHIP = datetime(2026, 9, 6, tzinfo=UTC)
DAY = SHIP.date()
HORIZON = DAY + timedelta(days=28)
BEFORE, AFTER = DAY - timedelta(days=10), DAY + timedelta(days=10)
CONTROLS = [f"control {i}" for i in range(1, 6)]


def _tenant(db) -> tuple[Tenant, Run]:
    t = Tenant(name="Acme", slug="acme", clerk_org_id="org_acme")
    db.add(t)
    db.commit()
    db.add(BrandProfile(tenant_id=t.id, brand_name="Acme", domains=["acme.com"]))
    run = Run(tenant_id=t.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    return t, run


def _answers(db, t, run, query, day, n, named, *, surface=SurfaceCode.openai_api, cites=()):
    """n answers to one question on one day; the first `named` name the brand."""
    for i in range(n):
        r = Result(run_id=run.id, tenant_id=t.id, query_text=query, persona_name="generic",
                   surface=surface, variant=ResultVariant.search, status=ResultStatus.ok,
                   created_at=datetime(day.year, day.month, day.day, 12, tzinfo=UTC))
        db.add(r)
        db.flush()
        if i < named:
            db.add(Mention(result_id=r.id, tenant_id=t.id, entity_name="Acme",
                           entity_type="brand", position=0, rank=1))
        for url in cites:
            db.add(Citation(result_id=r.id, tenant_id=t.id, url=url,
                            domain=url.split("/")[2], source_category="other"))
    db.commit()


def _flat_controls(db, t, run, n=40, named=12):
    for q in CONTROLS:
        _answers(db, t, run, q, BEFORE, n, named)
        _answers(db, t, run, q, AFTER, n, named)


def _fix(db, t, question="best crm", shipped=SHIP, **kw) -> Intervention:
    kw.setdefault("questions", [question] if question else [])
    kw.setdefault("description", f"Fix for {question or 'the site'}")
    item = Intervention(tenant_id=t.id, query_text=question, shipped_at=shipped, **kw)
    db.add(item)
    db.commit()
    db.refresh(item)
    return item


# ------------------------------------------------------ noise is not proof ----

def test_a_rise_the_control_nearly_matched_is_not_proven(db_session):
    t, run = _tenant(db_session)
    # The fixed question rose 15% -> 40%, which passes the before/after test.
    _answers(db_session, t, run, "best crm", BEFORE, 40, 6)
    _answers(db_session, t, run, "best crm", AFTER, 40, 16)
    # So did everything else: the untouched questions rose 15% -> 35%, some
    # a lot and some not at all.
    for q, after in zip(CONTROLS[:4], (22, 4, 20, 10), strict=True):
        _answers(db_session, t, run, q, BEFORE, 40, 6)
        _answers(db_session, t, run, q, AFTER, 40, after)
    _fix(db_session, t)
    proof = intervention_proof(db_session, t.id, today=HORIZON)
    [it] = proof["items"]
    s = it["signals"][0]
    # Everything the old rule asked for is true: the change passes the test
    # and is bigger than the control's. That used to be "proven".
    assert s["verdict"] == "up" and (s["delta_pts"], s["control_delta_pts"]) == (25.0, 20.0)
    assert s["delta_pts"] > s["control_delta_pts"]
    # The difference between the two changes is what is tested now, and 5
    # points on 40 answers is well inside the noise.
    assert s["net_pts"] == 5.0 and s["net_low_pts"] < 0 < s["net_high_pts"]
    assert it["status"] == "no_change" and it["final"] is True
    assert "the control moved 20.0 points" in it["headline"]
    assert "within the noise, so no effect is shown" in it["headline"]
    assert proof["summary"].startswith("0 of 1 fix read at 28 days")


def test_steady_brands_are_rarely_called_proven():
    """Many experiments where nothing was done: questions drift by a few
    points between windows on their own. The old rule (the fixed questions
    pass the before/after test and beat the control numerically) fires far
    more often than a one-in-forty false alarm; the tested difference does
    not."""
    rng = random.Random(7)

    def window_pair(base: float) -> tuple[int, int, int, int]:
        def hits() -> int:
            p = min(0.95, max(0.02, base + rng.gauss(0, 0.08)))
            return sum(rng.random() < p for _ in range(40))
        return (hits(), 40, hits(), 40)

    old = new = 0
    sims = 250
    for i in range(sims):
        treated = [window_pair(rng.uniform(0.1, 0.5))]
        control = [window_pair(rng.uniform(0.1, 0.5)) for _ in range(10)]
        kb, nb, ka, na = treated[0]
        ckb, cnb, cka, cna = (sum(c[j] for c in control) for j in range(4))
        up = change_verdict(kb, nb, ka, na)["verdict"] == "up"
        old += up and (ka / na - kb / nb) > (cka / cna - ckb / cnb)
        d = did_interval(treated, control, seed=i, draws=500)
        new += bool(up and d and d["low_pts"] > 0)
    assert old / sims > 0.08       # several times the 2.5% a one-sided test allows
    assert new / sims <= 0.04
    assert new * 3 < old


def test_the_range_is_the_same_on_every_read_and_widens_with_question_drift():
    treated = [(6, 40, 18, 40)]
    flat = [(12, 40, 12, 40)] * 6
    a = did_interval(treated, flat, seed=11)
    assert a is not None
    assert a == did_interval(treated, flat, seed=11)  # seeded by the fix id
    assert a["net_pts"] == 30.0 and a["low_pts"] > 0
    # The same totals, but the control questions swing apart from each other:
    # one question can move that much by itself, so the range is wider.
    swinging = [(12, 40, 24, 40), (12, 40, 0, 40)] * 3
    assert set(question_drift(flat)) == {0.0}
    assert sorted(set(question_drift(swinging))) == [-0.3, 0.3]
    assert question_drift(flat[:3]) == []  # too few questions to read drift from
    b = did_interval(treated, swinging, seed=11)
    assert b is not None and b["net_pts"] == 30.0
    assert b["high_pts"] - b["low_pts"] > a["high_pts"] - a["low_pts"]
    # No answers on one side of a window: no range, not a confident one.
    assert did_interval([(0, 0, 5, 40)], flat, seed=1) is None


# ------------------------------------------- one verdict, at the full window ----

def test_a_real_effect_is_an_early_signal_until_day_28_then_proven(db_session):
    t, run = _tenant(db_session)
    for q in ("best crm", "crm pricing"):
        _answers(db_session, t, run, q, BEFORE, 30, 4)
        _answers(db_session, t, run, q, AFTER, 30, 20)
    _flat_controls(db_session, t, run)
    _fix(db_session, t, "", questions=["best crm", "crm pricing"], description="New pages")

    for look in (14, 21, 27):
        early = intervention_proof(db_session, t.id, today=DAY + timedelta(days=look))
        [it] = early["items"]
        assert it["status"] == "early" and it["final"] is False, look
        assert it["verdict_on"] == HORIZON.isoformat()
        assert it["headline"].startswith(
            f"Early signal after {look} of 28 days: Mention rate on these 2 questions is up "
            "53.3 points since the fix. The verdict is read once, on 2026-10-04")
        assert early["summary"] == ("No fix has reached its 28-day verdict yet: 1 is being "
                                    "measured, 1 with an early signal.")
        assert "days_to_effect" not in it

    [it] = intervention_proof(db_session, t.id, today=HORIZON)["items"]
    s = it["signals"][0]
    assert it["status"] == "proven" and it["final"] is True and it["capped_by"] == ""
    assert s["net_pts"] == 53.3 and s["net_low_pts"] > 0 and s["net_p_value"] < 0.01
    assert it["headline"].startswith(
        "Mention rate on these 2 questions is up 53.3 points since the fix, 53.3 more than "
        "the control (95% range of that difference:")
    # Later reads keep the 28-day window: the verdict does not move.
    [later] = intervention_proof(db_session, t.id, today=HORIZON + timedelta(days=40))["items"]
    assert later["status"] == "proven" and later["signals"] == it["signals"]


def test_before_the_window_is_full_a_flat_fix_is_measuring_not_no_effect(db_session):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "best crm", BEFORE, 40, 12)
    _answers(db_session, t, run, "best crm", AFTER, 40, 13)
    _flat_controls(db_session, t, run)
    _fix(db_session, t)
    [mid] = intervention_proof(db_session, t.id, today=DAY + timedelta(days=14))["items"]
    assert mid["status"] == "measuring"
    assert mid["headline"].startswith("14 of 28 days measured. The verdict is read once")
    [end] = intervention_proof(db_session, t.id, today=HORIZON)["items"]
    assert end["status"] == "no_change"
    assert end["headline"] == "No change beyond the noise after 28 days."


def test_too_few_answers_is_not_enough_data_not_a_verdict(db_session):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "best crm", BEFORE, 10, 1)
    _answers(db_session, t, run, "best crm", AFTER, 10, 9)
    _flat_controls(db_session, t, run)
    _fix(db_session, t)
    [it] = intervention_proof(db_session, t.id, today=HORIZON)["items"]
    assert it["status"] == "not_enough_data"
    assert it["headline"] == ("Too few answers on this question to tell: 10 before and 10 "
                              "after, and 30 on each side are needed.")


# ------------------------------------------------------------- no control ----

def test_a_fix_with_no_control_is_improved_at_most(db_session):
    t, run = _tenant(db_session)
    for q in ("best crm", "crm pricing"):
        _answers(db_session, t, run, q, BEFORE, 40, 4)
        _answers(db_session, t, run, q, AFTER, 40, 28)
    # A site-wide fix: every question is treated, so nothing is left to compare.
    _fix(db_session, t, "", description="Unblocked the whole site")
    proof = intervention_proof(db_session, t.id, today=HORIZON)
    [it] = proof["items"]
    s = it["signals"][0]
    assert s["verdict"] == "up" and s["control_delta_pts"] is None and s["net_low_pts"] is None
    assert it["status"] == "improved" and it["capped_by"] == "no_control"
    assert it["has_control"] is False
    assert it["headline"] == (
        "Mention rate across your questions is up 60.0 points since the fix. There is no "
        "control to compare against, so this can't be told apart from a change that would "
        "have happened anyway.")
    assert proof["summary"] == ("0 of 1 fix read at 28 days show a lift that beats the "
                                "control; 1 improved but not proven (each says why).")


def test_a_control_with_too_few_answers_is_no_control(db_session):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "best crm", BEFORE, 40, 4)
    _answers(db_session, t, run, "best crm", AFTER, 40, 28)
    _answers(db_session, t, run, "control 1", BEFORE, 10, 3)
    _answers(db_session, t, run, "control 1", AFTER, 10, 3)
    _fix(db_session, t)
    [it] = intervention_proof(db_session, t.id, today=HORIZON)["items"]
    assert it["status"] == "improved" and it["capped_by"] == "no_control"
    assert "The control (all untouched questions) has too few answers" in it["headline"]


# ------------------------------------------------------ overlapping fixes ----

def test_two_fixes_on_one_question_share_the_lift_and_neither_is_proven(db_session):
    t, run = _tenant(db_session)
    _answers(db_session, t, run, "best crm", BEFORE, 40, 4)
    _answers(db_session, t, run, "best crm", AFTER, 40, 28)
    _flat_controls(db_session, t, run)
    first = _fix(db_session, t, description="New comparison page")
    second = _fix(db_session, t, shipped=SHIP + timedelta(days=3), description="Got a G2 listing")
    proof = intervention_proof(db_session, t.id, today=HORIZON + timedelta(days=3))
    by_id = {it["id"]: it for it in proof["items"]}
    for mine, other in ((first, second), (second, first)):
        it = by_id[mine.id]
        assert it["status"] == "improved" and it["capped_by"] == "overlap"
        assert [o["id"] for o in it["overlaps"]] == [other.id]
        assert (f"It shares its questions with another fix shipped within 28 days "
                f"(“{other.description}”") in it["headline"]
    assert proof["counts"]["improved"] == 2 and proof["counts"]["proven"] == 0
    assert proof["summary"].startswith("0 of 2 fixes read at 28 days show a lift")

    # On its own, the same fix is proven: the cap is the overlap.
    db_session.delete(db_session.get(Intervention, second.id))
    db_session.commit()
    [alone] = intervention_proof(db_session, t.id, today=HORIZON)["items"]
    assert alone["status"] == "proven" and alone["overlaps"] == []


def test_which_fixes_count_as_sharing_their_answers():
    def fix(questions=(), families=(), days=0, **kw) -> Intervention:
        return Intervention(tenant_id=1, query_text="", questions=list(questions),
                            families=list(families), shipped_at=SHIP + timedelta(days=days),
                            **kw)

    assert shares_scope(fix(["a", "b"]), fix(["b", "c"], days=28))
    assert not shares_scope(fix(["a", "b"]), fix(["b", "c"], days=29))  # windows apart
    assert not shares_scope(fix(["a"]), fix(["c"]))                     # other questions
    assert not shares_scope(fix(["a"], ["chatgpt"]), fix(["a"], ["claude"]))
    # A site-wide or engine-wide fix moves the other's control as much as
    # its questions, which the comparison against the control removes.
    assert not shares_scope(fix(["a"]), fix())
    assert not shares_scope(fix(["a"]), fix(families=["chatgpt"]))
    assert shares_scope(fix(), fix(days=5))
    assert shares_scope(fix(families=["chatgpt"]), fix(families=["chatgpt", "claude"]))
    assert not shares_scope(fix(families=["chatgpt"]), fix(families=["claude"]))
    # A rival's change is measured on the rival, not on the brand.
    assert not shares_scope(fix(["a"]), fix(["a"], subject="Globex"))


# ------------------------------------------------- many fixes read at once ----

def test_benjamini_hochberg_keeps_fewer_as_more_are_tested():
    assert benjamini_hochberg([0.03]) == [True]
    # 0.03 passes alone; among four it needs 0.025 at rank two.
    assert benjamini_hochberg([0.5, 0.03, 0.01, 0.04]) == [False, False, True, False]
    # Step-up: three small values carry each other.
    assert benjamini_hochberg([0.03, 0.02, 0.01, 0.9]) == [True, True, True, False]
    assert benjamini_hochberg([]) == []


def test_a_borderline_fix_among_many_does_not_survive_the_correction(db_session):
    t, run = _tenant(db_session)
    _flat_controls(db_session, t, run)
    _answers(db_session, t, run, "strong", BEFORE, 40, 4)
    _answers(db_session, t, run, "strong", AFTER, 40, 30)
    _answers(db_session, t, run, "borderline", BEFORE, 40, 8)
    _answers(db_session, t, run, "borderline", AFTER, 40, 18)
    strong = _fix(db_session, t, "strong")
    borderline = _fix(db_session, t, "borderline")

    # Read by themselves, both beat the control.
    two = {it["id"]: it for it in intervention_proof(db_session, t.id, today=HORIZON)["items"]}
    p = two[borderline.id]["signals"][0]["net_p_value"]
    assert 0.02 < p < 0.05  # passes alone; among five it needs 0.02 at rank two
    assert two[borderline.id]["status"] == two[strong.id]["status"] == "proven"

    # Three more fixes that did nothing are read at the same time. The
    # borderline one would now be expected by chance about as often as not.
    for q in ("flat 1", "flat 2", "flat 3"):
        _answers(db_session, t, run, q, BEFORE, 40, 12)
        _answers(db_session, t, run, q, AFTER, 40, 12)
        _fix(db_session, t, q)
    proof = intervention_proof(db_session, t.id, today=HORIZON)
    five = {it["id"]: it for it in proof["items"]}
    assert five[strong.id]["status"] == "proven"
    it = five[borderline.id]
    assert it["signals"][0]["net_p_value"] == p  # the data did not change
    assert it["status"] == "improved" and it["capped_by"] == "multiple_comparisons"
    assert it["headline"] == (
        "Mention rate on this question is up 25.0 points since the fix. On its own this "
        "beats the control, but 5 fixes were read together and it does not survive the "
        "correction for that, so it is not counted as proven.")
    assert proof["summary"] == (
        "1 of 5 fixes read at 28 days shows a lift that beats the control, after correcting "
        "for 5 being tested together; 1 improved but not proven (each says why).")


# --------------------------------------------------------- the ship day ----

def test_the_ship_day_is_in_neither_window(db_session):
    b0, b1, a0, a1, length = _windows(DAY, HORIZON, 28)
    assert (b0, b1) == (DAY - timedelta(days=28), DAY)          # [ship - 28, ship)
    assert (a0, a1) == (DAY + timedelta(days=1), DAY + timedelta(days=29))
    assert length == 28 and (b1 - b0).days == (a1 - a0).days    # equal windows

    t, run = _tenant(db_session)
    _flat_controls(db_session, t, run)
    # One answer on each edge day; only the ones inside a window count.
    for day, named in ((DAY - timedelta(days=29), 0),   # before the before-window
                       (DAY - timedelta(days=28), 1),   # its first day
                       (DAY - timedelta(days=1), 1),    # its last day
                       (DAY, 1),                        # the ship day: neither
                       (DAY + timedelta(days=1), 0),    # the after-window's first day
                       (DAY + timedelta(days=28), 0),   # its last day
                       (DAY + timedelta(days=29), 1)):  # after it
        _answers(db_session, t, run, "best crm", day, 1, named)
    # Fifty answers on the ship day itself must not tip either side.
    _answers(db_session, t, run, "best crm", DAY, 50, 50)
    _fix(db_session, t)
    [it] = intervention_proof(db_session, t.id, today=HORIZON + timedelta(days=5))["items"]
    s = it["signals"][0]
    assert (s["before_n"], s["after_n"]) == (2, 2)
    assert (s["before"], s["after"]) == (100.0, 0.0)


# ----------------------------------------------------- detected experiments ----

BASE = {"has_price": False, "has_updated_date": True, "updated_on": "2026-03-01",
        "latest_year": 2026, "has_rating": False, "statistic_count": 6, "word_count": 600,
        "headings": ["Pricing"], "noindex": False, "fact_conflicts": []}
OWN = "https://acme.com/crm"
T0 = datetime(2026, 9, 1, tzinfo=UTC)


def _page(url, owner, features, **kw):
    return {"url": url, "owner": owner, "status": "ok", "features": features, **kw}


def _rec(db, t) -> Recommendation:
    rec = Recommendation(
        tenant_id=t.id, gap_ref="query:best crm::branch:web_search", branch="web_search",
        title="Build the page that answers “best crm”", action_text="x", priority=40,
        query_text="best crm", scope={"questions": ["best crm"], "families": []},
        targets=[{"kind": "Your page", "label": "acme.com/crm", "url": OWN}])
    db.add(rec)
    db.commit()
    return rec


def test_a_new_heading_alone_opens_no_experiment(db_session):
    new = {**BASE, "headings": ["Pricing", "Our story"]}
    [added] = diff(BASE, new, owner="brand")
    assert added["kind"] == "sections_added" and added["material"] is False
    # A section for a sub-search the brand is missing from is still material.
    [covered] = diff(BASE, {**BASE, "headings": ["Pricing", "CRM pricing in 2026 by plan"]},
                     owner="brand", subquestions=["crm pricing 2026"])
    assert covered["kind"] == "subquestion_covered" and covered["material"] is True

    t, _run = _tenant(db_session)
    _rec(db_session, t)  # an open play names the page, so a material change would open one
    record_crawl(db_session, t.id, [_page(OWN, "brand", BASE)], now=T0)
    out = record_crawl(db_session, t.id, [_page(OWN, "brand", new)], now=T0 + timedelta(days=7))
    # The change is kept for the record; it is not a test of anything.
    assert out == {"versions": 1, "changes": 1, "experiments": 0}
    assert db_session.exec(select(Intervention)).all() == []
    [ch] = db_session.exec(select(PageChange)).all()
    assert ch.kind == "sections_added" and ch.intervention_id is None

    # A material change on the next crawl does open one, and only one, with
    # the new heading of that crawl shown on it but not in what it is called.
    out = record_crawl(db_session, t.id, [
        _page(OWN, "brand", {**new, "has_price": True, "headings": [*new["headings"], "FAQ"]})],
        now=T0 + timedelta(days=14))
    assert out["changes"] == 2 and out["experiments"] == 1
    [fix] = db_session.exec(select(Intervention)).all()
    assert fix.source == "detected" and fix.description == "Prices are now stated on the page"
    linked = db_session.exec(select(PageChange).where(PageChange.intervention_id == fix.id)).all()
    assert sorted(c.kind for c in linked) == ["price_added", "sections_added"]


def test_one_page_opens_at_most_one_experiment_per_crawl(db_session):
    t, run = _tenant(db_session)
    listed = "https://reviews.example/best-crm"
    _answers(db_session, t, run, "best crm", (T0 + timedelta(days=2)).date(), 5, 0,
             cites=[listed])
    record_crawl(db_session, t.id, [_page(listed, "other", BASE)], now=T0)
    # The brand and two rivals all turn up on the page between two crawls:
    # one event, which used to open three experiments.
    out = record_crawl(db_session, t.id, [
        _page(listed, "other", BASE, brand_found=True, competitors_found=["Globex", "Initech"])],
        now=T0 + timedelta(days=7))
    assert out["changes"] == 2 and out["experiments"] == 1
    [fix] = db_session.exec(select(Intervention)).all()
    assert fix.subject == "" and fix.description == "You now appear on this page"

    # With only rivals turning up, the one experiment is the first rival's.
    other = "https://reviews.example/crm-tools"
    _answers(db_session, t, run, "crm tools", (T0 + timedelta(days=2)).date(), 5, 0,
             cites=[other])
    record_crawl(db_session, t.id, [_page(other, "other", BASE)], now=T0)
    out = record_crawl(db_session, t.id, [
        _page(other, "other", BASE, competitors_found=["Initech", "Globex"])],
        now=T0 + timedelta(days=7))
    assert out["experiments"] == 1
    subjects = [i.subject for i in db_session.exec(select(Intervention)).all()]
    assert sorted(subjects) == ["", "Globex"]


# ------------------------------------------------------ one calculation ----

def test_the_older_before_and_after_report_is_gone(client, login, db_session):
    from api import dashboards_service
    from api.dashboards import outcome
    from api.models import User

    assert not hasattr(dashboards_service, "interventions_report")
    assert not hasattr(outcome, "interventions_report")
    t, run = _tenant(db_session)
    user = User(email="m@acme.example", clerk_user_id="user_acme")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    login(user, org_id="org_acme")
    # A fix is still logged where it always was, and is read from /proof.
    made = client.post("/api/tenant/interventions",
                       json={"query_text": "best crm", "shipped_at": "2026-09-06"})
    assert made.status_code == 201
    assert client.get("/api/tenant/interventions").status_code == 405
    body = client.get("/api/tenant/proof").json()
    assert [i["id"] for i in body["items"]] == [made.json()["id"]]
    assert {"final", "verdict_on", "capped_by", "overlaps"} <= set(body["items"][0])


def test_today_is_the_default_day_of_reading(db_session):
    t, _run = _tenant(db_session)
    _fix(db_session, t, shipped=datetime.now(UTC) - timedelta(days=2))
    [it] = intervention_proof(db_session, t.id)["items"]
    assert it["status"] == "awaiting" and it["final"] is False
    assert date.fromisoformat(it["verdict_on"]) > datetime.now(UTC).date()
