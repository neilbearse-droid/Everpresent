"""The track record of each kind of fix (api.learning_service).

Two routes, in a module of their own so the learning loop can be read in
one place: the client's (pooled counts and their own, nothing else about
anyone else) and the operator's calibration view."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from sqlmodel import Session, select

from api import learning_service
from api.auth import AuthedUser, require_superadmin
from api.db import get_session
from api.models import Tenant
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter()

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]
Admin = Annotated[AuthedUser, Depends(require_superadmin)]


@router.get("/tenant/learning")
def tenant_learning(ctx: Ctx, session: Db) -> dict:
    """For each kind of fix with enough measured outcomes: how many were
    measured on the platform and how many showed a proven lift, and the
    client's own. The tenant comes from the session, never from the request."""
    return learning_service.client_track_record(session, ctx.tenant_id)


@router.get("/admin/learning")
def admin_learning(session: Db, admin: Admin, slug: str | None = None) -> dict:
    """The calibration view: the table's odds against what was measured, per
    kind of fix, with what was left out and why. `slug` adds that client's
    own counts beside the pooled ones."""
    tenant_id = None
    if slug:
        tenant = session.exec(select(Tenant).where(Tenant.slug == slug)).first()
        if tenant is None:
            raise HTTPException(status_code=404, detail="No such tenant")
        tenant_id = tenant.id
    return learning_service.calibration(session, tenant_id)
