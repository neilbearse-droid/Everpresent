"""Recommendations that learn from measured outcomes (api.learning_service).

The ranking must be exactly the table's until a kind of fix has a long
enough measured record, move only within a stated limit after that, and
never carry anything about one client into another client's payload."""

import json
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta

import pytest
from sqlmodel import select

from api import impact as odds
from api import learning_service, recommendations_service
from api.impact import learned_odds
from api.models import (
    FixOutcome,
    Intervention,
    Recommendation,
    Tenant,
    User,
)

AFTER = datetime(2027, 2, 10, tzinfo=UTC)    # after the strict verdicts
BEFORE = datetime(2026, 12, 20, tzinfo=UTC)  # before them


def _tenant(db, slug: str) -> Tenant:
    t = Tenant(name=f"Client {slug}", slug=slug, clerk_org_id=f"org_{slug}")
    db.add(t)
    db.commit()
    return t


_n = 0


def _final(db, t: Tenant, status: str, *, play: str = "web_search", category: str = "content",
           prior: float | None = 0.48, control: bool = True, final: bool = True,
           measured_at: datetime = AFTER, subject: str = "", question: str = "",
           shipped_at: datetime | None = None) -> FixOutcome:
    """One fix and its stored outcome. Each gets its own question and ship
    date a window apart, so none overlaps another unless a test says so."""
    global _n
    _n += 1
    item = Intervention(
        tenant_id=t.id, query_text=question or f"secret question {t.slug} {_n}",
        description=f"Rewrote the {t.slug} pricing page", url=f"https://{t.slug}.example/p{_n}",
        shipped_at=shipped_at or datetime(2020, 1, 1, tzinfo=UTC) + timedelta(days=40 * _n),
        play=play, category=category, subject=subject,
        predicted={"score": 1.0, "odds": prior} if prior is not None else {"score": 1.0})
    item.questions = [item.query_text]
    db.add(item)
    db.flush()
    out = FixOutcome(
        tenant_id=t.id, intervention_id=item.id, status=status, final=final,
        measured_at=measured_at, window_days=28,
        signals=[{"key": "mentions", "net_p_value": 0.01 if control else None}])
    db.add(out)
    db.commit()
    return out


def _many(db, t, proven: int, flat: int, **kw) -> None:
    for _ in range(proven):
        _final(db, t, "proven", **kw)
    for _ in range(flat):
        _final(db, t, "no_change", **kw)


# ---- the update itself ------------------------------------------------------

def test_posterior_is_the_beta_update_and_applies_only_from_the_minimum():
    # Prior 0.48 worth 20 outcomes is Beta(9.6, 10.4); 3 proven of 11 gives
    # Beta(12.6, 18.4), mean 12.6 / 31.
    got = learned_odds(0.48, 11, 3)
    assert got["posterior"] == pytest.approx(12.6 / 31, abs=1e-4)
    assert got["factor"] == pytest.approx((12.6 / 31) / 0.48, abs=1e-3)
    assert got["applied"] and not got["capped"]
    # One outcome short of the minimum: the posterior is reported, the factor
    # is exactly 1.
    short = learned_odds(0.48, odds.LEARNING_MIN_TRIALS - 1, 0)
    assert short["factor"] == 1.0 and not short["applied"]
    assert short["posterior"] == pytest.approx(9.6 / 27, abs=1e-4)
    assert learned_odds(0.48, 0, 0) == {
        "prior": 0.48, "posterior": 0.48, "factor": 1.0, "applied": False, "capped": False}
    # No usable prior: nothing to compare against, nothing applied.
    assert learned_odds(0.0, 50, 50)["factor"] == 1.0


def test_the_factor_is_held_within_the_limit_either_way():
    # (0.1 x 20 + 10) / 30 = 0.4, four times the table: held at 2.
    up = learned_odds(0.1, 10, 10)
    assert up["posterior"] == pytest.approx(0.4) and up["factor"] == odds.LEARNING_MAX_STEP
    assert up["capped"]
    # (0.9 x 20 + 0) / 60 = 0.3, a third of the table: held at a half.
    down = learned_odds(0.9, 40, 0)
    assert down["posterior"] == pytest.approx(0.3)
    assert down["factor"] == 1 / odds.LEARNING_MAX_STEP and down["capped"]


# ---- the track record -------------------------------------------------------

def test_trials_pool_across_tenants_and_everything_else_is_left_out_by_reason(db_session):
    a, b = _tenant(db_session, "alpha"), _tenant(db_session, "beta")
    _many(db_session, a, proven=2, flat=3)
    _many(db_session, b, proven=1, flat=2)
    _final(db_session, b, "worse")
    _final(db_session, b, "improved")                      # failed the correction: a trial
    _final(db_session, a, "not_enough_data")
    _final(db_session, a, "confounded")
    _final(db_session, a, "improved", control=False)       # a rise with no control
    _final(db_session, a, "proven", measured_at=BEFORE)    # the older, looser rule
    _final(db_session, a, "proven", prior=None)            # no odds kept with the fix
    _final(db_session, a, "proven", subject="Rivalco")     # a rival's page change
    _final(db_session, a, "proven", final=False)           # not a verdict yet
    _final(db_session, a, "early")                         # never a verdict
    _final(db_session, a, "proven", play="", category="")  # no kind
    _final(db_session, a, "proven", play="", category="reviews")  # falls back to the area

    rec = learning_service.track_record(db_session)
    web = rec["web_search"]
    assert (web.trials, web.successes) == (10, 3)
    assert dict(web.by_tenant) == {a.id: [5, 2], b.id: [5, 1]}
    assert dict(web.left_out) == {
        "not_enough_data": 1, "confounded": 1, "no_control": 1, "before_strict_verdicts": 1,
        "no_recorded_odds": 1, "rival": 1, "not_a_verdict": 1}
    assert web.prior == pytest.approx(0.48)
    assert (rec["reviews"].trials, rec["reviews"].successes) == (1, 1)
    assert dict(rec["(no kind)"].left_out) == {"no_kind": 1} and rec["(no kind)"].trials == 0


def test_a_rise_sharing_its_answers_with_another_fix_is_left_out(db_session):
    a = _tenant(db_session, "alpha")
    ship = datetime(2027, 1, 5, tzinfo=UTC)
    _final(db_session, a, "improved", question="best crm", shipped_at=ship)
    _final(db_session, a, "improved", question="best crm", shipped_at=ship + timedelta(days=3))
    _final(db_session, a, "improved", question="crm pricing", shipped_at=ship)
    web = learning_service.track_record(db_session)["web_search"]
    assert web.trials == 1 and web.successes == 0
    assert dict(web.left_out) == {"overlap": 2}


def test_demo_client_outcomes_teach_nothing(db_session):
    from api.demo_client import SLUG

    demo, real = _tenant(db_session, SLUG), _tenant(db_session, "alpha")
    _many(db_session, demo, proven=12, flat=0)
    _many(db_session, real, proven=0, flat=2)
    web = learning_service.track_record(db_session)["web_search"]
    assert (web.trials, web.successes) == (2, 0)
    assert web.left_out["demo"] == 12 and demo.id not in web.by_tenant


def test_an_outcome_marked_not_final_again_drops_out(db_session):
    a = _tenant(db_session, "alpha")
    _many(db_session, a, proven=1, flat=1)
    out = _final(db_session, a, "proven")
    assert learning_service.track_record(db_session)["web_search"].trials == 3
    out.final = False
    db_session.add(out)
    db_session.commit()
    web = learning_service.track_record(db_session)["web_search"]
    assert (web.trials, web.successes) == (2, 1)


# ---- ranking ----------------------------------------------------------------

@pytest.fixture
def demo(db_session, monkeypatch, tmp_path):
    """A realistic playbook: the demo client's, with every kind of play."""
    from api.config import get_settings
    from api.demo_client import SLUG, build_demo_client

    monkeypatch.setattr(get_settings(), "raw_storage_dir", str(tmp_path))
    build_demo_client(db_session)
    return db_session.exec(select(Tenant).where(Tenant.slug == SLUG)).one()


def _table_points(reach, *, control, evidence, directness=1.0, severity=1.0, risk=0.0,
                  floor=0.0, **_kw) -> float:
    """The score as it was before anything learned, written out here so the
    test does not lean on the code it is checking."""
    table = (odds.CONTROL_WEIGHT.get(control, 0.3) * odds.EVIDENCE_WEIGHT.get(evidence, 0.4)
             * max(0.0, min(1.0, directness)))
    exposed = max(reach.gap, risk * reach.share) if reach else 0.0
    return max(100 * exposed * table * severity, floor)


def _spy_on_ranking(monkeypatch) -> list[tuple[dict, dict]]:
    calls: list[tuple[dict, dict]] = []
    real = recommendations_service.impact

    def spy(reach, **kw):
        out = real(reach, **kw)
        calls.append(({"reach": reach, **kw}, out))
        return out

    monkeypatch.setattr(recommendations_service, "impact", spy)
    return calls


def _listed(db, tenant) -> list[Recommendation]:
    return recommendations_service.ranked_open(db, tenant.id)


def test_with_no_outcomes_every_score_is_the_tables_exactly(demo, db_session, monkeypatch):
    calls = _spy_on_ranking(monkeypatch)
    recommendations_service.generate_recommendations(db_session, demo)
    assert len(calls) >= 15 and len({c[0]["control"] for c in calls}) == 3
    for kw, out in calls:
        reach = kw.pop("reach")
        assert kw["learned"] is None
        assert out["score"] == round(_table_points(reach, **kw), 2)
        assert "learned" not in out
    for r in _listed(db_session, demo):
        assert "learned" not in r.impact
        assert r.priority == odds.priority_of(r.impact["score"])


def test_below_the_minimum_nothing_moves_and_no_line_is_shown(demo, db_session, client, login):
    before = {r.gap_ref: (r.priority, r.impact["score"]) for r in _listed(db_session, demo)}
    other = _tenant(db_session, "alpha")
    _many(db_session, other, proven=odds.LEARNING_MIN_TRIALS - 1, flat=0)
    recommendations_service.generate_recommendations(db_session, demo)
    after = _listed(db_session, demo)
    assert {r.gap_ref: (r.priority, r.impact["score"]) for r in after} == before
    assert all("learned" not in r.impact for r in after)

    user = User(email="m@alpha.example", clerk_user_id="user_alpha")
    db_session.add(user)
    db_session.commit()
    login(user, org_id="org_alpha")
    body = client.get("/api/tenant/learning").json()
    assert body["kinds"] == {}  # not "7 of 7": below the minimum nothing is said
    assert learning_service.track_record_line(7, 7) == ""


def test_above_the_minimum_only_that_kind_moves_and_by_the_stated_factor(
        demo, db_session, monkeypatch):
    base = _listed(db_session, demo)
    other, third = _tenant(db_session, "alpha"), _tenant(db_session, "beta")
    _many(db_session, other, proven=2, flat=5)
    _many(db_session, third, proven=1, flat=3)
    # 3 of 11 against a prior of 0.48: (9.6 + 3) / 31 over 0.48.
    factor = round((12.6 / 31) / 0.48, 3)
    assert factor == 0.847

    calls = _spy_on_ranking(monkeypatch)
    recommendations_service.generate_recommendations(db_session, demo)
    scaled = 0
    for kw, out in calls:
        reach = kw.pop("reach")
        table = _table_points(reach, **kw)
        if kw["learned"]:
            scaled += 1
            assert kw["learned"] == {"kind": "web_search", "trials": 11, "successes": 3,
                                     "factor": factor}
            assert out["learned"] == kw["learned"]
            assert out["score"] == round(table * factor, 2)
        else:
            assert out["score"] == round(table, 2) and "learned" not in out
    assert scaled >= 2

    now = _listed(db_session, demo)
    was = {r.gap_ref: r.impact["score"] for r in base}
    for r in now:
        if r.branch == "web_search":
            assert r.impact["learned"]["factor"] == factor
            assert r.impact["score"] <= was[r.gap_ref]
            assert r.evidence and r.why  # the evidence grade is not the track record
        else:
            assert "learned" not in r.impact and r.impact["score"] == was[r.gap_ref]
    # Order: the cards of other kinds keep their order among themselves, and
    # so do the cards of the kind that moved.
    for keep in (lambda r: r.branch != "web_search", lambda r: r.branch == "web_search"):
        assert ([r.gap_ref for r in now if keep(r)]
                == [r.gap_ref for r in base if keep(r)])


def test_a_lucky_run_cannot_more_than_double_a_score(demo, db_session):
    base = {r.gap_ref: r.impact["score"] for r in _listed(db_session, demo)}
    other = _tenant(db_session, "alpha")
    _many(db_session, other, proven=30, flat=0, play="training", category="third_party",
          prior=0.06)
    recommendations_service.generate_recommendations(db_session, demo)
    moved = [r for r in _listed(db_session, demo) if r.branch == "training"]
    assert moved
    for r in moved:
        assert r.impact["learned"] == {"kind": "training", "trials": 30, "successes": 30,
                                       "factor": odds.LEARNING_MAX_STEP}
        assert r.impact["score"] == pytest.approx(2 * base[r.gap_ref], abs=0.011)


def test_a_fix_logged_from_a_card_records_the_tables_odds(demo, db_session):
    from api.fixes_service import snapshot_of

    rec = next(r for r in _listed(db_session, demo) if r.branch == "web_search")
    snap = snapshot_of(rec)
    # Who acts x evidence x directness: at most the first two, never zero.
    ceiling = odds.CONTROL_WEIGHT[rec.control] * odds.EVIDENCE_WEIGHT[rec.evidence]
    assert 0 < snap["predicted"]["odds"] <= ceiling + 1e-9
    assert snap["predicted"]["odds"] == rec.impact["odds"]
    assert odds.table_odds("own", "strong", 0.5) == pytest.approx(0.4)


def test_ranking_falls_back_to_the_table_if_the_record_cannot_be_read(
        demo, db_session, monkeypatch):
    before = {r.gap_ref: r.impact["score"] for r in _listed(db_session, demo)}

    def boom(_session):
        raise RuntimeError("no record")

    monkeypatch.setattr(learning_service, "track_record", boom)
    recommendations_service.generate_recommendations(db_session, demo)
    assert {r.gap_ref: r.impact["score"] for r in _listed(db_session, demo)} == before
    assert learning_service.learned_for("web_search") is None  # nothing left in force


# ---- what a client sees -----------------------------------------------------

@pytest.fixture
def two(db_session):
    a, b = _tenant(db_session, "alpha"), _tenant(db_session, "beta")
    _many(db_session, a, proven=1, flat=1)
    _many(db_session, b, proven=2, flat=7)
    _many(db_session, b, proven=1, flat=2, play="reviews", category="reviews")
    users = {}
    for t in (a, b):
        users[t.slug] = User(email=f"m@{t.slug}.example", clerk_user_id=f"user_{t.slug}")
        db_session.add(users[t.slug])
    db_session.commit()
    return a, b, users


def test_the_card_line_states_counts_and_the_clients_own(client, login, two):
    _a, _b, users = two
    login(users["alpha"], org_id="org_alpha")
    body = client.get("/api/tenant/learning").json()
    assert set(body["kinds"]) == {"web_search"}  # reviews has 3 outcomes: nothing said
    web = body["kinds"]["web_search"]
    assert (web["trials"], web["successes"], web["own_trials"], web["own_successes"]) == (
        11, 3, 2, 1)
    assert web["line"] == ("Fixes like this, measured on this platform: 3 of 11 showed a "
                           "proven lift at 28 days. Your own fixes of this kind: 1 of 2.")
    assert "%" not in web["line"]

    login(users["beta"], org_id="org_beta")
    theirs = client.get("/api/tenant/learning").json()["kinds"]["web_search"]
    assert (theirs["trials"], theirs["own_trials"], theirs["own_successes"]) == (11, 9, 2)


def test_nothing_identifying_another_client_reaches_the_payload(client, login, two, db_session):
    _a, b, users = two
    login(users["alpha"], org_id="org_alpha")
    # No request-side way to ask for another client's record.
    resp = client.get("/api/tenant/learning", params={"slug": "beta", "tenant_id": b.id})
    assert resp.status_code == 200
    text = json.dumps(resp.json()).lower()
    theirs = db_session.exec(select(Intervention).where(Intervention.tenant_id == b.id)).all()
    assert theirs
    for needle in ("beta", "secret question", "pricing page", ".example", "org_",
                   *(i.query_text for i in theirs), *(i.url for i in theirs)):
        assert needle.lower() not in text, needle
    assert resp.json()["kinds"]["web_search"]["own_trials"] == 2
    # Only counts and the sentence built from them.
    assert set(resp.json()["kinds"]["web_search"]) == {
        "trials", "successes", "own_trials", "own_successes", "line"}
    for banned in ("cost", "spend", "price", "tier", "prior", "posterior", "tenants"):
        assert banned not in text


def test_the_recommendation_payload_says_when_ranking_was_adjusted(
        demo, db_session, client, login):
    other = _tenant(db_session, "alpha")
    _many(db_session, other, proven=3, flat=8)
    recommendations_service.generate_recommendations(db_session, demo)
    demo.clerk_org_id = "org_demo"
    db_session.add(demo)
    user = User(email="m@demo.example", clerk_user_id="user_demo")
    db_session.add(user)
    db_session.commit()
    login(user, org_id="org_demo")
    cards = client.get("/api/tenant/recommendations").json()
    web = [c for c in cards if c["branch"] == "web_search" and c["status"] == "open"]
    assert web and all(c["impact"]["learned"] == {
        "kind": "web_search", "trials": 11, "successes": 3, "factor": 0.847} for c in web)
    assert all("learned" not in (c["impact"] or {}) for c in cards
               if c["branch"] != "web_search")
    assert "alpha" not in json.dumps(cards).lower()


def test_client_route_needs_a_tenant(client, login, two):
    _a, _b, users = two
    login(users["alpha"], org_id=None)
    assert client.get("/api/tenant/learning").status_code == 403
    login(users["alpha"], org_id="org_never_provisioned")
    assert client.get("/api/tenant/learning").status_code == 403


# ---- the operator's view ----------------------------------------------------

def test_admin_route_refuses_a_non_admin(client, login, two):
    _a, _b, users = two
    login(users["alpha"], org_id="org_alpha")
    assert client.get("/api/admin/learning").status_code == 403


def test_calibration_view_sets_the_table_against_what_was_measured(
        client, login, two, db_session):
    a, _b, _users = two
    _final(db_session, a, "confounded")
    _final(db_session, a, "improved", control=False)
    admin = User(email="owner@example.com", clerk_user_id="user_sa", is_superadmin=True)
    db_session.add(admin)
    db_session.commit()
    login(admin)
    body = client.get("/api/admin/learning", params={"slug": "alpha"}).json()
    rows = {r["kind"]: r for r in body["kinds"]}
    web = rows["web_search"]
    assert (web["prior"], web["trials"], web["successes"], web["tenants"]) == (0.48, 11, 3, 2)
    assert web["posterior"] == pytest.approx(12.6 / 31, abs=1e-4)
    assert web["applied"] and web["factor"] == 0.847 and web["status"] == "x0.847"
    assert (web["own_trials"], web["own_successes"]) == (2, 1)
    assert web["left_out"] == {"confounded": 1, "no_control": 1} and web["left_out_total"] == 2
    reviews = rows["reviews"]
    assert reviews["factor"] is None and not reviews["applied"]
    assert reviews["status"] == "table odds: not enough outcomes"
    assert reviews["posterior"] == pytest.approx((0.48 * 20 + 1) / 23, abs=1e-4)
    assert body["since"] == "2027-01-01" and body["min_trials"] == odds.LEARNING_MIN_TRIALS
    assert set(web["left_out"]) <= set(body["reasons"])
    assert client.get("/api/admin/learning", params={"slug": "nope"}).status_code == 404


@contextmanager
def _in_force(records):
    token = learning_service._ACTIVE.set(records)  # noqa: SLF001
    try:
        yield
    finally:
        learning_service._ACTIVE.reset(token)  # noqa: SLF001


def test_rank_scales_the_floor_too_and_sets_the_sort_key():
    rec = learning_service.KindRecord("own_page", trials=10, successes=0, priors=[0.6] * 10)
    play = recommendations_service.Play(
        gap_ref="own_page:x", branch="own_page", title="t", action_text="a", priority=0,
        evidence="official", why="w", category="accuracy", control="own")
    plain = recommendations_service._rank(  # noqa: SLF001
        play, None, floor=odds.FLOOR_NOINDEX).impact["score"]
    assert plain == odds.FLOOR_NOINDEX
    with _in_force({"own_page": rec}):
        ranked = recommendations_service._rank(play, None, floor=odds.FLOOR_NOINDEX)  # noqa: SLF001
    # (0.6 x 20 + 0) / 30 = 0.4, two thirds of the table.
    assert ranked.impact["learned"]["factor"] == 0.667
    assert ranked.impact["score"] == round(odds.FLOOR_NOINDEX * 0.667, 2)
    assert ranked.priority == odds.priority_of(ranked.impact["score"])
