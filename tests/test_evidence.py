"""The evidence behind every recommendation (DECISIONS M73). These tests are
the guard: a card can't claim more than its sources support, and no source
reaches a client unless it was read at the original."""

import re
from dataclasses import replace
from pathlib import Path

import pytest
from sqlmodel import select

from api import evidence as ev
from api.evidence import CLAIMS, GRADES, SOURCES, grade, unread, why
from api.retrieval_service import retrieval_by_question

ROOT = Path(__file__).resolve().parent.parent

# Text a client reads: the recommendation generator, the evidence registry,
# the dashboards and every web page.
CLIENT_TEXT = [
    *ROOT.glob("api/recommendations_service.py"),
    *ROOT.glob("api/evidence.py"),
    *ROOT.glob("api/source_routes.py"),
    *ROOT.glob("api/briefing_service.py"),
    *ROOT.glob("api/dashboards/*.py"),
    *ROOT.glob("app/src/**/*.tsx"),
    *ROOT.glob("app/src/**/*.ts"),
    # The audits and the bot table write text that reaches a screen too.
    *ROOT.glob("engine/audit/*.py"),
    *ROOT.glob("engine/agents/*.py"),
]

# Vendors and authors once cited from second-hand reports. Naming one again
# means adding it to api/evidence.py SOURCES and reading it first.
NEVER_READ = ("Ahrefs", "Otterly", "Qwairy", "Profound", "Peec", "Writesonic", "BrightEdge",
              "Surfer", "Seer Interactive", "Trustpilot", "Simon Willison", "Semrush",
              "Microsoft calls")


# Where a recommendation card's words are written. Anything these files say
# about the outside world has to be a registered claim (CLAIMS) or the
# client's own measured data.
CARD_TEXT = [ROOT / "api/recommendations_service.py", ROOT / "api/evidence.py"]
# Wording that asserts something on nobody's authority.
UNSOURCED = ("studies show", "research shows", "experts say", "by most accounts",
             "it is well known", "is known to", "industry data", "widely reported",
             "reportedly", "tend to cite", "tends to cite", "now cites most")
# Still in the crawler table (_KEY_BOTS) of recommendations_service.py: counted
# here so it can't spread. Drop the entry when that line is reworded.
KNOWN_UNSOURCED = {"by most accounts": 1}
# "<Name> says ...": the name must be the publisher of a registered source.
# "AI says" is the label on the client's own quoted answers.
ATTRIBUTION = re.compile(r"\b([A-Z][A-Za-z-]+)(?:'s)? (?:says|said|reports|reported|"
                         r"recommends|confirmed|clarified|announced)\b")


def _strings(path: Path) -> str:
    """The text of a file without its comments, roughly: what can reach a
    reader. Python comments and JS line comments are dropped."""
    text = path.read_text(encoding="utf-8")
    if path.suffix == ".py":
        return "\n".join(line.split("#", 1)[0] if line.lstrip().startswith("#") else line
                         for line in text.splitlines())
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("//"))


def test_every_claim_points_at_registered_sources_and_a_valid_grade():
    for key, claim in CLAIMS.items():
        assert claim.basis in ("documentation", "controlled", "review", "measured",
                               "observational", "reasoning"), key
        assert set(claim.sources) <= set(SOURCES), key
        assert grade(key) in GRADES, key
        assert why(key).strip(), key


def test_no_unread_source_is_named_to_a_client():
    unread_tokens = []
    for s in SOURCES.values():
        if s.checked:
            continue
        arxiv = re.search(r"(\d{4}\.\d{5})", s.url)
        if arxiv:
            unread_tokens.append(arxiv.group(1))
    for key in CLAIMS:
        for token in unread_tokens:
            assert token not in why(key), (key, token)
    for path in CLIENT_TEXT:
        text = _strings(path)
        for name in NEVER_READ:
            assert name not in text, f"{path.relative_to(ROOT)} names {name!r}"
        # Every paper a client can see cited has been read at the original.
        for arxiv in set(re.findall(r"arXiv[ :]*(\d{4}\.\d{5})", text)):
            assert any(arxiv in s.url and s.checked for s in SOURCES.values()), \
                f"{path.relative_to(ROOT)} cites arXiv {arxiv}, not read at the original"


def test_card_text_asserts_nothing_outside_the_registry():
    publishers = {s.by.replace(",", " ").split()[0] for s in SOURCES.values()} | {"AI"}
    for path in CARD_TEXT:
        text = _strings(path)
        low = text.lower()
        for phrase in UNSOURCED:
            allowed = KNOWN_UNSOURCED.get(phrase, 0) if path.name.startswith("recomm") else 0
            assert low.count(phrase) <= allowed, \
                f"{path.relative_to(ROOT)} says {phrase!r}: register the claim or reword it"
        for who in ATTRIBUTION.findall(text):
            assert who in publishers, \
                f"{path.relative_to(ROOT)} attributes a statement to {who!r}, not a source"


def test_grades_follow_the_rule():
    # Platform documentation counts as official only once it has been read.
    assert grade("access") == "unverified" and why("access") == CLAIMS["access"].unread_text
    # A peer-reviewed controlled study plus a second read source: strong.
    assert grade("relevance") == "strong"
    # The same kind of support, capped where the survey rates the lever lower.
    assert grade("fresh") == "moderate" and grade("extractable") == "moderate"
    # A mechanism from the literature review: moderate. Measured in the
    # client's own data: moderate. Patterns and reasoning: emerging.
    assert grade("retrieval") == "moderate"
    # A sub-search marked missing is one re-asked answer: our reasoning.
    assert grade("subsearch") == "emerging"
    # Only Google's top 10 speaks: the card keeps the weaker grade either way.
    assert grade("retrieval_proxy") == "moderate" and grade("relevance_proxy") == "moderate"
    assert grade("broken") == "moderate" and grade("accuracy_own") == "moderate"
    for key in ("earned", "community", "reference", "objection", "training", "meta"):
        assert grade(key) == "emerging", key
    # Nothing rests on an unread source and still claims more than emerging,
    # except documentation shown as unverified.
    for key, claim in CLAIMS.items():
        if claim.sources and not any(SOURCES[s].checked for s in claim.sources):
            assert grade(key) in ("unverified", "emerging"), key


def test_reading_the_docs_is_what_makes_a_claim_official(monkeypatch):
    read = {k: replace(s, checked="2026-12-17") if s.kind == "official" else s
            for k, s in SOURCES.items()}
    monkeypatch.setattr(ev, "SOURCES", read)
    assert ev.grade("access") == "official" and ev.why("access") == CLAIMS["access"].text
    assert ev.grade("noindex") == "official"
    # An unread controlled study adds nothing.
    stripped = {k: replace(s, checked="") if s.design == "controlled" else s
                for k, s in SOURCES.items()}
    monkeypatch.setattr(ev, "SOURCES", stripped)
    assert ev.grade("relevance") == "moderate"  # the survey alone
    assert ev.grade("reviews") == "emerging"


def test_the_unread_list_is_the_documentation_to_check():
    keys = {k for k, _s in unread()}
    assert keys and all(SOURCES[k].kind == "official" for k in keys)


@pytest.fixture
def demo(db_session, monkeypatch, tmp_path):
    from api.config import get_settings
    from api.demo_client import SLUG, build_demo_client
    from api.models import Tenant

    monkeypatch.setattr(get_settings(), "raw_storage_dir", str(tmp_path))
    build_demo_client(db_session)
    return db_session.exec(select(Tenant).where(Tenant.slug == SLUG)).one()


def test_every_generated_card_takes_its_evidence_from_the_registry(demo, db_session):
    from api.models import Recommendation

    pairs = {ev.evidence(k) for k in CLAIMS}
    recs = db_session.exec(select(Recommendation).where(
        Recommendation.tenant_id == demo.id, Recommendation.branch != "manual")).all()
    assert recs
    for r in recs:
        assert (r.evidence, r.why) in pairs, (r.gap_ref, r.evidence, r.why[:60])


def test_found_and_not_found_are_told_apart(demo, db_session):
    from api.demo_client import Q_CHEAP, Q_COST
    from api.impact import Universe

    uni = Universe(db_session, demo.id)
    look = retrieval_by_question(db_session, demo.id, uni, [Q_CHEAP, Q_COST])
    cheap, cost = look[Q_CHEAP], look[Q_COST]
    # Not in Google's top 10 and no answer cites a page of Northpeak's.
    assert cheap.verdict == "not_found" and cheap.google_known and cheap.google_rank is None
    assert cheap.found_answers == 0
    # Ranks #4 on Google and was cited by several engines in the window.
    assert cost.verdict == "found" and cost.google_rank == 4
    assert cost.page.endswith("/blog/website-cost-guide") and cost.found_answers > 0
    # The card says exactly what was seen (was: "ranks #4 on Google").
    assert "#4 in Google's top 10 for this question as typed" in cost.facts()


def test_without_ranking_or_retrieved_pages_the_verdict_is_unknown(db_session):
    from api.impact import Universe
    from api.models import Tenant

    t = Tenant(name="Acme", slug="acme")
    db_session.add(t)
    db_session.commit()
    assert t.id is not None
    r = retrieval_by_question(db_session, t.id, Universe(db_session, t.id), ["best crm"])
    assert r["best crm"].verdict == "unknown" and r["best crm"].facts() == ""


def test_google_top_ten_is_kept_from_the_search_already_paid_for():
    from engine.retrievers.google_aio import AIOCaptureSummary, parse_serpapi_payload

    out = parse_serpapi_payload({
        "ai_overview": {},
        "organic_results": [{"position": 2, "link": "https://b.example/x"},
                            {"position": 1, "link": "https://a.example/"}],
    })
    assert out.summary.organic_urls == ["https://a.example/", "https://b.example/x"]
    # No organic block (or an old capture): unknown, never "not ranked".
    assert parse_serpapi_payload({"ai_overview": {}}).summary.organic_urls is None
    assert AIOCaptureSummary(ran=False).organic_urls is None
