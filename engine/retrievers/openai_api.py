"""Mode A retriever: OpenAI Responses API with the web_search tool (§6.1).

The persona's prompt_text is the system prompt ("instructions"), the query is
the user turn — one call per (query × persona). Citations are read from
response.output[i].content[j].annotations. v1 saw no top-level `sources`
attribute; §AEO-plan M6 reads one defensively in case newer API versions
expose the fuller consulted-source list, and no-ops when it's absent.

This is a *measured surface*, not a utility LLM call: it exists because
clients want visibility on it, and it deliberately bypasses engine/llm's
allowlist router, which governs only the platform's own extraction models.
"""

import asyncio
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlparse

import httpx

OPENAI_RESPONSES_URL = "https://api.openai.com/v1/responses"
# 529 is Anthropic's "overloaded"; common under load, always transient.
RETRYABLE_STATUS = {429, 500, 502, 503, 504, 529}


class BilledFailure(RuntimeError):
    """The provider answered (HTTP 200, usage metered) but the answer can't be
    used: no text, or a run reported failed. The call was still paid for, so
    the parsed usage rides along and the dispatcher books its cost. Without
    this a paid call counted as $0 and the spend cap never saw it."""

    def __init__(self, message: str, parsed: "ParsedResponse") -> None:
        super().__init__(message)
        self.parsed = parsed


def should_retry_transport(exc: Exception, attempt: int, max_attempts: int) -> bool:
    """Whether to retry after a transport error. A connection that never got
    through is free to retry. A READ timeout is different: the request was
    sent, the provider may still finish and bill it, and every retry can be
    billed again, so it gets one retry, not the full ladder."""
    if attempt >= max_attempts:
        return False
    if isinstance(exc, (httpx.ReadTimeout, httpx.WriteTimeout)):
        return attempt < 2
    return True


class OpenAIQuotaError(RuntimeError):
    """The OpenAI account has no credits left (429 insufficient_quota)."""


def _error_body(resp: httpx.Response) -> dict:
    try:
        err = resp.json().get("error")
    except ValueError:
        return {}
    return err if isinstance(err, dict) else {}


def _error_code(resp: httpx.Response) -> str:
    return str(_error_body(resp).get("code") or _error_body(resp).get("type") or "")


def _error_message(resp: httpx.Response) -> str:
    err = _error_body(resp)
    code = err.get("code") or err.get("type") or ""
    msg = str(err.get("message") or resp.text[:200] or resp.reason_phrase)
    return f"{msg} ({code})" if code else msg


def _retry_after(resp: httpx.Response) -> float | None:
    """Seconds the provider asked us to wait, capped so a check stays short."""
    try:
        return min(float(resp.headers.get("retry-after", "")), 20.0)
    except ValueError:
        return None


@dataclass
class ParsedCitation:
    url: str
    title: str = ""
    # The exact snippet the engine quoted from this source (§AEO-plan M6).
    # Claude exposes it (≤150 chars); other surfaces usually leave it empty.
    cited_text: str = ""
    # The real source domain when `url` is a redirect that hides it (Gemini
    # grounding links point at vertexaisearch.cloud.google.com).
    source_domain: str = ""

    @property
    def domain(self) -> str:
        if self.source_domain:
            return self.source_domain.lower().removeprefix("www.")
        # hostname (not netloc): lowercase, no port, no user:pass@.
        return (urlparse(self.url).hostname or "").lower().removeprefix("www.")


@dataclass
class ParsedResponse:
    text: str
    citations: list[ParsedCitation] = field(default_factory=list)
    web_search_calls: int = 0
    input_tokens: int = 0
    output_tokens: int = 0
    model: str = ""
    # The sub-queries the engine actually issued on the way to this answer
    # (§AEO-plan M1 — query fan-out). Exposed by Gemini (webSearchQueries) and,
    # where present, OpenAI web_search_call actions. Empty when the surface
    # doesn't reveal it.
    fanout_queries: list[str] = field(default_factory=list)
    # Sources the engine consulted but did NOT cite in the answer (§AEO-plan
    # M6). A domain the engines read but skipped is competitive intel. Kept
    # separate from `citations` so citation counts stay clean.
    consulted_sources: list[ParsedCitation] = field(default_factory=list)
    # The answer stopped at the length cap, so it is cut off part-way. A brand
    # named lower down a list would read as "not named"; recorded so the share
    # of cut-off answers can be seen and, if it matters, acted on.
    truncated: bool = False
    # What an earlier attempt at this same call used, when its answer was
    # replaced (the cut-off retry). It was billed, so the dispatcher prices
    # it; it is kept apart so the counts above still describe this answer.
    extra_input_tokens: int = 0
    extra_output_tokens: int = 0
    extra_web_search_calls: int = 0


def responses_truncated(payload: dict[str, Any]) -> bool:
    """A Responses-style body (OpenAI, Meta, Perplexity's Agent API) that ran
    out of output budget."""
    reason = str((payload.get("incomplete_details") or {}).get("reason") or "")
    return payload.get("status") == "incomplete" and "max" in reason and "token" in reason


@dataclass
class RetrievalOutcome:
    payload: dict[str, Any]  # full raw Responses API body
    parsed: ParsedResponse
    latency_ms: int


def billed_attempts(parsed: ParsedResponse) -> list[tuple[int, int, int]]:
    """(input tokens, output tokens, web searches) for every provider call
    behind this answer: the one that produced it and, after a cut-off retry,
    the one it replaced. Price each and add them up."""
    attempts = [(parsed.input_tokens, parsed.output_tokens, parsed.web_search_calls)]
    if parsed.extra_input_tokens or parsed.extra_output_tokens or parsed.extra_web_search_calls:
        attempts.append((parsed.extra_input_tokens, parsed.extra_output_tokens,
                         parsed.extra_web_search_calls))
    return attempts


def _carry_usage(kept: ParsedResponse, dropped: ParsedResponse) -> None:
    kept.extra_input_tokens += dropped.input_tokens + dropped.extra_input_tokens
    kept.extra_output_tokens += dropped.output_tokens + dropped.extra_output_tokens
    kept.extra_web_search_calls += dropped.web_search_calls + dropped.extra_web_search_calls


# A cut-off answer is asked again once with this many times the output cap.
TRUNCATION_RETRY_SCALE = 2


async def retry_if_truncated(
    attempt: Callable[[int], Awaitable[RetrievalOutcome]],
) -> RetrievalOutcome:
    """Run `attempt(1)`; if the answer hit the length cap, run `attempt(2)`
    (double the cap) once and keep the complete answer, or the longer of two
    cut-off ones. A brand named low in a list is lost when the list is cut,
    so a cut-off answer under-counts. Both calls are billed: the usage of the
    one not kept rides on the returned answer (`extra_*`).

    A first attempt that ran out of budget before any text (a BilledFailure
    marked truncated) is retried the same way. If the retry fails, the first
    answer stands; nothing is lost by having tried."""
    try:
        first = await attempt(1)
    except BilledFailure as exc:
        if not exc.parsed.truncated:
            raise
        try:
            second = await attempt(TRUNCATION_RETRY_SCALE)
        except BilledFailure as exc2:
            _carry_usage(exc2.parsed, exc.parsed)
            raise
        except Exception:  # noqa: BLE001 — keep the failure that was billed
            raise exc from None
        _carry_usage(second.parsed, exc.parsed)
        second.payload["_everpresent_truncation_retry"] = "first attempt had no text"
        return second
    if not first.parsed.truncated:
        return first
    try:
        second = await attempt(TRUNCATION_RETRY_SCALE)
    except BilledFailure as exc:
        _carry_usage(first.parsed, exc.parsed)
        first.payload["_everpresent_truncation_retry"] = f"retry failed: {exc}"[:200]
        return first
    except Exception as exc:  # noqa: BLE001 — the first answer is still an answer
        first.payload["_everpresent_truncation_retry"] = (
            f"retry failed: {type(exc).__name__}: {exc}"[:200])
        return first
    if not second.parsed.truncated or len(second.parsed.text) >= len(first.parsed.text):
        kept, dropped = second, first
    else:
        kept, dropped = first, second
    _carry_usage(kept.parsed, dropped.parsed)
    kept.payload["_everpresent_truncation_retry"] = (
        "complete on retry" if not kept.parsed.truncated else "still cut off on retry")
    kept.latency_ms = first.latency_ms + second.latency_ms
    return kept


def country_code(country: str) -> str:
    """An ISO-3166 two-letter code in upper case, or "" when the value isn't
    one (nothing is sent rather than a guess)."""
    code = (country or "").strip().upper()
    return code if len(code) == 2 and code.isascii() and code.isalpha() else ""


# Statuses a provider answers with when it rejects a request field.
LOCATION_REJECT_STATUS = {400, 422}


def search_tool(country: str = "") -> dict[str, Any]:
    """The Responses-style web_search tool (OpenAI, Meta, Perplexity's Agent
    API), with the user's country when one is given."""
    tool: dict[str, Any] = {"type": "web_search"}
    code = country_code(country)
    if code:
        tool["user_location"] = {"type": "approximate", "country": code}
    return tool


def parse_responses_payload(payload: dict[str, Any]) -> ParsedResponse:
    """Pure parser over a Responses API body; fixture-tested, never network."""
    texts: list[str] = []
    citations: list[ParsedCitation] = []
    cited_seen: set[str] = set()
    fanout_queries: list[str] = []
    web_search_calls = 0
    for item in payload.get("output") or []:
        item_type = item.get("type")
        if item_type == "web_search_call":
            web_search_calls += 1
            # The Responses API carries the issued query on the search action;
            # newer models can batch several searches into one call (`queries`).
            action = item.get("action") or {}
            for query in [action.get("query"), *(action.get("queries") or [])]:
                if isinstance(query, str) and query.strip() and query not in fanout_queries:
                    fanout_queries.append(query)
            continue
        if item_type != "message":
            continue
        for content in item.get("content") or []:
            if content.get("type") != "output_text":
                continue
            texts.append(content.get("text", ""))
            for annotation in content.get("annotations") or []:
                url = annotation.get("url")
                # Dedupe by URL, matching claude/gemini/perplexity — a source
                # referenced in several sentences must not inflate citation_count
                # (and citation_rate) for this surface alone (§audit low).
                if annotation.get("type") == "url_citation" and url and url not in cited_seen:
                    cited_seen.add(url)
                    citations.append(
                        ParsedCitation(url=url, title=annotation.get("title", ""))
                    )
    # Consulted-but-not-cited: the Responses API may return a fuller `sources`
    # list than the visible url_citations (§AEO-plan M6). Read it defensively —
    # absent on many responses — and exclude anything already cited.
    cited_urls = {c.url for c in citations}
    consulted: list[ParsedCitation] = []
    consulted_seen: set[str] = set()
    for src in payload.get("sources", []) or []:
        url = src.get("url") if isinstance(src, dict) else None
        if url and url not in cited_urls and url not in consulted_seen:
            consulted_seen.add(url)
            consulted.append(ParsedCitation(url=url, title=src.get("title", "")))

    usage = payload.get("usage") or {}
    return ParsedResponse(
        text="\n\n".join(t for t in texts if t),
        citations=citations,
        web_search_calls=web_search_calls,
        input_tokens=usage.get("input_tokens", 0),
        output_tokens=usage.get("output_tokens", 0),
        model=payload.get("model", ""),
        fanout_queries=fanout_queries,
        consulted_sources=consulted,
        truncated=responses_truncated(payload),
    )


# Consumer answers run a few hundred tokens; reasoning models bill their
# thinking as output. Capping output (and pinning low reasoning effort on the
# GPT-5 and GPT-6 families) bounds cost. Low effort is also our reading of
# the app's default, which favours fast replies. A methodology constant, not
# deployment config: comparability across runs requires every tenant to be
# measured the same way. This is the first-attempt cap: an answer that hits
# it is asked once more with double (retry_if_truncated).
ANSWER_MAX_TOKENS = 1200
# Model families that take `reasoning.effort`. Left to its default, a GPT-6
# model can spend the whole output budget thinking and return no answer.
REASONING_MODEL_PREFIXES = ("gpt-5", "gpt-6")


def build_request_body(
    persona_prompt: str, query_text: str, *, model: str, web_search: bool = True,
    force_search: bool = False, country: str = "", cap_scale: int = 1,
) -> dict[str, Any]:
    body: dict[str, Any] = {
        "model": model,
        "input": query_text,
        # Reasoning shares this cap, so doubling it doubles the room for both.
        "max_output_tokens": ANSWER_MAX_TOKENS * cap_scale,
    }
    if persona_prompt.strip():  # the generic baseline sends no instructions
        body["instructions"] = persona_prompt.strip()
    if model.startswith(REASONING_MODEL_PREFIXES):
        body["reasoning"] = {"effort": "low"}
    if web_search:
        # The search-DISABLED variant of the same call is the other half of
        # the dual-query diff the classifier consumes.
        body["tools"] = [search_tool(country)]
        if force_search:
            # The forced-search diagnostic only. Given just the tool, the
            # model often answers from training and never searches, which is
            # also what a user gets, so the measured answer leaves the choice
            # to the model (`auto`). Forcing it answers a different question:
            # when a search does happen, is the brand named and cited?
            body["tool_choice"] = {"type": "web_search"}
    return body


def _rejected_location(resp: httpx.Response, country: str) -> bool:
    """A 400/422 on a request that carried a user location. The field's shape
    is not verified against the live API, so the call is tried once more
    without it before the error is believed."""
    return bool(country_code(country)) and resp.status_code in LOCATION_REJECT_STATUS


async def _retrieve_once(
    persona_prompt: str, query_text: str, *, api_key: str, model: str, web_search: bool,
    force_search: bool, timeout_s: float, max_attempts: int, country: str, cap_scale: int,
) -> RetrievalOutcome:
    body = build_request_body(
        persona_prompt, query_text, model=model, web_search=web_search,
        force_search=force_search, country=country, cap_scale=cap_scale,
    )
    headers = {"Authorization": f"Bearer {api_key}"}
    started = time.monotonic()
    no_location = ""
    async with httpx.AsyncClient(timeout=timeout_s) as client:
        attempt = 0
        while True:
            attempt += 1
            try:
                resp = await client.post(OPENAI_RESPONSES_URL, json=body, headers=headers)
            except httpx.TransportError as exc:
                # Dropped connection / timeout: retry like a 5xx.
                if should_retry_transport(exc, attempt, max_attempts):
                    await asyncio.sleep(2**attempt)
                    continue
                raise
            if resp.status_code == 429 and _error_code(resp) == "insufficient_quota":
                # Same status as a rate limit, but retrying can't help: the
                # account has no credits left.
                raise OpenAIQuotaError(
                    "OpenAI says the account is out of credits (insufficient_quota). "
                    "Add credits or raise the monthly budget at "
                    "platform.openai.com/settings/organization/billing."
                )
            if resp.status_code in RETRYABLE_STATUS and attempt < max_attempts:
                await asyncio.sleep(_retry_after(resp) or 2**attempt)
                continue
            if web_search and not no_location and _rejected_location(resp, country):
                no_location = f"{resp.status_code}: {_error_message(resp)[:160]}"
                body = build_request_body(
                    persona_prompt, query_text, model=model, web_search=web_search,
                    force_search=force_search, cap_scale=cap_scale,
                )
                attempt -= 1  # the resend is not one of the transient retries
                continue
            if resp.status_code >= 400:
                raise httpx.HTTPStatusError(
                    f"OpenAI {resp.status_code}: {_error_message(resp)}",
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
            if payload.get("status") == "incomplete" and not parse_responses_payload(payload).text:
                # Ran out of output budget before any answer text: an error,
                # not an answer that "doesn't mention the brand".
                reason = (payload.get("incomplete_details") or {}).get("reason", "unknown")
                raise BilledFailure(
                    f"OpenAI response incomplete with no text ({reason})",
                    parse_responses_payload(payload),
                )
            return RetrievalOutcome(
                payload=payload,
                parsed=parse_responses_payload(payload),
                latency_ms=int((time.monotonic() - started) * 1000),
            )


async def retrieve(
    persona_prompt: str,
    query_text: str,
    *,
    api_key: str,
    model: str,
    web_search: bool = True,
    force_search: bool = False,
    timeout_s: float = 90.0,
    max_attempts: int = 3,
    country: str = "",
) -> RetrievalOutcome:
    """One measured answer. `force_search` is for the forced-search diagnostic
    only; `country` (ISO two-letter) tells the search tool where the user is,
    and nothing is sent when it is empty."""
    return await retry_if_truncated(lambda scale: _retrieve_once(
        persona_prompt, query_text, api_key=api_key, model=model, web_search=web_search,
        force_search=force_search, timeout_s=timeout_s, max_attempts=max_attempts,
        country=country, cap_scale=scale,
    ))
