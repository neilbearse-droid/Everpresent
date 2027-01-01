"""Operational schema, §5.1. Ships milestone by milestone: M0 added the
identity tables, M1 adds tenant configuration (brand, competitors, personas,
queries, surfaces, governance, audit). Measurement tables (runs, results,
mentions, citations) arrive with M2+."""

from datetime import UTC, datetime
from enum import StrEnum
from typing import Any

from sqlalchemy import JSON, Column, Index, UniqueConstraint
from sqlmodel import Field, SQLModel


def utcnow() -> datetime:
    return datetime.now(UTC)


class TenantStatus(StrEnum):
    active = "active"
    gated = "gated"
    archived = "archived"


class SurfaceCode(StrEnum):
    """Measured surfaces (§5.1). The catalog is fixed in code; enablement is
    per-tenant via TenantSurface."""

    openai_api = "openai_api"
    perplexity_api = "perplexity_api"
    claude_api = "claude_api"
    gemini_api = "gemini_api"
    # Meta AI (Muse Spark) via the Meta Model API. Enum value added in m36.
    meta_api = "meta_api"
    chatgpt_web = "chatgpt_web"
    perplexity_web = "perplexity_web"
    gemini_web = "gemini_web"
    copilot_web = "copilot_web"
    google_aio = "google_aio"
    # Google AI Mode (conversational search tab), via SerpApi. Enum value
    # added in m28.
    google_ai_mode = "google_ai_mode"
    # Muse, Meta's signed-in agent (muse.ai, WhatsApp). No API and we don't
    # automate signed-in accounts, so it arrives only via capture import.
    # Enum value added in m37.
    meta_muse = "meta_muse"


# §6.3 default geolocation for Google AI Overviews / AI Mode captures and the
# browser engines: Canada, English. The worker fills a tenant's missing keys
# from it so every adapter searches from the same place.
DEFAULT_AIO_GEO: dict[str, str] = {"gl": "ca", "hl": "en"}


class Tenant(SQLModel, table=True):
    __tablename__ = "tenants"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    name: str
    slug: str = Field(unique=True, index=True)
    status: TenantStatus = Field(default=TenantStatus.active)
    # Clerk organizations map one-to-one to tenants (§7.3). Linked from the
    # admin panel once the org exists in Clerk.
    clerk_org_id: str | None = Field(default=None, unique=True, index=True)

    # Governance (§8): runs for a gated tenant are recorded, never silently
    # skipped. approved_utility_models must be a subset of the §4 allowlist —
    # enforced at the API layer and by test_governance.
    ai_processing_approved: bool = Field(default=False)
    approved_surfaces: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    approved_utility_models: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # Opt-in to the open out-of-list entity-extraction pass (a governed utility
    # LLM call per answer). Off by default so existing tenants incur no LLM
    # cost; requires ai_processing_approved + an approved utility model.
    entity_extraction_enabled: bool = Field(default=False)
    # Opt-in to the fan-out re-probe (§FANOUT_SCORECARD M25b): re-runs the top
    # fan-out shards as their own queries to measure honest per-shard presence.
    # Plain retrieval (no LLM processing), so it doesn't need
    # ai_processing_approved; off by default because it is extra spend.
    fanout_reprobe_enabled: bool = Field(default=False)
    # Agent Analytics: secret for pushing access logs (log drains / Logpush)
    # straight to the ingest endpoint. Unset = push disabled (upload only).
    agent_log_token: str | None = Field(default=None, index=True, exclude=True)
    # §9: per-tenant monthly cap, enforced in the dispatch loop before each
    # provider call — never after.
    monthly_spend_cap_usd: float = Field(default=50.0)
    # Run-completion reports go to these addresses (M5 notifications).
    notify_emails: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # §6.3: fixed per-tenant geolocation for reproducible AIO capture.
    # Keys: gl, hl, optional lat/lng.
    aio_geo: dict = Field(default_factory=lambda: dict(DEFAULT_AIO_GEO), sa_column=Column(JSON))
    # Outcome attribution (panel #6): the tenant's GA4 property id (digits
    # only, e.g. "123456789"). The shared service account must be granted
    # Viewer on this property. Unset = the Outcome view stays empty.
    ga4_property_id: str | None = Field(default=None)
    # Subscription plan (pricing tier). Caps the run matrix and selects the
    # model tier (api.plans). "custom" = uncapped (default; legacy/enterprise).
    plan: str = Field(default="custom")
    # Audience weights for the pooled headline (api.engine_weights): engine
    # family -> 0-100. None = the dated default table; 0 = measured, not pooled.
    engine_weights: dict | None = Field(default=None, sa_column=Column(JSON, nullable=True))
    # ISO date of the last weights change: a note on the pooled series, since
    # the overall line before and after is weighted differently.
    engine_weights_changed_on: str | None = Field(default=None)

    created_at: datetime = Field(default_factory=utcnow)


class User(SQLModel, table=True):
    __tablename__ = "users"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    # Linked on first authenticated request; the seed row starts with only an
    # email so the superadmin can be provisioned before Clerk sign-up.
    clerk_user_id: str | None = Field(default=None, unique=True, index=True)
    email: str = Field(unique=True, index=True)
    display_name: str | None = None
    # Superadmin is cross-tenant, so it lives on the user rather than on a
    # membership row (see DECISIONS.md).
    is_superadmin: bool = Field(default=False)
    created_at: datetime = Field(default_factory=utcnow)


class MembershipRole(StrEnum):
    owner = "owner"
    member = "member"


class Membership(SQLModel, table=True):
    __tablename__ = "memberships"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    user_id: int = Field(foreign_key="users.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    role: MembershipRole = Field(default=MembershipRole.member)
    created_at: datetime = Field(default_factory=utcnow)


class BrandProfile(SQLModel, table=True):
    __tablename__ = "brand_profiles"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    brand_name: str
    aliases: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    domains: list[str] = Field(default_factory=list, sa_column=Column(JSON))


class Competitor(SQLModel, table=True):
    __tablename__ = "competitors"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    name: str
    aliases: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    domains: list[str] = Field(default_factory=list, sa_column=Column(JSON))


class Persona(SQLModel, table=True):
    __tablename__ = "personas"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    name: str
    prompt_text: str
    segment_tag: str = Field(default="", index=True)


class Query(SQLModel, table=True):
    __tablename__ = "queries"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    text: str
    corpus_tag: str = Field(default="core", index=True)
    active: bool = Field(default=True)
    # A branded query names the brand and is designed to probe what the model
    # knows/says about it (the brand nearly always appears). These are the
    # brand-KNOWLEDGE layer and are EXCLUDED from the competitive-VISIBILITY
    # metrics (score, share of voice, gaps) so they don't inflate them.
    branded: bool = Field(default=False, index=True)
    # Per-query persona targeting (selective query×persona matrix). Each entry
    # is {"segment": str, "overlay": str}: run the persona with that segment on
    # this query, optionally appending a vertical-overlay clause to its
    # preamble. Empty = the query runs the baseline only. Only consulted when
    # the tenant has a "generic" baseline persona (selective mode); tenants
    # without one keep the full persona × query cross-product.
    persona_runs: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    # Alternate wordings of the same question. On plans with repeated samples
    # the first sample of the generic cell asks `text`; the extra samples
    # rotate through these, offset by run, so over consecutive runs every
    # wording is asked. Results keep `text` as query_text and the wording sent
    # as asked_text.
    paraphrases: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # Lifecycle. A paused (inactive) question leaves the run plan and the
    # competitive numbers from `paused_at` on; the Queries page keeps its
    # history under "Paused" with the date and who paused it ("client" or
    # "admin"). Rows from before m41 have no created_at.
    created_at: datetime | None = Field(default_factory=utcnow)
    paused_at: datetime | None = None
    paused_by: str | None = None


class Location(SQLModel, table=True):
    """A place the corpus is measured from (§SCRAPING_V3 Part 2). Mode B work
    fans out over the tenant's active locations; `country` doubles as the
    proxy-selection key so a location-based run can exit from a matching
    residential IP. A tenant with no locations uses its `aio_geo` default —
    every existing tenant is unchanged."""

    __tablename__ = "locations"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    label: str  # human name, e.g. "Toronto — Downtown"
    country: str = Field(default="ca")  # Google gl / proxy-selection key
    language: str = Field(default="en")  # hl
    latitude: float | None = None
    longitude: float | None = None
    active: bool = Field(default=True)
    created_at: datetime = Field(default_factory=utcnow)


class TenantSurface(SQLModel, table=True):
    __tablename__ = "tenant_surfaces"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    code: SurfaceCode = Field(index=True)
    enabled: bool = Field(default=False)


class RunStatus(StrEnum):
    pending = "pending"
    running = "running"
    complete = "complete"
    failed = "failed"
    # Governance gate closed (§8): recorded, never silently skipped.
    gated = "gated"
    # Stopped by the per-tenant monthly spend cap (§9).
    capped = "capped"


class RunMode(StrEnum):
    A = "A"  # API retrieval (§6.1)
    B = "B"  # web-interface scraping (§6.2, arrives M4)


class Run(SQLModel, table=True):
    __tablename__ = "runs"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    trigger: str = Field(default="manual")  # "schedule" arrives M5
    status: RunStatus = Field(default=RunStatus.pending, index=True)
    surface_set: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    mode_set: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    started_at: datetime | None = None
    finished_at: datetime | None = None
    cost_usd: float = Field(default=0.0)
    # Mostly integer counters, plus a few cost totals (floats) and flags.
    counts: dict[str, Any] = Field(default_factory=dict, sa_column=Column(JSON))
    error: str | None = None
    created_at: datetime = Field(default_factory=utcnow)


class ResultStatus(StrEnum):
    ok = "ok"
    error = "error"
    # Scrape hit an anti-bot wall (Cloudflare/captcha/consent), not a real
    # answer (§SCRAPING_V3 Layer 0). Kept OUT of absent/negative scoring: a
    # blocked cell is missing data, never evidence the brand isn't mentioned.
    blocked = "blocked"


class ResultVariant(StrEnum):
    # The client-facing answer (web search available to the surface).
    search = "search"
    # Classifier input only: same query/persona with search disabled — the
    # other half of the dual-query diff (§6.1). Excluded from scoring.
    nosearch = "nosearch"
    # Routing probe (§AEO-plan M2): the search tool is offered but NOT forced,
    # so whether the model searches reveals natural routing. Most free-tier
    # ChatGPT answers do not search (Ahrefs, Oct 2026: 14.4% of free,
    # logged-out answers did; paid tiers search far more often). Measurement
    # only — excluded from scoring.
    natural = "natural"
    # Forced-search diagnostic (value added in m47): the same question with
    # the search tool forced, on a rotating slice of questions, on the engines
    # that can be forced. Since 2027-01-01 the `search` answer is sent
    # unforced on every engine and no new `natural` rows are written; this
    # variant answers "when it does search, is the brand named?". Measurement
    # only: never part of the headline.
    forced = "forced"
    # Fan-out re-probe (§FANOUT_SCORECARD M25b; enum value added in m26): one
    # shard run as its own query
    # to measure per-shard presence. Measurement only — never scored; every
    # competitive aggregation requests search/natural/nosearch explicitly.
    shard = "shard"


class Result(SQLModel, table=True):
    __tablename__ = "results"  # pyright: ignore[reportAssignmentType]
    # Most dashboard reads filter (tenant_id, variant, status) together; a
    # composite index serves them directly instead of scanning the tenant's
    # whole result history and filtering variant/status in Postgres (§audit low).
    __table_args__ = (
        Index("ix_results_tenant_variant_status", "tenant_id", "variant", "status"),
    )

    id: int | None = Field(default=None, primary_key=True)
    run_id: int = Field(foreign_key="runs.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    # Soft references: YAML re-import replaces config rows wholesale, so
    # results snapshot the query/persona by value and keep the ids only as
    # unconstrained integers (see DECISIONS.md M2).
    query_id: int | None = Field(default=None, index=True)
    persona_id: int | None = None
    query_text: str
    persona_name: str
    persona_segment: str = ""
    surface: SurfaceCode
    mode: RunMode = Field(default=RunMode.A)
    variant: ResultVariant = Field(default=ResultVariant.search, index=True)
    # How many web searches the surface actually ran for this call (§AEO-plan
    # M2). On the `natural` variant this reveals whether the prompt triggered
    # search at all.
    web_search_calls: int = Field(default=0)
    status: ResultStatus = Field(default=ResultStatus.ok)
    error: str | None = None
    # Location this cell was measured from (§SCRAPING_V3 Part 2). Empty =
    # the tenant's single default location — every existing result.
    location_label: str = Field(default="", index=True)
    # The sub-queries the engine fanned out into on the way to this answer
    # (§AEO-plan M1). Populated where the surface exposes it (Gemini always,
    # OpenAI when present); empty otherwise.
    fanout_queries: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # Raw payload envelope in object storage; Postgres stores derived data
    # only (§5.1).
    raw_uri: str = ""
    response_hash: str = ""
    latency_ms: int = 0
    # Answer shape (m33): the model the provider actually served (API
    # surfaces report it; web UIs don't, so it stays ""), and whether the
    # capture was signed in (False for the logged-out web captures, None
    # where the idea doesn't apply, e.g. APIs).
    served_model: str = Field(default="", index=True)
    logged_in: bool | None = None
    # The wording actually sent (m38): query_text, or the paraphrase a repeated
    # sample rotated to. "" on rows written before m38 (their envelope has it
    # as `asked`). Results stay keyed by query_text.
    asked_text: str = Field(default="")
    # The model this call was sent to (m44), as opposed to served_model (what
    # the provider says answered). Lets the diagnosis-twin cache check a row
    # without loading its raw envelope. "" on rows written before m44.
    requested_model: str = Field(default="")
    # Which entity-extraction version has already read this answer (m44).
    # Extraction is a paid call, so an answer that carries the current
    # version is never sent again. "" = not extracted.
    entities_version: str = Field(default="")
    # The answer hit the length cap and is cut off part-way (m46).
    truncated: bool = Field(default=False)
    created_at: datetime = Field(default_factory=utcnow)


class Citation(SQLModel, table=True):
    __tablename__ = "citations"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str
    domain: str = Field(index=True)
    # Rule-based categorization arrives with M3 processing.
    source_category: str = ""
    # The exact snippet the engine quoted from this source, where the surface
    # exposes it (Claude ≤150 chars) (§AEO-plan M6). Empty otherwise.
    cited_text: str = ""
    # How the link was shown (m33): "inline" (a link in the answer text, e.g.
    # ChatGPT's brand-name links since May 2026), "source" (a footnote or
    # source chip), or "" when the surface doesn't tell us (APIs).
    link_kind: str = ""


class ConsultedSource(SQLModel, table=True):
    """A source the engine consulted but did NOT cite in the answer (§AEO-plan
    M6). Kept in its own table so it never inflates citation counts, but it is
    real competitive intel: the engines read this page and chose not to cite
    it. Populated where the surface distinguishes the two (Claude always;
    OpenAI when it returns a fuller `sources` list)."""

    __tablename__ = "consulted_sources"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str
    domain: str = Field(index=True)


class BrandFact(SQLModel, table=True):
    """A ground-truth fact about the tenant's brand (§AEO-plan M4), used to
    catch answers that state something false — the highest-stakes error for a
    regulated or credentialed brand. `kind` selects the check: 'numeric' (a
    tracked subject stated with a contradicting same-unit number) or
    'disallowed' (a claim that must never appear)."""

    __tablename__ = "brand_facts"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    category: str = "general"  # pricing | accreditation | leadership | coverage | …
    label: str  # human name, e.g. "Full-time MBA tuition"
    subject: str  # the topic term to detect in an answer, e.g. "tuition"
    aliases: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    kind: str = "numeric"  # numeric | disallowed
    expected: str  # correct value (numeric) or the forbidden phrase (disallowed)
    active: bool = Field(default=True)
    created_at: datetime = Field(default_factory=utcnow)


class AccuracyFinding(SQLModel, table=True):
    """A contradiction between an answer and the fact sheet (§AEO-plan M4).
    Rebuilt per-run like Mentions."""

    __tablename__ = "accuracy_findings"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    fact_id: int = Field(index=True)
    category: str = ""
    severity: str = "high"
    subject: str = ""
    expected: str = ""
    stated: str = ""
    snippet: str = ""
    detail: str = ""
    detector_version: str = ""


class FanoutShard(SQLModel, table=True):
    """One fan-out sub-query observed in a run (§FANOUT_SCORECARD M25). Keyed by
    (tenant, run, parent prompt, shard_norm) so reprocessing a run updates, never
    duplicates, and shard_norm joins the same shard across runs for trends.
    Presence is only claimed when `source` is 'reprobed' — 'unresolved' means we
    have the shard text but no per-shard measurement."""

    __tablename__ = "fanout_shards"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (
        UniqueConstraint(
            "tenant_id", "run_id", "parent_query_text", "shard_norm",
            name="uq_fanout_shards_key",
        ),
    )

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    run_id: int = Field(foreign_key="runs.id", index=True)
    parent_query_text: str = Field(index=True)
    shard_text: str
    shard_norm: str = Field(index=True)
    issuing_surfaces: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    reach: int = 0  # number of engines that issued this shard
    brand_present: bool | None = None  # None = unresolved
    winners: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    source: str = "unresolved"  # reprobed | unresolved
    priority: str = ""  # high | med | low; "" while unresolved (no claim)
    # Why an unresolved shard wasn't measured, or how the probe went, so no cap
    # is silent: "" (not a candidate) | ok | error | dropped_k |
    # dropped_ceiling | withheld_cap.
    probe_status: str = ""
    probe_surface: str = ""
    probe_result_id: int | None = None  # soft ref to the variant=shard Result
    probed_at: datetime | None = None
    created_at: datetime = Field(default_factory=utcnow)


class Mention(SQLModel, table=True):
    __tablename__ = "mentions"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    entity_type: str = Field(index=True)  # brand | competitor
    entity_name: str  # snapshot by value (config re-imports replace rows)
    competitor_id: int | None = None  # soft reference
    position: int
    rank: int
    sentiment: str = "neutral"
    context_snippet: str = ""
    detector_version: str = ""


class SponsoredUnit(SQLModel, table=True):
    """A paid unit shown with an AI answer (m35): a ChatGPT "Sponsored" card,
    an ad inside a Google AI Overview, a SerpApi ad block. Cut out of the
    answer text before mention detection, so it never counts as organic
    visibility; kept here for the separate ad share of voice. Regenerated on
    reprocess like Mention."""

    __tablename__ = "sponsored_units"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    advertiser: str = ""  # tracked brand/competitor name, else the domain
    advertiser_type: str = ""  # brand | competitor | other
    domain: str = ""
    title: str = ""
    url: str = ""
    placement: str = ""  # in_answer | serp


class UntrackedMention(SQLModel, table=True):
    """A product/company the AI answer named that ISN'T the tracked brand or a
    tracked competitor (§step 4 — whitespace). One row per (result, entity);
    the whitespace report aggregates by name and slices by persona segment via
    the parent Result. Regenerated on reprocess like Mention."""

    __tablename__ = "untracked_mentions"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    entity_name: str = Field(index=True)
    detector_version: str = ""
    created_at: datetime = Field(default_factory=utcnow)


class QueryClassification(SQLModel, table=True):
    """Latest web-search-likelihood classification per (tenant, query,
    surface); upserted on every processed run. google_aio_* columns join at
    M6."""

    __tablename__ = "classifications"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    query_id: int | None = Field(default=None, index=True)  # soft reference
    query_text: str
    surface: SurfaceCode
    web_search_likelihood: str
    signals: dict = Field(default_factory=dict, sa_column=Column(JSON))
    classifier_version: str = ""
    run_id: int | None = None  # run that produced the latest value
    # Google AIO dimension (§5.2) — orthogonal to web-search-likelihood.
    # Defaults describe "AIO retrieval did not run".
    google_aio_triggered: bool = Field(default=False)
    google_aio_confidence: float = Field(default=0.0)
    google_aio_source_type: str = Field(default="no_aio")
    google_aio_signals: dict = Field(default_factory=dict, sa_column=Column(JSON))
    updated_at: datetime = Field(default_factory=utcnow)


class VisibilityDaily(SQLModel, table=True):
    __tablename__ = "visibility_daily"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    date: str = Field(index=True)  # ISO yyyy-mm-dd (UTC day of the run)
    surface: SurfaceCode
    persona_segment: str = Field(default="", index=True)
    # Mode B location dimension: "" is the tenant's single default location (and
    # every Mode A result). A multi-location tenant gets one row per location so
    # per-location visibility isn't blended away (§audit worker-8).
    location_label: str = Field(default="", index=True)
    brand_score: float = 0.0
    # {competitor_name: score 0-100}
    competitor_scores: dict[str, float] = Field(default_factory=dict, sa_column=Column(JSON))
    # mention_rate / citation_rate / result_count for drill-down
    extras: dict = Field(default_factory=dict, sa_column=Column(JSON))
    scorer_version: str = ""
    computed_at: datetime = Field(default_factory=utcnow)


class AiReferralDaily(SQLModel, table=True):
    """Downstream outcome (panel #6): AI-referred sessions + key events by day
    and engine, pulled from the tenant's GA4 property. Keyed (tenant, date,
    engine); the pull upserts."""

    __tablename__ = "ai_referral_daily"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    date: str = Field(index=True)  # ISO yyyy-mm-dd
    engine: str = Field(index=True)  # ChatGPT | Perplexity | Claude | Gemini | …
    sessions: int = 0
    conversions: int = 0
    fetched_at: datetime = Field(default_factory=utcnow)


class Intervention(SQLModel, table=True):
    """Intervention ledger (§CMO #1): the client marks a gap-query fix as
    shipped (what/where/when); measurement then splits that query's results
    into before/after so the lift is attributable. Query snapshotted by value,
    like results — config re-imports never orphan the ledger."""

    __tablename__ = "interventions"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    # The question the fix is for; "" when it is for several or for all of
    # them (see `questions`).
    query_text: str = Field(index=True)
    description: str = ""
    url: str = ""
    shipped_at: datetime = Field(default_factory=utcnow)
    created_by: str = ""
    created_at: datetime = Field(default_factory=utcnow)
    # The experiment record (m43). A fix logged from a recommendation
    # snapshots what the recommendation was and what it predicted, so the
    # measured outcome can be set against the prediction, type by type.
    recommendation_id: int | None = Field(default=None, index=True)
    gap_ref: str = ""
    play: str = ""       # the recommendation's kind (Recommendation.branch)
    category: str = ""
    control: str = ""
    evidence: str = ""
    predicted: dict = Field(default_factory=dict, sa_column=Column(JSON))
    # What the outcome is measured on. questions [] (with query_text "") is
    # every competitive question; families [] is every engine.
    questions: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    families: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # logged: a person recorded it. detected: the crawl saw the page change
    # and nobody had logged a fix for it.
    source: str = "logged"
    # "" is the brand. A competitor's name marks a change on a rival's page,
    # measured on that rival's mentions: someone else's experiment, for free.
    subject: str = ""


class PageSnapshot(SQLModel, table=True):
    """One version of a crawled page (m43). A row is written when the page is
    first seen and again only when its tracked state changes; while it stays
    the same, `last_seen_at` moves forward. So a change is known to have
    happened between the old version's last_seen_at and the new version's
    first_seen_at. Covers the brand's cited pages, the third-party pages
    engines cite, and rivals' cited pages."""

    __tablename__ = "page_snapshots"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str = Field(index=True)
    owner: str = "other"  # brand | competitor | other
    owner_name: str = ""  # the competitor's name when owner is "competitor"
    status: str = "ok"  # ok | error
    http_status: int | None = None
    brand_found: bool = False
    competitors_found: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # The tracked state (api.page_changes_service.TRACKED): facts on the
    # page, its size, its headings, its index status.
    features: dict = Field(default_factory=dict, sa_column=Column(JSON))
    fingerprint: str = ""  # hash of the tracked state: equal means unchanged
    first_seen_at: datetime = Field(default_factory=utcnow)
    last_seen_at: datetime = Field(default_factory=utcnow)


class PageChange(SQLModel, table=True):
    """One thing that changed on a crawled page between two versions (m43):
    a price appeared, the date was refreshed, a sub-question got a heading,
    the brand turned up on a list. `material` changes are the ones that can
    move answers; they attach to a logged fix for the same page or open a
    detected experiment."""

    __tablename__ = "page_changes"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str = Field(index=True)
    owner: str = "other"
    owner_name: str = ""
    kind: str = ""
    summary: str = ""
    detail: dict = Field(default_factory=dict, sa_column=Column(JSON))
    material: bool = False
    changed_after: datetime = Field(default_factory=utcnow)  # old version last seen
    detected_at: datetime = Field(default_factory=utcnow)    # new version first seen
    intervention_id: int | None = Field(default=None, index=True)


class FixOutcome(SQLModel, table=True):
    """What a fix did, stored (m43). One row per intervention, refreshed after
    each run until the after-window is full, then final. This is the table
    the platform learns from: outcome by kind of fix, engine and prediction."""

    __tablename__ = "fix_outcomes"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (UniqueConstraint("intervention_id", name="uq_fix_outcome_intervention"),)

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    intervention_id: int = Field(index=True)
    status: str = ""  # proven | early | no_change | worse | awaiting | confounded
    metric: str = "mentions"  # mentions | wrong_fact | page_cited
    before_rate: float | None = None
    after_rate: float | None = None
    n_before: int = 0
    n_after: int = 0
    delta_pts: float | None = None
    control_delta_pts: float | None = None
    net_pts: float | None = None
    verdict: str = ""
    p_value: float | None = None
    # Days after the ship date at which the change first passed the test,
    # checked week by week; None while it hasn't.
    days_to_effect: int | None = None
    window_days: int = 0
    by_engine: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    signals: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    final: bool = False
    measured_at: datetime = Field(default_factory=utcnow)


class PagePresence(SQLModel, table=True):
    """On-page presence audit (§focus-group #2): for each Power Page (a URL
    the engines cite), whether the brand and competitors are actually named on
    it, plus cheap citability features. Upserted per (tenant, url) by the
    nightly/on-demand crawl."""

    __tablename__ = "page_presence"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str = Field(index=True)
    domain: str = ""
    status: str = "ok"  # ok | error
    http_status: int | None = None
    error: str | None = None
    brand_found: bool = False
    competitors_found: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    # Citability fingerprint features (json_ld, faq_schema, has_tables,
    # recent_year_mentions, word_count).
    features: dict = Field(default_factory=dict, sa_column=Column(JSON))
    fetched_at: datetime = Field(default_factory=utcnow)


class RunSchedule(SQLModel, table=True):
    """§5.1 run_schedules. Surfaces/modes are resolved from the tenant's
    live config at fire time rather than frozen on the schedule
    (DECISIONS.md M5)."""

    __tablename__ = "run_schedules"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True, unique=True)
    cron_expr: str
    enabled: bool = Field(default=True)
    last_triggered_at: datetime | None = None
    next_run_at: datetime | None = Field(default=None, index=True)
    created_at: datetime = Field(default_factory=utcnow)


class RawPayload(SQLModel, table=True):
    """Postgres-backed raw-payload storage for hosts where a shared disk
    between the api and worker isn't available (e.g. Render). Selected via
    STORAGE_BACKEND=db; the file backend (VPS shared volume) is the default.
    Keyed by the same relative URI stored in results.raw_uri."""

    __tablename__ = "raw_payloads"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    uri: str = Field(unique=True, index=True)
    envelope: dict = Field(default_factory=dict, sa_column=Column(JSON))
    created_at: datetime = Field(default_factory=utcnow)


class MirrorState(SQLModel, table=True):
    """Per-table high-water marks for the BigQuery mirror (§5.3)."""

    __tablename__ = "mirror_state"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    table_name: str = Field(unique=True, index=True)
    last_id: int = 0
    updated_at: datetime = Field(default_factory=utcnow)


class RecommendationStatus(StrEnum):
    open = "open"
    in_progress = "in_progress"
    done = "done"
    dismissed = "dismissed"
    resolved = "resolved"  # gap closed by the data, not by hand


class Recommendation(SQLModel, table=True):
    """§5.1 recommendations: each visibility gap mapped to a prescribed
    action by the §6.4 matrix. gap_ref is the stable identity across
    regenerations."""

    __tablename__ = "recommendations"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (UniqueConstraint("tenant_id", "gap_ref", name="uq_recommendation_gap"),)

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    gap_ref: str = Field(index=True)
    # Kind of play: web_search | aio (one per question) | training | accuracy |
    # crawler_access | broken_page | refresh | subquery | reviews | earned |
    # press | community | video | reference | listing | owned | own_page |
    # evidence | meta | objection | read_not_cited | connect_logs |
    # model_change | strategy | manual
    branch: str = ""
    action_text: str
    # Playbook fields (m31), refreshed on every regeneration while open.
    title: str = ""
    priority: int = 50  # 0-100; the list is sorted by this
    evidence: str = ""  # official | strong | moderate | emerging
    why: str = ""  # one-line evidence statement behind the play
    steps: list[str] = Field(default_factory=list, sa_column=Column(JSON))
    query_text: str = ""
    link: str = ""  # in-app page with the supporting data
    # Ranking and routing (m42). category is the area of work
    # (api.impact.CATEGORIES); impact is the projected-impact record the list
    # is ordered by ({score, band, basis, answers, named, share_pct, ...});
    # control says who has to act (own | influence | earn); effort is the
    # size of the job (hours | days | weeks); speed is when answers can show
    # it (days | weeks | months | model); targets are the concrete pages,
    # threads or sub-questions the play is about.
    category: str = ""
    impact: dict = Field(default_factory=dict, sa_column=Column(JSON))
    effort: str = ""
    control: str = ""
    speed: str = ""
    targets: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    # What a fix for this play would be measured on (m43): {"questions":
    # [...], "families": [...]}; an empty list means all of them.
    scope: dict = Field(default_factory=dict, sa_column=Column(JSON))
    # One card per job (m45). A play that describes the same job as another
    # (the same page, the same wrong fact) carries that play's gap_ref here:
    # its text and steps are on that card, and it is left out of every list
    # while both are open. It keeps its own row so its status and history
    # survive, and it shows again by itself if the other play goes away.
    merged_into: str = ""
    status: RecommendationStatus = Field(default=RecommendationStatus.open, index=True)
    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)


class ContentDraftStatus(StrEnum):
    draft = "draft"
    approved = "approved"
    published = "published"
    dismissed = "dismissed"


class ContentDraft(SQLModel, table=True):
    """The generated corrective/optimized content that closes the loop (§step 5:
    question → wrong/absent answer → cited sources → gap → GENERATED content →
    publish). Produced by the governed utility-LLM (draft model). source_kind +
    source_ref tie it back to the gap it answers ('accuracy:fact:<id>' or a
    recommendation gap_ref), so regenerating replaces rather than duplicates."""

    __tablename__ = "content_drafts"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    source_kind: str = Field(index=True)  # accuracy | recommendation | fanout
    # e.g. "fact:12", a recommendation gap_ref, or "shard:<shard_norm>"
    source_ref: str = Field(index=True)
    title: str = ""
    body: str = ""
    model: str = ""
    status: ContentDraftStatus = Field(default=ContentDraftStatus.draft, index=True)
    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)


class AgentTrafficDaily(SQLModel, table=True):
    """Agent Analytics: AI bot hits per (day, bot, path, status), aggregated at
    ingest. Only AI-bot lines are kept — human traffic and IPs are never
    stored. `verified` counts hits whose IP matched the operator's published
    ranges; the rest only claimed the user agent."""

    __tablename__ = "agent_traffic_daily"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (
        UniqueConstraint("tenant_id", "date", "bot", "path", "status",
                         name="uq_agent_traffic_cell"),
    )

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    date: str = Field(index=True)  # YYYY-MM-DD (UTC)
    bot: str = Field(index=True)
    company: str = ""
    purpose: str = Field(default="", index=True)  # training|search|user|agent
    path: str = ""
    status: int = 0
    hits: int = 0
    verified: int = 0


class SpendEntry(SQLModel, table=True):
    """Paid calls made outside a Run (e.g. content drafting), so the monthly
    spend cap sees them. Run spend stays on Run.cost_usd."""

    __tablename__ = "spend_entries"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    kind: str = Field(index=True)  # e.g. "content_draft"
    cost_usd: float = 0.0
    created_at: datetime = Field(default_factory=utcnow, index=True)


class AuditLog(SQLModel, table=True):
    __tablename__ = "audit_log"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int | None = Field(default=None, foreign_key="tenants.id", index=True)
    actor: str  # email of the acting user
    action: str
    at: datetime = Field(default_factory=utcnow)


class FirstPartyDaily(SQLModel, table=True):
    """First-party AI visibility data the tenant imports (m33): Google Search
    Console's AI report, Bing Webmaster Tools AI Performance, Merchant
    Center AI insights, Cloudflare AI Crawl Control, GA4 AI referrals. One
    row per (source, date, page, query, metric); a re-import of the same
    cells replaces them (exports are snapshots, not increments)."""

    __tablename__ = "first_party_daily"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (
        UniqueConstraint("tenant_id", "source", "date", "page", "query", "metric",
                         name="uq_first_party_cell"),
    )

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    source: str = Field(index=True)  # gsc | bing | merchant | cloudflare | ga4 | other
    date: str = Field(index=True)  # YYYY-MM-DD, "" when the export has no date
    page: str = ""  # path on the brand's site, "" when not per page
    query: str = ""
    metric: str = ""  # impressions | clicks | citations | requests | sessions | …
    value: float = 0.0
    imported_at: datetime = Field(default_factory=utcnow)


class EngineCheck(SQLModel, table=True):
    """Engine smoke test (m34): one cheap live call per surface, so a broken
    key, a blocked browser capture or a changed response format shows up
    before a full run, not during the demo. Latest row per surface wins."""

    __tablename__ = "engine_checks"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    surface: str = Field(index=True)
    # ok | failed | blocked | not_configured | parse_problem | running
    status: str = ""
    latency_ms: int = 0
    served_model: str = ""
    text_chars: int = 0
    citations: int = 0
    searches: int = 0
    cost_usd: float = 0.0
    detail: str = ""  # what went wrong, or a short sample of the answer
    checked_at: datetime = Field(default_factory=utcnow, index=True)


class WaitlistStatus(StrEnum):
    """Where a waitlist signup sits. The form only ever writes `new`; the rest
    are moved by hand from the admin list, so the queue is a worklist rather
    than a dump of rows."""

    new = "new"
    contacted = "contacted"
    invited = "invited"
    activated = "activated"
    declined = "declined"


class WaitlistSignup(SQLModel, table=True):
    """Public waitlist signup from the landing page (m40). No tenant: these
    are prospects, so they sit outside tenancy until one is created for them.
    Email is unique and stored lowercased — a second submission updates the
    details and keeps whatever status the row already reached."""

    __tablename__ = "waitlist_signups"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    name: str
    email: str = Field(unique=True, index=True)
    title: str = ""
    company: str = ""
    industry: str = ""
    status: WaitlistStatus = Field(default=WaitlistStatus.new, index=True)
    # Which page/campaign the form was submitted from. utm_* parameters are
    # kept as given so a referral can be traced without a tracking script.
    source: str = ""
    utm: dict[str, Any] = Field(default_factory=dict, sa_column=Column(JSON))
    # Internal note, written from the admin list (never by the public form).
    note: str = ""
    submissions: int = Field(default=1)
    created_at: datetime = Field(default_factory=utcnow, index=True)
    updated_at: datetime = Field(default_factory=utcnow)


# --- Upgrade S4 (discovery): what a client should be tracking but is not ---


class TrackingSuggestion(SQLModel, table=True):
    """A change to what the tenant tracks (m50): a question to add, a rival
    to add, or a question to pause. Rows are made from stored evidence
    (api.discovery_service) or typed by the client. The client asks
    ("requested") or dismisses; only the operator approves, because a new
    question changes what is measured and what a run costs. `key` is the
    normalised text, unique per tenant and kind, so a refresh updates a row
    and a dismissed one is not suggested again."""

    __tablename__ = "tracking_suggestions"  # pyright: ignore[reportAssignmentType]
    __table_args__ = (
        UniqueConstraint("tenant_id", "kind", "key", name="uq_tracking_suggestion_key"),
    )

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    kind: str = Field(index=True)  # question | rival | pause
    text: str  # the question as it would be asked, or the rival's name
    key: str
    evidence: dict[str, Any] = Field(default_factory=dict, sa_column=Column(JSON))
    score: float = 0.0
    status: str = Field(default="suggested", index=True)  # suggested|requested|approved|dismissed
    requested_by: str | None = None
    decided_by: str | None = None  # "client" for a client dismissal, else the operator
    created_at: datetime = Field(default_factory=utcnow)
    decided_at: datetime | None = None
# ---- Upgrade S5: pre-flight test for content (m51) --------------------------
class PreflightTest(SQLModel, table=True):
    """One pre-flight test of a client's text before it ships (m51): the
    question, the text, the rival pages it was put beside, each trial's
    outcome and the summary. It is a simulation with the pages handed to the
    model, so it says whether the text wins a citation once retrieved, not
    whether engines retrieve it. `cost_usd` is internal and never returned to
    a client; the spend itself is booked to spend_entries as calls return."""

    __tablename__ = "preflight_tests"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    draft_id: int | None = Field(default=None, index=True)
    question: str = ""
    candidate_text: str = ""
    current_url: str = ""
    # [{url, domain, loaded (None until fetched), chars, cited_answers}]
    rivals: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    status: str = Field(default="queued", index=True)  # queued | running | done | failed
    error: str = ""
    summary: dict[str, Any] = Field(default_factory=dict, sa_column=Column(JSON))
    trials: list[dict] = Field(default_factory=list, sa_column=Column(JSON))
    cost_usd: float = 0.0
    created_at: datetime = Field(default_factory=utcnow, index=True)
    finished_at: datetime | None = None
    created_by: str = ""
# --- Upgrade S1 (answer reader), m48 ------------------------------------------
class AnswerReading(SQLModel, table=True):
    """How one answer presents each product or company, as read by a utility
    model (engine/processing/reader.py). One row per result; bought once and
    kept on reprocess. `brands` is the ordered list of
    {name, position, stance, tracked, kind}; `top_pick` is "" when the answer
    singles nobody out. An addition to the Mention rows, which it never
    replaces."""

    __tablename__ = "answer_readings"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    result_id: int = Field(foreign_key="results.id", index=True, unique=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    reader_version: str = ""
    brands: list[dict[str, Any]] = Field(default_factory=list, sa_column=Column(JSON))
    top_pick: str = ""
    created_at: datetime = Field(default_factory=utcnow)
# --- Upgrade S3: programmatic access (m49) ----------------------------------
class ApiToken(SQLModel, table=True):
    """A read-only token for the public API and the MCP endpoint (m49).
    Scoped to one tenant. Only the SHA-256 digest is stored, so a leaked row
    cannot be replayed; `prefix` is the first characters of the token, kept
    so a person can tell their tokens apart. Revoking sets revoked_at and
    keeps the row, so the audit trail still has something to point at."""

    __tablename__ = "api_tokens"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    name: str = ""
    token_hash: str = Field(unique=True, index=True)
    prefix: str = ""
    created_at: datetime = Field(default_factory=utcnow)
    created_by: str = ""
    last_used_at: datetime | None = None
    revoked_at: datetime | None = None


class WebhookEndpoint(SQLModel, table=True):
    """Where a tenant wants its alerts posted after a run (m49). `kind` is
    "slack" (an incoming-webhook address, which takes {"text": ...}) or
    "json" (our own body, signed with `secret`). The secret has to be kept
    as it is, not hashed, because it signs every delivery."""

    __tablename__ = "webhook_endpoints"  # pyright: ignore[reportAssignmentType]

    id: int | None = Field(default=None, primary_key=True)
    tenant_id: int = Field(foreign_key="tenants.id", index=True)
    url: str
    kind: str = "json"  # slack | json
    secret: str = ""
    events: list[str] = Field(default_factory=lambda: ["alerts"], sa_column=Column(JSON))
    active: bool = Field(default=True)
    created_at: datetime = Field(default_factory=utcnow)
    last_status: str = ""
    last_delivered_at: datetime | None = None
