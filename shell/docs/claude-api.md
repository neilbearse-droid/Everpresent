# Claude provider

`service/shell_service/llm.py` has two providers. Configuration picks between them:

| `llm.provider` | Behaviour |
| --- | --- |
| `mock` (default) | Deterministic, offline and free. Every reply carries `provider: "mock"`, and the watch shows a **Demo reply** label. It never passes for a live answer. |
| `anthropic` | The Messages API through the official `anthropic` Python SDK (pinned in `requirements.lock`). This is paid. |
| `claude_code` | Claude Code on this Mac (`claude -p`), signed in with Neil's claude.ai account, so his claude.ai connectors (Asana, Gmail, Drive, Granola, ...) come with it. Read-only: see below. Set up with `scripts/setup-agents.sh`. |

## Claude Code provider (`claude_code`)

Each Ask runs `claude -p` in the workspace's Dojo folder with: the house rules plus tool rules and the agent's Dojo files appended to the system prompt; the last exchanges of the thread in the prompt; `--json-schema` for the answer shape; `--permission-mode dontAsk`; `--no-session-persistence`; `--max-turns 12`; and a `PreToolUse` hook (`shell_service/hooks/readonly.py`) that allows only lookups (Read, Glob, Grep, web search and fetch, and connector tools whose names start with get, list, search, read, ...) and denies anything whose name contains a changing verb (send, create, update, delete, move, ...), Bash, file writes and any unknown tool.

- `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN` are removed from the child's environment: any of them would make Claude Code skip the claude.ai login, and with it the connectors.
- It can't read the claude.ai Project's chats or memory; only the Dojo files, `NOW.md` and live lookups.
- Answers can take a few minutes with lookups: the charm, Desk and watch wait up to 5 minutes (`[llm] claude_timeout_seconds`, default 240).
- Errors: not signed in -> `provider_auth`; `claude` not found -> `agent_app_missing`; too many turns -> `agent_too_long`; timeout -> `unconfirmed`.
- Phase 2 (not built): actions the agent proposes, shown on the wrist and run only after a tap on **Do it**.

## Credentials (stay on the Mac)

The easy way: `scripts/setup-claude.sh`. It checks for a key or sign-in (env, the Mac Keychain item `shell-anthropic`, or `ant auth login`), switches `[llm] provider` to `anthropic` in `~/ShellService/config.toml` after you type yes (with a backup), and makes one test call through `python -m shell_service try-claude --yes`. That test call is paid, about one short Splinter answer. `run-service.sh` loads the Keychain key automatically, so the key never sits in a file.

By hand:

```bash
ant auth login          # browser sign-in to a Claude Console account; the SDK picks it up
# or: export ANTHROPIC_API_KEY=...   (in the shell that runs the service, never in config.toml)
```

API access and billing are set up separately from claude.ai. If Claude Code ever warns that its own `/login` is expiring, run `/login` there first so it doesn't switch to this sign-in.

## What one request contains

- **Model:** `claude-opus-5-5` (configurable), adaptive thinking (the model default), and `output_config.effort = "medium"`.
- **System:** the house rules, then the Dojo files in load order (`SPLINTER.md`, `OPERATIONS.md`, `SPLINTER-LIBRARY.md` when the topic is coaching or workload, then the assigned agent's file). The system block is cached with `cache_control` and a 1-hour TTL (`[llm] cache_ttl`), because watch questions usually come more than 5 minutes apart. Token counts, including cache reads and writes, are logged per job (`event=llm_usage`). See `docs/speed.md`.
- **Notes:** if the Dojo has a `NOW.md` (Neil's own notes on what's live), every agent gets it after the root files, plus any `shared_files` named in `roster.json`. Agents attribute points to the notes and treat figures in them as of the notes' date, never as live data.
- **Messages:** up to the last four exchanges of this thread, then the confirmed text.
- **Output:** `output_config.format` with a JSON schema (`summary`, `details`, `data_gaps`, `snapshot_date`, `action_status`). The reply is validated again with pydantic. The summary is capped at 50 words, with the overflow moved to details. Em dashes are removed. "No account data connected" is always listed while no data is connected.
- **No tools.** The service asserts that `tools` is absent from every request. Each call is recorded in `call_manifest` (agent, files, profile revision, history size, `tools_enabled = 0`), with no text stored.
- **Refusal fallback:** on by default (`llm.fallbacks = true`). This sends beta `server-side-fallback-2026-07-01` with `fallbacks: "default"`. If the model declines on safety grounds, the API reruns the request on a fallback model inside the same call. Set `fallbacks = false` to turn it off. A final `stop_reason: "refusal"` becomes "Claude declined that request".

## Failure handling

| What happened | Job error | Retried automatically? |
| --- | --- | --- |
| Timeout, connection drop or 5xx | `unconfirmed`: "Couldn't confirm completion" | **No.** The SDK runs with `max_retries=0`, so an ambiguous failure never becomes a silent second paid call. |
| 429 or overloaded | `provider_unavailable` | No. The user taps Retry. |
| 401 or 403, or no key or sign-in at all | `provider_auth` | No. Run `setup-claude.sh`. |
| 402 | `provider_billing` | No. Check billing on the Console. |
| Other 4xx | `provider_rejected` | No. |
| Bad JSON, schema mismatch or `max_tokens` cut-off | `provider_malformed` | No. It is never rendered. |
| Process crash while working | `unconfirmed` (at restart) | No. |

The first paid run should be one deliberate Ask, with `llm.provider = "anthropic"` and Splinter plus one approved specialist. Record the measured latency in `docs/status.md`.
