"""Consultant sweep, crawler stream: what the bot logs, the access audit and
the Brave check can and cannot show.

1. "Fetched for answers, not cited" counts verified answer fetches only.
2. Crawler cards use verified requests, and absence is not called a block.
3. The bot table matches whole tokens and marks undocumented ones.
4. A refused user-agent probe is inconclusive; robots.txt covers cited paths.
5. "Stale" prefers the page's own date; the Brave check says what it saw.
6. The evidence guard scans the audit and bot-table code.
"""

from datetime import date, timedelta

import httpx

from api.agent_analytics import (
    MIN_ANSWER_READS,
    agent_analytics,
    cited_own_paths,
    ingest_lines,
)
from api.evidence import CLAIMS, evidence, grade
from api.models import Citation, PagePresence, utcnow
from api.own_pages_service import is_stale, own_pages
from api.recommendations_service import _KEY_BOTS, _UNVERIFIED_CRAWLER_SCORE, _agent_plays
from engine.agents.bots import ANSWER_FETCH_BOTS, BOT_BY_NAME, BOTS, classify_user_agent
from engine.agents.verify import parse_ranges
from engine.audit import access
from engine.audit.access import audit_domain, evaluate_robots, summarize, ua_verdicts
from tests.test_agent_analytics import UA_SEARCH, UA_USER, combined
from tests.test_future_proof import _result, _tenant

REAL = "20.1.2.3"     # inside the stubbed published ranges
FAKE = "9.9.9.9"      # outside them: only claims the user agent
UA_GOOGLE = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
UA_BING = "Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)"
UA_PPLX_USER = "Mozilla/5.0 (compatible; Perplexity-User/1.0; +https://perplexity.ai/perplexity-user)"


def _ranges(_url):
    return parse_ranges({"prefixes": [{"ipv4Prefix": "20.0.0.0/8"}]})


def _ingest(db, tid, lines):
    ingest_lines(db, tid, lines, ranges=_ranges)
    db.commit()


# ---------------------------------------------------------------- 1. fetched, not cited


def test_only_verified_answer_fetches_count_as_read_not_cited(db_session):
    t = _tenant(db_session)
    _ingest(db_session, t.id, (
        # Verified answer fetches, enough of them, by two assistants.
        [combined(REAL, "/guide", 200, UA_USER)] * 2
        + [combined(REAL, "/guide", 200, UA_PPLX_USER)]
        # An index crawl, however heavy, is not an answer fetch.
        + [combined(REAL, "/crawled", 200, UA_GOOGLE)] * 50
        + [combined(REAL, "/indexed", 200, UA_SEARCH)] * 50
        # Claims to be ChatGPT-User from the wrong address.
        + [combined(FAKE, "/spoofed", 200, UA_USER)] * 9
        # Verified, but under the minimum.
        + [combined(REAL, "/few", 200, UA_USER)] * (MIN_ANSWER_READS - 1)
        # Verified, but the page was never delivered.
        + [combined(REAL, "/refused", 403, UA_USER)] * 5
        # Verified answer fetches of a file, not a page.
        + [combined(REAL, "/robots.txt", 200, UA_USER)] * 5
    ))
    rep = agent_analytics(db_session, t.id)
    [page] = rep["read_not_cited"]
    assert page["path"] == "/guide" and page["answer_reads"] == 3
    assert page["answer_by"] == ["ChatGPT", "Perplexity"]
    # The bots that qualify are the user-purpose ones with published ranges.
    assert ANSWER_FETCH_BOTS == {"ChatGPT-User", "Claude-User", "Perplexity-User"}


def test_a_cited_page_is_never_read_not_cited(db_session):
    t = _tenant(db_session)
    _ingest(db_session, t.id, [combined(REAL, "/guide", 200, UA_USER)] * 5)
    r = _result(db_session, t.id)
    db_session.add(Citation(result_id=r.id, tenant_id=t.id, url="https://acme.com/guide",
                            domain="acme.com"))
    db_session.commit()
    assert agent_analytics(db_session, t.id)["read_not_cited"] == []
    assert cited_own_paths(db_session, t.id) == ["/guide"]


def test_the_card_says_what_was_seen_and_is_graded_as_reasoning(db_session):
    t = _tenant(db_session)
    _ingest(db_session, t.id, [combined(REAL, "/guide", 200, UA_USER)] * 4
            + [combined(REAL, "/", 200, UA_SEARCH)] * 300)
    plays = {p.gap_ref: p for p in _agent_plays(db_session, t.id)}
    card = plays["read_not_cited"]
    assert "ChatGPT fetched /guide (4×) while answering someone" in card.action_text
    assert "no measured answer cited it" in card.action_text
    assert "may not be the questions you track" in card.action_text
    assert "AI reads" not in card.title and "never cites" not in card.title
    assert "verified by IP address" in card.impact["basis"]
    # The grade comes from the claim's kind of support, not a typed value.
    assert CLAIMS["read_not_cited"].basis == "reasoning"
    assert grade("read_not_cited") == "emerging"
    assert (card.evidence, card.why) == evidence("read_not_cited")


# ---------------------------------------------------------------- 2. crawler cards


def test_spoofed_refusals_do_not_fire_the_turned_away_card(db_session):
    t = _tenant(db_session)
    # 60 impostors refused (the site working as intended), 240 real ones served.
    _ingest(db_session, t.id, [combined(FAKE, "/", 403, UA_GOOGLE)] * 60
            + [combined(REAL, "/", 200, UA_GOOGLE)] * 240)
    bot = {b["bot"]: b for b in agent_analytics(db_session, t.id)["by_bot"]}["Googlebot"]
    assert bot["blocked"] == 60 and bot["verified_blocked"] == 0 and bot["verifiable"]
    refs = {p.gap_ref for p in _agent_plays(db_session, t.id)}
    assert "crawler:Googlebot:errors" not in refs


def test_refusals_nothing_could_verify_are_shown_as_unverified(db_session):
    t = _tenant(db_session)
    # A log read without IP verification: no request matched the published list.
    ingest_lines(db_session, t.id, [combined(REAL, "/", 403, UA_GOOGLE)] * 90
                 + [combined(REAL, "/", 200, UA_GOOGLE)] * 210, verify=False)
    db_session.commit()
    card = {p.gap_ref: p for p in _agent_plays(db_session, t.id)}["crawler:Googlebot:errors"]
    assert "(unverified)" in card.title
    assert "none matched Googlebot's published addresses" in card.action_text
    assert card.impact["score"] == _UNVERIFIED_CRAWLER_SCORE


def test_verified_refusals_fire_it_with_the_verified_share(db_session):
    t = _tenant(db_session)
    _ingest(db_session, t.id, [combined(REAL, "/", 403, UA_GOOGLE)] * 30
            + [combined(REAL, "/", 200, UA_GOOGLE)] * 70
            + [combined(FAKE, "/", 403, UA_GOOGLE)] * 200)
    plays = {p.gap_ref: p for p in _agent_plays(db_session, t.id)}
    card = plays["crawler:Googlebot:errors"]
    # 30 of 100 verified, not 230 of 300 claimed.
    assert card.title == "Stop turning Googlebot away: 30% of its requests are refused"
    assert "30 of 100 requests from Googlebot's published addresses" in card.action_text


def test_a_bot_without_an_ip_list_gets_an_unverified_low_ranked_card(db_session):
    t = _tenant(db_session)
    assert not BOT_BY_NAME["Bingbot"].ip_list_url
    _ingest(db_session, t.id, [combined(FAKE, "/", 403, UA_BING)] * 90
            + [combined(FAKE, "/", 200, UA_BING)] * 210)
    plays = {p.gap_ref: p for p in _agent_plays(db_session, t.id)}
    card = plays["crawler:Bingbot:errors"]
    assert "(unverified)" in card.title and "Stop turning" not in card.title
    assert "could not verify them by IP address" in card.action_text
    assert "addresses" in card.steps[0]
    # Scored at the fixed low amount, never ranked on the engine's answers.
    assert card.impact["score"] == _UNVERIFIED_CRAWLER_SCORE and not card.impact["measured"]
    absent = [p for r, p in plays.items() if r.endswith(":absent")]
    assert absent and all(p.priority > card.priority for p in absent)


def test_an_absent_bot_is_not_called_blocked_and_robots_is_the_first_step(db_session):
    t = _tenant(db_session)
    _ingest(db_session, t.id, [combined(REAL, "/", 200, UA_SEARCH)] * 300)
    plays = {p.gap_ref: p for p in _agent_plays(db_session, t.id)}
    absent = {r.split(":")[1]: p for r, p in plays.items() if r.endswith(":absent")}
    assert set(absent) == set(_KEY_BOTS) - {"OAI-SearchBot"}
    card = absent["Googlebot"]
    assert card.title == "Check Googlebot isn't blocked: it hasn't visited in 30 days"
    assert not card.title.startswith("Let ")
    assert "We have not checked why it is missing" in card.action_text
    assert "robots.txt" in card.steps[0] and "firewall" in card.steps[1]
    # No play is built on a bot we hold no documentation for.
    assert all(BOT_BY_NAME[b].documented for b in _KEY_BOTS)


# ---------------------------------------------------------------- 3. the bot table


def test_tokens_match_whole_words_only():
    # "Grok" used to match any of these; the entry is gone.
    for ua in ("ngrok-agent/3.5", "Mozilla/5.0 (compatible; grokking-crawler/1.0)", "Grok/1.0"):
        assert classify_user_agent(ua) is None, ua
    assert "Grok" not in BOT_BY_NAME
    # A token inside a longer word is not that bot.
    assert classify_user_agent("MyGPTBotClone/1.0") is None
    assert classify_user_agent("notbingbots/1.0") is None
    # Real forms still match, case-insensitively, longest token first.
    assert classify_user_agent(UA_GOOGLE).name == "Googlebot"
    assert classify_user_agent("Googlebot-Image/1.0").name == "Googlebot"
    assert classify_user_agent(UA_BING).name == "Bingbot"
    assert classify_user_agent("mozilla/5.0; compatible; oai-searchbot/1.0").name == "OAI-SearchBot"
    assert classify_user_agent("meta-externalagent/1.1 (+https://x)").company == "Meta"


def test_undocumented_bots_are_marked_and_oai_adsbot_is_not_an_answer_fetch():
    undocumented = {b.name for b in BOTS if not b.documented}
    assert undocumented == {"xAI-Bot", "DeepSeekBot"}
    assert not undocumented & ANSWER_FETCH_BOTS and not undocumented & set(_KEY_BOTS)
    ads = classify_user_agent(
        "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; OAI-AdsBot/1.0; "
        "+https://openai.com/adsbot")
    assert ads is not None and ads.name == "OAI-AdsBot" and ads.company == "OpenAI"
    assert ads.purpose not in ("search", "user") and ads.name not in ANSWER_FETCH_BOTS


def test_oai_adsbot_traffic_stays_out_of_search_and_user_counts(db_session):
    t = _tenant(db_session)
    ua = "Mozilla/5.0; compatible; OAI-AdsBot/1.0; +https://openai.com/adsbot"
    _ingest(db_session, t.id, [combined(REAL, "/landing", 200, ua)] * 10)
    rep = agent_analytics(db_session, t.id)
    assert rep["by_purpose"]["search"] == 0 and rep["by_purpose"]["user"] == 0
    assert rep["read_not_cited"] == [] and rep["user_fetch_pages"] == []


# ---------------------------------------------------------------- 4. the access audit


def _statuses(**refused):
    statuses: dict[str, int | None] = {agent: 200 for agent, _ua, _kind in access.UA_PROBES}
    statuses.update(refused)
    return statuses


def test_a_refused_probe_is_inconclusive_and_never_fails_the_audit():
    probes = ua_verdicts(200, _statuses(**{"OAI-SearchBot": 403, "bingbot": None}))
    assert [p["agent"] for p in probes if p["refused"]] == ["OAI-SearchBot", "bingbot"]
    assert not any(p["blocked"] for p in probes)
    verdict, issues = summarize(evaluate_robots(""), ua_probes=probes, has_llms_txt=True,
                                has_json_ld=True, robots_status=200)
    assert verdict == "pass"
    [issue] = issues
    assert issue.startswith("Inconclusive: our test request was refused")
    assert "OAI-SearchBot (403)" in issue and "bingbot (no response)" in issue
    assert "Fake-bot protection also does this" in issue
    assert "Confirm in your server logs" in issue
    assert "can't read the site" not in issue


def test_only_a_robots_disallow_is_conclusive():
    agents = evaluate_robots("User-agent: OAI-SearchBot\nDisallow: /\n")
    verdict, issues = summarize(agents, ua_probes=ua_verdicts(200, _statuses()),
                                has_llms_txt=True, has_json_ld=True, robots_status=200)
    assert verdict == "fail"
    assert issues[0].startswith("robots.txt disallows OAI-SearchBot")
    assert "the whole site" in issues[0]


def test_robots_is_evaluated_for_the_cited_paths_not_the_homepage_alone():
    robots = "User-agent: PerplexityBot\nDisallow: /pricing/\n\nUser-agent: *\nAllow: /\n"
    # The homepage alone misses the rule.
    home = {a["agent"]: a for a in evaluate_robots(robots)}
    assert home["PerplexityBot"]["allowed"] is True
    agents = {a["agent"]: a for a in evaluate_robots(
        robots, ["/pricing/plans", "pricing/teams", "/blog/guide", "/pricing/plans"])}
    pplx = agents["PerplexityBot"]
    assert pplx["allowed"] is False and pplx["paths_checked"] == 4
    assert pplx["disallowed_paths"] == ["/pricing/plans", "/pricing/teams"]
    assert agents["OAI-SearchBot"]["allowed"] is True
    verdict, issues = summarize(list(agents.values()), has_llms_txt=True, has_json_ld=True,
                                robots_status=200)
    assert verdict == "fail"
    assert "2 of the pages checked (/pricing/plans, /pricing/teams)" in issues[0]


def test_audit_domain_checks_paths_with_the_one_robots_fetch():
    seen: list[tuple[str, str]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        ua = request.headers["User-Agent"]
        seen.append((request.url.path, ua))
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text="User-agent: Claude-SearchBot\nDisallow: /docs/\n")
        if request.url.path == "/llms.txt":
            return httpx.Response(404, text="")
        # Fake-bot protection: a bot's name from our address is refused.
        if "Mozilla/5.0 (Macintosh" not in ua:
            return httpx.Response(403, text="")
        return httpx.Response(200, text="<html><body>" + "word " * 400 + "</body></html>")

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        plain = audit_domain(client, "acme.com")
        n_plain = len(seen)
        out = audit_domain(client, "acme.com", ["/docs/setup", "/pricing"])
    # Passing paths costs no extra request.
    assert len(seen) == 2 * n_plain
    assert sum(1 for path, _ua in seen if path == "/robots.txt") == 2
    # Every bot probe was refused: inconclusive, not a block.
    assert plain["ua_inconclusive"] is True and plain["ua_blocked"] is False
    assert not any("by user agent" in i for i in plain["issues"])
    assert any(i.startswith("Inconclusive") for i in plain["issues"])
    # The homepage alone sees no rule; the cited path shows the disallow.
    claude = {a["agent"]: a for a in out["agents"]}["Claude-SearchBot"]
    assert claude["disallowed_paths"] == ["/docs/setup"]
    assert {a["agent"]: a for a in plain["agents"]}["Claude-SearchBot"]["allowed"] is True
    assert out["grade"] == "fail" and any("/docs/setup" in i for i in out["issues"])


def test_the_unverified_cdn_default_claim_is_gone():
    import inspect

    source = inspect.getsource(access)
    assert "Cloudflare" not in source and "September 2026" not in source
    assert "Sept 2026" not in source


# ---------------------------------------------------------------- 5. stale and Brave


def test_stale_prefers_the_pages_own_date_then_falls_back_to_the_year():
    today = date(2027, 1, 1)
    # A real modified date decides, whatever years the text names.
    assert is_stale({"updated_on": "2025-06-01", "has_updated_date": True,
                     "latest_year": 2027}, today) is True
    assert is_stale({"updated_on": "2026-03-01", "has_updated_date": True,
                     "latest_year": 2019}, today) is False
    # Exactly a year old is not yet stale; the day after is.
    edge = (today - timedelta(days=365)).isoformat()
    assert is_stale({"updated_on": edge}, today) is False
    assert is_stale({"updated_on": (today - timedelta(days=366)).isoformat()}, today) is True
    # A date shown but not readable as one: benefit of the doubt.
    assert is_stale({"updated_on": "", "has_updated_date": True, "latest_year": 2020},
                    today) is False
    assert is_stale({"updated_on": "not-a-date", "has_updated_date": True}, today) is False
    # No date at all: a full year behind, so 2026 is not stale on 1 January 2027.
    assert is_stale({"latest_year": 2026}, today) is False
    assert is_stale({"latest_year": 2025}, today) is True
    assert is_stale({}, today) is True


def test_own_pages_flags_stale_from_the_crawled_date(db_session):
    t = _tenant(db_session)
    r = _result(db_session, t.id)
    year = utcnow().year
    old = (utcnow() - timedelta(days=500)).date().isoformat()
    new = (utcnow() - timedelta(days=30)).date().isoformat()
    for path, features in (
        ("/old", {"has_updated_date": True, "updated_on": old, "latest_year": year}),
        ("/new", {"has_updated_date": True, "updated_on": new, "latest_year": year - 5}),
    ):
        url = f"https://acme.com{path}"
        db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=url, domain="acme.com",
                                link_kind="inline"))
        db_session.add(PagePresence(tenant_id=t.id, url=url, domain="acme.com", status="ok",
                                    features=features))
    db_session.commit()
    pages = {p["path"]: p for p in own_pages(db_session, t.id)["pages"]}
    assert pages["/old"]["flags"] == ["stale"] and pages["/old"]["crawl"]["updated_on"] == old
    assert pages["/new"]["flags"] == []


def test_the_brave_card_says_what_was_observed(db_session):
    from api.recommendations_service import _own_page_plays

    t = _tenant(db_session)
    r = _result(db_session, t.id)
    url = "https://acme.com/unseen"
    db_session.add(Citation(result_id=r.id, tenant_id=t.id, url=url, domain="acme.com",
                            link_kind="inline"))
    db_session.add(PagePresence(tenant_id=t.id, url=url, domain="acme.com", status="ok",
                                features={"has_updated_date": True,
                                          "latest_year": utcnow().year,
                                          "brave_indexed": False}))
    db_session.commit()
    [card] = [p for p in _own_page_plays(db_session, t.id)
              if p.gap_ref.startswith("own_page:brave")]
    text = " ".join([card.title, card.action_text, card.also, card.impact["basis"]])
    assert "Brave didn't return /unseen when searched for its own URL" in card.action_text
    assert "Brave didn't return this page when searched for its own URL" in card.impact["basis"]
    assert "can't" not in text and "doesn't hold it either" not in text
    assert "not in Brave" not in text


# ---------------------------------------------------------------- 6. the guard's reach


def test_the_evidence_guard_scans_the_audit_and_bot_code():
    from tests.test_evidence import CLIENT_TEXT, ROOT

    scanned = {p.relative_to(ROOT).as_posix() for p in CLIENT_TEXT}
    assert {"engine/audit/access.py", "engine/audit/brave.py", "engine/audit/presence.py",
            "engine/agents/bots.py", "engine/agents/logparse.py"} <= scanned
