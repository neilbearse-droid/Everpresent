"""Citation-gap target list + per-gap content briefs (panel #4 + #1), over
hand-built data so the third-party-source filter and brief assembly are
exercised deterministically."""

from api.dashboards_service import action_plan
from api.models import (
    BrandProfile,
    Citation,
    Mention,
    Query,
    Result,
    ResultStatus,
    ResultVariant,
    Run,
    RunStatus,
    SurfaceCode,
    Tenant,
)
from engine.audit.presence import FEATURES_VERSION


def _result(db, run_id, tid, qtext, surface, variant, rhash=""):
    r = Result(run_id=run_id, tenant_id=tid, query_text=qtext, persona_name="p",
               surface=SurfaceCode(surface), variant=ResultVariant(variant),
               status=ResultStatus.ok, response_hash=rhash)
    db.add(r)
    db.commit()
    db.refresh(r)
    return r


def test_targets_and_brief_for_a_content_gap(db_session):
    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="best crm", corpus_tag="crm"))
    db_session.add(Query(tenant_id=tid, text="crm for startups", corpus_tag="crm"))
    db_session.commit()
    run = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    db_session.add(run)
    db_session.commit()
    run_id = run.id

    # Search answer: rival present, brand absent, cites a third-party source + rival site.
    s = _result(db_session, run_id, tid, "best crm", "openai_api", "search")
    db_session.add(Mention(result_id=s.id, tenant_id=tid, entity_type="competitor",
                           entity_name="Globex", position=0, rank=1))
    db_session.add(Citation(result_id=s.id, tenant_id=tid, url="https://g2.com/crm",
                            domain="g2.com", source_category="other"))
    db_session.add(Citation(result_id=s.id, tenant_id=tid, url="https://globex.com",
                            domain="globex.com", source_category="competitor"))
    db_session.add(Citation(result_id=s.id, tenant_id=tid, url="https://acme.com/x",
                            domain="acme.com", source_category="brand"))
    # Training-only twin knows the brand -> content gap (not knowledge gap).
    ns = _result(db_session, run_id, tid, "best crm", "openai_api", "nosearch")
    db_session.add(Mention(result_id=ns.id, tenant_id=tid, entity_type="brand",
                           entity_name="Acme", position=0, rank=1))
    db_session.commit()

    plan = action_plan(db_session, tid)

    # #4 target list: only the pitchable third-party source; rival + owned excluded.
    target_domains = [t["domain"] for t in plan["targets"]]
    assert target_domains == ["g2.com"]
    g2 = plan["targets"][0]
    assert g2["competitor_assoc"] == 1 and g2["already_citing_you"] is False

    # #1 content brief for the gap query.
    assert len(plan["briefs"]) == 1
    brief = plan["briefs"][0]
    assert brief["query"] == "best crm"
    assert brief["diagnosis"]["type"] == "content_gap"
    assert brief["competitors_winning"] == ["Globex"]
    assert brief["target_sources"] == [{"domain": "g2.com", "rivals": ["Globex"]}]
    assert "crm for startups" in brief["subtopics"]  # sibling query in same corpus
    assert any("best crm" in line for line in brief["outline"])
    assert plan["summary"]["content_gap"] == 1


def test_contestability_ranks_briefs_and_power_pages_group_by_url(db_session):
    from api.dashboards_service import citations_intel
    from api.models import QueryClassification

    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="q hot", corpus_tag="crm"))
    db_session.add(Query(tenant_id=tid, text="q frozen", corpus_tag="crm"))
    db_session.commit()
    # Contestability is read across runs against the noise between repeat
    # samples in one run, and needs four runs (it used to compare any two
    # consecutive rows): four runs, two samples a run.
    runs = [Run(tenant_id=tid, trigger="manual", status=RunStatus.complete) for _ in range(4)]
    for run in runs:
        db_session.add(run)
    db_session.commit()
    run2 = runs[-1]

    def rival(r, name="Globex"):
        db_session.add(Mention(result_id=r.id, tenant_id=tid, entity_type="competitor",
                               entity_name=name, position=0, rank=1))
        db_session.commit()

    # "q hot": the brand named is different on every run (the two samples in
    # a run agree) and the query is search-driven.
    for run, name in zip(runs, ("Globex", "Initech", "Hooli", "Umbrella"), strict=True):
        for sample in ("a", "b"):
            r2 = _result(db_session, run.id, tid, "q hot", "openai_api", "search",
                         rhash=f"hot{run.id}{sample}")
            rival(r2, name)
    # Twin with no brand mention -> knowledge gap (brief-worthy).
    _result(db_session, run2.id, tid, "q hot", "openai_api", "nosearch")
    db_session.add(QueryClassification(tenant_id=tid, query_text="q hot",
                                       surface=SurfaceCode.openai_api,
                                       web_search_likelihood="very_likely"))

    # "q frozen": wording changes but the same brand comes back -> locked in.
    for run in runs:
        for sample in ("a", "b"):
            r4 = _result(db_session, run.id, tid, "q frozen", "openai_api", "search",
                         rhash=f"frozen{run.id}{sample}")
            rival(r4)
    _result(db_session, run2.id, tid, "q frozen", "openai_api", "nosearch")

    # Citations: one URL feeds answers on BOTH queries; another feeds one.
    db_session.add(Citation(result_id=r2.id, tenant_id=tid,
                            url="https://g2.com/best-crm", domain="g2.com",
                            source_category="other"))
    db_session.add(Citation(result_id=r4.id, tenant_id=tid,
                            url="https://g2.com/best-crm", domain="g2.com",
                            source_category="other"))
    db_session.add(Citation(result_id=r2.id, tenant_id=tid,
                            url="https://blog.example.com/one-off", domain="blog.example.com",
                            source_category="other"))
    db_session.commit()

    plan = action_plan(db_session, tid)
    # Still-changing first: change between runs 1.0 x dependence 1.0 = 100;
    # frozen scores 0.
    assert [b["query"] for b in plan["briefs"]] == ["q hot", "q frozen"]
    hot, frozen = plan["briefs"]
    assert hot["contestability"]["score"] == 100
    assert hot["contestability"]["label"] == "winnable now"
    assert frozen["contestability"]["score"] == 0
    assert frozen["contestability"]["label"] == "locked in"
    # The screen shows the plain wording, keyed the same way in strike_zone.
    assert hot["contestability"]["display"] == "still changing"
    assert plan["strike_zone"]["still changing"] == 1
    assert plan["strike_zone"]["settled"] == 1

    pages = citations_intel(db_session, tid)["power_pages"]
    # Breadth wins: the page feeding two queries ranks above the one-off.
    assert pages[0]["url"] == "https://g2.com/best-crm"
    assert pages[0]["queries"] == 2 and pages[0]["citations"] == 2
    assert pages[1]["queries"] == 1


def test_lost_citation_radar_diffs_brand_pages_across_runs(db_session):
    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="q1", corpus_tag="c"))
    db_session.add(Query(tenant_id=tid, text="q2", corpus_tag="c"))
    db_session.commit()
    run1 = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    run2 = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    db_session.add(run1)
    db_session.add(run2)
    db_session.commit()

    def cite(run_id, qtext, url):
        r = _result(db_session, run_id, tid, qtext, "openai_api", "search")
        db_session.add(Citation(result_id=r.id, tenant_id=tid, url=url,
                                domain="acme.com", source_category="brand"))
        db_session.commit()

    # Run 1: /guide cited on q1+q2, /pricing on q1. Run 2: only /guide on q1.
    cite(run1.id, "q1", "https://acme.com/guide")
    cite(run1.id, "q2", "https://acme.com/guide")
    cite(run1.id, "q1", "https://acme.com/pricing")
    cite(run2.id, "q1", "https://acme.com/guide")
    # Run 2 measured q2 too, but nothing cited Acme there.
    _result(db_session, run2.id, tid, "q2", "openai_api", "search")

    protect = action_plan(db_session, tid)["protect"]
    assert protect["ready"] is True
    assert protect["held"] == 1 and protect["gained"] == 0
    lost = {entry["url"]: entry for entry in protect["lost"]}
    assert lost["https://acme.com/guide"]["queries"] == ["q2"]
    assert lost["https://acme.com/guide"]["still_cited_on"] == 1
    assert lost["https://acme.com/pricing"]["queries"] == ["q1"]
    assert lost["https://acme.com/pricing"]["still_cited_on"] == 0


def test_citability_diff_specs_winners_and_flags_your_gaps(db_session):
    from api.models import PagePresence

    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="best crm", corpus_tag="crm"))
    db_session.commit()
    run = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    db_session.add(run)
    db_session.commit()

    # Gap query: rival named, brand absent; twin knows brand -> content gap.
    s = _result(db_session, run.id, tid, "best crm", "openai_api", "search")
    db_session.add(Mention(result_id=s.id, tenant_id=tid, entity_type="competitor",
                           entity_name="Globex", position=0, rank=1))
    ns = _result(db_session, run.id, tid, "best crm", "openai_api", "nosearch")
    db_session.add(Mention(result_id=ns.id, tenant_id=tid, entity_type="brand",
                           entity_name="Acme", position=0, rank=1))
    # Cited on the query: three third-party winners (fewer is not a pattern)
    # and the brand's own page.
    for url, dom, cat in [("https://g2.com/best", "g2.com", "other"),
                          ("https://blog.example.com/top", "blog.example.com", "other"),
                          ("https://news.example.org/crm", "news.example.org", "other"),
                          ("https://acme.com/crm", "acme.com", "brand")]:
        db_session.add(Citation(result_id=s.id, tenant_id=tid, url=url, domain=dom,
                                source_category=cat))
    db_session.commit()

    # Crawled fingerprints: winners carry the Tier-1 levers (capsule, stats,
    # quotations, cited sources) + tables; yours is under the 250-word floor
    # and has none of them.
    winner_features = {"features_version": FEATURES_VERSION,
                       "has_answer_capsule": True, "statistic_count": 12,
                       "quotation_count": 3, "citation_count": 6, "front_loaded": True,
                       "promotional_tone_score": 0.0, "json_ld": True, "faq_schema": True,
                       "has_tables": True, "recent_year_mentions": 8, "word_count": 2000}
    for url in ("https://g2.com/best", "https://blog.example.com/top",
                "https://news.example.org/crm"):
        db_session.add(PagePresence(tenant_id=tid, url=url, domain="x", status="ok",
                                    brand_found=False, features=dict(winner_features)))
    db_session.add(PagePresence(tenant_id=tid, url="https://acme.com/crm", domain="acme.com",
                                status="ok", brand_found=True,
                                features={"features_version": FEATURES_VERSION,
                                          "has_answer_capsule": False, "statistic_count": 1,
                                          "quotation_count": 0, "citation_count": 0,
                                          "front_loaded": False, "promotional_tone_score": 0.0,
                                          "json_ld": True, "faq_schema": False,
                                          "has_tables": False, "recent_year_mentions": 1,
                                          "word_count": 180}))
    db_session.commit()

    brief = action_plan(db_session, tid)["briefs"][0]
    cit = brief["citability"]
    assert cit["ready"] is True
    assert len(cit["winners"]) == 3 and cit["pattern_ready"] is True
    # Spec captures both Tier-1 medians and hygiene.
    assert cit["spec"]["has_answer_capsule"] is True and cit["spec"]["statistic_count"] == 12
    assert cit["spec"]["word_count"] == 2000
    assert cit["your_page"]["url"] == "https://acme.com/crm"
    gaps = " | ".join(cit["gaps"])
    seen = " | ".join(cit["observations"])
    # Steps are the differences a controlled test supports (api/evidence.py);
    # the rest moved to `observations`, which are shown but never prescribed.
    assert "statistics/data points" in gaps and "outside sources" in gaps
    assert "answer capsule" in seen and "answer capsule" not in gaps
    assert "quotations" in seen
    assert "comparison tables" in seen
    # Length is not a lever (word count r = 0.04 with citations, Ahrefs 2026):
    # only a page under the 250-word floor gets a coverage note, never a
    # "match the winners' length" one.
    assert "under 250 words" in seen and "too thin" not in seen
    # Evidence order within the observations: formatting before hygiene.
    def at(word: str) -> int:
        return cit["observations"].index(next(g for g in cit["observations"] if word in g))
    assert at("answer capsule") < at("comparison tables")


def test_citability_puts_explicit_facts_first():
    from api.dashboards_service import _citability_diff
    from api.models import PagePresence

    win = {"has_price": True, "has_updated_date": True, "has_rating": True,
           "latest_year": 2026, "has_answer_capsule": True, "statistic_count": 2,
           "word_count": 800}
    # Three winners: "winning pages do X" is not said on fewer.
    winners = [PagePresence(tenant_id=1, url=f"https://w{i}.example", features=dict(win))
               for i in range(3)]
    mine = PagePresence(tenant_id=1, url="https://acme.com/p", features={
        "has_price": False, "has_updated_date": False, "has_rating": False,
        "latest_year": 2024, "has_answer_capsule": False, "word_count": 800})
    diff = _citability_diff(winners, mine)
    gaps = diff["gaps"]
    assert "prices" in gaps[0] and "updated" in gaps[1]
    assert any("2026 facts; your newest is 2024" in g for g in gaps)
    assert any("rating" in g for g in gaps)
    # The answer capsule has no controlled evidence: an observation, not a step.
    assert not any("answer capsule" in g for g in gaps)
    assert any("answer capsule" in o for o in diff["observations"])


def test_citability_handles_no_owned_page_and_uncrawled_winners(db_session):
    from api.models import PagePresence

    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="q a", corpus_tag="c"))
    db_session.add(Query(tenant_id=tid, text="q b", corpus_tag="c"))
    db_session.commit()
    run = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    db_session.add(run)
    db_session.commit()

    for q in ("q a", "q b"):
        s = _result(db_session, run.id, tid, q, "openai_api", "search")
        db_session.add(Mention(result_id=s.id, tenant_id=tid, entity_type="competitor",
                               entity_name="Globex", position=0, rank=1))
        _result(db_session, run.id, tid, q, "openai_api", "nosearch")
        db_session.add(Citation(result_id=s.id, tenant_id=tid,
                                url=f"https://site.example/{q.replace(' ', '')}",
                                domain="site.example", source_category="other"))
    db_session.commit()
    # Only q a's winner has been crawled; no brand page anywhere.
    db_session.add(PagePresence(tenant_id=tid, url="https://site.example/qa", domain="x",
                                status="ok", brand_found=False,
                                features={"json_ld": False, "faq_schema": False,
                                          "has_tables": False, "recent_year_mentions": 0,
                                          "word_count": 900}))
    db_session.commit()

    briefs = {b["query"]: b for b in action_plan(db_session, tid)["briefs"]}
    assert briefs["q a"]["citability"]["ready"] is True
    assert briefs["q a"]["citability"]["your_page"] is None
    # One crawled winner is not a pattern, so the gap names no "winning spec".
    assert briefs["q a"]["citability"]["pattern_ready"] is False
    assert any("None of your pages is cited" in g for g in briefs["q a"]["citability"]["gaps"])
    assert "Only 1 cited page" in briefs["q a"]["citability"]["note"]
    assert briefs["q b"]["citability"]["ready"] is False  # winners not crawled yet


def test_lost_citation_radar_catches_a_run_that_lost_everything(db_session):
    """The latest run measured the queries but cited Acme nowhere: every
    previously cited page is lost (the old code skipped such a run)."""
    tenant = Tenant(name="Acme", slug="acme")
    db_session.add(tenant)
    db_session.commit()
    tid = tenant.id
    db_session.add(BrandProfile(tenant_id=tid, brand_name="Acme", domains=["acme.com"]))
    db_session.add(Query(tenant_id=tid, text="q1", corpus_tag="c"))
    run1 = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    run2 = Run(tenant_id=tid, trigger="manual", status=RunStatus.complete)
    db_session.add_all([run1, run2])
    db_session.commit()
    r = _result(db_session, run1.id, tid, "q1", "openai_api", "search")
    db_session.add(Citation(result_id=r.id, tenant_id=tid, url="https://acme.com/guide",
                            domain="acme.com", source_category="brand"))
    db_session.commit()
    _result(db_session, run2.id, tid, "q1", "openai_api", "search")

    protect = action_plan(db_session, tid)["protect"]
    assert [e["url"] for e in protect["lost"]] == ["https://acme.com/guide"]


def test_listicle_queries_carry_a_spam_policy_warning():
    from api.dashboards_service import _spam_risk

    risk = _spam_risk("What's the best website builder for a small business?")
    assert risk is not None and risk["level"] == "high"
    assert "May 15, 2026" in risk["note"] and "September 2026 spam" not in risk["note"]
    assert _spam_risk("Wix alternatives") is not None
    assert _spam_risk("top 10 website builders 2026") is not None
    # A comparison question is not a self-ranked list: the brief itself asks
    # for an honest comparison table, so it carries no spam warning.
    assert _spam_risk("GoDaddy vs. Namecheap — which is better for domains?") is None
    assert _spam_risk("compare Wix and Squarespace pricing") is None
    assert _spam_risk("How do I connect a domain to my site?") is None
