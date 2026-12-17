"""HTTP API (v1). See contracts/openapi.json for the generated contract."""

from typing import Annotated, Literal

from fastapi import Depends, FastAPI, Header, Query, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from . import auth, deskpage
from .config import MAX_UPLOAD_BYTES, Settings
from .db import Database
from .errors import ShellError
from .jobs import JobService

API_VERSION = "1.0.0"

JobState = Literal[
    "received",
    "transcribing",
    "review",
    "queued",
    "working",
    "ready",
    "failed",
    "cancelled",
    "expired",
]


class ErrorDetail(BaseModel):
    code: str
    message: str
    retryable: bool
    stage: str | None = None


class ErrorBody(BaseModel):
    error: ErrorDetail


class JobOut(BaseModel):
    id: str
    thread_id: str
    workspace_id: str
    state: JobState
    selected_agent: str
    assigned_agent: str | None
    addressee: str | None = Field(description="Agent named at the start of the transcript, if any.")
    incomplete: bool = Field(description="The watch stopped the clip early (interruption).")
    transcript: str | None
    transcript_revision: int
    confirmed_text: str | None
    summary: str | None
    details: str | None
    data_gaps: list[str]
    snapshot_date: str | None
    action_status: Literal["advice_only", "draft"] | None
    provider: str | None = Field(description="'mock' marks a demo reply that never reached Claude.")
    profile_revision: str | None
    processing_started: bool
    progress: str | None = Field(
        default=None,
        description="While working: what the agent is doing now, e.g. 'Checking Asana'.",
    )
    error: ErrorDetail | None
    created_at: str
    updated_at: str


class JobList(BaseModel):
    items: list[JobOut]
    next_cursor: str | None


class AskIn(BaseModel):
    text: str = Field(description="The confirmed (possibly edited) text Neil chose to send.")
    selected_agent: str
    transcript_revision: int
    addressee_confirmed: bool = Field(
        default=False,
        description="Set after Review clarified a named agent that differs from the selection.",
    )


class DeleteOut(BaseModel):
    id: str
    state: Literal["cancelled"]
    processing_started: bool


class ClearOut(BaseModel):
    cleared: int


class AgentOut(BaseModel):
    id: str
    display_name: str
    role: str
    aliases: list[str]
    accent: str
    favourite: bool
    available: bool
    demo: bool
    capabilities: dict[str, bool]
    profile_revision: str
    missing_dependencies: list[str]


class AgentList(BaseModel):
    workspace_id: str
    profile_revision: str
    demo: bool
    agents: list[AgentOut]
    warnings: list[str]


class PairIn(BaseModel):
    code: str
    device_name: str = "Apple Watch"


class PairOut(BaseModel):
    device_id: str
    token: str


class Health(BaseModel):
    ok: bool
    version: str
    transcriber: str
    llm: str


ERRORS: dict = {
    400: {"model": ErrorBody},
    401: {"model": ErrorBody},
    404: {"model": ErrorBody},
    409: {"model": ErrorBody},
    413: {"model": ErrorBody},
    415: {"model": ErrorBody},
    422: {"model": ErrorBody},
}


def create_app(settings: Settings, db: Database, jobs: JobService) -> FastAPI:
    app = FastAPI(title="Shell service", version=API_VERSION, docs_url=None, redoc_url=None)

    @app.exception_handler(ShellError)
    async def _shell_error(_: Request, exc: ShellError):
        return JSONResponse(status_code=exc.status, content=exc.body())

    def device(authorization: Annotated[str | None, Header()] = None) -> auth.Device:
        return auth.authenticate(db, authorization)

    Dev = Annotated[auth.Device, Depends(device)]

    @app.get("/v1/health", response_model=Health)
    def health():
        return Health(
            ok=True, version=API_VERSION, transcriber=jobs.transcriber.name, llm=jobs.llm.name
        )

    @app.post("/v1/pair", response_model=PairOut, responses=ERRORS)
    def pair(body: PairIn):
        dev, token = auth.redeem_pairing_code(
            db, body.code, body.device_name, settings.pairing_max_attempts
        )
        return PairOut(device_id=dev.id, token=token)

    @app.get("/v1/agents", response_model=AgentList, responses=ERRORS)
    def agents(
        dev: Dev,
        x_shell_workspace: Annotated[str | None, Header()] = None,
    ):
        wid = x_shell_workspace or settings.default_workspace
        dojo = jobs.dojo(wid)
        warnings = [f"Conflicting copy ignored: {c}" for c in dojo.conflicts]
        warnings += [f"Missing file: {m}" for m in dojo.missing_root]
        out = []
        for a in dojo.chat_agents():
            out.append(
                AgentOut(
                    id=a.id,
                    display_name=a.display_name,
                    role=a.role,
                    aliases=a.aliases,
                    accent=a.accent,
                    favourite=a.favourite,
                    available=a.available,
                    demo=dojo.demo,
                    capabilities={
                        "chat": a.available,
                        "follow_up": a.available,
                        "tools": False,
                        "live_actions": False,
                    },
                    profile_revision=dojo.revision,
                    missing_dependencies=a.missing,
                )
            )
        return AgentList(
            workspace_id=wid,
            profile_revision=dojo.revision,
            demo=dojo.demo,
            agents=out,
            warnings=warnings,
        )

    @app.put(
        "/v1/jobs/{job_id}/audio",
        status_code=202,
        response_model=JobOut,
        responses=ERRORS,
        openapi_extra={
            "requestBody": {
                "required": True,
                "content": {
                    "audio/mp4": {"schema": {"type": "string", "format": "binary"}},
                    "audio/wav": {"schema": {"type": "string", "format": "binary"}},
                },
            }
        },
    )
    async def put_audio(
        job_id: str,
        request: Request,
        dev: Dev,
        content_type: Annotated[str, Header()] = "",
        x_shell_agent: Annotated[str, Header()] = "splinter",
        x_shell_thread: Annotated[str | None, Header()] = None,
        x_shell_workspace: Annotated[str | None, Header()] = None,
        x_shell_incomplete: Annotated[str | None, Header()] = None,
        content_length: Annotated[int | None, Header()] = None,
    ):
        if content_length is not None and content_length > MAX_UPLOAD_BYTES:
            raise ShellError(
                413, "too_large", "That recording is over 8 MiB. Record a shorter one."
            )
        body = bytearray()
        async for chunk in request.stream():
            body.extend(chunk)
            if len(body) > MAX_UPLOAD_BYTES:
                raise ShellError(
                    413, "too_large", "That recording is over 8 MiB. Record a shorter one."
                )
        out, _created = jobs.put_audio(
            dev.id,
            job_id,
            content_type,
            bytes(body),
            x_shell_agent,
            x_shell_thread,
            x_shell_workspace,
            incomplete=(x_shell_incomplete or "").strip() in {"1", "true"},
        )
        return out

    @app.get("/v1/jobs/{job_id}", response_model=JobOut, responses=ERRORS)
    def get_job(job_id: str, dev: Dev):
        return jobs.get(dev.id, job_id)

    @app.post("/v1/jobs/{job_id}/ask", status_code=202, response_model=JobOut, responses=ERRORS)
    def ask(
        job_id: str,
        body: AskIn,
        dev: Dev,
        idempotency_key: Annotated[str | None, Header()] = None,
    ):
        return jobs.ask(
            dev.id,
            job_id,
            idempotency_key,
            body.text,
            body.selected_agent,
            body.transcript_revision,
            body.addressee_confirmed,
        )

    @app.post("/v1/jobs/{job_id}/retry", status_code=202, response_model=JobOut, responses=ERRORS)
    def retry(
        job_id: str,
        dev: Dev,
        idempotency_key: Annotated[str | None, Header()] = None,
    ):
        return jobs.retry(dev.id, job_id, idempotency_key)

    @app.get("/v1/jobs", response_model=JobList, responses=ERRORS)
    def list_jobs(
        dev: Dev,
        cursor: Annotated[str | None, Query()] = None,
        limit: Annotated[int, Query(ge=1, le=50)] = 20,
    ):
        return jobs.list(dev.id, cursor, limit)

    @app.delete("/v1/jobs/{job_id}", response_model=DeleteOut, responses=ERRORS)
    def delete_job(job_id: str, dev: Dev):
        return jobs.delete(dev.id, job_id)

    @app.post("/v1/history/clear", response_model=ClearOut, responses=ERRORS)
    def clear_history(dev: Dev):
        return ClearOut(cleared=jobs.clear_history(dev.id))

    deskpage.mount(app, db)
    return app
