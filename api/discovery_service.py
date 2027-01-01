"""Discovery: the questions and rivals a tenant should be tracking but is not,
and the tracked questions that have stopped teaching it anything.

A tenant's questions and rivals are picked by hand at onboarding. Every run
then stores direct evidence of what to track next: the sub-searches engines
ran on the way to an answer (`Result.fanout_queries`), the names answers use
that are not on the rival list (`UntrackedMention`), and the domains answers
cite. This module turns the last 28 days of that into suggestions, each with
its numbers. It reads stored rows only: no provider call, no model call.

Three kinds:

  question  a sub-search engines ran repeatedly. A sub-search is what an
            engine typed into a search box, not what a person asked, so it is
            offered "as written" and the client is told to reword it.
  rival     a name on at least MIN_RIVAL_ANSWERS answers and at least
            MIN_RIVAL_ENGINES engines.
  pause     a tracked question whose answers cannot move at this sampling.

The thresholds below are our judgement, named as constants, not calibrated
on client data. Nothing here is a significance claim: "higher in the second
half" compares two shares and says so.

Workflow (table `tracking_suggestions`): suggested -> requested (the client
asks) -> approved (the operator) or dismissed (either). Only the operator
approves, because a new question changes what is measured and what a run
costs. A row's key is its normalised text, unique per tenant and kind, so a
refresh updates the row and a dismissed one is never suggested again."""

import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import select as sa_select
from sqlalchemy.exc import IntegrityError
from sqlmodel import Session, col, select

from api.audit import write_audit
from api.dashboards.common import AGENT_CORPUS_TAGS, _surface_label
from api.fanout_service import shard_norm
from api.models import (
    BrandProfile,
    Citation,
    Competitor,
    FanoutShard,
    Mention,
    Query,
    Result,
    ResultStatus,
    ResultVariant,
    Tenant,
    TrackingSuggestion,
    UntrackedMention,
    utcnow,
)
from api.plans import limits_for
from api.query_controls import QueryControlError, set_query_active
from api.site_search_service import site_targets
from api.yaml_import import _GENERIC_SUFFIX, names_brand
from engine.processing.entities import filter_untracked

WINDOW_DAYS = 28

# A sub-search counts once per answer. Three answers is the least that reads
# as "keeps searching" and not as one engine's one-off.
MIN_SUBSEARCH_ANSWERS = 3
# Shorter strings are keyword strings ("crm pricing"), not something a person
# would ask an assistant.
MIN_SUBSEARCH_WORDS = 3
# Share of content words two texts have in common (intersection over union)
# at which a sub-search is a tracked question restated.
RESTATED_OVERLAP = 0.8

MIN_RIVAL_ANSWERS = 5
MIN_RIVAL_ENGINES = 2
# Each half of the window needs this many read answers before the two shares
# are compared at all.
MIN_HALF_ANSWERS = 10
# A site is only named as a rival's when its name matches and it was cited on
# at least this many of the answers that name the rival.
MIN_DOMAIN_ANSWERS = 2

MIN_STALE_ANSWERS = 8
MIN_STALE_RUNS = 3
MIN_STALE_SPAN_DAYS = 14

MAX_PER_KIND = 20
MAX_OPEN_REQUESTS = 50
MAX_QUESTION_CHARS = 500
MAX_RIVAL_CHARS = 120

KINDS = ("question", "rival", "pause")
_VARIANTS = (ResultVariant.search, ResultVariant.natural, ResultVariant.forced)
# Engines that report how many searches an answer ran. For the others we
# cannot say "did not search", so they never support that claim.
_REPORTS_SEARCHES = frozenset(
    {"openai_api", "claude_api", "gemini_api", "perplexity_api", "meta_api"}
)

_WORD = re.compile(r"[a-z0-9]+")
_BARE_DOMAIN = re.compile(r"\b[a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.[a-z]{2,}\b", re.IGNORECASE)
_STOP = frozenset(
    """a an and are as at be by can do does for from how i in is it my of on or should
    the to vs versus what when where which who why with your you""".split()
)
_WEB_SUFFIXES = frozenset({"com", "net", "org", "io", "co", "ai", "dev", "app", "www"})
_SECOND_LEVEL = frozenset({"co", "com", "org", "net", "ac", "gov", "edu"})


class DiscoveryError(ValueError):
    """A request or decision the rules refuse; the message is for the person.
    `status` is the HTTP status the route answers with."""

    def __init__(self, message: str, status: int = 422) -> None:
        super().__init__(message)
        self.status = status


@dataclass
class Candidate:
    kind: str
    text: str
    key: str
    score: float
    evidence: dict[str, Any] = field(default_factory=dict)


@dataclass
class _Tracked:
    brand_name: str
    brand_names: list[str]
    rivals: list[tuple[str, list[str]]]  # (name, aliases)
    queries: list[Query]

    @property
    def rival_aliases(self) -> list[str]:
        return [a for name, aliases in self.rivals for a in (name, *aliases)]


def _tracked(session: Session, tenant_id: int) -> _Tracked:
    brand = session.exec(select(BrandProfile).where(BrandProfile.tenant_id == tenant_id)).first()
    names = [brand.brand_name, *brand.aliases, *brand.domains] if brand else []
    rivals = [(c.name, list(c.aliases or [])) for c in session.exec(
        select(Competitor).where(Competitor.tenant_id == tenant_id)).all()]
    queries = list(session.exec(select(Query).where(Query.tenant_id == tenant_id)).all())
    return _Tracked(brand.brand_name if brand else "", [n for n in names if n.strip()],
                    rivals, queries)


def _content_words(text: str) -> set[str]:
    return set(_WORD.findall(text.lower())) - _STOP


def _plural(n: int, word: str) -> str:
    return f"{n} {word}" if n == 1 else f"{n} {word}s"


def _join(items: list[str]) -> str:
    if len(items) <= 1:
        return "".join(items)
    return ", ".join(items[:-1]) + " and " + items[-1]


def _pct(part: int, whole: int) -> float:
    return round(100 * part / whole, 1) if whole else 0.0


def _surface(value: Any) -> str:
    return str(getattr(value, "value", value))


def _utc(stamp: datetime) -> datetime:
    return stamp if stamp.tzinfo else stamp.replace(tzinfo=UTC)


def is_restated(text: str, tracked_texts: list[str]) -> bool:
    """Whether a sub-search is a tracked question (or one of its stored
    wordings) said again: the same text once normalised, or at least
    RESTATED_OVERLAP of the content words in common."""
    norm = shard_norm(text)
    words = _content_words(text)
    for other in tracked_texts:
        if norm == shard_norm(other):
            return True
        theirs = _content_words(other)
        if words and theirs and len(words & theirs) / len(words | theirs) >= RESTATED_OVERLAP:
            return True
    return False


def _names_only_brand(text: str, brand_names: list[str]) -> bool:
    """A navigational search: nothing is left once the brand's names and any
    bare site address are taken out."""
    rest = text.lower()
    for name in sorted({n.lower() for n in brand_names}
                       | {_GENERIC_SUFFIX.sub("", n).lower() for n in brand_names},
                       key=len, reverse=True):
        if name.strip():
            rest = re.sub(rf"\b{re.escape(name)}\b", " ", rest)
    had_site = bool(_BARE_DOMAIN.search(rest))
    rest = _BARE_DOMAIN.sub(" ", rest)
    left = _content_words(rest)
    return not left and (had_site or rest.strip() != text.lower().strip())


def left_out_reason(text: str, tracked_texts: list[str], brand_names: list[str]) -> str | None:
    """Why a sub-search is not offered as a question, or None if it is.
    restated: a tracked question said again. site: limited to one website
    (`site:`). navigational: names only the brand or one site. short: fewer
    than MIN_SUBSEARCH_WORDS words, a keyword string."""
    if is_restated(text, tracked_texts):
        return "restated"
    if site_targets(text)[0]:
        return "site"
    if _names_only_brand(text, brand_names):
        return "navigational"
    if len(text.split()) < MIN_SUBSEARCH_WORDS:
        return "short"
    return None


# --- suggestions -------------------------------------------------------------


def question_candidates(session: Session, tenant_id: int, since: datetime,
                        tracked: _Tracked) -> tuple[list[Candidate], dict[str, Any]]:
    """Sub-searches engines ran on at least MIN_SUBSEARCH_ANSWERS answers,
    ranked by how many tracked questions and engines issued them."""
    branded = {q.text for q in tracked.queries if q.branded}
    rows = session.execute(
        sa_select(col(Result.id), col(Result.run_id), col(Result.surface),
                  col(Result.query_text), col(Result.fanout_queries))
        .where(col(Result.tenant_id) == tenant_id, col(Result.status) == ResultStatus.ok,
               col(Result.variant).in_(_VARIANTS), col(Result.created_at) >= since)
    ).all()
    seen: dict[str, dict[str, Any]] = {}
    for _rid, run_id, surface, qtext, subs in rows:
        # A question that names the brand sends engines to it by design.
        if qtext in branded or not subs:
            continue
        parent = shard_norm(qtext)
        for norm, text in {shard_norm(str(s)): str(s).strip() for s in subs
                           if isinstance(s, str)}.items():
            if not norm or norm == parent:
                continue
            entry = seen.setdefault(norm, {"answers": 0, "forms": Counter(), "parents": Counter(),
                                           "engines": set(), "runs": set()})
            entry["answers"] += 1
            entry["forms"][text] += 1
            entry["parents"][qtext] += 1
            entry["engines"].add(_surface_label(_surface(surface)))
            entry["runs"].add(run_id)

    tracked_texts = [t for q in tracked.queries for t in (q.text, *(q.paraphrases or []))]
    left_out: Counter[str] = Counter()
    kept: list[tuple[str, str, dict[str, Any]]] = []
    for norm, entry in seen.items():
        if entry["answers"] < MIN_SUBSEARCH_ANSWERS:
            continue
        # The most common wording; ties to the cleanest, then alphabetical.
        text = min(entry["forms"], key=lambda t: (-entry["forms"][t], t != t.lower(), t))
        reason = left_out_reason(text, tracked_texts, tracked.brand_names)
        if reason:
            left_out[reason] += 1
            continue
        kept.append((norm, text, entry))

    # What we saw when the sub-search was asked on its own (one answer).
    probes: dict[str, FanoutShard] = {}
    if kept:
        for shard in session.exec(
            select(FanoutShard)
            .where(FanoutShard.tenant_id == tenant_id, FanoutShard.source == "reprobed",
                   col(FanoutShard.shard_norm).in_([norm for norm, _t, _e in kept]))
            .order_by(col(FanoutShard.id).desc())
        ).all():
            probes.setdefault(shard.shard_norm, shard)

    out: list[Candidate] = []
    for norm, text, entry in kept:
        engines = sorted(entry["engines"])
        parents = [p for p, _n in entry["parents"].most_common()]
        will_be_branded = names_brand(text, tracked.brand_names)
        rivals_named = [name for name, aliases in tracked.rivals
                        if names_brand(text, [name, *aliases])]
        summary = (
            f"Engines searched for this on {_plural(entry['answers'], 'answer')} in the last "
            f"{WINDOW_DAYS} days, while answering {_plural(len(parents), 'question')} you "
            f"track, on {_join(engines)}."
        )
        evidence: dict[str, Any] = {
            "answers": entry["answers"],
            "question_count": len(parents),
            "questions": parents[:5],
            "engines": engines,
            "runs": len(entry["runs"]),
            "will_be_branded": will_be_branded,
            "names_rivals": rivals_named,
        }
        probe = probes.get(norm)
        if probe is not None and probe.brand_present is not None:
            engine = _surface_label(probe.probe_surface) if probe.probe_surface else "an engine"
            evidence["asked_alone"] = {
                "named": probe.brand_present, "engine": engine,
                "rivals": list(probe.winners or []),
            }
            summary += (
                f" Asked on its own, {engine}'s answer "
                f"{'named or cited you' if probe.brand_present else 'did not name or cite you'}"
                " (1 sample)."
            )
        evidence["summary"] = summary
        score = 10 * len(parents) + 5 * len(engines) + min(entry["answers"], 20)
        out.append(Candidate("question", text, norm, float(score), evidence))
    out.sort(key=lambda c: (-c.score, c.key))
    scan = {"sub_searches": len(seen),
            "repeated": sum(1 for e in seen.values() if e["answers"] >= MIN_SUBSEARCH_ANSWERS),
            "left_out": dict(left_out)}
    return out[:MAX_PER_KIND], scan


def _site_of(domain: str) -> tuple[str, str]:
    """(the name part, the registrable site) of a cited domain:
    blog.hubspot.com -> ("hubspot", "hubspot.com")."""
    labels = [p for p in domain.lower().removeprefix("www.").split(".") if p]
    if len(labels) < 2:
        return "", ""
    cut = 3 if (len(labels) >= 3 and len(labels[-1]) == 2
                and labels[-2] in _SECOND_LEVEL) else 2
    return labels[-cut].replace("-", ""), ".".join(labels[-cut:])


def rival_candidates(session: Session, tenant_id: int, since: datetime,
                     tracked: _Tracked) -> tuple[list[Candidate], dict[str, Any]]:
    """Untracked names on at least MIN_RIVAL_ANSWERS answers and
    MIN_RIVAL_ENGINES engines. The share is of the answers that were read for
    names, which is fewer than all answers when that reading is switched off
    or has not reached an answer yet."""
    branded = {q.text for q in tracked.queries if q.branded}
    rows = session.execute(
        sa_select(col(Result.id), col(Result.surface), col(Result.query_text),
                  col(Result.created_at))
        .where(col(Result.tenant_id) == tenant_id, col(Result.status) == ResultStatus.ok,
               col(Result.variant) == ResultVariant.search, col(Result.created_at) >= since,
               col(Result.entities_version) != "")
    ).all()
    middle = since + timedelta(days=WINDOW_DAYS / 2)
    read: dict[int, tuple[str, str, bool]] = {}
    for rid, surface, qtext, created in rows:
        if qtext in branded:
            continue
        read[rid] = (_surface_label(_surface(surface)), qtext, _utc(created) >= middle)
    scan = {"answers_read": len(read)}
    if not read:
        return [], scan
    halves = Counter(second for _e, _q, second in read.values())

    names: dict[str, dict[str, Any]] = {}
    for rid, name in session.execute(
        sa_select(col(UntrackedMention.result_id), col(UntrackedMention.entity_name))
        .join(Result, col(Result.id) == col(UntrackedMention.result_id))
        .where(col(UntrackedMention.tenant_id) == tenant_id, col(Result.created_at) >= since)
    ).all():
        if rid not in read or not str(name).strip():
            continue
        entry = names.setdefault(shard_norm(name), {"forms": Counter(), "results": set()})
        entry["forms"][str(name).strip()] += 1
        entry["results"].add(rid)

    already = [*tracked.brand_names, *tracked.rival_aliases]
    picked: list[tuple[str, str, dict[str, Any]]] = []
    for key, entry in names.items():
        engines = {read[rid][0] for rid in entry["results"]}
        if len(entry["results"]) < MIN_RIVAL_ANSWERS or len(engines) < MIN_RIVAL_ENGINES:
            continue
        text = min(entry["forms"], key=lambda t: (-entry["forms"][t], t))
        if not filter_untracked([text], already):
            continue  # tracked since these answers were read
        picked.append((key, text, entry))

    # The sites cited on the answers that name each rival.
    cited: dict[int, set[str]] = defaultdict(set)
    wanted = sorted({rid for _k, _t, entry in picked for rid in entry["results"]})
    for start in range(0, len(wanted), 500):
        for rid, domain in session.execute(
            sa_select(col(Citation.result_id), col(Citation.domain))
            .where(col(Citation.tenant_id) == tenant_id,
                   col(Citation.result_id).in_(wanted[start:start + 500]))
        ).all():
            cited[rid].add(str(domain))

    out: list[Candidate] = []
    for key, text, entry in picked:
        results = entry["results"]
        engines = sorted({read[rid][0] for rid in results})
        questions = Counter(read[rid][1] for rid in results)
        first = sum(1 for rid in results if not read[rid][2])
        second = len(results) - first
        if halves[False] < MIN_HALF_ANSWERS or halves[True] < MIN_HALF_ANSWERS:
            trend = "not_enough_data"
        else:
            a, b = first / halves[False], second / halves[True]
            trend = "higher" if b > a else "lower" if b < a else "same"
        share = _pct(len(results), len(read))
        summary = (
            f"Named on {len(results)} of {len(read)} answers ({share}%) in the last "
            f"{WINDOW_DAYS} days, on {_join(engines)}, across "
            f"{_plural(len(questions), 'question')}."
        )
        if trend == "not_enough_data":
            summary += " Too few answers in each half of the period to compare them."
        else:
            summary += (
                f" Second half of the period: {_pct(second, halves[True])}% "
                f"({second} of {halves[True]}); first half: {_pct(first, halves[False])}% "
                f"({first} of {halves[False]}). This compares two shares; it is not a "
                "tested change."
            )
        evidence: dict[str, Any] = {
            "answers": len(results), "answers_read": len(read), "share_pct": share,
            "engines": engines, "question_count": len(questions),
            "questions": [q for q, _n in questions.most_common(5)],
            "first_half": {"named": first, "answers": halves[False],
                           "share_pct": _pct(first, halves[False])},
            "second_half": {"named": second, "answers": halves[True],
                            "share_pct": _pct(second, halves[True])},
            "trend": trend,
        }
        # A site is theirs only if its name is the rival's name; the site most
        # often cited beside a name is usually a review site, not the rival.
        joined = "".join(w for w in _WORD.findall(text.lower()) if w not in _WEB_SUFFIXES)
        sites: Counter[str] = Counter()
        for rid in results:
            for site in {s for label, s in map(_site_of, cited.get(rid, ())) if label == joined}:
                sites[site] += 1
        if sites and joined:
            site, n = min(sites.items(), key=lambda kv: (-kv[1], kv[0]))
            if n >= MIN_DOMAIN_ANSWERS:
                evidence["domain"] = site
                evidence["domain_answers"] = n
                summary += f" {site} was cited on {n} of those answers."
        evidence["summary"] = summary
        out.append(Candidate("rival", text, key, share + 5 * len(engines), evidence))
    out.sort(key=lambda c: (-c.score, c.key))
    return out[:MAX_PER_KIND], scan


def pause_candidates(session: Session, tenant_id: int, since: datetime,
                     tracked: _Tracked) -> list[Candidate]:
    """Tracked questions with nothing left to learn at this sampling: the
    brand is named in every answer on every engine, or no engine searched and
    every answer on an engine named the same brands. Needs MIN_STALE_ANSWERS
    answers over MIN_STALE_RUNS runs spanning MIN_STALE_SPAN_DAYS days."""
    live = [q for q in tracked.queries
            if q.active and not q.branded and q.corpus_tag not in AGENT_CORPUS_TAGS]
    if len(live) < 2:
        return []  # the last competitive question cannot be paused
    by_text = {q.text: q for q in live}
    answers: dict[str, list[tuple[int, int, str, bool, datetime]]] = defaultdict(list)
    for rid, run_id, surface, qtext, calls, subs, created in session.execute(
        sa_select(col(Result.id), col(Result.run_id), col(Result.surface),
                  col(Result.query_text), col(Result.web_search_calls),
                  col(Result.fanout_queries), col(Result.created_at))
        .where(col(Result.tenant_id) == tenant_id, col(Result.status) == ResultStatus.ok,
               col(Result.variant) == ResultVariant.search, col(Result.created_at) >= since)
    ).all():
        if qtext in by_text:
            answers[qtext].append((rid, run_id, _surface(surface),
                                   bool(calls) or bool(subs), _utc(created)))
    named: dict[int, set[str]] = defaultdict(set)
    brand_named: set[int] = set()
    for rid, kind, name in session.execute(
        sa_select(col(Mention.result_id), col(Mention.entity_type), col(Mention.entity_name))
        .join(Result, col(Result.id) == col(Mention.result_id))
        .where(col(Mention.tenant_id) == tenant_id, col(Result.created_at) >= since,
               col(Result.variant) == ResultVariant.search)
    ).all():
        named[rid].add(f"{kind}:{name}")
        if kind == "brand":
            brand_named.add(rid)

    brand = tracked.brand_name or "your brand"
    out: list[Candidate] = []
    for text, rows in answers.items():
        runs = {run_id for _r, run_id, _s, _w, _c in rows}
        span = max(c for *_x, c in rows) - min(c for *_x, c in rows)
        if (len(rows) < MIN_STALE_ANSWERS or len(runs) < MIN_STALE_RUNS
                or span < timedelta(days=MIN_STALE_SPAN_DAYS)):
            continue
        engines = sorted({_surface_label(s) for _r, _run, s, _w, _c in rows})
        hits = sum(1 for rid, *_x in rows if rid in brand_named)
        searched = sum(1 for _r, _run, _s, did, _c in rows if did)
        counted = all(s in _REPORTS_SEARCHES for _r, _run, s, _w, _c in rows)
        per_engine: dict[str, set[frozenset[str]]] = defaultdict(set)
        for rid, _run, surface, _w, _c in rows:
            per_engine[surface].add(frozenset(named.get(rid, ())))
        same = all(len(v) == 1 for v in per_engine.values())
        base = (f"{_plural(len(rows), 'answer')} over {_plural(len(runs), 'run')} in the last "
                f"{WINDOW_DAYS} days, on {_join(engines)}")
        if hits == len(rows):
            reason = "always_named"
            summary = (f"{brand} was named in all {len(rows)} of {base}. At this rate of "
                       "asking there is nothing left to learn from it.")
        elif counted and searched == 0 and same:
            reason = "nothing_moved"
            summary = (f"No engine searched the web for this and each engine named the same "
                       f"brands every time: {base}; {brand} was named in {hits}. Asking "
                       "again is unlikely to show anything new. Pausing it does not close "
                       "the gap.")
        else:
            continue
        out.append(Candidate("pause", text, shard_norm(text), float(len(rows)), {
            "query_id": by_text[text].id, "reason": reason, "answers": len(rows),
            "named": hits, "runs": len(runs), "engines": engines,
            "searched_answers": searched, "summary": summary,
        }))
    out.sort(key=lambda c: (c.evidence["reason"] != "always_named", -c.score, c.key))
    # Never suggest pausing every competitive question.
    return out[:min(MAX_PER_KIND, len(live) - 1)]


# --- storage -------------------------------------------------------------------


def refresh(session: Session, tenant_id: int, *, now: datetime | None = None) -> dict[str, Any]:
    """Recompute the suggestions and upsert them. A row a person has acted on
    (requested, approved, dismissed) keeps its status; a requested one gets
    fresh evidence for the operator. A plain suggestion the data no longer
    supports (now tracked, or aged out of the window) is removed. Commits."""
    since = (now or utcnow()) - timedelta(days=WINDOW_DAYS)
    tracked = _tracked(session, tenant_id)
    questions, q_scan = question_candidates(session, tenant_id, since, tracked)
    rivals, r_scan = rival_candidates(session, tenant_id, since, tracked)
    pauses = pause_candidates(session, tenant_id, since, tracked)

    existing = {(row.kind, row.key): row for row in session.exec(
        select(TrackingSuggestion).where(TrackingSuggestion.tenant_id == tenant_id)).all()}
    current: set[tuple[str, str]] = set()
    for cand in [*questions, *rivals, *pauses]:
        current.add((cand.kind, cand.key))
        row = existing.get((cand.kind, cand.key))
        if row is None:
            session.add(TrackingSuggestion(tenant_id=tenant_id, kind=cand.kind, text=cand.text,
                                           key=cand.key, evidence=cand.evidence,
                                           score=cand.score))
        elif row.status in ("suggested", "requested"):
            kept = {k: v for k, v in (row.evidence or {}).items()
                    if k in ("source", "searched_as")
                    or (k == "will_be_branded" and row.status == "requested")}
            row.evidence = {**cand.evidence, **kept}
            row.score = cand.score
            if row.status == "suggested":
                row.text = cand.text
            session.add(row)
    for key, row in existing.items():
        if row.status == "suggested" and key not in current:
            session.delete(row)
    try:
        session.commit()
    except IntegrityError:
        # Two readers refreshed at once; the other one's rows are the same.
        session.rollback()
    return {"questions": q_scan, "rivals": r_scan}


def _public(row: TrackingSuggestion) -> dict[str, Any]:
    """A suggestion as the client and the operator both see it. No cost."""
    declined = row.status == "dismissed" and row.decided_by not in (None, "client")
    return {
        "id": row.id, "kind": row.kind, "text": row.text, "status": row.status,
        "score": row.score, "evidence": row.evidence or {},
        "from_client": (row.evidence or {}).get("source") == "client",
        "declined": declined,
        "requested_by": row.requested_by,
        "created_at": row.created_at.isoformat() if row.created_at else None,
        "decided_at": row.decided_at.isoformat() if row.decided_at else None,
    }


def plan_room(session: Session, tenant: Tenant) -> dict[str, Any]:
    """How many questions the plan runs and how many are active. A run takes
    the first `max` active questions, so one added past that never runs."""
    cap = limits_for(tenant.plan).max_prompts
    active = len(session.exec(select(Query.id).where(
        Query.tenant_id == tenant.id, Query.active == True)).all())  # noqa: E712
    return {"plan": limits_for(tenant.plan).label, "active": active, "max": cap,
            "full": cap is not None and active >= cap}


def _rows(session: Session, tenant_id: int) -> list[TrackingSuggestion]:
    return list(session.exec(
        select(TrackingSuggestion).where(TrackingSuggestion.tenant_id == tenant_id)
        .order_by(col(TrackingSuggestion.score).desc(), col(TrackingSuggestion.id))
    ).all())


def discovery_payload(session: Session, tenant: Tenant) -> dict[str, Any]:
    """The Discover screen: the three lists, the state of earlier requests,
    and how much room the plan has. Refreshes the suggestions first."""
    assert tenant.id is not None
    scan = refresh(session, tenant.id)
    rows = _rows(session, tenant.id)
    open_rows = [r for r in rows if r.status == "suggested"]
    acted = sorted((r for r in rows if r.status != "suggested"
                    and not (r.status == "dismissed" and r.decided_by == "client")),
                   key=lambda r: (r.status != "requested",
                                  -(_utc(r.decided_at or r.created_at).timestamp())))
    return {
        "window_days": WINDOW_DAYS,
        "thresholds": {
            "subsearch_answers": MIN_SUBSEARCH_ANSWERS, "subsearch_words": MIN_SUBSEARCH_WORDS,
            "rival_answers": MIN_RIVAL_ANSWERS, "rival_engines": MIN_RIVAL_ENGINES,
            "stale_answers": MIN_STALE_ANSWERS, "stale_runs": MIN_STALE_RUNS,
        },
        "scan": scan,
        "plan": plan_room(session, tenant),
        "questions": [_public(r) for r in open_rows if r.kind == "question"],
        "rivals": [_public(r) for r in open_rows if r.kind == "rival"],
        "pauses": [_public(r) for r in open_rows if r.kind == "pause"],
        "requests": [_public(r) for r in acted][:50],
    }


def _own(session: Session, tenant_id: int, suggestion_id: int) -> TrackingSuggestion:
    row = session.get(TrackingSuggestion, suggestion_id)
    if row is None or row.tenant_id != tenant_id:
        raise DiscoveryError("No such suggestion", 404)
    return row


def _open_requests(session: Session, tenant_id: int) -> int:
    return len(session.exec(select(TrackingSuggestion.id).where(
        TrackingSuggestion.tenant_id == tenant_id,
        TrackingSuggestion.status == "requested")).all())


def request_suggestion(session: Session, tenant: Tenant, suggestion_id: int,
                       by: str, text: str | None = None) -> TrackingSuggestion:
    """The client asks the operator to act on a suggestion. A suggested
    question is a search string, so the client may send its own wording in
    `text`; the row keeps the string engines searched. Caller commits."""
    assert tenant.id is not None
    row = _own(session, tenant.id, suggestion_id)
    if row.status == "requested":
        return row
    if row.status == "approved":
        raise DiscoveryError("This has already been approved.", 409)
    reworded = " ".join((text or "").split())
    if row.kind == "question" and reworded and reworded != row.text:
        if len(reworded) > MAX_QUESTION_CHARS:
            raise DiscoveryError(f"Keep it under {MAX_QUESTION_CHARS} characters.")
        tracked = _tracked(session, tenant.id)
        if any(shard_norm(q.text) == shard_norm(reworded) for q in tracked.queries):
            raise DiscoveryError("You already track this question.", 409)
        row.evidence = {
            **(row.evidence or {}),
            "searched_as": (row.evidence or {}).get("searched_as") or row.text,
            "will_be_branded": names_brand(reworded, tracked.brand_names),
        }
        row.text = reworded
    if _open_requests(session, tenant.id) >= MAX_OPEN_REQUESTS:
        raise DiscoveryError(f"You have {MAX_OPEN_REQUESTS} requests waiting; wait for "
                             "those to be decided before asking for more.", 409)
    row.status = "requested"
    row.requested_by = by
    row.decided_by = None
    row.decided_at = None
    session.add(row)
    write_audit(session, tenant_id=tenant.id, actor=by,
                action=f"discovery.request {row.kind} #{row.id} {row.text[:80]!r}")
    return row


def dismiss_suggestion(session: Session, tenant: Tenant, suggestion_id: int,
                       by: str) -> TrackingSuggestion:
    """The client dismisses a suggestion, or withdraws a request. It is not
    suggested again. Caller commits."""
    assert tenant.id is not None
    row = _own(session, tenant.id, suggestion_id)
    if row.status == "approved":
        raise DiscoveryError("This has already been approved.", 409)
    if row.status != "dismissed":
        row.status = "dismissed"
        row.decided_by = "client"
        row.decided_at = utcnow()
        session.add(row)
        write_audit(session, tenant_id=tenant.id, actor=by,
                    action=f"discovery.dismiss {row.kind} #{row.id}")
    return row


def request_own(session: Session, tenant: Tenant, kind: str, text: str,
                by: str) -> TrackingSuggestion:
    """The client types a question or a rival of its own. Caller commits."""
    assert tenant.id is not None
    if kind not in ("question", "rival"):
        raise DiscoveryError("Ask for a question or a rival.")
    text = " ".join(text.split())
    limit = MAX_QUESTION_CHARS if kind == "question" else MAX_RIVAL_CHARS
    if not text:
        raise DiscoveryError("Type the question or the rival's name.")
    if len(text) > limit:
        raise DiscoveryError(f"Keep it under {limit} characters.")
    tracked = _tracked(session, tenant.id)
    key = shard_norm(text)
    evidence: dict[str, Any] = {"source": "client"}
    if kind == "question":
        if any(shard_norm(q.text) == key for q in tracked.queries):
            raise DiscoveryError("You already track this question.", 409)
        evidence["will_be_branded"] = names_brand(text, tracked.brand_names)
        evidence["summary"] = "You asked for this question."
    else:
        if not filter_untracked([text], tracked.brand_names):
            raise DiscoveryError("That is your own brand.", 409)
        if not filter_untracked([text], tracked.rival_aliases):
            raise DiscoveryError("You already track this rival.", 409)
        evidence["summary"] = "You asked for this rival."
    row = session.exec(select(TrackingSuggestion).where(
        TrackingSuggestion.tenant_id == tenant.id, TrackingSuggestion.kind == kind,
        TrackingSuggestion.key == key)).first()
    if row is not None and row.status == "approved":
        raise DiscoveryError("This has already been approved.", 409)
    if row is not None and row.status == "requested":
        return row
    if _open_requests(session, tenant.id) >= MAX_OPEN_REQUESTS:
        raise DiscoveryError(f"You have {MAX_OPEN_REQUESTS} requests waiting; wait for "
                             "those to be decided before asking for more.", 409)
    if row is None:
        row = TrackingSuggestion(tenant_id=tenant.id, kind=kind, text=text, key=key,
                                 evidence=evidence)
    else:
        # Asking in so many words overrides an earlier dismissal; the stored
        # evidence (if the data suggested it too) stays.
        row.evidence = {**(row.evidence or {}), "source": "client"}
        row.decided_by = None
        row.decided_at = None
    row.status = "requested"
    row.requested_by = by
    session.add(row)
    session.flush()
    write_audit(session, tenant_id=tenant.id, actor=by,
                action=f"discovery.request {kind} #{row.id} {text[:80]!r}")
    return row


# --- the operator ----------------------------------------------------------------


def operator_payload(session: Session, tenant: Tenant) -> dict[str, Any]:
    """Open requests and the last decisions, for the admin panel. Read only:
    it does not recompute suggestions."""
    assert tenant.id is not None
    rows = _rows(session, tenant.id)
    decided = sorted((r for r in rows if r.status in ("approved", "dismissed")
                      and r.decided_by not in (None, "client")),
                     key=lambda r: -(_utc(r.decided_at or r.created_at).timestamp()))
    return {
        "plan": plan_room(session, tenant),
        "open": [_public(r) for r in rows if r.status == "requested"],
        "decided": [{**_public(r), "decided_by": r.decided_by} for r in decided][:20],
    }


def _requested(session: Session, tenant: Tenant, suggestion_id: int) -> TrackingSuggestion:
    assert tenant.id is not None
    row = _own(session, tenant.id, suggestion_id)
    if row.status != "requested":
        raise DiscoveryError("Only a request the client has made can be decided "
                             f"(this one is {row.status}).", 409)
    return row


def approve(session: Session, tenant: Tenant, suggestion_id: int, by: str) -> dict[str, Any]:
    """Carry out a request: add the question, add the rival, or pause the
    question. Raises DiscoveryError, changing nothing, when it cannot be done
    (the plan is full, the thing is already tracked, the last competitive
    question). Audited. Caller commits."""
    assert tenant.id is not None
    row = _requested(session, tenant, suggestion_id)
    tracked = _tracked(session, tenant.id)
    made: dict[str, Any]
    if row.kind == "question":
        same = next((q for q in tracked.queries
                     if shard_norm(q.text) == shard_norm(row.text)), None)
        if same is not None:
            raise DiscoveryError(
                "This question is already tracked"
                + ("." if same.active else " (paused); resume it in the questions list."), 409)
        room = plan_room(session, tenant)
        if room["full"]:
            raise DiscoveryError(
                f"The {room['plan']} plan runs {room['max']} questions and {room['active']} "
                "are active, so this one would never be asked. Pause a question or change "
                "the plan, then approve it. Nothing was added.", 409)
        branded = names_brand(row.text, tracked.brand_names)
        query = Query(tenant_id=tenant.id, text=row.text, branded=branded,
                      corpus_tag="brand" if branded else "core")
        session.add(query)
        session.flush()
        made = {"query_id": query.id, "branded": branded}
        what = f"question q{query.id}{' branded' if branded else ''}"
    elif row.kind == "rival":
        if not filter_untracked([row.text], tracked.rival_aliases):
            raise DiscoveryError("This rival is already tracked.", 409)
        rival = Competitor(tenant_id=tenant.id, name=row.text)
        session.add(rival)
        session.flush()
        made = {"competitor_id": rival.id}
        what = f"rival c{rival.id}"
    elif row.kind == "pause":
        query = next((q for q in tracked.queries if shard_norm(q.text) == row.key), None)
        if query is None:
            raise DiscoveryError("This question is no longer tracked.", 409)
        try:
            set_query_active(session, tenant, query, False, by="admin")
        except QueryControlError as exc:
            raise DiscoveryError(str(exc)) from exc
        made = {"query_id": query.id, "paused": True}
        what = f"pause q{query.id}"
    else:
        raise DiscoveryError("Unknown kind of suggestion.")
    row.status = "approved"
    row.decided_by = by
    row.decided_at = utcnow()
    session.add(row)
    write_audit(session, tenant_id=tenant.id, actor=by,
                action=f"discovery.approve {tenant.slug} #{row.id} {what} {row.text[:80]!r}")
    return {"suggestion": _public(row), **made}


def decline(session: Session, tenant: Tenant, suggestion_id: int, by: str,
            note: str = "") -> TrackingSuggestion:
    """Turn a request down, with an optional note the client sees. Audited.
    Caller commits."""
    row = _requested(session, tenant, suggestion_id)
    row.status = "dismissed"
    row.decided_by = by
    row.decided_at = utcnow()
    note = " ".join(note.split())[:300]
    if note:
        row.evidence = {**(row.evidence or {}), "operator_note": note}
    session.add(row)
    write_audit(session, tenant_id=tenant.id, actor=by,
                action=f"discovery.decline {tenant.slug} #{row.id} {row.kind} {row.text[:80]!r}")
    return row
