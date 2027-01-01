"""What the answer reader adds to the measured rate, and how far it agrees
with the deterministic detector.

The headline (api/dashboards/measurement.py `mention_rates`) says how often
the brand is named. The reader (engine/processing/reader.py) says how it is
named: recommended, only listed, or warned against, and where it comes in the
list once untracked brands are counted. Both functions here read the same
window and population as the headline, restricted to the answers that have a
reading, and change no existing number.

The reading is a model's judgement. It has not been scored against labelled
answers (scripts/reader_eval.py does that once a labelled set exists), which
is why `agreement` exists and why the client payload says plainly that a
model made the reading."""

from datetime import UTC, datetime, timedelta
from statistics import median
from typing import Any

from sqlalchemy import not_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, select

from api.dashboards.common import (
    _brand_name,
    _date_window,
    _generic_only,
    _off_score_query_texts,
    _utc,
)
from api.dashboards.measurement import MENTION_WINDOW_DAYS, _no_overview_cond
from api.models import (
    AnswerReading,
    Competitor,
    Mention,
    Result,
    ResultStatus,
    ResultVariant,
    Tenant,
)
from engine.processing.reader import NEGATIVE_STANCES, READER_VERSION
from engine.processing.stats import rate_summary

# Below this many read answers the shares are too wide to act on, so the
# payload carries no shares at all.
MIN_READ_ANSWERS = 30
# How many disagreeing answers the operator view lists, newest first.
DISAGREEMENTS_SHOWN = 20


def _population(
    session: Session, tenant_id: int, start: str | None, end: str | None
) -> tuple[list[Any], str, datetime, datetime]:
    """The headline's population as SQL conditions: ok search-variant answers
    in the window, generic answers only, branded, agent and paused questions
    left out, Google searches that showed no Overview left out. Built from
    the same helpers as `mention_rates`, in the same order."""
    lo, hi = _date_window(start, end)
    hi_eff = _utc(hi) if hi is not None else datetime.now(UTC)
    lo_eff = _utc(lo) if lo is not None else hi_eff - timedelta(days=MENTION_WINDOW_DAYS)
    off_score = _off_score_query_texts(session, tenant_id)
    base: list[Any] = [
        Result.tenant_id == tenant_id,
        Result.status == ResultStatus.ok,
        col(Result.created_at) >= lo_eff,
        col(Result.created_at) < hi_eff,
    ]
    if off_score:
        base.append(col(Result.query_text).not_in(off_score))
    seg_conds, segment = _generic_only(
        session, [*base, Result.variant == ResultVariant.search])
    base.extend(seg_conds)
    base.append(not_(_no_overview_cond()))
    base.append(Result.variant == ResultVariant.search)
    return base, segment, lo_eff, hi_eff


def _answers(session: Session, tenant_id: int, conds: list[Any]) -> list[tuple]:
    """(result id, question, engine, created_at, reading id or None,
    reading brands, top pick, run id) for every answer of the population. The join carries the
    tenant on both sides, so a reading can only ever be matched to its own
    tenant's answer."""
    return list(session.execute(
        sa_select(col(Result.id), col(Result.query_text), col(Result.surface),
                  col(Result.created_at), col(AnswerReading.id),
                  col(AnswerReading.brands), col(AnswerReading.top_pick),
                  col(Result.run_id))
        .outerjoin(AnswerReading, (col(AnswerReading.result_id) == col(Result.id))
                   & (col(AnswerReading.tenant_id) == tenant_id))
        .where(*conds)
        .order_by(col(Result.created_at).desc(), col(Result.id).desc())
    ).all())


def _entity_tally(readings: list[tuple[list[dict], str]], match) -> dict:
    """How one entity is presented across the read answers. Each answer falls
    in exactly one of: recommended (its stance is recommended, or it is the
    answer's top pick), warned (warned against or compared unfavourably),
    named (listed or mentioned in passing), or not named."""
    recommended = warned = named = 0
    positions: list[int] = []
    for brands, top_pick in readings:
        entries = [b for b in brands if isinstance(b, dict) and match(b)]
        if not entries:
            continue
        stances = {str(b.get("stance") or "") for b in entries}
        is_top = bool(top_pick) and any(
            str(b.get("name") or "").lower() == top_pick.lower() for b in entries)
        if "recommended" in stances or is_top:
            recommended += 1
        elif stances & NEGATIVE_STANCES:
            warned += 1
        else:
            named += 1
        ranked = [b["position"] for b in entries if isinstance(b.get("position"), int)]
        if ranked:
            positions.append(min(ranked))
    n = len(readings)
    return {
        "recommended": rate_summary(recommended, n),
        "named_not_recommended": rate_summary(named, n),
        "warned": rate_summary(warned, n),
        "named_at_all": rate_summary(recommended + named + warned, n),
        # The order the answer presents its options in, counting brands that
        # are not tracked. None when no read answer placed it in a list.
        "median_position": float(median(positions)) if positions else None,
        "positioned_answers": len(positions),
    }


def _is_brand(entry: dict) -> bool:
    return entry.get("kind") == "brand"


def reader_summary(
    session: Session, tenant_id: int, start: str | None = None, end: str | None = None
) -> dict:
    """The client view: how the brand and each tracked competitor are
    presented in the answers that have a reading. `observed` is False, with
    no shares, when fewer than MIN_READ_ANSWERS answers have one. No cost or
    model field: this is a tenant-facing payload."""
    conds, segment, lo, hi = _population(session, tenant_id, start, end)
    rows = _answers(session, tenant_id, conds)
    readings = [(list(brands or []), top or "")
                for _id, _q, _s, _c, reading_id, brands, top, _run in rows
                if reading_id is not None]
    tenant = session.get(Tenant, tenant_id)
    out: dict = {
        "observed": len(readings) >= MIN_READ_ANSWERS,
        "brand_name": _brand_name(session, tenant_id),
        "segment": segment,
        "window": {"start": lo.date().isoformat(), "end": hi.date().isoformat()},
        "min_answers": MIN_READ_ANSWERS,
        # Whether answers are being read at all: lets the screen tell "not
        # switched on" from "switched on, not enough answers read yet".
        "reader_on": bool(tenant and tenant.entity_extraction_enabled
                          and tenant.ai_processing_approved),
        "coverage": {
            "answers": len(rows),
            "read": len(readings),
            "rate": round(100.0 * len(readings) / len(rows), 1) if rows else 0.0,
        },
        "method": (
            "A model reads each answer and says how every product in it is presented. "
            "This is an addition to the measured mention rate, which is counted by exact "
            "name matching and is unchanged. The reading has not been checked against "
            "hand-labelled answers yet."
        ),
    }
    if not out["observed"]:
        return out
    out["brand"] = _entity_tally(readings, _is_brand)
    competitors = session.exec(
        select(Competitor).where(Competitor.tenant_id == tenant_id).order_by(col(Competitor.name))
    ).all()
    out["competitors"] = [
        {"name": c.name, **_entity_tally(
            readings,
            lambda b, name=c.name: b.get("kind") == "competitor" and b.get("tracked") == name)}
        for c in competitors
    ]
    return out


def agreement(
    session: Session, tenant_id: int, start: str | None = None, end: str | None = None
) -> dict:
    """The operator view: over the read answers of the same population, how
    often the reader and the deterministic detector agree on whether the
    brand is named, and the most recent answers where they do not. A
    disagreement says one of the two is wrong, not which; the ids are there
    to be read."""
    conds, segment, lo, hi = _population(session, tenant_id, start, end)
    rows = [r for r in _answers(session, tenant_id, conds) if r[4] is not None]
    ids = [r[0] for r in rows]
    detected: set[int] = set()
    for i in range(0, len(ids), 500):
        detected.update(session.exec(
            select(col(Mention.result_id)).where(
                Mention.tenant_id == tenant_id, Mention.entity_type == "brand",
                col(Mention.result_id).in_(ids[i:i + 500]))
        ).all())
    both = neither = reader_only = detector_only = 0
    disagreements: list[dict] = []
    for result_id, query_text, surface, created_at, _rid, brands, _top, run_id in rows:
        by_reader = any(isinstance(b, dict) and _is_brand(b) for b in (brands or []))
        by_detector = result_id in detected
        if by_reader and by_detector:
            both += 1
        elif not by_reader and not by_detector:
            neither += 1
        else:
            if by_reader:
                reader_only += 1
            else:
                detector_only += 1
            if len(disagreements) < DISAGREEMENTS_SHOWN:
                disagreements.append({
                    "result_id": result_id,
                    "run_id": run_id,
                    "query_text": query_text,
                    "surface": str(getattr(surface, "value", surface)),
                    "created_at": _utc(created_at).isoformat(),
                    "reader_named": by_reader,
                    "detector_named": by_detector,
                })
    n = len(rows)
    agree = rate_summary(both + neither, n)
    return {
        "reader_version": READER_VERSION,
        "segment": segment,
        "window": {"start": lo.date().isoformat(), "end": hi.date().isoformat()},
        "answers_read": n,
        "agree": both + neither,
        "agreement_rate": agree["rate"] if n else None,
        "low": agree["low"] if n else None,
        "high": agree["high"] if n else None,
        "both_named": both,
        "neither_named": neither,
        "reader_only": reader_only,
        "detector_only": detector_only,
        "disagreements": disagreements,
        "validated": False,
        "note": (
            "Agreement with the name-matching detector is not accuracy: the reader has "
            "not been scored against hand-labelled answers. Run scripts/reader_eval.py "
            "on a labelled file to measure it."
        ),
    }
