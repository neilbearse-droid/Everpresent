"""Cost estimation for measured-surface calls, used for runs.cost_usd and the
pre-dispatch spend-cap check (§9).

These are ESTIMATES for cap enforcement and reporting, not billing truth —
reconcile against the provider dashboard and update when prices move. Prices
in USD per 1M tokens; web search per 1k tool calls."""

# model prefix -> (input $/1M, output $/1M). Longest prefix wins so dated
# snapshots ("gpt-4o-2024-08-06") and family tiers ("gpt-5.6-terra") match
# correctly. Update as OpenAI's pricing ladder moves.
OPENAI_TOKEN_PRICES: dict[str, tuple[float, float]] = {
    "gpt-4o-mini": (0.15, 0.60),
    "gpt-4o": (2.50, 10.00),
    "gpt-4.1-mini": (0.40, 1.60),
    "gpt-4.1": (2.00, 8.00),
    # GPT-5 range (2026). 5.6 ships as three tiers; the bare "gpt-5.6" alias
    # is Sol. Longest-prefix match keeps the tiers distinct.
    "gpt-5.6-luna": (1.00, 6.00),
    "gpt-5.6-terra": (2.50, 15.00),
    "gpt-5.6-sol": (5.00, 30.00),
    "gpt-5.6": (5.00, 30.00),
    "gpt-5.5": (5.00, 30.00),
    "gpt-5.4": (2.50, 15.00),
    "gpt-5-mini": (0.25, 2.00),  # retired 2026-12-11; kept so old runs still price
    "gpt-5": (1.25, 10.00),
    # GPT-6 range (ids from OpenAI's Python SDK, prices from LiteLLM's price
    # list, both read 2026-12-17; OpenAI's own pricing page couldn't be
    # reached). Luna is the small tier, Sol the main one, Astra the top one.
    "gpt-6-luna": (0.10, 0.50),
    "gpt-6.1-terra": (1.00, 5.00),
    "gpt-6-sol": (2.00, 10.00),
    "gpt-6.1-sol": (2.00, 10.00),
    "gpt-6.2-sol": (2.00, 10.00),
    "gpt-6-astra": (10.00, 50.00),
    "gpt-6.2-astra": (8.00, 40.00),
    "gpt-6.3-astra": (8.00, 40.00),
    # An unlisted GPT-6 id is priced as Astra, so the spend cap errs high.
    "gpt-6": (10.00, 50.00),
}
OPENAI_WEB_SEARCH_PER_1K_CALLS = 10.00
_FALLBACK_TOKEN_PRICE = (2.50, 10.00)  # unknown model: assume gpt-4o-class


def _token_cost(
    prices: dict[str, tuple[float, float]],
    fallback: tuple[float, float],
    model: str,
    input_tokens: int,
    output_tokens: int,
) -> float:
    price = fallback
    best_len = -1
    for prefix, p in prices.items():
        if model.startswith(prefix) and len(prefix) > best_len:
            price, best_len = p, len(prefix)
    return (input_tokens * price[0] + output_tokens * price[1]) / 1_000_000


def estimate_openai_cost_usd(
    model: str, input_tokens: int, output_tokens: int, web_search_calls: int = 0
) -> float:
    cost = _token_cost(
        OPENAI_TOKEN_PRICES, _FALLBACK_TOKEN_PRICE, model, input_tokens, output_tokens
    )
    cost += web_search_calls * OPENAI_WEB_SEARCH_PER_1K_CALLS / 1_000
    return round(cost, 6)


# Perplexity (§6.1). Token prices per 1M. Agent API models (provider-prefixed,
# the default since Sonar chat completions retired on 2026-09-27) bill each
# web_search invocation; legacy Sonar billed one fee per request.
PERPLEXITY_TOKEN_PRICES: dict[str, tuple[float, float]] = {
    "perplexity/sonar": (0.25, 2.50),
    "sonar-reasoning-pro": (2.00, 8.00),
    "sonar-reasoning": (1.00, 5.00),
    "sonar-pro": (3.00, 15.00),
    "sonar": (1.00, 1.00),
}
PERPLEXITY_SEARCH_PER_1K = 5.00  # legacy Sonar: per request
PERPLEXITY_AGENT_SEARCH_PER_1K = 2.50  # Agent API: per web_search invocation
_PERPLEXITY_FALLBACK = (1.00, 1.00)


def estimate_perplexity_cost_usd(
    model: str, input_tokens: int, output_tokens: int, web_search_calls: int = 0
) -> float:
    cost = _token_cost(
        PERPLEXITY_TOKEN_PRICES, _PERPLEXITY_FALLBACK, model, input_tokens, output_tokens
    )
    if model.startswith("perplexity/"):
        cost += web_search_calls * PERPLEXITY_AGENT_SEARCH_PER_1K / 1_000
    else:
        # Legacy Sonar's request fee was charged once per request.
        cost += min(web_search_calls, 1) * PERPLEXITY_SEARCH_PER_1K / 1_000
    return round(cost, 6)


# Anthropic Claude (§6.1). Token prices per 1M; web search $10 / 1k.
ANTHROPIC_TOKEN_PRICES: dict[str, tuple[float, float]] = {
    "claude-haiku": (1.00, 5.00),
    "claude-opus": (15.00, 75.00),
    "claude-sonnet": (3.00, 15.00),
    # Claude 5 family (Anthropic's model table, cached 2026-11-03). Longest
    # prefix wins, so the 4.x rows above still price older runs. Haiku 5.5 is
    # $0.50 / $2.50 for a prompt over 100K tokens; a measured answer with
    # three searches stays under that, so the base rate is used. The same text
    # is about 30% more tokens on these models than on Sonnet 4.6.
    "claude-haiku-5": (0.10, 0.50),
    "claude-sonnet-5": (2.00, 10.00),
    "claude-opus-5": (5.00, 25.00),
    "claude-opus-5-5": (4.00, 20.00),
}
ANTHROPIC_WEB_SEARCH_PER_1K = 10.00
_ANTHROPIC_FALLBACK = (3.00, 15.00)


def estimate_anthropic_cost_usd(
    model: str, input_tokens: int, output_tokens: int, web_search_calls: int = 0
) -> float:
    cost = _token_cost(
        ANTHROPIC_TOKEN_PRICES, _ANTHROPIC_FALLBACK, model, input_tokens, output_tokens
    )
    cost += web_search_calls * ANTHROPIC_WEB_SEARCH_PER_1K / 1_000
    return round(cost, 6)


# Google Gemini (§6.1). Token prices per 1M; grounding billed per 1k requests.
# Gemini 3.x TOKEN prices are from third-party price trackers (Sept 2026;
# sources disagree on a temporary 3.6 Flash discount), so the HIGHER list price
# is used to keep the spend cap conservative. The grounding price ($14 per
# 1,000 search queries, after 5,000 free searches a month, not modelled here)
# is on Google's own pricing page (ai.google.dev/gemini-api/docs/pricing, read
# Oct 2026). Verify the token prices against that page.
GEMINI_TOKEN_PRICES: dict[str, tuple[float, float]] = {
    # Gemini 4 and 3.8 Flash: ids and prices from LiteLLM's price list, read
    # 2026-12-17 (3.8 Flash also in Google's Gemini CLI source). Gemini 4 Argon
    # is listed as retired on 2026-12-15; Carbon is the model at its price.
    "gemini-4-hydrogen": (1.50, 7.50),
    "gemini-4-neon": (3.00, 15.00),
    "gemini-4-carbon": (4.00, 20.00),
    "gemini-4-argon": (4.00, 20.00),
    # An unlisted Gemini 4 id is priced as Carbon, so the spend cap errs high.
    "gemini-4": (4.00, 20.00),
    "gemini-3.8-flash": (0.75, 3.75),
    "gemini-3.6-flash": (1.50, 7.50),
    "gemini-3.5-flash-lite": (0.30, 2.50),
    "gemini-3.1-pro": (2.00, 12.00),
    "gemini-2.5-flash-lite": (0.10, 0.40),
    "gemini-2.5-pro": (1.25, 10.00),
    "gemini-2.5-flash": (0.30, 2.50),
    "gemini-2.0-flash": (0.10, 0.40),
}
GEMINI_GROUNDING_PER_1K = 35.00  # Gemini 2.x: per grounded prompt
GEMINI3_GROUNDING_PER_1K = 14.00  # Gemini 3.x: per search query
_GEMINI_FALLBACK = (0.30, 2.50)


def estimate_gemini_cost_usd(
    model: str, input_tokens: int, output_tokens: int, web_search_calls: int = 0
) -> float:
    cost = _token_cost(
        GEMINI_TOKEN_PRICES, _GEMINI_FALLBACK, model, input_tokens, output_tokens
    )
    # Gemini 2.x bills grounding once per grounded PROMPT, however many search
    # queries it fans out into; Gemini 3 bills per search query.
    if model.startswith(("gemini-3", "gemini-4")):
        cost += web_search_calls * GEMINI3_GROUNDING_PER_1K / 1_000
    else:
        cost += min(web_search_calls, 1) * GEMINI_GROUNDING_PER_1K / 1_000
    return round(cost, 6)


# Meta Model API (Muse Spark). Token prices per 1M; web search per 1k queries.
# From LiteLLM's price list and OpenRouter (Oct 2026); Meta's own pricing page
# couldn't be checked, so verify there. "-contributor" models are cheaper but
# let Meta train on prompts and answers: never used for client questions.
META_TOKEN_PRICES: dict[str, tuple[float, float]] = {
    "muse-spark": (1.25, 4.25),
    "muse-wonder": (4.00, 20.00),
}
META_WEB_SEARCH_PER_1K = 2.50
_META_FALLBACK = (4.00, 20.00)  # unknown model: assume the dearer tier


def estimate_meta_cost_usd(
    model: str, input_tokens: int, output_tokens: int, web_search_calls: int = 0
) -> float:
    cost = _token_cost(META_TOKEN_PRICES, _META_FALLBACK, model, input_tokens, output_tokens)
    cost += web_search_calls * META_WEB_SEARCH_PER_1K / 1_000
    return round(cost, 6)


def estimate_mode_b_cost_usd(
    surface: str,
    *,
    aio_provider: str,
    serpapi_cost_per_search: float,
    scrape_cost_per_page: float,
) -> float:
    """Per-call cost for a Mode B surface, so the spend cap governs scraping and
    SerpApi spend the same way it governs token spend (§9). Google AIO via
    SerpApi is a per-search API charge; every other Mode B call (consumer-web
    scrape, or a direct SERP scrape) is priced at the residential-proxy +
    compute estimate. Conservative by design — the cap should err toward not
    overspending."""
    if surface == "google_aio" and aio_provider == "serpapi":
        return round(serpapi_cost_per_search, 6)
    if surface == "google_ai_mode":  # always SerpApi
        return round(serpapi_cost_per_search, 6)
    return round(scrape_cost_per_page, 6)
