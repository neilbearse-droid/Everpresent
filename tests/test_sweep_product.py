"""The product a client touches: their own fact sheet, the settings page,
the saved drafts, the run email and reports that follow the date range."""

import csv
import io
import json
from datetime import UTC, datetime, timedelta

import pytest
from sqlmodel import select

from api.models import (
    BrandFact,
    ContentDraft,
    FanoutShard,
    Run,
    RunSchedule,
    RunStatus,
    Tenant,
    User,
)
from tests.test_dashboards import member, processed_run  # noqa: F401  (fixtures)
from tests.test_processing import configured_tenant  # noqa: F401
from tests.test_runs import (  # noqa: F401  (fixtures)
    _pending_run,
    fake_retrieve,
    job_env,
    make_tenant,
)

FACT = {"label": "Full-time MBA tuition", "category": "pricing", "subject": "tuition",
        "aliases": ["fees", " "], "kind": "numeric", "expected": "$98,000"}


@pytest.fixture()
def two_tenants(db_session):
    a = make_tenant(db_session, "alpha", org="org_a")
    b = make_tenant(db_session, "beta", org="org_b")
    return a, b


@pytest.fixture()
def member_a(db_session):
    user = User(email="member@alpha.example", clerk_user_id="user_a")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


# --- The client's own facts -------------------------------------------------


def test_client_adds_edits_and_removes_its_own_facts(client, login, two_tenants, member_a,
                                                     db_session):
    a, _ = two_tenants
    login(member_a, org_id="org_a")
    assert client.get("/api/tenant/brand-facts").json() == []

    resp = client.post("/api/tenant/brand-facts", json=FACT)
    assert resp.status_code == 201
    fact = resp.json()
    assert fact["label"] == "Full-time MBA tuition" and fact["aliases"] == ["fees"]
    row = db_session.get(BrandFact, fact["id"])
    assert row is not None and row.tenant_id == a.id and row.active

    resp = client.patch(f"/api/tenant/brand-facts/{fact['id']}", json={"expected": "$99,500"})
    assert resp.status_code == 200 and resp.json()["expected"] == "$99,500"
    assert [f["expected"] for f in client.get("/api/tenant/brand-facts").json()] == ["$99,500"]

    assert client.delete(f"/api/tenant/brand-facts/{fact['id']}").status_code == 204
    assert client.get("/api/tenant/brand-facts").json() == []


@pytest.mark.parametrize("bad", [
    {"kind": "regex"},            # only the two checks the detector has
    {"label": "   "},             # required, as on the admin route
    {"expected": ""},
    {"subject": "x" * 500},       # client input is length-limited
])
def test_fact_input_is_validated(client, login, two_tenants, member_a, bad):
    login(member_a, org_id="org_a")
    assert client.post("/api/tenant/brand-facts", json={**FACT, **bad}).status_code == 422
    assert client.get("/api/tenant/brand-facts").json() == []


def test_facts_are_invisible_and_untouchable_across_tenants(client, login, two_tenants,
                                                            member_a, db_session):
    a, b = two_tenants
    theirs = BrandFact(tenant_id=b.id, label="B price", subject="price", expected="10")
    db_session.add(theirs)
    db_session.commit()
    db_session.refresh(theirs)

    login(member_a, org_id="org_a")
    assert client.get("/api/tenant/brand-facts").json() == []
    assert client.get("/api/tenant/brand-facts", params={"tenant_id": b.id}).json() == []
    assert client.patch(f"/api/tenant/brand-facts/{theirs.id}",
                        json={"expected": "0"}).status_code == 404
    assert client.delete(f"/api/tenant/brand-facts/{theirs.id}").status_code == 404
    # A tenant id in the body is not a way in: the fact lands on the caller's tenant.
    resp = client.post("/api/tenant/brand-facts", json={**FACT, "tenant_id": b.id})
    assert resp.status_code == 201
    assert db_session.get(BrandFact, resp.json()["id"]).tenant_id == a.id

    db_session.refresh(theirs)
    assert theirs.expected == "10"
    assert [f.label for f in db_session.exec(
        select(BrandFact).where(BrandFact.tenant_id == b.id)).all()] == ["B price"]

    # Without an organisation in the session there is no tenant to write to.
    login(member_a, org_id=None)
    assert client.post("/api/tenant/brand-facts", json=FACT).status_code == 403


# --- Settings ----------------------------------------------------------------


def _keys(value) -> list[str]:
    if isinstance(value, dict):
        return [*value, *[k for v in value.values() for k in _keys(v)]]
    if isinstance(value, list):
        return [k for v in value for k in _keys(v)]
    return []


def test_settings_say_what_the_account_is_on_without_price_or_spend(
        client, login, two_tenants, member_a, db_session):
    a, b = two_tenants
    a.plan = "monitor"
    a.notify_emails = ["owner@alpha.example"]
    a.ga4_property_id = "123456789"
    a.monthly_spend_cap_usd = 77.0
    b.notify_emails = ["owner@beta.example"]
    db_session.add(a)
    db_session.add(b)
    db_session.add(RunSchedule(tenant_id=a.id, cron_expr="0 12 * * 1,3,5"))
    db_session.commit()

    login(member_a, org_id="org_a")
    resp = client.get("/api/tenant/settings")
    assert resp.status_code == 200
    body = resp.json()
    assert body["plan"]["name"] == "Monitor"
    assert body["plan"]["limits"]["questions"] == 25
    assert body["plan"]["limits"]["engines"] == 3
    assert body["plan"]["includes"]["diagnosis"] is False
    assert body["usage"]["questions_active"] == 2
    assert [e["label"] for e in body["engines"]["measured"]] == ["ChatGPT"]
    assert body["schedule"]["in_words"] == (
        "Three times a week: Monday, Wednesday and Friday at 12:00 UTC.")
    assert body["schedule"]["enabled"] is True
    assert body["emails"] == ["owner@alpha.example"]  # never the other tenant's
    assert body["ga4"] == {"connected": True}

    # No price, no cost, no spend: not as a key and not as a value.
    dumped = json.dumps(body).lower()
    for word in ("price", "cost", "spend", "usd", "cap", "$"):
        assert not any(word in k.lower() for k in _keys(body)), word
    assert "$" not in dumped and "149" not in dumped and "77" not in dumped


def test_settings_before_anything_is_set_up(client, login, two_tenants, member_a):
    login(member_a, org_id="org_a")
    body = client.get("/api/tenant/settings").json()
    assert body["schedule"] == {"set": False, "enabled": False, "in_words": "",
                                "next_run_at": None}
    assert body["emails"] == [] and body["ga4"] == {"connected": False}
    assert body["plan"]["limits"]["questions"] is None  # custom plan: no limit


@pytest.mark.parametrize("cron, words", [
    ("0 12 * * 1,3,5", "Three times a week: Monday, Wednesday and Friday at 12:00 UTC."),
    ("30 6 * * *", "Every day at 06:30 UTC."),
    ("0 9 * * 1-5", "5 times a week: Monday, Tuesday, Wednesday, Thursday and Friday "
                    "at 09:00 UTC."),
    ("0 9 * * 0", "Once a week: Sunday at 09:00 UTC."),
    ("*/15 * * * *", "On a custom schedule."),  # not guessed at
    ("0 9 1 * *", "On a custom schedule."),
    ("nonsense", "On a custom schedule."),
])
def test_schedule_in_words(cron, words):
    from api.routes.tenant import schedule_in_words

    assert schedule_in_words(cron) == words


# --- Saved drafts ------------------------------------------------------------


def test_drafts_index_ties_each_draft_to_what_it_is_for(client, login, two_tenants, member_a,
                                                        db_session):
    a, b = two_tenants
    fact = BrandFact(tenant_id=a.id, label="MBA tuition", subject="tuition", expected="98000")
    run = Run(tenant_id=a.id, trigger="manual", status=RunStatus.complete)
    db_session.add(fact)
    db_session.add(run)
    db_session.commit()
    shard = FanoutShard(tenant_id=a.id, run_id=run.id, parent_query_text="best mba",
                        shard_text="Best MBA in Canada 2026", shard_norm="best mba in canada 2026",
                        source="reprobed", brand_present=False)
    db_session.add(shard)
    db_session.add(ContentDraft(tenant_id=a.id, source_kind="accuracy",
                                source_ref=f"fact:{fact.id}", title="The facts", body="BODY A"))
    db_session.add(ContentDraft(tenant_id=a.id, source_kind="fanout",
                                source_ref="shard:best mba in canada 2026", title="Brief",
                                body="BODY B"))
    db_session.add(ContentDraft(tenant_id=b.id, source_kind="fanout", source_ref="shard:x",
                                title="Not yours", body="SECRET"))
    db_session.commit()

    login(member_a, org_id="org_a")
    index = client.get("/api/tenant/content/drafts/index").json()
    assert {d["title"] for d in index} == {"The facts", "Brief"}
    assert all("body" not in d for d in index)
    by_kind = {d["source_kind"]: d for d in index}
    assert by_kind["accuracy"]["fact_id"] == fact.id
    assert "MBA tuition" in by_kind["accuracy"]["purpose"]
    assert by_kind["fanout"]["shard_ids"] == [shard.id]
    assert "Best MBA in Canada 2026" in by_kind["fanout"]["purpose"]

    full = client.get("/api/tenant/content/drafts/index", params={"bodies": "true"}).json()
    assert {d["body"] for d in full} == {"BODY A", "BODY B"}


# --- The run email -----------------------------------------------------------


def _brief(**winning) -> dict:
    return {
        "brand": "Smith",
        "winning": {"rate": 42.0, "low": 36.0, "high": 48.0, "answers": 120,
                    "change": {"verdict": "up", "delta": 6.0}, **winning},
        "this_week": [{"title": f"Job {i}", "area": "Your pages"} for i in range(1, 6)],
    }


def test_email_leads_with_the_headline_and_ends_with_the_operator_line():
    from api.notifications import _compose

    tenant = Tenant(name="Smith", slug="smith")
    run = Run(id=41, tenant_id=1, trigger="schedule", status=RunStatus.capped,
              counts={"planned": 90, "completed": 86, "failed": 2},
              error="monthly spend cap reached (cap $50.00)")
    changed = [{"severity": "high", "kind": "accuracy", "text": "AI states a wrong fact."}]
    subject, text, html = _compose(tenant, run, _brief(), changed, 0.85,
                                   "https://app.example/dashboard")

    assert subject.startswith("Smith: named in 42.0% of AI answers, up 6.0 points")
    assert "1 to act on" in subject and "run did not finish" in subject
    assert "[EverPresent]" not in subject and "run #" not in subject

    order = [text.index(marker) for marker in (
        "Smith is named in 42.0% of AI answers", "WHAT CHANGED", "WHAT TO DO NEXT",
        "Open the dashboard: https://app.example/dashboard", "86 of 90 calls completed")]
    assert order == sorted(order)
    assert "the likely range is 36.0% to 48.0%" in text
    assert "Job 3" in text and "Job 4" not in text          # the top three only
    assert "85% of this month's measurement allowance" in text
    assert text.rstrip().splitlines()[-1].startswith("Run #41 capped")  # operator footer
    # The run note loses its amount; nothing in the email carries a dollar figure.
    assert "monthly spend cap reached" in text
    for part in (subject, text, html):
        assert "$" not in part and "50.00" not in part
    assert "<h2" in html and "Job 1" in html and 'href="https://app.example/dashboard"' in html


def test_email_says_not_enough_data_and_omits_a_link_it_does_not_have(monkeypatch):
    from api.notifications import _compose, dashboard_url

    monkeypatch.delenv("SITE_URL", raising=False)
    assert dashboard_url() == ""
    monkeypatch.setenv("SITE_URL", "https://everpresent.example/")
    assert dashboard_url() == "https://everpresent.example/dashboard"

    tenant = Tenant(name="Smith <b>& Co</b>", slug="smith")
    run = Run(id=1, tenant_id=1, trigger="manual", status=RunStatus.complete, counts={})
    subject, text, html = _compose(
        tenant, run, {"brand": "Smith", "winning": {"answers": 0, "rate": None},
                      "this_week": []}, [], None, "")
    assert "not enough data yet" in subject
    assert "not enough measured answers yet" in text
    assert "Open the dashboard" not in text and "href" not in html
    assert "ALLOWANCE" not in text
    assert "<b>" not in html  # names are escaped


def test_run_email_as_sent(db_session, job_env, fake_retrieve, configured_tenant,  # noqa: F811
                           monkeypatch):
    from worker.jobs import run_mode_a

    sent: list[dict] = []
    monkeypatch.setattr("api.notifications.smtp_configured", lambda: True)
    monkeypatch.setattr("api.notifications.send_email", lambda **kw: sent.append(kw) or True)
    configured_tenant.notify_emails = ["client@smith.example"]
    configured_tenant.monthly_spend_cap_usd = 1.00
    db_session.add(configured_tenant)
    db_session.add(Run(tenant_id=configured_tenant.id, trigger="manual",
                       status=RunStatus.complete, cost_usd=0.85))
    db_session.commit()

    run_mode_a(_pending_run(db_session, configured_tenant))

    assert len(sent) == 1
    email = sent[0]
    # The first line is about the brand, from the same source as the Overview.
    from api.briefing_service import briefing

    rate = briefing(db_session, configured_tenant.id)["winning"]["rate"]
    first = email["body"].splitlines()[0]
    assert first.startswith(f"Smith School of Business is named in {rate}% of AI answers")
    assert "Calls:" not in first and email["body"].index("calls completed") > len(first)
    assert email["subject"].startswith("Smith: named in ")
    assert email["html"] and "<p" in email["html"]
    assert "measurement allowance is used" in email["body"]
    for part in (email["subject"], email["body"], email["html"]):
        assert "$" not in part and "0.85" not in part
    assert {a.filename.rsplit(".", 1)[-1] for a in email["attachments"]} == {"pdf", "csv"}


def test_send_email_carries_text_and_html(monkeypatch):
    from api import emailer
    from api.config import get_settings

    delivered = []

    class FakeSMTP:
        def __init__(self, *args, **kwargs):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def starttls(self):
            pass

        def send_message(self, message):
            delivered.append(message)

    monkeypatch.setattr(get_settings(), "smtp_host", "smtp.example")
    monkeypatch.setattr(emailer.smtplib, "SMTP", FakeSMTP)
    assert emailer.send_email(
        to=["a@example.com"], subject="s", body="plain words", html="<p>rich words</p>",
        attachments=[emailer.Attachment("r.csv", b"a,b\n", "text/csv")])
    message = delivered[0]
    types = [part.get_content_type() for part in message.walk()]
    assert "multipart/alternative" in types
    assert "text/plain" in types and "text/html" in types and "text/csv" in types
    assert "plain words" in message.get_body(("plain",)).get_content()
    assert "rich words" in message.get_body(("html",)).get_content()

    # Without html the message is plain text, as it always was.
    delivered.clear()
    assert emailer.send_email(to=["a@example.com"], subject="s", body="plain words")
    assert delivered[0].get_content_type() == "text/plain"


# --- Reports follow the date range -------------------------------------------


def _day(offset: int) -> str:
    return (datetime.now(UTC) + timedelta(days=offset)).date().isoformat()


def test_csv_reports_follow_the_date_range(client, login, member, processed_run):  # noqa: F811
    login(member, org_id="org_smith")

    def rows(path: str, **params) -> int:
        resp = client.get(f"/api/tenant/reports/{path}", params=params)
        assert resp.status_code == 200
        return len(list(csv.DictReader(io.StringIO(resp.text))))

    assert rows("results.csv") == 4
    assert rows("results.csv", start=_day(-1), end=_day(1)) == 4
    assert rows("results.csv", start=_day(-30), end=_day(-10)) == 0
    assert rows("results.csv", start=_day(5)) == 0
    assert rows("results.csv", start="not-a-date") == 4  # a bad filter is ignored

    assert rows("visibility.csv") == 2
    assert rows("visibility.csv", start=_day(-1), end=_day(1)) == 2
    assert rows("visibility.csv", end=_day(-10)) == 0


def test_pdf_and_workbook_follow_the_date_range(client, login, member, processed_run,  # noqa: F811
                                                db_session, monkeypatch):
    from openpyxl import load_workbook

    from api.report_pdf import render_report_html, report_context

    tenant = db_session.exec(select(Tenant).where(Tenant.slug == "smith")).one()
    now = report_context(db_session, tenant)
    past = report_context(db_session, tenant, None, _day(-30), _day(-10))
    assert now["s"]["overall"]["answers"] > 0
    assert past["s"]["overall"]["answers"] == 0
    assert past["s"]["sov_bars"] == [] and now["s"]["sov_bars"]
    # Over chosen dates the cover states that period's rate, not today's verdict.
    ranged = render_report_html(db_session, tenant, None, _day(-1), _day(1))
    assert "of AI answers over these dates" in ranged
    assert "Not enough answers measured yet" in render_report_html(
        db_session, tenant, None, _day(-30), _day(-10))

    login(member, org_id="org_smith")
    book = load_workbook(io.BytesIO(client.get(
        "/api/tenant/reports/report.xlsx", params={"start": _day(-30), "end": _day(-10)}
    ).content))
    assert book["Answers"].max_row == 1  # the header only
    book = load_workbook(io.BytesIO(client.get("/api/tenant/reports/report.xlsx").content))
    assert book["Answers"].max_row == 5

    # The PDF route hands the range to the builder.
    seen: list[tuple] = []
    monkeypatch.setattr("api.reports.build_summary_pdf",
                        lambda session, tenant, run=None, start=None, end=None:
                        seen.append((run, start, end)) or b"%PDF-stub")
    resp = client.get("/api/tenant/reports/summary.pdf",
                      params={"start": "2026-11-01", "end": "2026-11-30"})
    assert resp.status_code == 200 and seen == [(None, "2026-11-01", "2026-11-30")]
