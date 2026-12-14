"""Answer providers: a deterministic mock and the Anthropic Messages API.

One call per answer, one specialist, no tools. The model must reply with JSON
matching ANSWER_SCHEMA; the reply is validated and normalised before anyone
sees it. A malformed reply is an error, never rendered.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from typing import Literal, Protocol

from pydantic import BaseModel, Field, ValidationError

SUMMARY_WORD_LIMIT = 50

ANSWER_SCHEMA: dict = {
    "type": "object",
    "properties": {
        "summary": {"type": "string"},
        "details": {"type": "string"},
        "data_gaps": {"type": "array", "items": {"type": "string"}},
        "snapshot_date": {"type": ["string", "null"]},
        "action_status": {"type": "string", "enum": ["advice_only", "draft"]},
    },
    "required": ["summary", "details", "data_gaps", "snapshot_date", "action_status"],
    "additionalProperties": False,
}

NO_DATA_GAP = "No account data connected"


class Answer(BaseModel):
    summary: str = Field(min_length=1, max_length=1200)
    details: str = Field(default="", max_length=12000)
    data_gaps: list[str] = Field(default_factory=list, max_length=12)
    snapshot_date: str | None = None
    action_status: Literal["advice_only", "draft"] = "advice_only"


class ProviderError(Exception):
    """`code` is a job error code (see errors.JOB_ERROR_TEXT)."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


@dataclass
class Exchange:
    user: str
    assistant: str


@dataclass
class LLMRequest:
    job_id: str
    agent_id: str
    agent_name: str
    system: str
    history: list[Exchange]
    user_text: str
    files: list[str] = field(default_factory=list)


class LLM(Protocol):
    name: str
    model: str | None

    def complete(self, req: LLMRequest) -> str: ...


# --- validation ------------------------------------------------------------

_SENTENCE_END = re.compile(r"(?<=[.!?])\s+")


def _no_em_dash(s: str) -> str:
    s = re.sub(r"\s*—\s*", ", ", s)
    return s.replace("―", ", ")


def _cap_summary(summary: str, details: str) -> tuple[str, str]:
    words = summary.split()
    if len(words) <= SUMMARY_WORD_LIMIT:
        return summary, details
    kept: list[str] = []
    rest: list[str] = []
    for sentence in _SENTENCE_END.split(summary):
        if not rest and len(" ".join([*kept, sentence]).split()) <= SUMMARY_WORD_LIMIT:
            kept.append(sentence)
        else:
            rest.append(sentence)
    if not kept:  # one very long sentence: cut on a word boundary
        kept = [" ".join(words[:SUMMARY_WORD_LIMIT]) + "…"]
        rest = [" ".join(words[SUMMARY_WORD_LIMIT:])]
    overflow = " ".join(rest).strip()
    details = f"{overflow}\n\n{details}".strip() if overflow else details
    return " ".join(kept).strip(), details


def parse_answer(raw: str, data_connected: bool = False) -> Answer:
    """Validate a provider reply and apply house style. Raises ProviderError."""
    text = raw.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*|\s*```$", "", text)
    try:
        obj = json.loads(text)
        answer = Answer.model_validate(obj)
    except (json.JSONDecodeError, ValidationError) as exc:
        raise ProviderError("provider_malformed") from exc
    summary = _no_em_dash(answer.summary.strip())
    details = _no_em_dash(answer.details.strip())
    summary, details = _cap_summary(summary, details)
    gaps = [_no_em_dash(g.strip()) for g in answer.data_gaps if g.strip()]
    if not data_connected and NO_DATA_GAP not in gaps:
        gaps.insert(0, NO_DATA_GAP)
    return Answer(
        summary=summary,
        details=details,
        data_gaps=gaps,
        snapshot_date=answer.snapshot_date,
        action_status=answer.action_status,
    )


# --- prompt ------------------------------------------------------------------

HOUSE_RULES = """\
You are answering on Neil's Apple Watch. He reads silently, on a small screen.

Output: JSON only, matching the schema you were given.
- summary: one sentence that leads with your recommendation. 50 words or fewer.
- details: the supporting steps or reasoning, plain text, short paragraphs or
  numbered lines. Keep it readable on a watch.
- data_gaps: every piece of data you would need but do not have.
- snapshot_date: the date of any data snapshot you referenced, else null.
- action_status: "advice_only", or "draft" if you produced a draft for Neil.

Rules:
- Use the Dojo voice: plain language, Canadian spelling, recommendation first.
- Never use em dashes.
- You have no tools and no connected data in this release. Never state or
  imply current figures for any account, never simulate an investigation, and
  never claim another agent reviewed anything. If asked for current
  performance, say exactly which data is missing.
- Advice and drafts only. Nothing you say makes a live change. A spoken "go"
  does not authorise anything.
- If asked for an independent review by another agent, say it has not run.
- Keep this workspace's clients separate; never bring in other clients.
"""


def build_system(dojo_text: list[tuple[str, str]], agent_name: str, demo: bool) -> str:
    parts = [HOUSE_RULES, f"You are {agent_name}. You lead this answer alone."]
    if demo:
        parts.append("These are synthetic demo profiles. Use only synthetic examples.")
    for name, body in dojo_text:
        parts.append(f'<dojo_file name="{name}">\n{body}\n</dojo_file>')
    return "\n\n".join(parts)


# --- providers -------------------------------------------------------------


class MockLLM:
    """Deterministic, free and offline. Every reply is labelled as a mock."""

    name = "mock"
    model: str | None = None

    def __init__(self) -> None:
        self.requests: list[LLMRequest] = []
        self.script: list[str | Exception] = []  # tests push raw replies or errors

    def complete(self, req: LLMRequest) -> str:
        self.requests.append(req)
        if self.script:
            item = self.script.pop(0)
            if isinstance(item, Exception):
                raise item
            return item
        return json.dumps(self._answer(req))

    def _answer(self, req: LLMRequest) -> dict:
        text = req.user_text.lower()
        if req.history and ("which" in text and "first" in text):
            prior = req.history[-1].assistant
            first = "the first check" if "tracking" not in prior.lower() else "tracking"
            return {
                "summary": f"Start with {first}, because every other check depends on it.",
                "details": "If tracking changed, the cost per lead jump may not be real. "
                "Confirm that before you look at spend or bids. (Demo reply, same thread: "
                f"{len(req.history)} earlier exchange(s).)",
                "data_gaps": [NO_DATA_GAP],
                "snapshot_date": None,
                "action_status": "advice_only",
            }
        if "cost per lead" in text or "cpl" in text:
            return {
                "summary": "Check whether lead tracking changed before you adjust spend.",
                "details": "1. Compare recorded leads with CRM submissions over the same dates.\n"
                "2. Check spend and campaign mix for a shift toward pricier audiences.\n"
                "3. Look for landing page or form changes that cut conversion.\n"
                "(Demo reply. No account was looked at.)",
                "data_gaps": [NO_DATA_GAP],
                "snapshot_date": None,
                "action_status": "advice_only",
            }
        return {
            "summary": f"{req.agent_name} can help with that once the right data is connected.",
            "details": "This is a demo reply from the mock provider. Nothing was sent to Claude.",
            "data_gaps": [NO_DATA_GAP],
            "snapshot_date": None,
            "action_status": "advice_only",
        }


class AnthropicLLM:
    """Claude via the Messages API. The key stays on the Mac (environment or
    `ant auth login`). No tools are sent, ever, in this release."""

    name = "anthropic"

    def __init__(
        self,
        model: str,
        effort: str = "medium",
        max_tokens: int = 4000,
        timeout: float = 90.0,
        fallbacks: bool = True,
        client: object | None = None,
    ):
        self.model = model
        self.effort = effort
        self.max_tokens = max_tokens
        self.fallbacks = fallbacks
        if client is None:
            import anthropic

            # No automatic retries: an ambiguous failure must surface as
            # "Couldn't confirm completion", never as a silent second paid call.
            client = anthropic.Anthropic(timeout=timeout, max_retries=0)
        self.client = client

    def params(self, req: LLMRequest) -> dict:
        messages: list[dict] = []
        for ex in req.history:
            messages.append({"role": "user", "content": ex.user})
            messages.append({"role": "assistant", "content": ex.assistant})
        messages.append({"role": "user", "content": req.user_text})
        params: dict = {
            "model": self.model,
            "max_tokens": self.max_tokens,
            "system": [
                {"type": "text", "text": req.system, "cache_control": {"type": "ephemeral"}}
            ],
            "messages": messages,
            "output_config": {
                "effort": self.effort,
                "format": {"type": "json_schema", "schema": ANSWER_SCHEMA},
            },
            "metadata": {"user_id": "shell-watch"},
        }
        if self.fallbacks:
            params["betas"] = ["server-side-fallback-2026-07-01"]
            params["fallbacks"] = "default"
        return params

    def complete(self, req: LLMRequest) -> str:
        import anthropic

        params = self.params(req)
        assert "tools" not in params  # no live writes, no tools: first release
        try:
            if self.fallbacks:
                resp = self.client.beta.messages.create(**params)  # type: ignore[attr-defined]
            else:
                resp = self.client.messages.create(**params)  # type: ignore[attr-defined]
        except (anthropic.APITimeoutError, anthropic.APIConnectionError) as exc:
            # The request may or may not have completed upstream.
            raise ProviderError("unconfirmed") from exc
        except (anthropic.RateLimitError, anthropic.InternalServerError) as exc:
            raise ProviderError("provider_unavailable") from exc
        except anthropic.APIStatusError as exc:
            if exc.status_code >= 500:
                raise ProviderError("unconfirmed") from exc
            raise ProviderError("provider_rejected") from exc
        if resp.stop_reason == "refusal":
            raise ProviderError("provider_refused")
        if resp.stop_reason == "max_tokens":
            raise ProviderError("provider_malformed")
        text = "".join(b.text for b in resp.content if getattr(b, "type", None) == "text")
        if not text:
            raise ProviderError("provider_malformed")
        return text
