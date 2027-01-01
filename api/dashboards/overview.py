"""Overview and Personas: trend, share of voice, AI Overview summary, series notes."""

from collections import defaultdict
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import not_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, func, select

from api import plans as plan_rules
from api.dashboards.common import (
    GENERIC_SEGMENTS,
    _brand_name,
    _clean_date,
    _date_in_range,
    _date_window,
    _mean,
    _off_score_query_texts,
    _utc,
)
from api.dashboards.measurement import (
    AIO_FAULT_MIN_SEARCHES,
    _no_overview_cond,
    alerts,
    mention_rates,
)
from api.engine_weights import engine_weights, family_of
from api.models import (
    BrandProfile,
    Mention,
    Query,
    QueryClassification,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    SurfaceCode,
    Tenant,
    VisibilityDaily,
)
from engine.processing.citations import domain_is_owned
from engine.processing.stats import weighted_rate_summary

TREND_DAYS = 90
SOV_DAYS = 30
MAX_MOVERS = 8


def aio_summary(session: Session, tenant_id: int) -> dict:
    """The AIO tile (§10 M6 gate): how often Google's AI Overview answers the
    corpus, and whether the brand's domains are among its sources."""
    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant_id)
    ).first()
    brand_domains = brand.domains if brand else []
    # The AIO signal is written onto every (query, surface) classification row
    # for a query, so count each query once, not once per engine.
    by_query: dict[str, QueryClassification] = {}
    for c in session.exec(
        select(QueryClassification).where(QueryClassification.tenant_id == tenant_id)
    ).all():
        if c.google_aio_signals:  # AIO capture actually ran for this query
            by_query.setdefault(c.query_text, c)
    rows = list(by_query.values())
    measured = len(rows)
    triggered = [c for c in rows if c.google_aio_triggered]
    brand_cited = sum(
        1
        for c in triggered
        if any(
            domain_is_owned(d, brand_domains)
            for d in c.google_aio_signals.get("cited_domains", [])
        )
    )
    # The Overview "type" (dominant / alongside results) is not returned: the
    # classifier behind it is uncalibrated (engine/processing/aio.py), so it
    # is not a finding to show.
    return {
        "queries_measured": measured,
        "queries_with_aio": len(triggered),
        "aio_share_pct": round(100.0 * len(triggered) / measured, 1) if measured else 0.0,
        "brand_cited_in_aio": brand_cited,
        # Many questions searched and not one Overview: more likely the
        # capture is broken than that Google shows none. The tile says so
        # in place of "0%".
        "capture_fault": measured >= AIO_FAULT_MIN_SEARCHES and not triggered,
    }


def _daily_mention_rates(
    session: Session, tenant_id: int, cutoff: str, end: str | None,
    weights: dict[str, int], brand_name: str,
) -> dict[str, dict]:
    """Per run day, the brand's mention rate with its 95% range and each
    rival's mention rate: the trend chart's lines.

    Same population as the headline (ok search answers to competitive
    questions, generic answers where the tenant has them, Google searches
    that showed no AI Overview left out), pooled across engine families by
    audience weight. A day is the day its run finished, as in
    visibility_daily, so the two series share dates."""
    conds: list[Any] = [
        Result.tenant_id == tenant_id, Result.variant == ResultVariant.search,
        Result.status == ResultStatus.ok, not_(_no_overview_cond()),
        # A run can finish the day after its answers were stored.
        col(Result.created_at) >= datetime.fromisoformat(cutoff).replace(tzinfo=UTC)
        - timedelta(days=2),
    ]
    branded = _off_score_query_texts(session, tenant_id)
    if branded:
        conds.append(col(Result.query_text).not_in(branded))
    has_generic = session.exec(
        select(col(Result.id)).where(*conds, Result.persona_segment == "generic").limit(1)
    ).first()
    if has_generic is not None:
        conds.append(col(Result.persona_segment).in_(list(GENERIC_SEGMENTS)))

    totals: dict[tuple[int, str], int] = {}
    for run_id, surface, n in session.execute(
        sa_select(col(Result.run_id), col(Result.surface), func.count(col(Result.id)))
        .where(*conds).group_by(col(Result.run_id), col(Result.surface))
    ).all():
        totals[(run_id, str(getattr(surface, "value", surface)))] = int(n)
    if not totals:
        return {}
    named: dict[tuple[int, str], dict[str, int]] = defaultdict(lambda: defaultdict(int))
    for run_id, surface, etype, name, n in session.execute(
        sa_select(col(Result.run_id), col(Result.surface), col(Mention.entity_type),
                  col(Mention.entity_name),
                  func.count(func.distinct(col(Mention.result_id))))
        .join(Mention, col(Mention.result_id) == col(Result.id))
        .where(*conds)
        .group_by(col(Result.run_id), col(Result.surface), col(Mention.entity_type),
                  col(Mention.entity_name))
    ).all():
        key = (run_id, str(getattr(surface, "value", surface)))
        # One brand, whatever name its mentions were stored under.
        named[key][brand_name if etype == "brand" else name] += int(n)

    run_ids = {run_id for run_id, _s in totals}
    day_of: dict[int, str] = {}
    for run in session.exec(select(Run).where(col(Run.id).in_(run_ids))).all():
        stamp = run.finished_at or run.started_at
        if run.id is not None and stamp is not None:
            day_of[run.id] = stamp.date().isoformat()

    # (day, family) -> answers, and -> entity -> answers naming it
    answers: dict[str, dict[str, int]] = defaultdict(lambda: defaultdict(int))
    hits: dict[str, dict[str, dict[str, int]]] = defaultdict(
        lambda: defaultdict(lambda: defaultdict(int)))
    for (run_id, surface), n in totals.items():
        day = day_of.get(run_id)
        if day is None or day < cutoff or (end and day > end):
            continue
        fam = family_of(surface)
        answers[day][fam] += n
        for entity, k in named.get((run_id, surface), {}).items():
            hits[day][fam][entity] += k

    out: dict[str, dict] = {}
    for day, fams in answers.items():
        def pooled(entity: str, day: str = day, fams: dict[str, int] = fams) -> dict:
            return weighted_rate_summary(
                [(float(weights.get(f, 0)), hits[day][f].get(entity, 0), n)
                 for f, n in fams.items()])

        rivals = {e for f in fams for e in hits[day][f]} - {brand_name}
        out[day] = {"brand": pooled(brand_name),
                    "competitors": {e: pooled(e)["rate"] for e in sorted(rivals)}}
    return out


def _weighted_score(rows: list, weights: dict[str, int], value: Any) -> float:
    """Mean of `value(row)` per engine family, then the audience-weighted mean
    across families (equal weights if every present family weighs 0)."""
    per_family: dict[str, list[float]] = defaultdict(list)
    for row in rows:
        v = value(row)
        if v is not None:
            per_family[family_of(str(row.surface))].append(float(v))
    if not per_family:
        return 0.0
    means = {f: _mean(v) for f, v in per_family.items()}
    total_w = sum(weights.get(f, 0) for f in means)
    if total_w <= 0:
        return round(_mean(list(means.values())), 2)
    return round(sum(weights.get(f, 0) * m for f, m in means.items()) / total_w, 2)


def overview(
    session: Session, tenant_id: int, start: str | None = None, end: str | None = None
) -> dict:
    # With an explicit range, honor it exactly; otherwise default to the
    # trailing TREND_DAYS window.
    start, end = _clean_date(start), _clean_date(end)
    cutoff = (
        start
        if start
        else (datetime.now(UTC) - timedelta(days=TREND_DAYS)).date().isoformat()
    )
    vd_conds: list[Any] = [
        VisibilityDaily.tenant_id == tenant_id, col(VisibilityDaily.date) >= cutoff
    ]
    if end:
        vd_conds.append(col(VisibilityDaily.date) <= end)
    rows = list(session.exec(select(VisibilityDaily).where(*vd_conds)).all())

    by_date: dict[str, list[VisibilityDaily]] = defaultdict(list)
    for row in rows:
        by_date[row.date].append(row)

    # The trend weights engine families by audience, like the headline rate:
    # a day's rows are averaged within each family, then across families.
    weights = engine_weights(session.get(Tenant, tenant_id))
    brand_name = _brand_name(session, tenant_id)
    daily = _daily_mention_rates(session, tenant_id, cutoff, end, weights, brand_name)
    trend = []
    for date in sorted(by_date):
        group = by_date[date]
        competitor_names = {n for row in group for n in row.competitor_scores}
        day = daily.get(date)
        trend.append(
            {
                "date": date,
                # The chart's main line: how often the brand was named that
                # day, with its 95% range. None when the day's answers are no
                # longer on record.
                "mention_rate": day["brand"] if day else None,
                "competitor_mention_rates": day["competitors"] if day else {},
                # The composite visibility score (engine/processing/scoring.py):
                # a secondary value, kept for the per-persona and movers views.
                "brand_score": _weighted_score(group, weights, lambda r: r.brand_score),
                "competitors": {
                    n: _weighted_score(group, weights,
                                       lambda r, n=n: r.competitor_scores.get(n))
                    for n in sorted(competitor_names)
                },
            }
        )

    # Share of voice from mentions over the window (explicit range wins over
    # the trailing SOV_DAYS default).
    if start or end:
        sov_lo, sov_hi = _date_window(start, end)
    else:
        sov_lo, sov_hi = datetime.now(UTC) - timedelta(days=SOV_DAYS), None
    # Share of voice is a competitive metric — exclude branded queries (the
    # brand always appears in them, which would inflate its share).
    branded = _off_score_query_texts(session, tenant_id)
    # Counted in the database: this spans every result in the window.
    sov_conds: list[Any] = [
        Result.tenant_id == tenant_id,
        Result.variant == ResultVariant.search,
        Mention.tenant_id == tenant_id,
    ]
    if branded:
        sov_conds.append(col(Result.query_text).not_in(branded))
    if sov_lo is not None:
        sov_conds.append(col(Result.created_at) >= _utc(sov_lo))
    if sov_hi is not None:
        sov_conds.append(col(Result.created_at) < _utc(sov_hi))
    mention_counts: dict[str, int] = {
        name: int(n)
        for name, n in session.exec(
            select(col(Mention.entity_name), func.count())
            .join(Result, col(Result.id) == col(Mention.result_id))
            .where(*sov_conds)
            .group_by(col(Mention.entity_name))
        ).all()
    }
    total = sum(mention_counts.values())
    share_of_voice = (
        {name: round(100.0 * count / total, 2) for name, count in mention_counts.items()}
        if total
        else {}
    )

    # Movers: last two distinct dates, brand-per-segment and competitors.
    movers: list[dict] = []
    dates = sorted(by_date)
    # Scores computed by different scorer versions are different formulas
    # (v3.1.0 changed the rank term), so a "move" between them is an artefact:
    # no movers until both days carry the same version (reprocessing history
    # brings the older days up to date).
    same_scorer = len(dates) >= 2 and (
        {r.scorer_version for r in by_date[dates[-2]]}
        == {r.scorer_version for r in by_date[dates[-1]]})
    if len(dates) >= 2 and same_scorer:
        prev_date, last_date = dates[-2], dates[-1]

        def segment_scores(date: str) -> dict[str, float]:
            per_segment: dict[str, list[float]] = defaultdict(list)
            for row in by_date[date]:
                per_segment[row.persona_segment or "all"].append(row.brand_score)
            return {s: _mean(v) for s, v in per_segment.items()}

        def competitor_scores(date: str) -> dict[str, float]:
            per_name: dict[str, list[float]] = defaultdict(list)
            for row in by_date[date]:
                for name, score in row.competitor_scores.items():
                    per_name[name].append(score)
            return {n: _mean(v) for n, v in per_name.items()}

        prev_seg, last_seg = segment_scores(prev_date), segment_scores(last_date)
        # Only entities measured on BOTH days: one that's missing on a day
        # isn't a 0 score, and treating it as one fakes a huge swing.
        for segment in sorted(set(prev_seg) & set(last_seg)):
            before, after = prev_seg[segment], last_seg[segment]
            movers.append(
                {
                    "label": f"Brand · {segment}",
                    "kind": "brand_segment",
                    "before": before,
                    "after": after,
                    "delta": round(after - before, 2),
                }
            )
        prev_comp, last_comp = competitor_scores(prev_date), competitor_scores(last_date)
        for name in sorted(set(prev_comp) & set(last_comp)):
            before, after = prev_comp[name], last_comp[name]
            movers.append(
                {
                    "label": name,
                    "kind": "competitor",
                    "before": before,
                    "after": after,
                    "delta": round(after - before, 2),
                }
            )
        movers.sort(key=lambda m: abs(m["delta"]), reverse=True)
        movers = movers[:MAX_MOVERS]

    return {
        "brand_name": brand_name,
        "trend": trend,
        "share_of_voice": share_of_voice,
        "movers": movers,
        "latest": (
            {"date": dates[-1], "brand_score": trend[-1]["brand_score"],
             "mention_rate": trend[-1]["mention_rate"]} if trend else None
        ),
        "aio": aio_summary(session, tenant_id),
        "series_notes": _series_notes(session, tenant_id, [t["date"] for t in trend]),
        "mention_rate": mention_rates(session, tenant_id, start, end)["overall"],
        "alerts": alerts(session, tenant_id),
    }


# Provider-side changes that make an engine's numbers before and after a date
# different systems. A trend spanning one gets a visible note, never a silent
# "movement"; an alert or a proof window spanning one says so (gap 2).
# (date, surface, note)
SERIES_BREAKS: list[tuple[str, SurfaceCode, str]] = [
    (
        "2026-09-27",
        SurfaceCode.perplexity_api,
        "Perplexity retired its Sonar API; Perplexity (API) "
        "numbers before and after come from different systems.",
    ),
    (
        "2026-10-01",
        SurfaceCode.gemini_api,
        "Gemini (API) moved from Gemini 2.5 to Gemini 3.x models; "
        "a model change shifts answers, so compare like with like.",
    ),
    (
        "2026-10-08",
        SurfaceCode.chatgpt_web,
        "ChatGPT moved free users to GPT-6 on Oct 8, 2026 (paid tiers Oct 7); "
        "answers before and after come from different models.",
    ),
    (
        "2026-10-15",
        SurfaceCode.google_aio,
        "Google changed how AI Overviews and AI Mode show links on Oct 15, 2026: "
        "more inline links and an official-site section.",
    ),
    (
        "2026-10-15",
        SurfaceCode.google_ai_mode,
        "Google changed how AI Overviews and AI Mode show links on Oct 15, 2026: "
        "more inline links and an official-site section.",
    ),
    (
        "2026-10-29",
        SurfaceCode.chatgpt_web,
        "ChatGPT's Oct 29, 2026 update made free-tier answers more concise.",
    ),
]

# Appended here, out of date order: every reader filters by date.
SERIES_BREAKS += [
    (
        plan_rules.UNFORCED_HEADLINE_FROM.date().isoformat(),
        surface,
        "Measured as asked from this date: the answer a user gets, without a "
        "search being forced. Earlier points forced a search on every question, "
        "so numbers before and after are not the same measurement.",
    )
    for surface in (SurfaceCode.openai_api, SurfaceCode.perplexity_api)
]

# Breaks that only apply where the tenant searches from (its aio_geo gl):
# (date, surface, note, countries).
_GEO_SERIES_BREAKS: list[tuple[str, SurfaceCode, str, frozenset[str]]] = [
    (
        "2026-10-28",
        SurfaceCode.google_ai_mode,
        "Ads began showing in Google AI Mode in Canada on Oct 28, 2026.",
        frozenset({"ca"}),
    ),
]


def series_breaks(session: Session, tenant_id: int) -> list[tuple[str, SurfaceCode, str]]:
    """SERIES_BREAKS plus the geo-specific ones for this tenant's search
    country (the model's default is Canada, as the readiness check assumes)."""
    tenant = session.get(Tenant, tenant_id)
    gl = str((tenant.aio_geo or {}).get("gl", "ca") if tenant else "ca").lower()
    return SERIES_BREAKS + [(d, s, n) for d, s, n, countries in _GEO_SERIES_BREAKS
                            if gl in countries]


def engine_breaks(session: Session, tenant_id: int, lo: str, hi: str) -> list[dict]:
    """Engine changes that split a series between ISO dates lo (exclusive)
    and hi (inclusive): the announced breaks for surfaces this tenant has
    measured, plus observed model switches (the provider started serving a
    different model, whether or not anyone announced it). Each item is
    {date, surface, label, note}, oldest first. Shared by the trend notes,
    the alert bar and the proof of fixes, so they never disagree."""
    from api.answer_shape_service import model_timeline
    from api.dashboards.common import _surface_label

    measured = {
        str(s) for s in session.exec(
            select(col(Result.surface)).where(Result.tenant_id == tenant_id).distinct()
        ).all()
    }
    notes = [
        {"date": day, "surface": str(surface), "label": _surface_label(str(surface)),
         "note": note}
        for day, surface, note in series_breaks(session, tenant_id)
        if lo < day <= hi and str(surface) in measured
    ]
    # A change to the audience weights re-weights the pooled line (and only
    # that line): noted on the trend and the alert bar, never a proof trim.
    tenant = session.get(Tenant, tenant_id)
    changed = tenant.engine_weights_changed_on if tenant else None
    if changed and lo < changed <= hi:
        notes.append({"date": changed, "surface": "overall", "label": "Overall",
                      "note": "The audience weights behind the pooled rate changed on "
                              f"{changed}; the overall line before and after is weighted "
                              "differently. Per-engine rates are unaffected."})
    # Questions paused or added change what the rates cover from that day:
    # a note on the pooled line (per-question views are unaffected).
    changes: dict[str, dict[str, int]] = defaultdict(lambda: {"paused": 0, "added": 0})
    rows = session.exec(select(Query).where(Query.tenant_id == tenant_id)).all()
    first_day = min((q.created_at.date().isoformat() for q in rows if q.created_at),
                    default=None)
    for q in rows:
        if q.paused_at and not q.active:
            day = q.paused_at.date().isoformat()
            if lo < day <= hi:
                changes[day]["paused"] += 1
        if q.created_at:
            day = q.created_at.date().isoformat()
            # The set's first day is onboarding, not a change.
            if lo < day <= hi and day != first_day:
                changes[day]["added"] += 1
    for day, c in changes.items():
        parts = []
        if c["paused"]:
            parts.append(f"{c['paused']} question{'s' if c['paused'] != 1 else ''} paused")
        if c["added"]:
            parts.append(f"{c['added']} question{'s' if c['added'] != 1 else ''} added")
        notes.append({"date": day, "surface": "overall", "label": "Overall",
                      "note": f"{' and '.join(parts)} on {day}; from that day the rates "
                              "cover a different set of questions."})
    seen = {(n["date"], n["surface"]) for n in notes}
    # The timeline's default window is 60 days; a proof window can start earlier.
    days = max(60, (datetime.now(UTC).date() - datetime.fromisoformat(lo).date()).days + 1)
    for ch in model_timeline(session, tenant_id, days=days):
        if lo < ch["since"] <= hi and (ch["since"], ch["surface"]) not in seen:
            notes.append({"date": ch["since"], "surface": ch["surface"], "label": ch["label"],
                          "note": f"{ch['label']} started answering with {ch['model']}; "
                                  "compare before and after with care."})
    return sorted(notes, key=lambda n: n["date"])


def _series_notes(session: Session, tenant_id: int, dates: list[str]) -> list[dict]:
    if not dates:
        return []
    return engine_breaks(session, tenant_id, min(dates), max(dates))


def personas(
    session: Session, tenant_id: int, start: str | None = None, end: str | None = None
) -> dict:
    start, end = _clean_date(start), _clean_date(end)
    cutoff = (
        start
        if start
        else (datetime.now(UTC) - timedelta(days=TREND_DAYS)).date().isoformat()
    )
    rows = [
        r
        for r in session.exec(
            select(VisibilityDaily).where(VisibilityDaily.tenant_id == tenant_id)
        ).all()
        if _date_in_range(r.date, cutoff, end)
    ]
    if not rows:
        return {"date": None, "segments": [], "trend": []}

    latest_date = max(r.date for r in rows)
    latest = [r for r in rows if r.date == latest_date]
    per_segment: dict[str, list[VisibilityDaily]] = defaultdict(list)
    for row in latest:
        per_segment[row.persona_segment or "all"].append(row)

    segments = []
    for segment in sorted(per_segment):
        group = per_segment[segment]
        competitor_values: dict[str, list[float]] = defaultdict(list)
        for row in group:
            for name, score in row.competitor_scores.items():
                competitor_values[name].append(score)
        segments.append(
            {
                "segment": segment,
                "brand_score": _mean([r.brand_score for r in group]),
                "mention_rate": _mean(
                    [float(r.extras.get("mention_rate", 0.0)) for r in group]
                ),
                "citation_rate": _mean(
                    [float(r.extras.get("citation_rate", 0.0)) for r in group]
                ),
                "result_count": sum(int(r.extras.get("result_count", 0)) for r in group),
                "competitor_scores": {n: _mean(v) for n, v in competitor_values.items()},
            }
        )

    trend_map: dict[tuple[str, str], list[float]] = defaultdict(list)
    for row in rows:
        trend_map[(row.date, row.persona_segment or "all")].append(row.brand_score)
    trend = [
        {"date": date, "segment": segment, "brand_score": _mean(values)}
        for (date, segment), values in sorted(trend_map.items())
    ]

    return {"date": latest_date, "segments": segments, "trend": trend}
