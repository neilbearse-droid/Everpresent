"""AI crawler / agent taxonomy for log classification (Agent Analytics).

Identification is by User-Agent token first: a case-insensitive match of the
whole token (it may not sit inside a longer word, so "MyGPTBotClone" is not
GPTBot), longest token first so "OAI-SearchBot" beats "SearchBot"-style
overlaps. A UA can be spoofed, so a hit is only "verified" when its IP also
falls inside the operator's published ranges (see verify.py); otherwise it is
"claimed".

Purpose matters more than the bot name:
  training — collecting data to train future models (no visibility payoff)
  search   — indexing for the engine's own answers/citations (visibility!)
  user     — fetched live because a person asked about this page right now
             (the closest signal of real answer usage)
  agent    — an agentic browser acting for a user
OAI-AdsBot (OpenAI's ads crawler) has no purpose of its own here; it is filed
under "training" because that is the one existing purpose that never counts
as indexing for answers or as a fetch made while answering someone.

`documented=False` marks a token we hold no operator documentation for. Its
traffic is still labelled in the log report, but no recommendation is built
on it (see ANSWER_FETCH_BOTS and api.recommendations_service._agent_plays).
Pure data + functions; no I/O.
"""

import re
from dataclasses import dataclass


@dataclass(frozen=True)
class Bot:
    token: str      # UA substring that identifies it
    name: str       # display name
    company: str
    purpose: str    # training | search | user | agent
    ip_list_url: str = ""  # operator's published IP ranges (JSON), if any
    documented: bool = True  # False: no operator documentation on file


BOTS: tuple[Bot, ...] = (
    # OpenAI
    Bot("GPTBot", "GPTBot", "OpenAI", "training", "https://openai.com/gptbot.json"),
    Bot("OAI-SearchBot", "OAI-SearchBot", "OpenAI", "search",
        "https://openai.com/searchbot.json"),
    Bot("ChatGPT-User", "ChatGPT-User", "OpenAI", "user",
        "https://openai.com/chatgpt-user.json"),
    Bot("OAI-Operator", "ChatGPT agent", "OpenAI", "agent"),
    # Checks the pages ads point at. Not a search or answer fetch.
    Bot("OAI-AdsBot", "OAI-AdsBot", "OpenAI", "training"),
    # Anthropic
    # One published list covers all three Anthropic bots (read 2026-10-02).
    Bot("ClaudeBot", "ClaudeBot", "Anthropic", "training", "https://claude.com/crawling/bots.json"),
    Bot("Claude-SearchBot", "Claude-SearchBot", "Anthropic", "search", "https://claude.com/crawling/bots.json"),
    Bot("Claude-User", "Claude-User", "Anthropic", "user", "https://claude.com/crawling/bots.json"),
    Bot("anthropic-ai", "anthropic-ai (legacy)", "Anthropic", "training"),
    Bot("Claude-Web", "Claude-Web (legacy)", "Anthropic", "user"),
    # Perplexity
    Bot("PerplexityBot", "PerplexityBot", "Perplexity", "search",
        "https://www.perplexity.com/perplexitybot.json"),
    Bot("Perplexity-User", "Perplexity-User", "Perplexity", "user",
        "https://www.perplexity.com/perplexity-user.json"),
    # Google (Googlebot feeds Search incl. AI Overviews / AI Mode)
    Bot("Googlebot", "Googlebot", "Google", "search",
        "https://developers.google.com/static/search/apis/ipranges/googlebot.json"),
    Bot("Google-Agent", "Google-Agent", "Google", "agent"),
    Bot("Gemini-Deep-Research", "Gemini Deep Research", "Google", "user"),
    Bot("Google-CloudVertexBot", "Google-CloudVertexBot", "Google", "user"),
    Bot("GoogleOther", "GoogleOther", "Google", "training"),
    # Microsoft (Bing's index feeds Copilot and, by most accounts, ChatGPT search)
    Bot("bingbot", "Bingbot", "Microsoft", "search"),
    # Apple
    Bot("Applebot", "Applebot", "Apple", "search"),
    # Meta. meta-webindexer builds the index Meta AI searches when it answers.
    Bot("meta-webindexer", "Meta-WebIndexer", "Meta", "search"),
    Bot("meta-externalagent", "Meta-ExternalAgent", "Meta", "training"),
    Bot("meta-externalfetcher", "Meta-ExternalFetcher", "Meta", "user"),
    Bot("FacebookBot", "FacebookBot", "Meta", "training"),
    # Others
    Bot("Amazonbot", "Amazonbot", "Amazon", "search"),
    Bot("Bytespider", "Bytespider", "ByteDance", "training"),
    Bot("CCBot", "CCBot", "Common Crawl", "training"),
    Bot("MistralAI-User", "MistralAI-User", "Mistral", "user"),
    Bot("DuckAssistBot", "DuckAssistBot", "DuckDuckGo", "user"),
    Bot("cohere-ai", "cohere-ai", "Cohere", "training"),
    Bot("YouBot", "YouBot", "You.com", "search"),
    Bot("Diffbot", "Diffbot", "Diffbot", "training"),
    # No operator documentation found for these two: labelled, never acted on.
    # The bare token "Grok" was dropped: it matched any user agent containing
    # the letters (ngrok clients, for one) and was just as undocumented.
    Bot("xAI-Bot", "xAI-Bot", "xAI", "search", documented=False),
    Bot("DeepSeekBot", "DeepSeekBot", "DeepSeek", "search", documented=False),
)

# robots.txt opt-out tokens, NOT crawlers: they never appear in a real
# request's User-Agent, so a request claiming one is spoofed (dropped).
SPOOF_ONLY_TOKENS = ("google-extended", "applebot-extended")

# Longest token first so specific tokens win over generic ones. Each token
# must stand alone: not preceded or followed by a letter or digit.
_BY_LENGTH = sorted(BOTS, key=lambda b: -len(b.token))
_PATTERNS = [
    (re.compile(r"(?<![a-z0-9])" + re.escape(b.token.lower()) + r"(?![a-z0-9])"), b)
    for b in _BY_LENGTH
]

PURPOSES = ("search", "user", "agent", "training")

BOT_BY_NAME: dict[str, Bot] = {b.name: b for b in BOTS}

# Bots that fetch a page because a person's question led to it, and whose
# operator publishes IP ranges, so a fetch can be told from an impostor's.
# These are the only requests counted as "fetched while answering someone".
ANSWER_FETCH_BOTS: frozenset[str] = frozenset(
    b.name for b in BOTS if b.purpose == "user" and b.ip_list_url and b.documented
)


def classify_user_agent(user_agent: str) -> Bot | None:
    """The AI bot this UA claims to be, or None for everything else (humans,
    ordinary crawlers). Case-insensitive whole-token match."""
    if not user_agent:
        return None
    ua = user_agent.lower()
    if any(t in ua for t in SPOOF_ONLY_TOKENS):
        return None
    for pattern, bot in _PATTERNS:
        if pattern.search(ua):
            return bot
    return None
