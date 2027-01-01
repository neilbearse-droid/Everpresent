"""A minimal Model Context Protocol server, at POST /api/mcp.

It lets an AI assistant read a tenant's numbers with the same read-only token
as the REST API (`Authorization: Bearer <token>`), through eight tools that
mirror the /api/v1 routes one for one (both call api/access_service.py).

UNVERIFIED: this was written from memory of the protocol and has not been run
against a real MCP client. It is kept small and conventional so that whatever
turns out to be wrong is easy to find and correct. What it implements:

  * the "streamable HTTP" transport in its simplest form: the client POSTs
    JSON-RPC 2.0 and gets one JSON response back (`application/json`). There
    is no server-to-client stream (a GET is answered 405 by the framework),
    no session id and no state between requests;
  * `initialize` (answers with the client's protocol version when it is one
    of SUPPORTED_VERSIONS, else with the newest one here), `ping`,
    `tools/list`, `tools/call`;
  * notifications (a message with no `id`, such as
    `notifications/initialized`) are accepted with 202 and no body;
  * a batch (a JSON array) is answered with an array. Later protocol
    versions dropped batching; handling it costs little and refuses nothing;
  * errors: -32700 for a body that is not JSON, -32600 for a message that is
    not JSON-RPC, -32601 for an unknown method, -32602 for an unknown tool.
    A tool that runs and fails (a bad date, say) is a normal result with
    `isError: true`, so the assistant can read the reason and try again.

Tools only: no resources, no prompts. Nothing here writes. No new dependency."""

import json
from collections.abc import Callable
from typing import Annotated, Any

import structlog
from fastapi import APIRouter, Depends, Request, Response
from fastapi.encoders import jsonable_encoder
from sqlmodel import Session
from starlette.concurrency import run_in_threadpool

from api import access_service
from api.access_service import AccessError, authenticate
from api.db import get_session
from api.models import Tenant

log = structlog.get_logger()
router = APIRouter()

# Newest first. The tools surface used here is the same in all three.
SUPPORTED_VERSIONS = ("2025-06-18", "2025-03-26", "2024-11-05")
SERVER_INFO = {"name": "everpresent", "title": "EverPresent", "version": "1.0.0"}
INSTRUCTIONS = (
    "Read-only access to one account's AI answer visibility: how often AI "
    "answers name the brand, per engine and per question, the ranked "
    "recommendations, the fixes that were measured, the answers themselves "
    "and what they cite. Rates come with a range and a change verdict; "
    "\"not enough data\" means exactly that. Start with get_summary.")
MAX_BODY_BYTES = 64 * 1024
MAX_BATCH = 20

PARSE_ERROR, INVALID_REQUEST, METHOD_NOT_FOUND, INVALID_PARAMS, INTERNAL_ERROR = (
    -32700, -32600, -32601, -32602, -32603)

_DATES = {
    "start": {"type": "string",
              "description": "First day, inclusive, as an ISO date (2027-01-31)."},
    "end": {"type": "string", "description": "Last day, inclusive, as an ISO date."},
}


def _schema(properties: dict[str, Any] | None = None) -> dict[str, Any]:
    return {"type": "object", "properties": properties or {}, "additionalProperties": False}


# name -> (description, inputSchema, the read in access_service)
TOOLS: dict[str, tuple[str, dict[str, Any], Callable[..., dict]]] = {
    "get_summary": (
        "The headline: the share of AI answers that name the brand, with its likely "
        "range and whether it has really changed, overall and per engine. Defaults to "
        "the last 28 days.",
        _schema(_DATES), access_service.summary),
    "list_engines": (
        "Each AI engine in full: its mention rate, how many questions it was asked, how "
        "often it searched the web when left to decide, and the rate when a search is "
        "forced.",
        _schema(_DATES), access_service.engines),
    "list_questions": (
        "The mention rate for each tracked question, overall and per engine. Counts "
        "only: no weighting and no change verdict at this level.",
        _schema(_DATES), access_service.questions),
    "get_recommendations": (
        "The ranked list of things to do, each with its evidence grade (official, "
        "strong, moderate, emerging), status, area, effort and steps.",
        _schema({"status": {
            "type": "string", "enum": ["open", "all"],
            "description": "\"open\" (the default) is the ranked list; \"all\" adds "
                           "plays that are done, dismissed or resolved."}}),
        access_service.recommendations),
    "get_proof": (
        "Each fix that was shipped, measured as an experiment: before against after, "
        "against a control, with its verdict.",
        _schema(), access_service.proof),
    "list_runs": (
        "Recent measurement runs, newest first, with their status and counts.",
        _schema({"limit": {"type": "integer", "minimum": 1, "maximum": 100,
                           "description": "How many runs (default 50)."}}),
        access_service.runs),
    "list_answers": (
        "Answer rows, newest first: the question, the engine, the persona, the variant, "
        "when it was asked and which brands the answer named. Not the answer text. "
        "Paginated: pass next_cursor back as cursor. Ask for a small limit first.",
        _schema({
            "run_id": {"type": "integer", "minimum": 1,
                       "description": "Only answers from this run."},
            "limit": {"type": "integer", "minimum": 1,
                      "maximum": access_service.ANSWERS_MAX_LIMIT,
                      "description": "Rows per page (default "
                                     f"{access_service.ANSWERS_DEFAULT_LIMIT})."},
            "cursor": {"type": "string",
                       "description": "next_cursor from the previous page."},
            **_DATES}),
        access_service.answers),
    "list_citations": (
        "The domains and pages AI answers cite, and the domains the engines read "
        "without citing.",
        _schema(_DATES), access_service.citations),
}

_JSON_TYPES: dict[str, tuple[type, ...]] = {"string": (str,), "integer": (int,)}


def _check_arguments(schema: dict[str, Any], arguments: Any) -> dict[str, Any]:
    """The small part of JSON Schema the tools above use: known names, the
    type, an enum. Ranges are checked by the read itself."""
    if arguments is None:
        return {}
    if not isinstance(arguments, dict):
        raise AccessError("arguments must be an object")
    known = schema["properties"]
    for name, value in arguments.items():
        if name not in known:
            raise AccessError(f"unknown argument: {name}")
        if value is None:
            continue
        wanted = known[name]["type"]
        if isinstance(value, bool) or not isinstance(value, _JSON_TYPES[wanted]):
            raise AccessError(f"{name} must be {'a' if wanted == 'string' else 'an'} {wanted}")
        if "enum" in known[name] and value not in known[name]["enum"]:
            raise AccessError(f"{name} must be one of: {', '.join(known[name]['enum'])}")
    return {k: v for k, v in arguments.items() if v is not None}


def _result(msg_id: Any, result: dict[str, Any]) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": msg_id, "result": result}


def _error(msg_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": code, "message": message}}


def _tool_text(payload: Any, *, is_error: bool = False) -> dict[str, Any]:
    text = payload if isinstance(payload, str) else json.dumps(
        jsonable_encoder(payload), separators=(",", ":"), ensure_ascii=False)
    return {"content": [{"type": "text", "text": text}], "isError": is_error}


def _call_tool(session: Session, tenant: Tenant, msg_id: Any, params: Any) -> dict[str, Any]:
    if not isinstance(params, dict) or not isinstance(params.get("name"), str):
        return _error(msg_id, INVALID_PARAMS, "tools/call needs a tool name")
    tool = TOOLS.get(params["name"])
    if tool is None:
        return _error(msg_id, INVALID_PARAMS, f"Unknown tool: {params['name']}")
    _description, schema, read = tool
    try:
        arguments = _check_arguments(schema, params.get("arguments"))
        return _result(msg_id, _tool_text(read(session, tenant, **arguments)))
    except AccessError as exc:
        return _result(msg_id, _tool_text(str(exc), is_error=True))
    except Exception:  # noqa: BLE001 — a failed read is reported to the assistant, not raised
        log.exception("mcp.tool_failed", tool=params["name"], tenant=tenant.slug)
        session.rollback()
        return _result(msg_id, _tool_text(
            "The data could not be read just now. Try again shortly.", is_error=True))


def handle_message(session: Session, tenant: Tenant, message: Any) -> dict[str, Any] | None:
    """One JSON-RPC message in, one response out; None for a notification."""
    if not isinstance(message, dict):
        return _error(None, INVALID_REQUEST, "Invalid Request")
    msg_id = message.get("id")
    method = message.get("method")
    if message.get("jsonrpc") != "2.0" or not isinstance(method, str) \
            or isinstance(msg_id, bool | dict | list):
        return _error(msg_id if isinstance(msg_id, str | int) else None,
                      INVALID_REQUEST, "Invalid Request")
    if "id" not in message:
        return None  # a notification: nothing to answer
    params = message.get("params")
    if method == "initialize":
        asked = params.get("protocolVersion") if isinstance(params, dict) else None
        return _result(msg_id, {
            "protocolVersion": asked if asked in SUPPORTED_VERSIONS else SUPPORTED_VERSIONS[0],
            "capabilities": {"tools": {}},
            "serverInfo": SERVER_INFO,
            "instructions": INSTRUCTIONS,
        })
    if method == "ping":
        return _result(msg_id, {})
    if method == "tools/list":
        return _result(msg_id, {"tools": [
            {"name": name, "description": description, "inputSchema": schema}
            for name, (description, schema, _read) in TOOLS.items()]})
    if method == "tools/call":
        return _call_tool(session, tenant, msg_id, params)
    return _error(msg_id, METHOD_NOT_FOUND, f"Method not found: {method}")


def _serve(session: Session, authorization: str, body: bytes) -> tuple[int, Any]:
    """(HTTP status, JSON body or None). Called off the event loop: every
    step here is blocking database work."""
    tenant, _token = authenticate(session, authorization)
    if len(body) > MAX_BODY_BYTES:
        return 413, _error(None, INVALID_REQUEST, "Request too large")
    try:
        payload = json.loads(body)
    except ValueError:
        return 400, _error(None, PARSE_ERROR, "Parse error")
    if isinstance(payload, list):
        if not payload or len(payload) > MAX_BATCH:
            return 400, _error(None, INVALID_REQUEST,
                               f"A batch needs 1 to {MAX_BATCH} messages")
        responses = [r for r in (handle_message(session, tenant, m) for m in payload)
                     if r is not None]
        return (200, responses) if responses else (202, None)
    response = handle_message(session, tenant, payload)
    if response is None:
        return 202, None
    malformed = "error" in response and response["error"]["code"] == INVALID_REQUEST
    return (400 if malformed else 200), response


@router.post("/mcp")
async def mcp(request: Request, session: Annotated[Session, Depends(get_session)]) -> Response:
    # The body is read here, not declared as a parameter, so that a body
    # which is not JSON gets a JSON-RPC parse error and not the framework's 422.
    body = await request.body()
    status, payload = await run_in_threadpool(
        _serve, session, request.headers.get("authorization", ""), body)
    if payload is None:
        return Response(status_code=status)
    return Response(content=json.dumps(payload, separators=(",", ":"), ensure_ascii=False),
                    status_code=status, media_type="application/json")
