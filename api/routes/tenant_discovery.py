"""Discovery routes: what a tenant should be tracking but is not.

Two audiences in one file. The client routes resolve the tenant from the
session like every tenant route (api.tenancy) and let the client ask for a
change or dismiss a suggestion. The admin routes sit under the superadmin
dependency, the same guard api/routes/admin.py uses, and are the only place a
request is carried out: a new question changes what is measured and what a
run costs, so the operator approves it. `router` carries both and is what
api/main.py registers."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from pydantic import Field as PydanticField
from sqlmodel import Session, select

from api import discovery_service
from api.auth import AuthedUser, require_superadmin
from api.db import get_session
from api.discovery_service import DiscoveryError
from api.models import Tenant
from api.tenancy import TenantContext, get_current_tenant

client_router = APIRouter(prefix="/tenant/discovery")
admin_router = APIRouter(prefix="/admin", dependencies=[Depends(require_superadmin)])

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]
Admin = Annotated[AuthedUser, Depends(require_superadmin)]


def _refuse(exc: DiscoveryError) -> HTTPException:
    return HTTPException(status_code=exc.status, detail=str(exc))


def _actor(ctx: TenantContext) -> str:
    return ctx.authed.user.email or "client"


# --- client ------------------------------------------------------------------


@client_router.get("")
def discovery(ctx: Ctx, session: Db) -> dict:
    """The Discover screen. Suggestions are recomputed from stored answers on
    each read (no provider or model call), so the lists follow the last run."""
    return discovery_service.discovery_payload(session, ctx.tenant)


class RequestBody(BaseModel):
    # The client's own wording for a suggested question (a sub-search is a
    # search string, not a question). Ignored for rivals and pauses.
    text: str | None = PydanticField(default=None, max_length=2000)


@client_router.post("/{suggestion_id}/request")
def request_suggestion(suggestion_id: int, ctx: Ctx, session: Db,
                       payload: RequestBody | None = None) -> dict:
    """Ask the operator to act on a suggestion. Nothing is tracked or paused
    until the operator approves."""
    try:
        row = discovery_service.request_suggestion(
            session, ctx.tenant, suggestion_id, _actor(ctx),
            text=payload.text if payload else None)
    except DiscoveryError as exc:
        raise _refuse(exc) from exc
    session.commit()
    session.refresh(row)
    return discovery_service._public(row)


@client_router.post("/{suggestion_id}/dismiss")
def dismiss_suggestion(suggestion_id: int, ctx: Ctx, session: Db) -> dict:
    """Dismiss a suggestion, or withdraw a request not yet decided. It is not
    suggested again."""
    try:
        row = discovery_service.dismiss_suggestion(session, ctx.tenant, suggestion_id,
                                                   _actor(ctx))
    except DiscoveryError as exc:
        raise _refuse(exc) from exc
    session.commit()
    session.refresh(row)
    return discovery_service._public(row)


class OwnRequest(BaseModel):
    kind: str
    text: str = PydanticField(max_length=2000)


@client_router.post("/requests", status_code=201)
def request_own(payload: OwnRequest, ctx: Ctx, session: Db) -> dict:
    """Ask for a question or a rival of your own."""
    try:
        row = discovery_service.request_own(session, ctx.tenant, payload.kind, payload.text,
                                            _actor(ctx))
    except DiscoveryError as exc:
        raise _refuse(exc) from exc
    session.commit()
    session.refresh(row)
    return discovery_service._public(row)


# --- operator ----------------------------------------------------------------


def _tenant_or_404(session: Session, slug: str) -> Tenant:
    tenant = session.exec(select(Tenant).where(Tenant.slug == slug)).first()
    if tenant is None:
        raise HTTPException(status_code=404, detail="No such tenant")
    return tenant


@admin_router.get("/tenants/{slug}/tracking-requests")
def tracking_requests(slug: str, session: Db) -> dict:
    return discovery_service.operator_payload(session, _tenant_or_404(session, slug))


@admin_router.post("/tenants/{slug}/tracking-requests/{suggestion_id}/approve")
def approve_request(slug: str, suggestion_id: int, session: Db, admin: Admin) -> dict:
    """Carry out a client's request: add the question (inside the plan's
    question limit), add the rival, or pause the question. When it cannot be
    done the answer says why and nothing changes."""
    tenant = _tenant_or_404(session, slug)
    try:
        out = discovery_service.approve(session, tenant, suggestion_id, admin.user.email)
    except DiscoveryError as exc:
        session.rollback()
        raise _refuse(exc) from exc
    session.commit()
    return out


class DeclineBody(BaseModel):
    note: str = PydanticField(default="", max_length=1000)


@admin_router.post("/tenants/{slug}/tracking-requests/{suggestion_id}/decline")
def decline_request(slug: str, suggestion_id: int, session: Db, admin: Admin,
                    payload: DeclineBody | None = None) -> dict:
    tenant = _tenant_or_404(session, slug)
    try:
        row = discovery_service.decline(session, tenant, suggestion_id, admin.user.email,
                                        payload.note if payload else "")
    except DiscoveryError as exc:
        raise _refuse(exc) from exc
    session.commit()
    session.refresh(row)
    return discovery_service._public(row)


router = APIRouter()
router.include_router(client_router)
router.include_router(admin_router)
