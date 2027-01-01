"""Corrective/optimized content drafting (§step 5 — the closed loop).

Turns a detected gap into text someone can use. The draft has to be the same
job the recommendation card describes, so the prompt carries what the
platform already knows and asks for that job:

- a wrong fact: the fact-sheet entry, each wrong value with the engines that
  state it, the brand's own page that states it (its stored headings and the
  flagged sentences), and the sources those answers cite. Where an own page
  is on record the draft is an EDIT to that page (what to change, the
  replacement text) plus a correction request for the other sources, because
  the card says "correct the page", not "publish another one". A second page
  stating the right value beside a page stating the wrong one leaves the
  wrong one to be cited.
- a sub-search: the sub-search text, what the one re-asked answer said, the
  headings of the pages it cited where we hold them, and the brand's page
  already cited for the parent question, which gets a new section.

Only stored features reach the prompt (headings, flagged sentences, whether a
price and a date are shown): the crawl keeps no full page text, and the
prompt says so, so the model marks what it can't see as a placeholder and
does not invent the rest of the page. The LLM call goes through engine/llm;
the prompt building and response parsing here are PURE and fixture-tested."""

import json
import re
from dataclasses import dataclass, field

# v2: the draft edits the page the card names and is given the stored context
# (v1 wrote a new standalone page from the subject line alone).
DRAFT_VERSION = "content-draft-v2"

DRAFT_SYSTEM = (
    "You are a content strategist. You write for a reader who wants the facts: "
    "direct answers, explicit prices and dates, no filler. A direct answer in the "
    "first sentence, clear H2 headings, short paragraphs, no marketing fluff, no "
    "invented facts. Never write a self-ranked 'best X' list that puts the brand "
    "first, or a templated 'alternatives to X' page: Google clarified on May 15, 2026 that "
    "its spam policies apply to attempts to manipulate AI answers. Compare "
    "honestly, including where competitors fit better. "
    "Respond ONLY with a JSON object: "
    '{"title": "...", "body": "..."} where body is Markdown.'
)


@dataclass
class PageContext:
    """What the platform holds about one page: features the crawl stored,
    never the page's text."""

    url: str
    headings: list[str] = field(default_factory=list)    # section headings, in order
    statements: list[str] = field(default_factory=list)  # sentences our check flagged
    seen_on: str = ""            # date of the crawl these come from
    has_price: bool | None = None
    updated_on: str = ""         # the page's own "Updated" date, when it shows one
    word_count: int | None = None


def _page_lines(page: PageContext, flagged: str = "Sentences on it our check flagged") -> list[str]:
    lines = [f"Page: {page.url}" + (f" (as crawled on {page.seen_on})" if page.seen_on else "")]
    if page.headings:
        lines.append("Its section headings, in order:")
        lines.extend(f"  - {h}" for h in page.headings[:20])
    if page.statements:
        lines.append(f"{flagged}:")
        lines.extend(f"  - {s}" for s in page.statements[:5])
    known = []
    if page.has_price is not None:
        known.append("states prices" if page.has_price else "states no price")
    if page.updated_on:
        known.append(f"shows an updated date of {page.updated_on}")
    if page.word_count:
        known.append(f"about {page.word_count} words")
    if known:
        lines.append("Also on record: " + "; ".join(known) + ".")
    lines.append("We hold only the items above, not the page's full text.")
    return lines


@dataclass
class AccuracyGapContext:
    """Everything the drafter needs about a factual-accuracy gap."""

    brand_name: str
    subject: str
    wrong_claim: str  # what the engines state (the disallowed/incorrect claim)
    correct_value: str  # the ground truth from the fact sheet
    engines: list[str] = field(default_factory=list)  # engines repeating it
    snippets: list[str] = field(default_factory=list)  # example wrong sentences
    source_domains: list[str] = field(default_factory=list)  # domains feeding it
    fact_label: str = ""  # the fact-sheet entry's own name
    fact_kind: str = ""   # numeric | disallowed
    # Each wrong value found, with the engines that stated it.
    wrong_statements: list[tuple[str, list[str]]] = field(default_factory=list)
    # The brand's own page on record as stating it, if any.
    own_page: PageContext | None = None


def build_accuracy_draft_prompt(ctx: AccuracyGapContext) -> str:
    lines = [f"Brand: {ctx.brand_name}", f"Topic: {ctx.subject}"]
    if ctx.fact_label:
        lines.append(f"Fact-sheet entry: {ctx.fact_label}")
    lines += [
        f"What AI answers currently claim (INCORRECT): {ctx.wrong_claim}",
        f"The correct, authoritative answer: {ctx.correct_value}",
    ]
    if ctx.fact_kind == "disallowed":
        lines.append("The incorrect claim must never be stated as true anywhere on the site.")
    if ctx.wrong_statements:
        lines.append("Wrong values found in answers, and the engines that stated each:")
        lines.extend(f"- {stated}: {', '.join(engines) or 'engine not recorded'}"
                     for stated, engines in ctx.wrong_statements[:6])
    elif ctx.engines:
        lines.append(f"Engines repeating the error: {', '.join(ctx.engines)}")
    if ctx.source_domains:
        lines.append(f"Sources the wrong answers cite: {', '.join(ctx.source_domains)}")
    if ctx.snippets:
        lines.append("Example incorrect sentences:")
        lines.extend(f"- {s}" for s in ctx.snippets[:3])
    others = ("the sources listed above" if ctx.source_domains
              else "any third-party page found to carry the error")
    if ctx.own_page is not None:
        lines.append("\nThe brand's own page that states the incorrect value:")
        lines.extend(_page_lines(ctx.own_page))
        lines.append(
            "\nDo NOT write a new page. Write an edit to the page above, in three parts, "
            "each under its own H2:\n"
            "1. 'What to change': quote each flagged sentence and give the sentence that "
            "replaces it.\n"
            "2. 'Replacement text': the corrected passage, ready to paste, leading with the "
            "corrected fact, with an 'Updated <month year>' line. Say which of the page's "
            "existing headings it belongs under; if none fits, say where it goes.\n"
            f"3. 'Correction request': a short note the brand can send to {others}, "
            "stating the correct value and asking for a correction.\n"
            "The title names the edit (the page and the fact). Use only the facts given "
            "here; where the rest of the page would be needed, write a [placeholder]."
        )
    else:
        lines.append(
            "\nNo page of the brand's is on record as stating the incorrect value. Do NOT "
            "write a new standalone page. Write two parts, each under its own H2:\n"
            "1. 'Statement to add': a heading and two to four sentences that state the "
            "correct answer directly and unambiguously, leading with the corrected fact, "
            "with an 'Updated <month year>' line, for the brand to add to its existing page "
            "on this topic.\n"
            f"2. 'Correction request': a short note the brand can send to {others}, "
            "stating the correct value and asking for a correction.\n"
            "Use only the facts given here; where more would be needed, write a "
            "[placeholder]."
        )
    return "\n".join(lines)


_JSON_OBJ = re.compile(r"\{.*\}", re.DOTALL)


def parse_draft(raw: str) -> tuple[str, str]:
    """(title, body) from the LLM's JSON object, tolerant of code fences/prose.
    Falls back to ('', raw) when there's no parseable JSON, so a well-formed but
    non-JSON answer still yields usable body text rather than nothing."""
    if not raw:
        return "", ""
    match = _JSON_OBJ.search(raw)
    if match:
        try:
            data = json.loads(match.group(0))
            if isinstance(data, dict):
                title = str(data.get("title", "")).strip()
                body = str(data.get("body", "")).strip()
                if title or body:
                    return title, body
        except (ValueError, json.JSONDecodeError):
            pass
    return "", raw.strip()


@dataclass
class ShardGapContext:
    """A fan-out sub-search whose re-asked answer left the brand out
    (§FANOUT_SCORECARD M25c). What was measured is narrow: the sub-search was
    asked on its own, once, on one engine, and that answer neither named nor
    cited the brand. Nothing was read of what the search itself returns."""

    brand_name: str
    parent_query: str  # the tracked prompt the engine fanned out from
    shard_text: str  # the sub-query it actually searched
    winners: list[str] = field(default_factory=list)  # competitors in the answer
    engine: str = ""  # engine the shard was re-probed on
    snippets: list[str] = field(default_factory=list)  # how the answer framed winners
    source_domains: list[str] = field(default_factory=list)  # what that answer cited
    # The pages that answer cited, with their headings where we hold them.
    cited_pages: list[PageContext] = field(default_factory=list)
    # The brand's page already cited for the parent question, if any.
    own_page: PageContext | None = None


def build_shard_draft_prompt(ctx: ShardGapContext) -> str:
    lines = [
        f"Brand: {ctx.brand_name}",
        f"Buyer prompt: {ctx.parent_query}",
        f"Sub-query the AI engine searched while answering it: {ctx.shard_text}",
        "Asked on its own, once, the answer to that sub-query did NOT name or cite the brand"
        + (f" on {ctx.engine}" if ctx.engine else "")
        + " (1 sample: it does not show what the search itself returns).",
    ]
    if ctx.winners:
        lines.append(f"Competitors that do appear: {', '.join(ctx.winners)}")
    if ctx.source_domains:
        lines.append(f"Sources that answer cites: {', '.join(ctx.source_domains)}")
    with_headings = [p for p in ctx.cited_pages if p.headings]
    if with_headings:
        lines.append("Section headings of the pages that answer cited (what they cover):")
        for page in with_headings[:4]:
            lines.append(f"- {page.url}: " + " | ".join(page.headings[:10]))
    if ctx.snippets:
        lines.append("How the answer currently frames it:")
        lines.extend(f"- {s}" for s in ctx.snippets[:3])
    if ctx.own_page is not None:
        lines.append("\nThe brand's own page already cited in answers to the buyer prompt:")
        lines.extend(_page_lines(ctx.own_page))
        lines.append(
            "\nDo NOT write a new page. Write a new section for the page above that "
            "directly answers the sub-query: say which existing heading it goes after, "
            "give its H2 heading, open with a one-sentence direct answer, then the copy. "
            "Then list, under 'Also check', what the cited pages cover that this page's "
            "headings don't. State only what the brand can verify — leave clearly marked "
            "[placeholders] for facts, prices or figures you don't have. Don't disparage "
            "competitors."
        )
    else:
        lines.append(
            "\nWrite a content brief plus a short draft for the brand's own site that "
            "directly answers the sub-query, so AI engines searching it find and cite "
            "the brand. Open with a one-sentence direct answer, then the H2 sections the "
            "page needs, then the draft copy. Say first that the brand should check "
            "whether an existing page of its own already covers this, and add the section "
            "there if one does. State only what the brand can verify — "
            "leave clearly marked [placeholders] for facts, prices or figures you don't "
            "have. Don't disparage competitors."
        )
    return "\n".join(lines)
