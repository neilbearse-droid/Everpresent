"""Settings → Access: the signed-in side of programmatic access. A member
makes and revokes the account's read-only API tokens and manages the
addresses its alerts are posted to.

The tenant is the session's, as in api/routes/tenant.py: a token or webhook
id that belongs to another tenant is a 404, never a read or a write. A token
is returned once, by the create call, and by nothing afterwards. Every
change is written to the audit log in the same transaction."""

import os
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from pydantic import Field as PydanticField
from sqlmodel import Session, col, func, select

from api import access_service, webhooks
from api.audit import write_audit
from api.db import get_session
from api.models import ApiToken, WebhookEndpoint, utcnow
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter(prefix="/tenant/access")

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]


def _endpoints() -> dict[str, str | bool]:
    """Where the API and the MCP endpoint are reached from outside: under the
    app's public address (SITE_URL), which routes /api to this service. With
    SITE_URL unset the paths alone are returned and the page says so."""
    base = os.environ.get("SITE_URL", "").strip().rstrip("/")
    if not base.startswith(("https://", "http://")):
        base = ""
    return {"rest": f"{base}/api/v1", "mcp": f"{base}/api/mcp", "absolute": bool(base)}


@router.get("")
def access(ctx: Ctx, session: Db) -> dict:
    hooks = session.exec(
        select(WebhookEndpoint).where(WebhookEndpoint.tenant_id == ctx.tenant_id)
        .order_by(col(WebhookEndpoint.id))
    ).all()
    return {
        "tokens": [access_service.token_public(t)
                   for t in access_service.active_tokens(session, ctx.tenant_id)],
        "webhooks": [webhooks.endpoint_public(h) for h in hooks],
        "endpoints": _endpoints(),
        "limits": {"tokens": access_service.MAX_ACTIVE_TOKENS,
                   "webhooks": webhooks.MAX_ENDPOINTS,
                   "requests_per_minute": access_service.RATE_LIMIT_REQUESTS},
    }


class TokenIn(BaseModel):
    name: str = PydanticField(default="", max_length=80)


@router.post("/tokens", status_code=201)
def create_token(payload: TokenIn, ctx: Ctx, session: Db) -> dict:
    try:
        row, token = access_service.create_token(
            session, ctx.tenant_id, payload.name, ctx.authed.user.email)
    except access_service.AccessError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"access.token.create id={row.id} name={row.name!r}")
    session.commit()
    session.refresh(row)
    # The only time the token leaves the server.
    return {**access_service.token_public(row), "token": token}


@router.delete("/tokens/{token_id}", status_code=204)
def revoke_token(token_id: int, ctx: Ctx, session: Db) -> None:
    row = session.get(ApiToken, token_id)
    if row is None or row.tenant_id != ctx.tenant_id or row.revoked_at is not None:
        raise HTTPException(status_code=404, detail="No such token")
    row.revoked_at = utcnow()
    session.add(row)
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"access.token.revoke id={row.id} name={row.name!r}")
    session.commit()


class WebhookIn(BaseModel):
    url: str = PydanticField(max_length=webhooks.MAX_URL_CHARS)
    kind: str = "slack"


def _own_webhook(session: Session, ctx: TenantContext, webhook_id: int) -> WebhookEndpoint:
    row = session.get(WebhookEndpoint, webhook_id)
    if row is None or row.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such webhook")
    return row


@router.post("/webhooks", status_code=201)
def create_webhook(payload: WebhookIn, ctx: Ctx, session: Db) -> dict:
    if payload.kind not in webhooks.KINDS:
        raise HTTPException(status_code=422, detail="kind must be slack or json")
    existing = session.exec(
        select(func.count()).select_from(WebhookEndpoint)
        .where(WebhookEndpoint.tenant_id == ctx.tenant_id)
    ).one()
    if existing >= webhooks.MAX_ENDPOINTS:
        raise HTTPException(
            status_code=422,
            detail=f"This account already has {webhooks.MAX_ENDPOINTS} webhooks. "
                   "Remove one first.")
    try:
        url = webhooks.validate_url(payload.url)
    except webhooks.WebhookError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    row = WebhookEndpoint(
        tenant_id=ctx.tenant_id, url=url, kind=payload.kind,
        secret=webhooks.new_secret() if payload.kind == "json" else "",
        events=list(webhooks.EVENTS))
    session.add(row)
    session.flush()
    # The address is not written to the audit log: for Slack it is a credential.
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"access.webhook.create id={row.id} kind={row.kind} "
                       f"to={webhooks.mask_url(url)}")
    session.commit()
    session.refresh(row)
    out = webhooks.endpoint_public(row)
    if row.kind == "json":
        # Shown once, like a token: it is what the receiver verifies with.
        out["secret"] = row.secret
    return out


@router.delete("/webhooks/{webhook_id}", status_code=204)
def delete_webhook(webhook_id: int, ctx: Ctx, session: Db) -> None:
    row = _own_webhook(session, ctx, webhook_id)
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"access.webhook.delete id={row.id} kind={row.kind}")
    session.delete(row)
    session.commit()


@router.post("/webhooks/{webhook_id}/test")
def test_webhook(webhook_id: int, ctx: Ctx, session: Db) -> dict:
    """Post a sample alert now, so the address can be checked without
    waiting for a run."""
    row = _own_webhook(session, ctx, webhook_id)
    ok = webhooks.send_test(session, ctx.tenant, row)
    return {"ok": ok, "status": row.last_status}
