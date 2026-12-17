"""The Shell service's HTTP API, as the bridge uses it. Standard library only.

TLS uses normal certificate checks. Plain http:// is allowed only to this Mac
(127.0.0.1 or localhost), matching the service's own rule.
"""

from __future__ import annotations

import ipaddress
import json
import ssl
import urllib.error
import urllib.request
from urllib.parse import urlsplit


class ServiceDown(Exception):
    """The service couldn't be reached, or didn't answer in time."""


class ApiError(Exception):
    def __init__(self, status: int, body: dict):
        err = body.get("error", {}) if isinstance(body, dict) else {}
        super().__init__(err.get("code", f"http_{status}"))
        self.status = status
        self.code = err.get("code", f"http_{status}")
        self.message = err.get("message", "The Mac service refused that.")
        self.extra = err


def check_url(url: str) -> str:
    parts = urlsplit(url.strip())
    if parts.scheme not in {"https", "http"} or not parts.hostname:
        raise ValueError("Use the service's https:// address, or http://127.0.0.1:8443")
    if parts.scheme == "http":
        host = parts.hostname
        loopback = host == "localhost"
        try:
            loopback = loopback or ipaddress.ip_address(host).is_loopback
        except ValueError:
            pass
        if not loopback:
            raise ValueError("Plain http:// is only allowed to this Mac. Use https://.")
    return url.strip().rstrip("/")


class ServiceClient:
    def __init__(self, base_url: str, token: str | None = None, timeout: float = 30.0):
        self.base = check_url(base_url)
        self.token = token
        self.timeout = timeout
        self.ssl = ssl.create_default_context()

    def _call(self, method: str, path: str, body: bytes | None = None, headers=None):
        h = {"Accept": "application/json"}
        if self.token:
            h["Authorization"] = f"Bearer {self.token}"
        h.update(headers or {})
        req = urllib.request.Request(self.base + path, data=body, method=method, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout, context=self.ssl) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as e:
            try:
                payload = json.loads(e.read() or b"{}")
            except ValueError:
                payload = {}
            raise ApiError(e.code, payload) from None
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            raise ServiceDown(type(e).__name__) from None
        return json.loads(raw) if raw else {}

    def _json(self, method: str, path: str, payload: dict, headers=None):
        h = {"Content-Type": "application/json"}
        h.update(headers or {})
        return self._call(method, path, json.dumps(payload).encode(), h)

    # --- endpoints -----------------------------------------------------
    def health(self) -> dict:
        return self._call("GET", "/v1/health")

    def pair(self, code: str, device_name: str) -> dict:
        return self._json("POST", "/v1/pair", {"code": code, "device_name": device_name})

    def agents(self) -> dict:
        return self._call("GET", "/v1/agents")

    def put_audio(
        self, job_id: str, wav: bytes, agent: str, incomplete: bool, thread: str | None = None
    ) -> dict:
        headers = {
            "Content-Type": "audio/wav",
            "X-Shell-Agent": agent,
            "X-Shell-Incomplete": "true" if incomplete else "false",
        }
        if thread:
            headers["X-Shell-Thread"] = thread  # a follow-up in the same conversation
        return self._call("PUT", f"/v1/jobs/{job_id}/audio", wav, headers)

    def job(self, job_id: str) -> dict:
        return self._call("GET", f"/v1/jobs/{job_id}")

    def ask(self, job_id, text, agent, revision, confirmed, key) -> dict:
        body = {
            "text": text,
            "selected_agent": agent,
            "transcript_revision": revision,
            "addressee_confirmed": confirmed,
        }
        return self._json("POST", f"/v1/jobs/{job_id}/ask", body, {"Idempotency-Key": key})

    def retry(self, job_id: str, key: str) -> dict:
        return self._call("POST", f"/v1/jobs/{job_id}/retry", b"", {"Idempotency-Key": key})

    def delete(self, job_id: str) -> dict:
        return self._call("DELETE", f"/v1/jobs/{job_id}")
