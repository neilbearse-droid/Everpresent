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
        for line in stdout.splitlines():
            kw["on_line"](line)
        return SimpleNamespace(returncode=rc, stderr=stderr)

    return run


def test_command_is_read_only_and_uses_the_claude_ai_login(monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-test")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "tok")
    seen = []
    llm = ClaudeCodeLLM(
        claude_bin="/bin/claude",
        runner=fake(json.dumps({"type": "result", "structured_output": GOOD}), seen=seen),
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
        claude_bin="/bin/claude",
        runner=fake(json.dumps({"type": "result", "result": json.dumps(GOOD)})),
    )
    assert parse_answer(llm.complete(REQ)).summary == "Check tracking first."


@pytest.mark.parametrize(
    "kw,code",
    [
        (
            dict(
                rc=1,
                stdout=json.dumps(
                    {
                        "type": "result",
                        "is_error": True,
                        "result": "Not logged in. Please run /login",
                    }
                ),
            ),
            "provider_auth",
        ),
        (
            dict(
                rc=1,
                stdout=json.dumps(
                    {"type": "result", "is_error": True, "subtype": "error_max_turns", "result": ""}
                ),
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
        claude_bin="/bin/claude",
        runner=fake(json.dumps({"type": "result", "structured_output": GOOD}), seen=seen),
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


def test_progress_labels_name_the_tool_plainly():
    from shell_service.llm import tool_label

    assert tool_label("mcp__claude_ai_Asana__get_my_tasks") == "Checking Asana"
    assert tool_label("mcp__claude_ai_Gmail__search_threads") == "Searching Gmail"
    assert tool_label("mcp__claude_ai_Google_Calendar__list_events") == "Checking Google Calendar"
    assert tool_label("Grep") == "Reading the Dojo"
    assert tool_label("WebSearch") == "Searching the web"
    assert tool_label("TodoWrite") == ""


def test_progress_is_reported_while_the_agent_works():
    def tool(name):
        return json.dumps(
            {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": name}]}}
        )

    lines = "\n".join(
        [
            json.dumps({"type": "system", "subtype": "init"}),
            tool("mcp__claude_ai_Asana__get_my_tasks"),
            tool("mcp__claude_ai_Asana__get_task"),  # same label: said once
            "not json",
            tool("mcp__claude_ai_Gmail__search_threads"),
            json.dumps({"type": "result", "structured_output": GOOD}),
        ]
    )
    said = []
    req = LLMRequest("j1", "donatello", "Donatello", "S", [], "q", on_progress=said.append)
    llm = ClaudeCodeLLM(claude_bin="/bin/claude", runner=fake(lines))
    assert parse_answer(llm.complete(req)).summary == GOOD["summary"]
    assert said == ["Checking Asana", "Searching Gmail"]


def test_a_broken_progress_callback_never_fails_the_answer():
    def boom(_):
        raise RuntimeError("db gone")

    line = json.dumps(
        {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Grep"}]}}
    )
    out = line + "\n" + json.dumps({"type": "result", "structured_output": GOOD})
    req = LLMRequest("j1", "donatello", "Donatello", "S", [], "q", on_progress=boom)
    assert ClaudeCodeLLM(claude_bin="/bin/claude", runner=fake(out)).complete(req)


def test_command_streams_and_sets_effort():
    llm = ClaudeCodeLLM(claude_bin="/bin/claude", effort="low")
    cmd = llm.command("/bin/claude", REQ)
    assert cmd[cmd.index("--output-format") + 1] == "stream-json"
    assert "--verbose" in cmd  # stream-json in -p mode needs it
    assert cmd[cmd.index("--effort") + 1] == "low"
    assert "--disable-slash-commands" in cmd


def test_stream_run_feeds_lines_live_and_enforces_the_timeout(tmp_path):
    import sys
    import time as _t

    from shell_service.llm import stream_run

    got = []
    script = (
        "import sys,time\nprint('a',flush=True)\nprint('b',flush=True)\nsys.stderr.write('warn')\n"
    )
    done = stream_run(
        [sys.executable, "-c", script], cwd=None, env=None, timeout=10, on_line=got.append
    )
    assert got == ["a", "b"] and done.returncode == 0 and done.stderr == "warn"

    t = _t.monotonic()
    with pytest.raises(subprocess.TimeoutExpired):
        stream_run(
            [sys.executable, "-c", "import time; time.sleep(30)"],
            cwd=None,
            env=None,
            timeout=0.5,
            on_line=got.append,
        )
    assert _t.monotonic() - t < 5


def test_progress_shows_on_the_job_and_clears_when_ready(tmp_path):
    from conftest import Harness
    from fastapi.testclient import TestClient

    from shell_service.service import build

    hx = Harness(tmp_path)
    mid = {}

    def runner(cmd, **kw):
        kw["on_line"](
            json.dumps(
                {
                    "type": "assistant",
                    "message": {
                        "content": [{"type": "tool_use", "name": "mcp__claude_ai_Asana__get_task"}]
                    },
                }
            )
        )
        mid["job"] = hx.job(mid["id"])  # what a watch polling right now would see
        kw["on_line"](json.dumps({"type": "result", "structured_output": GOOD}))
        return SimpleNamespace(returncode=0, stderr="")

    hx.svc = build(
        hx.settings, hx.transcriber, ClaudeCodeLLM(claude_bin="/bin/claude", runner=runner)
    )
    hx.client = TestClient(hx.svc.app)
    hx.token = hx.pair("Charm")
    mid["id"] = j = hx.to_review("donnie-cpl.m4a")
    assert hx.ask(j).status_code in (200, 202)
    hx.drain()
    assert mid["job"]["state"] == "working" and mid["job"]["progress"] == "Checking Asana"
    assert hx.job(j)["state"] == "ready" and hx.job(j)["progress"] is None
