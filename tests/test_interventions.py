"""Intervention ledger: the tenant-scoped routes that log and remove a fix."""

from sqlmodel import select

from api.models import Intervention, Run, RunStatus, Tenant, User


def _setup(db):
    tenant = Tenant(name="Acme", slug="acme", clerk_org_id="org_acme")
    db.add(tenant)
    db.commit()
    run = Run(tenant_id=tenant.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    return tenant, run


# The older before/after report (interventions_report) and its two tests are
# gone: it gave a fix a second number beside the proof engine's. What a fix
# did is tested in test_proof.py, test_fix_experiments.py and
# test_sweep_proof.py.

def test_intervention_routes_scoped_to_org(client, login, db_session):
    tenant, _run = _setup(db_session)
    user = User(email="member@acme.example", clerk_user_id="user_acme")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)
    login(user, org_id="org_acme")

    created = client.post("/api/tenant/interventions", json={
        "query_text": "q fix", "url": "https://acme.com/new", "shipped_at": "2026-06-10",
    })
    assert created.status_code == 201, created.text
    body = created.json()
    assert body["created_by"] == "member@acme.example"

    # Logged fixes are listed by the proof endpoint, the one place a fix is
    # measured; the old GET /interventions list is gone.
    assert client.get("/api/tenant/interventions").status_code == 405
    listed = client.get("/api/tenant/proof").json()
    assert [i["shipped_at"] for i in listed["items"]] == ["2026-06-10"]

    bad = client.post("/api/tenant/interventions", json={"query_text": "  "})
    assert bad.status_code == 422

    gone = client.delete(f"/api/tenant/interventions/{body['id']}")
    assert gone.status_code == 204
    assert db_session.exec(select(Intervention)).all() == []
