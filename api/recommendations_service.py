"""The recommendations playbook: one to-do list built from every signal
EverPresent measures, each play specific to the tenant's own data, sorted
into the area of work it belongs to, and ranked by projected impact.

Areas (api.impact.CATEGORIES), each a different kind of work:
  structure    can AI reach and read the site: blocked bots, noindex, pages
               that error, pages Brave doesn't hold
  content      do the brand's pages answer what buyers ask: one play per
               question (search and Google's AI answer together), the
               sub-searches behind it, lost citations, pages read but never
               cited, primary evidence
  accuracy     is what AI says right: wrong facts in answers, own pages that
               contradict the fact sheet
  third_party  the lists, articles and reference entries AI cites, one play
               per site, with the pages named and what is realistic for each
  reviews      review platforms cited for the brand's questions
  community    threads and videos AI quotes
  positioning  the caveat engines attach when they do name the brand
  platforms    store listings and engine platforms (Meta)
  setup        what would let us measure more; not ranked

Ranking (api.impact): reach x gap x odds. Reach and gap are counted from the
last 28 days of answers, weighted by engine audience like the headline; odds
come from who controls the fix and how strong the evidence is. Each play
also says how big the job is and when answers can show the result.

Regeneration is idempotent: gap_ref is stable, a human's status is kept, the
text and rank refresh to the latest data, closed gaps auto-resolve, and
reopened gaps come back."""

import logging
from collections import Counter, defaultdict
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from urllib.parse import urlsplit

from sqlmodel import Session, col, select

from api import impact as odds
from api import learning_service
from api.engine_weights import FAMILY_LABELS, family_of
from api.evidence import evidence as _ev
from api.impact import (
    Reach,
    Universe,
    assign_bands,
    engines_phrase,
    impact,
    priority_of,
)
from api.models import (
    AccuracyFinding,
    Citation,
    FanoutShard,
    Mention,
    PagePresence,
    Query,
    QueryClassification,
    Recommendation,
    RecommendationStatus,
    Result,
    ResultStatus,
    ResultVariant,
    SurfaceCode,
    Tenant,
    utcnow,
)
from api.source_routes import is_list_page, source_kind

log = logging.getLogger(__name__)

HAND_STATUSES = {RecommendationStatus.done, RecommendationStatus.dismissed}
_LIVE = (RecommendationStatus.open, RecommendationStatus.in_progress)


def is_listed(rec: Recommendation) -> bool:
    """Whether a play shows as a card of its own: one folded into another
    play's card (merged_into) doesn't while it is open."""
    return not (rec.merged_into and rec.status in _LIVE)


def ranked_open(session: Session, tenant_id: int) -> list[Recommendation]:
    """The ranked list as every screen shows it: open plays that are tasks,
    one card per job, highest projected impact first. The focus line and the
    measurement notices aren't tasks and stay out."""
    rows = [
        r for r in session.exec(
            select(Recommendation).where(
                Recommendation.tenant_id == tenant_id,
                col(Recommendation.status).in_(_LIVE),
                Recommendation.branch != "strategy",
                Recommendation.category != "setup")
        ).all() if not r.merged_into
    ]
    rows.sort(key=lambda r: (-r.priority, -float((r.impact or {}).get("score") or 0), r.gap_ref))
    return rows


def start_here(ranked: list[Recommendation], n: int = 5) -> list[Recommendation]:
    """The top of the list, varied. Each area of work usually has a different
    owner, so the first picks are the biggest play in each area that carries
    real impact (high or medium on the list); then the next biggest overall,
    at most two from one area; then whatever is left. Always in rank order.
    Mirrored in app/src/lib/recs.ts (startHere)."""
    def area(r: Recommendation) -> str:
        return r.category or r.branch

    picked: list[Recommendation] = []
    per_area: Counter[str] = Counter()

    def take(r: Recommendation) -> None:
        picked.append(r)
        per_area[area(r)] += 1

    for r in ranked:
        if len(picked) >= n:
            break
        band = (r.impact or {}).get("band")
        if not per_area[area(r)] and (band in ("high", "medium") or r.branch == "manual"):
            take(r)
    for cap in (2, n):
        for r in ranked:
            if len(picked) >= n:
                break
            if r not in picked and per_area[area(r)] < cap:
                take(r)
    order = {id(r): i for i, r in enumerate(ranked)}
    return sorted(picked, key=lambda r: order[id(r)])


def set_status(session: Session, rec: Recommendation, status: RecommendationStatus) -> None:
    """Set a play's status, and the same status on the plays folded into its
    card: they are the same job. Does not commit."""
    rows = [rec]
    if rec.status in _LIVE:
        rows += list(session.exec(
            select(Recommendation).where(
                Recommendation.tenant_id == rec.tenant_id,
                Recommendation.merged_into == rec.gap_ref,
                col(Recommendation.status).in_(_LIVE))
        ).all())
    for row in rows:
        row.status = status
        row.updated_at = utcnow()
        session.add(row)


@dataclass
class Play:
    gap_ref: str
    branch: str
    title: str
    action_text: str
    priority: int
    evidence: str  # official | strong | moderate | emerging
    why: str
    steps: list[str] = field(default_factory=list)
    query_text: str = ""
    link: str = ""
    category: str = ""   # api.impact.CATEGORIES
    control: str = ""    # own | influence | earn
    effort: str = ""     # hours | days | weeks
    speed: str = ""      # days | weeks | months | model
    impact: dict = field(default_factory=dict)
    targets: list[dict] = field(default_factory=list)
    # What a fix for this play is measured on: {"questions": [...],
    # "families": [...]}; an empty list means every question / every engine.
    scope: dict = field(default_factory=dict)
    # One card per job (see _merge_jobs). `page` is the brand's own page the
    # play is about and `kind` what is wrong with it; `also` is the sentence
    # and `also_steps` the steps it adds to another play's card when the two
    # are the same job. `merged_into` is then that play's gap_ref. `job` names
    # a job that isn't about one page (the site-wide "state your facts on your
    # own site" plays): plays with the same `job` are one card.
    page: str = ""
    kind: str = ""  # facts | noindex | error | brave | lost
    job: str = ""
    fact_id: int | None = None
    also: str = ""
    also_steps: list[str] = field(default_factory=list)
    data: dict = field(default_factory=dict)
    merged_into: str = ""


MAX_SCOPE_QUESTIONS = 60


def _rank(
    p: Play,
    uni: Universe | None,
    ids: Iterable[int] | None = None,
    *,
    reach: Reach | None = None,
    directness: float = 1.0,
    severity: float = 1.0,
    risk: float = 0.0,
    floor: float = 0.0,
    basis: str = "",
    at_stake: bool = False,
) -> Play:
    """Score a play on the one scale (api.impact) and set its sort key."""
    if reach is None and uni is not None and ids is not None:
        reach = uni.reach(ids)
    if reach is not None and reach.answers and uni is not None:
        # The answers the play was ranked on are the answers a fix for it
        # will be judged on.
        every_question = reach.questions >= uni.questions
        every_engine = set(reach.families) >= set(uni.family_share)
        p.scope = {
            "questions": [] if every_question else reach.question_texts[:MAX_SCOPE_QUESTIONS],
            "families": [] if every_engine else list(reach.families),
        }
    # The odds are the table's (who acts x evidence x directness). Where this
    # kind of fix has a long enough measured record, the whole projected
    # impact is scaled by how far that record moved the odds; with no record
    # in force `learned` is None and the score is the table's, unchanged.
    learned = learning_service.learned_for(learning_service.kind_of(p.branch, p.category))
    p.impact = impact(reach, control=p.control, evidence=p.evidence, directness=directness,
                      severity=severity, risk=risk, floor=floor, basis=basis, universe=uni,
                      at_stake=at_stake, learned=learned)
    p.priority = priority_of(p.impact["score"])
    return p


def _short_path(url: str, n: int = 48) -> str:
    """A URL as a reader would say it: host and path, no scheme or query."""
    parts = urlsplit(url or "")
    text = (parts.hostname or "").removeprefix("www.") + (parts.path.rstrip("/") or "")
    text = text or url
    return text if len(text) <= n else text[: n - 1] + "…"


def _path_of(url: str) -> str:
    return urlsplit(url or "").path.rstrip("/") or "/"


def _citations(session: Session, uni: Universe) -> list[tuple[int, str, str, str]]:
    """(answer id, domain, url, source category) for every citation on the
    universe's answers. Read once per universe and kept on it."""
    cached = getattr(uni, "_cites", None)
    if cached is None:
        cached = [
            (rid, (domain or "").lower().removeprefix("www."), url or "", cat or "")
            for rid, domain, url, cat in session.exec(
                select(col(Citation.result_id), col(Citation.domain), col(Citation.url),
                       col(Citation.source_category))
                .join(Result, col(Result.id) == col(Citation.result_id))
                .where(*uni.conds)
            ).all()
        ]
        uni._cites = cached  # type: ignore[attr-defined]
    return cached


def _own_page_answers(session: Session, uni: Universe) -> dict[str, set[int]]:
    """Answers that cite each of the brand's own pages, by path."""
    cached = getattr(uni, "_own_pages", None)
    if cached is None:
        cached = defaultdict(set)
        for rid, _domain, url, cat in _citations(session, uni):
            if cat == "brand":
                cached[_path_of(url)].add(rid)
        uni._own_pages = cached  # type: ignore[attr-defined]
    return cached


# Names the three indexes that take a recrawl request and nothing about which
# engine reads which beyond what the "access" claim in api/evidence.py covers.
_RECRAWL = (
    "Request a recrawl after the change: IndexNow for Bing, URL Inspection in Google "
    "Search Console, and Brave's submit-a-URL form. We know of no recrawl request for "
    "ChatGPT or Perplexity, so expect those to follow their own crawl"
)


def _join(items: list[str], n: int = 3) -> str:
    items = [i for i in items if i][:n]
    if len(items) <= 1:
        return "".join(items)
    return ", ".join(items[:-1]) + " and " + items[-1]


def _query_gaps(
    session: Session, tenant_id: int
) -> dict[tuple[str, str], dict[str, list[str]]]:
    """The §6.4 matrix: (query_text, branch) gaps from the latest answers,
    each with the engines that name the brand and the ones that don't."""

    # Gaps are a competitive concept — a branded query where the brand always
    # appears has no "visibility gap". Only non-branded queries generate
    # recommendations (branded ones live in the Brand-knowledge layer).
    queries = session.exec(
        select(Query).where(
            Query.tenant_id == tenant_id,
            Query.active == True,  # noqa: E712
            Query.branded == False,  # noqa: E712
        )
    ).all()
    # A question is classified per (question, engine): whether THAT engine
    # searches for it or answers from memory. One engine's label says nothing
    # about another's, so the branch is decided per engine family below. Where
    # a family has more than one classified surface, the lowest surface code
    # as TEXT decides (Postgres orders a native enum by declaration order,
    # which would pick a different row than SQLite). Rows the AIO pass made
    # as placeholders carry an empty label and are skipped.
    likelihood: dict[tuple[str, str], str] = {}
    aio_rows: dict[str, QueryClassification] = {}
    rows = session.exec(
        select(QueryClassification).where(QueryClassification.tenant_id == tenant_id)
    ).all()
    for c in sorted(rows, key=lambda r: str(r.surface)):
        aio_rows.setdefault(c.query_text, c)
        if c.web_search_likelihood:
            likelihood.setdefault((c.query_text, family_of(str(c.surface))),
                                  c.web_search_likelihood)

    # Every ok search answer from the LATEST run that measured each
    # (query_text, surface) — all personas and locations of that run, not one
    # arbitrary row — so "the brand never shows up" means none of them named it.
    by_key: dict[tuple[str, str], list[Result]] = {}
    for result in session.exec(
        select(Result).where(
            Result.tenant_id == tenant_id,
            Result.variant == ResultVariant.search,
        )
    ).all():
        if result.status != ResultStatus.ok:
            continue
        by_key.setdefault((result.query_text, str(result.surface)), []).append(result)
    latest: dict[tuple[str, str], list[Result]] = {}
    for key, rows_for_key in by_key.items():
        newest_run = max(r.run_id for r in rows_for_key)
        latest[key] = [r for r in rows_for_key if r.run_id == newest_run]
    latest_ids = [r.id for rs in latest.values() for r in rs if r.id is not None]
    brand_mentioned_ids: set[int] = set()
    if latest_ids:
        for mention in session.exec(
            select(Mention).where(
                Mention.result_id.in_(latest_ids),  # pyright: ignore[reportAttributeAccessIssue]
                Mention.entity_type == "brand",
            )
        ).all():
            brand_mentioned_ids.add(mention.result_id)

    from api.models import BrandProfile
    from engine.processing.citations import domain_is_owned

    brand = session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant_id)
    ).first()
    brand_domains = brand.domains if brand else []

    # Which (query, branch) gaps exist right now, with the engines that name
    # the brand and the ones that don't?
    active_gaps: dict[tuple[str, str], dict[str, list[str]]] = {}
    for query in queries:
        results_for_query = [
            r for (q_text, _s), rs in latest.items() if q_text == query.text for r in rs
        ]
        # Answer-surface gap: measured, and the brand is named on fewer than a
        # third of the engines (missing on 8 of 9 is a gap, not a win).
        answer_results = [
            r for r in results_for_query if r.surface != SurfaceCode.google_aio
        ]
        measured = {str(r.surface) for r in answer_results}
        named = {str(r.surface) for r in answer_results if r.id in brand_mentioned_ids}
        answer_gap = bool(measured) and len(named) * 3 < len(measured)
        presence = {"named": sorted(named), "missing": sorted(measured - named)}
        if answer_gap:
            # Each engine that leaves the brand out goes to the branch its own
            # label says: it searches for this question (a page can win it) or
            # it answers from memory (a page can't). "possible" and engines
            # with no label get no prescription: not enough to say which.
            searching, memory = [], []
            for surface in presence["missing"]:
                fam = family_of(surface)
                label = ("very_likely" if fam in _SEARCH_BY_DESIGN
                         else likelihood.get((query.text, fam), ""))
                if label in ("very_likely", "likely"):
                    searching.append(surface)
                elif label == "unlikely":
                    memory.append(surface)
            for branch, surfaces in (("web_search", searching), ("training", memory)):
                if surfaces:
                    active_gaps[(query.text, branch)] = {
                        "named": presence["named"], "missing": surfaces,
                        "families": sorted({family_of(x) for x in surfaces})}

        # AIO branch: the Overview dominates and cites none of our domains.
        # The Overview's type is written onto every row of the question, so
        # any of them carries it.
        classification = aio_rows.get(query.text)
        # Whether an Overview appeared and what it cited are measured; its
        # "type" is an uncalibrated rule, so the branch no longer reads it.
        if classification and classification.google_aio_triggered:
            cited = classification.google_aio_signals.get("cited_domains", [])
            if not any(domain_is_owned(d, brand_domains) for d in cited):
                active_gaps[(query.text, "aio")] = presence

    return active_gaps


# ---------------------------------------------------------------- plays ----

_CHATGPT_SURFACES = {"openai_api", "chatgpt_web"}
_GOOGLE_AI = ("google_aio", "google_ai_mode")
# Engines that answer from a search by construction and report no per-answer
# search count we could classify: Google's AI Mode is a mode of Google Search.
_SEARCH_BY_DESIGN = ("google_ai_mode",)

# How squarely a page fix acts, by how settled the answer is (Action Plan's
# contestability): an answer whose named brands keep changing is still being
# decided; one that names the same brands every run is harder to enter.
_CONTEST_DIRECTNESS = {"winnable now": 1.0, "contested": 0.85,
                       "needs history": odds.DIRECTNESS_CONTEST_DEFAULT, "locked in": 0.5}


def _probe_note(shard: FanoutShard) -> str:
    """What was measured for a sub-search, in the words every card uses. A
    sub-search marked absent is ONE answer: the sub-search asked on its own,
    once, on one engine, and that answer neither named nor cited the brand.
    It is not a reading of what the search returns."""
    from api.dashboards_service import _surface_label

    if shard.brand_present is None:
        return "not re-asked yet"
    engine = _surface_label(shard.probe_surface) if shard.probe_surface else "the engine"
    if shard.brand_present:
        return f"asked on its own, {engine}'s answer named or cited you (1 sample)"
    return f"asked on its own, {engine}'s answer didn't name or cite you (1 sample)"


def _query_context(session: Session, tenant_id: int) -> dict[str, dict]:
    """Per query, from the latest answers: the rivals named most, the
    third-party domains cited most, and the fan-out sub-questions where the
    brand is absent. Makes every per-query play name names."""
    from api.dashboards_service import _latest_results_by_variant, _owned_domains
    from engine.processing.citations import domain_is_owned

    latest = _latest_results_by_variant(session, tenant_id, ResultVariant.search,
                                        scope="competitive")
    q_of = {r.id: r.query_text for r in latest.values() if r.id is not None}
    ctx: dict[str, dict] = {}

    def entry(q: str) -> dict:
        return ctx.setdefault(q, {"rivals": {}, "sources": {}, "subs": [], "sub_notes": {}})

    if q_of:
        for rid, name, etype in session.exec(
            select(col(Mention.result_id), col(Mention.entity_name), col(Mention.entity_type))
            .where(col(Mention.result_id).in_(list(q_of)))
        ).all():
            if etype != "brand":
                r = entry(q_of[rid])["rivals"]
                r[name] = r.get(name, 0) + 1
        owned = _owned_domains(session, tenant_id)
        for rid, domain, cat in session.exec(
            select(col(Citation.result_id), col(Citation.domain),
                   col(Citation.source_category))
            .where(col(Citation.result_id).in_(list(q_of)))
        ).all():
            if cat == "other" and domain and not domain_is_owned(domain, owned):
                src = entry(q_of[rid])["sources"]
                src[domain] = src.get(domain, 0) + 1
    last = session.exec(
        select(col(FanoutShard.run_id)).where(FanoutShard.tenant_id == tenant_id)
        .order_by(col(FanoutShard.run_id).desc()).limit(1)
    ).first()
    if last is not None:
        for sh in sorted(
            session.exec(select(FanoutShard).where(
                FanoutShard.tenant_id == tenant_id, FanoutShard.run_id == last,
                FanoutShard.brand_present != True,  # noqa: E712
            )).all(),
            key=lambda x: -x.reach,
        ):
            e = entry(sh.parent_query_text)
            e["subs"].append(sh.shard_text)
            e["sub_notes"][sh.shard_text] = _probe_note(sh)

    def top(d: dict[str, int]) -> list[str]:
        return [k for k, _n in sorted(d.items(), key=lambda kv: (-kv[1], kv[0]))]

    return {q: {"rivals": top(e["rivals"]), "sources": top(e["sources"]), "subs": e["subs"],
                "sub_notes": e["sub_notes"]}
            for q, e in ctx.items()}


def _query_plays(
    session: Session, tenant_id: int, plan: dict, uni: Universe | None = None
) -> list[Play]:
    """One page-level play per question the brand is missing from. A search
    gap and a Google AI Overview gap on the same question are one job (the
    same page), so they are one play; the sub-searches behind the question
    are its checklist. Questions engines answer from memory can't be won
    with a page, so they are gathered into one long-term play. Each branch
    is about the engines it applies to: a question that ChatGPT searches for
    and Claude answers from memory is on both cards, each with its engines."""
    from api.dashboards_service import _surface_label
    from api.retrieval_service import GOOGLE_FAMILIES, Retrieval, retrieval_by_question

    uni = uni or Universe(session, tenant_id)
    briefs = {b["query"]: b for b in plan.get("briefs", [])}
    context = _query_context(session, tenant_id)
    by_query: dict[str, dict[str, dict[str, list[str]]]] = {}
    for (query_text, branch), presence in _query_gaps(session, tenant_id).items():
        by_query.setdefault(query_text, {})[branch] = presence
    # Was a page of the brand's found for each question? Decides which job
    # the card is: getting found, or getting chosen once found.
    look = retrieval_by_question(
        session, tenant_id, uni,
        [q for q, br in by_query.items() if "web_search" in br or "aio" in br])

    plays: list[Play] = []
    memory: dict[str, list[str]] = {}  # question -> engine families answering from memory
    for query_text in sorted(by_query):
        branches = by_query[query_text]
        if "training" in branches:
            memory[query_text] = list(branches["training"].get("families") or [])
        search_gap, aio_gap = "web_search" in branches, "aio" in branches
        if not (search_gap or aio_gap):
            continue
        branch = "web_search" if search_gap else "aio"
        presence = branches[branch]
        missing = [_surface_label(x) for x in presence["missing"]]
        named_on = [_surface_label(x) for x in presence["named"]]
        # The engines this card is about: the ones that search for the
        # question and leave the brand out, and Google's AI answer when that
        # is missing too.
        search_fams: list[str] = list(presence.get("families") or []) if search_gap else []
        card_fams: list[str] = sorted({*search_fams, *(("google_aio",) if aio_gap else ())})
        b = briefs.get(query_text) or {}
        c = context.get(query_text) or {}
        rivals = b.get("competitors_winning") or c.get("rivals") or []
        # Only sub-searches the engines actually ran; the brief's fallback of
        # related questions is not what "engines search" means.
        subs = c.get("subs") or (
            b.get("subtopics") if b.get("subtopics_source") == "observed" else []) or []
        sub_notes: dict[str, str] = c.get("sub_notes") or {}
        cit = b.get("citability") or {}
        your_page = ((cit.get("your_page") or {}).get("url") or "") if cit.get("ready") else ""
        page_gaps = [g for g in (cit.get("gaps") or [])
                     if your_page and not g.startswith("Your page has what")]
        winners = list(cit.get("winners") or []) if cit.get("ready") else []
        contest = (b.get("contestability") or {}).get("label", "needs history")

        if search_gap:
            one = len(missing) == 1
            text = (f"{_join(missing, 4)} search{'es' if one else ''} the web for "
                    f"“{query_text}” and leave{'s' if one else ''} you out")
            text += f"; {_join(rivals)} show up instead." if rivals else "."
            if named_on:
                text += f" You're named on {_join(named_on, 4)}."
            if query_text in memory:
                text += (f" {_join([FAMILY_LABELS.get(f, f) for f in memory[query_text]], 4)} "
                         "answer it from memory; a page won't change those (see the memory "
                         "card).")
            if aio_gap:
                text += " Google's AI Overview answers it without citing you."
        else:
            text = f'Google\'s AI Overview answers "{query_text}" without citing you'
            text += f"; it names {_join(rivals)}." if rivals else "."
        r = look.get(query_text) or Retrieval()
        verdict, basis = r.judge(card_fams)
        # Only Google's top 10 for the question as typed speaks: a proxy. The
        # card keeps the weaker grade and says what it rests on.
        proxy = basis == "google"
        if r.facts(card_fams):
            text += f" {r.facts(card_fams)}"
        if proxy:
            text += (" That Google ranking is the only evidence here"
                     + ("." if set(card_fams) <= set(GOOGLE_FAMILIES) else
                        "; it speaks for Google's own AI answers and only loosely for the "
                        "other engines.")
                     + " Treat the diagnosis as a first guess.")
        page = your_page or (r.page if verdict == "found" else "")
        check_elsewhere = (
            "Check the other indexes before you start: search the question on Bing and on "
            "search.brave.com. Google's top 10 is the only ranking we captured")

        steps: list[str] = []
        if verdict == "not_found":
            # The page isn't among what engines retrieve: search work first.
            title = f"Get a page of yours found for “{query_text}”"
            claim = "retrieval_proxy" if proxy else "retrieval"
            if proxy:
                steps.append(check_elsewhere)
            steps += [
                "Pick the one page that should answer this question, or write it if none "
                "does. Use the buyer's wording in its title and first lines",
                "Check that page is indexed: URL Inspection in Google Search Console, Bing "
                "Webmaster Tools (Copilot uses Bing's index), and a site: search on "
                "search.brave.com (Claude's search uses Brave's)",
            ]
            if subs:
                steps.append("Make it answer the searches engines run for this question, each "
                             f"under its own heading: {_join(subs, 4)}")
            steps.append("Link to it from your related pages, so crawlers and readers reach it")
        elif verdict == "found":
            # Found, and passed over: what the page says decides.
            title = f"Rework {_short_path(page, 36)} so engines cite it for “{query_text}”"
            claim = "relevance_proxy" if proxy else "relevance"
            if proxy:
                steps.append(check_elsewhere)
            steps.append(f"Answer the question directly in the first lines of "
                         f"{_short_path(page)}, in the buyer's words")
            if subs:
                steps.append("Answer the searches engines run for it, each under its own "
                             f"heading: {_join(subs, 4)}")
            steps.extend(page_gaps[:2])
            if not page_gaps:
                steps.append("State prices, plans, limits and dates as plain text, with an "
                             "'Updated <month year>' date")
            if winners:
                steps.append("Read the pages cited instead (listed) and cover what they answer "
                             "that yours doesn't")
        else:
            title = (f"Upgrade {_short_path(your_page, 36)} to win “{query_text}”" if your_page
                     else f"Build the page that answers “{query_text}”")
            claim = "retrieval" if search_gap else "google_ai"
            steps.append("Check where a page of yours ranks for this question on Google and "
                         "Bing first. If none ranks, getting one found comes before rewriting")
            if not your_page:
                steps.append("Check whether a page of yours already covers this question; if "
                             "one does, upgrade it rather than writing a second")
            if subs:
                steps.append("Answer the sub-questions engines search, each under its own "
                             f"heading: {_join(subs, 4)}")
            steps.extend(page_gaps[:2])
            if not page_gaps:
                steps.append("State prices, plans, limits and dates as plain text on that page")
        if aio_gap:
            steps.append("For Google's AI answer, check the page is indexed and "
                         "snippet-eligible (no nosnippet; content in the HTML, not only in "
                         "scripts). We know of no special AI markup it needs")
        if b.get("spam_risk"):
            steps.append("Don't answer it with your own ranked 'best X' list (see Don'ts)")
        steps.append("Mark this done the day it goes live: the fix is then measured against "
                     "the questions you left alone, and can be judged after 2–3 weeks of runs")

        targets: list[dict] = []
        if page:
            targets.append({"kind": "Your page", "label": _short_path(page), "url": page,
                            "note": ("already cited for this question" if your_page
                                     else "in Google's top 10 for this question" if proxy
                                     else "retrieved or cited for this question")})
        if r.google_known:
            targets.append({"kind": "Google rank",
                            "label": f"#{r.google_rank}" if r.google_rank
                            else f"not in the top {10}",
                            **({"url": r.google_url} if r.google_url else {}),
                            "note": "organic results for this question as typed"})
        targets += [{"kind": "Found by", "label": e.label,
                     "detail": f"{e.found_answers} of {e.answers} answers"}
                    for _f, e in sorted(r.engines.items()) if e.found_answers]
        targets += [{"kind": "Sub-question", "label": sub,
                     **({"note": sub_notes[sub]} if sub_notes.get(sub) else {})}
                    for sub in subs[:5]]
        targets += [{"kind": "Cited instead", "label": _short_path(w), "url": w}
                    for w in winners[:3]]

        link = (f"/dashboard/action-plan#brief-{b['query_id']}" if b.get("query_id")
                else "/dashboard/action-plan")
        p = Play(
            f"query:{query_text}::branch:{branch}", branch, title, text, 0, *_ev(claim),
            steps, query_text, link, category="content", control="own", effort="days",
            speed="weeks", targets=targets, page=_path_of(page) if page else "")
        # Getting found has no reliably tested method (api/evidence.py,
        # "retrieval"), so a fix there is credited less than one on a page
        # that is already found; a diagnosis read off the proxy, less again.
        directness = _CONTEST_DIRECTNESS.get(contest, odds.DIRECTNESS_CONTEST_DEFAULT) * (
            odds.DIRECTNESS_NOT_FOUND if verdict == "not_found" else 1.0) * (
            odds.DIRECTNESS_PROXY_ONLY if proxy else 1.0)
        if search_gap:
            # Ranked on the answers of the engines the card is about, not on
            # every engine's answers to the question.
            fams = {*search_fams, *(_GOOGLE_AI if aio_gap else ())}
            _rank(p, uni, uni.for_query(query_text, fams or None), directness=directness)
        else:
            # Only Google's AI answer is missing: its answers to this question
            # are the reach. Where the Overview was read off the results page
            # and not measured as an answer, fall back to its audience share
            # spread over the questions.
            ids = uni.for_query(query_text, _GOOGLE_AI)
            floor = (100 * sum(uni.family_share.get(f, 0.0) for f in _GOOGLE_AI)
                     / max(1, uni.questions) * odds.AIO_UNMEASURED_ODDS)
            _rank(p, uni, ids, directness=odds.DIRECTNESS_AIO_ONLY, floor=round(floor, 2),
                  basis="" if ids else "Google shows an AI Overview for this question and "
                                       "cites none of your pages.")
        plays.append(p)

    if memory:
        questions = sorted(memory)
        listed = [f"“{q}”" for q in questions]
        more = f" and {len(questions) - 3} more" if len(questions) > 3 else ""
        ids = [i for q in questions for i in uni.for_query(q, memory[q] or None)]
        n = len(questions)
        fams = sorted({f for q in questions for f in memory[q]},
                      key=lambda f: FAMILY_LABELS.get(f, f))
        who = _join([FAMILY_LABELS.get(f, f) for f in fams], 4) or "Engines"
        p = Play(
            "training:memory", "training",
            f"Build coverage for {n} question{'s' if n != 1 else ''} engines answer from "
            "memory",
            f"{who} answer{'s' if len(fams) == 1 else ''} {', '.join(listed[:3])}{more} from "
            "memory, without searching, and leave"
            f"{'s' if len(fams) == 1 else ''} you out. A new page won't change these answers.",
            0, *_ev("training"),
            ["Earn coverage in the sources models learn from: independent reviews, trade "
             "press and reference entries (Third-party mentions lists the ones cited today)",
             "Make sure your own pages say what you do in plain, quotable sentences",
             "Expect movement only when a new model version ships"],
            link="/dashboard/action-plan", category="third_party", control="earn",
            effort="weeks", speed="model",
            targets=[{"kind": "Question", "label": q,
                      "detail": _join([FAMILY_LABELS.get(f, f) for f in memory[q]], 4)}
                     for q in questions[:8]])
        plays.append(_rank(p, uni, ids, directness=odds.DIRECTNESS_MEMORY))
    return plays


def _accuracy_plays(
    session: Session, tenant_id: int, uni_all: Universe | None = None
) -> list[Play]:
    """One play per wrong fact. Ranked on the answers about the brand: a
    wrong price reaches the buyers closest to choosing."""
    from api.dashboards_service import (
        _latest_results_by_variant,
        _owned_domains,
        _surface_label,
    )
    from engine.processing.citations import domain_is_owned

    latest = _latest_results_by_variant(session, tenant_id, ResultVariant.search)
    by_id = {r.id: r for r in latest.values() if r.id is not None}
    if not by_id:
        return []
    # One play per fact, however differently the engines word the wrong value.
    groups: dict[int, dict] = {}
    for f in session.exec(
        select(AccuracyFinding).where(
            AccuracyFinding.tenant_id == tenant_id,
            col(AccuracyFinding.result_id).in_(list(by_id)),
        ).order_by(col(AccuracyFinding.id))
    ).all():
        g = groups.setdefault(f.fact_id, {"f": f, "results": set(), "stated": []})
        g["results"].add(f.result_id)
        if f.stated not in g["stated"]:
            g["stated"].append(f.stated)
    if not groups:
        return []
    uni_all = uni_all or Universe(session, tenant_id, scope="all")
    about_you = Universe(session, tenant_id, scope="branded")
    # Every answer in the window that stated each fact wrong, not only the
    # latest ones: how often it is said is the size of the problem.
    wrong: dict[int, set[int]] = defaultdict(set)
    for fact_id, rid in session.exec(
        select(col(AccuracyFinding.fact_id), col(AccuracyFinding.result_id))
        .join(Result, col(Result.id) == col(AccuracyFinding.result_id))
        .where(*uni_all.conds, col(AccuracyFinding.fact_id).in_(list(groups)))
    ).all():
        wrong[fact_id].add(rid)
    owned = _owned_domains(session, tenant_id)
    plays = []
    for fact_id, g in sorted(groups.items()):
        f = g["f"]
        stated = " / ".join(g["stated"][:3])
        rids = sorted(g["results"])
        engines = sorted({_surface_label(str(by_id[r].surface)) for r in rids})
        urls: dict[str, int] = {}
        for url in session.exec(
            select(col(Citation.url)).where(col(Citation.result_id).in_(rids))
        ).all():
            urls[url] = urls.get(url, 0) + 1
        top = [u for u, _n in sorted(urls.items(), key=lambda kv: (-kv[1], kv[0]))][:4]
        on_own_site = any(domain_is_owned(urlsplit(u).hostname or "", owned) for u in top)
        steps = []
        if top:
            steps.append(f"Check the pages those answers cite, and get them corrected: "
                         f"{_join(top, 4)}")
        steps += [f"State the correct {f.subject} ({f.expected}) plainly on your own page, "
                  "with an updated date", _RECRAWL,
                  "Re-check over the next 2–3 runs; answers from memory may not change "
                  "until the next model version"]
        p = Play(
            f"accuracy:{fact_id}", "accuracy",
            f"Fix a wrong fact: {f.subject}",
            f"{_join(engines, 4)} say {f.subject} is {stated}; it's {f.expected}.",
            0, *_ev("accuracy_own" if on_own_site else "accuracy"), steps, link="/dashboard/brand",
            category="accuracy", control="own" if on_own_site or not top else "influence",
            effort="hours", speed="weeks",
            targets=[{"kind": "Source cited", "label": _short_path(u), "url": u,
                      "detail": f"{urls[u]}×"} for u in top])
        p.fact_id = fact_id
        p.data = {"subject": f.subject, "expected": f.expected, "engines": engines,
                  "others": [u for u in top
                             if not domain_is_owned(urlsplit(u).hostname or "", owned)]}
        ids = wrong.get(fact_id) or set(rids)
        base = about_you if any(i in about_you.answers for i in ids) else uni_all
        reach = base.reach(ids, problem=lambda _a: True)
        whose = "answers about you" if base is about_you else "measured answers"
        basis = (f"Stated wrong in {reach.answers} of the {len(base):,} {whose} in the last "
                 f"28 days ({engines_phrase(reach.families)}).") if reach.answers else ""
        plays.append(_rank(p, base, reach=reach, severity=odds.SEVERITY_WRONG_FACT,
                           floor=odds.FLOOR_WRONG_FACT_IN_ANSWERS, basis=basis, at_stake=True))
    return plays


# The bots that decide whether an engine can show the site at all, the
# engines each one gates, and the engine families that reach is counted on.
_KEY_BOTS = {
    "OAI-SearchBot": "ChatGPT search",
    "Bingbot": "Copilot (official) and, by most accounts, ChatGPT search",
    "PerplexityBot": "Perplexity",
    "Claude-SearchBot": "Claude",
    "Googlebot": "Google AI Overviews and AI Mode, and Claude (its search runs on Brave, "
                 "whose crawler follows Googlebot's rules)",
}
_BOT_FAMILIES = {
    "OAI-SearchBot": ("chatgpt",),
    "Bingbot": ("copilot",),  # the documented dependency only
    "PerplexityBot": ("perplexity",),
    "Claude-SearchBot": ("claude",),
    "Googlebot": ("google_aio", "google_ai_mode", "gemini", "claude"),
}
_MIN_LOG_HITS = 200  # below this, a missing bot is more likely a partial log
# Letting a crawler in makes pages eligible to be cited; it doesn't write the
# answer. Half of the gap on that engine is the most it is credited with.
_CRAWLER_DIRECTNESS = 0.5
# A refusal rate counted on requests we could not verify by IP address may be
# an impostor's traffic being refused, which is the site working as intended.
# Such a card is shown, says so, and scores this fixed low amount instead of
# being ranked on the engine's answers.
_UNVERIFIED_CRAWLER_SCORE = 0.4


def _refusals(bot: str, b: dict) -> tuple[int, int, str]:
    """(requests, refused, why unverified) for a key bot. Where its operator
    publishes IP ranges and some requests matched them, only those count and
    the reason is "". Otherwise every request claiming its name counts, with
    the reason they could not be verified."""
    from engine.agents.bots import BOT_BY_NAME

    known = BOT_BY_NAME.get(bot)
    if known is None or not known.ip_list_url:
        return (int(b.get("hits") or 0), int(b.get("blocked") or 0),
                f"we hold no published address list for {bot}")
    if int(b.get("verified") or 0):
        return int(b["verified"]), int(b.get("verified_blocked") or 0), ""
    return (int(b.get("hits") or 0), int(b.get("blocked") or 0),
            f"none matched {bot}'s published addresses: the log may carry no IP "
            "addresses, or the list could not be fetched when it was read")


def _agent_plays(
    session: Session, tenant_id: int, uni: Universe | None = None,
    uni_all: Universe | None = None,
) -> list[Play]:
    from api.agent_analytics import agent_analytics

    a = agent_analytics(session, tenant_id)
    if not a.get("has_data") and a.get("stale"):
        # Logs were uploaded once but none are recent: ask for fresh logs and
        # leave the existing bot plays as they are (no data isn't "fixed").
        raise _KeepExisting([Play(
            "connect_logs", "connect_logs", "Upload recent server logs",
            f"Your newest AI-bot log data is more than {a['days']} days old, so bot "
            "access and page checks are on hold.",
            _SETUP_PRIORITY, *_ev("logs"),
            ["Upload the last 30 days of access logs on the AI Agents tab, or set up "
             "the automatic push from your CDN so the data stays current"],
            link="/dashboard/agents", category="setup", control="own", effort="hours")])
    if not a.get("has_data"):
        return [Play(
            "connect_logs", "connect_logs", "Connect your server logs",
            "See which AI bots can reach your site and which pages they read.",
            _SETUP_PRIORITY, *_ev("logs"),
            ["Upload a recent access log on the AI Agents tab, or set up the automatic "
             "push from your CDN"], link="/dashboard/agents", category="setup",
            control="own", effort="hours")]
    uni = uni or Universe(session, tenant_id)
    plays: list[Play] = []
    bots = {b["bot"]: b for b in a["by_bot"]}
    if a["total_hits"] >= _MIN_LOG_HITS:
        for bot, engine in _KEY_BOTS.items():
            b = bots.get(bot)
            ids = uni.for_families(_BOT_FAMILIES[bot])
            if b is None:
                # Absence from a log is not a block. No access audit is
                # stored for the tenant and running one here would add
                # network calls to every refresh, so the card says what was
                # seen and makes finding the cause the first step.
                p = Play(
                    f"crawler:{bot}:absent", "crawler_access",
                    f"Check {bot} isn't blocked: it hasn't visited in {a['days']} days",
                    # "Less likely", not "can't": Anthropic says blocking its
                    # search bot may reduce visibility, and Claude also searches
                    # through Brave's index (M67).
                    f"Your logs show no request from {bot} in the last {a['days']} days. "
                    f"{engine} uses {bot} to read your pages; without it they are "
                    "less likely to appear. We have not checked why it is missing: a "
                    "robots.txt rule, a firewall or CDN rule, or a log that leaves out "
                    "part of your traffic would each look like this.",
                    0, *_ev("access"),
                    [f"Open your robots.txt and check no rule disallows {bot}, on the "
                     "homepage or on the pages you want cited (you can still block "
                     "training-only bots like GPTBot)",
                     "If robots.txt allows it, check CDN and firewall rules for anything "
                     "that refuses it: bot challenges, WAF rules, rate limits and any "
                     "'block AI bots' setting",
                     "Check the log you uploaded covers all of the site's traffic (every "
                     "hostname, and the CDN if you use one)",
                     "Confirm the site is indexed in Bing Webmaster Tools and Google "
                     "Search Console"],
                    link="/dashboard/agents", category="structure", control="own",
                    effort="hours", speed="days")
                plays.append(_rank(p, uni, ids, directness=_CRAWLER_DIRECTNESS, floor=1.0))
                continue
            # Only refusals count (401/403/429/5xx): a 404 is a dead page,
            # handled by the broken-pages play, not the bot being blocked.
            seen, refused, unverified = _refusals(bot, b)
            if not seen or refused < 20 or refused / seen <= 0.2:
                continue
            share = refused / seen
            pct = round(100 * share)
            steps = ["Check firewall, bot-challenge and rate-limit rules for "
                     f"{bot} (403, 429 and 5xx responses)",
                     "Find the affected pages on the AI Agents tab (Most-read pages)"]
            if not unverified:
                p = Play(
                    f"crawler:{bot}:errors", "crawler_access",
                    f"Stop turning {bot} away: {pct}% of its requests are refused",
                    f"{engine} is being turned away from much of your site: {refused:,} of "
                    f"{seen:,} requests from {bot}'s published addresses were refused in "
                    f"the last {a['days']} days.",
                    0, *_ev("access"), steps,
                    link="/dashboard/agents", category="structure", control="own",
                    effort="hours", speed="days")
                plays.append(_rank(p, uni, ids, directness=_CRAWLER_DIRECTNESS * share,
                                   floor=0.8))
            else:
                p = Play(
                    f"crawler:{bot}:errors", "crawler_access",
                    f"Check whether {bot} is being turned away: {pct}% of requests "
                    "using its name are refused (unverified)",
                    f"{refused:,} of {seen:,} requests that gave {bot} as their user agent "
                    f"were refused in the last {a['days']} days. We could not verify them "
                    f"by IP address ({unverified}), so "
                    "some or all may come from software pretending to be it, and "
                    f"refusing those is correct. If the real one is refused, {engine} is "
                    "affected.",
                    0, *_ev("access"),
                    [f"In your server or CDN logs, check whether the refused requests "
                     f"come from {bot}'s own addresses (its operator's verification "
                     "instructions say how)",
                     *steps],
                    link="/dashboard/agents", category="structure", control="own",
                    effort="hours", speed="days")
                plays.append(_rank(
                    p, None, floor=_UNVERIFIED_CRAWLER_SCORE,
                    basis=f"Counted on unverified requests, so this is not ranked on "
                          f"{bot}'s engines. Verify the traffic first."))
    cited_by = _own_page_answers(session, uni_all) if uni_all is not None else {}
    for at_risk in a.get("cited_at_risk", [])[:5]:
        if "error" in at_risk["reason"]:
            path = at_risk["path"]
            p = Play(
                f"at_risk:{path}", "broken_page",
                f"Fix the errors AI bots get on {path}",
                f"AI answers cite {path} ({at_risk['cited']}×), but it returned "
                f"{at_risk['reason']}.",
                0, *_ev("broken"),
                ["Fix the error or 301 it to the live page", _RECRAWL],
                link="/dashboard/agents", category="structure", control="own",
                effort="hours", speed="days", page=_path_of(path), kind="error",
                also=f"AI bots also get {at_risk['reason']} on it.",
                also_steps=["Fix the error AI bots get on the page, or 301 it to the "
                            "live page"])
            reach = (uni_all.reach(cited_by.get(path, ()), problem=lambda _a: True)
                     if uni_all is not None else None)
            basis = (f"{reach.answers} answers in the last 28 days cite this page; they lose "
                     "it if it keeps erroring.") if reach and reach.answers else ""
            plays.append(_rank(p, uni_all, reach=reach, floor=0.6, basis=basis, at_stake=True))
    broken = a.get("broken_pages", [])[:8]
    if broken:
        total = sum(pg["errors"] for pg in broken)
        paths = [pg["path"] for pg in broken]
        p = Play(
            "broken_pages", "broken_page",
            f"Redirect {len(broken)} dead page{'s' if len(broken) != 1 else ''} AI bots "
            "keep requesting",
            f"AI bots got {total:,} errors on {_join(paths, 5)}"
            + (f" and {len(paths) - 5} more" if len(paths) > 5 else "") + ".",
            0, *_ev("broken"),
            ["301 each to the closest live page", "Remove them from sitemaps and internal "
             "links", _RECRAWL], link="/dashboard/agents", category="structure",
            control="own", effort="hours", speed="days",
            targets=[{"kind": "Dead page", "label": pg["path"],
                      "detail": f"{pg['errors']:,} errors"} for pg in broken])
        plays.append(_rank(p, None, floor=0.3,
                           basis=f"AI bots hit {total:,} errors on these pages in "
                                 f"{a['days']} days. No measured answer depends on them yet."))
    rnc = a.get("read_not_cited", [])[:8]
    if rnc:
        reads = sum(pg["answer_reads"] for pg in rnc)
        who = sorted({n for pg in rnc for n in pg.get("answer_by", [])})
        names = (", ".join(who[:-1]) + " or " + who[-1] if len(who) > 1
                 else who[0] if who else "ChatGPT, Perplexity or Claude")
        one = len(rnc) == 1
        paths = [f"{pg['path']} ({pg['answer_reads']:,}×)" for pg in rnc]
        p = Play(
            "read_not_cited", "read_not_cited",
            (f"Check {rnc[0]['path']}: fetched for answers, not cited in any we measured"
             if one else
             f"Check {len(rnc)} pages fetched for answers but not cited in any we "
             "measured"),
            f"{names} fetched {_join(paths, 5)} while answering someone, and no measured "
            f"answer cited {'it' if one else 'them'}. We can't see which questions those "
            "fetches were for, so they may not be the questions you track.",
            0, *_ev("read_not_cited"),
            ["Check the content is in the HTML (view it with JavaScript off)",
             "Lead with a direct answer; state prices, dates and specs as text",
             "Make sure each answers the sub-questions engines search for its topic"],
            link="/dashboard/agents", category="content", control="own", effort="days",
            speed="weeks",
            targets=[{"kind": "Fetched, not cited", "label": pg["path"],
                      "detail": f"{pg['answer_reads']:,} fetches"} for pg in rnc])
        plays.append(_rank(
            p, None, floor=0.6,
            basis=f"{names} fetched {'this page' if one else 'these pages'} {reads:,} "
                  f"times while answering someone in {a['days']} days (requests verified "
                  f"by IP address), and no measured answer cited "
                  f"{'it' if one else 'them'}."))
    return plays


def _refresh_plays(
    plan: dict, uni: Universe | None = None, session: Session | None = None
) -> list[Play]:
    """A brand page that dropped out of the latest run's citations. What is
    at stake is the answers that were citing it, so that is its reach: a page
    cited everywhere outranks one that was cited once."""
    plays = []
    cited_by = (_own_page_answers(session, uni)
                if uni is not None and session is not None else {})
    for lost in (plan.get("protect") or {}).get("lost", [])[:6]:
        url, queries = lost["url"], lost["queries"]
        p = Play(
            f"refresh:{url}", "refresh", f"Win back a lost citation: {_short_path(url)}",
            f"This page stopped being cited for {_join([f'“{q}”' for q in queries], 3)}.",
            0, *_ev("fresh"),
            ["Update the numbers, examples and dates; show 'Updated <month year>'",
             "Check it still answers those questions directly, near the top",
             "Check it loads for bots (AI Agents tab)", _RECRAWL],
            link="/dashboard/action-plan", category="content", control="own",
            effort="hours", speed="weeks",
            targets=[{"kind": "Your page", "label": _short_path(url), "url": url},
                     *({"kind": "Lost on", "label": q} for q in queries[:5])],
            page=_path_of(url), kind="lost",
            also=f"It also stopped being cited for {_join([f'“{q}”' for q in queries], 3)}.",
            also_steps=["Update the numbers, examples and dates; show 'Updated <month "
                        "year>'",
                        "Check it still answers the questions it lost, near the top"])
        reach, basis = None, ""
        if uni is not None:
            asked = set(queries)
            reach = uni.reach(
                [i for i in cited_by.get(_path_of(url), ()) if uni.answers[i].query_text in asked],
                problem=lambda _a: True)
            if reach.answers:
                basis = (f"{reach.answers} answers in the last 28 days cited this page for "
                         f"{'this question' if len(asked) == 1 else 'these questions'} "
                         f"({engines_phrase(reach.families)}); the latest run cites it for "
                         "none of them.")
        plays.append(_rank(p, uni, reach=reach, directness=odds.DIRECTNESS_LOST_CITATION,
                           floor=odds.FLOOR_LOST_CITATION, basis=basis, at_stake=True))
    return plays


def _subquery_plays(
    session: Session, tenant_id: int, uni: Universe | None = None,
    covered: frozenset[str] = frozenset(),
) -> list[Play]:
    """Sub-searches that, asked on their own, got an answer without the
    brand, per parent question. Questions that already have a page play
    carry their sub-questions there, so only the rest (named in the answer,
    missing from the re-asked sub-searches behind it) get a play of their own.

    What "missing" means here is narrow, and the card says it: each
    sub-search was asked once, on one engine (the cheapest that issued it),
    and that one answer neither named nor cited the brand. Nothing was read
    of what the search itself returns. So the play is graded as our
    reasoning and credited as a pointer (api.impact)."""
    last = session.exec(
        select(col(FanoutShard.run_id)).where(FanoutShard.tenant_id == tenant_id)
        .order_by(col(FanoutShard.run_id).desc()).limit(1)
    ).first()
    if last is None:
        return []
    shards = [s for s in session.exec(
        select(FanoutShard).where(
            FanoutShard.tenant_id == tenant_id, FanoutShard.run_id == last,
            FanoutShard.brand_present == False,  # noqa: E712
        )
    ).all()]
    by_parent: dict[str, list[FanoutShard]] = {}
    for sh in shards:
        if sh.parent_query_text not in covered:
            by_parent.setdefault(sh.parent_query_text, []).append(sh)
    if not by_parent:
        return []
    from api.dashboards_service import _surface_label

    uni = uni or Universe(session, tenant_id)
    plays = []
    for parent, group in by_parent.items():
        group.sort(key=lambda x: (-x.reach, x.shard_norm))
        winners = sorted({w for sh in group for w in (sh.winners or [])})
        listed = [f"“{sh.shard_text}”" for sh in group[:5]]
        engines = sorted({_surface_label(sh.probe_surface) for sh in group if sh.probe_surface})
        who = _join(engines) or "the engine"
        one = len(group) == 1
        p = Play(
            f"subquery:{parent}", "subquery",
            f"Cover the sub-questions behind “{parent}”",
            f"To answer “{parent}”, engines also search {_join(listed, 5)}"
            + (f" (and {len(group) - 5} more)" if len(group) > 5 else "")
            + f". Asked on its own, {who}'s answer to "
            + ("it" if one else "each")
            + " didn't name or cite you (1 sample"
            + ("" if one else " each") + ")"
            + (f"; {'it' if one else 'they'} named or cited {_join(winners)}." if winners
               else "."),
            0, *_ev("subsearch"),
            ["Answer each sub-question in its own section (or page), first lines under "
             "a clear heading",
             "State the facts they ask about explicitly: numbers, prices, dates",
             "Search each one yourself and see which pages come up: one re-asked answer "
             "doesn't show what the search returns"],
            query_text=parent, link="/dashboard/fanout", category="content", control="own",
            effort="days", speed="weeks",
            targets=[{"kind": "Sub-question", "label": sh.shard_text,
                      "note": _probe_note(sh) + (
                          f"; it named or cited {_join(list(sh.winners), 2)}"
                          if sh.winners else "")}
                     for sh in group[:6]])
        # One re-asked answer per sub-search: a pointer. A share of the
        # question's answers still counts as at stake where the brand is
        # named today, larger when that one answer named a rival.
        plays.append(_rank(p, uni, uni.for_query(parent),
                           directness=odds.DIRECTNESS_SUBSEARCH_ONE_SAMPLE,
                           risk=(odds.RISK_SUBSEARCH_RIVAL_NAMED if winners
                                 else odds.RISK_SUBSEARCH),
                           floor=odds.FLOOR_SUBSEARCH))
    plays.sort(key=lambda p: (-p.impact["score"], p.gap_ref))
    return plays[:6]


# --------------------------------------------------- third-party sources ----
#
# "Get listed on these sites" is not a recommendation. A source earns a play
# only when it keeps being cited for the brand's questions while naming
# rivals, and each play names the pages, says whether the brand is on them,
# and says what route in is realistic for that kind of page. Routes that
# don't exist are said so: a published news article is not edited to add a
# brand, and nobody gets into someone else's video.

MIN_SOURCE_ANSWERS = 3   # cited in fewer answers than this is noise
MIN_SOURCE_RUNS = 2      # ...and in one run only is a one-off (when 2+ runs exist)
MAX_SOURCE_PLAYS = 8
MAX_PER_SOURCE_KIND = 3

def _source_stats(session: Session, tenant_id: int, uni: Universe) -> list[dict]:
    """Third-party sites cited on the measured answers that are worth a play:
    cited repeatedly, across runs, and alongside rivals at least twice as
    often as alongside the brand."""
    from api.dashboards_service import _owned_domains
    from engine.processing.citations import domain_is_owned

    owned = _owned_domains(session, tenant_id)
    rivals_on: dict[int, set[str]] = defaultdict(set)
    for rid, name in session.exec(
        select(col(Mention.result_id), col(Mention.entity_name))
        .join(Result, col(Result.id) == col(Mention.result_id))
        .where(*uni.conds, Mention.entity_type != "brand")
    ).all():
        rivals_on[rid].add(name)
    sites: dict[str, dict] = {}
    for rid, domain, url, cat in _citations(session, uni):
        # Rivals' own sites are "competitor": nothing to earn there.
        if cat != "other" or not domain or domain_is_owned(domain, owned):
            continue
        if rid not in uni.answers:
            continue
        s = sites.setdefault(domain, {"answers": set(), "pages": defaultdict(set)})
        s["answers"].add(rid)
        s["pages"][url].add(rid)
    out = []
    for domain, s in sites.items():
        ids: set[int] = s["answers"]
        rival_n = sum(1 for i in ids if rivals_on.get(i))
        brand_n = sum(1 for i in ids if uni.answers[i].named)
        if len(ids) < MIN_SOURCE_ANSWERS or rival_n < 2 or brand_n * 2 > rival_n:
            continue
        reach = uni.reach(ids)
        if uni.runs >= MIN_SOURCE_RUNS and reach.runs < MIN_SOURCE_RUNS:
            continue
        kind = source_kind(domain)
        if kind == "research":
            continue  # primary sources are cited, not pitched: see _research_play
        rivals = [n for n, _c in Counter(
            n for i in ids for n in rivals_on.get(i, ())).most_common(3)]
        pages = sorted(s["pages"].items(), key=lambda kv: (-len(kv[1]), kv[0]))[:4]
        out.append({"domain": domain, "kind": kind, "ids": ids, "reach": reach,
                    "rivals": rivals, "brand_n": brand_n,
                    "pages": [(url, len(rids)) for url, rids in pages]})
    return out


def _source_play(s: dict, uni: Universe, crawled: dict[str, PagePresence]) -> Play:
    domain, kind, reach = s["domain"], s["kind"], s["reach"]
    pages: list[tuple[str, int]] = s["pages"]
    q = reach.questions
    lists = [u for u, _n in pages if is_list_page(u)]
    if kind == "publisher":
        kind = "list" if lists else "article"
    top = crawled.get(pages[0][0]) if pages else None
    on_page: bool | None = top.brand_found if top is not None else None

    text = f"AI cites {domain} for {q} of your question{'s' if q != 1 else ''}"
    text += (f", in {reach.runs} of your last {uni.runs} runs."
             if uni.runs >= MIN_SOURCE_RUNS else ".")
    if s["rivals"]:
        text += f" Those answers name {_join(s['rivals'])}."
    if on_page is False:
        text += " The page cited most doesn't mention you."
    elif on_page:
        text += (" The page cited most already mentions you, so the gap is how it describes "
                 "you, not whether you're there.")

    targets = []
    for url, cited in pages:
        row = crawled.get(url)
        note = ""
        if row is not None:
            named = _join(list(row.competitors_found or []), 3)
            note = ("mentions you" if row.brand_found else "doesn't mention you") + (
                f"; names {named}" if named else "")
        targets.append({"kind": "List" if url in lists else "Cited page",
                        "label": _short_path(url), "url": url,
                        "detail": f"cited in {cited} answer{'s' if cited != 1 else ''}",
                        "note": note})

    already = ("You're already on the page cited most: check how it describes you (position, "
               "rating, facts) and get anything out of date corrected")
    directness = 1.0
    if kind == "review":
        branch, category, control, effort, speed = (
            "reviews", "reviews", "influence", "weeks", "months")
        evidence, why = _ev("reviews")
        title = f"Close the review gap on {domain}"
        steps = [
            "Claim your profile and complete it: plans, prices, categories and screenshots "
            "that match your site",
            "Get listed in the category pages these answers cite, not only on your own "
            "profile",
            "Ask recent customers for a review after a good experience; never tie a reward "
            "to a positive one (FTC fake-review rule)",
            "Reply to reviews, critical ones included, and keep the facts current",
        ]
    elif kind == "list":
        branch, category, control, effort, speed = (
            "earned", "third_party", "earn", "weeks", "months")
        evidence, why = _ev("earned")
        title = f"Get onto the {domain} list{'s' if len(lists) != 1 else ''} AI cites"
        steps = [
            "Open each page and check its date and author: lists refreshed every year take "
            "additions; a one-off article rarely changes",
            "Find out how products get on it (the writer's own testing, a submission form, "
            "or an affiliate programme) and use that route",
            "Send the writer something usable: current pricing, a trial account, original "
            "data, or a customer they can quote",
            "Disclose any paid placement; undisclosed pay-to-play is a spam risk",
            "If there is no route in, drop it and publish your own honest comparison "
            "instead",
        ]
    elif kind == "article":
        branch, category, control, effort, speed = (
            "press", "third_party", "earn", "weeks", "months")
        evidence, why = _ev("earned")
        directness = odds.DIRECTNESS_NO_ROUTE_IN  # a published article isn't edited
        title = f"Give {domain} a reason to cover you"
        text += " These are articles, not lists, so they won't be edited to add you."
        steps = [
            "Don't ask to be added to a published article: it rarely happens",
            "Note the writers and the angle of the cited pieces: they show what this "
            "outlet covers in your category",
            "Bring them something new when you have it: original data, a launch with "
            "numbers, or a customer story",
            "Re-check next month: cited articles turn over quickly, so only keep chasing "
            "outlets that stay cited",
        ]
    elif kind == "community":
        branch, category, control, effort, speed = (
            "community", "community", "influence", "hours", "weeks")
        evidence, why = _ev("community")
        title = f"Answer the {domain} threads AI quotes"
        steps = [
            "Open each cited thread: if it is archived or locked, skip it",
            "Where the question is still open, answer as a disclosed company account, with "
            "specifics: prices, limits, and who you are not right for",
            "No sock puppets and no staff posing as customers: it gets removed and can get "
            "the brand banned",
            "Answer new questions on the same topic as they appear",
        ]
    elif kind == "video":
        branch, category, control, effort, speed = (
            "video", "community", "own", "weeks", "months")
        evidence, why = _ev("community")
        directness = odds.DIRECTNESS_NO_ROUTE_IN  # your own video still has to get cited
        title = f"Publish video answers where AI cites {domain}"
        steps = [
            "You can't get into someone else's video, so make your own for these questions: "
            "one question per video, the question as the title, the answer in the first "
            "30 seconds",
            "Add chapters, a full description and accurate captions: text is what an "
            "answer can quote",
            "Paying a creator to feature you is advertising and has to be disclosed as such",
        ]
    elif kind == "reference":
        branch, category, control, effort, speed = (
            "reference", "third_party", "influence", "days", "months")
        evidence, why = _ev("reference")
        directness = odds.DIRECTNESS_NO_ROUTE_IN
        title = "Check your Wikipedia and Wikidata entries"
        steps = [
            "Check whether you have an entry at all. Without independent press coverage "
            "you won't pass Wikipedia's notability bar, so skip this until you do",
            "If the entry exists, check its facts and propose fixes on the article's talk "
            "page with independent sources",
            "Don't edit your own article or pay for undisclosed edits: both break "
            "Wikipedia's rules and get reverted",
            "Create or correct the Wikidata item: name, website, industry, founding date",
        ]
    else:  # listing
        branch, category, control, effort, speed = (
            "listing", "platforms", "own", "days", "weeks")
        evidence, why = _ev("earned")
        title = f"Fix your listing on {domain}"
        steps = [
            "Check the listing exists and matches your site: name, price, sizes, "
            "availability",
            "Fill in every attribute the listing offers; engines read listings as "
            "structured facts",
            "Ask buyers for reviews on the listing itself (never reward positive ones)",
        ]
    if on_page and kind in ("review", "list", "listing"):
        steps.insert(0, already)
        directness *= odds.DIRECTNESS_ALREADY_LISTED
    p = Play(f"source:{domain}", branch, title, text, 0, evidence, why, steps,
             link="/dashboard/citations", category=category, control=control,
             effort=effort, speed=speed, targets=targets)
    return _rank(p, uni, reach=reach, directness=directness)


def _source_plays(
    session: Session, tenant_id: int, uni: Universe | None = None
) -> list[Play]:
    uni = uni or Universe(session, tenant_id)
    stats = _source_stats(session, tenant_id, uni)
    if not stats:
        return []
    urls = [u for s in stats for u, _n in s["pages"]]
    crawled = {
        row.url: row for row in session.exec(
            select(PagePresence).where(PagePresence.tenant_id == tenant_id,
                                       PagePresence.status == "ok",
                                       col(PagePresence.url).in_(urls))
        ).all()
    }
    plays = sorted((_source_play(s, uni, crawled) for s in stats),
                   key=lambda p: (-p.impact["score"], p.gap_ref))
    kept: list[Play] = []
    per_kind: Counter[str] = Counter()
    for p in plays:
        if per_kind[p.branch] >= MAX_PER_SOURCE_KIND or len(kept) >= MAX_SOURCE_PLAYS:
            continue
        per_kind[p.branch] += 1
        kept.append(p)
    return kept


SITE_SEARCH_MIN = 5    # searches inside ONE rival's sites before it is worth a play
SITE_SEARCH_RATIO = 2  # ...and at least this many times the searches inside yours

# Steps the site-wide "state your facts on your own site" plays share, worded
# once so that when two of them fire they fold into one card (_merge_jobs)
# without saying the same thing twice.
_STEP_FACTS_IN_TEXT = ("Put prices, plans and policies in page text with an updated date, not "
                       "only in images or scripts")
_STEP_PUBLIC_PAGES = ("Make sure help, docs and pricing pages are public HTML that AI search "
                      "bots can reach (AI Agents tab)")
_SITEWIDE_JOB = "own_site_facts"


def _site_search_play(
    session: Session, tenant_id: int, uni: Universe | None = None
) -> list[Play]:
    """Engines search inside one rival's site materially more than inside
    the brand's. Compared rival by rival: all rivals pooled against one brand
    is nearly always the bigger number, whatever the engines do."""
    from api.site_search_service import site_searches

    s = site_searches(session, tenant_id)
    if not s["has_domains"]:
        return []
    ahead = [t for t in s["targets"] if t["kind"] == "competitor"
             and t["count"] >= SITE_SEARCH_MIN
             and t["count"] >= SITE_SEARCH_RATIO * max(s["owned"], 1)]
    if not ahead:
        return []
    uni = uni or Universe(session, tenant_id)
    top, others = ahead[0], ahead[1:3]
    asks = top["top_asks"][:4]
    times = f"{s['owned']} time{'s' if s['owned'] != 1 else ''}"
    also_ahead = [f"{t['name']}'s ({t['count']})" for t in others]
    p = Play(
        "site_search:rivals", "owned",
        f"Answer on your site what engines look up on {top['name']}'s site",
        f"While answering your questions, engines searched inside {top['name']}'s sites "
        f"{top['count']} times and inside yours {times} in the last {s['days']} days."
        + (f" Also {_join(also_ahead)}." if also_ahead else "")
        + (f" On {top['name']}'s they looked for {_join([f'“{a}”' for a in asks], 4)}."
           if asks else ""),
        0, *_ev("site_search"),
        [f"Check each thing engines look up on {top['name']}'s site (listed), and make sure "
         "a page on your site answers it plainly in the first lines",
         _STEP_FACTS_IN_TEXT, _STEP_PUBLIC_PAGES],
        link="/dashboard/pages", category="content", control="own", effort="days",
        speed="weeks", job=_SITEWIDE_JOB,  # always carries the card (_JOB_ORDER)
        targets=[{"kind": "Looked up on a rival's site", "label": a, "note": top["name"]}
                 for a in asks]
        + [{"kind": "Site searched", "label": t["name"], "detail": f"{t['count']}×"}
           for t in ahead[:3]]
        + [{"kind": "Site searched", "label": "Your site", "detail": f"{s['owned']}×"}])
    # Site-limited searches are measured on ChatGPT's answers.
    return [_rank(p, uni, uni.for_families(("chatgpt",)),
                  directness=odds.DIRECTNESS_SITE_SEARCH, floor=odds.FLOOR_SITE_SEARCH)]


RESEARCH_MIN = 3  # research citations before the play fires
RESEARCH_SHARE = 0.08  # ...and at least this share of all citations


def _research_play(
    session: Session, tenant_id: int, uni: Universe | None = None
) -> list[Play]:
    """Studies and official data are a real share of what answers cite here."""
    from api.dashboards_service import _latest_results_by_variant
    from engine.processing.citations import classify_source_type

    latest = _latest_results_by_variant(session, tenant_id, ResultVariant.search,
                                        scope="competitive")
    ids = [r.id for r in latest.values() if r.id is not None]
    if not ids:
        return []
    domains = session.exec(
        select(col(Citation.domain)).where(col(Citation.result_id).in_(ids))
    ).all()
    research = Counter(d for d in domains if classify_source_type(d) == "research")
    n = sum(research.values())
    if n < RESEARCH_MIN or n < RESEARCH_SHARE * len(domains):
        return []
    uni = uni or Universe(session, tenant_id)
    top = [d for d, _c in research.most_common(4)]
    # Only the counts are stated: what engines prefer to cite is not something
    # measured here, and the registry's claim says which part is reasoning.
    measured = (f"answers to your questions cite studies and official data: {_join(top, 4)} "
                f"({n} of {len(domains)} citations in the latest run).")
    link_step = ("On pages that make a claim (ingredients, results, safety, prices), link the "
                 "study or official source behind it, and say what it found in plain words")
    p = Play(
        "sources:research", "evidence", "Back your claims with primary evidence",
        measured[0].upper() + measured[1:],
        0, *_ev("primary_sources"),
        [link_step,
         "Publish your own data where you have it: tests, surveys, product data, with "
         "method and date",
         "Don't overstate what a study shows; health and safety claims need review before "
         "publishing"],
        link="/dashboard/citations", category="content", control="own", effort="days",
        speed="weeks", job=_SITEWIDE_JOB,
        also="Also, " + measured, also_steps=[link_step],
        targets=[{"kind": "Primary source cited", "label": d,
                  "detail": f"{research[d]}×"} for d in top])
    cited = {rid for rid, domain, _url, _cat in _citations(session, uni)
             if domain and classify_source_type(domain) == "research"}
    return [_rank(p, uni, cited, directness=odds.DIRECTNESS_PRIMARY_SOURCES,
                  floor=odds.FLOOR_PRIMARY_SOURCES)]


# Muse steps, shared: the Meta AI play carries the first two for brands that
# sell products (Muse shops on top of the same model), the Muse play all.
_MUSE_STEPS = [
    "If you sell products: check the well-known retailers that stock you list you "
    "correctly (name, price, sizes, stock), since a shopping agent can buy through them",
    "Make the product pages a shopping agent lands on easy to read: price, stock, sizes "
    "and shipping in plain text on the page, not only in images or scripts",
    "Keep your Meta catalog current, and turn on agentic checkout for it if Meta offers "
    "it to you",
]


def _meta_play(session: Session, tenant_id: int, uni: Universe | None = None) -> list[Play]:
    """A Meta engine names the brand less often than the other engines' answers
    do: Meta AI (measured by API) or Muse (imported captures)."""
    from api.dashboards.measurement import mention_rates
    from engine.processing.stats import change_verdict

    engines = mention_rates(session, tenant_id)["engines"]
    meta_codes = {SurfaceCode.meta_api, SurfaceCode.meta_muse}
    # Meta's answers aren't forced to search, so compare them with what users get
    # elsewhere: the unforced answers of engines that are forced to search.
    others = [e["unforced"] for e in engines
              if e["surface"] not in meta_codes and e.get("unforced")]
    k, n = sum(u["mentioned"] for u in others), sum(u["answers"] for u in others)
    plays: list[Play] = []
    for e in engines:
        if e["surface"] not in meta_codes or not n:
            continue
        if change_verdict(k, n, e["mentioned"], e["answers"])["verdict"] != "down":
            continue
        uni = uni or Universe(session, tenant_id)
        surface = str(e["surface"])
        ids = uni.where(lambda a, s=surface: a.surface == s)
        rest = f"the other engines do in {round(100 * k / n, 1)}%."
        if e["surface"] == SurfaceCode.meta_api:
            p = Play(
                "meta:gap", "meta", "Close the gap on Meta AI",
                f"Meta AI names you in {e['rate']}% of its answers "
                f"({e['answers']} answers); {rest}",
                0, *_ev("meta"),
                ["Check robots.txt and your CDN let meta-webindexer crawl the site (AI "
                 "Agents tab shows whether it visits)",
                 "Keep your Facebook and Instagram business pages current: products, "
                 "prices, hours and a link to the matching page on your site",
                 "If you sell online, check your products reach Meta: a catalog in "
                 "Commerce Manager, or the Meta channel in Shopify's Agentic Storefronts",
                 *_MUSE_STEPS[:2]],
                link="/dashboard/engines", category="platforms", control="own",
                effort="days", speed="weeks")
        else:
            p = Play(
                "meta:muse_gap", "meta", "Close the gap on Muse",
                f"Muse names you in {e['rate']}% of the imported answers "
                f"({e['answers']} answers); {rest}",
                0, *_ev("meta"),
                [*_MUSE_STEPS,
                 "Check robots.txt and your CDN don't block Meta-ExternalFetcher, which "
                 "fetches pages when a user's request needs them"],
                link="/dashboard/engines", category="platforms", control="own",
                effort="days", speed="weeks")
        plays.append(_rank(p, uni, ids, directness=odds.DIRECTNESS_META,
                           floor=odds.FLOOR_META))
    return plays


def _owned_docs_play(
    session: Session, tenant_id: int, plan: dict, uni: Universe | None = None
) -> list[Play]:
    """ChatGPT's answers to the brand's questions rarely cite the brand's own
    pages. Help, docs and pricing pages are where a brand states its facts,
    so they are the place to start; that is our reasoning (api/evidence.py,
    "owned_docs"), and the card states only the measured share."""
    from api.dashboards_service import _latest_results_by_variant

    # Agent coding prompts count here: they are where docs get cited most.
    latest = _latest_results_by_variant(session, tenant_id, ResultVariant.search,
                                        scope="unbranded")
    ids = [r.id for r in latest.values()
           if r.id is not None and str(r.surface) in _CHATGPT_SURFACES]
    if not ids:
        return []
    cats = session.exec(
        select(col(Citation.source_category)).where(col(Citation.result_id).in_(ids))
    ).all()
    if len(cats) < 20:
        return []
    own = sum(1 for c in cats if c == "brand")
    share = own / len(cats)
    if share >= 0.10:
        return []
    uni = uni or Universe(session, tenant_id)
    measured = (f"{own} of ChatGPT's {len(cats)} citations on your questions in the latest "
                "run point at your own site.")
    p = Play(
        "owned:chatgpt_docs", "owned",
        "Make your help, docs and pricing pages ChatGPT-ready",
        measured,
        0, *_ev("owned_docs"),
        [_STEP_PUBLIC_PAGES,
         "One page per real customer question, answer first",
         _STEP_FACTS_IN_TEXT,
         "Keep plan names, prices and limits identical across pricing, docs and help"],
        link="/dashboard/citations", category="content", control="own", effort="days",
        speed="weeks", job=_SITEWIDE_JOB, also=measured,
        also_steps=[_STEP_PUBLIC_PAGES, _STEP_FACTS_IN_TEXT,
                    "Keep plan names, prices and limits identical across pricing, docs and "
                    "help"])
    # A site-wide habit, not a fix aimed at particular answers.
    return [_rank(p, uni, uni.for_families(("chatgpt",)),
                  directness=odds.DIRECTNESS_OWNED_DOCS, floor=odds.FLOOR_OWNED_DOCS)]


OBJECTION_MIN_ANSWERS = 5  # fewer answers than this is a turn of phrase, not a pattern
MAX_OBJECTION_PLAYS = 2
_GENERAL_THEMES = ("Price", "Features", "Reputation")


def _objection_plays(
    session: Session, tenant_id: int, uni_all: Universe | None = None
) -> list[Play]:
    """The caveat engines attach when they do name the brand ("...but support
    can be slow"). Being named with a caveat is not being recommended, and
    the caveat has sources that can be found and answered."""
    from api.answer_shape_service import objections_by_theme
    from api.dashboards_service import _owned_domains
    from engine.processing.citations import domain_is_owned

    if uni_all is None:
        return []
    found = {
        theme: {**hit, "ids": {i for i in hit["ids"] if i in uni_all.answers}}
        for theme, hit in objections_by_theme(session, tenant_id, uni_all.conds).items()
    }
    # Most answers first; at equal counts the specific theme ("renewals")
    # before the general one it is usually read off the same sentence with
    # ("price").
    order = sorted((t for t, h in found.items() if len(h["ids"]) >= OBJECTION_MIN_ANSWERS),
                   key=lambda t: (-len(found[t]["ids"]), t in _GENERAL_THEMES, t))
    themes: list[str] = []
    for theme in order:
        ids = found[theme]["ids"]
        same = any(len(ids & found[kept]["ids"]) >= 0.8 * min(len(ids), len(found[kept]["ids"]))
                   for kept in themes)
        if not same and len(themes) < MAX_OBJECTION_PLAYS:
            themes.append(theme)
    if not themes:
        return []
    owned = _owned_domains(session, tenant_id)
    named = sum(1 for a in uni_all.answers.values() if a.named)
    plays = []
    for theme in themes:
        ids: set[int] = found[theme]["ids"]
        examples: list[str] = found[theme]["examples"]
        # Where the caveat is likely to come from: the pages those answers cite.
        cited: Counter[str] = Counter()
        own_cited: Counter[str] = Counter()
        for rid, domain, url, cat in _citations(session, uni_all):
            if rid not in ids or not url:
                continue
            if domain_is_owned(domain, owned):
                own_cited[url] += 1
            elif cat == "other":  # a rival's own site won't take a correction
                cited[url] += 1
        sources = [u for u, _n in cited.most_common(3)]
        what = theme.lower()
        p = Play(
            f"objection:{theme}", "objection",
            f"Answer the {what} caveat AI attaches to your name",
            f"When engines name you, {len(ids)} answers add a caveat about {what}"
            + (f", for example: “{examples[0]}”" if examples else "") + ".",
            0, *_ev("objection"),
            ["Read the answers that say it (the examples are quoted here) and open the pages "
             "they cite: that is where the wording comes from",
             "If it is out of date, publish the current fact on your own page, with a number "
             "and a date, and ask the cited page for a correction",
             "If it is true, say so on your own page: who it matters for and what you do "
             "about it. Otherwise the reviewers' wording is the only one engines can quote",
             "Ask customers whose experience was different to say so in a review on the "
             "sites cited (never reward a positive one)"],
            link="/dashboard/answers", category="positioning", control="influence",
            effort="days", speed="months",
            targets=[*({"kind": "AI says", "label": e} for e in examples),
                     *({"kind": "Cited beside it", "label": _short_path(u), "url": u,
                        "detail": f"{cited[u]}×"} for u in sources),
                     *({"kind": "Your page", "label": _short_path(u), "url": u,
                        "detail": f"{n}×", "note": "cited in those answers"}
                       for u, n in own_cited.most_common(1))])
        reach = uni_all.reach(ids, problem=lambda _a: True)
        basis = (f"Said in {reach.answers} of the {named:,} answers that name you in the last "
                 f"28 days ({engines_phrase(reach.families)}).") if reach.answers else ""
        plays.append(_rank(p, uni_all, reach=reach, directness=odds.DIRECTNESS_OBJECTION,
                           basis=basis, at_stake=True))
    return plays


def _strategy_play(session: Session, tenant_id: int) -> list[Play]:
    """One pinned line of framing, not a ranked task: what to concentrate on
    given how often the brand is named at all."""
    from api.dashboards_service import mention_rates

    overall = mention_rates(session, tenant_id).get("overall") or {}
    n, rate = overall.get("answers", 0), overall.get("rate", 0.0)
    if n < 30:
        return []
    if rate < 20:
        title, text, steps = (
            "Focus: get found at all",
            f"You're named in {rate}% of answers on your category questions. Engines aren't "
            "finding you yet, so on-page polish won't move much.",
            ["Make sure every AI search bot can reach the site (AI Agents tab)",
             "Cover the sub-questions engines search on your own pages, with prices and "
             "dates stated plainly (Fan-out tab)",
             "Then get onto the third-party lists, reviews and directories engines "
             "already cite"])
    elif rate < 70:
        title, text, steps = (
            "Focus: turn mentions into recommendations",
            f"You're named in {rate}% of answers. Being named is not the same as being "
            "recommended, so work on how you're positioned for each type of buyer.",
            ["Check which personas and questions name rivals first (Personas tab)",
             "Publish honest comparisons that say who you're best for",
             "Close rating gaps on the review sites engines cite"])
    else:
        title, text, steps = (
            "Focus: defend accuracy and freshness",
            f"You're named in {rate}% of answers. The risk now is engines getting your "
            "facts wrong or citing stale pages.",
            ["Keep the fact sheet current so accuracy checks catch errors (Brand tab)",
             "Refresh any page that loses a citation within a week",
             "Watch for rivals gaining on the questions you lead"])
    return [Play("strategy", "strategy", title, text, 100, *_ev("strategy"),
                 steps, link="/dashboard")]


def _own_page_plays(
    session: Session, tenant_id: int, uni: Universe | None = None,
    uni_all: Universe | None = None, claimed: frozenset[str] = frozenset(),
) -> list[Play]:
    """Plays about the brand's own pages. `claimed` are pages another play
    already covers (a lost citation, errors for bots): they are left out of
    the catch-all health play so a page is never two cards."""
    from api.own_pages_service import own_pages

    rep = own_pages(session, tenant_id)
    plays: list[Play] = []
    own_play: set[str] = set(claimed)
    cited_by = _own_page_answers(session, uni_all) if uni_all is not None else {}

    def citing(path: str) -> Reach | None:
        """Answers that cite this page: all of them are at stake."""
        if uni_all is None:
            return None
        return uni_all.reach(cited_by.get(path, ()), problem=lambda _a: True)

    def basis(reach: Reach | None, otherwise: str, many: bool = False) -> str:
        if reach is not None and reach.answers:
            return (f"{reach.answers} answers in the last 28 days cite "
                    f"{'these pages' if many else 'this page'} "
                    f"({engines_phrase(reach.families)}).")
        return otherwise

    for r in rep["pages"]:
        if not r["fact_conflicts"]:
            continue
        c = r["fact_conflicts"][0]
        rule = c.get("label") or (
            f"never say “{c['expected']}”" if _is_disallowed(c)
            else f"{c['subject']} is {c['expected']}")
        said = (f"“{c['stated']}”" if _is_disallowed(c)
                else f"{c['subject']} is {c['stated']}")
        fix = (f"Remove “{c['stated']}” from {r['path']}" if _is_disallowed(c)
               else f"Correct {c['subject']} on {r['path']}")
        p = Play(
            f"own_page:facts:{r['path']}", "own_page", fix,
            f"{r['path']} says {said}; your fact sheet: {rule}. AI answers read this page"
            + (f" (cited {r['cited']}× lately)." if r["cited"] else "."),
            0, *_ev("own_pages"),
            ["Correct the statement on the page (or the fact sheet, if the page is right)",
             "Show an 'Updated <month year>' date on the page", _RECRAWL],
            link="/dashboard/pages", category="accuracy", control="own", effort="hours",
            speed="weeks", page=_path_of(r["path"]), kind="facts", fact_id=c.get("fact_id"),
            also=f"{r['path']} itself says {said}.",
            also_steps=[f"Correct the statement on {r['path']} and show an 'Updated "
                        "<month year>' date"],
            data={"path": r["path"], "said": said, "rule": rule, "fix": fix})
        own_play.add(p.page)
        reach = citing(r["path"])
        plays.append(_rank(p, uni_all, reach=reach, severity=odds.SEVERITY_WRONG_FACT,
                           floor=odds.FLOOR_WRONG_FACT_ON_OWN_PAGE, at_stake=True,
                           basis=basis(reach, "Your own page states something your fact "
                                              "sheet says is wrong.")))
    for r in rep["pages"]:
        if "noindex" in r["flags"]:
            p = Play(
                f"own_page:noindex:{r['path']}", "own_page",
                f"Remove noindex from {r['path']}",
                f"{r['path']} carries a noindex tag, so Google, Bing and Brave drop it from "
                "their indexes and no engine that searches can retrieve it"
                + (f", though answers cited it {r['cited']}× lately." if r["cited"] else "."),
                0, *_ev("noindex"),
                ["Remove the noindex meta tag or X-Robots-Tag header from the page",
                 "Check the page's canonical points at itself", _RECRAWL],
                link="/dashboard/pages", category="structure", control="own",
                effort="hours", speed="days", page=_path_of(r["path"]), kind="noindex",
                also="It also carries a noindex tag, which keeps it out of every search "
                     "index.",
                also_steps=["Remove the noindex meta tag or X-Robots-Tag header from the "
                            "page"])
            own_play.add(p.page)
            reach = citing(r["path"])
            plays.append(_rank(p, uni_all, reach=reach, floor=odds.FLOOR_NOINDEX,
                               at_stake=True,
                               basis=basis(reach, "No engine that searches can retrieve "
                                                  "this page while the tag is there.")))
        elif "not in Brave" in r["flags"]:
            p = Play(
                f"own_page:brave:{r['path']}", "own_page",
                f"Submit {r['path']} to Brave",
                f"Brave didn't return {r['path']} when searched for its own URL. That is "
                "one search, not a test of Brave's index, but Claude's web search runs on "
                "Brave, so a page Brave doesn't hold is less likely to be cited there"
                + (f". Other engines cited it {r['cited']}× lately." if r["cited"] else "."),
                0, *_ev("access"),
                ["Confirm Googlebot can crawl the page (URL Inspection in Search Console): "
                 "Brave's crawler follows Googlebot's rules",
                 "Submit the exact URL on Brave's 'Brave Search crawler' help page",
                 "Link to the page from related product and resource pages",
                 "Re-check with site:yourdomain \"page title\" on search.brave.com after a week"],
                link="/dashboard/pages", category="structure", control="own",
                effort="hours", speed="weeks", page=_path_of(r["path"]), kind="brave",
                also="Brave, which Claude's search runs on, didn't return it when searched "
                     "for its own URL.",
                also_steps=["Submit the exact URL on Brave's 'Brave Search crawler' help "
                            "page"])
            own_play.add(p.page)
            # One page on one engine: Claude's answers, lightly.
            ids = uni.for_families(("claude",)) if uni is not None else None
            plays.append(_rank(p, uni, ids, directness=odds.DIRECTNESS_BRAVE,
                               floor=odds.FLOOR_BRAVE,
                               basis="Brave didn't return this page when searched for its "
                                     "own URL. Claude's search runs on Brave."))
    weak = [r for r in rep["pages"]
            if {"unreachable", "stale", "errors for AI bots"} & set(r["flags"])
            and _path_of(r["path"]) not in own_play]
    if weak:
        paths = [r["path"] for r in weak]
        p = Play(
            "own_page:health", "own_page",
            (f"Fix {paths[0]}: AI answers rely on it" if len(weak) == 1
             else f"Fix {len(weak)} of your own pages AI answers rely on"),
            f"{_join(paths, 4)}" + (f" and {len(paths) - 4} more" if len(paths) > 4 else "")
            + (" is" if len(weak) == 1 else " are")
            + " unreachable, erroring for AI bots, or showing no sign of being current.",
            0, *_ev("own_pages"),
            ["Fix errors and redirects first: an engine can't quote a page it can't load",
             "Refresh numbers and examples; add a visible 'Updated <month year>'",
             "Keep plan names and prices identical across pricing, docs and help pages"],
            link="/dashboard/pages",
            category=("structure" if any({"unreachable", "errors for AI bots"} & set(r["flags"])
                                         for r in weak) else "content"),
            control="own", effort="days", speed="weeks",
            targets=[{"kind": "Your page", "label": r["path"],
                      "note": _join([f for f in r["flags"]
                                     if f in ("unreachable", "stale", "errors for AI bots")], 3),
                      "detail": f"cited {r['cited']}×" if r["cited"] else ""}
                     for r in weak[:8]])
        reach = (uni_all.reach({i for path in paths for i in cited_by.get(path, ())},
                               problem=lambda _a: True) if uni_all is not None else None)
        plays.append(_rank(p, uni_all, reach=reach, directness=odds.DIRECTNESS_PAGE_HEALTH,
                           floor=odds.FLOOR_PAGE_HEALTH, at_stake=True,
                           basis=basis(reach, "AI answers rely on these pages; none cited "
                                              "them in the last 28 days.", many=True)))
    return plays


def _model_change_plays(session: Session, tenant_id: int) -> list[Play]:
    """A notice, not a task: it changes how to read the numbers."""
    from api.answer_shape_service import model_timeline

    recent = (datetime.now(UTC) - timedelta(days=21)).date().isoformat()
    plays = []
    for ch in model_timeline(session, tenant_id):
        if ch["since"] < recent:
            continue
        plays.append(Play(
            f"model_change:{ch['surface']}:{ch['model']}", "model_change",
            f"{ch['label']} switched to {ch['model']}",
            f"Since {ch['since']}, {ch['label']} answers with {ch['model']}. Search and "
            "citing behaviour can shift overnight with a new model.",
            _SETUP_PRIORITY, *_ev("model_change"),
            ["Open Answer Shape and compare this engine before and after the switch",
             "Hold off judging content changes shipped around this date until a few "
             "runs on the new model are in"],
            link="/dashboard/answers", category="setup"))
    return plays


# Setup plays and notices carry no projected impact; they sort under every
# ranked play and the page lists them apart.
_SETUP_PRIORITY = 0


# ------------------------------------------------------- one card per job ----
#
# Several signals can point at the same job: answers repeat a wrong price and
# the brand's own help page is where it is written; a page errors for bots
# and has lost its citation. Each signal still generates its own play (so its
# status and history survive), but one of them carries the card and the rest
# are folded into it. Which one carries is decided by what is wrong, never by
# score, so the card doesn't change identity from run to run.
_KIND_ORDER = {"facts": 0, "noindex": 1, "error": 2, "brave": 3, "lost": 4}
_EFFORT_ORDER = {"": 0, "hours": 1, "days": 2, "weeks": 3}
_JOB_ORDER = {"site_search:rivals": 0, "owned:chatgpt_docs": 1, "sources:research": 2}


def _is_tail(step: str) -> bool:
    """Steps that close a job: the recrawl request and the re-check."""
    return step == _RECRAWL or step.startswith("Re-check")


def _absorb(head: Play, member: Play, steps: list[str] | None = None) -> None:
    """Fold `member` into `head`: its sentence, its steps, its targets. The
    card ranks at the larger of the two stakes."""
    member.merged_into = head.gap_ref
    if member.also:
        head.action_text = f"{head.action_text.rstrip()} {member.also}"
    body = [s for s in head.steps if not _is_tail(s)]
    tail = [s for s in head.steps if _is_tail(s)]
    for step in (steps if steps is not None else member.also_steps or member.steps):
        if step not in body and step not in tail:
            (tail if _is_tail(step) else body).append(step)
    head.steps = body + tail
    seen = {(t.get("kind"), t.get("label")) for t in head.targets}
    head.targets = head.targets + [t for t in member.targets
                                   if (t.get("kind"), t.get("label")) not in seen]
    if (member.impact or {}).get("score", 0) > (head.impact or {}).get("score", 0):
        head.impact, head.priority = dict(member.impact), member.priority
    if _EFFORT_ORDER.get(member.effort, 0) > _EFFORT_ORDER.get(head.effort, 0):
        head.effort = member.effort
    if member.scope and not head.scope:
        head.scope = dict(member.scope)
    elif member.scope:
        # An empty list means "all of them", so it wins a union.
        head.scope = {
            key: ([] if not head.scope.get(key) or not member.scope.get(key)
                  else sorted({*head.scope[key], *member.scope[key]}))
            for key in ("questions", "families")
        }


def _merge_jobs(plays: list[Play]) -> dict[str, Play]:
    """Fold plays that are the same job into one card. Returns the play that
    carries each of the brand's pages, by path."""
    heads: dict[str, Play] = {}
    # A wrong fact AI repeats, and the brand's own page that states it: one
    # job, and the card names the page to correct.
    by_fact = {p.fact_id: p for p in plays if p.branch == "accuracy" and p.fact_id is not None}
    for p in plays:
        acc = (by_fact.get(p.fact_id)
               if p.kind == "facts" and p.fact_id is not None else None)
        if acc is None:
            continue
        d, a = p.data, acc.data
        if not acc.page:
            acc.page = p.page
            acc.title = d["fix"]
            acc.action_text = (f"{d['path']} says {d['said']}; your fact sheet: {d['rule']}. "
                               f"{_join(a['engines'], 4)} repeat it in their answers.")
            acc.control = "own"
            acc.evidence, acc.why = _ev("accuracy_own")
            acc.link = "/dashboard/pages"
            acc.steps = [
                f"Correct the statement on {d['path']} (or the fact sheet, if the page is "
                "right) and show an 'Updated <month year>' date",
                *([f"Then ask for a correction on the other pages those answers cite: "
                   f"{_join(a['others'], 3)}"] if a.get("others") else []),
                *[s for s in acc.steps if _is_tail(s)],
            ]
            acc.targets = [{"kind": "Your page", "label": d["path"], "note": f"says {d['said']}"},
                           *[t for t in acc.targets if not str(t.get("label", "")).endswith(
                               d["path"])]]
            p.also = ""
            _absorb(acc, p, steps=[])
        else:
            _absorb(acc, p)
        heads.setdefault(p.page, acc)
    # Everything else about one page, in order of what is wrong with it.
    by_page: dict[str, list[Play]] = defaultdict(list)
    for p in plays:
        if p.page and p.kind and not p.merged_into:
            by_page[p.page].append(p)
    for path, group in by_page.items():
        group.sort(key=lambda p: (_KIND_ORDER.get(p.kind, 9), p.gap_ref))
        head = heads.get(path)
        if head is None:
            head = heads[path] = group[0]
        for member in group:
            if member is not head:
                _absorb(head, member)
    # The site-wide "state your facts on your own site" plays (engines look
    # things up on a rival's site, few citations point at the brand's site,
    # answers cite primary sources): when more than one fires they ask for
    # the same kind of work on the same pages, so they are one card. The
    # order is fixed (most specific signal first), never the score.
    sitewide = sorted((p for p in plays if p.job and not p.merged_into),
                      key=lambda p: (p.job, _JOB_ORDER.get(p.gap_ref, 9), p.gap_ref))
    job_heads: dict[str, Play] = {}
    for p in sitewide:
        head = job_heads.setdefault(p.job, p)
        if head is not p:
            _absorb(head, p)
    # A question's page job on a page that also has a problem card (it errors,
    # it is noindexed, it states a wrong fact): rewriting it waits on that fix.
    for p in plays:
        head = heads.get(p.page) if p.branch in ("web_search", "aio") and p.page else None
        if head is not None and head is not p and head.kind in ("facts", "noindex", "error"):
            p.steps.insert(0, f"First: {head.title[0].lower()}{head.title[1:]} (its own card); "
                              "an engine can't use a page it can't load or index")
    return heads


class _KeepExisting(Exception):  # noqa: N818 — a signal, not an error
    """Raised by a play source that can't judge its plays right now (data
    missing or stale): its `plays` are added, and the plays it already had
    are left exactly as they are instead of being auto-resolved."""

    def __init__(self, plays: list[Play]) -> None:
        super().__init__("keep existing")
        self.plays = plays


# Which kinds of play each source owns, so a source that failed or can't
# judge leaves its own plays alone.
_SOURCE_BRANCHES = {
    "query": {"web_search", "training", "aio"},
    "accuracy": {"accuracy"},
    "agents": {"crawler_access", "broken_page", "read_not_cited", "connect_logs"},
    "refresh": {"refresh"},
    "subquery": {"subquery"},
    "sources": {"reviews", "earned", "press", "community", "video", "reference", "listing"},
    "owned_docs": {"owned"},
    "strategy": {"strategy"},
    "own_pages": {"own_page"},
    "model_change": {"model_change"},
    "site_search": {"owned"},
    "research": {"evidence"},
    "meta": {"meta"},
    "objection": {"objection"},
}


def _run_source(
    session: Session, name: str, fn: Callable[[], list[Play]], frozen: set[str]
) -> list[Play]:
    """Run one play source inside a savepoint. A failure (logged) or a
    _KeepExisting freezes that source's branches: its existing plays keep
    their status instead of being resolved by a missing signal. The savepoint
    keeps a SQL error in one source from aborting the whole transaction."""
    try:
        with session.begin_nested():
            return fn()
    except _KeepExisting as keep:
        frozen.update(_SOURCE_BRANCHES[name])
        return keep.plays
    except Exception:  # noqa: BLE001
        log.exception("recommendations: %s plays failed", name)
        frozen.update(_SOURCE_BRANCHES[name])
        return []


def generate_recommendations(session: Session, tenant: Tenant) -> int:
    """Rebuild the playbook. Returns the number of open (open/in_progress) plays.

    Plays are ranked with the odds as the measured outcomes have moved them
    (api.learning_service): each card's impact record then carries `learned`
    ({kind, trials, successes, factor}) where that changed its score."""
    with learning_service.learned_ranking(session):
        return _generate(session, tenant)


def _generate(session: Session, tenant: Tenant) -> int:
    from api.dashboards_service import action_plan

    assert tenant.id is not None
    tenant_id = tenant.id
    try:
        with session.begin_nested():
            plan_d: dict = action_plan(session, tenant_id)
    except Exception:  # noqa: BLE001 — degrade to the plays that don't need it
        log.exception("recommendations: action plan failed")
        plan_d = {}
    # The measured answers every play is ranked against: the headline's
    # population, and everything (branded questions too) for the plays about
    # the brand's own pages and facts. Without them plays still generate,
    # ranked by their floors.
    uni: Universe | None
    uni_all: Universe | None
    try:
        with session.begin_nested():
            uni = Universe(session, tenant_id)
            uni_all = Universe(session, tenant_id, scope="all")
    except Exception:  # noqa: BLE001
        log.exception("recommendations: answer universe failed")
        uni = uni_all = None

    frozen: set[str] = set()
    if not plan_d:
        frozen |= _SOURCE_BRANCHES["refresh"]
    plays: list[Play] = _run_source(
        session, "query", lambda: _query_plays(session, tenant_id, plan_d, uni), frozen)
    # Questions with a page play carry their sub-questions on it.
    covered = frozenset(p.query_text for p in plays if p.branch in ("web_search", "aio"))
    sources: list[tuple[str, Callable[[], list[Play]]]] = [
        ("accuracy", lambda: _accuracy_plays(session, tenant_id, uni_all)),
        ("agents", lambda: _agent_plays(session, tenant_id, uni, uni_all)),
        ("refresh", lambda: _refresh_plays(plan_d, uni, session)),
        ("subquery", lambda: _subquery_plays(session, tenant_id, uni, covered)),
        ("sources", lambda: _source_plays(session, tenant_id, uni)),
        ("owned_docs", lambda: _owned_docs_play(session, tenant_id, plan_d, uni)),
        ("site_search", lambda: _site_search_play(session, tenant_id, uni)),
        ("research", lambda: _research_play(session, tenant_id, uni)),
        ("meta", lambda: _meta_play(session, tenant_id, uni)),
        ("objection", lambda: _objection_plays(session, tenant_id, uni_all)),
        ("strategy", lambda: _strategy_play(session, tenant_id)),
        ("own_pages", lambda: _own_page_plays(
            session, tenant_id, uni, uni_all,
            claimed=frozenset(p.page for p in plays if p.page))),
        ("model_change", lambda: _model_change_plays(session, tenant_id)),
    ]
    for name, fn in sources:
        plays += _run_source(session, name, fn, frozen)
    heads = _merge_jobs(plays)

    # A lost citation stays a to-do until the page is cited again, not just
    # until it drops out of the latest two-run comparison.
    protect = plan_d.get("protect") or {}
    still_lost: set[str] = set()
    if "latest_cited" in protect:
        cited_now = set(protect["latest_cited"])
        still_lost = {
            r.gap_ref for r in session.exec(
                select(Recommendation).where(
                    Recommendation.tenant_id == tenant_id,
                    Recommendation.branch == "refresh",
                    col(Recommendation.status).in_(
                        [RecommendationStatus.open, RecommendationStatus.in_progress]),
                )
            ).all()
            if r.gap_ref.removeprefix("refresh:") not in cited_now
        }

    existing = {
        r.gap_ref: r
        for r in session.exec(
            select(Recommendation).where(Recommendation.tenant_id == tenant_id)
            .order_by(col(Recommendation.id))
        ).all()
    }
    open_count = 0
    seen: set[str] = set()
    for p in plays:
        if p.gap_ref in seen:
            continue
        seen.add(p.gap_ref)
        rec = existing.pop(p.gap_ref, None)
        if rec is None:
            rec = Recommendation(tenant_id=tenant_id, gap_ref=p.gap_ref, branch=p.branch,
                                 action_text=p.action_text)
        elif rec.status == RecommendationStatus.resolved:
            rec.status = RecommendationStatus.open  # the gap came back
        # Text and ranking follow the latest data; the human's status is kept.
        rec.branch, rec.title, rec.action_text = p.branch, p.title, p.action_text
        rec.priority, rec.evidence, rec.why = p.priority, p.evidence, p.why
        rec.steps, rec.query_text, rec.link = list(p.steps), p.query_text, p.link
        rec.category, rec.control, rec.effort, rec.speed = (
            p.category, p.control, p.effort, p.speed)
        rec.impact, rec.targets, rec.scope = dict(p.impact), list(p.targets), dict(p.scope)
        rec.merged_into = p.merged_into
        rec.updated_at = utcnow()
        session.add(rec)
        if rec.status in _LIVE and not rec.merged_into:
            open_count += 1

    # Anything left no longer matches a live gap: auto-resolve unless a human
    # already closed it, its source couldn't judge this time, or it's a lost
    # citation that hasn't been won back.
    for rec in existing.values():
        if rec.status in HAND_STATUSES or rec.status == RecommendationStatus.resolved:
            continue
        # Plays a person added by hand have no signal to resolve them.
        if rec.branch == "manual" or rec.branch in frozen or rec.gap_ref in still_lost:
            # A citation lost in an earlier run stays a to-do. If the page now
            # has a card of its own (it errors, it is noindexed), the loss is
            # that card's business, not a second one.
            head = (heads.get(_path_of(rec.gap_ref.removeprefix("refresh:")))
                    if rec.branch == "refresh" else None)
            rec.merged_into = head.gap_ref if head is not None else ""
            session.add(rec)
            if not rec.merged_into:
                open_count += 1
            continue
        rec.status = RecommendationStatus.resolved
        rec.updated_at = utcnow()
        session.add(rec)
    # A folded play whose card is no longer open stands on its own again.
    session.flush()
    rows = session.exec(
        select(Recommendation).where(Recommendation.tenant_id == tenant_id)).all()
    carrying = {r.gap_ref for r in rows if r.status in _LIVE and not r.merged_into}
    for r in rows:
        if r.merged_into and r.merged_into not in carrying:
            r.merged_into = ""
            session.add(r)
            if r.status in _LIVE:
                open_count += 1
    # Bands are relative to the list as it now stands: every open card,
    # including ones kept open from an earlier run (a citation still lost),
    # and none that a person closed or that is folded into another card.
    listed = [r for r in rows if r.status in _LIVE and not r.merged_into
              and (r.impact or {}).get("score")]
    impacts = [dict(r.impact) for r in listed]
    assign_bands(impacts)
    for r, banded in zip(listed, impacts, strict=True):
        if banded != r.impact:
            r.impact = banded
            session.add(r)
    session.commit()
    return open_count


def _is_disallowed(c: dict) -> bool:
    """A conflict with a 'must never say' fact. Older crawl rows carry no
    kind: they are disallowed when the stated text is the forbidden phrase."""
    if c.get("kind"):
        return c["kind"] == "disallowed"
    return str(c.get("stated", "")).lower() in str(c.get("expected", "")).lower()
