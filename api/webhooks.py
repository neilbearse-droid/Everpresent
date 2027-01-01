"""Alert webhooks: after a run, post what changed to the addresses a tenant
has registered, so the alerts reach a Slack or Teams channel or the tenant's
own system and not only the inbox.

Two kinds. "slack" posts {"text": ...}, the body a Slack incoming webhook
takes. "json" posts our own body and signs it: the `X-EverPresent-Signature`
header is "sha256=" followed by the HMAC-SHA256 of the exact bytes sent,
keyed with the endpoint's secret, so the receiver can tell the post is ours.

The address is the tenant's, so it is treated as hostile: https only, and it
must resolve to a public address both when it is saved and again on every
delivery (engine/netguard.py), because a name can be re-pointed at an
internal address after it was accepted. Redirects are not followed at all.
Five seconds, two attempts, and a failure is written to the endpoint's
last_status and never raised: like the email, a webhook must not fail a run.
No payload carries a dollar figure."""

import hashlib
import hmac
import json
import secrets
from typing import Any

import httpx
import structlog
from sqlmodel import Session, col, select

from api.models import Run, Tenant, WebhookEndpoint, utcnow
from api.notifications import _ALERT_MARKS, _headline, _no_money, dashboard_url
from engine.netguard import BlockedAddressError, check_public_url, guard_public_request

log = structlog.get_logger()

MAX_ENDPOINTS = 5
KINDS = ("slack", "json")
EVENTS = ("alerts",)
TIMEOUT_SECONDS = 5.0
ATTEMPTS = 2
MAX_URL_CHARS = 500
SIGNATURE_HEADER = "X-EverPresent-Signature"
EVENT_HEADER = "X-EverPresent-Event"


class WebhookError(ValueError):
    """An address or a kind the tenant has to correct."""


def validate_url(url: str) -> str:
    """The address as it will be stored, or WebhookError saying what is wrong."""
    url = (url or "").strip()
    if not url or len(url) > MAX_URL_CHARS:
        raise WebhookError(f"Give an address of at most {MAX_URL_CHARS} characters.")
    try:
        parsed = httpx.URL(url)
    except (httpx.InvalidURL, ValueError, TypeError) as exc:
        raise WebhookError("That is not a valid address.") from exc
    if parsed.scheme != "https":
        raise WebhookError("The address must start with https://")
    if parsed.userinfo:
        raise WebhookError("The address must not contain a user name or password.")
    try:
        check_public_url(parsed)
    except BlockedAddressError as exc:
        raise WebhookError(
            "That address does not resolve to a public internet address, so nothing "
            "can be posted to it.") from exc
    return url


def new_secret() -> str:
    return "whsec_" + secrets.token_urlsafe(32)


def sign(secret: str, body: bytes) -> str:
    return "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


def mask_url(url: str) -> str:
    """An address as the Settings page shows it. A Slack webhook address is
    itself the credential, so only the host and the last characters appear."""
    try:
        host = httpx.URL(url).host
    except (httpx.InvalidURL, ValueError, TypeError):
        host = ""
    return f"https://{host}/…{url[-4:]}" if host else "…"


def endpoint_public(row: WebhookEndpoint) -> dict[str, Any]:
    return {"id": row.id, "kind": row.kind, "url": mask_url(row.url),
            "events": list(row.events or []), "active": row.active,
            "created_at": row.created_at, "last_status": row.last_status,
            "last_delivered_at": row.last_delivered_at}


def build_payload(tenant: Tenant, *, run_id: int | None, headline: str,
                  alerts: list[dict], test: bool = False) -> dict[str, Any]:
    """The event as data. The Slack text is rendered from this, so the two
    kinds always say the same thing."""
    return {
        "event": "alerts",
        "test": test,
        "account": tenant.name,
        "run_id": run_id,
        "headline": _no_money(headline),
        "alerts": [{"severity": a.get("severity", ""), "kind": a.get("kind", ""),
                    "text": _no_money(a.get("text", ""))} for a in alerts],
        "dashboard_url": dashboard_url() or None,
        "sent_at": utcnow().isoformat(),
    }


def _slack_escape(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def slack_text(payload: dict[str, Any]) -> str:
    e = _slack_escape
    lines = [f"*{e(payload['account'])}: AI answer visibility*"
             + (" (test message)" if payload.get("test") else ""),
             e(payload["headline"])]
    lines += [f"• {_ALERT_MARKS.get(a['severity'], 'Note')}: {e(a['text'])}"
              for a in payload["alerts"]]
    if payload.get("dashboard_url"):
        lines.append(f"<{payload['dashboard_url']}|Open the dashboard>")
    return "\n".join(lines)


def _request_for(endpoint: WebhookEndpoint, payload: dict[str, Any]
                 ) -> tuple[bytes, dict[str, str]]:
    headers = {"Content-Type": "application/json", "User-Agent": "EverPresent-Webhook/1"}
    if endpoint.kind == "slack":
        return json.dumps({"text": slack_text(payload)}).encode(), headers
    body = json.dumps(payload, separators=(",", ":")).encode()
    headers[EVENT_HEADER] = str(payload["event"])
    headers[SIGNATURE_HEADER] = sign(endpoint.secret, body)
    return body, headers


def _transport() -> httpx.BaseTransport | None:
    """None = the real network. Tests replace this with a mock transport."""
    return None


def _post(url: str, body: bytes, headers: dict[str, str]) -> str:
    """Send once or twice; returns the status line to store. Retried: no
    reply, a connection failure, a 5xx or a 429. Not retried: any other
    answer, and an address that is not public."""
    if not url.startswith("https://"):
        return "failed: the address is not https"
    status = "failed"
    for _attempt in range(ATTEMPTS):
        try:
            with httpx.Client(
                timeout=TIMEOUT_SECONDS, follow_redirects=False,
                event_hooks={"request": [guard_public_request]}, transport=_transport(),
            ) as client:
                resp = client.post(url, content=body, headers=headers)
        except BlockedAddressError:
            return "failed: the address is not a public internet address"
        except httpx.TimeoutException:
            status = f"failed: no reply within {TIMEOUT_SECONDS:g} seconds"
            continue
        except httpx.HTTPError:
            status = "failed: could not connect"
            continue
        if 200 <= resp.status_code < 300:
            return f"ok: HTTP {resp.status_code}"
        status = f"failed: HTTP {resp.status_code}"
        if 300 <= resp.status_code < 400:
            return status + " (redirects are not followed)"
        if resp.status_code < 500 and resp.status_code != 429:
            return status
    return status


def deliver(session: Session, endpoint: WebhookEndpoint, payload: dict[str, Any]) -> bool:
    """Post one event to one endpoint and record how it went. Never raises."""
    try:
        body, headers = _request_for(endpoint, payload)
        status = _post(endpoint.url, body, headers)
    except Exception:  # noqa: BLE001 — a webhook must not fail its caller
        log.exception("webhook.failed", endpoint_id=endpoint.id)
        status = "failed: could not be sent"
    ok = status.startswith("ok")
    try:
        endpoint.last_status = status[:200]
        if ok:
            endpoint.last_delivered_at = utcnow()
        session.add(endpoint)
        session.commit()
    except Exception:  # noqa: BLE001 — recording the outcome must not raise either
        log.exception("webhook.record_failed", endpoint_id=endpoint.id)
        session.rollback()
    return ok


def send_test(session: Session, tenant: Tenant, endpoint: WebhookEndpoint) -> bool:
    payload = build_payload(
        tenant, run_id=None, test=True,
        headline="This is a test from EverPresent. Alerts will arrive here after each run "
                 "that has something to report.",
        alerts=[{"severity": "medium", "kind": "test",
                 "text": "A sample alert, so you can see the shape."}])
    return deliver(session, endpoint, payload)


def deliver_run_alerts(session: Session, run: Run, tenant: Tenant) -> int:
    """After a run: post its alerts to every active endpoint of the tenant.
    Returns how many deliveries succeeded. A run with nothing to report posts
    nothing, so the channel stays worth reading. Never raises."""
    try:
        assert tenant.id is not None
        endpoints = [
            e for e in session.exec(
                select(WebhookEndpoint)
                .where(WebhookEndpoint.tenant_id == tenant.id,
                       WebhookEndpoint.active == True)  # noqa: E712
                .order_by(col(WebhookEndpoint.id))
            ).all() if "alerts" in (e.events or [])
        ]
        if not endpoints:
            return 0
        from api.dashboards_service import alerts

        changed = alerts(session, tenant.id)
        if not changed:
            return 0
        try:
            from api.briefing_service import briefing

            headline = _headline(briefing(session, tenant.id), tenant)[0]
        except Exception:  # noqa: BLE001 — the alerts still go out without it
            log.exception("webhook.headline_failed", run_id=run.id)
            session.rollback()
            headline = "New results are in."
        payload = build_payload(tenant, run_id=run.id, headline=headline, alerts=changed)
        return sum(1 for e in endpoints if deliver(session, e, payload))
    except Exception:  # noqa: BLE001 — a webhook must not fail the run
        log.exception("webhook.run_alerts_failed", run_id=run.id, tenant=tenant.slug)
        session.rollback()
        return 0
