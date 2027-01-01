"""Recommendations that learn from measured outcomes.

Every fix a client ships is an experiment (api.fixes_service) and its
outcome is stored once the 28-day window is full (FixOutcome, written by
api.proof_service.refresh_outcomes). This module reads those outcomes back:

  the track record   for each kind of fix, how many final outcomes were read
                     against a tested control, and how many of them showed a
                     proven lift. Counted across every client; only the
                     counts cross a tenant boundary, never a name, a
                     question, a page or a row.
  the learned odds   the table's odds for the kind (api.impact), as recorded
                     on the measured fixes when they shipped, updated with
                     that record (api.impact.learned_odds). Used in ranking
                     only from LEARNING_MIN_TRIALS outcomes up, and never
                     more than LEARNING_MAX_STEP away from the table.

What counts as a trial: a final outcome whose status is proven, improved,
no_change or worse, with a control that was actually tested. Left out, and
counted by reason so the operator can see them: outcomes with no tested
control, ones that share their answers with another fix (the lift can't be
credited to either), ones an engine change made unreadable, ones with too
few answers, a rival's page change (someone else's experiment), fixes with
no kind or no recorded odds, outcomes measured before the strict verdicts
(api.impact.LEARNING_SINCE), and everything from the demo client.

Nothing is stored. The record is recounted from the outcomes each time, so
an outcome that is later deleted or marked not final simply drops out.
"""

import logging
from collections import defaultdict
from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass, field
from datetime import UTC, datetime
from typing import Any

from sqlmodel import Session, col, select

from api import impact as odds
from api.models import FixOutcome, Intervention, Tenant

log = logging.getLogger(__name__)

# A final outcome with one of these statuses, read against a tested control,
# is one trial. Only "proven" is a success: "improved" with a control is a
# rise that did not survive the correction for several fixes read together.
TRIAL_STATUSES = frozenset({"proven", "improved", "no_change", "worse"})
SUCCESS_STATUS = "proven"

# Why a final outcome is not a trial, in the order they are checked, with the
# sentence the calibration view shows.
LEFT_OUT: dict[str, str] = {
    "demo": "from the demo client",
    "before_strict_verdicts": (
        f"measured before {odds.LEARNING_SINCE.date().isoformat()}, under the older, "
        "looser verdict rule"),
    "rival": "a change on a rival's page, not a fix of this kind",
    "no_kind": "the fix was not logged from a recommendation, so it has no kind",
    "confounded": "an engine changed inside the window",
    "not_enough_data": "too few answers to read",
    "not_a_verdict": "the stored status is not a verdict",
    "no_control": "no control was tested against",
    "overlap": "shares its answers with another fix shipped in the same weeks",
    "no_recorded_odds": "logged before the table's odds were kept with the fix",
}


def kind_of(play: str, category: str) -> str:
    """The kind of fix: the play recorded on it, else its area of work."""
    return play or category or ""


@dataclass
class KindRecord:
    """The measured record for one kind of fix."""

    kind: str
    trials: int = 0
    successes: int = 0
    # The table's odds recorded on each trial's fix when it shipped.
    priors: list[float] = field(default_factory=list)
    left_out: dict[str, int] = field(default_factory=lambda: defaultdict(int))
    # Per tenant: [trials, successes]. Never leaves this module except as the
    # asking tenant's own pair, or as a count of tenants for the operator.
    by_tenant: dict[int, list[int]] = field(default_factory=lambda: defaultdict(lambda: [0, 0]))

    @property
    def prior(self) -> float:
        return sum(self.priors) / len(self.priors) if self.priors else 0.0

    def learned(self) -> dict[str, Any]:
        return odds.learned_odds(self.prior, self.trials, self.successes)

    def applied(self) -> dict[str, Any] | None:
        """What `_rank` attaches to a card of this kind: None unless the
        record is long enough to move the odds."""
        res = self.learned()
        if not res["applied"]:
            return None
        return {"kind": self.kind, "trials": self.trials, "successes": self.successes,
                "factor": res["factor"]}


def _as_utc(dt: datetime) -> datetime:
    return dt if dt.tzinfo else dt.replace(tzinfo=UTC)


def _recorded_odds(item: Intervention) -> float | None:
    value = (item.predicted or {}).get("odds")
    try:
        p = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    return p if 0.0 < p <= 1.0 else None


def track_record(session: Session) -> dict[str, KindRecord]:
    """Count the final outcomes by kind of fix, across every tenant."""
    from api.demo_client import SLUG as DEMO_SLUG
    from api.proof_service import shares_scope

    demo_ids = set(session.exec(select(col(Tenant.id)).where(Tenant.slug == DEMO_SLUG)).all())
    finals = session.exec(
        select(FixOutcome).where(col(FixOutcome.final) == True)  # noqa: E712
        .order_by(col(FixOutcome.id))
    ).all()
    if not finals:
        return {}
    fix_ids = sorted({o.intervention_id for o in finals})
    fixes = {i.id: i for i in session.exec(
        select(Intervention).where(col(Intervention.id).in_(fix_ids))).all()}
    # Each tenant's whole ledger, loaded once and only when an "improved"
    # outcome needs it: the stored outcome does not say why a rise was capped,
    # so the overlap is re-read the way the proof engine read it.
    ledgers: dict[int, list[Intervention]] = {}

    def overlaps(item: Intervention) -> bool:
        if item.tenant_id not in ledgers:
            ledgers[item.tenant_id] = list(session.exec(
                select(Intervention).where(Intervention.tenant_id == item.tenant_id)).all())
        return any(o.id != item.id and shares_scope(item, o)
                   for o in ledgers[item.tenant_id])

    records: dict[str, KindRecord] = {}
    for o in finals:
        item = fixes.get(o.intervention_id)
        if item is None or item.tenant_id != o.tenant_id:
            continue  # the fix was deleted: nothing to say what kind it was
        kind = kind_of(item.play, item.category)
        rec = records.setdefault(kind or "(no kind)", KindRecord(kind or "(no kind)"))
        primary = (o.signals or [{}])[0] if o.signals else {}
        recorded = _recorded_odds(item)
        if o.tenant_id in demo_ids:
            reason = "demo"
        elif _as_utc(o.measured_at) < odds.LEARNING_SINCE:
            reason = "before_strict_verdicts"
        elif item.subject:
            reason = "rival"
        elif not kind:
            reason = "no_kind"
        elif o.status == "confounded":
            reason = "confounded"
        elif o.status == "not_enough_data":
            reason = "not_enough_data"
        elif o.status not in TRIAL_STATUSES:
            reason = "not_a_verdict"
        elif primary.get("net_p_value") is None:
            # The difference from the control was never tested: there was no
            # control, or it had too few answers.
            reason = "no_control"
        elif o.status == "improved" and overlaps(item):
            reason = "overlap"
        elif recorded is None:
            reason = "no_recorded_odds"
        else:
            reason = ""
        if reason:
            rec.left_out[reason] += 1
            continue
        assert recorded is not None
        won = o.status == SUCCESS_STATUS
        rec.trials += 1
        rec.successes += won
        rec.priors.append(recorded)
        pair = rec.by_tenant[o.tenant_id]
        pair[0] += 1
        pair[1] += won
    return records


# ---- ranking ----------------------------------------------------------------
#
# The record in force while a playbook is being rebuilt. Outside a rebuild it
# is None and every play is scored on the table alone.
_ACTIVE: ContextVar[dict[str, KindRecord] | None] = ContextVar("learned_odds", default=None)


@contextmanager
def learned_ranking(session: Session) -> Iterator[None]:
    """Rank with the learned odds for the length of the block. If the record
    can't be read, the table's odds stand: learning never blocks a rebuild."""
    try:
        with session.begin_nested():
            records = track_record(session)
    except Exception:  # noqa: BLE001
        log.exception("learning: track record failed; ranking on the table's odds")
        records = {}
    token = _ACTIVE.set(records)
    try:
        yield
    finally:
        _ACTIVE.reset(token)


def learned_for(kind: str) -> dict[str, Any] | None:
    """{kind, trials, successes, factor} when measured outcomes have moved
    the odds for this kind of fix; None when the table's odds stand."""
    records = _ACTIVE.get()
    if not records or not kind:
        return None
    rec = records.get(kind)
    return rec.applied() if rec is not None else None


# ---- what is shown ----------------------------------------------------------

def _of(successes: int, trials: int) -> str:
    return f"{successes} of {trials}"


def track_record_line(trials: int, successes: int, own_trials: int = 0,
                      own_successes: int = 0) -> str:
    """The sentence on a card. Counts only, never a rate without them; empty
    below the minimum, so a card never reads "0 of 2"."""
    if trials < odds.LEARNING_MIN_TRIALS:
        return ""
    from api.proof_service import WINDOW_DAYS

    line = (f"Fixes like this, measured on this platform: {_of(successes, trials)} showed "
            f"a proven lift at {WINDOW_DAYS} days.")
    if own_trials:
        line += f" Your own fixes of this kind: {_of(own_successes, own_trials)}."
    return line


def client_track_record(session: Session, tenant_id: int) -> dict[str, Any]:
    """What a client may see: for each kind of fix with a long enough record,
    the pooled counts and their own. Nothing else about anyone else."""
    kinds: dict[str, dict[str, Any]] = {}
    for kind, rec in sorted(track_record(session).items()):
        if rec.trials < odds.LEARNING_MIN_TRIALS:
            continue
        own_trials, own_successes = rec.by_tenant.get(tenant_id, (0, 0))
        kinds[kind] = {
            "trials": rec.trials,
            "successes": rec.successes,
            "own_trials": own_trials,
            "own_successes": own_successes,
            "line": track_record_line(rec.trials, rec.successes, own_trials, own_successes),
        }
    return {
        "min_trials": odds.LEARNING_MIN_TRIALS,
        "kinds": kinds,
        "note": ("A track record across fixes of the same kind. It is not evidence about "
                 "your case: each card's evidence grade says what the advice rests on."),
    }


def calibration(session: Session, tenant_id: int | None = None) -> dict[str, Any]:
    """The operator's view: per kind of fix, what the table said, what was
    measured, what the ranking now uses, and what was left out and why. With
    `tenant_id`, that client's own counts beside the pooled ones."""
    rows = []
    for kind, rec in sorted(track_record(session).items()):
        res = rec.learned()
        own = rec.by_tenant.get(tenant_id, (0, 0)) if tenant_id is not None else (0, 0)
        left = {k: rec.left_out[k] for k in LEFT_OUT if rec.left_out.get(k)}
        rows.append({
            "kind": kind,
            "prior": res["prior"],
            "trials": rec.trials,
            "successes": rec.successes,
            "tenants": len(rec.by_tenant),
            "posterior": res["posterior"],
            "applied": res["applied"],
            "capped": res["capped"],
            "factor": res["factor"] if res["applied"] else None,
            "status": (f"x{res['factor']:g}" + (" (held at the limit)" if res["capped"] else "")
                       if res["applied"] else "table odds: not enough outcomes"),
            "own_trials": own[0],
            "own_successes": own[1],
            "left_out": left,
            "left_out_total": sum(left.values()),
        })
    return {
        "kinds": rows,
        "reasons": LEFT_OUT,
        "prior_strength": odds.LEARNING_PRIOR_STRENGTH,
        "min_trials": odds.LEARNING_MIN_TRIALS,
        "max_step": odds.LEARNING_MAX_STEP,
        "since": odds.LEARNING_SINCE.date().isoformat(),
    }
