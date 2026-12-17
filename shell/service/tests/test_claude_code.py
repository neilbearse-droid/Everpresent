"""The claude_code provider: Claude Code on the Mac, read-only, with Neil's connectors."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

from shell_service.hooks.readonly import decide
from shell_service.llm import (
    ANSWER_SCHEMA,
    ClaudeCodeLLM,
    Exchange,
    LLMRequest,
    ProviderError,
    build_system,
    parse_answer,
)

REQ = LLMRequest(
    "j1", "donatello", "Donatello", "SYSTEM", [Exchange("q1", "a1")], "q2", cwd=Path("/tmp/dojo")
)
GOOD = {
    "summary": "Check tracking first.",
    "details": "Asana shows the launch moved.",
    "data_gaps": [],
    "snapshot_date": None,
    "action_status": "advice_only",
}


def fake(stdout="", rc=0, stderr="", exc=None, seen=None):
    def run(cmd, **kw):
        if seen is not None:
            seen.append((cmd, kw))
        if exc:
            raise exc
        return SimpleNamespace(returncode=rc, stdout=stdout, stderr=stderr)

    return run


def test_command_is_read_only_and_uses_the_claude_ai_login(monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-test")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "tok")
    seen = []
    llm = ClaudeCodeLLM(
        claude_bin="/bin/claude", runner=fake(json.dumps({"structured_output": GOOD}), seen=seen)
    )
    raw = llm.complete(REQ)
    assert parse_answer(raw).summary == "Check tracking first."
    cmd, kw = seen[0]
    assert cmd[0] == "/bin/claude" and cmd[1] == "-p"
    assert cmd[cmd.index("--permission-mode") + 1] == "dontAsk"
    assert json.loads(cmd[cmd.index("--json-schema") + 1]) == ANSWER_SCHEMA
    hooks = json.loads(cmd[cmd.index("--settings") + 1])["hooks"]["PreToolUse"][0]
    assert (
        hooks["matcher"] == "*" and "shell_service.hooks.readonly" in hooks["hooks"][0]["command"]
    )
    assert "--no-session-persistence" in cmd
    # An API key would switch off the claude.ai connectors.
    assert "ANTHROPIC_API_KEY" not in kw["env"] and "CLAUDE_CODE_OAUTH_TOKEN" not in kw["env"]
    assert kw["cwd"] == "/tmp/dojo" and kw["timeout"] == 240.0
    prompt = cmd[2]
    assert "Neil: q1" in prompt and "Donatello: a1" in prompt and prompt.endswith("q2")


def test_plain_result_text_is_accepted():
    llm = ClaudeCodeLLM(
        claude_bin="/bin/claude", runner=fake(json.dumps({"result": json.dumps(GOOD)}))
    )
    assert parse_answer(llm.complete(REQ)).summary == "Check tracking first."


@pytest.mark.parametrize(
    "kw,code",
    [
        (
            dict(
                rc=1,
                stdout=json.dumps({"is_error": True, "result": "Not logged in. Please run /login"}),
            ),
            "provider_auth",
        ),
        (
            dict(
                rc=1,
                stdout=json.dumps({"is_error": True, "subtype": "error_max_turns", "result": ""}),
            ),
            "agent_too_long",
        ),
        (dict(rc=1, stderr="something broke"), "provider_unavailable"),
        (dict(exc=subprocess.TimeoutExpired("claude", 240)), "unconfirmed"),
        (dict(exc=FileNotFoundError()), "agent_app_missing"),
    ],
)
def test_failures_have_clear_codes(kw, code):
    llm = ClaudeCodeLLM(claude_bin="/bin/claude", runner=fake(**kw))
    with pytest.raises(ProviderError) as e:
        llm.complete(REQ)
    assert e.value.code == code


def test_missing_claude_is_reported(monkeypatch):
    llm = ClaudeCodeLLM(runner=fake())
    monkeypatch.setattr(llm, "find_claude", lambda: None)
    with pytest.raises(ProviderError) as e:
        llm.complete(REQ)
    assert e.value.code == "agent_app_missing"


def test_tool_rules_replace_the_no_tools_rule():
    s = build_system([("SPLINTER.md", "x")], "Donatello", False, tools=True)
    assert "no tools and no connected data" not in s and "read-only" in s
    assert "blocked" in s
    assert "no tools and no connected data" in build_system([], "Donatello", False)


@pytest.mark.parametrize(
    "tool,want",
    [
        ("Read", "allow"),
        ("Grep", "allow"),
        ("WebSearch", "allow"),
        ("Bash", "deny"),
        ("Write", "deny"),
        ("Edit", "deny"),
        ("Agent", "deny"),
        ("mcp__claude_ai_Asana__get_my_tasks", "allow"),
        ("mcp__claude_ai_Gmail__search_threads", "allow"),
        ("mcp__claude_ai_Granola__get_meeting_transcript", "allow"),
        ("mcp__claude_ai_Gmail__send_message", "deny"),
        ("mcp__claude_ai_Gmail__create_draft", "deny"),
        ("mcp__claude_ai_Asana__update_tasks", "deny"),
        ("mcp__claude_ai_Google_Calendar__create_event", "deny"),
        ("mcp__claude_ai_Google_Drive__trash_file", "deny"),
        ("mcp__x__get_and_delete", "deny"),
        ("mcp__x__frobnicate", "deny"),
    ],
)
def test_hook_allows_lookups_only(tool, want):
    assert decide(tool)[0] == want


def test_full_flow_through_claude_code(tmp_path):
    from conftest import Harness

    from shell_service.service import build

    seen = []
    hx = Harness(tmp_path)
    llm = ClaudeCodeLLM(
        claude_bin="/bin/claude", runner=fake(json.dumps({"structured_output": GOOD}), seen=seen)
    )
    hx.svc = build(hx.settings, hx.transcriber, llm)
    from fastapi.testclient import TestClient

    hx.client = TestClient(hx.svc.app)
    hx.token = hx.pair("Charm")
    j = hx.to_review("donnie-cpl.m4a")
    assert hx.ask(j).status_code in (200, 202)
    hx.drain()
    done = hx.job(j)
    assert done["state"] == "ready" and done["provider"] == "claude_code"
    cmd, kw = seen[0]
    assert kw["cwd"].endswith("dojo")  # runs inside the workspace's Dojo folder
    system = cmd[cmd.index("--append-system-prompt") + 1]
    assert "read-only" in system and "DONATELLO.md" in system
    row = hx.svc.db.one("SELECT tools_enabled FROM call_manifest WHERE job_id = ?", (j,))
    assert row["tools_enabled"] == 1
