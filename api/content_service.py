"""Content generation (§step 5 — the closed loop end).

Turns a detected gap — a factual-accuracy error, or a fan-out shard the brand
lost (M25c) — into a publishable draft via the governed utility-LLM
(engine/llm router, draft model). This is the step that separates 'we see the
wrong answer' from 'here is the content that fixes it' — the demo's wow moment
(Q3: 'is domain privacy free with GoDaddy?').

Governance: identical bar to entity extraction — the tenant must be
ai_processing_approved AND have the draft model on approved_utility_models AND a
key configured; otherwise ContentGenUnavailable is raised (the caller renders a
clear reason, not a crash)."""

from collections import Counter
from datetime import UTC, datetime, timedelta

from sqlmodel import Session, col, func, select

from api.config import get_settings
from api.dashboards_service import _surface_label
from api.models import (
    AccuracyFinding,
    BrandFact,
    BrandProfile,
    Citation,
    Competitor,
    ContentDraft,
    ContentDraftStatus,
    FanoutShard,
    PagePresence,
    PageSnapshot,
    Result,
    SpendEntry,
    Tenant,
    utcnow,
)
from api.storage import read_raw_envelope
from engine.content.draft import (
    DRAFT_SYSTEM,
    DRAFT_VERSION,
    AccuracyGapContext,
    PageContext,
    ShardGapContext,
    build_accuracy_draft_prompt,
    build_shard_draft_prompt,
    parse_draft,
)
from engine.llm import router
from engine.processing.mentions import detect_mentions


class ContentGenUnavailable(RuntimeError):
    """Content generation isn't available for this tenant/config — a governance
    or configuration condition, surfaced to the caller as a clear message."""


def _require_governed_draft_model(tenant: Tenant) -> tuple[str, str]:
    """The (model, api_key) for a governed draft call, or raise with the reason."""
    settings = get_settings()
    if not tenant.ai_processing_approved:
        raise ContentGenUnavailable("AI processing is not approved for this tenant")
    model = settings.utility_model_draft
    if model not in tenant.approved_utility_models:
        raise ContentGenUnavailable(f"{model} is not on this tenant's approved utility models")
    if not settings.anthropic_api_key:
        raise ContentGenUnavailable("no Anthropic API key configured")
    return model, settings.anthropic_api_key


def _page_context(url: str, features: dict, seen_at: datetime | None,
                  statements: list[str] | None = None) -> PageContext:
    """A stored crawl row as the drafter sees it: features only. The crawl
    keeps no page text, so this is all there is."""
    headings = features.get("headings")
    words = features.get("word_count")
    return PageContext(
        url=url,
        headings=[str(h) for h in headings] if isinstance(headings, list) else [],
        statements=statements or [],
        seen_on=seen_at.date().isoformat() if seen_at else "",
        has_price=bool(features["has_price"]) if "has_price" in features else None,
        updated_on=str(features.get("updated_on") or ""),
        word_count=int(words) if isinstance(words, int) else None,
    )


def _stored_page(session: Session, tenant_id: int, url: str) -> tuple[dict, datetime | None]:
    """The newest stored features for a URL: its latest version (PageSnapshot)
    or, before one exists, the crawl row (PagePresence). No network call."""
    snap = session.exec(
        select(PageSnapshot).where(PageSnapshot.tenant_id == tenant_id,
                                   PageSnapshot.url == url, PageSnapshot.status == "ok")
        .order_by(col(PageSnapshot.last_seen_at).desc(), col(PageSnapshot.id).desc())
    ).first()
    if snap is not None:
        return dict(snap.features or {}), snap.last_seen_at
    row = session.exec(
        select(PagePresence).where(PagePresence.tenant_id == tenant_id,
                                   PagePresence.url == url, PagePresence.status == "ok")
    ).first()
    if row is not None:
        return dict(row.features or {}), row.fetched_at
    return {}, None


def _own_page_stating(session: Session, tenant_id: int, fact_id: int) -> PageContext | None:
    """The brand's own page whose newest stored version states this fact
    wrong, if any: the page the card says to correct. Only a URL's newest
    version counts, so a page already fixed is not offered again."""
    newest: dict[str, tuple[dict, datetime | None]] = {}
    for snap in session.exec(
        select(PageSnapshot).where(PageSnapshot.tenant_id == tenant_id,
                                   PageSnapshot.owner == "brand", PageSnapshot.status == "ok")
        .order_by(col(PageSnapshot.last_seen_at).desc(), col(PageSnapshot.id).desc())
    ).all():
        newest.setdefault(snap.url, (dict(snap.features or {}), snap.last_seen_at))
    for row in session.exec(
        select(PagePresence).where(PagePresence.tenant_id == tenant_id,
                                   PagePresence.status == "ok")
    ).all():
        if (row.features or {}).get("owned"):
            newest.setdefault(row.url, (dict(row.features or {}), row.fetched_at))

    def aware(stamp: datetime | None) -> datetime:
        if stamp is None:
            return datetime.min.replace(tzinfo=UTC)
        return stamp if stamp.tzinfo else stamp.replace(tzinfo=UTC)

    best: tuple[datetime, str, PageContext] | None = None
    for url, (features, seen_at) in newest.items():
        hits = [c for c in features.get("fact_conflicts") or []
                if isinstance(c, dict) and c.get("fact_id") == fact_id]
        if not hits:
            continue
        statements = [str(c.get("snippet") or c.get("stated") or "") for c in hits]
        page = _page_context(url, features, seen_at, [s for s in statements if s])
        key = (aware(seen_at), url, page)
        if best is None or key[:2] > best[:2]:
            best = key
    return best[2] if best else None


def _accuracy_context(session: Session, tenant: Tenant, fact: BrandFact) -> AccuracyGapContext:
    assert tenant.id is not None and fact.id is not None
    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant.id)
    ).first()
    brand_name = brand.brand_name if brand else tenant.name

    findings = session.exec(
        select(AccuracyFinding).where(
            AccuracyFinding.tenant_id == tenant.id,
            AccuracyFinding.fact_id == fact.id,
        )
    ).all()
    engines: set[str] = set()
    snippets: list[str] = []
    # Each wrong value with the engines that stated it, most-stated first.
    by_stated: dict[str, set[str]] = {}
    times: Counter[str] = Counter()
    result_ids: list[int] = []
    for f in findings:
        result = session.get(Result, f.result_id)
        label = _surface_label(str(result.surface)) if result is not None else ""
        if result is not None:
            engines.add(label)
            if result.id is not None:
                result_ids.append(result.id)
        if f.snippet:
            snippets.append(f.snippet)
        if f.stated:
            times[f.stated] += 1
            by_stated.setdefault(f.stated, set()).update([label] if label else [])

    domains: list[str] = []
    seen_domains: set[str] = set()
    if result_ids:
        for c in session.exec(
            select(Citation).where(Citation.result_id.in_(result_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            if c.domain and c.domain not in seen_domains:
                seen_domains.add(c.domain)
                domains.append(c.domain)

    # disallowed: `expected` is the forbidden (wrong) phrase, `label` describes
    # the truth. numeric: `expected` is the correct value; the wrong values come
    # from the findings' stated numbers.
    if fact.kind == "disallowed":
        wrong_claim = fact.expected
        correct_value = fact.label
    else:
        wrong_claim = ", ".join(sorted(by_stated)) or "an incorrect value"
        correct_value = fact.expected

    return AccuracyGapContext(
        brand_name=brand_name,
        subject=fact.subject,
        wrong_claim=wrong_claim,
        correct_value=correct_value,
        engines=sorted(engines),
        snippets=snippets,
        source_domains=domains[:8],
        fact_label=fact.label,
        fact_kind=fact.kind,
        wrong_statements=[(stated, sorted(by_stated[stated]))
                          for stated, _n in times.most_common()],
        own_page=_own_page_stating(session, tenant.id, fact.id),
    )


def generate_accuracy_draft(session: Session, tenant: Tenant, fact_id: int) -> ContentDraft:
    """Generate (or regenerate) the corrective content draft for an accuracy
    fact. Idempotent per (tenant, fact): replaces the existing draft for that
    source so the loop can be re-run without piling up duplicates."""
    assert tenant.id is not None
    fact = session.get(BrandFact, fact_id)
    if fact is None or fact.tenant_id != tenant.id:
        raise ContentGenUnavailable("no such fact for this tenant")
    model, api_key = _require_governed_draft_model(tenant)

    ctx = _accuracy_context(session, tenant, fact)
    return _draft(
        session, tenant, model, api_key,
        prompt=build_accuracy_draft_prompt(ctx),
        source_kind="accuracy",
        source_ref=f"fact:{fact_id}",
        fallback_title=(f"Edit to {ctx.own_page.url}: {fact.subject}" if ctx.own_page
                        else f"The correct facts: {fact.subject}"),
    )


def _draft(
    session: Session,
    tenant: Tenant,
    model: str,
    api_key: str,
    *,
    prompt: str,
    source_kind: str,
    source_ref: str,
    fallback_title: str,
) -> ContentDraft:
    """One governed draft call, upserted per (tenant, source_kind, source_ref)
    so regenerating replaces rather than piles up duplicates."""
    assert tenant.id is not None
    from api.runs_service import month_spend_usd

    # Drafting is a paid LLM call: respect the tenant's monthly cap like every
    # other spend path.
    settings = get_settings()
    cost = settings.utility_draft_cost_usd
    if month_spend_usd(session, tenant.id) + cost > tenant.monthly_spend_cap_usd:
        raise ContentGenUnavailable("the monthly spend cap is reached; raise it to draft more")
    hour_ago = utcnow() - timedelta(hours=1)
    recent = session.exec(
        select(func.count()).select_from(SpendEntry).where(
            SpendEntry.tenant_id == tenant.id,
            SpendEntry.kind == "content_draft",
            SpendEntry.created_at >= hour_ago,  # pyright: ignore[reportArgumentType]
        )
    ).one()
    if recent >= settings.content_drafts_per_hour:
        raise ContentGenUnavailable(
            f"draft limit reached ({settings.content_drafts_per_hour} per hour); try again later"
        )
    # Book the spend before the call: a failed or slow call was still paid for,
    # and concurrent clicks each see the others' entries.
    session.add(SpendEntry(tenant_id=tenant.id, kind="content_draft", cost_usd=cost))
    session.commit()
    raw = router.complete(
        prompt,
        model=model,
        api_key=api_key,
        system=DRAFT_SYSTEM,
        max_tokens=1600,
        timeout_s=get_settings().utility_llm_timeout_s,
    )
    title, body = parse_draft(raw)
    # Regenerating replaces the working draft, but never a draft a person has
    # approved or published: that one is kept and a new draft is created.
    draft = session.exec(
        select(ContentDraft).where(
            ContentDraft.tenant_id == tenant.id,
            ContentDraft.source_kind == source_kind,
            ContentDraft.source_ref == source_ref,
            ContentDraft.status.in_(  # pyright: ignore[reportAttributeAccessIssue]
                [ContentDraftStatus.draft, ContentDraftStatus.dismissed]
            ),
        )
    ).first()
    if draft is None:
        draft = ContentDraft(tenant_id=tenant.id, source_kind=source_kind, source_ref=source_ref)
    draft.title = title or fallback_title
    draft.body = body
    draft.model = f"{model}/{DRAFT_VERSION}"
    draft.status = ContentDraftStatus.draft
    draft.updated_at = utcnow()
    session.add(draft)
    session.commit()
    session.refresh(draft)
    return draft


def _shard_context(session: Session, tenant: Tenant, shard: FanoutShard) -> ShardGapContext:
    """What the drafter needs about a sub-search whose re-asked answer left
    the brand out, read from that answer itself (how it framed the winners,
    which sources it cited) and from what is stored about the pages involved:
    the cited pages' headings, and the brand's page already cited for the
    parent question. No network call."""
    assert tenant.id is not None
    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant.id)
    ).first()
    brand_name = brand.brand_name if brand else tenant.name
    winners = list(shard.winners or [])

    snippets: list[str] = []
    domains: list[str] = []
    cited_urls: list[str] = []
    probe = session.get(Result, shard.probe_result_id) if shard.probe_result_id else None
    if probe is not None and probe.raw_uri:
        envelope = read_raw_envelope(probe.raw_uri, session=session) or {}
        comps = [
            (c.id, c.name, list(c.aliases))
            for c in session.exec(
                select(Competitor).where(
                    Competitor.tenant_id == tenant.id,
                    Competitor.name.in_(winners),  # pyright: ignore[reportAttributeAccessIssue]
                )
            ).all()
        ]
        for m in detect_mentions(envelope.get("parsed_text", ""), brand_name, [], comps):
            if m.entity_type == "competitor" and m.context_snippet:
                snippets.append(m.context_snippet)
        for c in envelope.get("citations") or []:
            domain = c.get("domain", "")
            if domain and domain not in domains:
                domains.append(domain)
            url = c.get("url", "")
            if url and url not in cited_urls:
                cited_urls.append(url)

    cited_pages: list[PageContext] = []
    for url in cited_urls[:8]:
        features, seen_at = _stored_page(session, tenant.id, url)
        if features.get("headings"):
            cited_pages.append(_page_context(url, features, seen_at))
    # The brand's page most cited for the parent question in the last 28 days:
    # the page a new section belongs on, rather than a second page.
    since = utcnow() - timedelta(days=28)
    own_cited: Counter[str] = Counter(session.exec(
        select(col(Citation.url))
        .join(Result, col(Result.id) == col(Citation.result_id))
        .where(Citation.tenant_id == tenant.id, Citation.source_category == "brand",
               Result.query_text == shard.parent_query_text,
               col(Result.created_at) >= since)
    ).all())
    own_page = None
    if own_cited:
        url = sorted(own_cited.items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        features, seen_at = _stored_page(session, tenant.id, url)
        own_page = _page_context(url, features, seen_at)

    return ShardGapContext(
        brand_name=brand_name,
        parent_query=shard.parent_query_text,
        shard_text=shard.shard_text,
        winners=winners,
        engine=_surface_label(shard.probe_surface) if shard.probe_surface else "",
        snippets=snippets,
        source_domains=domains[:8],
        cited_pages=cited_pages,
        own_page=own_page,
    )


def generate_shard_draft(session: Session, tenant: Tenant, shard_id: int) -> ContentDraft:
    """Close the loop on a fan-out sub-search (§FANOUT_SCORECARD M25c): a brief
    + draft that answers the sub-query the engine searched. Only for one that
    was re-asked and whose answer left the brand out (one sample) — never for
    an unresolved one. Keyed
    by the shard's normalized text so the same shard across runs shares one
    draft."""
    assert tenant.id is not None
    shard = session.get(FanoutShard, shard_id)
    if shard is None or shard.tenant_id != tenant.id:
        raise ContentGenUnavailable("no such sub-search for this tenant")
    if shard.source != "reprobed" or shard.brand_present is not False:
        raise ContentGenUnavailable(
            "only a sub-search that was re-asked, and whose answer didn't name or cite "
            "you, gets a brief")
    model, api_key = _require_governed_draft_model(tenant)

    ctx = _shard_context(session, tenant, shard)
    return _draft(
        session, tenant, model, api_key,
        prompt=build_shard_draft_prompt(ctx),
        source_kind="fanout",
        source_ref=f"shard:{shard.shard_norm}",
        fallback_title=f"Brief: {shard.shard_text}",
    )


def list_drafts(session: Session, tenant_id: int) -> list[ContentDraft]:
    return list(
        session.exec(
            select(ContentDraft)
            .where(ContentDraft.tenant_id == tenant_id)
            .order_by(ContentDraft.updated_at.desc())  # pyright: ignore[reportAttributeAccessIssue]
        ).all()
    )
