"""Pre-flight test for content: what the request side does.

A client picks one of its tracked questions and a text (a saved draft or
pasted text) and, optionally, the page it has now. This module checks the
request, picks the rival pages from stored citations, applies the limits and
the spend cap, stores the test and shapes what a client may read of it. The
engine calls are made later, in the worker (worker/preflight.py).

The result is a simulation with the pages handed to the model. It says
whether the text wins a citation once retrieved, not whether engines will
retrieve it; `engine.preflight.CAVEAT` travels with every payload."""

from collections import Counter
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import urldefrag, urlparse

from sqlmodel import Session, col, func, select

from api.config import get_settings
from api.dashboards_service import _surface_label
from api.models import (
    BrandProfile,
    Citation,
    ContentDraft,
    PreflightTest,
    Query,
    Result,
    Tenant,
    utcnow,
)
from api.plans import limits_for, model_for
from api.runs_service import eligible_surfaces, month_spend_usd
from engine import preflight as pf
from engine.costs import (
    estimate_anthropic_cost_usd,
    estimate_gemini_cost_usd,
    estimate_openai_cost_usd,
)
from engine.processing.citations import domain_is_owned

# The engines a pre-flight can be run on: the three whose API takes a long
# prompt with search off. (surface, key setting, model setting, cost function.)
# The cost functions are the adapters' own (worker.jobs.A_ADAPTERS); they are
# named here so the request side does not import the worker.
ENGINES: tuple[tuple[str, str, str, Any], ...] = (
    ("openai_api", "openai_api_key", "openai_model", estimate_openai_cost_usd),
    ("claude_api", "anthropic_api_key", "claude_model", estimate_anthropic_cost_usd),
    ("gemini_api", "gemini_api_key", "gemini_model", estimate_gemini_cost_usd),
)

TESTS_PER_HOUR = 5
TESTS_PER_DAY = 20
RIVAL_WINDOW_DAYS = 28
# More candidates than MAX_RIVALS are kept, so a page that no longer loads
# can be replaced by the next most cited one.
RIVAL_CANDIDATES = 8
# A queued or running test older than this was lost with its worker (the job
# itself times out at 15 minutes). It is shown as failed, never as running.
STALE_AFTER = timedelta(minutes=30)

# Conservative sizes for the estimate made before anything is sent. English
# runs near four characters a token; three keeps the estimate high, which is
# the safe side for a spend cap. The output figure is above the adapters'
# answer cap, and doubled because a cut-off answer is asked once more.
_CHARS_PER_TOKEN = 3
_EST_OUTPUT_TOKENS = 2 * 1200

# Google's grounding links are redirects, not pages.
_SKIP_HOSTS = ("vertexaisearch.cloud.google.com",)


class PreflightUnavailable(RuntimeError):
    """The test cannot be started: a bad input, a limit, the spend cap or a
    missing configuration. The message is written for the client."""

    def __init__(self, message: str, status_code: int = 409) -> None:
        super().__init__(message)
        self.status_code = status_code


@dataclass(frozen=True)
class EnginePlan:
    surface: str
    model: str
    cost_fn: Any


def engines_for(session: Session, tenant: Tenant) -> list[EnginePlan]:
    """The engines a test runs on: those the deployment has a key for, among
    the ones this tenant is measured on, each with the plan's model, so the
    model that judges the draft is the model the client's numbers come from."""
    # The same gate as a run: a client whose AI processing is not approved has
    # nothing sent to any engine, a draft included.
    if not tenant.ai_processing_approved:
        return []
    settings = get_settings()
    measured = set(eligible_surfaces(session, tenant))
    tier = limits_for(tenant.plan).model_tier
    return [
        EnginePlan(surface, model_for(surface, tier, getattr(settings, model_attr)), cost_fn)
        for surface, key_attr, model_attr, cost_fn in ENGINES
        if surface in measured and getattr(settings, key_attr)
    ]


def estimate_call_cost(engine: EnginePlan, prompt_chars: int) -> float:
    """A high estimate of one trial's cost from the prompt's size."""
    return engine.cost_fn(engine.model, prompt_chars // _CHARS_PER_TOKEN + 200,
                          _EST_OUTPUT_TOKENS, 0)


def estimate_test_cost(engines: list[EnginePlan], question: str, arms: int) -> float:
    chars = pf.estimated_prompt_chars(question)
    return round(sum(estimate_call_cost(e, chars) for e in engines)
                 * arms * pf.TRIALS_PER_ARM, 6)


def _brand(session: Session, tenant: Tenant) -> BrandProfile | None:
    return session.exec(
        select(BrandProfile).where(BrandProfile.tenant_id == tenant.id)
    ).first()


def _own_domains(brand: BrandProfile | None) -> list[str]:
    return [d.lower().removeprefix("www.") for d in (brand.domains if brand else []) if d]


def _host(url: str) -> str:
    return (urlparse(url).hostname or "").lower().removeprefix("www.")


def check_current_url(url: str, own_domains: list[str]) -> str:
    """The client's current page, which must be on one of its own domains:
    this is an address our servers will fetch, and the only pages a client
    may point us at are its own."""
    url = urldefrag(url.strip())[0]
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise PreflightUnavailable("The current page must be a full http(s) address.", 400)
    if not own_domains:
        raise PreflightUnavailable(
            "No domains are on record for your brand, so a current page cannot be checked.", 400)
    if not domain_is_owned(_host(url), own_domains):
        raise PreflightUnavailable(
            "The current page must be on one of your own domains "
            f"({', '.join(sorted(own_domains))}).", 400)
    return url


def rival_candidates(
    session: Session, tenant_id: int, question: str, own_domains: list[str],
    now: datetime | None = None,
) -> list[dict[str, Any]]:
    """The pages engines cited most for this question in the last 28 days,
    the brand's own left out: what the text has to beat. Counted in answers
    (an answer that links a page twice counts once), most cited first."""
    since = (now or utcnow()) - timedelta(days=RIVAL_WINDOW_DAYS)
    rows = session.exec(
        select(Citation.url, Citation.domain, Citation.source_category, Citation.result_id)
        .join(Result, col(Result.id) == col(Citation.result_id))
        .where(Citation.tenant_id == tenant_id, Result.tenant_id == tenant_id,
               Result.query_text == question, col(Result.created_at) >= since)
    ).all()
    answers: dict[str, set[int]] = {}
    domains: dict[str, str] = {}
    for url, domain, category, result_id in rows:
        url = urldefrag(url or "")[0]
        host = _host(url)
        if urlparse(url).scheme not in ("http", "https") or not host or host in _SKIP_HOSTS:
            continue
        if category == "brand" or domain_is_owned(host, own_domains) \
                or domain_is_owned(domain or "", own_domains):
            continue
        answers.setdefault(url, set()).add(result_id)
        domains.setdefault(url, (domain or host).lower().removeprefix("www."))
    counts = Counter({url: len(ids) for url, ids in answers.items()})
    ranked = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))[:RIVAL_CANDIDATES]
    return [{"url": url, "domain": domains[url], "cited_answers": n,
             "loaded": None, "chars": 0} for url, n in ranked]


def _aware(stamp: datetime) -> datetime:
    return stamp if stamp.tzinfo else stamp.replace(tzinfo=UTC)


def _recent_tests(session: Session, tenant_id: int, since: datetime) -> int:
    return session.exec(
        select(func.count()).select_from(PreflightTest).where(
            PreflightTest.tenant_id == tenant_id,
            PreflightTest.created_at >= since,  # pyright: ignore[reportArgumentType]
        )
    ).one()


def create_test(
    session: Session, tenant: Tenant, *, query_id: int, draft_id: int | None = None,
    text: str = "", current_url: str = "", created_by: str = "",
) -> PreflightTest:
    """Check a request and store the test as queued, or raise
    PreflightUnavailable saying why not. Nothing is sent to any engine here."""
    assert tenant.id is not None
    query = session.get(Query, query_id)
    if query is None or query.tenant_id != tenant.id:
        raise PreflightUnavailable("Pick one of your tracked questions.", 404)

    if draft_id is not None:
        draft = session.get(ContentDraft, draft_id)
        if draft is None or draft.tenant_id != tenant.id:
            raise PreflightUnavailable("No such draft.", 404)
        body = (draft.body or "").strip()
        # The title is part of the page a reader (and a model) would see.
        candidate = body if body.startswith("#") or not draft.title \
            else f"# {draft.title}\n\n{body}"
        candidate = candidate[:pf.CANDIDATE_MAX_CHARS]
    else:
        candidate = (text or "").strip()
        if len(candidate) > pf.CANDIDATE_MAX_CHARS:
            raise PreflightUnavailable(
                f"The text is {len(candidate):,} characters; the limit is "
                f"{pf.CANDIDATE_MAX_CHARS:,}.", 400)
    if len(candidate) < pf.MIN_DOC_CHARS:
        raise PreflightUnavailable(
            f"The text is too short to test (under {pf.MIN_DOC_CHARS} characters).", 400)

    brand = _brand(session, tenant)
    own = _own_domains(brand)
    current = check_current_url(current_url, own) if current_url.strip() else ""

    engines = engines_for(session, tenant)
    if not engines:
        raise PreflightUnavailable(
            "A pre-flight test needs ChatGPT, Claude or Gemini among the engines you are "
            "measured on, and none is set up for it.")

    rivals = rival_candidates(session, tenant.id, query.text, own)
    if len(rivals) < pf.MIN_RIVALS:
        raise PreflightUnavailable(
            f"Engines cited {len(rivals)} outside "
            f"{'page' if len(rivals) == 1 else 'pages'} for this question in the last "
            f"{RIVAL_WINDOW_DAYS} days. The test needs at least {pf.MIN_RIVALS} to put "
            "your text beside, so it was not run.")

    now = utcnow()
    if _recent_tests(session, tenant.id, now - timedelta(hours=1)) >= TESTS_PER_HOUR:
        raise PreflightUnavailable(
            f"Test limit reached ({TESTS_PER_HOUR} an hour); try again later.", 429)
    if _recent_tests(session, tenant.id, now - timedelta(days=1)) >= TESTS_PER_DAY:
        raise PreflightUnavailable(
            f"Test limit reached ({TESTS_PER_DAY} a day); try again tomorrow.", 429)

    # A test is paid engine calls: it respects the monthly cap like every
    # other spend path. The worker checks again before each call, against
    # what has actually been booked by then.
    estimate = estimate_test_cost(engines, query.text, arms=2 if current else 1)
    if month_spend_usd(session, tenant.id) + estimate > tenant.monthly_spend_cap_usd:
        raise PreflightUnavailable(
            "The monthly spend cap would be crossed by this test, so it was not run.")

    test = PreflightTest(
        tenant_id=tenant.id, draft_id=draft_id, question=query.text,
        candidate_text=candidate, current_url=current, rivals=rivals,
        status="queued", created_by=created_by,
    )
    session.add(test)
    session.commit()
    session.refresh(test)
    return test


def mark_failed(session: Session, test: PreflightTest, error: str) -> None:
    test.status = "failed"
    test.error = error[:500]
    test.finished_at = utcnow()
    session.add(test)
    session.commit()


def reap_stale(session: Session, tenant_id: int) -> None:
    """A test whose worker died is marked failed, so nothing stays "running"
    on the client's screen for ever."""
    cutoff = utcnow() - STALE_AFTER
    for test in session.exec(
        select(PreflightTest).where(
            PreflightTest.tenant_id == tenant_id,
            col(PreflightTest.status).in_(["queued", "running"]),
        )
    ).all():
        if _aware(test.created_at) < cutoff:
            mark_failed(session, test, "The test did not finish. Start it again.")


# What a trial keeps for our own use only: the model id (a model-tier field),
# the cost, and the provider's raw error, which can name the model.
_INTERNAL_TRIAL_KEYS = frozenset({"model", "cost_usd", "error_detail"})
_ANSWER_CHARS = 4000


def _label_rival(rival: dict[str, Any]) -> str:
    parsed = urlparse(str(rival.get("url") or ""))
    path = parsed.path.rstrip("/")
    return f"{rival.get('domain') or parsed.hostname or ''}{path}"[:80]


def _client_summary(test: PreflightTest) -> dict[str, Any]:
    summary = dict(test.summary or {})
    if not summary:
        return {}
    loaded = [r for r in test.rivals or [] if r.get("loaded")]
    by_key = {f"r{i}": r for i, r in enumerate(loaded)}
    summary["engines"] = [
        {**row, "label": _surface_label(str(row.get("engine", "")))}
        for row in summary.get("engines") or []
    ]
    summary["rivals"] = [
        {**row, "url": by_key[row["key"]]["url"], "label": _label_rival(by_key[row["key"]])}
        for row in summary.get("rivals") or [] if row.get("key") in by_key
    ]
    return summary


def client_test(test: PreflightTest, *, detail: bool = False) -> dict[str, Any]:
    """A test as a client may see it: never what it cost, never the model
    id. Built field by field so a new column is not exposed by default."""
    data: dict[str, Any] = {
        "id": test.id,
        "draft_id": test.draft_id,
        "question": test.question,
        "current_url": test.current_url,
        "status": test.status,
        "error": test.error,
        "created_at": test.created_at,
        "finished_at": test.finished_at,
        "candidate_chars": len(test.candidate_text or ""),
        "rivals": [
            {"url": r.get("url", ""), "domain": r.get("domain", ""),
             "label": _label_rival(r), "loaded": r.get("loaded"),
             "chars": r.get("chars", 0), "cited_answers": r.get("cited_answers", 0)}
            for r in test.rivals or []
        ],
        "summary": _client_summary(test),
        "caveat": pf.CAVEAT,
    }
    if detail:
        data["candidate_text"] = test.candidate_text
        data["trials"] = [
            {**{k: v for k, v in t.items() if k not in _INTERNAL_TRIAL_KEYS},
             "label": _surface_label(str(t.get("engine", ""))),
             "answer": str(t.get("answer") or "")[:_ANSWER_CHARS]}
            for t in test.trials or []
        ]
    return data


def list_tests(session: Session, tenant_id: int, limit: int = 30) -> list[PreflightTest]:
    reap_stale(session, tenant_id)
    return list(session.exec(
        select(PreflightTest).where(PreflightTest.tenant_id == tenant_id)
        .order_by(col(PreflightTest.created_at).desc(), col(PreflightTest.id).desc())
        .limit(limit)
    ).all())


def overview(session: Session, tenant: Tenant) -> dict[str, Any]:
    """Everything the Drafts screen needs to offer a test: whether one can
    run, the questions to pick from, the limits, and the past tests."""
    assert tenant.id is not None
    engines = engines_for(session, tenant)
    questions = session.exec(
        select(Query).where(Query.tenant_id == tenant.id, Query.active == True)  # noqa: E712
        .order_by(col(Query.id))
    ).all()
    reason = ""
    if not engines:
        reason = ("A pre-flight test needs ChatGPT, Claude or Gemini among the engines you "
                  "are measured on, and none is set up for it.")
    elif not questions:
        reason = "There are no tracked questions to test against yet."
    return {
        "available": not reason,
        "reason": reason,
        "engines": [_surface_label(e.surface) for e in engines],
        "questions": [{"id": q.id, "text": q.text} for q in questions],
        "own_domains": _own_domains(_brand(session, tenant)),
        "trials_per_arm": pf.TRIALS_PER_ARM,
        "max_chars": pf.CANDIDATE_MAX_CHARS,
        "doc_chars": pf.DOC_CHAR_BUDGET,
        "per_hour": TESTS_PER_HOUR,
        "per_day": TESTS_PER_DAY,
        "caveat": pf.CAVEAT,
        "tests": [client_test(t) for t in list_tests(session, tenant.id)],
    }
