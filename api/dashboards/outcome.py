"""Outcome: GA4 AI referrals. What each fix did is measured in one place,
api.proof_service, and nowhere else."""

from collections import defaultdict

from sqlmodel import Session, select

from api.dashboards.common import (
    _brand_name,
    _clean_date,
    _date_in_range,
    _mean,
)
from api.models import (
    AiReferralDaily,
    Tenant,
    VisibilityDaily,
)
from engine.analytics.ga4 import tracking_gaps


def outcome(
    session: Session, tenant_id: int, start: str | None = None, end: str | None = None
) -> dict:
    """The Outcome view (panel #6): AI-referred sessions + conversions from GA4,
    overlaid on the brand-visibility trend. Answers 'did visibility move the
    business'. Empty until a GA4 property is connected and the nightly pull
    runs."""
    start, end = _clean_date(start), _clean_date(end)
    tenant = session.get(Tenant, tenant_id)
    all_referrals = list(
        session.exec(select(AiReferralDaily).where(AiReferralDaily.tenant_id == tenant_id)).all()
    )
    referrals = [r for r in all_referrals if _date_in_range(r.date, start, end)]

    def _zero() -> dict[str, int]:
        return {"sessions": 0, "conversions": 0}

    by_date: dict[str, dict[str, int]] = defaultdict(_zero)
    engine_totals: dict[str, dict[str, int]] = defaultdict(_zero)
    for r in referrals:
        by_date[r.date]["sessions"] += r.sessions
        by_date[r.date]["conversions"] += r.conversions
        engine_totals[r.engine]["sessions"] += r.sessions
        engine_totals[r.engine]["conversions"] += r.conversions

    # Brand-visibility score per date (mean over the day's rollup rows).
    vis_by_date: dict[str, list[float]] = defaultdict(list)
    for v in session.exec(
        select(VisibilityDaily).where(VisibilityDaily.tenant_id == tenant_id)
    ).all():
        if _date_in_range(v.date, start, end):
            vis_by_date[v.date].append(v.brand_score)

    dates = sorted(set(by_date) | set(vis_by_date))
    gaps = tracking_gaps(dates[0], dates[-1]) if referrals and dates else []
    series = [
        {
            "date": d,
            "sessions": by_date[d]["sessions"] if d in by_date else 0,
            "conversions": by_date[d]["conversions"] if d in by_date else 0,
            "brand_score": _mean(vis_by_date[d]) if d in vis_by_date else None,
            "tracking_gap": any(g["start"] <= d <= g["end"] for g in gaps),
        }
        for d in dates
    ]
    totals = {
        "sessions": sum(e["sessions"] for e in engine_totals.values()),
        "conversions": sum(e["conversions"] for e in engine_totals.values()),
    }
    return {
        "brand_name": _brand_name(session, tenant_id),
        "connected": bool(tenant and tenant.ga4_property_id),
        # Reflect the SELECTED window, not all-time: series/totals are windowed,
        # so an all-time flag would suppress the empty state for a range that
        # happens to contain no referrals, leaving a blank chart (§audit low).
        "has_data": bool(referrals),
        "series": series,
        "engine_totals": [
            {"engine": e, **vals}
            for e, vals in sorted(engine_totals.items(), key=lambda kv: -kv[1]["sessions"])
        ],
        "totals": totals,
        "tracking_gaps": gaps,
    }
