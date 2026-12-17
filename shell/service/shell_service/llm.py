"""Answer providers: a deterministic mock, the Anthropic Messages API, and
Claude Code on the Mac (read-only tools through Neil's claude.ai connectors).

One call per answer, one specialist. The API provider sends no tools. The model must reply with JSON
matching ANSWER_SCHEMA; the reply is validated and normalised before anyone
sees it. A malformed reply is an error, never rendered.
"""

from __future__ import annotations

import json
import logging
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from types import SimpleNamespace
from typing import Literal, Protocol

from pydantic import BaseModel, Field, ValidationError

log = logging.getLogger("shell")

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
    cwd: Path | None = None  # the workspace's Dojo folder (claude_code runs there)
    on_progress: Callable[[str], None] | None = None  # live status while working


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
  numbered lines. 150 words or fewer, so it reads well on a watch and arrives
  fast. Go longer only when Neil asks for more detail or for a draft.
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
- A file named NOW.md (or another shared notes file) is Neil's own written
  notes on what is live. Use it to answer questions about his projects and
  clients. Say the point comes from his notes, give the date the notes state
  (as snapshot_date), and treat any figure in them as of that date, not live.
  If the notes don't cover the question, say so rather than guess.
- Advice and drafts only. Nothing you say makes a live change. A spoken "go"
  does not authorise anything.
- If asked for an independent review by another agent, say it has not run.
- Keep this workspace's clients separate; never bring in other clients.
"""


# With the claude_code provider the agent runs in Claude Code on Neil's Mac,
# with his claude.ai connectors and a hook that blocks anything but lookups.
TOOL_RULES = """\
Tools: you are running in Claude Code on Neil's Mac with read-only access to
his connected tools (for example Asana, Gmail, Calendar, Drive, Granola, ad
data) and the Dojo folder. Use them to check facts before you answer. Prefer
one or two targeted lookups; the answer goes to a watch, so be quick.
- Say what you looked at ("Asana, Botnia project") and give dates for figures.
- You cannot make changes: tools that send, edit, delete, move or run are
  blocked. If something should be done, say exactly what, as a draft for Neil.
- Never claim you did something you did not. If a lookup fails or is blocked,
  say so and list it in data_gaps.
- Reply with the JSON object only, no other text.
"""


def build_system(
    dojo_text: list[tuple[str, str]], agent_name: str, demo: bool, tools: bool = False
) -> str:
    rules = HOUSE_RULES
    if tools:
        rules = rules.replace(
            "- You have no tools and no connected data in this release.",
            "- You have read-only tools (below), no others.",
        )
        rules += "\n" + TOOL_RULES
    parts = [rules, f"You are {agent_name}. You lead this answer alone."]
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
        cache_ttl: str = "1h",
    ):
        self.model = model
        self.effort = effort
        self.max_tokens = max_tokens
        self.fallbacks = fallbacks
        # Watch questions usually arrive more than 5 minutes apart, so the
        # default cache would mostly have expired. "1h" keeps each agent's
        # files cached between questions; "5m" is the API default.
        self.cache_ttl = cache_ttl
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
                {"type": "text", "text": req.system, "cache_control": self._cache_control()}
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

    def _cache_control(self) -> dict:
        if self.cache_ttl == "5m":
            return {"type": "ephemeral"}
        return {"type": "ephemeral", "ttl": self.cache_ttl}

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
            if exc.status_code in (401, 403):
                raise ProviderError("provider_auth") from exc
            if exc.status_code == 402:
                raise ProviderError("provider_billing") from exc
            raise ProviderError("provider_rejected") from exc
        except TypeError as exc:
            # The SDK raises this at call time when no key or sign-in exists.
            if "authentication" in str(exc).lower():
                raise ProviderError("provider_auth") from exc
            raise
        _log_usage(req.job_id, getattr(resp, "usage", None))
        if resp.stop_reason == "refusal":
            raise ProviderError("provider_refused")
        if resp.stop_reason == "max_tokens":
            raise ProviderError("provider_malformed")
        text = "".join(b.text for b in resp.content if getattr(b, "type", None) == "text")
        if not text:
            raise ProviderError("provider_malformed")
        return text


def _log_usage(job_id: str, usage: object | None) -> None:
    """Token counts only: shows whether the agent's files came from the cache."""
    if usage is None:
        return

    def n(name: str) -> int:
        value = getattr(usage, name, 0)
        return value if isinstance(value, int) else 0

    log.info(
        "job=%s event=llm_usage input=%d cache_read=%d cache_write=%d output=%d",
        job_id,
        n("input_tokens"),
        n("cache_read_input_tokens"),
        n("cache_creation_input_tokens"),
        n("output_tokens"),
    )


class ClaudeCodeLLM:
    """Runs the agent in Claude Code (`claude -p`) on this Mac.

    Claude Code signed in with Neil's claude.ai account brings his claude.ai
    connectors. Any API key in the environment would switch that off, so it is
    removed for the child process. A PreToolUse hook (hooks/readonly.py) allows
    lookups only. Each call starts fresh; the thread history is in the prompt.
    """

    name = "claude_code"
    has_tools = True

    def __init__(
        self,
        model: str = "claude-opus-5-5",
        timeout: float = 240.0,
        claude_bin: str | None = None,
        cwd: Path | None = None,
        max_turns: int = 12,
        runner=None,
        effort: str = "medium",
    ):
        self.effort = effort
        self.model = model
        self.timeout = timeout
        self.claude_bin = claude_bin
        self.cwd = cwd
        self.max_turns = max_turns
        self.runner = runner or stream_run

    def find_claude(self) -> str | None:
        if self.claude_bin:
            return self.claude_bin
        found = shutil.which("claude")
        if found:
            return found
        for p in ("~/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"):
            q = Path(p).expanduser()
            if q.exists():
                return str(q)
        return None

    def command(self, binary: str, req: LLMRequest) -> list[str]:
        hook = f"{shlex.quote(sys.executable)} -m shell_service.hooks.readonly"
        settings = {
            "hooks": {
                "PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": hook}]}]
            }
        }
        return [
            binary,
            "-p",
            self.prompt(req),
            "--output-format",
            "stream-json",
            "--json-schema",
            json.dumps(ANSWER_SCHEMA),
            "--append-system-prompt",
            req.system,
            "--permission-mode",
            "dontAsk",
            "--settings",
            json.dumps(settings),
            "--max-turns",
            str(self.max_turns),
            "--model",
            self.model,
            "--effort",
            self.effort,
            "--no-session-persistence",
            # Speed: skip what Shell never uses, and stream so the watch can show progress.
            "--disable-slash-commands",
            "--exclude-dynamic-system-prompt-sections",
            "--verbose",
        ]

    @staticmethod
    def prompt(req: LLMRequest) -> str:
        lines = []
        if req.history:
            lines.append("Earlier in this conversation:")
            for ex in req.history:
                lines += [f"Neil: {ex.user}", f"{req.agent_name}: {ex.assistant}", ""]
            lines.append("Now:")
        lines.append(req.user_text)
        return "\n".join(lines)

    @staticmethod
    def env() -> dict[str, str]:
        env = dict(os.environ)
        # Any of these makes Claude Code skip the claude.ai login and its connectors.
        for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"):
            env.pop(k, None)
        env["PYTHONPATH"] = str(Path(__file__).resolve().parent.parent)  # for the hook
        return env

    def complete(self, req: LLMRequest) -> str:
        binary = self.find_claude()
        if not binary:
            raise ProviderError("agent_app_missing")
        t = time.monotonic()
        last: dict = {}
        said: list[str] = []

        def on_line(line: str) -> None:
            nonlocal last
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                return
            if not isinstance(event, dict):
                return
            if event.get("type") == "result":
                last = event
                return
            label = progress_label(event)
            if label and req.on_progress and (not said or said[-1] != label):
                said.append(label)
                try:
                    req.on_progress(label)
                except Exception:  # progress is cosmetic; never fail the answer for it
                    log.warning("job=%s event=progress_failed", req.job_id)

        try:
            done = self.runner(
                self.command(binary, req),
                cwd=str(req.cwd or self.cwd) if (req.cwd or self.cwd) else None,
                env=self.env(),
                timeout=self.timeout,
                on_line=on_line,
            )
        except subprocess.TimeoutExpired as exc:
            raise ProviderError("unconfirmed") from exc
        except OSError as exc:
            raise ProviderError("agent_app_missing") from exc
        result = last
        log.info(
            "job=%s event=claude_code rc=%s ms=%d tools=%d turns=%s",
            req.job_id,
            done.returncode,
            (time.monotonic() - t) * 1000,
            len(said),
            result.get("num_turns", "?"),
        )
        if done.returncode != 0 or result.get("is_error"):
            text = (str(result.get("result", "")) + " " + (done.stderr or "")).lower()
            if any(w in text for w in ("log in", "login", "not logged", "authenticat", "/login")):
                raise ProviderError("provider_auth")
            if "max turns" in text or result.get("subtype") == "error_max_turns":
                raise ProviderError("agent_too_long")
            raise ProviderError("provider_unavailable")
        structured = result.get("structured_output")
        if isinstance(structured, dict):
            return json.dumps(structured)
        return str(result.get("result", ""))


def tool_label(name: str) -> str:
    """'mcp__claude_ai_Asana__get_my_tasks' -> 'Checking Asana'."""
    if name in ("Read", "Grep", "Glob"):
        return "Reading the Dojo"
    if name in ("WebSearch", "WebFetch"):
        return "Searching the web"
    if name.startswith("mcp__"):
        parts = name.split("__")
        server = parts[1] if len(parts) > 1 else ""
        for prefix in ("claude_ai_", "plugin_"):
            if server.startswith(prefix):
                server = server[len(prefix) :]
        server = server.replace("_", " ").strip() or "a connector"
        verb = parts[-1].split("_")[0].lower() if len(parts) > 2 else ""
        return (
            f"Searching {server}" if verb in ("search", "find", "query") else f"Checking {server}"
        )
    return ""


def progress_label(event: dict) -> str:
    """A short status line for a stream-json event, or '' if it isn't worth showing."""
    if event.get("type") != "assistant":
        return ""
    content = (event.get("message") or {}).get("content") or []
    for block in content:
        if isinstance(block, dict) and block.get("type") == "tool_use":
            label = tool_label(str(block.get("name", "")))
            if label:
                return label
    return ""


def stream_run(cmd, *, cwd, env, timeout, on_line):
    """Run cmd, feeding each stdout line to on_line as it arrives.

    Raises subprocess.TimeoutExpired after `timeout` seconds (the process is killed).
    stderr goes to a temp file so a chatty child can't block on a full pipe.
    """
    import tempfile
    import threading

    with tempfile.TemporaryFile(mode="w+") as err:
        proc = subprocess.Popen(
            cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=err, text=True, bufsize=1
        )
        expired = threading.Event()

        def kill() -> None:
            expired.set()
            proc.kill()

        timer = threading.Timer(timeout, kill)
        timer.start()
        try:
            assert proc.stdout is not None
            for line in proc.stdout:
                on_line(line.rstrip("\n"))
            proc.wait()
        finally:
            timer.cancel()
        if expired.is_set():
            raise subprocess.TimeoutExpired(cmd, timeout)
        err.seek(0)
        return SimpleNamespace(returncode=proc.returncode, stderr=err.read()[-4000:])
