"""Pre-flight test routes. The tenant always comes from the session's org
context (api.tenancy), never from a request parameter, and nothing returned
here carries a cost or a model id (see `client_test`)."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlmodel import Session

from api import preflight_service
from api.db import get_session
from api.models import PreflightTest
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter(prefix="/tenant/preflight")

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]


class PreflightRequest(BaseModel):
    query_id: int
    draft_id: int | None = None
    text: str = ""
    current_url: str = ""


@router.get("")
def preflight_overview(ctx: Ctx, session: Db) -> dict:
    """Whether a test can run, the questions to pick from, and past tests."""
    return preflight_service.overview(session, ctx.tenant)


@router.post("", status_code=201)
def start_preflight(payload: PreflightRequest, ctx: Ctx, session: Db) -> dict:
    """Store a test and hand it to the worker. The engine calls are not made
    in this request."""
    try:
        test = preflight_service.create_test(
            session, ctx.tenant, query_id=payload.query_id, draft_id=payload.draft_id,
            text=payload.text, current_url=payload.current_url,
            created_by=ctx.authed.user.email,
        )
    except preflight_service.PreflightUnavailable as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    assert test.id is not None
    try:
        from api.queue import enqueue_preflight

        enqueue_preflight(test.id)
    except Exception as exc:  # noqa: BLE001 — a test nobody will run must not sit queued
        preflight_service.mark_failed(
            session, test, "The test could not be started. Try again shortly.")
        raise HTTPException(status_code=503, detail=test.error) from exc
    return preflight_service.client_test(test)


@router.get("/{test_id}")
def preflight_detail(test_id: int, ctx: Ctx, session: Db) -> dict:
    preflight_service.reap_stale(session, ctx.tenant_id)
    test = session.get(PreflightTest, test_id)
    if test is None or test.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such test")
    return preflight_service.client_test(test, detail=True)
