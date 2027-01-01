"""Run-completion notifications (M5): the report lands in the inbox without
anyone touching a terminal.

The email is written for the client who receives it: the headline figure
first (the same one the Overview shows), then what changed, then the top
three things to do, then where to look. What the run did mechanically
(calls completed and failed, a run note) is one footer line for the
operator. No dollar figure appears anywhere: what a run costs is internal."""

import html as html_lib
import os
import re
from typing import Any

import structlog
from sqlmodel import Session

from api.emailer import Attachment, send_email, smtp_configured
from api.models import Run, Tenant
from api.reports import build_results_csv, build_summary_pdf
from api.runs_service import month_spend_usd

log = structlog.get_logger()

CAP_ALERT_THRESHOLD = 0.8  # §9: alert at 80%

_ALERT_MARKS = {"high": "Act", "medium": "Watch", "good": "Win"}
# A run note can carry an amount ("cap $50.00"); the email never does.
_MONEY = re.compile(r"\(?\s*(?:cap\s+)?(?:US)?\$\s?\d[\d,]*(?:\.\d+)?\s*\)?")


def _no_money(text: str) -> str:
    return re.sub(r"\s{2,}", " ", _MONEY.sub(" ", text)).strip()


def dashboard_url() -> str:
    """The public address of the app, from SITE_URL (the same variable the
    web service uses for its canonical link). Empty when it isn't set for
    this process: the email then carries no link rather than a guessed one."""
    base = os.environ.get("SITE_URL", "").strip().rstrip("/")
    return f"{base}/dashboard" if base.startswith(("https://", "http://")) else ""


def _headline(brief: dict[str, Any], tenant: Tenant) -> tuple[str, str]:
    """(sentence for the body, short form for the subject). Built from the
    briefing's own figures, so it is the number on the Overview."""
    w = brief.get("winning") or {}
    brand = brief.get("brand") or tenant.name
    if not w.get("answers") or w.get("rate") is None:
        return (f"There are not enough measured answers yet to give {brand} a rate. "
                "The first full picture arrives after a few runs.", "not enough data yet")
    rate, low, high = w["rate"], w.get("low"), w.get("high")
    sentence = f"{brand} is named in {rate}% of AI answers"
    if low is not None and high is not None:
        sentence += f" (the likely range is {low}% to {high}%, from {w['answers']} answers)"
    sentence += "."
    change = w.get("change") or {}
    verdict, delta = change.get("verdict"), change.get("delta")
    short = f"named in {rate}% of AI answers"
    if verdict == "up" and delta is not None:
        sentence += f" That is up {abs(delta)} points, a real change."
        short += f", up {abs(delta)} points"
    elif verdict == "down" and delta is not None:
        sentence += f" That is down {abs(delta)} points, a real change."
        short += f", down {abs(delta)} points"
    elif verdict == "no real change":
        sentence += " No real change in the last four weeks."
        short += ", no real change"
    else:
        sentence += " There are too few answers yet to say whether it has changed."
    return sentence, short


def _compose(
    tenant: Tenant, run: Run, brief: dict[str, Any] | None, changed: list[dict],
    allowance_pct: float | None, link: str,
) -> tuple[str, str, str]:
    """(subject, plain text, html). Pure: every input is already read."""
    counts = run.counts or {}
    finished = str(run.status) == "complete"
    if brief is not None:
        headline, short = _headline(brief, tenant)
    else:
        headline, short = ("The headline figure could not be read for this email; "
                           "the attached report has it."), "new results"
    if not finished:
        headline = ("This run did not finish, so the figures below are from the "
                    "answers already measured. ") + headline
    jobs = [p for p in (brief or {}).get("this_week") or [] if p.get("title")][:3]

    urgent = sum(1 for a in changed if a.get("severity") == "high")
    subject = f"{tenant.name}: {short}"
    if urgent:
        subject += f" · {urgent} to act on"
    if not finished:
        subject += " · run did not finish"

    footer = (f"Run #{run.id} {run.status}: {counts.get('completed', 0)} of "
              f"{counts.get('planned', 0)} calls completed, {counts.get('failed', 0)} failed.")
    if run.error:
        footer += f" Note: {_no_money(run.error)}"
    allowance = (
        f"{allowance_pct:.0%} of this month's measurement allowance is used. "
        "Runs pause when it reaches 100%." if allowance_pct is not None else "")

    # Plain text.
    lines = [headline]
    if changed:
        lines += ["", "WHAT CHANGED"]
        lines += [f"  - {_ALERT_MARKS.get(a.get('severity', ''), 'Note')}: {a['text']}"
                  for a in changed]
    if allowance:
        lines += ["", f"ALLOWANCE: {allowance}"]
    if jobs:
        lines += ["", "WHAT TO DO NEXT"]
        for i, p in enumerate(jobs, 1):
            area = f" ({p['area']})" if p.get("area") else ""
            lines.append(f"  {i}. {p['title']}{area}")
    elif brief is not None:
        lines += ["", "WHAT TO DO NEXT", "  Nothing is open on your list right now."]
    if link:
        lines += ["", f"Open the dashboard: {link}"]
    lines += ["", "The report (PDF) and the answer-level data (CSV) are attached.",
              "", "--", footer]
    text = "\n".join(lines)

    # HTML: the same content, one column, inline styles only (mail clients
    # drop stylesheets).
    e = html_lib.escape
    h2 = ('<h2 style="font-size:13px;letter-spacing:.04em;text-transform:uppercase;'
          'color:#636c7c;margin:24px 0 8px">')
    parts = [
        '<div style="font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;'
        'color:#0b1220;max-width:600px;margin:0 auto;padding:8px 4px;font-size:15px;'
        'line-height:1.5">',
        f'<p style="font-size:13px;color:#636c7c;margin:0 0 6px">{e(tenant.name)} · '
        'AI answer visibility</p>',
        f'<p style="font-size:19px;font-weight:600;line-height:1.35;margin:0">{e(headline)}</p>',
    ]
    if changed:
        parts.append(f"{h2}What changed</h2><ul style=\"margin:0;padding-left:20px\">")
        parts += [f"<li style=\"margin-bottom:6px\"><strong>"
                  f"{e(_ALERT_MARKS.get(a.get('severity', ''), 'Note'))}:</strong> "
                  f"{e(a['text'])}</li>" for a in changed]
        parts.append("</ul>")
    if allowance:
        parts.append(f"{h2}Allowance</h2><p style=\"margin:0\">{e(allowance)}</p>")
    if jobs:
        parts.append(f"{h2}What to do next</h2><ol style=\"margin:0;padding-left:20px\">")
        for p in jobs:
            area = (f' <span style="color:#636c7c">({e(p["area"])})</span>'
                    if p.get("area") else "")
            parts.append(f"<li style=\"margin-bottom:6px\">{e(p['title'])}{area}</li>")
        parts.append("</ol>")
    elif brief is not None:
        parts.append(f"{h2}What to do next</h2><p style=\"margin:0\">"
                     "Nothing is open on your list right now.</p>")
    if link:
        parts.append(
            f'<p style="margin:24px 0 0"><a href="{e(link, quote=True)}" '
            'style="background:#0b1220;color:#ffffff;text-decoration:none;'
            'padding:10px 16px;border-radius:6px;display:inline-block">Open the dashboard</a></p>')
    parts.append('<p style="margin:20px 0 0;color:#475163">The report (PDF) and the '
                 'answer-level data (CSV) are attached.</p>')
    parts.append('<p style="margin:24px 0 0;padding-top:12px;border-top:1px solid #e7e9ee;'
                 f'font-size:12px;color:#8a95a9">{e(footer)}</p></div>')
    return subject, text, "".join(parts)


def notify_run_complete(session: Session, run: Run, tenant: Tenant) -> bool:
    # Upgrade S3: the tenant's alert webhooks, whether or not email is set up.
    # It catches its own errors, so like the email it cannot fail the run.
    from api.webhooks import deliver_run_alerts

    deliver_run_alerts(session, run, tenant)
    if not tenant.notify_emails or not smtp_configured():
        return False
    assert tenant.id is not None and run.id is not None

    try:
        from api.briefing_service import briefing

        brief: dict[str, Any] | None = briefing(session, tenant.id)
    except Exception:  # noqa: BLE001 — the report still goes out without it
        log.exception("notify.briefing_failed", run_id=run.id)
        session.rollback()
        brief = None
    try:
        from api.dashboards_service import alerts

        changed = alerts(session, tenant.id)
    except Exception:  # noqa: BLE001 — the report still goes out without it
        log.exception("notify.alerts_failed", run_id=run.id)
        session.rollback()
        changed = []

    try:
        month_spend = month_spend_usd(session, tenant.id)
        cap = tenant.monthly_spend_cap_usd
        # A share of the allowance only: this email goes to the client's
        # addresses, and what a run costs is internal.
        allowance_pct = (month_spend / cap
                         if cap > 0 and month_spend >= CAP_ALERT_THRESHOLD * cap else None)
        subject, text, html = _compose(tenant, run, brief, changed, allowance_pct,
                                       dashboard_url())
        attachments = [
            Attachment(
                filename=f"everpresent-{tenant.slug}-run-{run.id}.pdf",
                content=build_summary_pdf(session, tenant, run),
                mime_type="application/pdf",
            ),
            Attachment(
                filename=f"everpresent-{tenant.slug}-run-{run.id}-results.csv",
                content=build_results_csv(session, tenant.id, run.id).encode("utf-8"),
                mime_type="text/csv",
            ),
        ]
        return send_email(
            to=tenant.notify_emails,
            subject=subject,
            body=text,
            html=html,
            attachments=attachments,
        )
    except Exception:  # noqa: BLE001 — notification failure must not fail the run
        log.exception("notify.failed", run_id=run.id, tenant=tenant.slug)
        return False
