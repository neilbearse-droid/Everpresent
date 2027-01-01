"""The evidence behind every recommendation, in one place.

A recommendation tells a client to spend time, so what it rests on has to be
checkable. This file holds every source the product cites, whether a person or
session has read it at the original, and what kind of evidence it is. The
"Evidence" grade on a card and "The evidence" line under it are derived
from here by rule (grade), never written by hand on the play.

Rules:
- A source counts only once it has been READ AT THE ORIGINAL (`checked` is the
  date). A source that has not been read is never named to a client and adds
  nothing to a grade, however well known the claim is.
- A figure is quoted only from a source read at the original.
- The grade says what kind of evidence exists, not how sure we feel:
    official    the platform's own documentation says so (read at the original)
    strong      a peer-reviewed controlled experiment, corroborated by a second
                source, tests this lever directly
    moderate    one controlled experiment; or a mechanism a literature review
                supports; or the cause is measured in the client's own data
    emerging    an observed pattern, or our reasoning: untested
    unverified  the claim rests on documentation nobody has read here yet
- `ceiling` caps a grade where the critical survey of the field rates the lever
  lower than the rule alone would.

The yardstick is Martinez's critical survey of 45 GEO studies (July 2026). Its
conclusion frames everything here: content an engine has already retrieved
can be changed to get cited, but no reviewed technique shows a lasting,
cross-engine effect on being found in the first place, and none on traffic.
So no card promises a result; each says what kind of evidence it has, and the
proof engine measures what the fix did (api/proof_service.py).

To verify a source: read it at the original, check the claim's wording against
it, set `checked` to today, and run tests/test_evidence.py."""

from dataclasses import dataclass

GRADES = ("official", "strong", "moderate", "emerging", "unverified")
_ORDER = {"unverified": 0, "emerging": 1, "moderate": 2, "strong": 3, "official": 4}


@dataclass(frozen=True)
class Source:
    title: str
    by: str            # authors or publisher
    where: str         # venue, or the kind of page
    url: str
    date: str          # publication date (ISO, or year-month)
    kind: str          # official | peer_reviewed | preprint | vendor | independent
    design: str        # documentation | controlled | observational | survey
    checked: str = ""  # ISO date read at the original; "" = not read
    limits: str = ""   # one line: setting, sample, who the authors work for


SOURCES: dict[str, Source] = {
    # ---- read at the original on 2026-12-17 (PDFs from arXiv's public mirror) ----
    "survey": Source(
        "A Critical Survey of Generative Engine Optimization", "Olivier Martinez (Sciences Po)",
        "arXiv 2607.14035", "https://arxiv.org/abs/2607.14035", "2026-07-15",
        "preprint", "survey", checked="2026-12-17",
        limits="a single-author preprint reviewing 45 studies"),
    "what_gets_cited": Source(
        "What Gets Cited: Competitive GEO in AI Answer Engines",
        "Vishwakarma, Kumar and Jamidar", "SIGIR 2026 (arXiv 2605.25517)",
        "https://arxiv.org/abs/2605.25517", "2026-05-25",
        "peer_reviewed", "controlled", checked="2026-12-17",
        limits="a simulated setting: two pages placed in front of the model, 252,000 trials, "
               "six models, product-review articles; the authors work at a vendor"),
    "citechoice": Source(
        "CITECHOICE: A Causal Audit of How Document Presentation Redistributes Citation "
        "Credit in Agentic Search", "Selvam and Ghosh", "arXiv 2609.15164",
        "https://arxiv.org/abs/2609.15164", "2026-09-14",
        "preprint", "controlled", checked="2026-12-17",
        limits="113 document pairs replayed inside recorded search sessions"),
    "incumbent": Source(
        "Incumbent Advantage: Brand Bias and Cognitive Manipulation Dynamics in LLM "
        "Recommendation Systems", "Chu and Hou", "arXiv 2606.17443",
        "https://arxiv.org/abs/2606.17443", "2026-06",
        "preprint", "controlled", checked="2026-12-17",
        limits="models chose among ten product listings with ratings supplied to them, no web "
               "search; mainly one product category, three models"),
    "prominence": Source(
        "Prominence-Stratified Failure Modes in Retrieval-Augmented Commercial "
        "Recommendation: A 37,000-Run Audit", "Jack, Lehman, Maloney and Xu",
        "arXiv 2605.27439", "https://arxiv.org/abs/2605.27439", "2026-05-22",
        "preprint", "observational", checked="2026-12-17",
        limits="about 37,000 runs, 215 prompts, 533 brands; the authors work at a vendor"),
    "entity_bias": Source(
        "Per-Entity Bias Mapping for AI Visibility", "Zoltán Varga", "arXiv 2606.21595",
        "https://arxiv.org/abs/2606.21595", "2026-06-19",
        "preprint", "observational", checked="2026-12-17",
        limits="100 Hungarian B2B companies; a single author at a consultancy"),
    # ---- platform documentation: not yet read at the original ---------------------
    "openai_crawlers": Source(
        "Overview of OpenAI crawlers", "OpenAI", "developer documentation",
        "https://platform.openai.com/docs/bots", "", "official", "documentation"),
    "google_ai_features": Source(
        "AI features and your website", "Google Search Central", "documentation",
        "https://developers.google.com/search/docs/appearance/ai-features", "",
        "official", "documentation"),
    "google_robots_meta": Source(
        "Robots meta tag and X-Robots-Tag specifications", "Google Search Central",
        "documentation",
        "https://developers.google.com/search/docs/crawling-indexing/robots-meta-tag", "",
        "official", "documentation"),
    "bing_copilot": Source(
        "Bing Webmaster Guidelines", "Microsoft Bing", "documentation",
        "https://www.bing.com/webmasters/help/webmasters-guidelines-30fba23a", "",
        "official", "documentation"),
    "anthropic_crawlers": Source(
        "Does Anthropic crawl data from the web, and how can site owners block the crawler?",
        "Anthropic", "help center", "https://support.claude.com/en/articles/8896518", "",
        "official", "documentation"),
    "brave_crawler": Source(
        "Brave Search crawler", "Brave", "help page",
        "https://search.brave.com/help/brave-search-crawler", "", "official", "documentation"),
    "meta_crawlers": Source(
        "Meta web crawlers", "Meta", "developer documentation",
        "https://developers.facebook.com/docs/sharing/webmasters/web-crawlers", "",
        "official", "documentation"),
    "ftc_reviews": Source(
        "Trade Regulation Rule on the Use of Consumer Reviews and Testimonials",
        "US Federal Trade Commission", "final rule",
        "https://www.ftc.gov/legal-library/browse/rules/"
        "rule-use-consumer-reviews-testimonials", "2024-08",
        "official", "documentation"),
    "google_spam": Source(
        "Spam policies for Google web search", "Google Search Central", "documentation",
        "https://developers.google.com/search/docs/essentials/spam-policies", "",
        "official", "documentation"),
    "wikipedia_coi": Source(
        "Wikipedia: Conflict of interest", "Wikipedia", "policy page",
        "https://en.wikipedia.org/wiki/Wikipedia:Conflict_of_interest", "",
        "official", "documentation"),
}


@dataclass(frozen=True)
class Claim:
    """One evidence statement. `text` may name only sources read at
    the original (tests/test_evidence.py checks it)."""

    text: str
    basis: str                      # documentation | controlled | review | measured |
    #                                 observational | reasoning
    sources: tuple[str, ...] = ()
    ceiling: str = "official"       # the most this claim may be graded
    # Shown in place of `text` while a documentation source is still unread.
    unread_text: str = ""


CLAIMS: dict[str, Claim] = {
    # ---- can the engine reach the page at all --------------------------------------
    "access": Claim(
        "An engine can only show pages its search crawler may fetch. Each engine documents "
        "its own: OAI-SearchBot for ChatGPT search, Bing's index for Copilot, Googlebot for "
        "Google's AI answers, and Brave's index for Claude, whose crawler follows the rules "
        "set for Googlebot.",
        "documentation",
        ("openai_crawlers", "bing_copilot", "google_ai_features", "anthropic_crawlers",
         "brave_crawler"),
        unread_text="An engine can only show pages its search crawler may fetch. Which "
                    "crawler serves which engine is described in each engine's own "
                    "documentation; we have not yet re-read those pages ourselves."),
    "noindex": Claim(
        "A page with a noindex tag is dropped from search indexes, and an engine that "
        "searches cannot retrieve what is not indexed (Google's robots meta tag "
        "documentation).",
        "documentation", ("google_robots_meta",),
        unread_text="A noindex tag tells search engines to drop a page from their index, and "
                    "an engine that searches cannot retrieve what is not indexed. This is "
                    "how the tag is documented; we have not yet re-read that page ourselves."),
    "google_ai": Claim(
        "Google says its AI Overviews and AI Mode need no special markup: a page has to be "
        "indexed and eligible for a snippet.",
        "documentation", ("google_ai_features",),
        unread_text="Google's AI answers draw on its ordinary index, so a page has to be "
                    "indexed and eligible for a snippet. We have not yet re-read Google's "
                    "own page on this ourselves."),
    # ---- is the page among what the engine retrieves -------------------------------
    "retrieval": Claim(
        "A page that is not among the results an engine retrieves cannot be cited, however "
        "well it is written, and position among the retrieved pages is one of the two "
        "best-tested factors in what gets cited (2026 survey of 45 studies, arXiv "
        "2607.14035). Getting retrieved is ordinary search work: no reviewed study shows a "
        "method that reliably does it across engines.",
        "review", ("survey", "what_gets_cited"), ceiling="moderate"),
    # Only Google's top 10 for the question as typed speaks here. Engines
    # search rewritten sub-queries and not all of them use Google, so the
    # diagnosis is a proxy and the card says so; the grade stays at the
    # weaker of the two page jobs whichever way the proxy points.
    "retrieval_proxy": Claim(
        "The only sign we have is Google's top 10 for the question as typed, and no page of "
        "yours is in it. That is a proxy: engines search reworded sub-questions, and not "
        "all of them use Google. A page that is not among what an engine retrieves cannot "
        "be cited (2026 survey of 45 studies, arXiv 2607.14035), and no reviewed study "
        "shows a method that reliably gets a page retrieved.",
        "review", ("survey",), ceiling="moderate"),
    "relevance_proxy": Claim(
        "A page of yours is in Google's top 10 for the question as typed. That is the only "
        "sign we have that engines can find it, and it is a proxy: engines search reworded "
        "sub-questions, and not all of them use Google. If the page is retrieved, how "
        "directly it answers the question is the best-tested factor in which source is "
        "cited first (Vishwakarma et al., SIGIR 2026, in a simulated setting).",
        "controlled", ("what_gets_cited", "survey"), ceiling="moderate"),
    # One re-asked answer per sub-search, on one engine: a pointer, not a
    # measurement of what that search returns. Graded as our reasoning.
    "subsearch": Claim(
        "Your own answers show the searches engines ran for this question (listed here). "
        "We asked each one on its own, once, on one engine, and that answer did not name "
        "or cite you. One sample does not show what those searches return, so treat the "
        "list as where to look first. A page that is not among what an engine retrieves "
        "cannot be cited (2026 survey of 45 studies, arXiv 2607.14035).",
        "reasoning", ("survey",)),
    # ---- once found, does it get cited --------------------------------------------
    "relevance": Claim(
        "Once an engine has found a page, how directly it answers the question is the "
        "best-tested factor in which source it cites first. A stated price and a recent "
        "date also helped, and layout-only changes did almost nothing (Vishwakarma et al., "
        "SIGIR 2026: 252,000 trials in a simulated setting, by authors at a vendor; rated "
        "strong in controlled settings by a 2026 survey of 45 studies, arXiv 2607.14035).",
        "controlled", ("what_gets_cited", "survey", "citechoice")),
    "fresh": Claim(
        "A recent date on a page consistently helped it get cited first in a controlled test "
        "(Vishwakarma et al., SIGIR 2026). A 2026 survey rates recency a moderate signal "
        "that matters most for time-sensitive and commercial questions (arXiv 2607.14035).",
        "controlled", ("what_gets_cited", "survey"), ceiling="moderate"),
    "extractable": Claim(
        "Verifiable figures, definitions and references made engines use a page more in "
        "several controlled tests, once the page had been retrieved. A 2026 survey of 45 "
        "studies gives this moderate confidence and notes it depends on the question (arXiv "
        "2607.14035).",
        "controlled", ("survey", "what_gets_cited"), ceiling="moderate"),
    # A fetch in the logs is measured; that the fetch was for one of the
    # client's tracked questions, and that the page lost a citation there, is
    # not. So this is graded as our reasoning, not as a measured cause.
    "read_not_cited": Claim(
        "Your logs show an assistant fetching these pages while answering someone, and no "
        "answer we measured cites them. The logs do not say which question a fetch was for, "
        "so it may not be one you track. That these pages are being read and passed over "
        "is our reading of the two facts together, not something measured.",
        "reasoning"),
    # ---- the cause is measured in the client's own data ---------------------------
    "broken": Claim(
        "Your logs show AI bots getting errors on these pages. A page a bot cannot load "
        "cannot be read or quoted.",
        "measured"),
    "own_pages": Claim(
        "AI answers cite these pages of yours (the counts are shown), so what they say is "
        "what an answer can repeat, and a page that errors or is out of date is read that way.",
        "measured"),
    "accuracy_own": Claim(
        "Your own page states the wrong value, and the answers that repeat it cite that "
        "page: both are measured here. How quickly a correction reaches answers is not "
        "known; answers from a model's memory change only when it is retrained.",
        "measured"),
    # ---- observed patterns and reasoning: untested --------------------------------
    "accuracy": Claim(
        "The answers that state the wrong value cite the pages listed here, so those are "
        "the first places to look. How quickly a correction reaches answers is not known, "
        "and answers from a model's memory change only when it is retrained.",
        "reasoning"),
    "earned": Claim(
        "On live engines, third-party coverage is over-represented among the pages cited. "
        "That is an observed pattern from a snapshot study, not a tested cause (reviewed in "
        "a 2026 survey of 45 studies, arXiv 2607.14035).",
        "observational", ("survey",)),
    "reviews": Claim(
        "In a controlled test where models chose among product listings, a rating lead of "
        "under 0.1 stars was enough to end a well-known brand's advantage (Chu and Hou, "
        "arXiv 2606.17443: ratings were supplied to the model, mainly one product category). "
        "Whether engines read ratings off review sites the same way is not tested.",
        "controlled", ("incumbent",), ceiling="moderate"),
    "community": Claim(
        "The threads and videos listed here are cited in your own answers. Whether taking "
        "part changes what engines say has not been tested. Undisclosed or fake "
        "participation breaks these sites' rules.",
        "reasoning"),
    "reference": Claim(
        "The reference entries listed here are cited in your own answers. No study we have "
        "read shows how much an entry changes what engines say.",
        "reasoning"),
    "site_search": Claim(
        "Your own answers show engines searching inside rivals' sites (the lookups are "
        "listed). What a site says about itself is what the engine reads there. Whether "
        "matching it changes answers has not been tested.",
        "reasoning"),
    "owned_docs": Claim(
        "Few of ChatGPT's citations on these questions point at your own site (the share "
        "is shown). Help, docs and pricing pages are the brand pages an engine can quote "
        "for facts: that is our reasoning, not a measured pattern. Whether this raises how "
        "often you are named has not been tested.",
        "reasoning"),
    "primary_sources": Claim(
        "Answers to your questions cite studies and official data (the counts are shown). "
        "Linking the source behind a claim gives an engine something it can check; that is "
        "our reasoning. Verifiable figures and references made engines use a page more in "
        "controlled tests once it had been retrieved, with moderate confidence (2026 survey "
        "of 45 studies, arXiv 2607.14035).",
        "controlled", ("survey", "what_gets_cited"), ceiling="moderate"),
    "training": Claim(
        "Answers from a model's memory change only when the model is retrained, months "
        "apart, so nothing here moves fast. Coverage on other sites is the only lever we "
        "know of, and no study we have read shows how much it moves memory.",
        "reasoning"),
    "meta": Claim(
        "Little is published on what makes Meta AI name one brand over another. These "
        "steps make sure its crawler can reach you and that your Meta pages carry current "
        "facts.",
        "reasoning"),
    "objection": Claim(
        "What an answer says about a brand comes from the pages it reads: reviews, "
        "comparisons and the brand's own site. No study has measured how quickly a caveat "
        "fades once those pages change, so treat this as a direction, not a proven tactic.",
        "reasoning"),
    # ---- framing and notices: not ranked ------------------------------------------
    "strategy": Claim(
        "In an audit of about 37,000 runs, the best-known brands appeared in nearly every "
        "retrieval but won 25 to 41% of the recommendations, and about half of specialist "
        "and regional brands never appeared at all (Jack et al., arXiv 2605.27439; the "
        "authors work at a vendor). The right work depends on where you start.",
        "observational", ("prominence",)),
    "logs": Claim(
        "Only server logs show whether AI bots can reach your pages, and which pages they "
        "read.",
        "reasoning"),
    "model_change": Claim(
        "A new model can change how often an engine searches and what it cites overnight. "
        "Compare periods on the same model, not across the switch.",
        "reasoning"),
}


def _read(claim: Claim) -> list[Source]:
    return [SOURCES[s] for s in claim.sources if SOURCES[s].checked]


def grade(key: str) -> str:
    """The evidence grade for a claim, by rule (see the module docstring)."""
    claim = CLAIMS[key]
    read = _read(claim)
    if claim.basis == "documentation":
        out = "official" if any(s.kind == "official" for s in read) else "unverified"
    elif claim.basis == "controlled":
        tests = [s for s in read if s.design == "controlled"]
        peer = any(s.kind == "peer_reviewed" for s in tests)
        corroborated = len(read) >= 2
        out = ("strong" if tests and peer and corroborated
               else "moderate" if tests or any(s.design == "survey" for s in read)
               else "emerging")
    elif claim.basis == "review":
        out = "moderate" if any(s.design == "survey" for s in read) else "emerging"
    elif claim.basis == "measured":
        out = "moderate"
    else:  # observational, reasoning
        out = "emerging"
    if out != "unverified" and _ORDER[out] > _ORDER[claim.ceiling]:
        out = claim.ceiling
    return out


def why(key: str) -> str:
    """The evidence line for a claim: its text, or the plainer
    wording while its documentation has not been read at the original."""
    claim = CLAIMS[key]
    if grade(key) == "unverified" and claim.unread_text:
        return claim.unread_text
    return claim.text


def evidence(key: str) -> tuple[str, str]:
    """(grade, why) for a play, in the order Play takes them."""
    return grade(key), why(key)


def unread() -> list[tuple[str, Source]]:
    """Sources a claim leans on that nobody has read at the original yet."""
    used = {s for c in CLAIMS.values() for s in c.sources}
    return [(k, s) for k, s in SOURCES.items() if k in used and not s.checked]
