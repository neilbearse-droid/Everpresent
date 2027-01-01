"""Consultant sweep, stream E2: the search-likelihood classifier, the
recommendation cards built on it, and the drafts.

1. The classifier reads the observed search rate over a window, with a
   minimum count, and the page / memory cards are decided per engine.
2. A sub-search is worded as what was measured: one re-asked answer.
3. Found / not-found is per engine; one hit is not "found"; Google's top 10
   alone keeps the weaker grade and says so.
4. Card text asserts nothing about the outside world outside the registry.
5. The site-search card compares one rival at a time, and the site-wide
   cards fold into one.
6. A draft edits the page the card names, from the context already stored.
7. The odds behind each play are named constants."""

import ast
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from sqlmodel import select

from api import impact as odds
from api.evidence import CLAIMS, evidence, grade
from api.impact import Universe
from api.models import (
    AccuracyFinding,
    BrandFact,
    BrandProfile,
    Citation,
    Competitor,
    ConsultedSource,
    FanoutShard,
    Mention,
    PagePresence,
    PageSnapshot,
    Query,
    QueryClassification,
    Recommendation,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunMode,
    RunStatus,
    SurfaceCode,
    Tenant,
    utcnow,
)
from api.recommendations_service import (
    _RECRAWL,
    _owned_docs_play,
    _query_gaps,
    _query_plays,
    _research_play,
    _site_search_play,
    _subquery_plays,
    generate_recommendations,
    ranked_open,
)
from api.retrieval_service import (
    FOUND_MIN_ANSWERS,
    EngineRetrieval,
    retrieval_by_question,
)

ROOT = Path(__file__).resolve().parent.parent
CHATGPT, PERPLEXITY, CLAUDE, GEMINI = (SurfaceCode.openai_api, SurfaceCode.perplexity_api,
                                       SurfaceCode.claude_api, SurfaceCode.gemini_api)
Q = "best crm"


def _tenant(db) -> Tenant:
    t = Tenant(name="Acme", slug="acme")
    db.add(t)
    db.commit()
    db.add(BrandProfile(tenant_id=t.id, brand_name="Acme", domains=["acme.com"]))
    db.add(Competitor(tenant_id=t.id, name="Globex", aliases=[], domains=["globex.com"]))
    db.add(Competitor(tenant_id=t.id, name="Initech", aliases=[], domains=["initech.com"]))
    db.add(Query(tenant_id=t.id, text=Q))
    db.commit()
    return t


def _run(db, t) -> Run:
    run = Run(tenant_id=t.id, trigger="manual", status=RunStatus.complete)
    db.add(run)
    db.commit()
    return run


def _answer(db, t, run, surface, *, query=Q, named=False, searched=1, cites=(), consulted=(),
            variant=ResultVariant.search, mode=RunMode.A, days_ago=0, subs=None) -> Result:
    r = Result(run_id=run.id, tenant_id=t.id, query_text=query, persona_name="p",
               surface=surface, variant=variant, status=ResultStatus.ok, mode=mode,
               web_search_calls=searched, fanout_queries=subs or [],
               created_at=utcnow() - timedelta(days=days_ago))
    db.add(r)
    db.commit()
    db.add(Mention(result_id=r.id, tenant_id=t.id,
                   entity_type="brand" if named else "competitor",
                   entity_name="Acme" if named else "Globex", position=0, rank=1))
    for url in cites:
        domain = url.split("/")[2].removeprefix("www.")
        db.add(Citation(result_id=r.id, tenant_id=t.id, url=url, domain=domain,
                        source_category="brand" if domain == "acme.com" else "other"))
    for url in consulted:
        db.add(ConsultedSource(result_id=r.id, tenant_id=t.id, url=url,
                               domain=url.split("/")[2].removeprefix("www.")))
    db.commit()
    return r


def _label(db, t, surface, likelihood, *, query=Q, organic=None) -> None:
    db.add(QueryClassification(
        tenant_id=t.id, query_text=query, surface=surface, web_search_likelihood=likelihood,
        google_aio_signals={"organic_urls": organic} if organic is not None else {}))
    db.commit()


# ------------------------------------------- 1. the search-rate classifier ----

@pytest.fixture
def unforced(monkeypatch):
    """Every answer in these tests was free to search or not."""
    import api.processing_service as ps

    monkeypatch.setattr(ps, "FORCED_SEARCH_UNTIL", {})


def _classes(db, t) -> dict[str, QueryClassification]:
    db.expire_all()
    return {str(c.surface): c for c in db.exec(
        select(QueryClassification).where(QueryClassification.tenant_id == t.id)).all()}


def test_the_label_is_the_search_rate_over_the_window_with_a_minimum_count(db_session, unforced):
    from api.processing_service import process_run

    t = _tenant(db_session)
    old, run = _run(db_session, t), _run(db_session, t)
    # ChatGPT searched in 9 of its 10 answers over two runs; Claude in none of
    # 5; Perplexity in 2 of 4; Gemini has two answers, both searched.
    for _ in range(6):
        _answer(db_session, t, old, CHATGPT, searched=2, days_ago=10)
    for i in range(4):
        _answer(db_session, t, run, CHATGPT, searched=0 if i == 0 else 1)
    for _ in range(5):
        _answer(db_session, t, run, CLAUDE, searched=0)
    for i in range(4):
        _answer(db_session, t, run, PERPLEXITY, searched=i % 2)
    for _ in range(2):
        _answer(db_session, t, run, GEMINI, searched=3)
    # Outside the 28-day window: not counted.
    for _ in range(20):
        _answer(db_session, t, old, CLAUDE, searched=1, days_ago=40)
    # A browser capture reports no search count: it gets no label.
    _answer(db_session, t, run, SurfaceCode.chatgpt_web, mode=RunMode.B, searched=0)

    process_run(db_session, run)
    c = _classes(db_session, t)
    assert set(c) == {"openai_api", "claude_api", "perplexity_api", "gemini_api"}
    assert c["openai_api"].web_search_likelihood == "very_likely"
    assert c["openai_api"].signals["searched"] == 9 and c["openai_api"].signals["answers"] == 10
    assert c["openai_api"].signals["search_rate"] == 0.9
    assert c["claude_api"].web_search_likelihood == "unlikely"
    assert (c["claude_api"].signals["searched"], c["claude_api"].signals["answers"]) == (0, 5)
    assert c["perplexity_api"].web_search_likelihood == "likely"
    # Two answers are too few to say, however they went: the no-prescription bucket.
    assert c["gemini_api"].web_search_likelihood == "possible"
    assert c["gemini_api"].signals["answers"] == 2
    # No no-search twin exists anywhere here: none is needed, and no
    # divergence is stored or used.
    assert all("divergence" not in row.signals for row in c.values())
    assert all(row.classifier_version == "v4.0.0-search-rate" for row in c.values())


def test_forced_search_answers_are_left_out_of_the_rate(db_session, monkeypatch):
    import api.processing_service as ps
    from api.processing_service import process_run

    t = _tenant(db_session)
    run = _run(db_session, t)
    # Until the unforced run ships, ChatGPT's search variant is forced: it
    # "searched" every time and that says nothing. Only its unforced probes
    # count, and here they never searched.
    monkeypatch.setattr(ps, "FORCED_SEARCH_UNTIL",
                        {"openai_api": datetime.now(UTC) + timedelta(days=1)})
    for _ in range(5):
        _answer(db_session, t, run, CHATGPT, searched=1)
    for _ in range(3):
        _answer(db_session, t, run, CHATGPT, searched=0, variant=ResultVariant.natural)
    # Claude was never forced, so its search answers count as they are.
    for _ in range(3):
        _answer(db_session, t, run, CLAUDE, searched=1)
    process_run(db_session, run)
    c = _classes(db_session, t)
    assert c["openai_api"].web_search_likelihood == "unlikely"
    assert (c["openai_api"].signals["searched"], c["openai_api"].signals["answers"]) == (0, 3)
    assert c["claude_api"].web_search_likelihood == "very_likely"

    # With no unforced answer at all there is nothing to count: "possible".
    t2 = Tenant(name="B", slug="b")
    db_session.add(t2)
    db_session.commit()
    run2 = _run(db_session, t2)
    for _ in range(5):
        _answer(db_session, t2, run2, CHATGPT, searched=1)
    process_run(db_session, run2)
    only = _classes(db_session, t2)["openai_api"]
    assert only.web_search_likelihood == "possible" and only.signals["answers"] == 0


def test_the_page_and_memory_branches_are_decided_per_engine(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    for surface in (CHATGPT, CLAUDE, GEMINI, PERPLEXITY):
        for _ in range(3):
            _answer(db_session, t, run, surface)
    _label(db_session, t, CHATGPT, "very_likely")   # searches for it
    _label(db_session, t, CLAUDE, "unlikely")       # answers it from memory
    _label(db_session, t, GEMINI, "possible")       # can't say: no prescription
    # Perplexity has no label at all: no prescription either.

    gaps = _query_gaps(db_session, t.id)
    assert gaps[(Q, "web_search")]["missing"] == ["openai_api"]
    assert gaps[(Q, "web_search")]["families"] == ["chatgpt"]
    assert gaps[(Q, "training")]["missing"] == ["claude_api"]
    assert gaps[(Q, "training")]["families"] == ["claude"]

    plays = {p.branch: p for p in _query_plays(db_session, t.id, {})}
    web, memory = plays["web_search"], plays["training"]
    # Each card is about its own engines, in words and in what it is ranked on.
    assert web.action_text.startswith("ChatGPT searches the web for “best crm” and leaves you out")
    assert "Claude answer it from memory" in web.action_text
    assert web.impact["engines"] == ["ChatGPT"] and web.impact["answers"] == 3
    assert web.scope["families"] == ["chatgpt"]
    assert memory.action_text.startswith("Claude answers “best crm” from memory")
    assert memory.impact["engines"] == ["Claude"] and memory.impact["answers"] == 3
    assert memory.targets == [{"kind": "Question", "label": Q, "detail": "Claude"}]
    for text in (web.action_text, memory.action_text):
        assert "Gemini" not in text and "Perplexity" not in text


def test_one_engines_label_no_longer_stands_for_the_others(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    for surface in (CHATGPT, CLAUDE, GEMINI):
        _answer(db_session, t, run, surface)
    # Only ChatGPT is known to answer this from memory. Before, that one row
    # (the alphabetically first surface with a label) sent every engine to
    # the memory card.
    _label(db_session, t, CHATGPT, "unlikely")
    [p] = _query_plays(db_session, t.id, {})
    assert p.branch == "training" and p.impact["engines"] == ["ChatGPT"]


# --------------------------------------------- 2. sub-searches: one sample ----

def _shard(db, t, run, text, *, present=False, winners=(), surface="openai_api", parent=Q):
    db.add(FanoutShard(tenant_id=t.id, run_id=run.id, parent_query_text=parent,
                       shard_text=text, shard_norm=text, reach=1, brand_present=present,
                       winners=list(winners), probe_surface=surface,
                       source="reprobed" if present is not None else "unresolved"))
    db.commit()


def test_a_sub_search_card_says_what_was_measured(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    _answer(db_session, t, run, CHATGPT, named=True)
    _shard(db_session, t, run, "crm pricing 2026", winners=["Globex"])
    [p] = _subquery_plays(db_session, t.id)
    assert ("Asked on its own, ChatGPT's answer to it didn't name or cite you (1 sample); "
            "it named or cited Globex.") in p.action_text
    assert p.targets[0]["note"] == ("asked on its own, ChatGPT's answer didn't name or cite "
                                    "you (1 sample); it named or cited Globex")
    # Nothing was read of what the search returns, so nothing says so.
    text = " ".join([p.title, p.action_text, p.why, *p.steps,
                     *(str(x.get("note", "")) for x in p.targets)]).lower()
    assert "absent" not in text and "those results" not in text
    # One sample: graded as our reasoning, and credited as a pointer.
    assert p.evidence == "emerging" and grade("subsearch") == "emerging"
    assert (p.evidence, p.why) == evidence("subsearch")
    assert "One sample" in CLAIMS["subsearch"].text
    uni = Universe(db_session, t.id)
    expected = 100 * odds.RISK_SUBSEARCH_RIVAL_NAMED * uni.reach(uni.for_query(Q)).share * (
        odds.CONTROL_WEIGHT["own"] * odds.EVIDENCE_WEIGHT["emerging"]
        * odds.DIRECTNESS_SUBSEARCH_ONE_SAMPLE)
    assert p.impact["score"] == round(expected, 2)


def test_sub_searches_on_a_page_card_carry_what_was_measured(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    for _ in range(3):
        _answer(db_session, t, run, GEMINI)
    _label(db_session, t, GEMINI, "likely")
    _shard(db_session, t, run, "crm pricing 2026", surface="gemini_api")
    _shard(db_session, t, run, "crm for startups", present=None, surface="")
    [p] = _query_plays(db_session, t.id, {})
    notes = {x["label"]: x.get("note") for x in p.targets if x["kind"] == "Sub-question"}
    # A sub-search that was never re-asked carries no claim and is not listed.
    assert notes == {"crm pricing 2026": "asked on its own, Gemini's answer didn't name or "
                                         "cite you (1 sample)"}


def test_the_brief_refusal_is_worded_the_same_way(db_session):
    from api.content_service import ContentGenUnavailable, generate_shard_draft

    t = _tenant(db_session)
    run = _run(db_session, t)
    _shard(db_session, t, run, "crm for startups", present=None)
    shard = db_session.exec(select(FanoutShard)).one()
    with pytest.raises(ContentGenUnavailable) as err:
        generate_shard_draft(db_session, t, shard.id)
    assert "absent" not in str(err.value) and "didn't name or cite you" in str(err.value)


# ------------------------------------------------ 3. found, per engine ----

OWN = "https://acme.com/crm"
G2 = "https://g2.com/categories/crm"


def _look(db, t, families=None):
    r = retrieval_by_question(db, t.id, Universe(db, t.id), [Q])[Q]
    return r, r.judge(families)


def test_one_hit_is_not_found(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    _answer(db_session, t, run, CLAUDE, cites=[OWN])
    for _ in range(5):
        _answer(db_session, t, run, CLAUDE, cites=[G2])
    r, verdict = _look(db_session, t)
    assert r.engines["claude"].found_answers == 1 and r.engines["claude"].verdict == "unknown"
    assert verdict == ("unknown", "")
    # The card still says what was seen, with the count.
    assert "Claude (1 of 6 answers) retrieved or cited a page of yours" in r.facts()
    # A second answer makes it found on that engine.
    _answer(db_session, t, run, CLAUDE, cites=[OWN])
    r, verdict = _look(db_session, t)
    assert r.engines["claude"].verdict == "found" and verdict == ("found", "retrieved")
    assert FOUND_MIN_ANSWERS == 2
    # Two stray hits among dozens of answers are not "found" either.
    assert EngineRetrieval("claude", answers=40, found_answers=2).verdict == "unknown"
    assert EngineRetrieval("claude", answers=10, found_answers=2).verdict == "found"


def test_the_verdict_is_per_engine(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    # Claude shows what it retrieved and never retrieved the brand; Gemini
    # cites the brand's page repeatedly; ChatGPT shows only what it cites.
    for _ in range(3):
        _answer(db_session, t, run, CLAUDE, cites=[G2], consulted=["https://globex.com/crm"])
        _answer(db_session, t, run, GEMINI, cites=[OWN], named=True)
        _answer(db_session, t, run, CHATGPT, cites=[G2])
    r, _all = _look(db_session, t)
    assert {f: e.verdict for f, e in r.engines.items()} == {
        "claude": "not_found", "gemini": "found", "chatgpt": "unknown"}
    assert r.judge(["claude"]) == ("not_found", "retrieved")
    assert r.judge(["gemini"]) == ("found", "retrieved")
    assert r.judge(["chatgpt"]) == ("unknown", "")
    # Found on Gemini does not make it found on ChatGPT (it used to: one
    # answer on any engine was "found" everywhere).
    facts = r.facts(["chatgpt", "claude"])
    assert "not seen among the pages Claude retrieved or cited (3 answers)" in facts
    assert "ChatGPT cited no page of yours (3 answers) and doesn't show what else" in facts
    assert facts.startswith("In the last 28 days: ")


def _card(db, t, organic):
    """A page card for a question ChatGPT searches, where the only evidence
    of being found is Google's top 10."""
    run = _run(db, t)
    for _ in range(3):
        _answer(db, t, run, CHATGPT, cites=[G2])
    _label(db, t, CHATGPT, "very_likely", organic=organic)
    [p] = _query_plays(db, t.id, {})
    return p


def test_googles_top_ten_alone_keeps_the_weaker_grade_and_says_so(db_session):
    t = _tenant(db_session)
    p = _card(db_session, t, [G2, OWN, "https://globex.com/crm"])
    # A page in Google's top 10 used to make this the "strong" rework job on
    # every engine. ChatGPT's own answers show nothing, so it is a proxy.
    assert p.title.startswith("Rework acme.com/crm so engines cite it")
    assert (p.evidence, p.why) == evidence("relevance_proxy") and p.evidence == "moderate"
    assert grade("relevance") == "strong"
    assert "A page of yours is #2 in Google's top 10 for this question as typed." in p.action_text
    assert "ChatGPT cited no page of yours (3 answers)" in p.action_text
    assert "That Google ranking is the only evidence here" in p.action_text
    assert p.steps[0].startswith("Check the other indexes before you start")
    assert "proxy" in p.why


def test_not_in_googles_top_ten_alone_is_a_first_guess(db_session):
    t = _tenant(db_session)
    p = _card(db_session, t, [G2, "https://globex.com/crm"])
    assert p.title == "Get a page of yours found for “best crm”"
    assert (p.evidence, p.why) == evidence("retrieval_proxy") and p.evidence == "moderate"
    assert "No page of yours is in Google's top 10 for this question as typed." in p.action_text
    assert "Treat the diagnosis as a first guess." in p.action_text
    # Credited less than the same job diagnosed from what an engine retrieved.
    uni = Universe(db_session, t.id)
    gap = uni.reach(uni.for_query(Q, ["chatgpt"])).gap
    full = 100 * gap * odds.CONTROL_WEIGHT["own"] * odds.EVIDENCE_WEIGHT["moderate"] * (
        odds.DIRECTNESS_CONTEST_DEFAULT * odds.DIRECTNESS_NOT_FOUND)
    assert p.impact["score"] == round(full * odds.DIRECTNESS_PROXY_ONLY, 2)


def test_found_on_the_engine_itself_is_the_strong_job(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    # ChatGPT cited the brand's page in two of its five answers and still
    # leaves the brand out of the latest ones.
    for i in range(5):
        _answer(db_session, t, run, CHATGPT, cites=[OWN if i < 2 else G2])
    _label(db_session, t, CHATGPT, "very_likely")
    [p] = _query_plays(db_session, t.id, {})
    assert p.title.startswith("Rework acme.com/crm so engines cite it")
    assert (p.evidence, p.why) == evidence("relevance") and p.evidence == "strong"
    assert "ChatGPT (2 of 5 answers) retrieved or cited a page of yours" in p.action_text
    assert "only evidence here" not in p.action_text
    assert {"kind": "Found by", "label": "ChatGPT", "detail": "2 of 5 answers"} in p.targets


# ------------------------------------- 4. nothing asserted outside the registry ----

def test_card_text_states_measured_data_not_outside_claims(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    # 1 of ChatGPT's 24 citations points at the brand's site; 4 of them are
    # primary sources.
    r = _answer(db_session, t, run, CHATGPT, cites=[OWN])
    for d in ("pubmed.ncbi.nlm.nih.gov", "nih.gov", "cdc.gov", "nature.com"):
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=f"https://{d}/x", domain=d,
                                source_category="other"))
    for i in range(19):
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=f"https://pub{i}.com/x",
                                domain=f"pub{i}.com", source_category="other"))
    db_session.commit()
    [docs] = _owned_docs_play(db_session, t.id, {})
    [research] = _research_play(db_session, t.id)
    assert docs.action_text == ("1 of ChatGPT's 24 citations on your questions in the latest "
                                "run point at your own site.")
    assert research.action_text.endswith("(4 of 24 citations in the latest run).")
    # The reasoning is in the registry, graded by rule, and says it is reasoning.
    assert (docs.evidence, docs.why) == evidence("owned_docs") and docs.evidence == "emerging"
    assert (research.evidence, research.why) == evidence("primary_sources")
    assert "our reasoning" in docs.why and "our reasoning" in research.why
    for p in (docs, research):
        text = " ".join([p.title, p.action_text, *p.steps]).lower()
        for phrase in ("cites most", "tend to cite", "by most accounts", "studies show"):
            assert phrase not in text
    assert "by most accounts" not in _RECRAWL and "ChatGPT search" not in _RECRAWL


# ----------------------------------------- 5. site searches, and one card ----

def _site_searches(db, t, run, subs) -> None:
    _answer(db, t, run, CHATGPT, subs=subs)


def test_site_search_compares_one_rival_at_a_time(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    # Two rivals, four searches each, one inside the brand's site: pooled,
    # rivals have 8 to the brand's 1 (the old rule fired), but no one rival
    # reaches the minimum.
    _site_searches(db_session, t, run, ["site:globex.com pricing"] * 4
                   + ["site:initech.com plans"] * 4 + ["site:acme.com pricing"])
    assert _site_search_play(db_session, t.id) == []
    # Globex reaches 7, the brand 4: more, but not materially (under twice).
    _site_searches(db_session, t, run, ["site:globex.com refund policy"] * 3
                   + ["site:acme.com plans"] * 3)
    assert _site_search_play(db_session, t.id) == []
    # Globex at 9 to the brand's 4: the card names Globex and both numbers.
    _site_searches(db_session, t, run, ["site:globex.com pricing"] * 2)
    [p] = _site_search_play(db_session, t.id)
    assert p.gap_ref == "site_search:rivals"
    assert p.title == "Answer on your site what engines look up on Globex's site"
    assert "searched inside Globex's sites 9 times and inside yours 4 times" in p.action_text
    assert "“pricing”" in p.action_text and "Initech" not in p.action_text
    assert {"kind": "Site searched", "label": "Your site", "detail": "4×"} in p.targets


def test_the_site_wide_cards_fold_into_one(db_session):
    t = _tenant(db_session)
    run = _run(db_session, t)
    r = _answer(db_session, t, run, CHATGPT, subs=["site:globex.com pricing"] * 6)
    for d in ("pubmed.ncbi.nlm.nih.gov", "nih.gov", "cdc.gov", "nature.com"):
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=f"https://{d}/x", domain=d,
                                source_category="other"))
    for i in range(18):
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=f"https://pub{i}.com/x",
                                domain=f"pub{i}.com", source_category="other"))
    db_session.commit()
    generate_recommendations(db_session, t)
    rows = {x.gap_ref: x for x in db_session.exec(select(Recommendation)).all()}
    card = rows["site_search:rivals"]
    docs, research = rows["owned:chatgpt_docs"], rows["sources:research"]
    # Three signals, one job on the same pages: one card, the others folded.
    assert not card.merged_into
    assert docs.merged_into == research.merged_into == "site_search:rivals"
    listed = [x.gap_ref for x in ranked_open(db_session, t.id)]
    assert "site_search:rivals" in listed
    assert "owned:chatgpt_docs" not in listed and "sources:research" not in listed
    # The card carries each signal's measured sentence and each distinct step once.
    assert "searched inside Globex's sites 6 times" in card.action_text
    assert "0 of ChatGPT's 22 citations" in card.action_text
    assert "4 of 22 citations in the latest run" in card.action_text
    assert len(card.steps) == len(set(card.steps)) == 5
    assert sum("prices, plans and policies in page text" in s for s in card.steps) == 1
    assert any("link the study or official source" in s for s in card.steps)
    # A folded play keeps its own text for when it stands alone again.
    assert docs.action_text.startswith("0 of ChatGPT's 22 citations")


# ------------------------------------------------------------ 6. drafts ----

def _governed(db, t, monkeypatch) -> list[str]:
    from api.config import get_settings

    t.ai_processing_approved = True
    t.approved_utility_models = [get_settings().utility_model_draft]
    db.add(t)
    db.commit()
    monkeypatch.setattr(get_settings(), "anthropic_api_key", "sk-test")
    prompts: list[str] = []

    def _complete(prompt, **_kw):
        prompts.append(prompt)
        return '{"title": "Edit", "body": "## What to change"}'

    monkeypatch.setattr("engine.llm.router.complete", _complete)
    return prompts


def _wrong_price(db, t) -> BrandFact:
    fact = BrandFact(tenant_id=t.id, category="pricing", label="Starter plan is $12 a month",
                     subject="Starter plan", kind="numeric", expected="$12")
    db.add(fact)
    db.commit()
    run = _run(db, t)
    for surface, stated in ((CHATGPT, "$19"), (GEMINI, "$19"), (CLAUDE, "$15")):
        r = _answer(db, t, run, surface, cites=["https://smallbiz.example/acme-review"])
        db.add(AccuracyFinding(result_id=r.id, tenant_id=t.id, fact_id=fact.id,
                               subject="Starter plan", expected="$12", stated=stated,
                               snippet=f"Acme's Starter plan costs {stated} a month."))
    db.commit()
    return fact


def _snapshot(db, t, url, *, conflicts, days_ago, headings=("Plans and pricing", "Starter")):
    seen = utcnow() - timedelta(days=days_ago)
    db.add(PageSnapshot(
        tenant_id=t.id, url=url, owner="brand", first_seen_at=seen, last_seen_at=seen,
        features={"headings": list(headings), "has_price": True, "updated_on": "2026-08-01",
                  "word_count": 640, "fact_conflicts": conflicts}))
    db.commit()


def test_an_accuracy_draft_edits_the_page_that_states_it(db_session, monkeypatch):
    from api.content_service import generate_accuracy_draft
    from engine.content.draft import DRAFT_VERSION

    t = _tenant(db_session)
    fact = _wrong_price(db_session, t)
    _snapshot(db_session, t, "https://acme.com/help/plans", days_ago=2, conflicts=[
        {"fact_id": fact.id, "subject": "Starter plan", "expected": "$12", "stated": "$19",
         "snippet": "The Starter plan is $19 a month, billed yearly."}])
    prompts = _governed(db_session, t, monkeypatch)
    draft = generate_accuracy_draft(db_session, t, fact.id)
    [prompt] = prompts
    # The fact sheet, each wrong value with its engines, and the cited sources.
    assert "Fact-sheet entry: Starter plan is $12 a month" in prompt
    assert "The correct, authoritative answer: $12" in prompt
    assert "- $19: ChatGPT, Gemini" in prompt and "- $15: Claude" in prompt
    assert "smallbiz.example" in prompt
    # The stored page: what we hold, and that it is not the full text.
    assert "Page: https://acme.com/help/plans (as crawled on " in prompt
    assert "  - Plans and pricing" in prompt and "  - Starter" in prompt
    assert "  - The Starter plan is $19 a month, billed yearly." in prompt
    assert "shows an updated date of 2026-08-01" in prompt and "about 640 words" in prompt
    assert "not the page's full text" in prompt
    # The same job as the card: correct the page and the cited sources.
    assert "Do NOT write a new page. Write an edit to the page above" in prompt
    assert "'What to change'" in prompt and "'Replacement text'" in prompt
    assert "'Correction request'" in prompt
    assert "publishable page" not in prompt
    assert draft.model.endswith(DRAFT_VERSION) and DRAFT_VERSION == "content-draft-v2"
    assert (draft.title, draft.body) == ("Edit", "## What to change")  # the JSON contract


def test_without_a_page_on_record_the_draft_is_still_not_a_new_page(db_session, monkeypatch):
    from api.content_service import generate_accuracy_draft

    t = _tenant(db_session)
    fact = _wrong_price(db_session, t)
    # The page stated it once; its newest version no longer does (it was fixed).
    url = "https://acme.com/help/plans"
    _snapshot(db_session, t, url, days_ago=20, conflicts=[
        {"fact_id": fact.id, "stated": "$19", "snippet": "The Starter plan is $19 a month."}])
    _snapshot(db_session, t, url, days_ago=1, conflicts=[])
    prompts = _governed(db_session, t, monkeypatch)
    generate_accuracy_draft(db_session, t, fact.id)
    [prompt] = prompts
    assert "No page of the brand's is on record as stating the incorrect value" in prompt
    assert "Do NOT write a new standalone page" in prompt and "'Statement to add'" in prompt
    assert "acme.com/help/plans" not in prompt


def test_the_crawl_row_is_used_when_no_version_is_stored(db_session, monkeypatch):
    from api.content_service import generate_accuracy_draft

    t = _tenant(db_session)
    fact = _wrong_price(db_session, t)
    db_session.add(PagePresence(
        tenant_id=t.id, url="https://acme.com/pricing", domain="acme.com",
        features={"owned": True, "headings": ["Pricing"], "fact_conflicts": [
            {"fact_id": fact.id, "stated": "$19", "snippet": "Starter: $19/month."}]}))
    db_session.commit()
    prompts = _governed(db_session, t, monkeypatch)
    generate_accuracy_draft(db_session, t, fact.id)
    assert "Page: https://acme.com/pricing" in prompts[0]
    assert "  - Starter: $19/month." in prompts[0]


def test_a_sub_search_brief_carries_the_stored_context(db_session, monkeypatch):
    from api.content_service import generate_shard_draft

    t = _tenant(db_session)
    run = _run(db_session, t)
    # The brand's page already cited for the parent question.
    _answer(db_session, t, run, CHATGPT, cites=["https://acme.com/crm"], named=True)
    _snapshot(db_session, t, "https://acme.com/crm", days_ago=3, conflicts=[],
              headings=("Acme CRM", "Integrations"))
    cited = "https://g2.com/categories/crm-pricing"
    db_session.add(PagePresence(tenant_id=t.id, url=cited, domain="g2.com",
                                features={"headings": ["CRM pricing compared", "Free tiers"]}))
    probe = Result(run_id=run.id, tenant_id=t.id, query_text="crm pricing 2026",
                   persona_name="(fan-out)", surface=CHATGPT, variant=ResultVariant.search,
                   status=ResultStatus.ok)
    db_session.add(probe)
    db_session.commit()
    monkeypatch.setattr("api.content_service.read_raw_envelope", lambda uri, session=None: {
        "parsed_text": "Globex starts at $9 a user.",
        "citations": [{"url": cited, "domain": "g2.com"}]})
    probe.raw_uri = "probe.json"
    db_session.add(probe)
    db_session.add(FanoutShard(
        tenant_id=t.id, run_id=run.id, parent_query_text=Q, shard_text="crm pricing 2026",
        shard_norm="crm pricing 2026", reach=1, brand_present=False, winners=["Globex"],
        source="reprobed", probe_surface="openai_api", probe_result_id=probe.id))
    db_session.commit()
    shard = db_session.exec(select(FanoutShard)).one()
    prompts = _governed(db_session, t, monkeypatch)
    generate_shard_draft(db_session, t, shard.id)
    [prompt] = prompts
    assert "Sub-query the AI engine searched while answering it: crm pricing 2026" in prompt
    assert "did NOT name or cite the brand on ChatGPT (1 sample" in prompt
    assert f"- {cited}: CRM pricing compared | Free tiers" in prompt
    assert "Page: https://acme.com/crm" in prompt and "  - Integrations" in prompt
    assert "Do NOT write a new page. Write a new section for the page above" in prompt


def test_the_draft_prompts_are_pure_and_keep_the_contract():
    from engine.content.draft import (
        DRAFT_SYSTEM,
        AccuracyGapContext,
        ShardGapContext,
        build_accuracy_draft_prompt,
        build_shard_draft_prompt,
        parse_draft,
    )

    # No page, no per-engine split: still a statement to add, never a new page.
    plain = build_accuracy_draft_prompt(AccuracyGapContext(
        brand_name="Acme", subject="Starter plan", wrong_claim="$19", correct_value="$12",
        engines=["ChatGPT"]))
    assert "Engines repeating the error: ChatGPT" in plain and "'Statement to add'" in plain
    shard = build_shard_draft_prompt(ShardGapContext(
        brand_name="Acme", parent_query=Q, shard_text="crm pricing 2026"))
    assert "check whether an existing page of its own already covers this" in shard
    assert '{"title": "...", "body": "..."}' in DRAFT_SYSTEM
    assert parse_draft('{"title": "T", "body": "B"}') == ("T", "B")


# ------------------------------------------------- 7. the odds are named ----

def test_no_play_i_rank_carries_an_inline_odds_literal():
    """Every directness, severity, risk and floor passed to _rank comes from
    a named constant in api/impact.py (the crawler plays in _agent_plays are
    another stream's)."""
    tree = ast.parse((ROOT / "api/recommendations_service.py").read_text(encoding="utf-8"))
    inline = []
    for fn in [n for n in tree.body if isinstance(n, ast.FunctionDef)]:
        if fn.name in ("_agent_plays", "_rank"):
            continue
        for call in [n for n in ast.walk(fn) if isinstance(n, ast.Call)]:
            if getattr(call.func, "id", "") != "_rank":
                continue
            for kw in call.keywords:
                if kw.arg in ("directness", "severity", "risk", "floor") \
                        and isinstance(kw.value, ast.Constant):
                    inline.append((fn.name, kw.arg, kw.value.value))
    assert inline == []
    # The values themselves: one place, and the ones the cards above rely on.
    assert odds.DIRECTNESS_NOT_FOUND == 0.8 and odds.DIRECTNESS_PROXY_ONLY == 0.85
    assert odds.DIRECTNESS_SUBSEARCH_ONE_SAMPLE < 0.7  # was 0.7 when graded moderate
    assert odds.SEVERITY_WRONG_FACT == 1.5
    assert odds.AIO_UNMEASURED_ODDS == pytest.approx(0.36)
