"""Discovery: questions and rivals a tenant should be tracking, questions
worth pausing, and the request -> approval workflow."""

from datetime import timedelta

import pytest
from sqlmodel import select

from api import discovery_service as ds
from api.models import (
    AuditLog,
    BrandProfile,
    Citation,
    Competitor,
    FanoutShard,
    Mention,
    Query,
    Result,
    ResultVariant,
    Run,
    SurfaceCode,
    Tenant,
    TrackingSuggestion,
    UntrackedMention,
    User,
    utcnow,
)


def _tenant(db, slug="acme", org="org_acme", plan="custom", brand="Acme"):
    t = Tenant(name=brand, slug=slug, clerk_org_id=org, plan=plan)
    db.add(t)
    db.commit()
    db.add(BrandProfile(tenant_id=t.id, brand_name=brand, aliases=[],
                        domains=[f"{brand.lower()}.com"]))
    db.add(Competitor(tenant_id=t.id, name="Globex", aliases=["Globex CRM"]))
    db.add_all([
        Query(tenant_id=t.id, text="What is the best CRM for a small business?"),
        Query(tenant_id=t.id, text="Which CRM is cheapest?"),
        Query(tenant_id=t.id, text="Is Acme any good?", branded=True, corpus_tag="brand"),
    ])
    db.commit()
    return t


def _run(db, t, days_ago=1):
    run = Run(tenant_id=t.id, created_at=utcnow() - timedelta(days=days_ago))
    db.add(run)
    db.commit()
    return run


def _answer(db, t, run, query, surface="openai_api", subs=(), days_ago=1, searches=0,
            read=True, variant=ResultVariant.search):
    r = Result(run_id=run.id, tenant_id=t.id, query_text=query, persona_name="Generic",
               persona_segment="generic", surface=SurfaceCode(surface), variant=variant,
               fanout_queries=list(subs), web_search_calls=searches,
               entities_version="entities-v1" if read else "",
               created_at=utcnow() - timedelta(days=days_ago))
    db.add(r)
    db.commit()
    return r


def _names(db, t, result, *names):
    for n in names:
        db.add(UntrackedMention(result_id=result.id, tenant_id=t.id, entity_name=n))
    db.commit()


def _mention(db, t, result, name, kind="competitor"):
    db.add(Mention(result_id=result.id, tenant_id=t.id, entity_type=kind, entity_name=name,
                   position=0, rank=1))
    db.commit()


Q1 = "What is the best CRM for a small business?"
Q2 = "Which CRM is cheapest?"


def _rows(db, t, kind=None, status=None):
    rows = db.exec(select(TrackingSuggestion).where(TrackingSuggestion.tenant_id == t.id)).all()
    return [r for r in rows if (kind is None or r.kind == kind)
            and (status is None or r.status == status)]


# --- questions from sub-searches ------------------------------------------------


def _subsearch_data(db, t):
    """One sub-search worth tracking and one of each kind that is left out."""
    run_a, run_b = _run(db, t, 3), _run(db, t, 1)
    good = "crm with built-in invoicing for freelancers"
    subs = [
        good,
        "best crm for small business",              # a tracked question restated
        "site:acme.com pricing plans page",         # limited to one site
        "acme.com",                                 # names only the brand
        "crm pricing",                              # a keyword string, under 3 words
        "acme crm onboarding time",                 # names the brand: filed as branded
    ]
    _answer(db, t, run_a, Q1, "openai_api", subs, 3)
    _answer(db, t, run_a, Q2, "gemini_api", subs, 3)
    _answer(db, t, run_b, Q1, "gemini_api", [good.upper(), *subs[1:]], 1)
    # Seen on two answers only: below the threshold.
    _answer(db, t, run_b, Q2, "openai_api", ["which crm has the best mobile app"], 1)
    _answer(db, t, run_b, Q1, "openai_api", ["which crm has the best mobile app"], 1)
    return good


def test_subsearches_become_question_suggestions_with_evidence(db_session):
    t = _tenant(db_session)
    good = _subsearch_data(db_session, t)
    scan = ds.refresh(db_session, t.id)
    rows = {r.text: r for r in _rows(db_session, t, "question")}
    assert set(rows) == {good, "acme crm onboarding time"}
    ev = rows[good].evidence
    assert ev["answers"] == 3 and ev["question_count"] == 2 and ev["runs"] == 2
    assert ev["engines"] == ["ChatGPT", "Gemini"]
    assert ev["will_be_branded"] is False
    assert "on 3 answers" in ev["summary"] and "2 questions you track" in ev["summary"]
    # Naming the brand does not drop it; it is flagged as a branded question.
    assert rows["acme crm onboarding time"].evidence["will_be_branded"] is True
    # Each exclusion is counted, so the screen can say what was left out.
    assert scan["questions"]["left_out"] == {
        "restated": 1, "site": 1, "navigational": 1, "short": 1}
    assert rows[good].status == "suggested" and rows[good].key == good


def test_left_out_reasons():
    tracked = [Q1]
    names = ["Acme", "acme.com"]
    assert ds.left_out_reason("what is the best crm for a small business", tracked, names) == \
        "restated"
    assert ds.left_out_reason("best small business crm", tracked, names) == "restated"
    assert ds.left_out_reason("site:g2.com crm reviews 2026", tracked, names) == "site"
    assert ds.left_out_reason("Acme", tracked, names) == "navigational"
    assert ds.left_out_reason("g2.com", tracked, names) == "navigational"
    assert ds.left_out_reason("crm reviews", tracked, names) == "short"
    assert ds.left_out_reason("crm with invoicing for freelancers", tracked, names) is None
    # Sharing a topic with a tracked question is not a restatement.
    assert ds.left_out_reason("best crm for a small law firm", tracked, names) is None


def test_branded_parents_and_reprobe_evidence(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    sub = "how long does crm onboarding take"
    for _ in range(3):
        # Sub-searches of a branded question are not evidence of demand.
        _answer(db_session, t, run, "Is Acme any good?", "openai_api",
                ["acme reviews from real users"])
        _answer(db_session, t, run, Q1, "gemini_api", [sub])
    db_session.add(FanoutShard(tenant_id=t.id, run_id=run.id, parent_query_text=Q1,
                               shard_text=sub, shard_norm=sub, source="reprobed",
                               brand_present=False, probe_surface="gemini_api",
                               winners=["Globex"]))
    db_session.commit()
    ds.refresh(db_session, t.id)
    rows = _rows(db_session, t, "question")
    assert [r.text for r in rows] == [sub]
    assert rows[0].evidence["asked_alone"] == {
        "named": False, "engine": "Gemini", "rivals": ["Globex"]}
    assert "did not name or cite you (1 sample)" in rows[0].evidence["summary"]


def test_old_answers_are_outside_the_window(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t, 40)
    for _ in range(4):
        _answer(db_session, t, run, Q1, "openai_api", ["crm for a two person agency"], 40)
    ds.refresh(db_session, t.id)
    assert _rows(db_session, t) == []


# --- rivals from untracked names -------------------------------------------------


def _rival_data(db, t):
    run_old, run_new = _run(db, t, 20), _run(db, t, 2)
    # 12 read answers in each half of the window.
    old = [_answer(db, t, run_old, Q1 if i % 2 else Q2,
                   "openai_api" if i % 2 else "gemini_api", days_ago=20) for i in range(12)]
    new = [_answer(db, t, run_new, Q1 if i % 2 else Q2,
                   "openai_api" if i % 2 else "gemini_api", days_ago=2) for i in range(12)]
    # Initech: 2 early, 6 late, two engines.
    for r in old[:2] + new[:6]:
        _names(db, t, r, "Initech")
    for r in new[:3]:
        db.add(Citation(result_id=r.id, tenant_id=t.id, url="https://www.initech.com/crm",
                        domain="www.initech.com"))
        db.add(Citation(result_id=r.id, tenant_id=t.id, url="https://g2.com/x",
                        domain="g2.com"))
    # Below the answer threshold.
    for r in new[:4]:
        _names(db, t, r, "Hooli")
    # Enough answers, one engine only.
    for r in [x for x in old + new if x.surface == SurfaceCode.openai_api][:6]:
        _names(db, t, r, "Umbrella")
    # Already tracked (rows written before it was added to the rival list).
    for r in new[:6]:
        _names(db, t, r, "Globex CRM")
    db.commit()


def test_untracked_names_become_rival_suggestions(db_session):
    t = _tenant(db_session)
    _rival_data(db_session, t)
    ds.refresh(db_session, t.id)
    rows = _rows(db_session, t, "rival")
    assert [r.text for r in rows] == ["Initech"]
    ev = rows[0].evidence
    assert ev["answers"] == 8 and ev["answers_read"] == 24
    assert ev["share_pct"] == 33.3 and ev["engines"] == ["ChatGPT", "Gemini"]
    assert ev["first_half"] == {"named": 2, "answers": 12, "share_pct": 16.7}
    assert ev["second_half"] == {"named": 6, "answers": 12, "share_pct": 50.0}
    assert ev["trend"] == "higher"
    assert "not a tested change" in ev["summary"]
    # The rival's own site, not the review site cited beside it.
    assert ev["domain"] == "initech.com" and ev["domain_answers"] == 3
    assert sorted(ev["questions"]) == sorted([Q1, Q2])


def test_rival_domain_is_omitted_when_it_cannot_be_inferred(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    for i in range(6):
        r = _answer(db_session, t, run, Q1, "openai_api" if i % 2 else "gemini_api")
        _names(db_session, t, r, "Initech")
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url="https://g2.com/x",
                                domain="g2.com"))
    db_session.commit()
    ds.refresh(db_session, t.id)
    ev = _rows(db_session, t, "rival")[0].evidence
    assert "domain" not in ev
    # Six answers in one half: the halves are not compared.
    assert ev["trend"] == "not_enough_data"


def test_answers_not_read_for_names_are_not_in_the_share(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    for _ in range(6):
        _answer(db_session, t, run, Q1, read=False)
    scan = ds.refresh(db_session, t.id)
    assert scan["rivals"] == {"answers_read": 0}
    assert _rows(db_session, t, "rival") == []


# --- questions gone stale -----------------------------------------------------------


def _stale_data(db, t, *, named=True, searches=0, surface="openai_api", query=Q1):
    out = []
    for days in (20, 10, 2):
        run = _run(db, t, days)
        for _ in range(3):
            r = _answer(db, t, run, query, surface, days_ago=days, searches=searches)
            if named:
                _mention(db, t, r, "Acme", "brand")
            _mention(db, t, r, "Globex")
            out.append(r)
    return out


def test_always_named_question_is_a_pause_candidate(db_session):
    t = _tenant(db_session)
    _stale_data(db_session, t, named=True, searches=2)
    ds.refresh(db_session, t.id)
    rows = _rows(db_session, t, "pause")
    assert [r.text for r in rows] == [Q1]
    ev = rows[0].evidence
    assert ev["reason"] == "always_named" and ev["answers"] == 9 and ev["named"] == 9
    assert ev["runs"] == 3 and "named in all 9" in ev["summary"]


def test_no_search_and_no_change_is_a_pause_candidate(db_session):
    t = _tenant(db_session)
    _stale_data(db_session, t, named=False, searches=0)
    ds.refresh(db_session, t.id)
    ev = _rows(db_session, t, "pause")[0].evidence
    assert ev["reason"] == "nothing_moved" and ev["named"] == 0
    assert "does not close the gap" in ev["summary"]


@pytest.mark.parametrize("case", ["searched", "changed", "uncounted_engine", "too_few"])
def test_questions_that_can_still_move_are_not_pause_candidates(db_session, case):
    t = _tenant(db_session)
    if case == "searched":
        _stale_data(db_session, t, named=False, searches=1)
    elif case == "changed":
        rows = _stale_data(db_session, t, named=False)
        _mention(db_session, t, rows[-1], "Acme", "brand")
    elif case == "uncounted_engine":
        # AI Overviews always search and report no count: "did not search"
        # cannot be said of them.
        _stale_data(db_session, t, named=False, surface="google_aio")
    else:
        run = _run(db_session, t, 2)
        for _ in range(9):  # nine answers, but one run on one day
            _mention(db_session, t, _answer(db_session, t, run, Q1, days_ago=2), "Acme",
                     "brand")
    ds.refresh(db_session, t.id)
    assert _rows(db_session, t, "pause") == []


def test_the_only_competitive_question_is_never_a_pause_candidate(db_session):
    t = _tenant(db_session)
    q2 = db_session.exec(select(Query).where(Query.text == Q2)).one()
    q2.active = False
    db_session.add(q2)
    db_session.commit()
    _stale_data(db_session, t, named=True)
    ds.refresh(db_session, t.id)
    assert _rows(db_session, t, "pause") == []


# --- dedupe ---------------------------------------------------------------------


def test_refresh_does_not_duplicate_and_dismissal_sticks(db_session):
    t = _tenant(db_session)
    good = _subsearch_data(db_session, t)
    ds.refresh(db_session, t.id)
    ds.refresh(db_session, t.id)
    rows = _rows(db_session, t, "question")
    assert len(rows) == 2
    row = next(r for r in rows if r.text == good)
    ds.dismiss_suggestion(db_session, t, row.id, "jo@acme.example")
    db_session.commit()
    ds.refresh(db_session, t.id)
    again = [r for r in _rows(db_session, t, "question") if r.key == good]
    assert len(again) == 1 and again[0].status == "dismissed"
    assert again[0].decided_by == "client"


def test_a_suggestion_the_data_no_longer_supports_is_removed(db_session):
    t = _tenant(db_session)
    good = _subsearch_data(db_session, t)
    ds.refresh(db_session, t.id)
    # The question is added by another route: it is tracked now.
    db_session.add(Query(tenant_id=t.id, text=good))
    db_session.commit()
    ds.refresh(db_session, t.id)
    assert good not in [r.text for r in _rows(db_session, t, "question")]


# --- the workflow over HTTP ---------------------------------------------------------


@pytest.fixture()
def member(db_session):
    user = User(email="jo@acme.example", clerk_user_id="user_jo")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


@pytest.fixture()
def operator(db_session):
    user = User(email="ops@example.com", clerk_user_id="user_ops", is_superadmin=True)
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


def _audit(db, t):
    return [a.action for a in db.exec(select(AuditLog).where(AuditLog.tenant_id == t.id)).all()]


def test_empty_state(client, login, db_session, member):
    t = _tenant(db_session)
    login(member, org_id="org_acme")
    body = client.get("/api/tenant/discovery").json()
    assert body["questions"] == body["rivals"] == body["pauses"] == body["requests"] == []
    assert body["window_days"] == 28
    assert body["plan"] == {"plan": "Custom", "active": 3, "max": None, "full": False}
    assert body["scan"]["rivals"] == {"answers_read": 0}
    assert _rows(db_session, t) == []


def test_no_cost_fields_reach_the_client(client, login, db_session, member):
    t = _tenant(db_session)
    _subsearch_data(db_session, t)
    _rival_data(db_session, t)
    login(member, org_id="org_acme")
    text = client.get("/api/tenant/discovery").text.lower()
    for word in ("cost", "usd", "spend", "price", "tier"):
        assert word not in text.replace("crm pricing", "")


def test_request_then_approve_adds_the_question_and_audits(client, login, db_session, member,
                                                           operator):
    t = _tenant(db_session)
    good = _subsearch_data(db_session, t)
    login(member, org_id="org_acme")
    body = client.get("/api/tenant/discovery").json()
    sid = next(q["id"] for q in body["questions"] if q["text"] == good)
    # The client rewords the search string into a question.
    asked = "Which CRM has invoicing built in for freelancers?"
    resp = client.post(f"/api/tenant/discovery/{sid}/request", json={"text": asked})
    assert resp.status_code == 200 and resp.json()["status"] == "requested"
    assert resp.json()["evidence"]["searched_as"] == good
    # Nothing is tracked until the operator approves.
    assert db_session.exec(select(Query).where(Query.text == asked)).first() is None
    body = client.get("/api/tenant/discovery").json()
    assert [r["text"] for r in body["requests"]] == [asked]
    assert good not in [q["text"] for q in body["questions"]]
    # A client cannot approve.
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve"
                       ).status_code == 403
    assert client.get("/api/admin/tenants/acme/tracking-requests").status_code == 403

    login(operator)
    listed = client.get("/api/admin/tenants/acme/tracking-requests").json()
    assert [r["id"] for r in listed["open"]] == [sid]
    resp = client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve")
    assert resp.status_code == 200, resp.text
    query = db_session.exec(select(Query).where(Query.text == asked)).one()
    assert query.active and not query.branded and query.corpus_tag == "core"
    assert resp.json()["query_id"] == query.id
    row = db_session.get(TrackingSuggestion, sid)
    assert row.status == "approved" and row.decided_by == "ops@example.com"
    assert row.requested_by == "jo@acme.example" and row.decided_at is not None
    audit = _audit(db_session, t)
    assert any(a.startswith(f"discovery.request question #{sid}") for a in audit)
    assert any(a.startswith(f"discovery.approve acme #{sid} question q{query.id}")
               for a in audit)
    # Deciding twice is refused, and the sub-search is not suggested again.
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve"
                       ).status_code == 409
    login(member, org_id="org_acme")
    body = client.get("/api/tenant/discovery").json()
    assert good not in [q["text"] for q in body["questions"]]
    assert body["requests"][0]["status"] == "approved"


def test_a_question_naming_the_brand_is_filed_as_branded(client, login, db_session, member,
                                                        operator):
    t = _tenant(db_session)
    login(member, org_id="org_acme")
    resp = client.post("/api/tenant/discovery/requests",
                       json={"kind": "question", "text": "  How much does Acme cost?  "})
    assert resp.status_code == 201
    assert resp.json()["evidence"]["will_be_branded"] is True and resp.json()["from_client"]
    login(operator)
    sid = resp.json()["id"]
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve"
                       ).status_code == 200
    query = db_session.exec(select(Query).where(Query.text == "How much does Acme cost?")).one()
    assert query.branded and query.corpus_tag == "brand" and query.tenant_id == t.id


def test_approving_a_rival_adds_a_competitor_by_name(client, login, db_session, member,
                                                     operator):
    t = _tenant(db_session)
    _rival_data(db_session, t)
    login(member, org_id="org_acme")
    sid = client.get("/api/tenant/discovery").json()["rivals"][0]["id"]
    assert client.post(f"/api/tenant/discovery/{sid}/request").status_code == 200
    login(operator)
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve"
                       ).status_code == 200
    rival = db_session.exec(select(Competitor).where(Competitor.name == "Initech")).one()
    assert rival.tenant_id == t.id and rival.aliases == [] and rival.domains == []
    assert any(a.startswith(f"discovery.approve acme #{sid} rival c{rival.id}")
               for a in _audit(db_session, t))
    # Tracked now: a typed request for it is refused, and so is the brand.
    login(member, org_id="org_acme")
    for name in ("initech", "Globex", "Acme"):
        assert client.post("/api/tenant/discovery/requests",
                           json={"kind": "rival", "text": name}).status_code == 409


def test_plan_full_approval_says_so_and_does_nothing(client, login, db_session, member,
                                                     operator):
    t = _tenant(db_session, plan="monitor")  # 25 questions
    db_session.add_all([Query(tenant_id=t.id, text=f"filler question number {i}")
                        for i in range(22)])
    db_session.commit()
    login(member, org_id="org_acme")
    assert client.get("/api/tenant/discovery").json()["plan"]["full"] is True
    sid = client.post("/api/tenant/discovery/requests",
                      json={"kind": "question", "text": "Which CRM suits a bakery?"}
                      ).json()["id"]
    login(operator)
    resp = client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve")
    assert resp.status_code == 409
    assert "Monitor plan runs 25 questions" in resp.json()["detail"]
    assert "Nothing was added" in resp.json()["detail"]
    assert db_session.exec(select(Query).where(Query.text == "Which CRM suits a bakery?")
                           ).first() is None
    assert db_session.get(TrackingSuggestion, sid).status == "requested"
    assert not any(a.startswith("discovery.approve") for a in _audit(db_session, t))
    # A paused question makes room.
    q = db_session.exec(select(Query).where(Query.text == "filler question number 0")).one()
    q.active = False
    db_session.add(q)
    db_session.commit()
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve"
                       ).status_code == 200


def test_pause_approval_pauses_through_query_controls(client, login, db_session, member,
                                                      operator):
    t = _tenant(db_session)
    _stale_data(db_session, t, named=True)
    login(member, org_id="org_acme")
    sid = client.get("/api/tenant/discovery").json()["pauses"][0]["id"]
    client.post(f"/api/tenant/discovery/{sid}/request")
    assert db_session.exec(select(Query).where(Query.text == Q1)).one().active
    login(operator)
    resp = client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve")
    assert resp.status_code == 200 and resp.json()["paused"] is True
    q = db_session.exec(select(Query).where(Query.text == Q1)).one()
    assert q.active is False and q.paused_by == "admin" and q.paused_at is not None
    assert any(a.startswith(f"discovery.approve acme #{sid} pause q{q.id}")
               for a in _audit(db_session, t))


def test_pause_approval_refuses_the_last_competitive_question(client, login, db_session,
                                                              member, operator):
    t = _tenant(db_session)
    _stale_data(db_session, t, named=True)
    login(member, org_id="org_acme")
    sid = client.get("/api/tenant/discovery").json()["pauses"][0]["id"]
    client.post(f"/api/tenant/discovery/{sid}/request")
    other = db_session.exec(select(Query).where(Query.text == Q2)).one()
    other.active = False
    db_session.add(other)
    db_session.commit()
    login(operator)
    resp = client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/approve")
    assert resp.status_code == 422 and "at least one active" in resp.json()["detail"]
    assert db_session.exec(select(Query).where(Query.text == Q1)).one().active
    assert db_session.get(TrackingSuggestion, sid).status == "requested"
    assert t.id is not None


def test_decline_is_shown_to_the_client_with_the_note(client, login, db_session, member,
                                                      operator):
    t = _tenant(db_session)
    login(member, org_id="org_acme")
    sid = client.post("/api/tenant/discovery/requests",
                      json={"kind": "rival", "text": "Initech"}).json()["id"]
    login(operator)
    resp = client.post(f"/api/admin/tenants/acme/tracking-requests/{sid}/decline",
                       json={"note": "Not a CRM vendor."})
    assert resp.status_code == 200 and resp.json()["declined"] is True
    assert db_session.exec(select(Competitor).where(Competitor.name == "Initech")).first() is None
    assert any(a.startswith(f"discovery.decline acme #{sid}") for a in _audit(db_session, t))
    login(member, org_id="org_acme")
    shown = client.get("/api/tenant/discovery").json()["requests"]
    assert shown[0]["declined"] and shown[0]["evidence"]["operator_note"] == "Not a CRM vendor."


def test_own_request_validation(client, login, db_session, member):
    _tenant(db_session)
    login(member, org_id="org_acme")

    def post(kind, text):
        return client.post("/api/tenant/discovery/requests", json={"kind": kind, "text": text})

    assert post("question", "   ").status_code == 422
    assert post("pause", "anything at all").status_code == 422
    assert post("question", Q1.lower()).status_code == 409  # already tracked
    assert post("question", "x" * 501).status_code == 422
    first = post("question", "Which CRM suits a bakery?")
    again = post("question", "which crm suits a  bakery?")
    assert first.status_code == 201 and again.json()["id"] == first.json()["id"]
    # Withdrawing it, then asking again, reopens the same row.
    assert client.post(f"/api/tenant/discovery/{first.json()['id']}/dismiss"
                       ).json()["status"] == "dismissed"
    assert post("question", "Which CRM suits a bakery?").json()["status"] == "requested"


# --- tenancy ------------------------------------------------------------------------


def test_another_tenants_suggestions_are_unreachable(client, login, db_session, member,
                                                     operator):
    a = _tenant(db_session)
    b = _tenant(db_session, slug="other", org="org_other", brand="Other")
    theirs = TrackingSuggestion(tenant_id=b.id, kind="rival", text="Secret rival",
                                key="secret rival", status="requested")
    db_session.add(theirs)
    db_session.commit()
    login(member, org_id="org_acme")
    body = client.get("/api/tenant/discovery", params={"tenant": "other", "tenant_id": b.id})
    assert "Secret rival" not in body.text
    assert client.post(f"/api/tenant/discovery/{theirs.id}/request").status_code == 404
    assert client.post(f"/api/tenant/discovery/{theirs.id}/dismiss").status_code == 404
    db_session.refresh(theirs)
    assert theirs.status == "requested" and theirs.requested_by is None
    # No organisation in the session: no tenant, no data.
    login(member, org_id=None)
    assert client.get("/api/tenant/discovery").status_code == 403
    # The operator cannot decide tenant B's request through tenant A's address.
    login(operator)
    assert client.post(f"/api/admin/tenants/acme/tracking-requests/{theirs.id}/approve"
                       ).status_code == 404
    assert client.get("/api/admin/tenants/acme/tracking-requests").json()["open"] == []
    assert client.get("/api/admin/tenants/nope/tracking-requests").status_code == 404
    assert db_session.exec(select(Competitor).where(Competitor.name == "Secret rival")
                           ).first() is None
    assert a.id != b.id


def test_one_tenants_answers_do_not_feed_anothers_suggestions(db_session):
    a = _tenant(db_session)
    b = _tenant(db_session, slug="other", org="org_other", brand="Other")
    _subsearch_data(db_session, a)
    _rival_data(db_session, a)
    ds.refresh(db_session, b.id)
    assert _rows(db_session, b) == []
