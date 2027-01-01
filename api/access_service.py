"""Programmatic access: read-only API tokens, and the reads they open.

A token belongs to one tenant and can only read. It is made here, shown to
the person once, and stored as a SHA-256 digest (the same approach as the
log-ingest token in api/routes/ingest.py), so a leaked database row cannot be
used against the API.

The reads below are the whole public surface. The REST routes
(api/routes/public_api.py) and the MCP tools (api/mcp_server.py) both call
them, so the two can't drift apart. Each read maps to a service function the
dashboard already uses; nothing new is measured here, with one exception that
says so (`questions`). Every payload passes through `strip_cost` on the way
out: what a run costs, the spend cap, prices and model tiers are internal
(see `client_run` in api/runs_service.py for the rule)."""

import re
import secrets
import time
from datetime import UTC, datetime, timedelta
from typing import Annotated, Any

from fastapi import Depends, Header, HTTPException
from sqlalchemy import func, not_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, select

from api.db import get_session
from api.models import (
    ApiToken,
    Mention,
    Query,
    Recommendation,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    Tenant,
    TenantStatus,
    utcnow,
)
from api.routes.ingest import hash_token

MAX_ACTIVE_TOKENS = 10
TOKEN_PREFIX = "ep_"
# How much of a token is kept in the clear, so a person can tell theirs apart.
DISPLAY_PREFIX_CHARS = 8
# last_used_at is a convenience for the Settings page, not a log: writing it
# on every request would turn each read into a write.
LAST_USED_EVERY = timedelta(minutes=1)

# A small fixed window per token. It lives in this process's memory, so with
# several API processes the real ceiling is this times the process count, and
# a restart clears it. It stops a runaway script from hammering the database;
# it is not a security boundary.
RATE_LIMIT_REQUESTS = 120
RATE_LIMIT_WINDOW_SECONDS = 60
_windows: dict[int, tuple[float, int]] = {}


class AccessError(ValueError):
    """A request the caller can fix (a bad date, a limit out of range)."""


# --- Tokens -----------------------------------------------------------------

def new_token() -> str:
    """32 random bytes, URL-safe, with a prefix that makes a leaked token
    recognisable in a log or a code search."""
    return TOKEN_PREFIX + secrets.token_urlsafe(32)


def active_tokens(session: Session, tenant_id: int) -> list[ApiToken]:
    return list(session.exec(
        select(ApiToken)
        .where(ApiToken.tenant_id == tenant_id, col(ApiToken.revoked_at).is_(None))
        .order_by(col(ApiToken.id))
    ).all())


def create_token(session: Session, tenant_id: int, name: str, created_by: str
                 ) -> tuple[ApiToken, str]:
    """(row, the token itself). The token is returned once and never stored.
    The caller owns the commit, so the audit row rides the same transaction."""
    if len(active_tokens(session, tenant_id)) >= MAX_ACTIVE_TOKENS:
        raise AccessError(
            f"This account already has {MAX_ACTIVE_TOKENS} active tokens. "
            "Revoke one you no longer use first.")
    token = new_token()
    row = ApiToken(tenant_id=tenant_id, name=name.strip()[:80] or "Unnamed token",
                   token_hash=hash_token(token), prefix=token[:DISPLAY_PREFIX_CHARS],
                   created_by=created_by)
    session.add(row)
    session.flush()
    return row, token


def token_public(row: ApiToken) -> dict[str, Any]:
    """A token as the Settings page may show it: never the token or its hash."""
    return {"id": row.id, "name": row.name, "prefix": row.prefix,
            "created_at": row.created_at, "created_by": row.created_by,
            "last_used_at": row.last_used_at, "revoked_at": row.revoked_at}


def _aware(dt: datetime) -> datetime:
    return dt if dt.tzinfo else dt.replace(tzinfo=UTC)


def _check_rate(token_id: int) -> None:
    now = time.monotonic()
    started, used = _windows.get(token_id, (now, 0))
    if now - started >= RATE_LIMIT_WINDOW_SECONDS:
        started, used = now, 0
    if used >= RATE_LIMIT_REQUESTS:
        wait = max(1, int(RATE_LIMIT_WINDOW_SECONDS - (now - started)) + 1)
        raise HTTPException(
            status_code=429,
            detail=f"Too many requests for this token. Try again in {wait} seconds.",
            headers={"Retry-After": str(wait)})
    _windows[token_id] = (started, used + 1)


def reset_rate_limits() -> None:
    """For tests: the windows are process-wide."""
    _windows.clear()


def authenticate(session: Session, authorization: str) -> tuple[Tenant, ApiToken]:
    """The tenant a bearer token belongs to. 401 for a missing, unknown or
    revoked token (one message for all three: the caller learns nothing about
    which tokens exist)."""
    denied = HTTPException(status_code=401, detail="Invalid or revoked API token",
                           headers={"WWW-Authenticate": "Bearer"})
    scheme, _, token = authorization.strip().partition(" ")
    token = token.strip()
    if scheme.lower() != "bearer" or not token.startswith(TOKEN_PREFIX) or len(token) < 40:
        raise denied
    digest = hash_token(token)
    row = session.exec(select(ApiToken).where(ApiToken.token_hash == digest)).first()
    if row is None or not secrets.compare_digest(row.token_hash, digest) \
            or row.revoked_at is not None:
        raise denied
    tenant = session.get(Tenant, row.tenant_id)
    if tenant is None:
        raise denied
    if tenant.status == TenantStatus.archived:
        raise HTTPException(status_code=403, detail="This account is archived")
    assert row.id is not None
    _check_rate(row.id)
    now = utcnow()
    if row.last_used_at is None or now - _aware(row.last_used_at) >= LAST_USED_EVERY:
        row.last_used_at = now
        session.add(row)
        session.commit()
    return tenant, row


def token_tenant(
    session: Annotated[Session, Depends(get_session)],
    authorization: Annotated[str, Header()] = "",
) -> Tenant:
    """FastAPI dependency for the token-authenticated routes. The tenant comes
    from the token and from nothing else in the request."""
    tenant, _row = authenticate(session, authorization)
    return tenant


# --- The cost rule ----------------------------------------------------------

# A key is cost-like when one of its words is one of these. Whole words, not
# substrings: "capped_by" (why a fix is not called proven) and "capture" are
# not about money, "spend_cap" and "cap" are.
_COST_WORDS = frozenset({
    "cost", "costs", "spend", "spent", "price", "prices", "priced", "pricing",
    "usd", "cap", "caps", "billed", "billing", "tier", "tiers",
})
_WORD_SPLIT = re.compile(r"[^a-z0-9]+")
_MONEY = re.compile(r"\(?\s*(?:cap\s+)?(?:US)?\$\s?\d[\d,]*(?:\.\d+)?\s*\)?")


def cost_like(key: str) -> bool:
    return any(word in _COST_WORDS for word in _WORD_SPLIT.split(str(key).lower()))


def strip_cost(value: Any) -> Any:
    """Drop every cost-like key, at any depth. The reads below are built not
    to carry one; this is the second line, for the day a service function
    grows a field nobody thought about here."""
    if isinstance(value, dict):
        return {k: strip_cost(v) for k, v in value.items() if not cost_like(k)}
    if isinstance(value, list | tuple):
        return [strip_cost(v) for v in value]
    return value


def _public(payload: dict) -> dict:
    """A read's payload as it leaves: cost-like keys dropped, and every time
    written one way (ISO 8601, UTC, "Z"), so REST and MCP give the same text
    whichever encoder serialises them. Stored times are UTC; SQLite hands
    them back without a zone."""
    def plain(value: Any) -> Any:
        if isinstance(value, datetime):
            return _aware(value).astimezone(UTC).isoformat().replace("+00:00", "Z")
        if isinstance(value, dict):
            return {k: plain(v) for k, v in value.items()}
        if isinstance(value, list):
            return [plain(v) for v in value]
        return value

    return plain(strip_cost(payload))


def _no_money(text: str | None) -> str | None:
    """A run note can carry an amount ("cap $50.00"); the API never does."""
    if not text:
        return text
    return re.sub(r"\s{2,}", " ", _MONEY.sub(" ", text)).strip()


# --- Parameters -------------------------------------------------------------

def clean_range(start: str | None, end: str | None) -> tuple[str | None, str | None]:
    """The dashboard's start/end (inclusive ISO dates). The dashboard ignores
    a value it can't read; an API caller gets told, because a silently
    dropped filter looks like a wrong number."""
    out: list[str | None] = []
    for name, value in (("start", start), ("end", end)):
        value = (value or "").strip() or None
        if value is not None:
            try:
                datetime.fromisoformat(value)
            except ValueError as exc:
                raise AccessError(f"{name} must be an ISO date such as 2027-01-31") from exc
        out.append(value)
    if out[0] and out[1] and out[0][:10] > out[1][:10]:
        raise AccessError("start must not be after end")
    return out[0], out[1]


def clean_int(name: str, value: Any, *, default: int, low: int, high: int) -> int:
    if value is None or value == "":
        return default
    try:
        number = int(value)
    except (TypeError, ValueError) as exc:
        raise AccessError(f"{name} must be a whole number") from exc
    if isinstance(value, bool) or not low <= number <= high:
        raise AccessError(f"{name} must be between {low} and {high}")
    return number


# --- The reads --------------------------------------------------------------

def _rate_fields(entry: dict) -> dict[str, Any]:
    """Rate, range, sample and change from a mention_rates entry. With no
    answers there is no rate: None, not 0."""
    has = bool(entry.get("answers"))
    change = entry.get("change") or {}
    return {
        "rate": entry.get("rate") if has else None,
        "low": entry.get("low") if has else None,
        "high": entry.get("high") if has else None,
        "answers": entry.get("answers", 0),
        "mentioned": entry.get("mentioned", 0),
        "change": {"verdict": change.get("verdict", "not enough data"),
                   "delta": change.get("delta"), "p_value": change.get("p_value")},
    }


def summary(session: Session, tenant: Tenant, start: str | None = None,
            end: str | None = None) -> dict:
    """The headline: how often AI answers name the brand, with its range and
    whether it has really changed, overall and per engine. The same figures
    as the Overview (api.dashboards.measurement.mention_rates)."""
    from api.dashboards.common import _brand_name
    from api.dashboards.measurement import mention_rates

    assert tenant.id is not None
    start, end = clean_range(start, end)
    rates = mention_rates(session, tenant.id, start, end)
    overall = rates["overall"]
    return _public({
        "brand": _brand_name(session, tenant.id),
        "window": rates["window"],
        # "generic": answers with no persona only. "all": this account has no
        # persona-free answers, so every answer counts.
        "population": rates["segment"],
        "overall": {**_rate_fields(overall), "questions": overall.get("prompts", 0),
                    "weighting": overall.get("weighting")},
        "engines": [{"engine": e["surface"], "label": e["label"], **_rate_fields(e)}
                    for e in rates["engines"]],
    })


def engines(session: Session, tenant: Tenant, start: str | None = None,
            end: str | None = None) -> dict:
    """Each engine in full: its rate, how many questions it was asked, how
    often it searched when left to decide, the rate when a search is forced,
    and for Google AI Overviews how often one was shown."""
    from api.dashboards.measurement import mention_rates

    assert tenant.id is not None
    start, end = clean_range(start, end)
    rates = mention_rates(session, tenant.id, start, end)

    def side(entry: dict | None) -> dict | None:
        if not entry:
            return None
        out = _rate_fields(entry)
        if "searched_rate" in entry:
            out["searched_rate"] = entry["searched_rate"]
        return out

    return _public({
        "window": rates["window"],
        "population": rates["segment"],
        "engines": [{
            "engine": e["surface"], "label": e["label"], **_rate_fields(e),
            "questions": e.get("prompts", 0),
            # Part of this window's answers were asked with the search forced.
            "partly_forced": bool(e.get("forced")),
            "unforced": side(e.get("unforced")),
            "when_searching": side(e.get("when_searching")),
            "overview": e.get("overview"),
        } for e in rates["engines"]],
    })


def questions(session: Session, tenant: Tenant, start: str | None = None,
              end: str | None = None) -> dict:
    """The mention rate per question, overall and per engine.

    This is the one read with no dashboard function behind it. It counts the
    same answers as the headline (ok answers, the measured variant, no
    persona where the account has persona-free answers, Google searches that
    showed no AI Overview left out, the last 28 days unless dates are given)
    and groups them by question. It applies no audience weighting and makes
    no change verdict: a single question has too few answers for either.
    Branded, agent and paused questions are listed with `in_headline` false,
    because the headline leaves them out."""
    from api.dashboards.common import (
        _date_window,
        _generic_only,
        _off_score_query_texts,
        _surface_label,
        _utc,
    )
    from api.dashboards.measurement import MENTION_WINDOW_DAYS, _no_overview_cond
    from engine.processing.stats import rate_summary

    assert tenant.id is not None
    start, end = clean_range(start, end)
    lo, hi = _date_window(start, end)
    hi_eff = _utc(hi) if hi is not None else datetime.now(UTC)
    lo_eff = _utc(lo) if lo is not None else hi_eff - timedelta(days=MENTION_WINDOW_DAYS)
    conds: list[Any] = [
        Result.tenant_id == tenant.id,
        Result.status == ResultStatus.ok,
        Result.variant == ResultVariant.search,
        col(Result.created_at) >= lo_eff,
        col(Result.created_at) < hi_eff,
    ]
    seg_conds, population = _generic_only(session, conds)
    conds += [*seg_conds, not_(_no_overview_cond())]
    brand_hits = (
        select(col(Mention.result_id))
        .where(Mention.tenant_id == tenant.id, Mention.entity_type == "brand")
        .distinct()
        .subquery()
    )
    rows = session.execute(
        sa_select(col(Result.query_text), col(Result.surface),
                  func.count(col(Result.id)), func.count(brand_hits.c.result_id))
        .outerjoin(brand_hits, brand_hits.c.result_id == col(Result.id))
        .where(*conds)
        .group_by(col(Result.query_text), col(Result.surface))
    ).all()
    cells: dict[str, dict[str, tuple[int, int]]] = {}
    for text, surface, n, k in rows:
        cells.setdefault(text, {})[str(getattr(surface, "value", surface))] = (int(k), int(n))

    def rate(k: int, n: int) -> dict[str, Any]:
        if not n:
            return {"rate": None, "low": None, "high": None, "answers": 0, "mentioned": 0}
        return rate_summary(k, n)

    off_headline = _off_score_query_texts(session, tenant.id)
    out = []
    for q in session.exec(
        select(Query).where(Query.tenant_id == tenant.id).order_by(col(Query.text))
    ).all():
        by_engine = cells.get(q.text, {})
        out.append({
            "id": q.id, "question": q.text, "topic": q.corpus_tag,
            "active": q.active, "branded": q.branded,
            "in_headline": q.text not in off_headline,
            **rate(sum(k for k, _n in by_engine.values()),
                   sum(n for _k, n in by_engine.values())),
            "engines": [{"engine": s, "label": _surface_label(s), **rate(k, n)}
                        for s, (k, n) in sorted(by_engine.items())],
        })
    return _public({
        "window": {"start": lo_eff.date().isoformat(), "end": hi_eff.date().isoformat()},
        "population": population,
        "questions": out,
    })


def recommendations(session: Session, tenant: Tenant, status: str | None = None) -> dict:
    """The ranked list, as the Recommendations page orders it
    (api.recommendations_service.ranked_open). `status=all` adds the plays
    that are done, dismissed or resolved, after the ranked ones."""
    from api.impact import category_label
    from api.recommendations_service import is_listed, ranked_open

    assert tenant.id is not None
    status = (status or "open").strip().lower()
    if status not in ("open", "all"):
        raise AccessError('status must be "open" or "all"')
    ranked = ranked_open(session, tenant.id)

    def row(rec: Recommendation, rank: int | None) -> dict[str, Any]:
        impact = rec.impact or {}
        return {
            "id": rec.id, "rank": rank, "title": rec.title or rec.action_text[:80],
            "action": rec.action_text, "why": rec.why, "steps": list(rec.steps or []),
            # official | strong | moderate | emerging
            "evidence": rec.evidence, "status": str(rec.status),
            "kind": rec.branch, "area": category_label(rec.category) or rec.category,
            "impact": impact.get("band", ""), "impact_basis": impact.get("basis", ""),
            "effort": rec.effort, "control": rec.control, "speed": rec.speed,
            "question": rec.query_text, "updated_at": rec.updated_at,
        }

    out = [row(rec, i + 1) for i, rec in enumerate(ranked)]
    if status == "all":
        ranked_ids = {rec.id for rec in ranked}
        rest = [
            rec for rec in session.exec(
                select(Recommendation)
                .where(Recommendation.tenant_id == tenant.id,
                       Recommendation.branch != "strategy",
                       Recommendation.category != "setup")
                .order_by(col(Recommendation.updated_at).desc(), col(Recommendation.id))
            ).all() if rec.id not in ranked_ids and is_listed(rec)
        ]
        out += [row(rec, None) for rec in rest]
    return _public({"open": len(ranked), "recommendations": out})


_PROOF_FIELDS = (
    "id", "description", "url", "shipped_at", "window_days", "status", "headline",
    "final", "verdict_on", "capped_by", "has_control", "overlaps", "metric", "source",
    "play", "category", "evidence", "recommendation_id", "questions", "by_engine",
)


def proof(session: Session, tenant: Tenant) -> dict:
    """Each fix as an experiment: before against after, against a control,
    with the verdict the Proof page shows (api.proof_service)."""
    from api.proof_service import intervention_proof

    assert tenant.id is not None
    report = intervention_proof(session, tenant.id)
    return _public({
        "window_days": report.get("window_days"),
        "summary": report.get("summary"),
        "counts": report.get("counts") or {},
        "fixes": [{**{f: item.get(f) for f in _PROOF_FIELDS},
                   "question": item.get("query")}
                  for item in report.get("items") or []],
    })


def runs(session: Session, tenant: Tenant, limit: Any = None) -> dict:
    """Recent runs, newest first, through `client_run` (no cost)."""
    from api.runs_service import client_run

    assert tenant.id is not None
    n = clean_int("limit", limit, default=50, low=1, high=100)
    rows = session.exec(
        select(Run).where(Run.tenant_id == tenant.id)
        .order_by(col(Run.id).desc()).limit(n)
    ).all()
    out = []
    for run in rows:
        data = client_run(run)
        data.pop("tenant_id", None)
        data["error"] = _no_money(data.get("error"))
        out.append(data)
    return _public({"runs": out})


ANSWERS_DEFAULT_LIMIT = 100
ANSWERS_MAX_LIMIT = 500


def answers(session: Session, tenant: Tenant, run_id: Any = None, limit: Any = None,
            cursor: Any = None, start: str | None = None, end: str | None = None) -> dict:
    """Answer rows, newest first: which question was asked of which engine,
    as which persona, and which brands the answer named. Not the answer text
    and not the provider's payload. Paginated: pass `next_cursor` back as
    `cursor` until it is null."""
    from api.dashboards.common import _date_window, _surface_label, _utc

    assert tenant.id is not None
    start, end = clean_range(start, end)
    n = clean_int("limit", limit, default=ANSWERS_DEFAULT_LIMIT, low=1, high=ANSWERS_MAX_LIMIT)
    conds: list[Any] = [Result.tenant_id == tenant.id]
    if run_id not in (None, ""):
        conds.append(Result.run_id == clean_int("run_id", run_id, default=0, low=1,
                                                high=2**31 - 1))
    if cursor not in (None, ""):
        conds.append(col(Result.id) < clean_int("cursor", cursor, default=0, low=1,
                                                high=2**63 - 1))
    lo, hi = _date_window(start, end)
    if lo is not None:
        conds.append(col(Result.created_at) >= _utc(lo))
    if hi is not None:
        conds.append(col(Result.created_at) < _utc(hi))
    rows = list(session.exec(
        select(Result).where(*conds).order_by(col(Result.id).desc()).limit(n + 1)
    ).all())
    more = len(rows) > n
    rows = rows[:n]
    named: dict[int, list[Mention]] = {}
    ids = [r.id for r in rows if r.id is not None]
    if ids:
        for m in session.exec(
            select(Mention).where(Mention.tenant_id == tenant.id,
                                  col(Mention.result_id).in_(ids))
            .order_by(col(Mention.rank), col(Mention.id))
        ).all():
            named.setdefault(m.result_id, []).append(m)
    out = []
    for r in rows:
        mentions = named.get(r.id or -1, [])
        surface = str(getattr(r.surface, "value", r.surface))
        out.append({
            "id": r.id, "run_id": r.run_id, "question": r.query_text,
            # The wording actually sent, when a repeated sample used a paraphrase.
            "asked": r.asked_text or r.query_text,
            "engine": surface, "engine_label": _surface_label(surface),
            "persona": r.persona_name, "persona_segment": r.persona_segment,
            "variant": str(getattr(r.variant, "value", r.variant)),
            "status": str(getattr(r.status, "value", r.status)),
            "created_at": r.created_at,
            "brand_named": any(m.entity_type == "brand" for m in mentions),
            "named": [{"name": m.entity_name, "type": m.entity_type, "rank": m.rank,
                       "sentiment": m.sentiment} for m in mentions],
        })
    return _public({
        "answers": out,
        "next_cursor": str(rows[-1].id) if more and rows else None,
    })


def citations(session: Session, tenant: Tenant, start: str | None = None,
              end: str | None = None) -> dict:
    """Which domains and pages the answers cite, and the domains the engines
    read without citing (api.dashboards.citations.citations_intel)."""
    from api.dashboards.citations import citations_intel

    assert tenant.id is not None
    start, end = clean_range(start, end)
    report = citations_intel(session, tenant.id, start, end)
    return _public({
        "domains": [{"domain": d["domain"], "category": d.get("category", ""),
                     "citations": d["count"], "engines": d.get("surfaces", [])}
                    for d in report["domains"]],
        "pages": [{"url": p["url"], "domain": p["domain"], "category": p.get("category", ""),
                   "citations": p["citations"], "questions": p["queries"],
                   "engines": p.get("surfaces", []),
                   # Whether the brand is named on the page: null = not crawled.
                   "brand_on_page": p.get("on_page")}
                  for p in report["power_pages"]],
        "read_not_cited": [{"domain": d["domain"], "times": d["count"],
                            "questions": d["queries"]}
                           for d in report["consulted_domains"]],
    })
