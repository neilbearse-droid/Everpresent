"""The public read-only API, under /api/v1.

Authentication is `Authorization: Bearer <token>` with a token made in
Settings (api/access_service.py). The token names the tenant; no route takes
a tenant in the path, the query string or the body, so one tenant's token
cannot address another tenant's data. Every route is a GET and none writes
anything but the token's last-used time.

The surface is deliberately small and is meant to stay stable: each route is
one of the reads in api/access_service.py, which the MCP tools share. Dates
are the dashboard's `start` and `end` (inclusive ISO dates). No response
carries a cost, a spend figure, a price or a model tier."""

from collections.abc import Callable
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException
from sqlmodel import Session

from api import access_service
from api.access_service import AccessError, token_tenant
from api.db import get_session
from api.models import Tenant

router = APIRouter(prefix="/v1", tags=["public API"])

Caller = Annotated[Tenant, Depends(token_tenant)]
Db = Annotated[Session, Depends(get_session)]


def _read(fn: Callable[..., dict], *args: Any, **kwargs: Any) -> dict:
    try:
        return fn(*args, **kwargs)
    except AccessError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


@router.get("/summary")
def summary(tenant: Caller, session: Db, start: str | None = None,
            end: str | None = None) -> dict:
    """The headline mention rate with its range and change, overall and per engine."""
    return _read(access_service.summary, session, tenant, start, end)


@router.get("/engines")
def engines(tenant: Caller, session: Db, start: str | None = None,
            end: str | None = None) -> dict:
    """Each engine in full, including how often it searched."""
    return _read(access_service.engines, session, tenant, start, end)


@router.get("/questions")
def questions(tenant: Caller, session: Db, start: str | None = None,
              end: str | None = None) -> dict:
    """The mention rate per question, overall and per engine."""
    return _read(access_service.questions, session, tenant, start, end)


@router.get("/recommendations")
def recommendations(tenant: Caller, session: Db, status: str | None = None) -> dict:
    """The ranked list with evidence grade and status. `status=all` adds closed plays."""
    return _read(access_service.recommendations, session, tenant, status)


@router.get("/proof")
def proof(tenant: Caller, session: Db) -> dict:
    """Each fix as an experiment, with its verdict."""
    return _read(access_service.proof, session, tenant)


@router.get("/runs")
def runs(tenant: Caller, session: Db, limit: str | None = None) -> dict:
    """Recent runs, newest first."""
    return _read(access_service.runs, session, tenant, limit)


@router.get("/answers")
def answers(tenant: Caller, session: Db, run_id: str | None = None,
            limit: str | None = None, cursor: str | None = None,
            start: str | None = None, end: str | None = None) -> dict:
    """Answer rows, newest first, paginated with `cursor`."""
    return _read(access_service.answers, session, tenant, run_id, limit, cursor, start, end)


@router.get("/citations")
def citations(tenant: Caller, session: Db, start: str | None = None,
              end: str | None = None) -> dict:
    """Cited domains and pages, and domains read but not cited."""
    return _read(access_service.citations, session, tenant, start, end)
