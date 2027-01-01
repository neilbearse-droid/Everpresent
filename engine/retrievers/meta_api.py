"""Mode A retriever: Meta AI through the Meta Model API (Muse Spark).

Muse Spark has answered in the Meta AI app, on meta.ai and in the search bars
of Facebook, Instagram, WhatsApp and Messenger since April 2026. The Model
API serves the same model family with the OpenAI-style Responses API
(`api.meta.ai/v1/responses`) and a built-in `web_search` tool whose answers
carry `url_citation` annotations, so the OpenAI parser reads them unchanged.

The search is offered, not forced: the Meta AI app decides for itself when to
search, and `tool_choice` support on this API is undocumented. Like Claude
and Gemini, the measured answer is therefore already what users get.

What this can't see: the app can also search Instagram, Threads and Facebook
posts and product catalogs, and the Muse shopping agent acts inside WhatsApp.
Neither is reachable through the API, so this measures the model with web
search, not the app.
"""

import asyncio
import time
from typing import Any

import httpx

from engine.retrievers.openai_api import (
    LOCATION_REJECT_STATUS,
    RETRYABLE_STATUS,
    BilledFailure,
    ParsedResponse,
    RetrievalOutcome,
    _error_message,
    _retry_after,
    country_code,
    parse_responses_payload,
    retry_if_truncated,
    search_tool,
    should_retry_transport,
)

META_RESPONSES_URL = "https://api.meta.ai/v1/responses"
ADAPTER_VERSION = "meta-responses-v1"
# Same cap as the other API engines, for the same reason (bounded cost,
# consumer-length answers, comparable across engines). The first-attempt cap:
# a cut-off answer is asked once more with double.
ANSWER_MAX_TOKENS = 1200
# Muse Spark always reasons (no "none"), the API defaults to medium or higher,
# and reasoning tokens come out of max_output_tokens before any answer text.
# Unpinned, a 1,200-token cap can end in a cut-off or empty answer. Low also
# matches the app, whose default Instant mode is the fast, light one; Thinking
# is opt-in. Same pin as the OpenAI adapter (DECISIONS M53).
REASONING_EFFORT = "low"


def parse_meta_payload(payload: dict[str, Any]) -> ParsedResponse:
    """Pure parser over a Responses API body from Meta; fixture-tested."""
    parsed = parse_responses_payload(payload)
    if not parsed.web_search_calls and parsed.citations:
        # A cited answer searched, whether or not the body lists the search
        # step. Counting it keeps "searched the web" and the search fee honest.
        parsed.web_search_calls = 1
    return parsed


def build_request_body(
    persona_prompt: str, query_text: str, *, model: str, web_search: bool = True,
    country: str = "", cap_scale: int = 1,
) -> dict[str, Any]:
    body: dict[str, Any] = {
        "model": model,
        "input": query_text,
        # Reasoning comes out of this cap too, so the retry doubles both.
        "max_output_tokens": ANSWER_MAX_TOKENS * cap_scale,
        "reasoning": {"effort": REASONING_EFFORT},
    }
    if persona_prompt.strip():
        body["instructions"] = persona_prompt.strip()
    if web_search:
        # The location uses the OpenAI tool's shape, which this API mirrors;
        # Meta does not document the field, so `retrieve` resends without it
        # on a rejection.
        body["tools"] = [search_tool(country)]
    return body


async def _retrieve_once(
    persona_prompt: str, query_text: str, *, api_key: str, model: str, web_search: bool,
    timeout_s: float, max_attempts: int, country: str, cap_scale: int,
) -> RetrievalOutcome:
    body = build_request_body(persona_prompt, query_text, model=model, web_search=web_search,
                              country=country, cap_scale=cap_scale)
    no_location = ""
    headers = {"Authorization": f"Bearer {api_key}"}
    started = time.monotonic()
    async with httpx.AsyncClient(timeout=timeout_s) as client:
        attempt = 0
        while True:
            attempt += 1
            try:
                resp = await client.post(META_RESPONSES_URL, json=body, headers=headers)
            except httpx.TransportError as exc:
                if should_retry_transport(exc, attempt, max_attempts):
                    await asyncio.sleep(2**attempt)
                    continue
                raise
            if resp.status_code in RETRYABLE_STATUS and attempt < max_attempts:
                await asyncio.sleep(_retry_after(resp) or 2**attempt)
                continue
            if (web_search and not no_location and country_code(country)
                    and resp.status_code in LOCATION_REJECT_STATUS):
                no_location = f"{resp.status_code}: {_error_message(resp)[:160]}"
                body = build_request_body(persona_prompt, query_text, model=model,
                                          web_search=web_search, cap_scale=cap_scale)
                attempt -= 1  # the resend is not one of the transient retries
                continue
            if resp.status_code >= 400:
                raise httpx.HTTPStatusError(
                    f"Meta {resp.status_code}: {_error_message(resp)}",
                    request=resp.request, response=resp,
                )
            try:
                payload = resp.json()
            except ValueError:
                if attempt < max_attempts:
                    await asyncio.sleep(2**attempt)
                    continue
                raise
            if no_location:
                payload["_everpresent_no_user_location"] = no_location
            parsed = parse_meta_payload(payload)
            if not parsed.text:
                # No answer text is an error, never an answer that "doesn't
                # mention the brand".
                reason = (payload.get("incomplete_details") or {}).get("reason") \
                    or payload.get("status") or "unknown"
                raise BilledFailure(f"Meta returned no answer text ({reason})", parsed)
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
    """One measured answer. The search tool is offered and the model decides;
    `country` (ISO two-letter) is the user's location for the search."""
    return await retry_if_truncated(lambda scale: _retrieve_once(
        persona_prompt, query_text, api_key=api_key, model=model, web_search=web_search,
        timeout_s=timeout_s, max_attempts=max_attempts, country=country, cap_scale=scale,
    ))
