"""Mode A retriever: Anthropic Claude Messages API with the server-side web
search tool (§6.1).

The persona prompt is the `system` field, the query is the user turn. Citations
are read from two places and deduped: the `citations` array on text blocks
(web_search_result_location) and the `web_search_tool_result` blocks. Web
search counts come from usage.server_tool_use.web_search_requests.

Measured surface: the Claude API with web search, called directly. It is a
proxy for the claude.ai app, not the same thing (the app adds memory, its own
system prompt and location); label it "(API)" wherever it is shown. The
configured model is a real consumer model, never a build-time (fable/mythos)
model — the policy test (§4) scans config for that. It deliberately bypasses
engine/llm's allowlist router, which governs only the platform's own utility
models.
"""

import asyncio
import time
from typing import Any

import httpx

from engine.retrievers.openai_api import (
    LOCATION_REJECT_STATUS,
    BilledFailure,
    ParsedCitation,
    ParsedResponse,
    RetrievalOutcome,
    _error_message,
    country_code,
    retry_if_truncated,
    should_retry_transport,
)

ANTHROPIC_URL = "https://api.anthropic.com/v1/messages"
ANTHROPIC_VERSION = "2023-06-01"
# max_uses 3: web search bills per search performed ($10/1k); consumer-style
# queries rarely need more, so this caps the fee tail without changing the
# answer for the typical case.
#
# The basic search tool version is kept on purpose. The newer versions have
# Claude filter results with code before it reads them, which changes the
# blocks a response carries (searches, results, sources). The parser below is
# fixture-tested against this shape, and no live key was available to capture
# the new one (DECISIONS M71).
WEB_SEARCH_TOOL = {"type": "web_search_20250305", "name": "web_search", "max_uses": 3}
# Consumer answers run a few hundred tokens; the cap bounds cost. This is the
# first-attempt cap: an answer that hits it is asked once more with double
# (openai_api.retry_if_truncated).
ANSWER_MAX_TOKENS = 1024
# Claude 5 models think before answering unless told otherwise, and thinking
# counts toward max_tokens even though its text isn't returned. Left alone, a
# 1,024-token cap can end in a cut-off or empty answer. Low effort skips
# thinking on most simple questions and matches the app's fast default (the
# same pin as OpenAI's reasoning effort and Gemini's thinking level); the
# headroom covers the cases where it does think. `thinking` itself is left
# unset: the off switch differs per model (and is an error on some), while
# every Claude 5 model accepts an effort level.
EFFORT_MODEL_PREFIXES = ("claude-sonnet-5", "claude-haiku-5", "claude-opus-5")
REASONING_EFFORT = "low"
THINKING_HEADROOM = 1024
# 529 is Anthropic's "overloaded"; common under load, always transient.
RETRYABLE_STATUS = {429, 500, 502, 503, 504, 529}


def _collect_citations(
    payload: dict[str, Any],
) -> tuple[list[ParsedCitation], list[ParsedCitation]]:
    """Claude distinguishes the two naturally (§AEO-plan M6): text-block
    `citations` are what the answer actually referenced (they carry the quoted
    `cited_text`), while `web_search_tool_result` blocks are everything search
    surfaced. Cited = the former; consulted = search results the answer didn't
    reference."""
    cited: list[ParsedCitation] = []
    cited_seen: set[str] = set()
    for block in payload.get("content") or []:
        if block.get("type") != "text":
            continue
        for cite in block.get("citations", []) or []:
            url = cite.get("url")
            if url and url not in cited_seen:
                cited_seen.add(url)
                cited.append(ParsedCitation(
                    url=url,
                    title=cite.get("title", "") or "",
                    cited_text=(cite.get("cited_text", "") or "")[:150],
                ))

    consulted: list[ParsedCitation] = []
    consulted_seen: set[str] = set()
    for block in payload.get("content") or []:
        if block.get("type") != "web_search_tool_result":
            continue
        content = block.get("content", [])
        if not isinstance(content, list):
            continue
        for item in content:
            if item.get("type") != "web_search_result":
                continue
            url = item.get("url")
            if url and url not in cited_seen and url not in consulted_seen:
                consulted_seen.add(url)
                consulted.append(ParsedCitation(url=url, title=item.get("title", "") or ""))
    return cited, consulted


def parse_claude_payload(payload: dict[str, Any]) -> ParsedResponse:
    """Pure parser over a Messages API body; fixture-tested, never network."""
    texts = [
        block.get("text", "")
        for block in payload.get("content") or []
        if block.get("type") == "text"
    ]
    usage = payload.get("usage") or {}
    server_tool = usage.get("server_tool_use", {}) or {}
    cited, consulted = _collect_citations(payload)
    # The searches Claude issued (its fan-out): one server_tool_use block per
    # web_search call, with the query it searched for.
    fanout: list[str] = []
    for block in payload.get("content") or []:
        if block.get("type") == "server_tool_use" and block.get("name") == "web_search":
            q = str((block.get("input") or {}).get("query") or "").strip()
            if q and q not in fanout:
                fanout.append(q)
    return ParsedResponse(
        text="\n\n".join(t for t in texts if t),
        citations=cited,
        web_search_calls=int(server_tool.get("web_search_requests", 0)),
        input_tokens=usage.get("input_tokens", 0),
        output_tokens=usage.get("output_tokens", 0),
        model=payload.get("model", ""),
        consulted_sources=consulted,
        fanout_queries=fanout,
        truncated=payload.get("stop_reason") == "max_tokens",
    )


def search_tool(country: str = "") -> dict[str, Any]:
    """The web search tool, with the user's country when one is given (the
    tool's `user_location`, which localises the results it searches)."""
    tool: dict[str, Any] = dict(WEB_SEARCH_TOOL)
    code = country_code(country)
    if code:
        tool["user_location"] = {"type": "approximate", "country": code}
    return tool


def build_request_body(
    persona_prompt: str, query_text: str, *, model: str, web_search: bool = True,
    country: str = "", cap_scale: int = 1,
) -> dict[str, Any]:
    body: dict[str, Any] = {
        "model": model,
        "max_tokens": ANSWER_MAX_TOKENS * cap_scale,
        "messages": [{"role": "user", "content": query_text.strip()}],
    }
    if model.startswith(EFFORT_MODEL_PREFIXES):
        # Earlier models (Sonnet 4.6, Haiku 4.5) don't think unless asked and
        # Haiku 4.5 rejects an effort level, so they keep the plain body.
        body["output_config"] = {"effort": REASONING_EFFORT}
        # Thinking shares the cap, so the retry doubles the headroom as well.
        body["max_tokens"] = (ANSWER_MAX_TOKENS + THINKING_HEADROOM) * cap_scale
    # The generic baseline persona has no prompt; send no system field rather
    # than an empty one.
    if persona_prompt.strip():
        body["system"] = persona_prompt.strip()
    if web_search:
        # The search-DISABLED twin is the other half of the dual-query diff.
        body["tools"] = [search_tool(country)]
    return body


async def _retrieve_once(
    persona_prompt: str, query_text: str, *, api_key: str, model: str, web_search: bool,
    timeout_s: float, max_attempts: int, country: str, cap_scale: int,
) -> RetrievalOutcome:
    body = build_request_body(persona_prompt, query_text, model=model, web_search=web_search,
                              country=country, cap_scale=cap_scale)
    no_location = ""
    headers = {
        "x-api-key": api_key,
        "anthropic-version": ANTHROPIC_VERSION,
        "content-type": "application/json",
    }
    started = time.monotonic()
    async with httpx.AsyncClient(timeout=timeout_s) as client:
        attempt = 0
        while True:
            attempt += 1
            try:
                resp = await client.post(ANTHROPIC_URL, json=body, headers=headers)
            except httpx.TransportError as exc:
                # Dropped connection / timeout: retry like a 5xx.
                if should_retry_transport(exc, attempt, max_attempts):
                    await asyncio.sleep(2**attempt)
                    continue
                raise
            if resp.status_code in RETRYABLE_STATUS and attempt < max_attempts:
                await asyncio.sleep(2**attempt)
                continue
            if (web_search and not no_location and country_code(country)
                    and resp.status_code in LOCATION_REJECT_STATUS):
                # The location field's shape is not verified against the live
                # API: resend once without it before believing the error.
                no_location = f"{resp.status_code}: {_error_message(resp)[:160]}"
                body = build_request_body(persona_prompt, query_text, model=model,
                                          web_search=web_search, cap_scale=cap_scale)
                attempt -= 1  # the resend is not one of the transient retries
                continue
            if resp.status_code >= 400:
                # Carry Anthropic's own message: "model: <id>" on a 404 is how
                # a retired or mistyped model pin shows up.
                raise httpx.HTTPStatusError(
                    f"Claude {resp.status_code}: {_error_message(resp)}",
                    request=resp.request, response=resp,
                )
            try:
                payload = resp.json()
            except ValueError:
                # A 200 that isn't JSON (proxy/CDN error page): transient.
                if attempt < max_attempts:
                    await asyncio.sleep(2**attempt)
                    continue
                raise
            if no_location:
                payload["_everpresent_no_user_location"] = no_location
            parsed = parse_claude_payload(payload)
            stop_reason = payload.get("stop_reason") or "unknown"
            if stop_reason == "refusal":
                # Claude 5 models can decline a request (HTTP 200). That is an
                # error to show, never an answer that "doesn't mention the
                # brand". No fallback model is asked: the answer would then be
                # another model's, recorded as this engine's.
                category = (payload.get("stop_details") or {}).get("category") or "no category"
                raise BilledFailure(f"Claude declined to answer ({category})", parsed)
            if not parsed.text:
                # e.g. the output budget ran out before any answer text.
                raise BilledFailure(f"Claude returned no answer text ({stop_reason})", parsed)
            return RetrievalOutcome(
                payload=payload,
                parsed=parsed,
                latency_ms=int((time.monotonic() - started) * 1000),
            )


async def retrieve(
    persona_prompt: str,
    query_text: str,
    *,
    api_key: str,
    model: str,
    web_search: bool = True,
    force_search: bool = False,  # accepted for the shared signature; never forced
    timeout_s: float = 90.0,
    max_attempts: int = 3,
    country: str = "",
) -> RetrievalOutcome:
    """One measured answer. The search tool is offered and Claude decides;
    `country` (ISO two-letter) is the user's location for the search."""
    return await retry_if_truncated(lambda scale: _retrieve_once(
        persona_prompt, query_text, api_key=api_key, model=model, web_search=web_search,
        timeout_s=timeout_s, max_attempts=max_attempts, country=country, cap_scale=scale,
    ))
