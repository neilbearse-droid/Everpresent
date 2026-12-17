"""Was a page of the brand's found for a question? The step before citation.

An engine that searches can only cite pages its search returned. So a page
play has two different jobs depending on where the brand drops out:

  not found   no page of the brand's was among what the engines retrieved:
              getting it found is search work (indexing, a page that targets
              the question and the searches behind it, links to it)
  found       a page of the brand's was retrieved, or ranks in Google's top
              10, and the answer still cites others: what the page says
              decides (the best-tested lever in the research; api/evidence.py)
  unknown     we can't see enough of what was retrieved to say

What we can see, per question, from data the product already collects:
- the pages every answer cites (all engines);
- the pages an answer retrieved but didn't cite, where the engine shows them
  (Claude always; ChatGPT when it returns its source list);
- Google's organic top 10 for the question, from the same SerpApi search that
  captures the AI Overview (no extra cost).

An answer that cites an own page proves it was found. An answer that cites
none proves nothing unless we can also see what it retrieved, so "not found"
is only said when Google's top 10 is known, or enough answers show their
retrieved pages, and none of it includes the brand."""

from collections import Counter, defaultdict
from dataclasses import dataclass, field
from urllib.parse import urlsplit

from sqlmodel import Session, col, select

from api.impact import Universe
from api.models import Citation, ConsultedSource, QueryClassification, Result

# Answers that show their retrieved pages before "none of them found you"
# counts on its own (without Google's top 10).
MIN_VISIBLE = 3
GOOGLE_TOP = 10


@dataclass
class Retrieval:
    verdict: str = "unknown"            # found | not_found | unknown
    google_known: bool = False          # Google's top 10 was captured for this question
    google_rank: int | None = None      # 1-based position of the first own page in it
    google_url: str = ""
    answers: int = 0                    # measured answers to the question
    found_answers: int = 0              # ...whose cited or retrieved pages include an own page
    visible_answers: int = 0            # ...that show what they retrieved, not only cited
    found_by: list[str] = field(default_factory=list)   # engine labels
    page: str = ""                      # the own page found most often

    def facts(self) -> str:
        """One sentence of what was seen, for the card."""
        parts = []
        if self.google_rank:
            parts.append(f"your page ranks #{self.google_rank} on Google for it")
        elif self.google_known:
            parts.append(f"Google's top {GOOGLE_TOP} for it doesn't list you")
        if self.found_answers:
            parts.append(f"{self.found_answers} of {self.answers} answers retrieved a page of "
                         f"yours ({', '.join(self.found_by[:4])})")
        elif self.visible_answers:
            parts.append(f"none of the {self.visible_answers} answers that show what they "
                         "retrieved included a page of yours")
        if not parts:
            return ""
        text = "; ".join(parts)
        return text[0].upper() + text[1:] + "."


def _owned(domain: str, owned: list[str]) -> bool:
    from engine.processing.citations import domain_is_owned

    return bool(domain) and domain_is_owned(domain, owned)


def retrieval_by_question(
    session: Session, tenant_id: int, uni: Universe, questions: list[str]
) -> dict[str, Retrieval]:
    """A Retrieval per question, over the universe's answers (last 28 days)."""
    from api.dashboards_service import _owned_domains, _surface_label

    wanted = set(questions)
    if not wanted:
        return {}
    owned = _owned_domains(session, tenant_id)
    q_of = {a.id: a.query_text for a in uni.answers.values() if a.query_text in wanted}
    surface_of = {a.id: a.surface for a in uni.answers.values()}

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

    out: dict[str, Retrieval] = {}
    for q in wanted:
        ids = [rid for rid, text in q_of.items() if text == q]
        r = Retrieval(answers=len(ids))
        hits = [rid for rid in ids if found.get(rid)]
        r.found_answers = len(hits)
        r.visible_answers = sum(1 for rid in ids if rid in visible)
        r.found_by = sorted({_surface_label(surface_of[rid]) for rid in hits})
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
        if r.found_answers or r.google_rank:
            r.verdict = "found"
            r.page = r.page or r.google_url
        elif r.google_known or r.visible_answers >= MIN_VISIBLE:
            r.verdict = "not_found"
        out[q] = r
    return out
