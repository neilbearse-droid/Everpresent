"""Run-completion notifications (M5): the weekly report lands in the inbox
without anyone touching a terminal."""

import structlog
from sqlmodel import Session

from api.emailer import Attachment, send_email, smtp_configured
from api.models import Run, Tenant
from api.reports import build_results_csv, build_summary_pdf
from api.runs_service import month_spend_usd

log = structlog.get_logger()

CAP_ALERT_THRESHOLD = 0.8  # §9: alert at 80%


def notify_run_complete(session: Session, run: Run, tenant: Tenant) -> bool:
    if not tenant.notify_emails or not smtp_configured():
        return False
    assert tenant.id is not None and run.id is not None

    counts = run.counts or {}
    lines = [
        f"EverPresent run #{run.id} for {tenant.name} finished: {run.status}.",
        "",
        f"Calls: {counts.get('completed', 0)}/{counts.get('planned', 0)} completed, "
        f"{counts.get('failed', 0)} failed.",
        f"Mentions: {counts.get('mentions', 0)} · citations: {counts.get('citations', 0)} · "
        f"questions classified: {counts.get('classified_queries', 0)}.",
    ]
    if run.error:
        lines += ["", f"Note: {run.error}"]

    try:
        from api.dashboards_service import alerts

        changed = alerts(session, tenant.id)
    except Exception:  # noqa: BLE001 — the report still goes out without it
        log.exception("notify.alerts_failed", run_id=run.id)
        changed = []
    if changed:
        marks = {"high": "Urgent: ", "medium": "Watch: ", "good": "Good news: "}
        lines += ["", "WHAT CHANGED"]
        lines += [f"  - {marks.get(a['severity'], '')}{a['text']}" for a in changed]

    month_spend = month_spend_usd(session, tenant.id)
    cap = tenant.monthly_spend_cap_usd
    if cap > 0 and month_spend >= CAP_ALERT_THRESHOLD * cap:
        lines += [
            "",
            # No dollar figures: this email goes to the client's addresses,
            # and what a run costs is internal.
            f"SPEND ALERT: {month_spend / cap:.0%} of this month's measurement "
            "allowance is used. Runs pause when it reaches 100%.",
        ]
    lines += ["", "The summary PDF and per-result CSV are attached."]

    try:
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
            subject=(
                f"[EverPresent] {tenant.name}: "
                + (f"{sum(1 for a in changed if a['severity'] == 'high')} alert(s), "
                   if any(a["severity"] == "high" for a in changed) else "")
                + f"run #{run.id} {run.status}"
            ),
            body="\n".join(lines),
            attachments=attachments,
        )
    except Exception:  # noqa: BLE001 — notification failure must not fail the run
        log.exception("notify.failed", run_id=run.id, tenant=tenant.slug)
        return False
