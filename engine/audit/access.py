"""AI-crawler access audit (§focus-group #1).

A robots.txt line or a CDN bot rule can keep AI crawlers out, and content
work cannot fix what an engine may not fetch. This audit looks at a domain
from outside:

- robots.txt evaluated per AI agent (retrieval agents vs training agents),
  for the homepage and for any page paths passed in (the pages answers cite),
  from the one robots.txt fetch. A disallow here is conclusive: it is the
  site's own stated rule.
- a user-agent A/B on the homepage (browser UA vs each search crawler's UA,
  plus GPTBot as a training-only check). This is NOT conclusive. The probe
  sends a bot's name from our address, not the bot's, and fake-bot
  protection refuses exactly that. So a refusal is reported as inconclusive
  and never moves the grade; only robots.txt and verified requests in the
  site's own logs (Agent Analytics) can show a real crawler is turned away.
- llms.txt presence and JSON-LD structured data on the homepage (advisory).

Pure evaluation logic is separated from fetching so it stays fixture-tested;
only audit_domain/audit_domains touch the network.
"""

from collections.abc import Iterable
from typing import Any
from urllib import robotparser

import httpx

from engine.audit.rendering import render_verdict
from engine.netguard import guard_public_request

# (agent, what it powers, kind). Three functional classes (§AEO-plan m2):
#  - training: feeds the next model's parametric layer — blocking is a slow,
#    multi-year knowledge leak (blocking GPTBot has no measured Google effect).
#  - search_index: feeds live retrieval — blocking OAI-SearchBot removes you
#    from ChatGPT search answers entirely, today.
#  - user_fetch: retrieves a page because a conversation referenced it — the
#    closest thing to an "AI impression" in your logs.
# Blocking either live class (search_index / user_fetch) is an immediate
# visibility hole; blocking training is a slow leak.
AI_AGENTS: list[tuple[str, str, str]] = [
    ("GPTBot", "ChatGPT — model training", "training"),
    ("OAI-SearchBot", "ChatGPT — search index", "search_index"),
    ("ChatGPT-User", "ChatGPT — live page fetch", "user_fetch"),
    ("PerplexityBot", "Perplexity — search index", "search_index"),
    ("Perplexity-User", "Perplexity — live page fetch", "user_fetch"),
    ("ClaudeBot", "Claude — model training", "training"),
    ("Claude-SearchBot", "Claude — search index", "search_index"),
    ("Claude-User", "Claude — live page fetch", "user_fetch"),
    ("Googlebot", "Google Search, AI Overviews, AI Mode, and Claude via Brave — index",
     "search_index"),
    ("Google-Extended", "Gemini / AI Overviews — training", "training"),
    ("Bingbot", "Copilot — search index", "search_index"),
    ("meta-webindexer", "Meta AI — search index", "search_index"),
    ("Meta-ExternalFetcher", "Meta AI — live page fetch", "user_fetch"),
    ("Meta-ExternalAgent", "Meta AI — training", "training"),
    ("Bytespider", "ByteDance / TikTok — training", "training"),
    ("CCBot", "Common Crawl — many models' training", "training"),
]

# The two live-answer classes: blocking either removes you from answers NOW.
_LIVE_KINDS = {"search_index", "user_fetch"}

BROWSER_UA = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0 Safari/537.36"
)
# The homepage is fetched once per entry (agent, UA string, kind). The
# search-class bots decide live visibility; GPTBot stays as a training-only
# check. A refusal of any of these is inconclusive (see the module docstring).
UA_PROBES: list[tuple[str, str, str]] = [
    ("OAI-SearchBot",
     "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; "
     "OAI-SearchBot/1.0; +https://openai.com/searchbot", "search_index"),
    ("PerplexityBot",
     "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; "
     "PerplexityBot/1.0; +https://perplexity.ai/perplexitybot)", "search_index"),
    ("Claude-SearchBot",
     "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; "
     "Claude-SearchBot/1.0; +Claude-SearchBot@anthropic.com)", "search_index"),
    ("bingbot",
     "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; "
     "bingbot/2.0; +http://www.bing.com/bingbot.htm) Chrome/116.0.1938.76 Safari/537.36",
     "search_index"),
    ("GPTBot",
     "Mozilla/5.0 AppleWebKit/537.36 (compatible; GPTBot/1.2; +https://openai.com/gptbot)",
     "training"),
]
_BLOCKED_STATUSES = {401, 403, 429}
MAX_HTML_BYTES = 1_500_000  # bound the homepage read; a page, not a tarpit


def entity_signals(html: str) -> dict[str, Any]:
    """Entity-authority signals on the homepage (§AEO-plan m5, Pillar C): the
    machine-readable identity cues engines use to disambiguate the brand as a
    known entity — sameAs links, Organization schema, and Wikipedia/Wikidata
    presence. Pure string inspection."""
    lower = html.lower()
    return {
        "has_sameas": '"sameas"' in lower,
        "has_org_schema": '"organization"' in lower and "application/ld+json" in lower,
        "links_wikipedia": "wikipedia.org" in lower,
        "links_wikidata": "wikidata.org" in lower,
    }


MAX_ROBOTS_PATHS = 50  # page paths checked against robots.txt beside "/"


def _paths_to_check(paths: Iterable[str] | None) -> list[str]:
    """The homepage first, then the given page paths, without duplicates."""
    out = ["/"]
    for p in paths or ():
        p = "/" + (p or "").strip().lstrip("/")
        if p not in out:
            out.append(p)
        if len(out) > MAX_ROBOTS_PATHS:
            break
    return out


def evaluate_robots(robots_text: str, paths: Iterable[str] | None = None) -> list[dict[str, Any]]:
    """Per-AI-agent verdicts for a robots.txt body, on the homepage and on
    each of `paths` (the page paths that matter, such as the ones answers
    cite). `allowed` is true only when every checked path may be fetched;
    `disallowed_paths` names the ones that may not, so a rule such as
    "Disallow: /pricing/" for a search bot is seen. `mentioned` distinguishes
    an explicit rule from falling through to the * group."""
    parser = robotparser.RobotFileParser()
    parser.parse(robots_text.splitlines())
    lower = robots_text.lower()
    check = _paths_to_check(paths)
    out = []
    for agent, role, kind in AI_AGENTS:
        disallowed = [p for p in check if not parser.can_fetch(agent, p)]
        out.append({
            "agent": agent,
            "role": role,
            "kind": kind,
            "allowed": not disallowed,
            "disallowed_paths": disallowed,
            "paths_checked": len(check),
            "mentioned": agent.lower() in lower,
        })
    return out


def ua_verdicts(
    status_normal: int | None, bot_statuses: dict[str, int | None]
) -> list[dict[str, Any]]:
    """Per-bot result of the user-agent A/B. `refused` is true when the
    browser got the page but our request under that bot's user agent got a
    refusal (401/403/429) or no response. That shows our test request was
    refused, which fake-bot protection also does to any request using a
    bot's name from the wrong address. It does not show the real bot is
    blocked, so `blocked` is always false here: this probe cannot establish
    it. The key is kept for the stored shape the admin screen reads."""
    browser_ok = status_normal is not None and status_normal < 400
    out = []
    for agent, _ua, kind in UA_PROBES:
        status = bot_statuses.get(agent)
        out.append({
            "agent": agent,
            "kind": kind,
            "status": status,
            "refused": browser_ok and (status is None or status in _BLOCKED_STATUSES),
            "blocked": False,
        })
    return out


def _where(a: dict[str, Any]) -> str:
    """Which checked paths robots.txt disallows for an agent, in words."""
    paths = a.get("disallowed_paths") or ["/"]
    if "/" in paths:
        return "the whole site" if len(paths) == a.get("paths_checked", 1) else (
            f"the homepage and {len(paths) - 1} of the other pages checked")
    shown = ", ".join(paths[:3]) + (f" and {len(paths) - 3} more" if len(paths) > 3 else "")
    return f"{len(paths)} of the pages checked ({shown})"


def _name_probes(probes: list[dict[str, Any]]) -> str:
    return ", ".join(
        f"{p['agent']} ({p['status'] if p['status'] is not None else 'no response'})"
        for p in probes
    )


def summarize(
    agents: list[dict[str, Any]],
    *,
    ua_probes: list[dict[str, Any]] | None = None,
    has_llms_txt: bool,
    has_json_ld: bool,
    robots_status: int | None,
    render_verdict: str = "pass",
    render_reason: str = "",
    entity: dict[str, Any] | None = None,
) -> tuple[str, list[str]]:
    """Grade + human-readable issues. fail = something conclusive keeps
    live retrieval out (a robots.txt disallow for a search or live-fetch
    agent, or a JS-only page engines can't render); warn = a robots.txt
    disallow for a training agent, or thin raw HTML. A refused user-agent
    probe is inconclusive: it is listed, and never moves the grade. JSON-LD
    and entity signals are advisory and never move the grade either."""
    issues: list[str] = []
    retrieval_blocked = [a for a in agents if a["kind"] in _LIVE_KINDS and not a["allowed"]]
    training_blocked = [a for a in agents if a["kind"] == "training" and not a["allowed"]]
    refused = [p for p in (ua_probes or []) if p.get("refused")]

    for a in retrieval_blocked:
        issues.append(
            f"robots.txt disallows {a['agent']} ({a['role']}) on {_where(a)}. Pages it may "
            "not fetch are unlikely to appear in its live answers until the rule is removed."
        )
    # M3: a JS-only page is as invisible as a hard block — no major AI crawler
    # runs JavaScript, so a CSR shell is a blank page to them.
    if render_verdict == "fail" and render_reason:
        issues.append(render_reason)
    for a in training_blocked:
        issues.append(
            f"robots.txt disallows {a['agent']} ({a['role']}) on {_where(a)}. That is a "
            "training-only rule: it costs nothing in live answers; future model versions "
            "won't learn those pages from it."
        )
    if refused:
        issues.append(
            f"Inconclusive: our test request was refused as {_name_probes(refused)} while "
            "a normal browser got the page. Fake-bot protection also does this, because "
            "the request used a bot's name from an address that is not the bot's. It does "
            "not show the real crawler is blocked. Confirm in your server logs: look for "
            "verified requests from each bot and the status codes they got."
        )
    if robots_status is not None and robots_status >= 500:
        issues.append(f"robots.txt returns HTTP {robots_status} — crawlers may treat the "
                      f"whole site as off-limits")
    if render_verdict == "warn" and render_reason:
        issues.append(render_reason)
    # Advisory only: we hold no read evidence that schema changes AI citations.
    if not has_json_ld:
        issues.append("No JSON-LD on the homepage. It may help Google identify the brand as "
                      "an entity; we have no evidence that it changes AI citations.")
    # Entity authority (§AEO-plan m5, Pillar C): advisory, not graded.
    if entity is not None and not (entity.get("has_sameas") or entity.get("links_wikipedia")):
        issues.append("No entity-authority signals on the homepage (sameAs links, "
                      "Wikipedia/Wikidata presence) — engines use these to recognize the "
                      "brand as a known entity")
    # llms.txt is deliberately NOT an issue: nothing we have read shows AI
    # crawlers using it, so its absence is not a defect. The frontend still
    # shows a neutral presence chip.

    if retrieval_blocked or render_verdict == "fail":
        grade = "fail"
    elif training_blocked or render_verdict == "warn":
        grade = "warn"
    else:
        grade = "pass"
    return grade, issues


def audit_domain(
    client: httpx.Client, domain: str, paths: Iterable[str] | None = None
) -> dict[str, Any]:
    """Audit one domain. `paths` are page paths to check against robots.txt
    beside the homepage (no extra requests: the one robots.txt is reused)."""
    base = f"https://{domain.strip().strip('/')}"
    out: dict[str, Any] = {"domain": domain, "error": None}

    robots_status: int | None = None
    agents: list[dict[str, Any]] = []
    try:
        resp = client.get(f"{base}/robots.txt", headers={"User-Agent": BROWSER_UA})
        robots_status = resp.status_code
        # A missing robots.txt (404) means everything is allowed — evaluate "".
        agents = evaluate_robots(resp.text if resp.status_code == 200 else "", paths)
    except httpx.HTTPError as exc:
        out["error"] = f"robots.txt unreachable: {type(exc).__name__}"
        agents = evaluate_robots("", paths)

    has_llms_txt = False
    try:
        resp = client.get(f"{base}/llms.txt", headers={"User-Agent": BROWSER_UA})
        has_llms_txt = (
            resp.status_code == 200 and "<html" not in resp.text[:300].lower()
        )
    except httpx.HTTPError:
        pass

    status_normal: int | None = None
    has_json_ld = False
    rendering: dict[str, Any] = {"verdict": "pass", "word_count": 0, "reason": "", "signals": {}}
    entity: dict[str, Any] = {"has_sameas": False, "has_org_schema": False,
                              "links_wikipedia": False, "links_wikidata": False}
    try:
        resp = client.get(base, headers={"User-Agent": BROWSER_UA})
        status_normal = resp.status_code
        homepage_html = resp.text[:MAX_HTML_BYTES]
        has_json_ld = "application/ld+json" in homepage_html.lower()
        # M3: grade the raw HTML the way non-rendering AI crawlers see it.
        if status_normal < 400:
            rendering = render_verdict(homepage_html)
            entity = entity_signals(homepage_html)
    except httpx.HTTPError as exc:
        out["error"] = out["error"] or f"homepage unreachable: {type(exc).__name__}"
    # One homepage fetch per probed user agent.
    bot_statuses: dict[str, int | None] = {}
    for agent, ua, _kind in UA_PROBES:
        try:
            bot_statuses[agent] = client.get(base, headers={"User-Agent": ua}).status_code
        except httpx.HTTPError:
            bot_statuses[agent] = None  # no response: counted as a refusal of our probe
    ua_probes = ua_verdicts(status_normal, bot_statuses)
    # Our probe being refused can't show a real crawler is blocked, so
    # ua_blocked (kept for the stored shape) is never set from it.
    ua_inconclusive = any(p["refused"] for p in ua_probes)

    grade, issues = summarize(
        agents,
        ua_probes=ua_probes,
        has_llms_txt=has_llms_txt,
        has_json_ld=has_json_ld,
        robots_status=robots_status,
        render_verdict=rendering["verdict"],
        render_reason=rendering["reason"],
        entity=entity,
    )
    out.update(
        robots_status=robots_status,
        agents=agents,
        has_llms_txt=has_llms_txt,
        has_json_ld=has_json_ld,
        status_normal=status_normal,
        status_bot=bot_statuses.get("GPTBot"),  # the training-only probe
        ua_blocked=False,
        ua_inconclusive=ua_inconclusive,
        ua_probes=ua_probes,
        rendering=rendering,
        entity=entity,
        grade=grade,
        issues=issues,
    )
    return out


def audit_domains(
    domains: list[str], *, timeout_s: float = 8.0, paths: Iterable[str] | None = None
) -> list[dict[str, Any]]:
    with httpx.Client(
        timeout=timeout_s, follow_redirects=True,
        event_hooks={"request": [guard_public_request]},
    ) as client:
        page_paths = list(paths or ())
        return [audit_domain(client, d, page_paths) for d in domains]
