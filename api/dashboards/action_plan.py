"""Action Plan: contestability, lost citations, the citability diff and briefs."""

import re
from collections import defaultdict
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import urlsplit

from sqlalchemy import not_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, select

from api import evidence
from api.dashboards.common import (
    _as_utc,
    _brand_name,
    _generic_only,
    _latest_results_by_variant,
    _off_score_query_texts,
    _owned_domains,
    _surface_label,
)
from api.dashboards.engines import engine_scorecard
from api.dashboards.fanout import _fanout_by_query
from api.impact import (
    CONTEST_MIN_RUNS,
    CONTEST_OPEN_SCORE,
    CONTEST_SOME_SCORE,
    CONTEST_WINDOW_DAYS,
    DEPENDENCE_UNKNOWN,
    DEPENDENCE_WEIGHT,
    DIFF_MAX_WINNERS,
    DIFF_MIN_WINNERS,
    THIN_PAGE_WORDS,
)
from api.models import (
    Citation,
    Intervention,
    Mention,
    PagePresence,
    Query,
    QueryClassification,
    Result,
    ResultVariant,
)
from api.source_routes import route_for
from engine.audit.presence import FEATURES_VERSION
from engine.processing.citations import domain_is_owned

# The judgement constants live in api/impact.py; the old names stay importable
# (api/dashboards_service.py re-exports them).
_DEPENDENCE_WEIGHT = DEPENDENCE_WEIGHT
_MAX_DIFF_WINNERS = DIFF_MAX_WINNERS
_THIN_PAGE_WORDS = THIN_PAGE_WORDS

# What the brief shows, per label. The labels themselves are kept as they
# were because api/recommendations_service.py keys its directness on them.
CONTEST_DISPLAY = {
    "winnable now": "still changing",
    "contested": "some change",
    "locked in": "settled",
    "needs history": "needs history",
}
CONTEST_BASIS = (
    "Our reasoning, not a measured effect: where the brands an answer names differ more "
    "from run to run than between repeat samples in one run, the answer looks less "
    "settled, so a new page may have more room. Nothing here shows that it does."
)


def _set_distance(a: frozenset[str], b: frozenset[str]) -> float:
    """Jaccard distance between two sets of named brands: 0 when they are the
    same (or both empty), 1 when they share nothing."""
    union = a | b
    return 1.0 - len(a & b) / len(union) if union else 0.0


def _mean_distance(xs: list[frozenset[str]], ys: list[frozenset[str]] | None = None) -> float:
    """Mean distance over pairs: within `xs` when `ys` is None, else between
    every x and every y."""
    if ys is None:
        pairs = [(a, b) for i, a in enumerate(xs) for b in xs[i + 1:]]
    else:
        pairs = [(a, b) for a in xs for b in ys]
    return sum(_set_distance(a, b) for a, b in pairs) / len(pairs) if pairs else 0.0


def _contestability(session: Session, tenant_id: int, query_texts: set[str]) -> dict[str, dict]:
    """Is the answer to a question still changing? Per query.

    For each question on each engine, on answers with no persona, over the
    last CONTEST_WINDOW_DAYS: how much the set of tracked brands an answer
    names differs BETWEEN consecutive runs, minus how much it differs between
    repeat samples INSIDE one run. Answers vary from sample to sample anyway,
    so only the part beyond that within-run noise counts as the answer
    moving. (The old version counted any difference between two consecutive
    rows, mixing personas, paraphrases and repeat samples, so nearly every
    question read volatile.) That excess, times how much the engine relies on
    live search for the question, is the score.

    A question on an engine needs CONTEST_MIN_RUNS runs and a within-run
    baseline (its own repeat samples, or the engine's across the other
    questions) to count; a question with no such cell is "needs history",
    which ranks neutrally. The score orders the briefs and nudges a play's
    rank; it is our reasoning, not a measured effect (CONTEST_BASIS)."""
    if not query_texts:
        return {}
    # measurement imports this module; import at call time, not module load.
    from api.dashboards.measurement import _no_overview_cond

    since = datetime.now(UTC) - timedelta(days=CONTEST_WINDOW_DAYS)
    conds: list[Any] = [
        Result.tenant_id == tenant_id,
        Result.variant == ResultVariant.search,
        Result.status == "ok",
        col(Result.query_text).in_(query_texts),
        col(Result.created_at) >= since,
        not_(_no_overview_cond()),
    ]
    conds.extend(_generic_only(session, conds)[0])
    named: dict[int, set[str]] = defaultdict(set)
    for rid, name in session.exec(
        select(col(Mention.result_id), col(Mention.entity_name))
        .join(Result, col(Result.id) == col(Mention.result_id))
        .where(*conds)
    ).all():
        named[rid].add(name.lower())
    # (question, engine, segment, location) -> run -> the named sets of its samples.
    # Segment and location are in the key so that a legacy tenant with no
    # generic persona, or several locations, never compares unlike answers.
    cells: dict[tuple[str, str, str, str], dict[int, list[frozenset[str]]]] = defaultdict(
        lambda: defaultdict(list))
    for rid, query_text, surface, segment, location, run_id in session.execute(
        sa_select(col(Result.id), col(Result.query_text), col(Result.surface),
                  col(Result.persona_segment), col(Result.location_label),
                  col(Result.run_id))
        .where(*conds)
    ).all():
        cells[(query_text, str(getattr(surface, "value", surface)), segment, location)][
            run_id].append(frozenset(named.get(rid, set())))

    # Within-run and between-run distance per cell.
    within: dict[tuple[str, str, str, str], float] = {}
    between: dict[tuple[str, str, str, str], float] = {}
    for key, runs in cells.items():
        repeats = [_mean_distance(samples) for samples in runs.values() if len(samples) >= 2]
        if repeats:
            within[key] = sum(repeats) / len(repeats)
        if len(runs) >= CONTEST_MIN_RUNS:
            ordered = [runs[r] for r in sorted(runs)]
            steps = [_mean_distance(a, b) for a, b in zip(ordered, ordered[1:], strict=False)]
            between[key] = sum(steps) / len(steps)
    # An engine's usual within-run distance, for a question with no repeats.
    by_engine: dict[str, list[float]] = defaultdict(list)
    for key, w in within.items():
        by_engine[key[1]].append(w)
    engine_baseline = {s: sum(ws) / len(ws) for s, ws in by_engine.items()}

    dependence_by_query: dict[str, list[float]] = defaultdict(list)
    for c in session.exec(
        select(QueryClassification).where(QueryClassification.tenant_id == tenant_id)
    ).all():
        if c.query_text in query_texts:
            dependence_by_query[c.query_text].append(
                DEPENDENCE_WEIGHT.get(c.web_search_likelihood, DEPENDENCE_UNKNOWN)
            )

    out: dict[str, dict] = {}
    for q in query_texts:
        excess: list[float] = []
        for key, b in between.items():
            if key[0] != q:
                continue
            baseline = within.get(key, engine_baseline.get(key[1]))
            if baseline is None:
                continue  # no repeat samples to compare with: can't tell
            excess.append(max(0.0, b - baseline))
        deps = dependence_by_query.get(q) or [DEPENDENCE_UNKNOWN]
        dependence = sum(deps) / len(deps)
        if not excess:
            out[q] = {"score": None, "label": "needs history",
                      "display": CONTEST_DISPLAY["needs history"],
                      "volatility": None, "dependence": round(dependence, 2),
                      "basis": CONTEST_BASIS}
            continue
        volatility = sum(excess) / len(excess)
        score = round(100 * volatility * dependence)
        label = ("winnable now" if score >= CONTEST_OPEN_SCORE
                 else "contested" if score >= CONTEST_SOME_SCORE else "locked in")
        out[q] = {"score": score, "label": label, "display": CONTEST_DISPLAY[label],
                  "volatility": round(volatility, 2), "dependence": round(dependence, 2),
                  "basis": CONTEST_BASIS}
    return out


def _page_url(url: str, owned: list[str]) -> str | None:
    """The brand page a citation points at, normalized so tracking variants
    (?utm_source=chatgpt.com, #fragments, trailing slashes) count as one page.
    None when the link's own host isn't a brand domain: engines like Gemini
    cite through redirect URLs labelled with the brand's domain, which can't
    be refreshed or diffed as pages."""
    parts = urlsplit(url or "")
    host = (parts.hostname or "").lower()
    if not host or not domain_is_owned(host, owned):
        return None
    path = parts.path.rstrip("/") or "/"
    # One page however it was linked: http/https and www. variants collapse.
    return f"https://{host.removeprefix('www.')}{path}"


def _lost_citations(session: Session, tenant_id: int) -> dict:
    """Lost-Citation Radar (§focus-group #4): run-over-run diff of the brand's
    OWN cited pages. Losing a citation is the earliest actionable decay signal,
    and the proven fix is cheap — refresh the page's dates, stats, and examples.
    Compares the last two runs that produced brand-page citations."""
    # The last two runs that measured anything (competitive queries), whether
    # or not they produced brand citations: a run that lost EVERY brand
    # citation is exactly the one this radar exists to catch.
    branded = _off_score_query_texts(session, tenant_id)
    owned = _owned_domains(session, tenant_id)
    base: list[Any] = [
        Result.tenant_id == tenant_id,
        Result.variant == ResultVariant.search,
        Result.status == "ok",
    ]
    if branded:
        base.append(col(Result.query_text).not_in(branded))
    # Only the last two measured runs matter; don't load the whole history.
    last_two = session.exec(
        select(col(Result.run_id)).where(*base)
        .group_by(col(Result.run_id)).order_by(col(Result.run_id).desc()).limit(2)
    ).all()
    result_ctx: dict[int, tuple[int, str]] = {}
    measured: dict[int, set[str]] = defaultdict(set)
    if last_two:
        for rid, run_id, query_text in session.exec(
            select(col(Result.id), col(Result.run_id), col(Result.query_text)).where(
                *base, col(Result.run_id).in_(last_two)
            )
        ).all():
            if rid is None:
                continue
            result_ctx[rid] = (run_id, query_text)
            measured[run_id].add(query_text)
    by_run: dict[int, set[tuple[str, str]]] = defaultdict(set)
    domain_of: dict[str, str] = {}
    for c in session.exec(
        select(Citation).where(
            Citation.tenant_id == tenant_id,
            Citation.source_category == "brand",
            col(Citation.result_id).in_(list(result_ctx) or [-1]),
        )
    ).all():
        ctx = result_ctx.get(c.result_id)
        if ctx is None:
            continue
        url = _page_url(c.url, owned)
        if url is None:
            continue  # a redirect wrapper (e.g. Gemini grounding), not a brand page
        run_id, query_text = ctx
        by_run[run_id].add((url, query_text))
        domain_of[url] = c.domain

    run_ids = sorted(measured)
    if len(run_ids) < 2:
        latest = by_run[run_ids[-1]] if run_ids else set()
        return {"ready": False, "lost": [], "held": len(latest), "gained": 0,
                "latest_cited": sorted({url for url, _q in latest})}
    prev_id, latest_id = run_ids[-2], run_ids[-1]
    # Compare only queries BOTH runs measured, so a partial run doesn't
    # report everything it skipped as "lost".
    shared = measured[prev_id] & measured[latest_id]
    prev_set = {pair for pair in by_run[prev_id] if pair[1] in shared}
    latest_set = {pair for pair in by_run[latest_id] if pair[1] in shared}
    lost_pairs = prev_set - latest_set
    latest_urls: dict[str, int] = defaultdict(int)
    for url, _q in latest_set:
        latest_urls[url] += 1

    lost_by_url: dict[str, list[str]] = defaultdict(list)
    for url, query in sorted(lost_pairs):
        lost_by_url[url].append(query)
    return {
        "ready": True,
        # Every brand page the latest run cited (any query): a lost page only
        # counts as won back once it shows up here again.
        "latest_cited": sorted({url for url, _q in by_run[latest_id]}),
        "lost": [
            {"url": url, "domain": domain_of.get(url, ""), "queries": queries,
             "still_cited_on": latest_urls.get(url, 0)}
            for url, queries in sorted(lost_by_url.items(), key=lambda kv: -len(kv[1]))
        ],
        "held": len(prev_set & latest_set),
        "gained": len(latest_set - prev_set),
    }


# Which evidence claim (api/evidence.py) each comparison rests on. A gap is
# presented as a step only when its claim rests on a controlled test that
# someone here has read; every other difference is an observation.
_GAP_CLAIM = {
    "price": "relevance",
    "updated_date": "fresh",
    "latest_year": "fresh",
    "rating": "reviews",
    "statistics": "extractable",
    "sources": "extractable",
}


def _controlled(gap: str) -> bool:
    """Does this kind of gap have controlled evidence behind it? Decided by
    the registry's own rule, so a grade that changes there changes this."""
    key = _GAP_CLAIM.get(gap)
    return (key is not None and evidence.CLAIMS[key].basis == "controlled"
            and evidence.grade(key) in ("strong", "moderate"))


def _citability_diff(
    winners: list[PagePresence], your_page: PagePresence | None
) -> dict:
    """Citability fingerprint diff (§focus-group #3): what the cited pages
    share, and where your page differs.

    Two lists come back. `gaps` are steps: differences on levers a controlled
    test supports (a stated price, a recent date, a rating, checkable figures
    and sources; api/evidence.py decides). `observations` are differences
    with no controlled evidence (a short answer under a heading, the answer
    near the top, quotations, sales language, markup, tables, a thin page):
    shown as what we saw, never as something to do.

    "Cited pages do X" needs DIFF_MIN_WINNERS cited pages on record and more
    than half of them doing it. One or two pages are anecdotes: with fewer,
    `pattern_ready` is False and nothing is compared."""
    if not winners:
        return {"ready": False}
    pattern_ready = len(winners) >= DIFF_MIN_WINNERS
    # The counting detectors changed (engine/audit/presence.FEATURES_VERSION).
    # A page read by the old ones counts years as figures and fonts as
    # sources, so counts are compared only when every page was read by the
    # current ones; until the next crawl those comparisons are skipped.
    counts_comparable = all(
        (p.features or {}).get("features_version") == FEATURES_VERSION
        for p in ([*winners, your_page] if your_page is not None else winners))

    def common(key: str) -> bool:
        return sum(1 for w in winners if (w.features or {}).get(key)) * 2 > len(winners)

    def median(key: str) -> int:
        vals = sorted((w.features or {}).get(key, 0) for w in winners)
        return vals[len(vals) // 2]

    spec = {
        # Explicit facts (strongest controlled evidence).
        "has_price": common("has_price"),
        "has_updated_date": common("has_updated_date"),
        "has_rating": common("has_rating"),
        "latest_year": median("latest_year"),
        # Evidence density.
        "statistic_count": median("statistic_count"),
        "word_count": median("word_count"),
        # Second-order formatting.
        "has_answer_capsule": common("has_answer_capsule"),
        "front_loaded": common("front_loaded"),
        "quotations": common("quotation_count"),
        "citation_count": median("citation_count"),
        "promotional_tone_score": median("promotional_tone_score"),
        # Hygiene (entity legibility, not citation levers).
        "json_ld": common("json_ld"),
        "faq_schema": common("faq_schema"),
        "has_tables": common("has_tables"),
        "recent_year_mentions": median("recent_year_mentions"),
    }

    gaps: list[str] = []
    observations: list[str] = []

    def add(kind: str, text: str) -> None:
        (gaps if _controlled(kind) else observations).append(text)

    note = ""
    if not pattern_ready:
        n = len(winners)
        note = (f"Only {n} cited page{'s' if n != 1 else ''} for this question "
                f"{'have' if n != 1 else 'has'} been read, too few to say what cited pages "
                f"share (we wait for {DIFF_MIN_WINNERS}).")
    if your_page is None:
        gaps.append(
            "None of your pages is cited for this question. Make sure one page answers it "
            "and the sub-questions engines search for it (see the brief)"
            + ("; if none does, build one with the facts the cited pages state, listed below"
               if pattern_ready else "")
        )
    else:
        yf = your_page.features or {}
        if pattern_ready:
            # 1. Explicit facts.
            if spec["has_price"] and not yf.get("has_price"):
                add("price",
                    "Winning pages state prices outright; yours doesn't. Put current plan "
                    "prices on the page as text (explicit prices raised citation odds in a "
                    "May 2026 controlled study, arXiv 2605.25517)")
            if spec["has_updated_date"] and not yf.get("has_updated_date"):
                add("updated_date",
                    "Winning pages show when they were last updated; yours doesn't. Add a "
                    "visible 'Updated <month year>' plus dateModified, and keep it honest "
                    "(recent dates raised citation odds in the same study)")
            your_year = yf.get("latest_year", 0)
            if spec["latest_year"] and your_year and your_year < spec["latest_year"]:
                add("latest_year",
                    f"Winning pages cite {spec['latest_year']} facts; your newest is "
                    f"{your_year}. Refresh the numbers, examples and dates (a recent date "
                    f"helped pages get cited in the same controlled study)")
            if spec["has_rating"] and not yf.get("has_rating"):
                add("rating",
                    "Winning pages show ratings or review scores; yours doesn't. Show your "
                    "real review rating and where it comes from (a small rating gap changed "
                    "which brand AI recommended in a June 2026 controlled test, arXiv "
                    "2606.17443)")
            # 2. Evidence density.
            if counts_comparable and spec["statistic_count"] >= 5 and yf.get(
                "statistic_count", 0
            ) < max(3, spec["statistic_count"] // 2):
                add("statistics",
                    f"Winning pages carry ~{spec['statistic_count']} statistics/data points; "
                    f"yours has {yf.get('statistic_count', 0)}. Add specific figures a reader "
                    f"can check (moderate evidence across controlled studies, 2026 survey, "
                    f"arXiv 2607.14035)")
            if counts_comparable and spec["citation_count"] >= 3 and yf.get(
                "citation_count", 0
            ) < max(2, spec["citation_count"] // 2):
                add("sources",
                    f"Winning pages cite ~{spec['citation_count']} outside sources; yours "
                    f"cites {yf.get('citation_count', 0)}. Link the sources behind your claims")
            # 3. Formatting and hygiene: no controlled evidence, so observations.
            if spec["has_answer_capsule"] and not yf.get("has_answer_capsule"):
                add("answer_capsule",
                    "Winning pages put a short direct answer under the first heading (an "
                    "answer capsule); yours doesn't. Practitioner evidence, not a controlled "
                    "result: it may help once engines already find the page")
            if counts_comparable and spec["front_loaded"] and not yf.get("front_loaded"):
                add("front_loaded",
                    "Winning pages put figures near the top; yours has them further down. "
                    "Not tested: layout-only changes did almost nothing in the controlled "
                    "study")
            if spec["quotations"] and not yf.get("quotation_count"):
                add("quotations",
                    "Winning pages quote named sources; yours has no quotations. Tested in "
                    "lab studies only, not shown on live engines")
            if counts_comparable and yf.get("promotional_tone_score", 0) > max(
                6.0, spec["promotional_tone_score"] * 2
            ):
                add("promo",
                    "Your page uses more sales phrases than the cited pages. An answer "
                    "repeats sentences it can state as fact (our reasoning; not tested "
                    "directly)")
            if spec["json_ld"] and not yf.get("json_ld"):
                add("json_ld",
                    "Winning pages carry JSON-LD structured data; yours doesn't. It helps "
                    "engines identify the brand, though it hasn't been shown to raise "
                    "citations")
            if spec["has_tables"] and not yf.get("has_tables"):
                add("tables", "Winning pages use comparison tables; yours has none")
        # Length is not a lever (formatting and length changes did little in the
        # controlled study, arXiv 2605.25517). Only a page too short to cover
        # anything gets a coverage note, whatever the cited pages look like.
        if yf.get("word_count", 0) < THIN_PAGE_WORDS:
            add("thin",
                f"This page is under {THIN_PAGE_WORDS} words, which leaves little room to "
                "answer the sub-questions engines search for. Cover them, don't pad")
        if pattern_ready and not gaps:
            gaps.append(
                "Your page has what the winning pages have on the tested factors (price, "
                "date, rating, figures, sources). The gap is more likely whether engines "
                "find it (cover the sub-questions they search) or proof on other sites "
                "(reviews, mentions)"
            )

    return {
        "ready": True,
        "pattern_ready": pattern_ready,
        "counts_comparable": counts_comparable,
        "note": note,
        "winners": [w.url for w in winners],
        "spec": spec,
        "your_page": (
            {"url": your_page.url, "features": your_page.features} if your_page else None
        ),
        "gaps": gaps,
        "observations": observations,
    }


def action_plan(session: Session, tenant_id: int) -> dict:
    """The actionable layer (panel #1 + #4): a citation-gap target list — the
    third-party sources that cite rivals in this vertical but not you — and a
    ready-to-work content brief per gap query. Pure reads; briefs are assembled
    from measured data, no LLM spend."""
    brand_name = _brand_name(session, tenant_id)
    owned = _owned_domains(session, tenant_id)

    # Latest search result per (query, surface) and its mention context.
    # Competitive only: branded answers cite the brand's own site and would
    # make targets look "already citing you".
    search = _latest_results_by_variant(
        session, tenant_id, ResultVariant.search, scope="competitive"
    )
    fanout_by_query = _fanout_by_query(search)
    results_by_id = {r.id: r for r in search.values() if r.id is not None}
    ids = list(results_by_id)
    brand_ids: set[int] = set()
    comps_by_result: dict[int, set[str]] = defaultdict(set)
    if ids:
        for m in session.exec(
            select(Mention).where(Mention.result_id.in_(ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            if m.entity_type == "brand":
                brand_ids.add(m.result_id)
            else:
                comps_by_result[m.result_id].add(m.entity_name)

    # Aggregate third-party ("other") citation domains across those results.
    domain_stats: dict[str, dict] = {}
    per_query_targets: dict[str, dict[str, set[str]]] = defaultdict(lambda: defaultdict(set))
    # Per-query cited URLs for the citability diff: the winning third-party
    # pages on each query, and the brand's own cited page (if any).
    winning_urls_by_query: dict[str, dict[str, int]] = defaultdict(lambda: defaultdict(int))
    brand_urls_by_query: dict[str, list[str]] = defaultdict(list)
    if ids:
        for c in session.exec(
            select(Citation).where(Citation.result_id.in_(ids))  # pyright: ignore[reportAttributeAccessIssue]
        ).all():
            result = results_by_id.get(c.result_id)
            if result is None:
                continue
            if c.source_category == "brand":
                if c.url not in brand_urls_by_query[result.query_text]:
                    brand_urls_by_query[result.query_text].append(c.url)
                continue
            if c.source_category != "other" or domain_is_owned(c.domain, owned):
                continue  # skip rivals' own sites; keep pitchable third parties
            winning_urls_by_query[result.query_text][c.url] += 1
            comps = comps_by_result.get(c.result_id, set())
            brand_here = c.result_id in brand_ids
            entry = domain_stats.setdefault(
                c.domain,
                {"domain": c.domain, "citations": 0, "queries": set(), "surfaces": set(),
                 "competitor_assoc": 0, "brand_assoc": 0, "example_url": c.url},
            )
            entry["citations"] += 1
            entry["queries"].add(result.query_text)
            entry["surfaces"].add(str(result.surface))
            if comps:
                entry["competitor_assoc"] += 1
            if brand_here:
                entry["brand_assoc"] += 1
            # Per-query targets: sources cited where you're absent but a rival is present.
            if not brand_here and comps:
                per_query_targets[result.query_text][c.domain] |= comps

    targets = [
        {
            "domain": d["domain"],
            "citations": d["citations"],
            "queries": len(d["queries"]),
            "surfaces": sorted(d["surfaces"]),
            "competitor_assoc": d["competitor_assoc"],
            "already_citing_you": d["brand_assoc"] > 0,
            "brand_assoc": d["brand_assoc"],
            "example_url": d["example_url"],
            # What kind of page it is and the realistic route onto it.
            **route_for(d["domain"], d["example_url"]),
        }
        # Prime targets first: cite rivals, don't yet cite you.
        for d in sorted(
            domain_stats.values(),
            key=lambda d: (d["brand_assoc"] == 0, d["competitor_assoc"], d["citations"]),
            reverse=True,
        )
    ][:25]

    # Content briefs for each gap query, using the scorecard's diagnosis.
    card = engine_scorecard(session, tenant_id)
    queries = list(session.exec(select(Query).where(Query.tenant_id == tenant_id)).all())
    by_corpus: dict[str, list[str]] = defaultdict(list)
    for q in queries:
        if q.active:
            by_corpus[q.corpus_tag].append(q.text)
    corpus_of = {q.text: q.corpus_tag for q in queries}

    briefs = []
    for row in card["matrix"]:
        dtype = row["diagnosis"]["type"]
        if dtype not in ("content_gap", "knowledge_gap"):
            continue
        cells = row["cells"]
        engines_missing = [_surface_label(s) for s, c in cells.items() if c["state"] != "brand"]
        competitors_winning = sorted({name for c in cells.values() for name in c["competitors"]})
        q_targets = [
            {"domain": dom, "rivals": sorted(rivals)}
            for dom, rivals in sorted(
                per_query_targets.get(row["query"], {}).items(),
                key=lambda kv: -len(kv[1]),
            )
        ][:5]
        # Prefer the real fan-out the engines issued for this prompt (§AEO M1);
        # fall back to the same-corpus heuristic when none was observed.
        observed = fanout_by_query.get(row["query"], [])
        heuristic = [t for t in by_corpus.get(corpus_of.get(row["query"], ""), [])
                     if t != row["query"]][:6]
        subtopics = (observed[:8] if observed else heuristic)
        briefs.append({
            "query_id": row["id"],
            "query": row["query"],
            "corpus_tag": row["corpus_tag"],
            "diagnosis": row["diagnosis"],
            "engines_missing": engines_missing,
            "competitors_winning": competitors_winning,
            "target_sources": q_targets,
            "subtopics": subtopics,
            "subtopics_source": "observed" if observed else "heuristic",
            "outline": _brief_outline(row["query"], brand_name, competitors_winning, subtopics),
            "spam_risk": _spam_risk(row["query"]),
        })

    # Citability diff per brief: your page vs the crawled winning pages.
    crawled = {
        row.url: row
        for row in session.exec(
            select(PagePresence).where(
                PagePresence.tenant_id == tenant_id, PagePresence.status == "ok"
            )
        ).all()
    }
    for b in briefs:
        ranked_winners = sorted(
            winning_urls_by_query.get(b["query"], {}).items(), key=lambda kv: -kv[1]
        )
        winners = [crawled[u] for u, _n in ranked_winners if u in crawled][:_MAX_DIFF_WINNERS]
        your_page = next(
            (crawled[u] for u in brand_urls_by_query.get(b["query"], []) if u in crawled),
            None,
        )
        b["citability"] = _citability_diff(winners, your_page)

    # Shipped-state per brief (intervention ledger).
    # Newest ship per query wins (a query can have several interventions).
    shipped_by_query = {
        i.query_text: i
        for i in session.exec(
            select(Intervention)
            .where(Intervention.tenant_id == tenant_id)
            .order_by(Intervention.shipped_at)  # pyright: ignore[reportArgumentType]
        ).all()
    }
    for b in briefs:
        item = shipped_by_query.get(b["query"])
        b["intervention"] = (
            {"id": item.id, "shipped_at": _as_utc(item.shipped_at).date().isoformat(),
             "url": item.url}
            if item is not None
            else None
        )

    # Contestability ranking: spend effort where the answer is still in play.
    scores = _contestability(session, tenant_id, {b["query"] for b in briefs})
    for b in briefs:
        b["contestability"] = scores.get(
            b["query"],
            {"score": None, "label": "needs history",
             "display": CONTEST_DISPLAY["needs history"], "volatility": None,
             "dependence": DEPENDENCE_UNKNOWN, "basis": CONTEST_BASIS},
        )
    briefs.sort(
        key=lambda b: (
            b["contestability"]["score"] is None,
            -(b["contestability"]["score"] or 0),
        )
    )
    strike_zone = dict.fromkeys(CONTEST_DISPLAY.values(), 0)
    for b in briefs:
        strike_zone[b["contestability"]["display"]] += 1

    return {
        "brand_name": brand_name,
        "targets": targets,
        "briefs": briefs,
        "strike_zone": strike_zone,
        "protect": _lost_citations(session, tenant_id),
        "summary": {
            "target_domains": len(targets),
            "briefs": len(briefs),
            **card["diagnosis_summary"],
        },
    }


# Queries whose natural self-published answer is a self-ranked list: "best X",
# "top 10 X", "cheapest X", "X alternatives", with or without a count or year.
# Google says its spam policies apply to attempts to manipulate generative AI
# responses (clarified 15 May 2026). No update has been tied to these formats,
# so the note states the policy and our reasoning, nothing more. Comparison
# questions ("X vs Y") are not in this set: the brief
# itself asks for an honest comparison table. For the listed forms the safe
# play is earned placement on third-party lists, not publishing your own
# ranking.
_LISTICLE_RE = re.compile(
    r"\b(?:(?:top|best)\s+\d+|best|top|cheapest|alternatives?)\b",
    re.IGNORECASE,
)


def _spam_risk(query: str) -> dict | None:
    if not _LISTICLE_RE.search(query):
        return None
    return {
        "level": "high",
        "note": (
            "Don't answer this with your own ranked 'best X' list or an "
            "'alternatives' page. Google clarified on May 15, 2026 that its spam policies "
            "apply to attempts to manipulate AI answers. Self-ranked 'best of' lists "
            "and scaled 'alternatives' pages are the formats most open to that reading "
            "(our judgement; no study measures it). Earn a place "
            "on the third-party pages engines already cite (target sources), and "
            "publish an honest comparison that says where competitors fit better."
        ),
    }


def _brief_outline(
    query: str, brand: str, competitors: list[str], subtopics: list[str]
) -> list[str]:
    """A content outline in 2026 evidence order: answer the query and the
    sub-questions engines actually search (retrieval first), state hard facts
    explicitly, back them with evidence, then keep it fresh. Deterministic
    scaffolding, not prose."""
    outline = [
        f"H1 + first 100 words: a direct, factual answer to “{query}”",
    ]
    for sub in subtopics[:4]:
        outline.append(f"H2: {sub[0].upper() + sub[1:]} (a sub-question engines search)")
    outline.append(
        f"H2: The facts, stated plainly: {brand}'s current prices, plans, limits and "
        "specs as text (not only in images or behind a click), with the date checked"
    )
    if competitors:
        outline.append(
            f"H2: Honest comparison table vs {', '.join(competitors[:3])}: where each "
            f"fits best, including where {brand} isn't the right pick"
        )
    outline.append(
        "H2: Proof: your real review rating and source, original numbers or customer "
        "data, and named sources for every claim"
    )
    outline.append(
        "Show a visible 'Updated <month year>' and re-check the facts every quarter; "
        "after each update, request a recrawl (IndexNow for Bing, which feeds Copilot "
        "and, by most accounts, ChatGPT search; URL Inspection in Search Console for "
        "Google; ChatGPT, Perplexity and Claude have no recrawl request)"
    )
    return outline
