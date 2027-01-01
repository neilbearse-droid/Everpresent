"""The Analysis screen: four reads that explain the headline mention rate.

The dashboards say what the rate is and whether it really changed. This says
what moved it, how far it would hold beyond the questions the client happens
to track, how well an engine's API agrees with its consumer app, and which
rivals are gaining. All four are computed from rows already stored: no
provider call, no utility model, no new column.

The population is the headline's (api.dashboards.measurement.mention_rates):
ok `search` answers to competitive questions in the window, generic answers
only, Google searches that showed no AI Overview left out, engine families
pooled by audience weight, the window split in two halves. The same helpers
build it here, and tests/test_up_analysis.py asserts the two reconcile."""

from collections import defaultdict
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import case, not_
from sqlalchemy import select as sa_select
from sqlmodel import Session, col, func, select

from api import plans as plan_rules
from api.dashboards.common import (
    _date_window,
    _generic_only,
    _off_score_query_texts,
    _surface_label,
    _utc,
)
from api.dashboards.measurement import MENTION_WINDOW_DAYS, _no_overview_cond
from api.engine_weights import FAMILY_LABELS, engine_weights, family_of
from api.models import (
    Citation,
    Competitor,
    Mention,
    Result,
    ResultStatus,
    ResultVariant,
    Tenant,
)
from engine.processing.analysis_stats import (
    BOOTSTRAP_DRAWS,
    MIN_QUESTIONS_FOR_BOOTSTRAP,
    MIN_QUESTIONS_FOR_KAPPA,
    agreement,
    cluster_bootstrap,
    decompose_change,
    jaccard,
    pooled_sd,
)
from engine.processing.stats import (
    Stratum,
    stratified_change_verdict,
    weighted_rate_summary,
    weighted_stratified_change_verdict,
)

MAX_MOVERS = 5

# An engine's API and the consumer web capture of the same engine. Gemini has
# no web capture to compare with.
API_WEB_PAIRS: list[tuple[str, str, str]] = [
    ("openai_api", "chatgpt_web", "ChatGPT"),
    ("perplexity_api", "perplexity_web", "Perplexity"),
]

ANSWER_RANGE_MEANING = (
    "If we asked these same questions again: the range the rate would fall in from "
    "one batch of answers to the next. It takes the question list as fixed."
)
QUESTION_RANGE_MEANING = (
    "If you had tracked other questions like these: the range the rate would fall in "
    "across question lists of this size. It is wider when some questions nearly always "
    "name you and others nearly never do."
)

# cells[surface][question] = [named_first, answers_first, named_second, answers_second]
Cells = dict[str, dict[str, list[int]]]


def _pts(fraction: float | None, digits: int = 1) -> float | None:
    return None if fraction is None else round(100.0 * fraction, digits)


def _population(session: Session, tenant_id: int, start: str | None,
                end: str | None) -> dict[str, Any]:
    """The headline's window and filters, built the way mention_rates builds
    them. `base` does not fix the variant; `conds` is the headline population."""
    lo, hi = _date_window(start, end)
    hi_eff = _utc(hi) if hi is not None else datetime.now(UTC)
    lo_eff = _utc(lo) if lo is not None else hi_eff - timedelta(days=MENTION_WINDOW_DAYS)
    mid = lo_eff + (hi_eff - lo_eff) / 2
    base: list[Any] = [
        Result.tenant_id == tenant_id,
        Result.status == ResultStatus.ok,
        col(Result.created_at) >= lo_eff,
        col(Result.created_at) < hi_eff,
    ]
    off_score = _off_score_query_texts(session, tenant_id)
    if off_score:
        base.append(col(Result.query_text).not_in(off_score))
    seg_conds, segment = _generic_only(
        session, [*base, Result.variant == ResultVariant.search])
    base.extend(seg_conds)
    base.append(not_(_no_overview_cond()))
    return {
        "lo": lo_eff, "hi": hi_eff, "mid": mid, "segment": segment, "base": base,
        "conds": [*base, Result.variant == ResultVariant.search],
        "second_half": case((col(Result.created_at) >= mid, 1), else_=0),
        "window": {"start": lo_eff.date().isoformat(), "end": hi_eff.date().isoformat(),
                   "split": mid.date().isoformat()},
    }


def _new_cells() -> Cells:
    return defaultdict(lambda: defaultdict(lambda: [0, 0, 0, 0]))


def _brand_cells(session: Session, tenant_id: int, pop: dict[str, Any]) -> Cells:
    """Answers and brand-named answers per (engine, question, half)."""
    brand_hits = (
        select(col(Mention.result_id))
        .where(Mention.tenant_id == tenant_id, Mention.entity_type == "brand")
        .distinct()
        .subquery()
    )
    cells = _new_cells()
    for surface, qtext, half, n, k in session.execute(
        sa_select(col(Result.surface), col(Result.query_text), pop["second_half"],
                  func.count(col(Result.id)), func.count(brand_hits.c.result_id))
        .outerjoin(brand_hits, brand_hits.c.result_id == col(Result.id))
        .where(*pop["conds"])
        .group_by(col(Result.surface), col(Result.query_text), pop["second_half"])
    ).all():
        c = cells[str(getattr(surface, "value", surface))][qtext]
        c[2 if half else 0] += int(k)
        c[3 if half else 1] += int(n)
    return cells


def _by_family(cells: Cells, weights: dict[str, int]
               ) -> dict[str, tuple[float, dict[tuple[str, str], Stratum]]]:
    """The cells grouped into engine families, each with its audience weight
    and its (surface, question) strata."""
    out: dict[str, tuple[float, dict[tuple[str, str], Stratum]]] = {}
    for surface, questions in cells.items():
        fam = family_of(surface)
        _w, strata = out.setdefault(fam, (float(weights.get(fam, 0)), {}))
        for q, c in questions.items():
            strata[(surface, q)] = (c[0], c[1], c[2], c[3])
    return out


def _pooled(families: dict[str, tuple[float, dict[tuple[str, str], Stratum]]]) -> dict:
    """The headline entry for these cells: the weighted rate over the whole
    window with its range, and the stratified change verdict."""
    both = [(w, sum(c[0] + c[2] for c in s.values()), sum(c[1] + c[3] for c in s.values()))
            for w, s in families.values()]
    return {
        **weighted_rate_summary(both),
        "change": weighted_stratified_change_verdict(
            [(w, list(s.values())) for w, s in families.values()]),
    }


def _half(rate: float | None, mentioned: int, answers: int) -> dict:
    return {"rate": _pts(rate) if answers else None, "mentioned": mentioned,
            "answers": answers}


def _movement(session: Session, tenant_id: int, pop: dict[str, Any], cells: Cells,
              families: dict[str, tuple[float, dict[tuple[str, str], Stratum]]],
              headline: dict) -> dict:
    """Block 1: what moved the pooled rate between the two halves."""
    # measurement is imported by overview; import at call time like alerts does.
    from api.dashboards.overview import engine_breaks

    d = decompose_change(families)
    breaks = engine_breaks(session, tenant_id, pop["window"]["start"], pop["window"]["end"])
    out: dict[str, Any] = {
        "ready": False,
        "reason": None,
        "first": _half(d["rate_first"], d["mentioned_first"], d["answers_first"]),
        "second": _half(d["rate_second"], d["mentioned_second"], d["answers_second"]),
        "breaks": breaks,
        "spans_break": bool(breaks),
    }
    if not d["answers_first"] or not d["answers_second"]:
        out["reason"] = (
            "No answers yet." if not d["answers_first"] and not d["answers_second"]
            else "All the answers fall in one half of the window, so there is nothing "
                 "to compare. Widen the date range or wait for more runs.")
        return out

    # By question: counts over every engine, and the question's own test.
    by_q: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0, 0])
    strata_q: dict[str, list[Stratum]] = defaultdict(list)
    for questions in cells.values():
        for q, c in questions.items():
            for i in range(4):
                by_q[q][i] += c[i]
            strata_q[q].append((c[0], c[1], c[2], c[3]))

    def _mover(q: str, contribution: float) -> dict:
        c = by_q[q]
        return {
            "query": q,
            "contribution": _pts(contribution, 2),
            "first": _half(c[0] / c[1] if c[1] else None, c[0], c[1]),
            "second": _half(c[2] / c[3] if c[3] else None, c[2], c[3]),
            "change": stratified_change_verdict(strata_q[q]),
        }

    ranked = sorted(d["questions"].items(), key=lambda kv: (-kv[1], kv[0]))
    up = [_mover(q, v) for q, v in ranked if v > 1e-12][:MAX_MOVERS]
    down = [_mover(q, v) for q, v in reversed(ranked) if v < -1e-12][:MAX_MOVERS]

    change = _pts(d["change"], 2) or 0.0
    within = _pts(d["within"], 2) or 0.0
    out.update({
        "ready": True,
        # The raw move in the pooled rate, and its two parts. `mix` is the
        # remainder after rounding, so the three printed numbers add up.
        "change": change,
        "within": within,
        "mix": round(change - within, 2),
        # The headline's own verdict; its delta is `within` to one decimal.
        "verdict": headline["change"],
        "families": sorted(
            ({
                "family": r["family"],
                "label": FAMILY_LABELS.get(r["family"], _surface_label(r["family"])),
                # Its share of the pool the within-question change is taken over.
                "share_pct": _pts(r["share_within"]),
                "first": _half(r["rate_first"], r["mentioned_first"], r["answers_first"]),
                "second": _half(r["rate_second"], r["mentioned_second"],
                                r["answers_second"]),
                "within_change": _pts(r["within_difference"]),
                "within": _pts(r["within"], 2),
                "mix": _pts(r["mix"], 2),
                "total": _pts(r["total"], 2),
                "change": stratified_change_verdict(list(families[r["family"]][1].values())),
            } for r in d["families"]),
            key=lambda r: (-abs(r["total"] or 0.0), r["family"])),
        "movers": {"up": up, "down": down},
        "questions_compared": sum(1 for c in by_q.values() if c[1] and c[3]),
        "questions_one_half_only": sum(1 for c in by_q.values() if not (c[1] and c[3])),
    })
    return out


def _generalisation(cells: Cells, weights: dict[str, int],
                    families: dict[str, tuple[float, dict[tuple[str, str], Stratum]]],
                    headline: dict) -> dict:
    """Block 2: the headline's range, and a second one over questions."""
    # One entry per question: family -> (named, answers) over the whole window.
    per_q: dict[str, dict[str, list[int]]] = defaultdict(lambda: defaultdict(lambda: [0, 0]))
    for surface, questions in cells.items():
        fam = family_of(surface)
        for q, c in questions.items():
            per_q[q][fam][0] += c[0] + c[2]
            per_q[q][fam][1] += c[1] + c[3]
    n_questions = len(per_q)
    out: dict[str, Any] = {
        "ready": headline["answers"] > 0,
        "reason": None if headline["answers"] else "No answers yet.",
        "rate": headline["rate"],
        "answers": headline["answers"],
        "questions": n_questions,
        "min_questions": MIN_QUESTIONS_FOR_BOOTSTRAP,
        "draws": BOOTSTRAP_DRAWS,
        "answer_range": {"low": headline["low"], "high": headline["high"],
                         "meaning": ANSWER_RANGE_MEANING},
        "question_range": None,
        "question_range_reason": None,
        "effective_answers": None,
        "design_effect": None,
    }
    if not headline["answers"]:
        return out
    # Sorted by text: the seeded resampling then gives the same range on
    # every read, whatever order the database returned the rows in.
    ordered = [{f: (kn[0], kn[1]) for f, kn in per_q[q].items()} for q in sorted(per_q)]
    boot = cluster_bootstrap(ordered, {f: float(w) for f, w in weights.items()})
    if boot is None:
        out["question_range_reason"] = (
            f"{n_questions} question{'s' if n_questions != 1 else ''} tracked: too few to "
            f"estimate how the rate would vary across question lists (needs at least "
            f"{MIN_QUESTIONS_FOR_BOOTSTRAP}).")
        return out
    out["question_range"] = {"low": _pts(boot["low"]), "high": _pts(boot["high"]),
                             "meaning": QUESTION_RANGE_MEANING}
    answer_sd = pooled_sd(
        [(w, sum(c[0] + c[2] for c in s.values()), sum(c[1] + c[3] for c in s.values()))
         for w, s in families.values()])
    if boot["sd"] > 0 and answer_sd > 0:
        # How many independent answers would give the question-level spread.
        # Never reported above the real count: the resampling is itself noisy.
        deff = max(1.0, (boot["sd"] / answer_sd) ** 2)
        out["design_effect"] = round(deff, 2)
        out["effective_answers"] = round(headline["answers"] / deff)
    return out


def _agreement_block(session: Session, tenant_id: int, pop: dict[str, Any]) -> dict:
    """Block 3: does an engine's API say what its consumer app shows?

    Per question: the brand counts as named on a side when at least one of
    that side's answers names it. API answers sent with the search forced are
    left out (a forced answer is not what the app shows); before the change
    date the unforced probe stands in, as it does for the headline's
    "what users see" rate."""
    surfaces = [s for a, w, _label in API_WEB_PAIRS for s in (a, w)]
    api_surfaces = {a for a, _w, _label in API_WEB_PAIRS}
    conds = [*pop["base"], col(Result.surface).in_(surfaces),
             col(Result.variant).in_([ResultVariant.search, ResultVariant.natural])]
    brand_hits = (
        select(col(Mention.result_id))
        .where(Mention.tenant_id == tenant_id, Mention.entity_type == "brand")
        .distinct()
        .subquery()
    )
    rows = session.execute(
        sa_select(col(Result.id), col(Result.surface), col(Result.query_text),
                  col(Result.variant), col(Result.created_at), col(Result.logged_in),
                  brand_hits.c.result_id)
        .outerjoin(brand_hits, brand_hits.c.result_id == col(Result.id))
        .where(*conds)
    ).all()
    # side[surface][question] = {"answers", "named", "ids"}
    side: dict[str, dict[str, dict[str, Any]]] = defaultdict(
        lambda: defaultdict(lambda: {"answers": 0, "named": 0, "domains": set()}))
    forced: dict[str, int] = defaultdict(int)
    kept: dict[int, tuple[str, str]] = {}
    signed_in_web = 0
    for rid, surface, qtext, variant, created_at, logged_in, hit in rows:
        surface = str(getattr(surface, "value", surface))
        variant = str(getattr(variant, "value", variant))
        if surface in api_surfaces:
            if variant == "search" and plan_rules.search_was_forced(surface, created_at):
                forced[surface] += 1
                continue
        elif variant != "search":
            continue
        else:
            signed_in_web += bool(logged_in)
        cell = side[surface][qtext]
        cell["answers"] += 1
        cell["named"] += hit is not None
        kept[int(rid)] = (surface, qtext)
    if kept:
        for rid, domain in session.execute(
            sa_select(col(Citation.result_id), col(Citation.domain))
            .join(Result, col(Result.id) == col(Citation.result_id))
            .where(col(Citation.tenant_id) == tenant_id, *conds)
        ).all():
            where = kept.get(int(rid))
            if where and domain:
                d = domain.strip().lower()
                side[where[0]][where[1]]["domains"].add(d[4:] if d.startswith("www.") else d)

    pairs: list[dict] = []
    for api, web, label in API_WEB_PAIRS:
        shared = sorted(set(side[api]) & set(side[web]))
        a = agreement([(side[api][q]["named"] > 0, side[web][q]["named"] > 0)
                       for q in shared])
        overlaps = [j for q in shared
                    if (j := jaccard(side[api][q]["domains"], side[web][q]["domains"]))
                    is not None]
        pairs.append({
            "label": label,
            "api_surface": api, "web_surface": web,
            "questions": a["questions"],
            "both_named": a["both"], "api_only": a["first_only"],
            "web_only": a["second_only"], "neither": a["neither"],
            "agreement": ({"rate": _pts(a["rate"]), "low": _pts(a["low"]),
                           "high": _pts(a["high"])} if a["questions"] else None),
            "kappa": round(a["kappa"], 2) if a["kappa"] is not None else None,
            "kappa_min_questions": MIN_QUESTIONS_FOR_KAPPA,
            "citation_overlap": ({"mean_jaccard": _pts(sum(overlaps) / len(overlaps)),
                                  "questions": len(overlaps)} if overlaps else None),
            "api_answers": sum(side[api][q]["answers"] for q in shared),
            "web_answers": sum(side[web][q]["answers"] for q in shared),
            "api_questions": len(side[api]), "web_questions": len(side[web]),
            # Left out because the search was forced on them.
            "forced_excluded": forced[api],
        })
    ready = any(p["questions"] for p in pairs)
    n_forced = sum(forced.values())
    return {
        "ready": ready,
        "reason": None if ready else (
            "No question was measured both by an engine's API and by its web capture "
            "in this window."
            + (f" {n_forced} API answer{'s' if n_forced != 1 else ''} in the window "
               f"{'were' if n_forced != 1 else 'was'} sent with the search forced and "
               "left out: a forced answer is not what the app shows."
               if n_forced else "")),
        "pairs": pairs,
        "limit": (
            "Web captures are taken signed out, so they show what a visitor without an "
            "account gets. A signed-in or paying user can get a different model and a "
            "different answer." if not signed_in_web else
            "Most web captures are taken signed out; some in this window were signed in. "
            "A signed-in or paying user can get a different model and a different answer."),
    }


def _rivals(session: Session, tenant_id: int, pop: dict[str, Any], cells: Cells,
            weights: dict[str, int]) -> dict:
    """Block 4: each tracked rival's pooled rate in both halves, tested the
    way the brand's headline is, and head-to-head against the brand."""
    names = sorted({c.name for c in session.exec(
        select(Competitor).where(Competitor.tenant_id == tenant_id)).all()})
    total = [sum(c[i] for qs in cells.values() for c in qs.values()) for i in range(4)]
    if not names or not (total[1] + total[3]):
        return {"ready": False,
                "reason": "No competitors are tracked." if not names else "No answers yet.",
                "rivals": []}
    # Answers naming each rival, per (rival, engine, question, half).
    rival_named: dict[str, dict[tuple[str, str], list[int]]] = defaultdict(
        lambda: defaultdict(lambda: [0, 0]))
    for name, surface, qtext, half, k in session.execute(
        sa_select(col(Mention.entity_name), col(Result.surface), col(Result.query_text),
                  pop["second_half"], func.count(func.distinct(col(Result.id))))
        .join(Mention, col(Mention.result_id) == col(Result.id))
        .where(*pop["conds"], col(Mention.tenant_id) == tenant_id,
               col(Mention.entity_type) != "brand", col(Mention.entity_name).in_(names))
        .group_by(col(Mention.entity_name), col(Result.surface), col(Result.query_text),
                  pop["second_half"])
    ).all():
        surface = str(getattr(surface, "value", surface))
        rival_named[name][(surface, qtext)][1 if half else 0] += int(k)
    # Answers naming the rival AND the brand, per (rival, half).
    brand_hits = (
        select(col(Mention.result_id))
        .where(Mention.tenant_id == tenant_id, Mention.entity_type == "brand")
        .distinct()
        .subquery()
    )
    both: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    for name, half, k in session.execute(
        sa_select(col(Mention.entity_name), pop["second_half"],
                  func.count(func.distinct(col(Result.id))))
        .join(Mention, col(Mention.result_id) == col(Result.id))
        .join(brand_hits, brand_hits.c.result_id == col(Result.id))
        .where(*pop["conds"], col(Mention.tenant_id) == tenant_id,
               col(Mention.entity_type) != "brand", col(Mention.entity_name).in_(names))
        .group_by(col(Mention.entity_name), pop["second_half"])
    ).all():
        both[name][1 if half else 0] += int(k)

    rows: list[dict] = []
    for name in names:
        named = rival_named.get(name, {})
        rival_cells = _new_cells()
        for surface, questions in cells.items():
            for q, c in questions.items():
                k1, k2 = named.get((surface, q), (0, 0))
                rival_cells[surface][q] = [k1, c[1], k2, c[3]]
        families = _by_family(rival_cells, weights)
        d = decompose_change(families)
        pooled = _pooled(families)

        def _versus(i: int, name: str = name, named: dict = named) -> dict:
            answers = total[2 * i + 1]
            rival_k = sum(kk[i] for kk in named.values())
            # Counted over every answer, one answer one vote.
            return {
                "answers": answers,
                "rival_only": round(100.0 * (rival_k - both[name][i]) / answers, 1)
                if answers else None,
                "brand_only": round(100.0 * (total[2 * i] - both[name][i]) / answers, 1)
                if answers else None,
            }

        rows.append({
            "name": name,
            "rate": pooled["rate"], "low": pooled["low"], "high": pooled["high"],
            "first": _half(d["rate_first"], d["mentioned_first"], d["answers_first"]),
            "second": _half(d["rate_second"], d["mentioned_second"], d["answers_second"]),
            "delta": (_pts(d["change"])
                      if d["answers_first"] and d["answers_second"] else None),
            "change": pooled["change"],
            "head_to_head": {"first": _versus(0), "second": _versus(1)},
        })
    # Biggest gain first; rivals with one empty half go last.
    rows.sort(key=lambda r: (r["delta"] is None, -(r["delta"] or 0.0), r["name"]))
    return {"ready": True, "reason": None, "rivals": rows}


def analysis(session: Session, tenant_id: int, start: str | None = None,
             end: str | None = None) -> dict:
    """The Analysis payload: the headline it explains, then the four blocks.
    Each block carries `ready` and, when it is not, a plain `reason`."""
    pop = _population(session, tenant_id, start, end)
    cells = _brand_cells(session, tenant_id, pop)
    weights = engine_weights(session.get(Tenant, tenant_id))
    families = _by_family(cells, weights)
    headline = _pooled(families)
    return {
        "window": pop["window"],
        "segment": pop["segment"],
        "headline": {
            **headline,
            "prompts": len({q for qs in cells.values() for q in qs}),
        },
        "movement": _movement(session, tenant_id, pop, cells, families, headline),
        "generalisation": _generalisation(cells, weights, families, headline),
        "api_vs_app": _agreement_block(session, tenant_id, pop),
        "rivals": _rivals(session, tenant_id, pop, cells, weights),
    }
