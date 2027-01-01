"""Was a page of the brand's found for a question? The step before citation.

An engine that searches can only cite pages its search returned. So a page
play has two different jobs depending on where the brand drops out:

  not found   no page of the brand's was among what the engine retrieved:
              getting it found is search work (indexing, a page that targets
              the question and the searches behind it, links to it)
  found       the engine retrieved or cited a page of the brand's, repeatedly,
              and its answers still leave the brand out: what the page says
              decides (the best-tested lever in the research; api/evidence.py)
  unknown     we can't see enough of what was retrieved to say

The verdict is per engine family, because the evidence is. What we can see,
per question, from data the product already collects:
- the pages each answer cites (every engine);
- the pages an answer retrieved but didn't cite, where the engine shows them
  (Claude always; ChatGPT when it returns its source list);
- Google's organic top 10 for the question as typed, from the same SerpApi
  search that captures the AI Overview (no extra cost).

Two limits decide how far each of these goes.

One hit is not "found". A page that turns up in a single answer out of many
may have come from one odd sub-search or one sample; FOUND_MIN_ANSWERS and
FOUND_MIN_SHARE ask for it twice and in at least a fifth of that engine's
answers to the question. Fewer reads as unknown, and the card says what was
seen.

Google's top 10 is a proxy. It is the ranking for the question as typed, on
Google. Engines search reworded sub-questions, and ChatGPT, Claude, Copilot
and Perplexity don't read Google's index. So the top 10 gives a verdict for
Google's own AI answers only (`basis` "google"), and a card whose only
evidence is the top 10 is told so (Retrieval.judge) and keeps the weaker
grade.

An answer that cites no own page proves nothing unless we can also see what
it retrieved, so an engine reads "not found" only when at least MIN_VISIBLE
of its answers show their retrieved pages and none includes the brand."""

from collections import Counter, defaultdict
from collections.abc import Iterable
from dataclasses import dataclass, field
from urllib.parse import urlsplit

from sqlmodel import Session, col, select

from api.engine_weights import FAMILY_LABELS
from api.impact import WINDOW_DAYS, Universe
from api.models import Citation, ConsultedSource, QueryClassification, Result

# Answers on one engine that show their retrieved pages before "none of them
# found you" counts for that engine.
MIN_VISIBLE = 3
GOOGLE_TOP = 10
# "Found" on an engine: an own page among what it retrieved or cited in at
# least this many answers, and in at least this share of its answers to the
# question. Two, so one sample never decides; a fifth, so two stray hits
# among dozens of answers don't read as the engine finding the page.
FOUND_MIN_ANSWERS = 2
FOUND_MIN_SHARE = 0.2
# The surfaces Google's organic ranking speaks for.
GOOGLE_FAMILIES = ("google_aio", "google_ai_mode")


@dataclass
class EngineRetrieval:
    """What one engine family's answers to a question show."""

    family: str
    answers: int = 0          # measured answers to the question on this engine
    found_answers: int = 0    # ...whose cited or retrieved pages include an own page
    visible_answers: int = 0  # ...that show what they retrieved, not only cited

    @property
    def label(self) -> str:
        return FAMILY_LABELS.get(self.family, self.family)

    @property
    def verdict(self) -> str:
        if (self.found_answers >= FOUND_MIN_ANSWERS
                and self.found_answers >= FOUND_MIN_SHARE * self.answers):
            return "found"
        if not self.found_answers and self.visible_answers >= MIN_VISIBLE:
            return "not_found"
        return "unknown"

    @property
    def state(self) -> str:
        """What this engine's answers show: found | not_seen | not_shown."""
        if self.found_answers:
            return "found"
        return "not_seen" if self.visible_answers else "not_shown"


def _and(items: list[str]) -> str:
    if len(items) <= 1:
        return "".join(items)
    return ", ".join(items[:-1]) + " and " + items[-1]


def _seen(engines: list[EngineRetrieval]) -> list[str]:
    """What was seen, one clause per kind of evidence, engines named."""
    by_state: dict[str, list[EngineRetrieval]] = defaultdict(list)
    for e in engines:
        by_state[e.state].append(e)
    out = []
    found = by_state["found"]
    if found:
        out.append(_and([f"{e.label} ({e.found_answers} of {e.answers} answers)"
                         for e in found]) + " retrieved or cited a page of yours")
    for state, clause in (
        ("not_seen", "not seen among the pages {who} retrieved or cited ({n})"),
        ("not_shown", "{who} cited no page of yours ({n}) and {do} show what else {they} "
                      "retrieved"),
    ):
        group = by_state[state]
        if group:
            many = len(group) > 1
            counts = [e.answers for e in group]
            noun = "answer" if counts[-1] == 1 else "answers"
            out.append(clause.format(
                who=_and([e.label for e in group]),
                n=(f"{counts[0]} {noun} each" if many and len(set(counts)) == 1
                   else f"{_and([str(c) for c in counts])} {noun}"),
                do="don't" if many else "doesn't", they="they" if many else "it"))
    return out


@dataclass
class Retrieval:
    google_known: bool = False          # Google's top 10 was captured for this question
    google_rank: int | None = None      # 1-based position of the first own page in it
    google_url: str = ""
    answers: int = 0                    # measured answers to the question
    found_answers: int = 0              # ...whose cited or retrieved pages include an own page
    visible_answers: int = 0            # ...that show what they retrieved, not only cited
    found_by: list[str] = field(default_factory=list)   # engines with at least one such answer
    page: str = ""                      # the own page found most often
    engines: dict[str, EngineRetrieval] = field(default_factory=dict)  # by family

    def judge(self, families: Iterable[str] | None = None) -> tuple[str, str]:
        """(verdict, basis) for a card about these engine families (all of
        them when None). basis "retrieved": what those engines' own answers
        retrieved or cited. basis "google": only Google's top 10 for the
        question as typed speaks, which is a proxy for every engine and a
        weak one for those that don't search Google; the card has to say so.
        Found on any of the engines wins: that page can be worked on now."""
        fams = None if families is None else set(families)
        mine = [e for f, e in self.engines.items() if fams is None or f in fams]
        if any(e.verdict == "found" for e in mine):
            return "found", "retrieved"
        if any(e.verdict == "not_found" for e in mine):
            return "not_found", "retrieved"
        if self.google_known:
            return ("found" if self.google_rank else "not_found"), "google"
        return "unknown", ""

    @property
    def verdict(self) -> str:
        """found | not_found | unknown, over every engine."""
        return self.judge()[0]

    def facts(self, families: Iterable[str] | None = None) -> str:
        """Exactly what was seen, for the card: Google's top 10, then each
        engine the card is about (and any other that did find a page)."""
        fams = None if families is None else set(families)
        out = []
        if self.google_rank:
            out.append(f"A page of yours is #{self.google_rank} in Google's top {GOOGLE_TOP} "
                       "for this question as typed.")
        elif self.google_known:
            out.append(f"No page of yours is in Google's top {GOOGLE_TOP} for this question "
                       "as typed.")
        shown = [e for f, e in sorted(self.engines.items(), key=lambda kv: kv[1].label)
                 if e.answers and (fams is None or f in fams or e.found_answers)]
        if shown:
            out.append(f"In the last {WINDOW_DAYS} days: " + "; ".join(_seen(shown)) + ".")
        return " ".join(out)


def _owned(domain: str, owned: list[str]) -> bool:
    from engine.processing.citations import domain_is_owned

    return bool(domain) and domain_is_owned(domain, owned)


def retrieval_by_question(
    session: Session, tenant_id: int, uni: Universe, questions: list[str]
) -> dict[str, Retrieval]:
    """A Retrieval per question, over the universe's answers (last 28 days)."""
    from api.dashboards_service import _owned_domains

    wanted = set(questions)
    if not wanted:
        return {}
    owned = _owned_domains(session, tenant_id)
    q_of = {a.id: a.query_text for a in uni.answers.values() if a.query_text in wanted}

    found: dict[int, Counter[str]] = defaultdict(Counter)
    for rid, url, domain, cat in session.exec(
        select(col(Citation.result_id), col(Citation.url), col(Citation.domain),
               col(Citation.source_category))
        .join(Result, col(Result.id) == col(Citation.result_id))
        .where(*uni.conds, col(Result.query_text).in_(wanted))
    ).all():
        if rid in q_of and (cat == "brand" or _owned((domain or "").lower(), owned)):
            found[rid][url] += 1
    visible: set[int] = set()
    for rid, url, domain in session.exec(
        select(col(ConsultedSource.result_id), col(ConsultedSource.url),
               col(ConsultedSource.domain))
        .join(Result, col(Result.id) == col(ConsultedSource.result_id))
        .where(*uni.conds, col(Result.query_text).in_(wanted))
    ).all():
        if rid not in q_of:
            continue
        visible.add(rid)
        if _owned((domain or "").lower(), owned):
            found[rid][url] += 1

    # Google's organic top 10, from the newest capture of each question.
    google: dict[str, list[str]] = {}
    for row in sorted(
        session.exec(select(QueryClassification).where(
            QueryClassification.tenant_id == tenant_id,
            col(QueryClassification.query_text).in_(wanted))).all(),
        key=lambda r: r.updated_at,
    ):
        urls = (row.google_aio_signals or {}).get("organic_urls")
        if isinstance(urls, list):
            google[row.query_text] = [str(u) for u in urls][:GOOGLE_TOP]

    family_of_answer = {a.id: a.family for a in uni.answers.values()}
    out: dict[str, Retrieval] = {}
    for q in wanted:
        ids = [rid for rid, text in q_of.items() if text == q]
        r = Retrieval(answers=len(ids))
        hits = [rid for rid in ids if found.get(rid)]
        r.found_answers = len(hits)
        r.visible_answers = sum(1 for rid in ids if rid in visible)
        for rid in ids:
            e = r.engines.setdefault(family_of_answer[rid],
                                     EngineRetrieval(family_of_answer[rid]))
            e.answers += 1
            e.found_answers += 1 if found.get(rid) else 0
            e.visible_answers += 1 if rid in visible else 0
        r.found_by = sorted(e.label for e in r.engines.values() if e.found_answers)
        pages: Counter[str] = Counter()
        for rid in hits:
            pages.update(found[rid])
        r.page = pages.most_common(1)[0][0] if pages else ""
        if q in google:
            r.google_known = True
            for i, url in enumerate(google[q], start=1):
                host = (urlsplit(url).hostname or "").lower().removeprefix("www.")
                if _owned(host, owned):
                    r.google_rank, r.google_url = i, url
                    break
        r.page = r.page or r.google_url
        out[q] = r
    return out
