"""Claude Code PreToolUse hook: let Shell's agents look things up, never change anything.

Claude Code runs this before every tool call (see ClaudeCodeLLM). It reads the
call as JSON on stdin and answers allow or deny. Phase 1 is read-only: file
search and reading, web lookups, and connector tools whose names say they read
(get, list, search, ...). Anything that sends, edits, deletes, moves or runs
is denied, and so is any tool this file doesn't recognise.
"""

from __future__ import annotations

import json
import re
import sys

ALLOW_BUILTIN = {"Read", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite", "ToolSearch"}
# Words that change something. Any of them anywhere in the tool's name denies it.
WRITE = {
    "create",
    "update",
    "delete",
    "remove",
    "send",
    "reply",
    "forward",
    "trash",
    "move",
    "copy",
    "share",
    "write",
    "edit",
    "add",
    "archive",
    "label",
    "mark",
    "publish",
    "enable",
    "disable",
    "run",
    "execute",
    "apply",
    "upload",
    "respond",
    "set",
    "post",
    "put",
    "patch",
    "insert",
    "rename",
    "assign",
    "complete",
    "approve",
    "invite",
    "schedule",
    "cancel",
    "draft",
    "save",
    "import",
    "provision",
    "unwatch",
    "watch",
    "pin",
    "unpin",
    "resolve",
    "sign",
    "feedback",
    "spam",
    "untrash",
    "unlabel",
    "unmark",
    "manage",
    "declare",
    "comment",
}
# The first word must be one of these for a connector tool to count as a lookup.
READ = {
    "get",
    "list",
    "search",
    "read",
    "fetch",
    "find",
    "query",
    "retrieve",
    "lookup",
    "describe",
    "view",
    "show",
    "download",
    "check",
    "inspect",
    "discover",
    "count",
    "suggest",
}


def words(name: str) -> list[str]:
    """get_my_tasks, getMyTasks and get-my-tasks all become [get, my, tasks]."""
    name = re.sub(r"([a-z])([A-Z])", r"\1_\2", name)
    return [w for w in re.split(r"[^A-Za-z0-9]+", name.lower()) if w]


def decide(tool: str) -> tuple[str, str]:
    if tool in ALLOW_BUILTIN:
        return "allow", "read-only tool"
    if tool.startswith("mcp__"):
        w = words(tool.split("__", 2)[-1])
        if any(x in WRITE for x in w):
            return "deny", "Shell is read-only for now: this tool changes things"
        if w and w[0] in READ:
            return "allow", "read-only connector tool"
        return "deny", "Shell is read-only for now: not a recognised lookup"
    return "deny", "Shell is read-only for now"


def main() -> None:
    try:
        call = json.load(sys.stdin)
        tool = str(call.get("tool_name", ""))
    except Exception:  # noqa: BLE001 - unreadable input: refuse
        tool = ""
    decision, reason = decide(tool)
    print(
        json.dumps(
            {
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": decision,
                    "permissionDecisionReason": reason,
                }
            }
        )
    )


if __name__ == "__main__":
    main()
