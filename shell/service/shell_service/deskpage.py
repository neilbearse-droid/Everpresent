"""The Desk page: Shell in a browser, served by the service itself.

GET /desk serves a static page (HTML, CSS, JS from shell_service/desk/). It
pairs like any device, keeps its token in the browser's localStorage, records
with the computer's microphone as 16 kHz WAV and uses the same /v1 API as the
watch. Nothing here is in the OpenAPI contract: the watch never calls it.

GET /desk/art/{agent_id} returns a portrait from ~/ShellService/art (or
$SHELL_ART_DIR) to a paired device only, so artwork isn't public even when the
service is reachable through Tailscale Funnel.
"""

from __future__ import annotations

import os
import re
from pathlib import Path
from typing import Annotated

from fastapi import FastAPI, Header
from fastapi.responses import FileResponse, Response

from . import auth
from .db import Database
from .errors import ShellError

HERE = Path(__file__).resolve().parent / "desk"
FILES = {
    "": ("index.html", "text/html; charset=utf-8"),
    "desk.css": ("desk.css", "text/css; charset=utf-8"),
    "desk.js": ("desk.js", "text/javascript; charset=utf-8"),
}
ART_TYPES = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
}
AGENT_ID = re.compile(r"^[a-z0-9_-]{1,40}$")

SECURITY_HEADERS = {
    "Content-Security-Policy": (
        "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; "
        "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    ),
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Permissions-Policy": "microphone=(self), camera=(), geolocation=()",
    "Cache-Control": "no-store",
}


def art_dir() -> Path:
    return Path(os.environ.get("SHELL_ART_DIR", "~/ShellService/art")).expanduser()


def mount(app: FastAPI, db: Database) -> None:
    def page(name: str) -> Response:
        filename, media = FILES[name]
        return Response((HERE / filename).read_bytes(), media_type=media, headers=SECURITY_HEADERS)

    @app.get("/desk", include_in_schema=False)
    def desk_index():
        return page("")

    @app.get("/desk/{name}", include_in_schema=False)
    def desk_file(name: str):
        if not name or name not in FILES:
            raise ShellError(404, "not_found", "Not found.")
        return page(name)

    @app.get("/desk/art/{agent_id}", include_in_schema=False)
    def desk_art(agent_id: str, authorization: Annotated[str | None, Header()] = None):
        auth.authenticate(db, authorization)
        if not AGENT_ID.match(agent_id):
            raise ShellError(404, "not_found", "No portrait.")
        for ext, media in ART_TYPES.items():
            path = art_dir() / f"{agent_id}{ext}"
            if path.is_file():
                return FileResponse(path, media_type=media, headers={"Cache-Control": "no-store"})
        raise ShellError(404, "not_found", "No portrait.")
