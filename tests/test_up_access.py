"""Programmatic access (upgrade S3): read-only API tokens, the /api/v1 routes,
the MCP endpoint and alert webhooks.

What must hold: a token is stored as a hash and shown once; a token reads its
own tenant and nothing else; no response carries a cost-like key; the MCP
endpoint speaks JSON-RPC with the documented error shapes; a webhook address
must be public https, at creation and at delivery; a delivery that fails is
recorded and never raised; and a finished run posts its alerts."""

import hashlib
import hmac
import json
import re
from datetime import timedelta

import httpx
import pytest
from sqlmodel import select

from api import access_service, webhooks
from api.models import (
    ApiToken,
    AuditLog,
    BrandProfile,
    Citation,
    Intervention,
    Mention,
    Query,
    Recommendation,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunMode,
    RunStatus,
    SurfaceCode,
    Tenant,
    User,
    WebhookEndpoint,
    utcnow,
)

PUBLIC_URL = "https://93.184.216.34/hook"  # a public IP literal: no DNS needed

V1_ROUTES = ["summary", "engines", "questions", "recommendations", "proof", "runs",
             "answers", "citations"]


@pytest.fixture(autouse=True)
def _fresh_rate_limits():
    access_service.reset_rate_limits()
    yield
    access_service.reset_rate_limits()


def _tenant(db, name: str, org: str, n_answers: int = 6) -> Tenant:
    """A tenant with a brand, a question, a run that has a cost, answers with
    mentions and citations, a recommendation and a logged fix. Every string a
    client could see carries the tenant's name, so a leak is findable."""
    slug = name.lower()
    t = Tenant(name=name, slug=slug, clerk_org_id=org)
    db.add(t)
    db.commit()
    assert t.id is not None
    db.add(BrandProfile(tenant_id=t.id, brand_name=name, domains=[f"{slug}.example"]))
    db.add(Query(tenant_id=t.id, text=f"{slug} question", corpus_tag="core"))
    run = Run(tenant_id=t.id, status=RunStatus.complete, cost_usd=12.34,
              counts={"planned": n_answers, "completed": n_answers, "failed": 0,
                      "cost:openai_api": 12.34, "mode_b_cost_usd": 1.0},
              error=f"{slug} run stopped at the cap $50.00")
    db.add(run)
    db.commit()
    assert run.id is not None
    for i in range(n_answers):
        r = Result(run_id=run.id, tenant_id=t.id, query_text=f"{slug} question",
                   persona_name=f"{slug} persona", persona_segment="generic",
                   surface=SurfaceCode.openai_api, mode=RunMode.A,
                   variant=ResultVariant.search, status=ResultStatus.ok,
                   served_model="some-model", requested_model="some-model",
                   response_hash=f"{slug}-{i}", created_at=utcnow() - timedelta(hours=i + 1))
        db.add(r)
        db.commit()
        assert r.id is not None
        if i % 2 == 0:
            db.add(Mention(result_id=r.id, tenant_id=t.id, entity_type="brand",
                           entity_name=name, position=0, rank=1))
        db.add(Mention(result_id=r.id, tenant_id=t.id, entity_type="competitor",
                       entity_name=f"{name} Rival", position=5, rank=2))
        db.add(Citation(result_id=r.id, tenant_id=t.id, url=f"https://{slug}.example/page",
                        domain=f"{slug}.example"))
    db.add(Recommendation(tenant_id=t.id, gap_ref=f"{slug}-gap", branch="owned",
                          action_text=f"Do the {slug} thing", title=f"{name} play",
                          evidence="strong", why=f"{name} evidence", priority=80,
                          category="content", impact={"band": "high", "score": 9}))
    db.add(Intervention(tenant_id=t.id, query_text=f"{slug} question",
                        description=f"{name} fix", url=f"https://{slug}.example/page",
                        shipped_at=utcnow() - timedelta(days=3)))
    db.commit()
    return t


@pytest.fixture()
def alpha(db_session):
    return _tenant(db_session, "Alpha", "org_alpha")


@pytest.fixture()
def beta(db_session):
    return _tenant(db_session, "Beta", "org_beta")


@pytest.fixture()
def member(db_session):
    user = User(email="member@alpha.example", clerk_user_id="user_alpha")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    return user


def _token_for(db, tenant: Tenant, name: str = "test") -> str:
    assert tenant.id is not None
    _row, token = access_service.create_token(db, tenant.id, name, "tester@example.com")
    db.commit()
    return token


def _auth(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


# An independent statement of the rule, not the service's own word list.
_COSTLY = re.compile(r"cost|spend|spent|price|pricing|usd|billed|tier|(?:^|_)caps?(?:$|_)", re.I)


def _keys(value) -> list[str]:
    if isinstance(value, dict):
        return [str(k) for k in value] + [k for v in value.values() for k in _keys(v)]
    if isinstance(value, list):
        return [k for v in value for k in _keys(v)]
    return []


def _assert_no_cost(payload) -> None:
    bad = [k for k in _keys(payload) if _COSTLY.search(k)]
    assert not bad, f"cost-like keys in a public payload: {bad}"
    assert "$" not in json.dumps(payload), "a dollar figure in a public payload"


# --- Tokens -----------------------------------------------------------------

def test_token_is_shown_once_and_only_its_hash_is_stored(
        client, login, alpha, member, db_session):
    login(member, org_id="org_alpha")
    resp = client.post("/api/tenant/access/tokens", json={"name": "BI tool"})
    assert resp.status_code == 201
    token = resp.json()["token"]
    assert token.startswith("ep_") and len(token) >= 43  # 32 random bytes, base64url

    row = db_session.exec(select(ApiToken)).one()
    assert row.token_hash == hashlib.sha256(token.encode()).hexdigest()
    assert token not in json.dumps(row.model_dump(mode="json"))
    assert row.prefix == token[:8] and row.created_by == "member@alpha.example"

    listed = client.get("/api/tenant/access").json()
    assert [t["name"] for t in listed["tokens"]] == ["BI tool"]
    assert token not in json.dumps(listed) and row.token_hash not in json.dumps(listed)
    assert listed["tokens"][0]["prefix"] == token[:8]
    assert listed["endpoints"]["rest"].endswith("/api/v1")
    assert listed["endpoints"]["mcp"].endswith("/api/mcp")

    assert client.get("/api/v1/summary", headers=_auth(token)).status_code == 200


def test_revoked_token_is_refused_and_both_changes_are_audited(
        client, login, alpha, member, db_session):
    login(member, org_id="org_alpha")
    created = client.post("/api/tenant/access/tokens", json={"name": "old"}).json()
    token = created["token"]
    assert client.get("/api/v1/runs", headers=_auth(token)).status_code == 200

    assert client.delete(f"/api/tenant/access/tokens/{created['id']}").status_code == 204
    resp = client.get("/api/v1/runs", headers=_auth(token))
    assert resp.status_code == 401 and resp.headers["www-authenticate"] == "Bearer"
    assert client.post("/api/mcp", headers=_auth(token),
                       json={"jsonrpc": "2.0", "id": 1, "method": "ping"}).status_code == 401
    assert client.get("/api/tenant/access").json()["tokens"] == []
    # Revoking twice is a 404: the token is already gone.
    assert client.delete(f"/api/tenant/access/tokens/{created['id']}").status_code == 404

    actions = [a.action for a in db_session.exec(select(AuditLog)).all()]
    assert any(a.startswith("access.token.create") for a in actions)
    assert any(a.startswith("access.token.revoke") for a in actions)
    assert all(token not in a for a in actions)


def test_at_most_ten_active_tokens(client, login, alpha, member):
    login(member, org_id="org_alpha")
    ids = []
    for i in range(10):
        resp = client.post("/api/tenant/access/tokens", json={"name": f"t{i}"})
        assert resp.status_code == 201
        ids.append(resp.json()["id"])
    over = client.post("/api/tenant/access/tokens", json={"name": "one too many"})
    assert over.status_code == 422 and "10 active tokens" in over.json()["detail"]
    # A revoked token frees a place.
    assert client.delete(f"/api/tenant/access/tokens/{ids[0]}").status_code == 204
    assert client.post("/api/tenant/access/tokens", json={"name": "ok"}).status_code == 201


@pytest.mark.parametrize("header", [
    "", "Bearer", "Bearer ep_short", "Basic abc",
    "Bearer ep_" + "x" * 43,           # well-formed, unknown
    "Bearer " + "y" * 46,              # no prefix
])
def test_missing_or_unknown_token_is_refused(client, alpha, header):
    for route in V1_ROUTES:
        resp = client.get(f"/api/v1/{route}", headers={"Authorization": header})
        assert resp.status_code == 401, route
    assert client.post("/api/mcp", headers={"Authorization": header},
                       json={"jsonrpc": "2.0", "id": 1, "method": "ping"}).status_code == 401


def test_a_session_token_of_another_tenant_cannot_manage_this_tenants_access(
        client, login, alpha, beta, member, db_session):
    other = _token_for(db_session, beta, "beta's")
    hook = WebhookEndpoint(tenant_id=beta.id, url=PUBLIC_URL, kind="slack")
    db_session.add(hook)
    db_session.commit()
    row = db_session.exec(select(ApiToken)).one()

    login(member, org_id="org_alpha")
    listed = client.get("/api/tenant/access").json()
    assert listed["tokens"] == [] and listed["webhooks"] == []
    assert client.delete(f"/api/tenant/access/tokens/{row.id}").status_code == 404
    assert client.delete(f"/api/tenant/access/webhooks/{hook.id}").status_code == 404
    assert client.post(f"/api/tenant/access/webhooks/{hook.id}/test").status_code == 404
    # Untouched.
    assert client.get("/api/v1/runs", headers=_auth(other)).status_code == 200
    assert db_session.get(WebhookEndpoint, hook.id) is not None


def test_last_used_is_written_at_most_once_a_minute(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    client.get("/api/v1/runs", headers=_auth(token))
    row = db_session.exec(select(ApiToken)).one()
    first = row.last_used_at
    assert first is not None
    client.get("/api/v1/runs", headers=_auth(token))
    db_session.refresh(row)
    assert row.last_used_at == first
    row.last_used_at = utcnow() - timedelta(minutes=2)
    db_session.add(row)
    db_session.commit()
    client.get("/api/v1/runs", headers=_auth(token))
    db_session.refresh(row)
    assert row.last_used_at is not None
    assert utcnow() - access_service._aware(row.last_used_at) < timedelta(seconds=30)


def test_rate_limit_is_per_token(client, alpha, db_session, monkeypatch):
    monkeypatch.setattr(access_service, "RATE_LIMIT_REQUESTS", 3)
    one, two = _token_for(db_session, alpha, "one"), _token_for(db_session, alpha, "two")
    for _ in range(3):
        assert client.get("/api/v1/runs", headers=_auth(one)).status_code == 200
    limited = client.get("/api/v1/runs", headers=_auth(one))
    assert limited.status_code == 429 and int(limited.headers["retry-after"]) >= 1
    assert client.get("/api/v1/runs", headers=_auth(two)).status_code == 200


# --- The REST surface --------------------------------------------------------

@pytest.mark.parametrize("route", V1_ROUTES)
def test_every_route_reads_only_the_tokens_tenant_and_no_cost(
        client, alpha, beta, db_session, route):
    token = _token_for(db_session, alpha)
    # A tenant named in the request changes nothing: the token decides.
    resp = client.get(f"/api/v1/{route}", headers=_auth(token),
                      params={"tenant": "beta", "tenant_id": beta.id})
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    text = json.dumps(payload).lower()
    assert "beta" not in text, f"/v1/{route} leaked another tenant's data"
    if route != "engines":
        assert "alpha" in text, f"/v1/{route} returned none of the tenant's own data"
    _assert_no_cost(payload)
    assert "some-model" not in text  # which model answered says the tier


def test_summary_and_engines_carry_the_headline_figures(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    s = client.get("/api/v1/summary", headers=_auth(token)).json()
    assert s["brand"] == "Alpha"
    assert s["overall"]["answers"] == 6 and s["overall"]["mentioned"] == 3
    assert s["overall"]["rate"] == 50.0 and s["overall"]["low"] < 50.0 < s["overall"]["high"]
    assert s["overall"]["change"]["verdict"] == "not enough data"
    assert [e["engine"] for e in s["engines"]] == ["openai_api"]
    assert s["engines"][0]["label"] == "ChatGPT" and s["engines"][0]["rate"] == 50.0

    e = client.get("/api/v1/engines", headers=_auth(token)).json()["engines"][0]
    assert e["engine"] == "openai_api" and e["answers"] == 6 and e["questions"] == 1


def test_no_answers_is_no_rate_not_zero(client, db_session):
    empty = Tenant(name="Empty", slug="empty")
    db_session.add(empty)
    db_session.commit()
    db_session.add(Query(tenant_id=empty.id, text="unasked", corpus_tag="core"))
    db_session.commit()
    token = _token_for(db_session, empty)
    s = client.get("/api/v1/summary", headers=_auth(token)).json()
    assert s["overall"]["rate"] is None and s["overall"]["answers"] == 0
    assert s["overall"]["change"]["verdict"] == "not enough data"
    q = client.get("/api/v1/questions", headers=_auth(token)).json()["questions"]
    assert q[0]["question"] == "unasked" and q[0]["rate"] is None and q[0]["engines"] == []
    for route in V1_ROUTES:
        assert client.get(f"/api/v1/{route}", headers=_auth(token)).status_code == 200


def test_questions_recommendations_proof_runs_citations_shapes(client, alpha, db_session):
    h = _auth(_token_for(db_session, alpha))
    q = client.get("/api/v1/questions", headers=h).json()["questions"]
    assert q[0]["question"] == "alpha question" and q[0]["in_headline"] is True
    assert q[0]["answers"] == 6 and q[0]["mentioned"] == 3 and q[0]["rate"] == 50.0
    assert q[0]["engines"][0]["engine"] == "openai_api"

    recs = client.get("/api/v1/recommendations", headers=h).json()
    assert recs["open"] == 1
    rec = recs["recommendations"][0]
    assert (rec["rank"], rec["title"], rec["evidence"], rec["status"]) == (
        1, "Alpha play", "strong", "open")
    assert client.get("/api/v1/recommendations", headers=h,
                      params={"status": "bogus"}).status_code == 422

    fixes = client.get("/api/v1/proof", headers=h).json()["fixes"]
    assert fixes[0]["description"] == "Alpha fix" and fixes[0]["status"]

    run = client.get("/api/v1/runs", headers=h).json()["runs"][0]
    assert run["status"] == "complete" and run["counts"]["completed"] == 6
    assert "tenant_id" not in run and "$" not in (run["error"] or "")

    cites = client.get("/api/v1/citations", headers=h).json()
    assert cites["domains"][0]["domain"] == "alpha.example"
    assert cites["pages"][0]["url"] == "https://alpha.example/page"


def test_date_range_is_applied_and_a_bad_date_is_refused(client, alpha, db_session):
    h = _auth(_token_for(db_session, alpha))
    past = client.get("/api/v1/summary", headers=h,
                      params={"start": "2020-01-01", "end": "2020-01-31"}).json()
    assert past["overall"]["answers"] == 0 and past["window"]["start"] == "2020-01-01"
    assert client.get("/api/v1/answers", headers=h,
                      params={"start": "2020-01-01", "end": "2020-01-31"}).json() == {
        "answers": [], "next_cursor": None}
    for route in ("summary", "engines", "questions", "answers", "citations"):
        bad = client.get(f"/api/v1/{route}", headers=h, params={"start": "last week"})
        assert bad.status_code == 422 and "ISO date" in bad.json()["detail"], route


def test_answers_paginate_without_gaps_or_repeats(client, alpha, db_session):
    h = _auth(_token_for(db_session, alpha))
    seen: list[int] = []
    cursor = None
    pages = 0
    while True:
        params = {"limit": 4, **({"cursor": cursor} if cursor else {})}
        page = client.get("/api/v1/answers", headers=h, params=params).json()
        seen += [a["id"] for a in page["answers"]]
        pages += 1
        cursor = page["next_cursor"]
        if cursor is None:
            break
    assert pages == 2 and len(seen) == 6 and len(set(seen)) == 6
    assert seen == sorted(seen, reverse=True)

    first = client.get("/api/v1/answers", headers=h, params={"limit": 1}).json()["answers"][0]
    assert set(first) == {"id", "run_id", "question", "asked", "engine", "engine_label",
                          "persona", "persona_segment", "variant", "status", "created_at",
                          "brand_named", "named"}
    assert first["question"] == "alpha question" and first["persona"] == "alpha persona"
    assert first["variant"] == "search" and first["engine"] == "openai_api"
    assert {n["name"] for n in first["named"]} <= {"Alpha", "Alpha Rival"}

    run_id = first["run_id"]
    assert len(client.get("/api/v1/answers", headers=h,
                          params={"run_id": run_id}).json()["answers"]) == 6
    assert client.get("/api/v1/answers", headers=h,
                      params={"run_id": run_id + 999}).json()["answers"] == []
    for bad in ({"limit": 0}, {"limit": 501}, {"limit": "many"}, {"cursor": "abc"}):
        assert client.get("/api/v1/answers", headers=h, params=bad).status_code == 422


def test_strip_cost_drops_cost_keys_at_any_depth_and_keeps_the_rest():
    stripped = access_service.strip_cost({
        "rate": 1, "cost_usd": 2, "capped_by": "no_control", "capture_fault": False,
        "nested": [{"spend_cap": 3, "model_tier": "premium", "ok": {"price": 4, "kept": 5}}],
        "cap": 6, "monthly_price_usd": 7, "Cost": 8,
    })
    assert stripped == {"rate": 1, "capped_by": "no_control", "capture_fault": False,
                        "nested": [{"ok": {"kept": 5}}]}


# --- MCP ---------------------------------------------------------------------

def _rpc(client, token: str, method: str, params=None, msg_id=1):
    body = {"jsonrpc": "2.0", "id": msg_id, "method": method}
    if params is not None:
        body["params"] = params
    return client.post("/api/mcp", headers=_auth(token), json=body)


def test_mcp_handshake(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    resp = _rpc(client, token, "initialize", {
        "protocolVersion": "2025-03-26", "capabilities": {},
        "clientInfo": {"name": "test", "version": "0"}})
    assert resp.status_code == 200
    assert resp.headers["content-type"].startswith("application/json")
    body = resp.json()
    assert body["jsonrpc"] == "2.0" and body["id"] == 1
    assert body["result"]["protocolVersion"] == "2025-03-26"  # the client's, echoed
    assert body["result"]["capabilities"] == {"tools": {}}
    assert body["result"]["serverInfo"]["name"] == "everpresent"

    # A version this server doesn't know: it answers with its newest.
    unknown = _rpc(client, token, "initialize", {"protocolVersion": "1999-01-01"}).json()
    assert unknown["result"]["protocolVersion"] == "2025-06-18"

    # The notification that ends the handshake: accepted, no body.
    note = client.post("/api/mcp", headers=_auth(token),
                       json={"jsonrpc": "2.0", "method": "notifications/initialized"})
    assert note.status_code == 202 and note.content == b""

    assert _rpc(client, token, "ping", msg_id="abc").json() == {
        "jsonrpc": "2.0", "id": "abc", "result": {}}
    # No server-to-client stream is offered.
    assert client.get("/api/mcp", headers=_auth(token)).status_code == 405


def test_mcp_lists_eight_tools_with_schemas(client, alpha, db_session):
    tools = _rpc(client, _token_for(db_session, alpha), "tools/list").json()["result"]["tools"]
    assert [t["name"] for t in tools] == [
        "get_summary", "list_engines", "list_questions", "get_recommendations",
        "get_proof", "list_runs", "list_answers", "list_citations"]
    for tool in tools:
        assert tool["description"]
        assert tool["inputSchema"]["type"] == "object"
        assert isinstance(tool["inputSchema"]["properties"], dict)


_TOOL_FOR_ROUTE = {
    "get_summary": "summary", "list_engines": "engines", "list_questions": "questions",
    "get_recommendations": "recommendations", "get_proof": "proof", "list_runs": "runs",
    "list_answers": "answers", "list_citations": "citations",
}


@pytest.mark.parametrize("tool", list(_TOOL_FOR_ROUTE))
def test_each_mcp_tool_returns_the_rest_payload_for_its_own_tenant(
        client, alpha, beta, db_session, tool):
    token = _token_for(db_session, alpha)
    body = _rpc(client, token, "tools/call", {"name": tool, "arguments": {}}).json()
    result = body["result"]
    assert result["isError"] is False
    assert [c["type"] for c in result["content"]] == ["text"]
    text = result["content"][0]["text"]
    payload = json.loads(text)
    assert ": " not in text.split('"')[0] and "\n" not in text  # compact JSON
    assert "beta" not in text.lower()
    _assert_no_cost(payload)
    rest = client.get(f"/api/v1/{_TOOL_FOR_ROUTE[tool]}", headers=_auth(token)).json()
    for volatile in ("window",):  # the same day either way, but not worth a flaky test
        payload.pop(volatile, None)
        rest.pop(volatile, None)
    assert payload == rest


def test_mcp_tool_arguments_and_tool_errors(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    page = json.loads(_rpc(client, token, "tools/call", {
        "name": "list_answers", "arguments": {"limit": 2}}).json()["result"]["content"][0]["text"])
    assert len(page["answers"]) == 2 and page["next_cursor"]
    nxt = json.loads(_rpc(client, token, "tools/call", {
        "name": "list_answers",
        "arguments": {"limit": 2, "cursor": page["next_cursor"]},
    }).json()["result"]["content"][0]["text"])
    assert {a["id"] for a in nxt["answers"]}.isdisjoint({a["id"] for a in page["answers"]})

    # A tool that runs and fails: a result the assistant can read, isError set.
    for arguments, needle in (
        ({"start": "yesterday"}, "ISO date"),
        ({"limit": "two"}, "limit must be an integer"),
        ({"tenant": "beta"}, "unknown argument"),
        ({"limit": 9999}, "between 1 and 500"),
    ):
        result = _rpc(client, token, "tools/call", {
            "name": "list_answers", "arguments": arguments}).json()["result"]
        assert result["isError"] is True and needle in result["content"][0]["text"]

    # An unknown tool is a protocol error, not a tool result.
    err = _rpc(client, token, "tools/call", {"name": "drop_tables"}).json()
    assert err["error"]["code"] == -32602 and "result" not in err


def test_mcp_error_shapes(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    unknown = _rpc(client, token, "resources/list", msg_id=7)
    assert unknown.status_code == 200
    assert unknown.json() == {"jsonrpc": "2.0", "id": 7, "error": {
        "code": -32601, "message": "Method not found: resources/list"}}

    broken = client.post("/api/mcp", headers={**_auth(token), "Content-Type": "application/json"},
                         content=b"{not json")
    assert broken.status_code == 400
    assert broken.json() == {"jsonrpc": "2.0", "id": None,
                             "error": {"code": -32700, "message": "Parse error"}}

    for not_rpc in ({"id": 1, "method": "ping"}, {"jsonrpc": "2.0", "id": 1}, "ping", 5):
        bad = client.post("/api/mcp", headers=_auth(token), json=not_rpc)
        assert bad.status_code == 400 and bad.json()["error"]["code"] == -32600


def test_mcp_batch(client, alpha, db_session):
    token = _token_for(db_session, alpha)
    resp = client.post("/api/mcp", headers=_auth(token), json=[
        {"jsonrpc": "2.0", "id": 1, "method": "ping"},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "nope"},
    ])
    assert resp.status_code == 200
    assert [(r["id"], "result" in r) for r in resp.json()] == [(1, True), (2, False)]
    only_notes = client.post("/api/mcp", headers=_auth(token), json=[
        {"jsonrpc": "2.0", "method": "notifications/initialized"}])
    assert only_notes.status_code == 202 and only_notes.content == b""
    assert client.post("/api/mcp", headers=_auth(token), json=[]).json()["error"]["code"] == -32600
    too_many = [{"jsonrpc": "2.0", "id": i, "method": "ping"} for i in range(21)]
    assert client.post("/api/mcp", headers=_auth(token), json=too_many).status_code == 400


# --- Webhooks ----------------------------------------------------------------

@pytest.mark.parametrize("url", [
    "http://93.184.216.34/hook",            # not https
    "https://127.0.0.1/hook",
    "https://10.0.0.5/hook",
    "https://192.168.1.10/hook",
    "https://169.254.169.254/latest/meta-data",
    "https://[::1]/hook",
    "https://user:pw@93.184.216.34/hook",
    "ftp://93.184.216.34/hook",
    "not a url",
    "",
])
def test_webhook_creation_refuses_non_https_and_private_addresses(
        client, login, alpha, member, db_session, url):
    login(member, org_id="org_alpha")
    resp = client.post("/api/tenant/access/webhooks", json={"url": url, "kind": "json"})
    assert resp.status_code == 422, url
    assert db_session.exec(select(WebhookEndpoint)).all() == []


def test_webhook_create_list_delete_limit_and_audit(client, login, alpha, member, db_session):
    login(member, org_id="org_alpha")
    made = client.post("/api/tenant/access/webhooks",
                       json={"url": PUBLIC_URL + "/secret-path", "kind": "json"})
    assert made.status_code == 201
    secret = made.json()["secret"]
    assert secret.startswith("whsec_") and made.json()["events"] == ["alerts"]
    slack = client.post("/api/tenant/access/webhooks", json={"url": PUBLIC_URL, "kind": "slack"})
    assert slack.status_code == 201 and "secret" not in slack.json()
    assert client.post("/api/tenant/access/webhooks",
                       json={"url": PUBLIC_URL, "kind": "carrier-pigeon"}).status_code == 422

    listed = client.get("/api/tenant/access").json()["webhooks"]
    assert [w["kind"] for w in listed] == ["json", "slack"]
    # Neither the signing secret nor the full address comes back.
    assert secret not in json.dumps(listed) and "secret-path" not in json.dumps(listed)

    for _ in range(3):
        assert client.post("/api/tenant/access/webhooks",
                           json={"url": PUBLIC_URL, "kind": "slack"}).status_code == 201
    sixth = client.post("/api/tenant/access/webhooks", json={"url": PUBLIC_URL, "kind": "slack"})
    assert sixth.status_code == 422 and "5 webhooks" in sixth.json()["detail"]

    assert client.delete(f"/api/tenant/access/webhooks/{made.json()['id']}").status_code == 204
    assert len(db_session.exec(select(WebhookEndpoint)).all()) == 4
    actions = [a.action for a in db_session.exec(select(AuditLog)).all()]
    assert any(a.startswith("access.webhook.create") for a in actions)
    assert any(a.startswith("access.webhook.delete") for a in actions)
    assert all("secret-path" not in a and secret not in a for a in actions)


class _Recorder:
    """A mock HTTP transport: records each request, answers from a script."""

    def __init__(self, *answers):
        self.answers = list(answers) or [200]
        self.requests: list[httpx.Request] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        answer = self.answers[min(len(self.requests), len(self.answers)) - 1]
        if isinstance(answer, Exception):
            raise answer
        return httpx.Response(answer, headers={"location": "https://10.0.0.1/"}
                              if 300 <= answer < 400 else None)


@pytest.fixture()
def transport(monkeypatch):
    def install(*answers) -> _Recorder:
        recorder = _Recorder(*answers)
        monkeypatch.setattr(webhooks, "_transport", lambda: httpx.MockTransport(recorder))
        return recorder
    return install


def _hook(db, tenant, kind="json", url=PUBLIC_URL, secret="whsec_test") -> WebhookEndpoint:
    row = WebhookEndpoint(tenant_id=tenant.id, url=url, kind=kind,
                          secret=secret if kind == "json" else "")
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


_ALERTS = [{"severity": "high", "kind": "visibility_drop",
            "text": "ChatGPT fell 40.0pt (cap $50.00) <b>&"}]


def test_json_delivery_is_signed_over_the_exact_body(db_session, alpha, transport, monkeypatch):
    monkeypatch.setenv("SITE_URL", "https://app.example.com")
    sent = transport(200)
    hook = _hook(db_session, alpha)
    payload = webhooks.build_payload(alpha, run_id=7, headline="Alpha is named in 50% of "
                                     "AI answers.", alerts=_ALERTS)
    assert webhooks.deliver(db_session, hook, payload) is True

    (request,) = sent.requests
    assert request.method == "POST" and str(request.url) == PUBLIC_URL
    expected = "sha256=" + hmac.new(b"whsec_test", request.content, hashlib.sha256).hexdigest()
    assert request.headers["X-EverPresent-Signature"] == expected
    assert request.headers["X-EverPresent-Event"] == "alerts"
    body = json.loads(request.content)
    assert body["event"] == "alerts" and body["account"] == "Alpha" and body["run_id"] == 7
    assert body["headline"] == "Alpha is named in 50% of AI answers."
    assert body["alerts"][0]["severity"] == "high"
    assert body["alerts"][0]["kind"] == "visibility_drop"
    assert body["dashboard_url"] == "https://app.example.com/dashboard"
    assert "$" not in request.content.decode()  # no dollar figure, even from an alert's text
    _assert_no_cost(body)

    db_session.refresh(hook)
    assert hook.last_status == "ok: HTTP 200" and hook.last_delivered_at is not None


def test_slack_delivery_is_slacks_shape(db_session, alpha, transport, monkeypatch):
    monkeypatch.setenv("SITE_URL", "https://app.example.com")
    sent = transport(200)
    hook = _hook(db_session, alpha, kind="slack")
    payload = webhooks.build_payload(alpha, run_id=7, headline="Alpha is named in 50%.",
                                     alerts=_ALERTS)
    assert webhooks.deliver(db_session, hook, payload) is True
    (request,) = sent.requests
    body = json.loads(request.content)
    assert list(body) == ["text"]
    assert "X-EverPresent-Signature" not in request.headers
    lines = body["text"].split("\n")
    assert lines[0] == "*Alpha: AI answer visibility*"
    assert lines[1] == "Alpha is named in 50%."
    assert lines[2].startswith("• Act: ChatGPT fell 40.0pt") and "&lt;b&gt;&amp;" in lines[2]
    assert lines[3] == "<https://app.example.com/dashboard|Open the dashboard>"
    assert "$" not in body["text"]


def test_delivery_failure_is_recorded_retried_once_and_never_raised(
        db_session, alpha, transport):
    payload = webhooks.build_payload(alpha, run_id=1, headline="h", alerts=_ALERTS)
    hook = _hook(db_session, alpha)

    sent = transport(500, 500, 200)  # two attempts only: the third answer is never asked for
    assert webhooks.deliver(db_session, hook, payload) is False
    assert len(sent.requests) == 2 and hook.last_status == "failed: HTTP 500"
    assert hook.last_delivered_at is None

    sent = transport(httpx.ConnectTimeout("slow"), 200)  # the retry succeeds
    assert webhooks.deliver(db_session, hook, payload) is True
    assert len(sent.requests) == 2 and hook.last_status == "ok: HTTP 200"

    sent = transport(httpx.ConnectError("refused"))
    assert webhooks.deliver(db_session, hook, payload) is False
    assert len(sent.requests) == 2 and hook.last_status == "failed: could not connect"

    sent = transport(404)  # the receiver said no: asking again won't change it
    assert webhooks.deliver(db_session, hook, payload) is False
    assert len(sent.requests) == 1 and hook.last_status == "failed: HTTP 404"

    sent = transport(302)  # a redirect (here to a private address) is not followed
    assert webhooks.deliver(db_session, hook, payload) is False
    assert len(sent.requests) == 1 and "redirects are not followed" in hook.last_status

    sent = transport(RuntimeError("anything at all"))
    assert webhooks.deliver(db_session, hook, payload) is False
    assert hook.last_status == "failed: could not be sent"


def test_delivery_rechecks_the_address_every_time(db_session, alpha, transport):
    """An address accepted at creation can be re-pointed later: a row that
    now names a private or non-https address is never posted to."""
    payload = webhooks.build_payload(alpha, run_id=1, headline="h", alerts=_ALERTS)
    sent = transport(200)
    private = _hook(db_session, alpha, url="https://10.0.0.5/hook")
    assert webhooks.deliver(db_session, private, payload) is False
    assert "not a public internet address" in private.last_status
    plain = _hook(db_session, alpha, url="http://93.184.216.34/hook")
    assert webhooks.deliver(db_session, plain, payload) is False
    assert plain.last_status == "failed: the address is not https"
    assert sent.requests == []


def test_send_a_test_route(client, login, alpha, member, db_session, transport):
    sent = transport(200)
    hook = _hook(db_session, alpha, kind="slack")
    login(member, org_id="org_alpha")
    resp = client.post(f"/api/tenant/access/webhooks/{hook.id}/test")
    assert resp.status_code == 200 and resp.json() == {"ok": True, "status": "ok: HTTP 200"}
    assert "(test message)" in json.loads(sent.requests[0].content)["text"]

    sent = transport(500)
    failed = client.post(f"/api/tenant/access/webhooks/{hook.id}/test")
    assert failed.status_code == 200 and failed.json() == {
        "ok": False, "status": "failed: HTTP 500"}


def _real_drop(db, tenant: Tenant) -> Run:
    """Enough answers for a real change: 70% named three weeks ago, 30% now."""
    run = db.exec(select(Run).where(Run.tenant_id == tenant.id)).first()
    assert run is not None
    for days_ago, named in ((20, 42), (3, 18)):
        for i in range(60):
            r = Result(run_id=run.id, tenant_id=tenant.id, query_text="alpha question",
                       persona_name="p", persona_segment="generic",
                       surface=SurfaceCode.openai_api, mode=RunMode.A,
                       variant=ResultVariant.search, status=ResultStatus.ok,
                       created_at=utcnow() - timedelta(days=days_ago))
            db.add(r)
            db.commit()
            if i < named:
                db.add(Mention(result_id=r.id, tenant_id=tenant.id, entity_type="brand",
                               entity_name="Alpha", position=0, rank=1))
    db.commit()
    return run


def test_run_complete_hook_posts_the_alerts_to_the_tenants_webhooks_only(
        db_session, alpha, beta, transport):
    run = _real_drop(db_session, alpha)
    mine = _hook(db_session, alpha, kind="json")
    paused = _hook(db_session, alpha, kind="slack")
    paused.active = False
    theirs = _hook(db_session, beta, kind="slack")
    db_session.add(paused)
    db_session.commit()
    sent = transport(200)

    from api.notifications import notify_run_complete

    # No email is set up for this tenant: the webhook goes out all the same.
    assert notify_run_complete(db_session, run, alpha) is False
    (request,) = sent.requests
    body = json.loads(request.content)
    assert body["run_id"] == run.id and body["account"] == "Alpha" and body["test"] is False
    assert any(a["kind"] == "visibility_drop" and a["severity"] == "high"
               for a in body["alerts"])
    assert body["headline"].startswith("Alpha is named in")
    _assert_no_cost(body)
    db_session.refresh(mine)
    db_session.refresh(theirs)
    assert mine.last_status == "ok: HTTP 200"
    assert theirs.last_status == "" and paused.last_status == ""


def test_run_complete_hook_survives_a_failing_webhook_and_posts_nothing_without_alerts(
        db_session, alpha, beta, transport, monkeypatch):
    # Beta has answers but nothing changed: nothing is posted.
    quiet = _hook(db_session, beta)
    sent = transport(200)
    from api.notifications import notify_run_complete

    beta_run = db_session.exec(select(Run).where(Run.tenant_id == beta.id)).first()
    assert beta_run is not None
    notify_run_complete(db_session, beta_run, beta)
    assert sent.requests == [] and quiet.last_status == ""

    # Alpha has a real drop and a receiver that is down: the run hook returns.
    run = _real_drop(db_session, alpha)
    hook = _hook(db_session, alpha)
    transport(httpx.ConnectError("down"))
    assert notify_run_complete(db_session, run, alpha) is False
    db_session.refresh(hook)
    assert hook.last_status == "failed: could not connect"

    # Even a delivery layer that blows up outright does not reach the run.
    def boom(*_a, **_k):
        raise RuntimeError("webhooks are broken")
    monkeypatch.setattr(webhooks, "deliver", boom)
    assert webhooks.deliver_run_alerts(db_session, run, alpha) == 0
    assert notify_run_complete(db_session, run, alpha) is False
