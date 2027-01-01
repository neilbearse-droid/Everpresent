"""The pre-flight test job: fetch the rival pages, run the trials, score them.

Runs on the default queue, never in a request. For each engine and arm the
existing adapter's `retrieve` is called with web search OFF and no persona,
on a prompt that holds the question and the numbered documents. Each call's
real cost is booked to the spend ledger as it returns (kind "preflight"), so
the monthly cap sees it, and the cap is checked again before every call.

Whatever goes wrong, the row ends as done or failed: never "running"."""

import asyncio
from collections.abc import Awaitable, Callable
from typing import Any

import httpx
import structlog
from sqlmodel import Session, select

from api.config import get_settings
from api.db import get_engine
from api.models import BrandProfile, PreflightTest, SpendEntry, Tenant, utcnow
from api.preflight_service import (
    EnginePlan,
    engines_for,
    estimate_call_cost,
    mark_failed,
)
from api.runs_service import month_spend_usd
from engine import preflight as pf
from engine.audit.presence import crawl_page, visible_html
from engine.netguard import guard_public_request
from engine.retrievers.html_extract import extract_text_and_links
from engine.retrievers.openai_api import BilledFailure
from worker.jobs import A_ADAPTERS, _billed_cost

log = structlog.get_logger()

FETCH_TIMEOUT_S = 20.0
# Calls in flight at once. Low: a test is a few dozen calls and the measured
# runs share the same provider limits.
CONCURRENCY = 3

# (url) -> (visible text, why it did not load). One of the two is empty.
Fetcher = Callable[[str], tuple[str, str]]


def fetch_page_text(client: httpx.Client, url: str) -> tuple[str, str]:
    """A page reduced to the text a visitor sees, or the reason there is
    none. The client must carry the public-address guard: these URLs come
    from engine citations and a client's form, not from us."""
    fetched = crawl_page(client, url)
    if "error" in fetched:
        return "", str(fetched["error"])
    status = fetched.get("http_status")
    if not isinstance(status, int) or status >= 400:
        return "", f"HTTP {status}"
    text, _links = extract_text_and_links(visible_html(fetched.get("html") or ""), ())
    text = text.strip()
    if len(text) < pf.MIN_DOC_CHARS:
        return "", "no readable text (the page may need a browser to render)"
    return text, ""


def _default_fetcher(client: httpx.Client) -> Fetcher:
    return lambda url: fetch_page_text(client, url)


def _guarded_client() -> httpx.Client:
    # Outsider-controlled URLs: public http(s) only, on every redirect hop.
    return httpx.Client(
        timeout=FETCH_TIMEOUT_S, follow_redirects=True,
        event_hooks={"request": [guard_public_request]},
    )


def load_rivals(rivals: list[dict[str, Any]], fetch: Fetcher) -> tuple[list[dict], dict[str, str]]:
    """Fetch the candidates, most cited first, until MAX_RIVALS have loaded.
    Returns the rival list with what happened to each, and the loaded texts
    keyed "r0", "r1", ... in loading order. A candidate that was not needed
    keeps `loaded: None`."""
    out: list[dict] = []
    texts: dict[str, str] = {}
    for rival in rivals:
        rival = dict(rival)
        if len(texts) < pf.MAX_RIVALS:
            try:
                text, why = fetch(str(rival["url"]))
            except Exception as exc:  # noqa: BLE001 — one bad page is dropped, not fatal
                text, why = "", type(exc).__name__
            rival["loaded"] = bool(text)
            if text:
                clipped = pf.clip(text)
                rival["chars"] = len(clipped)
                texts[f"r{len(texts)}"] = clipped
            else:
                log.info("preflight.rival_dropped", url=rival["url"], why=why[:200])
        out.append(rival)
    return out, texts


def _book(tenant_id: int, test_id: int, cost: float) -> None:
    """Book one call's cost to the ledger and to the test row, now, so the
    cap sees it while the rest of the test is still running."""
    if cost <= 0:
        return
    with Session(get_engine()) as session:
        session.add(SpendEntry(tenant_id=tenant_id, kind="preflight", cost_usd=cost))
        test = session.get(PreflightTest, test_id)
        if test is not None:
            test.cost_usd = round((test.cost_usd or 0.0) + cost, 6)
            session.add(test)
        session.commit()


def _month_spend(tenant_id: int) -> float:
    with Session(get_engine()) as session:
        return month_spend_usd(session, tenant_id)


async def run_trials(
    *, test_id: int, tenant_id: int, cap_usd: float, seed: int, question: str,
    arms: dict[str, str], rival_texts: dict[str, str], engines: list[EnginePlan],
    brand_name: str, aliases: list[str],
    retrievers: dict[str, Callable[..., Awaitable[Any]]] | None = None,
) -> list[dict[str, Any]]:
    """Every trial of a test. `arms` maps the arm name to the client-side
    text for it (the draft, and the current page when one was given)."""
    settings = get_settings()
    semaphore = asyncio.Semaphore(CONCURRENCY)
    reserved = {"usd": 0.0}
    rival_keys = list(rival_texts)

    async def one(engine: EnginePlan, arm: str, trial: int) -> dict[str, Any]:
        adapter = A_ADAPTERS[engine.surface]
        retrieve = (retrievers or {}).get(engine.surface) or adapter.module.retrieve
        order = pf.trial_order(seed, trial, rival_keys)
        prompt = pf.trial_prompt(question, arms[arm], rival_texts, order)
        base: dict[str, Any] = {"engine": engine.surface, "arm": arm, "trial": trial,
                                "order": order, "model": engine.model}
        estimate = estimate_call_cost(engine, len(prompt))
        async with semaphore:
            # No awaits between the read and the reservation, so two calls
            # cannot both pass on the same headroom.
            if _month_spend(tenant_id) + reserved["usd"] + estimate > cap_usd:
                return {**base, "ok": False, "skipped": True,
                        "error": "not run: the monthly spend cap was reached"}
            reserved["usd"] += estimate
            try:
                outcome = await retrieve(
                    "",  # no persona: the documents are the only context
                    prompt,
                    api_key=getattr(settings, adapter.key_attr),
                    model=engine.model,
                    timeout_s=getattr(settings, adapter.timeout_attr),
                    # The pages are supplied, so the model must not search.
                    web_search=False,
                    force_search=False,
                )
            except Exception as exc:  # noqa: BLE001 — a failed call is a failed trial
                # A provider that answered with nothing usable still billed it.
                billed = (_billed_cost(adapter, engine.model, exc.parsed)
                          if isinstance(exc, BilledFailure) else 0.0)
                reserved["usd"] -= estimate
                _book(tenant_id, test_id, billed)
                return {**base, "ok": False, "cost_usd": billed,
                        "error": "the engine call failed",
                        "error_detail": f"{type(exc).__name__}: {exc}"[:300]}
            cost = _billed_cost(adapter, engine.model, outcome.parsed)
            reserved["usd"] -= estimate
            _book(tenant_id, test_id, cost)
        answer = outcome.parsed.text or ""
        return {**base, "ok": True, "cost_usd": cost, "answer": answer,
                **pf.read_answer(answer, order, brand_name, aliases)}

    return list(await asyncio.gather(*[
        one(engine, arm, trial)
        for engine in engines for arm in arms for trial in range(pf.TRIALS_PER_ARM)
    ]))


def _execute(
    test_id: int, fetch: Fetcher | None,
    retrievers: dict[str, Callable[..., Awaitable[Any]]] | None,
) -> None:
    # Phase 1: read what the test needs and mark it running, then let the
    # connection go. None is held across the fetches or the engine calls.
    with Session(get_engine()) as session:
        test = session.get(PreflightTest, test_id)
        if test is None or test.status != "queued":
            return
        tenant = session.get(Tenant, test.tenant_id)
        if tenant is None or tenant.id is None:
            mark_failed(session, test, "The account no longer exists.")
            return
        test.status = "running"
        session.add(test)
        session.commit()
        brand = session.exec(
            select(BrandProfile).where(BrandProfile.tenant_id == tenant.id)
        ).first()
        brand_name = brand.brand_name if brand else tenant.name
        aliases = list(brand.aliases) if brand else []
        engines = engines_for(session, tenant)
        tenant_id, cap_usd = tenant.id, tenant.monthly_spend_cap_usd
        question, candidate = test.question, test.candidate_text
        current_url, rivals = test.current_url, list(test.rivals or [])

    def finish(status: str, error: str = "", **fields: Any) -> None:
        with Session(get_engine()) as session:
            row = session.get(PreflightTest, test_id)
            if row is None:
                return
            for name, value in fields.items():
                setattr(row, name, value)
            row.status = status
            row.error = error[:500]
            row.finished_at = utcnow()
            session.add(row)
            session.commit()

    if not engines:
        finish("failed", "No engine is set up for a pre-flight test.")
        return

    # Phase 2: the pages, fetched now, through the guarded client.
    current_text = current_note = ""
    if fetch is None:
        with _guarded_client() as client:
            rivals, rival_texts = load_rivals(rivals, _default_fetcher(client))
            if current_url:
                current_text, current_note = fetch_page_text(client, current_url)
    else:
        rivals, rival_texts = load_rivals(rivals, fetch)
        if current_url:
            current_text, current_note = fetch(current_url)
    if len(rival_texts) < pf.MIN_RIVALS:
        finish("failed",
               f"Only {len(rival_texts)} of the pages engines cite for this question could "
               f"be loaded. The test needs at least {pf.MIN_RIVALS} to put your text "
               "beside, so it was not run.", rivals=rivals)
        return

    arms = {pf.ARM_DRAFT: pf.clip(candidate)}
    if current_text:
        arms[pf.ARM_CURRENT] = pf.clip(current_text)

    # Phase 3: the trials. The test's id seeds the document orders.
    trials = asyncio.run(run_trials(
        test_id=test_id, tenant_id=tenant_id, cap_usd=cap_usd, seed=test_id,
        question=question, arms=arms, rival_texts=rival_texts, engines=engines,
        brand_name=brand_name, aliases=aliases, retrievers=retrievers,
    ))

    summary = pf.summarize(trials, list(rival_texts))
    summary["trials_per_arm"] = pf.TRIALS_PER_ARM
    summary["candidate_chars_tested"] = len(arms[pf.ARM_DRAFT])
    # Every document gets the same budget; say so when the text was cut.
    summary["candidate_truncated"] = len(candidate.strip()) > len(arms[pf.ARM_DRAFT])
    notes: list[str] = []
    if current_url and not current_text:
        notes.append("Your current page could not be loaded, so only the new text was "
                     "tested.")
        log.info("preflight.current_not_loaded", test_id=test_id, why=current_note[:200])
    if any(t.get("skipped") for t in trials):
        notes.append("The monthly spend cap was reached part-way, so some trials were "
                     "not run.")
    if any(not t.get("ok") and not t.get("skipped") for t in trials):
        notes.append("Some engine calls failed; they are counted as failed, not as "
                     "trials your text lost.")
    summary["notes"] = notes

    if not any(t.get("ok") for t in trials):
        capped = any(t.get("skipped") for t in trials)
        finish("failed",
               "The monthly spend cap was reached before any trial could run." if capped
               else "Every engine call failed, so there is no result. Try again later.",
               rivals=rivals, trials=trials, summary={})
        return
    finish("done", rivals=rivals, trials=trials, summary=summary)
    log.info("preflight.done", test_id=test_id, trials=len(trials))


def run_preflight(
    test_id: int, *, fetch: Fetcher | None = None,
    retrievers: dict[str, Callable[..., Awaitable[Any]]] | None = None,
) -> None:
    """The job. `fetch` and `retrievers` are for tests; a queued job passes
    neither and uses the guarded HTTP client and the real adapters."""
    try:
        _execute(test_id, fetch, retrievers)
    except BaseException as exc:  # noqa: BLE001 — the row must not stay "running"
        # BaseException too: a worker told to stop mid-job raises SystemExit.
        log.error("preflight.failed", test_id=test_id, error=f"{type(exc).__name__}: {exc}"[:300])
        try:
            with Session(get_engine()) as session:
                test = session.get(PreflightTest, test_id)
                if test is not None and test.status in ("queued", "running"):
                    mark_failed(session, test, "The test stopped on an error. Start it again.")
        except Exception:  # noqa: BLE001 — the stale-test sweep is the backstop
            log.error("preflight.mark_failed_error", test_id=test_id)
        if not isinstance(exc, Exception):
            raise
