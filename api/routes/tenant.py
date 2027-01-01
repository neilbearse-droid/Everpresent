"""Org-scoped config reads. The tenant always comes from the session's org
context (api.tenancy), never from a request parameter."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel
from pydantic import Field as PydanticField
from sqlmodel import Session, col, func, select

from api import dashboards_service
from api.db import get_session
from api.models import (
    BrandFact,
    BrandProfile,
    Competitor,
    ContentDraft,
    ContentDraftStatus,
    Intervention,
    Persona,
    Query,
    Recommendation,
    RecommendationStatus,
    Result,
    Run,
    Tenant,
    TenantSurface,
    utcnow,
)
from api.runs_service import run_detail_payload
from api.storage import read_raw_envelope
from api.tenancy import TenantContext, get_current_tenant

router = APIRouter(prefix="/tenant")

Ctx = Annotated[TenantContext, Depends(get_current_tenant)]
Db = Annotated[Session, Depends(get_session)]


@router.get("")
def tenant_summary(ctx: Ctx, session: Db) -> dict:
    def count(model) -> int:
        return session.exec(
            select(func.count()).select_from(model).where(model.tenant_id == ctx.tenant_id)
        ).one()

    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == ctx.tenant_id)
    ).first()
    return {
        "name": ctx.tenant.name,
        "slug": ctx.tenant.slug,
        "status": ctx.tenant.status,
        "role": ctx.role,
        "brand_name": brand.brand_name if brand else None,
        "ai_processing_approved": ctx.tenant.ai_processing_approved,
        "counts": {
            "competitors": count(Competitor),
            "personas": count(Persona),
            "queries": count(Query),
        },
    }


@router.get("/brand-profile")
def brand_profile(ctx: Ctx, session: Db) -> BrandProfile | None:
    return session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == ctx.tenant_id)
    ).first()


@router.get("/competitors")
def competitors(ctx: Ctx, session: Db) -> list[Competitor]:
    return list(
        session.exec(select(Competitor).where(Competitor.tenant_id == ctx.tenant_id)).all()
    )


@router.get("/personas")
def personas(ctx: Ctx, session: Db) -> list[Persona]:
    return list(session.exec(select(Persona).where(Persona.tenant_id == ctx.tenant_id)).all())


@router.get("/queries")
def queries(ctx: Ctx, session: Db) -> list[Query]:
    return list(session.exec(select(Query).where(Query.tenant_id == ctx.tenant_id)).all())


class QueryPatch(BaseModel):
    active: bool | None = None
    persona_segments: list[str] | None = None


@router.get("/query-controls")
def query_controls(ctx: Ctx, session: Db) -> dict:
    """What the client may change on its questions: the personas it can
    choose, which are inside the plan, and the plan that unlocks the rest."""
    from api.query_controls import persona_access

    tenant = session.get(Tenant, ctx.tenant_id)
    assert tenant is not None
    return persona_access(session, tenant)


@router.patch("/queries/{query_id}")
def patch_query(query_id: int, payload: QueryPatch, ctx: Ctx, session: Db) -> Query:
    """Pause or resume a question, or choose its personas. Takes effect on
    the next run; a pause leaves the competitive numbers at once (the
    question's history stays on the Queries page under Paused)."""
    from api.audit import write_audit
    from api.query_controls import QueryControlError, set_query_active, set_query_personas

    tenant = session.get(Tenant, ctx.tenant_id)
    query = session.get(Query, query_id)
    if tenant is None or query is None or query.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such question")
    actor = getattr(getattr(ctx, "user", None), "email", None) or "client"
    changed: list[str] = []
    try:
        if payload.active is not None and payload.active != query.active:
            set_query_active(session, tenant, query, payload.active, by="client")
            changed.append("paused" if not payload.active else "resumed")
        if payload.persona_segments is not None:
            set_query_personas(session, tenant, query, payload.persona_segments)
            changed.append("personas=" + ",".join(payload.persona_segments))
    except QueryControlError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    if changed:
        write_audit(session, tenant_id=tenant.id, actor=actor,
                    action=f"query.client q{query_id} {' '.join(changed)}")
        session.commit()
        session.refresh(query)
    return query


@router.get("/surfaces")
def surfaces(ctx: Ctx, session: Db) -> list[TenantSurface]:
    return list(
        session.exec(select(TenantSurface).where(TenantSurface.tenant_id == ctx.tenant_id)).all()
    )


@router.post("/agent-logs")
async def upload_agent_logs(request: Request, ctx: Ctx, session: Db) -> dict:
    """Upload an access log (raw or .gz): Apache/Nginx, Cloudflare Logpush,
    Vercel, CloudFront or JSON lines. Only AI-bot hits are kept."""
    from api.agent_analytics import UploadError, ingest_stream

    try:
        summary = await ingest_stream(session, ctx.tenant_id, request.stream())
    except UploadError as exc:
        session.rollback()
        raise HTTPException(status_code=exc.status, detail=str(exc)) from exc
    session.commit()
    return summary


@router.get("/agent-analytics")
def agent_analytics(ctx: Ctx, session: Db, days: int = 30) -> dict:
    from api.agent_analytics import agent_analytics as _report

    return _report(session, ctx.tenant_id, days=max(1, min(days, 365)))


@router.get("/briefing")
def briefing_route(ctx: Ctx, session: Db) -> dict:
    """Are we winning, why, and what to do this week."""
    from api.briefing_service import briefing

    return briefing(session, ctx.tenant_id)


@router.get("/agent-picks")
def agent_picks_route(ctx: Ctx, session: Db) -> dict:
    """Task and coding prompts: whose product the AI reaches for first."""
    from api.agent_picks_service import agent_picks

    return agent_picks(session, ctx.tenant_id)


@router.get("/answer-shape")
def answer_shape_route(ctx: Ctx, session: Db, days: int = 60) -> dict:
    """How answers are built per engine and served model, model changes,
    memory vs search, and the themes/objections around the brand."""
    from api.answer_shape_service import answer_shape

    return answer_shape(session, ctx.tenant_id, days=max(7, min(days, 180)))


@router.get("/sample-plan")
def sample_plan_route(ctx: Ctx, session: Db) -> dict:
    """What size of change the current setup can detect, per engine, and when."""
    from api.sample_plan_service import sample_plan

    return sample_plan(session, ctx.tenant_id)


@router.get("/site-searches")
def site_searches_route(ctx: Ctx, session: Db, days: int = 30) -> dict:
    """Which websites the engines searched inside while answering."""
    from api.site_search_service import site_searches

    return site_searches(session, ctx.tenant_id, days=max(7, min(days, 180)))


@router.get("/own-pages")
def own_pages_route(ctx: Ctx, session: Db, days: int = 30) -> dict:
    """The brand's own pages AI answers use, and whether each is fit for it."""
    from api.own_pages_service import own_pages

    return own_pages(session, ctx.tenant_id, days=max(7, min(days, 180)))


@router.get("/first-party")
def first_party_route(ctx: Ctx, session: Db) -> dict:
    from api.first_party_service import SOURCES, first_party_summary

    return {**first_party_summary(session, ctx.tenant_id), "available": SOURCES}


@router.post("/first-party")
async def import_first_party(request: Request, ctx: Ctx, session: Db, source: str) -> dict:
    """Import a CSV/TSV export from Search Console, Bing Webmaster Tools,
    Merchant Center, Cloudflare or GA4. Columns are mapped by name."""
    from starlette.concurrency import run_in_threadpool

    from api.first_party_service import MAX_BYTES, ImportError_, import_export

    body = bytearray()
    async for chunk in request.stream():
        body.extend(chunk)
        if len(body) > MAX_BYTES:
            raise HTTPException(status_code=413, detail="export too large (max 20 MB)")
    try:
        summary = await run_in_threadpool(import_export, session, ctx.tenant_id, source,
                                          bytes(body))
    except ImportError_ as exc:
        session.rollback()
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    session.commit()
    return summary


@router.delete("/first-party")
def clear_first_party(ctx: Ctx, session: Db, source: str) -> dict:
    from sqlmodel import delete

    from api.models import FirstPartyDaily

    res = session.exec(delete(FirstPartyDaily).where(  # pyright: ignore[reportCallIssue,reportArgumentType]
        FirstPartyDaily.tenant_id == ctx.tenant_id,  # pyright: ignore[reportArgumentType]
        FirstPartyDaily.source == source,  # pyright: ignore[reportArgumentType]
    ))
    session.commit()
    return {"deleted": res.rowcount}  # pyright: ignore[reportAttributeAccessIssue]


@router.get("/overview")
def overview(ctx: Ctx, session: Db, start: str | None = None, end: str | None = None) -> dict:
    return dashboards_service.overview(session, ctx.tenant_id, start, end)


@router.get("/engine-modes")
def engine_modes(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.engine_modes(session, ctx.tenant_id, start, end)


@router.get("/personas-intel")
def personas_intel(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.personas(session, ctx.tenant_id, start, end)


@router.get("/queries-intel")
def queries_intel(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.queries_intel(session, ctx.tenant_id, start, end)


@router.get("/engine-scorecard")
def engine_scorecard(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.engine_scorecard(session, ctx.tenant_id, start, end)


@router.get("/action-plan")
def action_plan(ctx: Ctx, session: Db) -> dict:
    return dashboards_service.action_plan(session, ctx.tenant_id)


@router.get("/kpi-scorecard")
def kpi_scorecard(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.kpi_scorecard(session, ctx.tenant_id, start, end)


@router.get("/fanout")
def fanout(ctx: Ctx, session: Db) -> dict:
    return dashboards_service.fanout_report(session, ctx.tenant_id)


@router.get("/fanout-replay")
def fanout_replay(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    """Per question and engine: the sub-searches, what each found, and the answer."""
    from api.dashboards.fanout import fanout_replay as replay

    return replay(session, ctx.tenant_id, start, end)


@router.get("/fanout-scorecard")
def fanout_scorecard(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.fanout_scorecard(session, ctx.tenant_id, start, end)


@router.get("/accuracy")
def accuracy(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.accuracy_report(session, ctx.tenant_id, start, end)


@router.get("/routing")
def routing(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.routing_report(session, ctx.tenant_id, start, end)


@router.get("/whitespace")
def whitespace(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.whitespace_report(session, ctx.tenant_id, start, end)


@router.get("/brand")
def brand(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.brand_report(session, ctx.tenant_id, start, end)


@router.get("/content/drafts")
def content_drafts(ctx: Ctx, session: Db) -> list[ContentDraft]:
    from api.content_service import list_drafts

    return list_drafts(session, ctx.tenant_id)


@router.get("/content/drafts/index")
def content_drafts_index(ctx: Ctx, session: Db, bodies: bool = False) -> list[dict]:
    """The saved drafts with what each is for, newest first. `fact_id` and
    `shard_ids` let a "generate" button find the draft it already produced,
    so the client opens it instead of paying for another. Bodies are left
    out unless asked for (the Drafts screen asks; the buttons don't)."""
    from api.content_service import list_drafts
    from api.models import FanoutShard

    drafts = list_drafts(session, ctx.tenant_id)
    facts = {
        f.id: f for f in session.exec(
            select(BrandFact).where(BrandFact.tenant_id == ctx.tenant_id)).all()
    }
    norms = {d.source_ref.removeprefix("shard:") for d in drafts if d.source_kind == "fanout"}
    shards: dict[str, list[FanoutShard]] = {}
    if norms:
        for sh in session.exec(
            select(FanoutShard).where(FanoutShard.tenant_id == ctx.tenant_id,
                                      col(FanoutShard.shard_norm).in_(norms))
        ).all():
            shards.setdefault(sh.shard_norm, []).append(sh)
    out: list[dict] = []
    for d in drafts:
        fact_id: int | None = None
        shard_ids: list[int] = []
        purpose = "A draft for your site."
        if d.source_kind == "accuracy":
            ref = d.source_ref.removeprefix("fact:")
            fact_id = int(ref) if ref.isdigit() else None
            fact = facts.get(fact_id)
            purpose = (f"Corrects what AI answers get wrong about: {fact.label}." if fact
                       else "Corrects a fact AI answers got wrong (the fact has since "
                            "been removed).")
        elif d.source_kind == "fanout":
            norm = d.source_ref.removeprefix("shard:")
            rows = shards.get(norm, [])
            shard_ids = sorted(sh.id for sh in rows if sh.id is not None)
            text = rows[-1].shard_text if rows else norm
            purpose = f"A brief for a search the engines run where you don't appear: “{text}”."
        item = {
            "id": d.id, "source_kind": d.source_kind, "source_ref": d.source_ref,
            "title": d.title, "status": str(d.status), "model": d.model,
            "created_at": d.created_at, "updated_at": d.updated_at,
            "purpose": purpose, "fact_id": fact_id, "shard_ids": shard_ids,
        }
        if bodies:
            item["body"] = d.body
        out.append(item)
    return out


@router.post("/content/accuracy/{fact_id}/draft")
def generate_accuracy_draft(fact_id: int, ctx: Ctx, session: Db) -> ContentDraft:
    """Close the loop: generate the corrective content for an accuracy gap.
    Governed — returns 409 with a clear reason when the tenant/config can't."""
    from api.content_service import ContentGenUnavailable
    from api.content_service import generate_accuracy_draft as _gen

    if ctx.tenant is None or not ctx.tenant.ai_processing_approved:
        raise HTTPException(status_code=403, detail="AI processing not approved for this tenant")
    try:
        return _gen(session, ctx.tenant, fact_id)
    except ContentGenUnavailable as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


@router.post("/content/fanout/{shard_id}/draft")
def generate_shard_draft(shard_id: int, ctx: Ctx, session: Db) -> ContentDraft:
    """Close the loop on a lost fan-out shard (M25c): a brief that answers the
    sub-query the engine searched. Governed — 409 with a clear reason when the
    tenant/config can't, or when the shard isn't a measured miss."""
    from api.content_service import ContentGenUnavailable
    from api.content_service import generate_shard_draft as _gen

    if ctx.tenant is None or not ctx.tenant.ai_processing_approved:
        raise HTTPException(status_code=403, detail="AI processing not approved for this tenant")
    try:
        return _gen(session, ctx.tenant, shard_id)
    except ContentGenUnavailable as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


class ContentDraftStatusPatch(BaseModel):
    status: ContentDraftStatus


@router.patch("/content/drafts/{draft_id}")
def update_content_draft(
    draft_id: int, payload: ContentDraftStatusPatch, ctx: Ctx, session: Db
) -> ContentDraft:
    draft = session.get(ContentDraft, draft_id)
    if draft is None or draft.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such draft")
    draft.status = payload.status
    draft.updated_at = utcnow()
    session.add(draft)
    session.commit()
    session.refresh(draft)
    return draft


@router.get("/outcome")
def outcome(ctx: Ctx, session: Db, start: str | None = None, end: str | None = None) -> dict:
    return dashboards_service.outcome(session, ctx.tenant_id, start, end)


class InterventionCreate(BaseModel):
    query_text: str
    description: str = ""
    url: str = ""
    shipped_at: str | None = None  # ISO date; defaults to today


@router.get("/ads")
def ads_route(ctx: Ctx, session: Db) -> dict:
    """Sponsored units next to AI answers, kept apart from organic share."""
    from api.ads_service import ads_report

    return ads_report(session, ctx.tenant_id)


@router.get("/proof")
def proof_route(ctx: Ctx, session: Db) -> dict:
    """Each fix, logged or detected: before vs after against a control, plus
    the changes the crawl has seen on cited pages lately."""
    from api.page_changes_service import recent_changes
    from api.proof_service import intervention_proof

    return {**intervention_proof(session, ctx.tenant_id),
            "changes": recent_changes(session, ctx.tenant_id)}


@router.get("/interventions")
def list_interventions(ctx: Ctx, session: Db) -> dict:
    return dashboards_service.interventions_report(session, ctx.tenant_id)


@router.post("/interventions", status_code=201)
def create_intervention(payload: InterventionCreate, ctx: Ctx, session: Db) -> Intervention:
    """Mark a fix for a question shipped (Action Plan). When the question has
    an open page play, the fix is logged as that play's experiment and the
    play is closed with it."""
    from api import fixes_service

    text = payload.query_text.strip()
    if not text:
        raise HTTPException(status_code=422, detail="query_text is required")
    try:
        shipped = fixes_service.parse_shipped_at(payload.shipped_at)
        url = fixes_service.clean_url(payload.url)
    except fixes_service.FixError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    rec = fixes_service.recommendation_for_question(session, ctx.tenant_id, text)
    by = ctx.authed.user.email
    if rec is not None:
        item = fixes_service.mark_done(session, rec, description=payload.description, url=url,
                                       shipped_at=shipped, by=by)
        assert item is not None  # page plays are always fixes
        item.query_text = text
    else:
        item = fixes_service.log_fix(session, ctx.tenant_id, description=payload.description,
                                     url=url, shipped_at=shipped, by=by, query_text=text)
    session.add(item)
    session.commit()
    session.refresh(item)
    return item


@router.delete("/interventions/{intervention_id}", status_code=204)
def delete_intervention(intervention_id: int, ctx: Ctx, session: Db) -> None:
    from api import fixes_service

    item = session.get(Intervention, intervention_id)
    if item is None or item.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such intervention")
    fixes_service.delete_fix(session, intervention_id)
    session.commit()


@router.get("/recommendations")
def recommendations(ctx: Ctx, session: Db) -> list[Recommendation]:
    from api.recommendations_service import is_listed

    # One card per job: a play folded into another play's card isn't listed.
    return [
        rec for rec in session.exec(
            select(Recommendation)
            .where(Recommendation.tenant_id == ctx.tenant_id)
            .order_by(
                col(Recommendation.priority).desc(),
                col(Recommendation.gap_ref),
            )
        ).all() if is_listed(rec)
    ]


class FixDetails(BaseModel):
    """What was done, where and when: recorded with "Mark done" so the fix
    can be measured."""

    description: str = PydanticField(default="", max_length=2000)
    url: str = PydanticField(default="", max_length=500)
    shipped_at: str | None = None  # ISO date; defaults to today


class RecommendationStatusPatch(BaseModel):
    status: RecommendationStatus
    fix: FixDetails | None = None


class RecommendationCreate(BaseModel):
    """"Add to plan" from anywhere an action is shown (an engine's play, a
    matrix diagnosis, a brief). gap_ref is the caller's stable identity for
    the action, so adding it twice updates rather than duplicates."""

    gap_ref: str = PydanticField(min_length=1, max_length=200)
    title: str = PydanticField(min_length=1, max_length=200)
    action_text: str = PydanticField(default="", max_length=2000)
    link: str = PydanticField(default="", max_length=500)
    query_text: str = PydanticField(default="", max_length=500)


@router.post("/recommendations", status_code=201)
def add_recommendation(payload: RecommendationCreate, ctx: Ctx, session: Db) -> Recommendation:
    gap_ref = f"manual:{payload.gap_ref}"
    rec = session.exec(
        select(Recommendation).where(
            Recommendation.tenant_id == ctx.tenant_id, Recommendation.gap_ref == gap_ref
        )
    ).first()
    if rec is None:
        rec = Recommendation(tenant_id=ctx.tenant_id, gap_ref=gap_ref, branch="manual",
                             action_text=payload.action_text, priority=60)
    rec.title = payload.title
    rec.action_text = payload.action_text
    rec.link = payload.link
    rec.query_text = payload.query_text
    rec.status = RecommendationStatus.in_progress
    rec.updated_at = utcnow()
    session.add(rec)
    session.commit()
    session.refresh(rec)
    return rec


@router.patch("/recommendations/{rec_id}")
def update_recommendation(
    rec_id: int, payload: RecommendationStatusPatch, ctx: Ctx, session: Db
) -> Recommendation:
    rec = session.get(Recommendation, rec_id)
    if rec is None or rec.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such recommendation")
    if payload.status == RecommendationStatus.done:
        # Done means something shipped: log it as an experiment, with
        # whatever detail was given, so its effect gets measured.
        from api import fixes_service

        fix = payload.fix or FixDetails()
        try:
            fixes_service.mark_done(
                session, rec, description=fix.description,
                url=fixes_service.clean_url(fix.url),
                shipped_at=fixes_service.parse_shipped_at(fix.shipped_at),
                by=ctx.authed.user.email)
        except fixes_service.FixError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
    else:
        from api.recommendations_service import set_status

        set_status(session, rec, payload.status)
    session.commit()
    session.refresh(rec)
    return rec


@router.get("/citations-intel")
def citations_intel(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> dict:
    return dashboards_service.citations_intel(session, ctx.tenant_id, start, end)


# The downloads take the dashboard's date range (start/end, inclusive ISO
# dates), so a report matches the screen it was downloaded from. No range =
# each report's own default window, as before.
@router.get("/reports/results.csv")
def results_csv(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> Response:
    from api.reports import build_results_csv

    return Response(
        content=build_results_csv(session, ctx.tenant_id, None, start, end),
        media_type="text/csv",
        headers={
            "Content-Disposition": f'attachment; filename="{ctx.tenant.slug}-results.csv"'
        },
    )


@router.get("/reports/visibility.csv")
def visibility_csv(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> Response:
    from api.reports import build_visibility_csv

    return Response(
        content=build_visibility_csv(session, ctx.tenant_id, start, end),
        media_type="text/csv",
        headers={
            "Content-Disposition": f'attachment; filename="{ctx.tenant.slug}-visibility.csv"'
        },
    )


@router.get("/reports/summary.pdf")
def summary_pdf(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> Response:
    from api.reports import build_summary_pdf

    return Response(
        content=build_summary_pdf(session, ctx.tenant, None, start, end),
        media_type="application/pdf",
        headers={
            "Content-Disposition":
                f'attachment; filename="{ctx.tenant.slug}-ai-visibility-report.pdf"'
        },
    )


@router.get("/reports/report.xlsx")
def report_xlsx(
    ctx: Ctx, session: Db, start: str | None = None, end: str | None = None
) -> Response:
    from api.report_xlsx import build_workbook

    return Response(
        content=build_workbook(session, ctx.tenant, start, end),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={
            "Content-Disposition":
                f'attachment; filename="{ctx.tenant.slug}-ai-visibility-data.xlsx"'
        },
    )


@router.get("/runs")
def runs(ctx: Ctx, session: Db) -> list[dict]:
    from api.runs_service import client_run

    return [
        client_run(r) for r in session.exec(
            select(Run)
            .where(Run.tenant_id == ctx.tenant_id)
            .order_by(Run.id.desc())  # pyright: ignore[reportAttributeAccessIssue, reportOptionalMemberAccess]
            .limit(100)
        ).all()
    ]


@router.get("/runs/{run_id}")
def run_detail(run_id: int, ctx: Ctx, session: Db) -> dict:
    run = session.get(Run, run_id)
    if run is None or run.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such run")
    return run_detail_payload(session, run)


@router.get("/results/{result_id}/raw")
def result_raw(result_id: int, ctx: Ctx, session: Db) -> dict:
    result = session.get(Result, result_id)
    if result is None or result.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such result")
    envelope = read_raw_envelope(result.raw_uri, session=session) if result.raw_uri else None
    if envelope is None:
        raise HTTPException(status_code=404, detail="Raw payload not available")
    # What the answer cost is internal (it reveals the margin).
    return {k: v for k, v in envelope.items() if k != "cost_usd"}


# --- The client's own fact sheet -------------------------------------------
# The accuracy check compares answers with these. Until now only the operator
# could enter them (admin panel), so the feature was empty for most clients.
# Same rules as the admin route, plus length limits because this input comes
# from outside. The tenant is the session's, as everywhere in this file: a
# fact id belonging to another tenant is a 404, never a read or a write.

MAX_BRAND_FACTS = 200
FACT_KINDS = ("numeric", "disallowed")


class BrandFactIn(BaseModel):
    category: str = PydanticField(default="general", max_length=60)
    label: str = PydanticField(max_length=200)
    subject: str = PydanticField(max_length=120)
    aliases: list[str] = PydanticField(default_factory=list, max_length=20)
    kind: str = "numeric"  # numeric | disallowed
    expected: str = PydanticField(max_length=300)


class BrandFactPatch(BaseModel):
    category: str | None = PydanticField(default=None, max_length=60)
    label: str | None = PydanticField(default=None, max_length=200)
    subject: str | None = PydanticField(default=None, max_length=120)
    aliases: list[str] | None = PydanticField(default=None, max_length=20)
    kind: str | None = None
    expected: str | None = PydanticField(default=None, max_length=300)
    active: bool | None = None


def _clean_aliases(aliases: list[str]) -> list[str]:
    return [a.strip()[:120] for a in aliases if a.strip()]


def _own_fact(session: Session, ctx: TenantContext, fact_id: int) -> BrandFact:
    fact = session.get(BrandFact, fact_id)
    if fact is None or fact.tenant_id != ctx.tenant_id:
        raise HTTPException(status_code=404, detail="No such fact")
    return fact


@router.get("/brand-facts")
def list_brand_facts(ctx: Ctx, session: Db) -> list[BrandFact]:
    return list(session.exec(
        select(BrandFact).where(BrandFact.tenant_id == ctx.tenant_id)
        .order_by(col(BrandFact.category), col(BrandFact.label))
    ).all())


@router.post("/brand-facts", status_code=201)
def create_brand_fact(payload: BrandFactIn, ctx: Ctx, session: Db) -> BrandFact:
    from api.audit import write_audit

    if payload.kind not in FACT_KINDS:
        raise HTTPException(status_code=422, detail="kind must be 'numeric' or 'disallowed'")
    if not payload.label.strip() or not payload.subject.strip() or not payload.expected.strip():
        raise HTTPException(status_code=422, detail="label, subject, and expected are required")
    on_file = session.exec(
        select(func.count()).select_from(BrandFact).where(BrandFact.tenant_id == ctx.tenant_id)
    ).one()
    if on_file >= MAX_BRAND_FACTS:
        raise HTTPException(
            status_code=422,
            detail=f"The fact sheet holds at most {MAX_BRAND_FACTS} facts; remove one first.")
    fact = BrandFact(
        tenant_id=ctx.tenant_id,
        category=payload.category.strip() or "general",
        label=payload.label.strip(),
        subject=payload.subject.strip(),
        aliases=_clean_aliases(payload.aliases),
        kind=payload.kind,
        expected=payload.expected.strip(),
    )
    session.add(fact)
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"tenant.brand-fact.create {ctx.tenant.slug} (client)")
    session.commit()
    session.refresh(fact)
    return fact


@router.patch("/brand-facts/{fact_id}")
def update_brand_fact(
    fact_id: int, payload: BrandFactPatch, ctx: Ctx, session: Db
) -> BrandFact:
    from api.audit import write_audit

    fact = _own_fact(session, ctx, fact_id)
    if payload.kind is not None:
        if payload.kind not in FACT_KINDS:
            raise HTTPException(status_code=422,
                                detail="kind must be 'numeric' or 'disallowed'")
        fact.kind = payload.kind
    for field in ("label", "subject", "expected"):
        value = getattr(payload, field)
        if value is not None:
            if not value.strip():
                raise HTTPException(status_code=422, detail=f"{field} cannot be empty")
            setattr(fact, field, value.strip())
    if payload.category is not None:
        fact.category = payload.category.strip() or "general"
    if payload.aliases is not None:
        fact.aliases = _clean_aliases(payload.aliases)
    if payload.active is not None:
        fact.active = payload.active
    session.add(fact)
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"tenant.brand-fact.update {ctx.tenant.slug} #{fact_id} (client)")
    session.commit()
    session.refresh(fact)
    return fact


@router.delete("/brand-facts/{fact_id}", status_code=204)
def delete_brand_fact(fact_id: int, ctx: Ctx, session: Db) -> None:
    from api.audit import write_audit

    fact = _own_fact(session, ctx, fact_id)
    session.delete(fact)
    write_audit(session, tenant_id=ctx.tenant_id, actor=ctx.authed.user.email,
                action=f"tenant.brand-fact.delete {ctx.tenant.slug} #{fact_id} (client)")
    session.commit()


# --- What the account is on (read-only) -------------------------------------

_DAY_NAMES = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]


def _join_words(items: list[str]) -> str:
    return items[0] if len(items) == 1 else ", ".join(items[:-1]) + " and " + items[-1]


def schedule_in_words(cron_expr: str) -> str:
    """A cron line as a sentence, for the shapes schedules actually take
    (a fixed time, every day or on named weekdays). Anything else is
    described as custom rather than guessed at; times are UTC, as the
    scheduler reads them."""
    parts = cron_expr.split()
    if len(parts) != 5:
        return "On a custom schedule."
    minute, hour, dom, month, dow = parts
    if not (minute.isdigit() and hour.isdigit() and dom == "*" and month == "*"):
        return "On a custom schedule."
    at = f"{int(hour):02d}:{int(minute):02d} UTC"
    if dow == "*":
        return f"Every day at {at}."
    days: list[int] = []
    for piece in dow.split(","):
        lo, _, hi = piece.partition("-")
        if not lo.isdigit() or (hi and not hi.isdigit()):
            return "On a custom schedule."
        span = range(int(lo), int(hi) + 1) if hi else [int(lo)]
        days.extend(d % 7 for d in span)
    if not days:
        return "On a custom schedule."
    ordered = sorted(set(days), key=lambda d: (d - 1) % 7)  # Monday first
    if len(ordered) == 7:
        return f"Every day at {at}."
    names = [_DAY_NAMES[d] for d in ordered]
    times = {1: "Once a week", 2: "Twice a week", 3: "Three times a week"}.get(
        len(names), f"{len(names)} times a week")
    return f"{times}: {_join_words(names)} at {at}."


@router.get("/settings")
def account_settings(ctx: Ctx, session: Db) -> dict:
    """What the account is on, so a client need not ask: the plan and its
    limits, the engines measured, the schedule, who gets the emails and
    whether GA4 is connected. Read-only. No price and no spend figure: the
    plan's price is agreed outside the app and what a run costs is internal."""
    from api.dashboards.common import _surface_label
    from api.models import RunSchedule
    from api.plans import limits_for
    from api.runs_service import IMPORT_ONLY_SURFACES, eligible_surfaces

    tenant = ctx.tenant
    limits = limits_for(tenant.plan)
    switched_on = [
        str(c) for c in session.exec(
            select(TenantSurface.code).where(
                TenantSurface.tenant_id == ctx.tenant_id, TenantSurface.enabled == True  # noqa: E712
            )
        ).all()
    ]
    measured = eligible_surfaces(session, tenant)
    imported = sorted(set(switched_on) & {str(s) for s in IMPORT_ONLY_SURFACES})
    schedule = session.exec(
        select(RunSchedule).where(RunSchedule.tenant_id == ctx.tenant_id)
    ).first()

    def count(model, *conds) -> int:
        return session.exec(
            select(func.count()).select_from(model)
            .where(model.tenant_id == ctx.tenant_id, *conds)
        ).one()

    return {
        "account": tenant.name,
        "plan": {
            "name": limits.label,
            "limits": {
                "questions": limits.max_prompts,
                "personas": limits.max_personas,
                "engines": limits.max_engines,
                "markets": limits.max_locations,
                "scheduled_runs_per_day": limits.max_runs_per_day,
                "answers_per_question": limits.samples_per_cell,
            },
            "includes": {
                "diagnosis": limits.diagnosis,
                "visits_from_ai": limits.outcome,
                "sub_search_checks": limits.shard_probes_per_run > 0,
            },
        },
        "usage": {
            "questions_active": count(Query, Query.active == True),  # noqa: E712
            "personas": count(Persona),
            "competitors": count(Competitor),
        },
        "engines": {
            # Asked on every run: switched on, approved, and inside the plan.
            "measured": [{"code": s, "label": _surface_label(s)} for s in measured],
            # Switched on but not asked (not approved yet, or over the plan's
            # engine limit), so the page can say so instead of hiding them.
            "not_measured": [
                {"code": s, "label": _surface_label(s)}
                for s in sorted(set(switched_on) - set(measured) - set(imported))
            ],
            "imported": [{"code": s, "label": _surface_label(s)} for s in imported],
        },
        "schedule": {
            "set": schedule is not None,
            "enabled": bool(schedule and schedule.enabled),
            "in_words": schedule_in_words(schedule.cron_expr) if schedule else "",
            "next_run_at": schedule.next_run_at if schedule and schedule.enabled else None,
        },
        "emails": list(tenant.notify_emails or []),
        "ga4": {"connected": bool(tenant.ga4_property_id)},
        "ai_processing_approved": tenant.ai_processing_approved,
    }
