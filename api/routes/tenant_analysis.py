"""The Analysis screen's read. Tenant comes from the session, as on every
tenant route (api.tenancy); there is no request-side way to name a tenant."""

from typing import Annotated

from fastapi import APIRouter, Depends
from sqlmodel import Session

from api import analysis_service
from api.db import get_session
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter(prefix="/tenant")

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]


@router.get("/analysis")
def analysis_route(ctx: Ctx, session: Db, start: str | None = None,
                   end: str | None = None) -> dict:
    return analysis_service.analysis(session, ctx.tenant_id, start, end)
