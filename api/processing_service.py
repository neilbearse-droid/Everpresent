"""Post-run processing (§6.4): mention detection, citation categorization,
query classification from the observed search rate, and the visibility_daily
rollup. Idempotent — reprocessing a run (or a day) deletes and recomputes its
derived rows, so detector/classifier upgrades can be applied to history."""

import logging
from collections import defaultdict
from datetime import UTC, datetime, timedelta

from sqlalchemy import and_, or_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, delete, select

from api import plans as plan_rules
from api.models import (
    AccuracyFinding,
    AnswerReading,
    BrandFact,
    BrandProfile,
    Citation,
    Competitor,
    Mention,
    QueryClassification,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunMode,
    RunStatus,
    SponsoredUnit,
    SurfaceCode,
    Tenant,
    UntrackedMention,
    VisibilityDaily,
    utcnow,
)
from api.storage import read_raw_envelope
from engine.processing.accuracy import DETECTOR_VERSION as ACCURACY_VERSION
from engine.processing.accuracy import FactSpec, check_text
from engine.processing.aio import classify_aio_capture
from engine.processing.citations import categorize_domain, domain_is_owned
from engine.processing.classify import (
    CLASSIFIER_VERSION,
    WebSearchSignals,
    classify_web_search_likelihood,
    compute_divergence,
)
from engine.processing.entities import filter_untracked
from engine.processing.mentions import DETECTOR_VERSION, detect_mentions
from engine.processing.reader import (
    READER_MAX_TOKENS,
    READER_SYSTEM,
    READER_VERSION,
    Reading,
    build_reader_prompt,
    link_tracked,
    parse_reading,
)
from engine.processing.scoring import SCORER_VERSION, ResultSignals, score_entity
from engine.retrievers.google_aio import AIOCaptureSummary

log = logging.getLogger(__name__)


def _response_text(result: Result, session: Session) -> str:
    return _envelope(result, session).get("parsed_text", "")


def _envelope(result: Result, session: Session) -> dict:
    if not result.raw_uri:
        return {}
    return read_raw_envelope(result.raw_uri, session=session) or {}


def _backfill_fanout(result: Result, envelope: dict) -> None:
    """Older captures stored the raw response but not every engine's searches
    (Claude's were not read before m45; ChatGPT's batched `queries` neither).
    Re-read them from the stored response so reprocessing a run fills the
    fan-out without paying for new calls."""
    response = envelope.get("response")
    if not isinstance(response, dict) or not response:
        return
    surface = str(result.surface)
    try:
        if surface == "claude_api":
            from engine.retrievers.claude_api import parse_claude_payload

            found = parse_claude_payload(response).fanout_queries
        elif surface in ("openai_api", "meta_api"):
            from engine.retrievers.openai_api import parse_responses_payload

            found = parse_responses_payload(response).fanout_queries
        else:
            return
    except Exception:  # noqa: BLE001 — an odd old payload keeps what it had
        return
    if found and len(found) > len(result.fanout_queries or []):
        result.fanout_queries = list(found)


def _sponsored_units(
    envelope: dict,
    brand: tuple[str, list[str], list[str]],
    competitors: list[tuple[int | None, str, list[str], list[str]]],
) -> list[dict]:
    """Paid units stored with a capture, attributed to a tracked brand by name
    (in the unit's title/text) or by domain, else to the unit's own domain."""
    from engine.processing.ads import split_sponsored_html, sponsored_from_serp

    response = envelope.get("response") or {}
    if not isinstance(response, dict):
        return []
    units = []
    for key in ("html", "aio_html"):
        if isinstance(response.get(key), str):
            units += [u.as_dict() for u in split_sponsored_html(response[key])[1]]
    units += [u for u in response.get("sponsored") or [] if isinstance(u, dict)]
    if response.get("ads"):
        units += [u.as_dict() for u in sponsored_from_serp(response)]
    name, aliases, domains = brand
    out = []
    for u in units:
        domain = str(u.get("domain") or "")
        found = detect_mentions(f"{u.get('title', '')}\n{u.get('text', '')}", name, aliases,
                                [(cid, n, a) for cid, n, a, _d in competitors])
        if found:
            adv, kind = found[0].entity_name, found[0].entity_type
        elif domain and domain_is_owned(domain, domains):
            adv, kind = name, "brand"
        else:
            hit = next((n for _c, n, _a, ds in competitors if domain_is_owned(domain, ds)), None)
            adv, kind = (hit, "competitor") if hit and domain else (domain or "unknown", "other")
        out.append({"advertiser": adv, "advertiser_type": kind, "domain": domain,
                    "title": str(u.get("title") or "")[:200], "url": str(u.get("url") or ""),
                    "placement": str(u.get("placement") or "")})
    return out


def _read_answers(
    session: Session,
    run: Run,
    tenant: Tenant,
    results: list[Result],
    texts: dict[int, str],
    brand: tuple[str, list[str]],
    competitors: list[tuple[str, list[str]]],
) -> int:
    """The governed answer-reading pass: one utility-model call per distinct
    answer text returns how every product or company in it is presented
    (engine/processing/reader.py). The reading is stored per result
    (AnswerReading), and the names in it that are not tracked are written as
    UntrackedMention rows for the "who else shows up" screen.

    Runs only when the tenant opted in AND is AI-approved AND the utility
    model is on its allowlist AND a key is configured — otherwise a hard
    no-op (returns 0). Bounded by the monthly spend cap; per-call cost accrues
    to the run. A call that fails, or a reply that is not a reading, is
    missing data: the answer is not stamped, nothing is booked for it, and a
    later pass tries again.

    Each answer is paid for once: a result stamped with the current
    READER_VERSION keeps its rows and is not sent again, so reprocessing
    history costs nothing. An answer stamped by the names-only extractor the
    reader replaced is read once more. Identical answer texts share one call.
    Returns the run's untracked-mention count (kept rows plus new ones)."""
    from concurrent.futures import ThreadPoolExecutor

    from api.config import get_settings
    from api.models import SpendEntry
    from api.runs_service import month_spend_usd
    from engine.llm import router

    if not (tenant.entity_extraction_enabled and tenant.ai_processing_approved):
        return 0
    settings = get_settings()
    model = settings.utility_model_extract
    if model not in tenant.approved_utility_models or not settings.anthropic_api_key:
        return 0

    tracked_aliases = [brand[0], *brand[1]]
    for cname, caliases in competitors:
        tracked_aliases.append(cname)
        tracked_aliases.extend(caliases)

    by_id = {r.id: r for r in results if r.id is not None}
    done_ids = [rid for rid, r in by_id.items() if r.entities_version == READER_VERSION]
    # Already-read answers: keep their rows, minus any name that has since
    # become tracked (a competitor added after the reading). The stored
    # reading gets the same correction, so the two never disagree.
    kept = 0
    if done_ids:
        for row in session.exec(
            select(UntrackedMention).where(UntrackedMention.result_id.in_(done_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            if filter_untracked([row.entity_name], tracked_aliases):
                kept += 1
            else:
                session.delete(row)
        for reading_row in session.exec(
            select(AnswerReading).where(AnswerReading.result_id.in_(done_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            relinked, changed = [], False
            for entry in reading_row.brands or []:
                if entry.get("tracked") is None:
                    hit, kind = link_tracked(str(entry.get("name") or ""), None,
                                             brand, competitors)
                    if hit is not None:
                        entry = {**entry, "tracked": hit, "kind": kind}
                        changed = True
                relinked.append(entry)
            if changed:
                reading_row.brands = relinked
                session.add(reading_row)

    done = set(done_ids)
    todo = [(rid, text) for rid, text in texts.items() if text and rid in by_id
            and rid not in done]
    if not todo:
        return kept

    # One call per distinct answer text: repeated samples often return the
    # same answer word for word.
    by_text: dict[str, list[int]] = defaultdict(list)
    for rid, text in todo:
        by_text[text].append(rid)
    distinct = list(by_text)

    # Cap the number of calls to what the remaining monthly budget affords.
    # Answers left out stay unstamped and are picked up by a later pass.
    per_call = settings.utility_extract_cost_usd
    if per_call > 0:
        assert tenant.id is not None
        remaining = tenant.monthly_spend_cap_usd - month_spend_usd(session, tenant.id)
        affordable = max(0, int(remaining / per_call))
        distinct = distinct[:affordable]
    if not distinct:
        return kept

    api_key = settings.anthropic_api_key
    timeout_s = settings.utility_llm_timeout_s

    def _one(text: str) -> tuple[str, Reading | None]:
        try:
            raw = router.complete(
                build_reader_prompt(text, brand, competitors),
                model=model,
                api_key=api_key,
                system=READER_SYSTEM,
                max_tokens=READER_MAX_TOKENS,
                timeout_s=timeout_s,
            )
        except Exception:  # noqa: BLE001 — a failed reading is missing data
            return text, None
        return text, parse_reading(raw, brand, competitors)

    count = 0
    paid = 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        for text, reading in pool.map(_one, distinct):
            if reading is None:
                continue  # not stamped: retried on the next pass
            paid += 1
            rids = by_text[text]
            names = filter_untracked(reading.untracked_names(), tracked_aliases)
            session.exec(delete(UntrackedMention).where(UntrackedMention.result_id.in_(rids)))  # pyright: ignore[reportAttributeAccessIssue, reportCallIssue, reportArgumentType]
            session.exec(delete(AnswerReading).where(AnswerReading.result_id.in_(rids)))  # pyright: ignore[reportAttributeAccessIssue, reportCallIssue, reportArgumentType]
            for rid in rids:
                by_id[rid].entities_version = READER_VERSION
                session.add(by_id[rid])
                session.add(AnswerReading(
                    result_id=rid, tenant_id=run.tenant_id, reader_version=READER_VERSION,
                    brands=[b.as_dict() for b in reading.brands],
                    top_pick=reading.top_pick or "",
                ))
                for name in names:
                    session.add(
                        UntrackedMention(
                            result_id=rid,
                            tenant_id=run.tenant_id,
                            entity_name=name,
                            detector_version=READER_VERSION,
                        )
                    )
                    count += 1

    cost = round(per_call * paid, 6)
    if cost:
        now = datetime.now(UTC)
        created = run.created_at if run.created_at.tzinfo else run.created_at.replace(tzinfo=UTC)
        if (created.year, created.month) == (now.year, now.month):
            run.cost_usd = round((run.cost_usd or 0.0) + cost, 6)
            counts = dict(run.counts or {})
            counts["kind_cost:extraction"] = round(
                float(counts.get("kind_cost:extraction", 0.0)) + cost, 6)
            counts["kind_n:extraction"] = int(counts.get("kind_n:extraction", 0)) + paid
            run.counts = counts
        else:
            # The monthly cap sums runs by creation month: spend on an older
            # run would be invisible to it, so it goes in the ledger instead.
            session.add(SpendEntry(tenant_id=run.tenant_id, kind="entity_extraction",
                                   cost_usd=cost))
    return kept + count


# The window the search rate is counted over: the headline's (api.impact).
SEARCH_RATE_WINDOW_DAYS = 28
# Until this date the `search` variant on these engines was sent with the
# search forced (tool_choice), so "it searched" says nothing about what the
# engine chose. Those answers are left out of the rate; the unforced probes
# of the same days (variant `natural`) are counted. One date for the whole
# product: api.plans.UNFORCED_HEADLINE_FROM.
FORCED_SEARCH_UNTIL: dict[str, datetime] = {
    surface: plan_rules.UNFORCED_HEADLINE_FROM
    for surface in plan_rules.FORCED_SEARCH_SURFACES
}


def _search_rates(
    session: Session, tenant_id: int, api_results: list[Result]
) -> dict[tuple[str, SurfaceCode], tuple[int, int]]:
    """(answers that searched, answers) per (question, engine) among this
    run's API answers, counted over every sample and run of the window that
    ends at the run's newest answer. An answer counts when the engine was
    free to search or not: the `search` variant (unless it was forced, see
    FORCED_SEARCH_UNTIL) and the unforced `natural` probe."""
    keys = {(r.query_text, r.surface) for r in api_results}
    if not keys:
        return {}

    def aware(stamp: datetime) -> datetime:
        return stamp if stamp.tzinfo else stamp.replace(tzinfo=UTC)

    until = max(aware(r.created_at) for r in api_results)
    since = until - timedelta(days=SEARCH_RATE_WINDOW_DAYS)
    out: dict[tuple[str, SurfaceCode], tuple[int, int]] = {}
    for query_text, surface, variant, created_at, calls in session.execute(
        sa_select(col(Result.query_text), col(Result.surface), col(Result.variant),
                  col(Result.created_at), col(Result.web_search_calls))
        .where(col(Result.tenant_id) == tenant_id, col(Result.status) == ResultStatus.ok,
               col(Result.mode) == RunMode.A,
               col(Result.variant).in_([ResultVariant.search, ResultVariant.natural]),
               col(Result.query_text).in_({q for q, _s in keys}))
    ).all():
        key = (query_text, surface)
        stamp = aware(created_at)
        if key not in keys or not since <= stamp <= until:
            continue
        forced_until = FORCED_SEARCH_UNTIL.get(str(surface))
        if variant == ResultVariant.search and forced_until and stamp < forced_until:
            continue
        searched, answers = out.get(key, (0, 0))
        out[key] = (searched + (1 if (calls or 0) > 0 else 0), answers + 1)
    # A key with no countable answer (all of them forced) still gets a row,
    # labelled "possible": not enough data.
    for key in keys:
        out.setdefault(key, (0, 0))
    return out


def process_run(session: Session, run: Run) -> dict[str, int]:
    assert run.id is not None
    tenant = session.get(Tenant, run.tenant_id)
    assert tenant is not None

    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == run.tenant_id)
    ).first()
    competitors = list(
        session.exec(select(Competitor).where(Competitor.tenant_id == run.tenant_id)).all()
    )
    brand_name = brand.brand_name if brand else tenant.name
    brand_aliases = brand.aliases if brand else []
    brand_domains = brand.domains if brand else []
    competitor_domains = [d for c in competitors for d in c.domains]
    competitor_specs = [(c.id, c.name, c.aliases) for c in competitors]

    results = list(session.exec(select(Result).where(Result.run_id == run.id)).all())
    search_results = [
        r for r in results if r.variant == ResultVariant.search and r.status == ResultStatus.ok
    ]
    nosearch_by_key = {
        (r.query_text, r.persona_name, r.surface): r
        for r in results
        if r.variant == ResultVariant.nosearch and r.status == ResultStatus.ok
    }

    # Ground-truth fact sheet for the accuracy check (§AEO-plan M4); empty is
    # fine — the check degrades to "no facts on file".
    fact_specs = [
        FactSpec(id=f.id, category=f.category, label=f.label, subject=f.subject,
                 aliases=list(f.aliases or []), kind=f.kind, expected=f.expected)
        for f in session.exec(
            select(BrandFact).where(
                BrandFact.tenant_id == run.tenant_id, BrandFact.active == True  # noqa: E712
            )
        ).all()
        if f.id is not None
    ]

    # Idempotent reprocess: clear this run's derived rows.
    result_ids = [r.id for r in results if r.id is not None]
    if result_ids:
        session.exec(delete(Mention).where(Mention.result_id.in_(result_ids)))  # pyright: ignore[reportAttributeAccessIssue, reportCallIssue, reportArgumentType]
        session.exec(delete(AccuracyFinding).where(AccuracyFinding.result_id.in_(result_ids)))  # pyright: ignore[reportAttributeAccessIssue, reportCallIssue, reportArgumentType]
        # UntrackedMention rows are NOT cleared here: each one was bought with
        # a utility-LLM call, and _read_answers replaces them only for
        # the answers it actually re-reads.
        session.exec(delete(SponsoredUnit).where(SponsoredUnit.result_id.in_(result_ids)))  # pyright: ignore[reportAttributeAccessIssue, reportCallIssue, reportArgumentType]

    counts = {"mentions": 0, "classified_queries": 0, "citations_categorized": 0,
              "accuracy_findings": 0, "sponsored_units": 0}
    ad_brand = (brand_name, brand_aliases, brand_domains)
    ad_competitors = [(c.id, c.name, c.aliases, c.domains) for c in competitors]

    texts: dict[int, str] = {}
    for result in search_results:
        assert result.id is not None
        envelope = _envelope(result, session)
        text = envelope.get("parsed_text", "")
        _backfill_fanout(result, envelope)
        texts[result.id] = text
        for unit in _sponsored_units(envelope, ad_brand, ad_competitors):
            counts["sponsored_units"] += 1
            session.add(SponsoredUnit(result_id=result.id, tenant_id=run.tenant_id, **unit))
        for detected in detect_mentions(text, brand_name, brand_aliases, competitor_specs):
            counts["mentions"] += 1
            session.add(
                Mention(
                    result_id=result.id,
                    tenant_id=run.tenant_id,
                    entity_type=detected.entity_type,
                    entity_name=detected.entity_name,
                    competitor_id=detected.competitor_id,
                    position=detected.position,
                    rank=detected.rank,
                    sentiment=detected.sentiment,
                    context_snippet=detected.context_snippet,
                    detector_version=DETECTOR_VERSION,
                )
            )
        # Accuracy: does this answer state anything the fact sheet contradicts?
        for hit in check_text(text, fact_specs):
            counts["accuracy_findings"] += 1
            session.add(
                AccuracyFinding(
                    result_id=result.id,
                    tenant_id=run.tenant_id,
                    fact_id=hit.fact_id,
                    category=hit.category,
                    severity=hit.severity,
                    subject=hit.subject,
                    expected=hit.expected,
                    stated=hit.stated,
                    snippet=hit.snippet,
                    detail=hit.detail,
                    detector_version=ACCURACY_VERSION,
                )
            )

    # Mentions on the measurement-only answers too: the forced-search
    # diagnostic (named when it searches), the unforced probe of runs before
    # 2027 and the no-search twin (what the model knows). Every score reads
    # search answers only, so these feed their own numbers without touching
    # the headline.
    other_texts: dict[int, str] = {}
    for result in results:
        if result.status != ResultStatus.ok or result.id is None or result.variant not in (
            ResultVariant.natural, ResultVariant.forced, ResultVariant.nosearch
        ):
            continue
        envelope = _envelope(result, session)
        other_texts[result.id] = envelope.get("parsed_text", "")
        if result.variant in (ResultVariant.natural, ResultVariant.forced):
            _backfill_fanout(result, envelope)
        for detected in detect_mentions(other_texts[result.id], brand_name, brand_aliases,
                                        competitor_specs):
            counts["mentions"] += 1
            session.add(Mention(
                result_id=result.id, tenant_id=run.tenant_id,
                entity_type=detected.entity_type, entity_name=detected.entity_name,
                competitor_id=detected.competitor_id, position=detected.position,
                rank=detected.rank, sentiment=detected.sentiment,
                context_snippet=detected.context_snippet, detector_version=DETECTOR_VERSION,
            ))

    # The answer reader: who each answer recommends, lists or warns against,
    # and the names it presents that are not tracked (the whitespace screen).
    # Governed utility-LLM pass; opt-in, cost-bounded, and a hard no-op for
    # tenants that haven't enabled it, so existing tenants are untouched.
    counts["untracked_mentions"] = _read_answers(
        session, run, tenant, search_results, texts,
        (brand_name, list(brand_aliases)),
        [(cname, list(caliases)) for _cid, cname, caliases in competitor_specs],
    )

    # Citation categorization (all variants — cheap and harmless). Bucket by
    # result_id in the same pass so the twin/AIO loops below can index in memory
    # instead of issuing one SELECT per result (§audit low, N+1).
    citations_by_result: dict[int, list[Citation]] = defaultdict(list)
    if result_ids:
        for citation in session.exec(
            select(Citation).where(Citation.result_id.in_(result_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            citation.source_category = categorize_domain(
                citation.domain, brand_domains, competitor_domains
            )
            session.add(citation)
            citations_by_result[citation.result_id].append(citation)
            counts["citations_categorized"] += 1

    # Query classification from the observed search rate (classify.py). For
    # every (question, engine) this run asked through an API, count the
    # engine's answers to that question over the window and how many of them
    # ran a search. Only API engines report their searches per answer; a
    # browser capture or a Google results page carries no such count, so those
    # surfaces get no row here. The no-search twin takes no part in the label:
    # where one exists its token divergence is stored for reference only.
    api_results = [r for r in search_results if r.mode == RunMode.A]
    for (query_text, surface), tally in _search_rates(session, run.tenant_id, api_results).items():
        newest = max((r for r in api_results
                      if r.query_text == query_text and r.surface == surface),
                     key=lambda r: r.id or 0)
        signals = WebSearchSignals(searched=tally[0], answers=tally[1])
        bucket = classify_web_search_likelihood(signals)
        stored: dict = {"searched": signals.searched, "answers": signals.answers,
                        "window_days": SEARCH_RATE_WINDOW_DAYS}
        if signals.rate is not None:
            stored["search_rate"] = signals.rate
        nosearch = next((n for (q, _p, s), n in nosearch_by_key.items()
                         if q == query_text and s == surface), None)
        twin = next((r for r in api_results
                     if nosearch is not None and r.query_text == query_text
                     and r.surface == surface and r.persona_name == nosearch.persona_name),
                    None)
        if nosearch is not None and twin is not None and twin.id is not None:
            stored["divergence"] = compute_divergence(
                texts.get(twin.id, ""),
                other_texts.get(nosearch.id or -1) or _response_text(nosearch, session))
        existing = session.exec(
            select(QueryClassification).where(
                QueryClassification.tenant_id == run.tenant_id,
                QueryClassification.query_text == query_text,
                QueryClassification.surface == surface,
            )
        ).first()
        if existing is None:
            existing = QueryClassification(
                tenant_id=run.tenant_id, query_text=query_text, surface=surface,
                web_search_likelihood=bucket,
            )
        existing.query_id = newest.query_id
        existing.web_search_likelihood = bucket
        existing.signals = stored
        existing.classifier_version = CLASSIFIER_VERSION
        existing.run_id = run.id
        existing.updated_at = utcnow()
        session.add(existing)
        counts["classified_queries"] += 1

    # Google AIO dimension (§5.2) — orthogonal to web-search-likelihood.
    # Each captured SERP classifies onto the query's classification row(s);
    # queries with no row yet get one keyed to the google_aio surface.
    #
    # A multi-location run captures the same query's SERP once per location, but
    # QueryClassification is keyed per (query, surface), not per location — so
    # classify ONE representative capture per query (§audit worker-4). Without
    # this, each location's capture overwrites the previous one (last-location-
    # wins) and aio_classified is inflated N×. Representative = the tenant's
    # default-location capture when present, else the earliest by id.
    aio_reps: dict[str, Result] = {}
    for result in search_results:
        if result.surface != SurfaceCode.google_aio or not result.raw_uri:
            continue
        current = aio_reps.get(result.query_text)
        if current is None:
            aio_reps[result.query_text] = result
            continue
        prefer_new = (result.location_label == "" and current.location_label != "") or (
            (result.location_label == "") == (current.location_label == "")
            and (result.id or 0) < (current.id or 0)
        )
        if prefer_new:
            aio_reps[result.query_text] = result

    for result in aio_reps.values():
        envelope = read_raw_envelope(result.raw_uri, session=session) or {}
        summary_dict = (envelope.get("response") or {}).get("aio_summary") or {}
        summary = (
            AIOCaptureSummary(**summary_dict) if summary_dict else AIOCaptureSummary(ran=False)
        )
        assert result.id is not None
        cited_urls = [c.url for c in citations_by_result.get(result.id, ())]
        signal = classify_aio_capture(summary, cited_urls)
        rows = list(
            session.exec(
                select(QueryClassification).where(
                    QueryClassification.tenant_id == run.tenant_id,
                    QueryClassification.query_text == result.query_text,
                )
            ).all()
        )
        if not rows:
            rows = [
                QueryClassification(
                    tenant_id=run.tenant_id,
                    query_id=result.query_id,
                    query_text=result.query_text,
                    surface=SurfaceCode.google_aio,
                    web_search_likelihood="",
                )
            ]
        for row in rows:
            row.google_aio_triggered = signal.triggered
            row.google_aio_confidence = signal.confidence
            row.google_aio_source_type = str(signal.source_type)
            row.google_aio_signals = {
                "cited_urls": signal.cited_urls,
                "cited_domains": signal.cited_domains,
                "classifier_version": signal.classifier_version,
                "aio_position_index": summary.aio_position_index,
                "aio_text_len": summary.aio_text_len,
                "expanded": summary.expanded,
                "organic_count": summary.organic_count,
                # Where the brand ranks on Google for the question (the
                # retrieval check in api/retrieval_service.py).
                **({"organic_urls": summary.organic_urls}
                   if summary.organic_urls is not None else {}),
            }
            row.run_id = run.id
            row.updated_at = utcnow()
            session.add(row)
        counts["aio_classified"] = counts.get("aio_classified", 0) + 1

    # Fan-out shards (§FANOUT_SCORECARD M25b): harvest this run's sub-queries so
    # the scorecard is longitudinal and the worker can re-probe the top ones.
    from api.config import get_settings
    from api.fanout_service import harvest_shards

    shard_count = harvest_shards(
        session, run, search_results, ttl_days=get_settings().fanout_reprobe_ttl_days
    )
    if shard_count:
        counts["fanout_shards"] = shard_count

    session.commit()
    rollup_day(session, run.tenant_id, _run_day(run), include_run_id=run.id)

    # §6.4 recommendation matrix, regenerated from the fresh state.
    from api.recommendations_service import generate_recommendations

    tenant_obj = session.get(Tenant, run.tenant_id)
    assert tenant_obj is not None
    counts["recommendations"] = generate_recommendations(session, tenant_obj)

    # Every logged or detected fix gets its outcome stored against this run's
    # answers (api.proof_service.refresh_outcomes). A failure here must not
    # cost the run its processing.
    try:
        from api.proof_service import refresh_outcomes

        with session.begin_nested():
            written = refresh_outcomes(session, run.tenant_id)
        if written:
            counts["fix_outcomes"] = written
        session.commit()
    except Exception:  # noqa: BLE001
        log.exception("processing: fix outcomes failed")
    return counts


def _run_day(run: Run) -> str:
    stamp = run.finished_at or run.started_at or datetime.now(UTC)
    return stamp.date().isoformat()


def rollup_day(
    session: Session, tenant_id: int, day: str, include_run_id: int | None = None
) -> int:
    """Recompute visibility_daily for every (surface, segment) group of the
    tenant's search-variant results finished on `day` — across all of that
    day's runs, so repeated runs don't double-count."""
    # Prefilter in SQL to runs plausibly on `day` instead of scanning the
    # tenant's entire run history every rollup (§audit low). A run whose
    # _run_day == day either finished on that day (finished_at in the window) or
    # has no finished_at (fallback to started_at/now) — so this is a safe
    # superset; the exact _run_day check below refines it.
    day_start = datetime.fromisoformat(day).replace(tzinfo=UTC)
    day_end = day_start + timedelta(days=1)
    candidate_runs = session.exec(
        select(Run).where(
            Run.tenant_id == tenant_id,
            or_(
                col(Run.finished_at).is_(None),
                and_(col(Run.finished_at) >= day_start, col(Run.finished_at) < day_end),
            ),
        )
    ).all()
    # Only runs whose processing has produced mentions: finished runs, minus
    # any whose processing failed. A run still in Mode B (or stranded
    # "running") has results but no mentions yet, and would read as "brand not
    # mentioned". `include_run_id` is the run being processed right now.
    runs_of_day = [
        r
        for r in candidate_runs
        if _run_day(r) == day
        and r.id is not None
        and (
            r.id == include_run_id
            or (
                r.status in (RunStatus.complete, RunStatus.capped)
                and not (r.error or "").startswith("processing failed")
            )
        )
    ]
    run_ids = [r.id for r in runs_of_day]
    session.exec(
        delete(VisibilityDaily).where(  # pyright: ignore[reportCallIssue]
            VisibilityDaily.tenant_id == tenant_id,  # pyright: ignore[reportArgumentType]
            VisibilityDaily.date == day,  # pyright: ignore[reportArgumentType]
        )
    )
    if not run_ids:
        session.commit()
        return 0

    # visibility_daily is the competitive-visibility layer, so branded queries
    # (the brand always appears) are excluded — they'd inflate the score and
    # share of voice. They're measured in the Brand-knowledge layer instead.
    # Agent prompts are their own category (Agent picks) and are left out too.
    from api.dashboards.common import _off_score_query_texts

    branded = _off_score_query_texts(session, tenant_id)
    results = [
        r
        for r in session.exec(
            select(Result).where(Result.run_id.in_(run_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all()
        if r.variant == ResultVariant.search
        and r.status == ResultStatus.ok
        and r.query_text not in branded
    ]
    competitors = list(
        session.exec(select(Competitor).where(Competitor.tenant_id == tenant_id)).all()
    )
    result_ids = [r.id for r in results if r.id is not None]
    mentions_by_result: dict[int, list[Mention]] = defaultdict(list)
    citations_by_result: dict[int, list[Citation]] = defaultdict(list)
    if result_ids:
        for m in session.exec(
            select(Mention).where(Mention.result_id.in_(result_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            mentions_by_result[m.result_id].append(m)
        for c in session.exec(
            select(Citation).where(Citation.result_id.in_(result_ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            citations_by_result[c.result_id].append(c)

    # Keyed by (surface, segment, location) so a multi-location tenant keeps a
    # per-location score instead of blending all locations into one (§audit
    # worker-8). Mode A results carry location_label "" — their grouping is
    # unchanged.
    groups: dict[tuple[SurfaceCode, str, str], list[Result]] = defaultdict(list)
    for r in results:
        groups[(r.surface, r.persona_segment, r.location_label)].append(r)

    brand_profile = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant_id)
    ).first()
    tenant = session.get(Tenant, tenant_id)
    assert tenant is not None
    brand_name = brand_profile.brand_name if brand_profile else tenant.name
    brand_domains = brand_profile.domains if brand_profile else []

    def entity_signals(
        group: list[Result],
        name: str,
        owned_domains: list[str],
        *,
        is_brand: bool,
    ) -> list[ResultSignals]:
        def matches(m: Mention) -> bool:
            # There is exactly one brand, so match it by type: a renamed brand
            # must not zero out mentions stored under the old name. Competitors
            # match by name (their ids change on every config re-import).
            if is_brand:
                return m.entity_type == "brand"
            return m.entity_type != "brand" and m.entity_name == name

        signals = []
        for r in group:
            assert r.id is not None
            mention = next((m for m in mentions_by_result[r.id] if matches(m)), None)
            cited = any(
                domain_is_owned(c.domain, owned_domains) for c in citations_by_result[r.id]
            )
            signals.append(
                ResultSignals(mention_rank=mention.rank if mention else None, cited=cited)
            )
        return signals

    rows = 0
    for (surface, segment, location_label), group in sorted(groups.items()):
        brand_score = score_entity(entity_signals(group, brand_name, brand_domains, is_brand=True))
        competitor_scores = {
            c.name: score_entity(entity_signals(group, c.name, c.domains, is_brand=False)).score
            for c in competitors
        }
        session.add(
            VisibilityDaily(
                tenant_id=tenant_id,
                date=day,
                surface=surface,
                persona_segment=segment,
                location_label=location_label,
                brand_score=brand_score.score,
                competitor_scores=competitor_scores,
                extras={
                    "mention_rate": brand_score.mention_rate,
                    "citation_rate": brand_score.citation_rate,
                    "result_count": brand_score.result_count,
                },
                scorer_version=SCORER_VERSION,
            )
        )
        rows += 1
    session.commit()
    return rows


def reprocess_tenant_job(tenant_id: int) -> dict[str, int]:
    """Re-run processing over every completed run of a tenant, oldest first
    (RQ entry point). Applies detector and parser upgrades, such as newly read
    fan-out searches, to history without paying for new answers."""
    from api.db import get_engine

    done = failed = 0
    with Session(get_engine()) as session:
        run_ids = [r.id for r in session.exec(
            select(Run).where(Run.tenant_id == tenant_id, Run.status == RunStatus.complete)
            .order_by(col(Run.id))
        ).all()]
        for run_id in run_ids:
            run = session.get(Run, run_id)
            if run is None:
                continue
            try:
                run.counts = {**run.counts, **process_run(session, run)}
                session.add(run)
                session.commit()
                done += 1
            except Exception:  # noqa: BLE001 — one bad run must not stop the rest
                session.rollback()
                failed += 1
    return {"reprocessed": done, "failed": failed}
