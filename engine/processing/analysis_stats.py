"""Statistics behind the Analysis screen: what moved the pooled rate, how far
it generalises beyond the tracked questions, and how well two measurements of
one engine agree. Pure functions, no DB.

Everything here is built on the same pieces as the headline
(engine.processing.stats), so the numbers reconcile with it: the half rates
come from the weighted pool, and the "within" part of a change is the same
Mantel-Haenszel difference the headline's verdict reports."""

import math
import random
from collections import defaultdict

from engine.processing.stats import Stratum, _weighted, cmh, wilson_interval

# One family's answers for the change decomposition: its audience weight and
# its strata keyed by (surface, question).
FamilyStrata = tuple[float, dict[tuple[str, str], Stratum]]

# Fewer tracked questions than this and a range over questions is not
# estimated: resampling a handful of questions mostly repeats the same few.
MIN_QUESTIONS_FOR_BOOTSTRAP = 8
BOOTSTRAP_DRAWS = 2000
# Fixed, so the same data always gives the same range.
BOOTSTRAP_SEED = 20270101
# Cohen's kappa on fewer questions than this swings too much to print.
MIN_QUESTIONS_FOR_KAPPA = 20


def _shares(cells: dict[str, tuple[float, int, int]]) -> dict[str, float]:
    """Each family's share of a weighted pool, by the pool's own rule
    (stats._weighted): families with answers and a weight count by weight;
    if none has a weight, those with answers count equally."""
    live = {f: w for f, (w, _k, n) in cells.items() if n > 0 and w > 0}
    if not live:
        live = {f: 1.0 for f, (_w, _k, n) in cells.items() if n > 0}
    total = sum(live.values())
    return {f: w / total for f, w in live.items()}


def decompose_change(families: dict[str, FamilyStrata]) -> dict:
    """Split the move in the pooled rate between two halves into parts that
    add up exactly.

    change = rate_second - rate_first, each the audience-weighted pool.

    within: for each family, its share of the pool times its Mantel-Haenszel
    difference. That difference compares every (question, engine) with itself,
    so it is the move with the question mix held fixed. Summed over families
    it is the number the headline's change verdict reports.

    mix: what is left, per family: its raw contribution to the change
    (share x rate in the second half minus share x rate in the first) minus
    its within part. It is zero when both halves hold the same questions in
    the same proportions, and carries everything that changed only because
    different questions or engines were answered in each half.

    The within part splits further by question: each stratum's observed minus
    expected count, scaled the same way, so the questions' contributions sum
    to the within total. A question answered in one half only has no within
    part; its effect is in the mix. All values are fractions, not points."""
    first: dict[str, tuple[float, int, int]] = {}
    second: dict[str, tuple[float, int, int]] = {}
    tests: dict[str, dict] = {}
    for fam, (w, strata) in families.items():
        cells = list(strata.values())
        first[fam] = (w, sum(c[0] for c in cells), sum(c[1] for c in cells))
        second[fam] = (w, sum(c[2] for c in cells), sum(c[3] for c in cells))
        tests[fam] = cmh(cells)
    rate_first, _v1, n_first, k_first = _weighted(list(first.values()))
    rate_second, _v2, n_second, k_second = _weighted(list(second.values()))
    share_first, share_second = _shares(first), _shares(second)

    # The verdict's pool (stats.weighted_stratified_change_verdict): families
    # with a question asked in both halves, by weight, else equally.
    tested = {f: t for f, t in tests.items() if t["weight"] > 0}
    live = {f: families[f][0] for f in tested if families[f][0] > 0}
    if not live:
        live = {f: 1.0 for f in tested}
    total_w = sum(live.values())
    share_within = {f: w / total_w for f, w in live.items()}

    by_question: dict[str, float] = defaultdict(float)
    rows: list[dict] = []
    for fam, (_w, strata) in families.items():
        _w1, k1, n1 = first[fam]
        _w2, k2, n2 = second[fam]
        raw = (share_second.get(fam, 0.0) * (k2 / n2 if n2 else 0.0)
               - share_first.get(fam, 0.0) * (k1 / n1 if n1 else 0.0))
        share = share_within.get(fam, 0.0)
        within = share * tests[fam]["risk_difference"]
        if share:
            for (_surface, question), (a1, m1, a2, m2) in strata.items():
                if m1 <= 0 or m2 <= 0:
                    continue
                observed_minus_expected = a2 - m2 * (a1 + a2) / (m1 + m2)
                by_question[question] += (
                    share * observed_minus_expected / tests[fam]["weight"])
        rows.append({
            "family": fam,
            "share_first": share_first.get(fam, 0.0),
            "share_second": share_second.get(fam, 0.0),
            "share_within": share,
            "rate_first": k1 / n1 if n1 else None,
            "rate_second": k2 / n2 if n2 else None,
            "mentioned_first": k1, "answers_first": n1,
            "mentioned_second": k2, "answers_second": n2,
            "within_difference": tests[fam]["risk_difference"] if fam in tested else None,
            "within": within,
            "mix": raw - within,
            "total": raw,
        })
    within_total = sum(r["within"] for r in rows)
    change = rate_second - rate_first
    return {
        "rate_first": rate_first, "rate_second": rate_second, "change": change,
        "answers_first": n_first, "mentioned_first": k_first,
        "answers_second": n_second, "mentioned_second": k_second,
        "within": within_total,
        "mix": change - within_total,
        "families": rows,
        "questions": dict(by_question),
    }


def _percentile(ordered: list[float], q: float) -> float:
    """Linear-interpolated percentile of an already sorted list."""
    if len(ordered) == 1:
        return ordered[0]
    pos = q * (len(ordered) - 1)
    lo = math.floor(pos)
    hi = min(lo + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (pos - lo)


def cluster_bootstrap(questions: list[dict[str, tuple[int, int]]],
                      weights: dict[str, float], *, draws: int = BOOTSTRAP_DRAWS,
                      seed: int = BOOTSTRAP_SEED) -> dict | None:
    """A 95% range for the pooled rate that treats the QUESTIONS as a sample.

    Each item of `questions` is one question's answers: family -> (mentioned,
    answers). Each draw resamples the questions with replacement, keeps every
    question's answers together, and pools the draw by the same audience
    weights as the headline. The range is the 2.5th to 97.5th percentile of
    the draws. Seeded, so it is the same on every read of the same data (the
    caller passes the questions in a fixed order).

    Returns None with fewer than MIN_QUESTIONS_FOR_BOOTSTRAP questions.
    Otherwise {low, high, sd, draws} as fractions."""
    n_q = len(questions)
    if n_q < MIN_QUESTIONS_FOR_BOOTSTRAP:
        return None
    fams = sorted({f for q in questions for f in q})
    # One list per family, so a draw is summed with C-level lookups.
    named = [[q.get(f, (0, 0))[0] for q in questions] for f in fams]
    asked = [[q.get(f, (0, 0))[1] for q in questions] for f in fams]
    ws = [float(weights.get(f, 0)) for f in fams]
    rng = random.Random(seed)
    index = range(n_q)
    rates: list[float] = []
    for _ in range(draws):
        pick = rng.choices(index, k=n_q)
        cells = [(ws[i], sum(map(named[i].__getitem__, pick)),
                  sum(map(asked[i].__getitem__, pick))) for i in range(len(fams))]
        rate, _var, answers, _k = _weighted(cells)
        if answers:
            rates.append(rate)
    if not rates:
        return None
    rates.sort()
    mean = sum(rates) / len(rates)
    sd = math.sqrt(sum((r - mean) ** 2 for r in rates) / max(1, len(rates) - 1))
    return {"low": _percentile(rates, 0.025), "high": _percentile(rates, 0.975),
            "sd": sd, "draws": len(rates)}


def pooled_sd(cells: list[tuple[float, int, int]]) -> float:
    """The standard deviation behind the headline's own range: answers taken
    as independent, the question list taken as fixed."""
    _rate, var, _n, _k = _weighted(cells)
    return math.sqrt(var)


def agreement(pairs: list[tuple[bool, bool]]) -> dict:
    """How often two yes/no readings of the same questions agree.

    `pairs` is (first says yes, second says yes) per question. Returns the
    2x2 counts, the share that agree with its 95% Wilson range, and Cohen's
    kappa (agreement beyond what the two yes-rates would give by chance).
    Kappa is None below MIN_QUESTIONS_FOR_KAPPA questions, and None when both
    readings are constant, where chance agreement is total and kappa is
    undefined."""
    n = len(pairs)
    both = sum(1 for a, b in pairs if a and b)
    first_only = sum(1 for a, b in pairs if a and not b)
    second_only = sum(1 for a, b in pairs if b and not a)
    neither = n - both - first_only - second_only
    agree = both + neither
    low, high = wilson_interval(agree, n)
    kappa: float | None = None
    if n >= MIN_QUESTIONS_FOR_KAPPA:
        p_first = (both + first_only) / n
        p_second = (both + second_only) / n
        expected = p_first * p_second + (1 - p_first) * (1 - p_second)
        if expected < 1:
            kappa = (agree / n - expected) / (1 - expected)
    return {
        "questions": n, "both": both, "first_only": first_only,
        "second_only": second_only, "neither": neither,
        "agree": agree,
        "rate": agree / n if n else None,
        "low": low if n else None, "high": high if n else None,
        "kappa": kappa,
    }


def jaccard(a: set[str], b: set[str]) -> float | None:
    """Shared items over all items; None when both sets are empty."""
    union = a | b
    return len(a & b) / len(union) if union else None
