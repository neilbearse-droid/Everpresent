"""The answer reader's two reads: what it adds for the client (tenant from
the session, like every tenant route) and how far it agrees with the
detector (superadmin only, addressed by slug like the other admin routes)."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from sqlmodel import Session, select

from api import reader_service
from api.auth import require_superadmin
from api.db import get_session
from api.models import Tenant
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter()

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]


@router.get("/tenant/reader")
def tenant_reader(ctx: Ctx, session: Db, start: str | None = None,
                  end: str | None = None) -> dict:
    return reader_service.reader_summary(session, ctx.tenant_id, start, end)


@router.get("/admin/tenants/{slug}/reader-agreement",
            dependencies=[Depends(require_superadmin)])
def reader_agreement(slug: str, session: Db, start: str | None = None,
                     end: str | None = None) -> dict:
    tenant = session.exec(select(Tenant).where(Tenant.slug == slug)).first()
    if tenant is None or tenant.id is None:
        raise HTTPException(status_code=404, detail="No such tenant")
    return reader_service.agreement(session, tenant.id, start, end)
