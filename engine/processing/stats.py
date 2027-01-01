"""Honest statistics for AI-answer measurement.

AI answers vary run to run (fewer than 1 in 100 repeats return the same brand
list), so a single reading is noise. What is stable is how OFTEN the brand is
named across many answers. These helpers turn counts into a rate with a 95%
range and decide whether a change between two windows is real. Pure functions,
no DB."""

import math
from statistics import NormalDist

Z95 = 1.959964
# Below this many answers on either side, don't call a change at all.
MIN_ANSWERS_FOR_CHANGE = 30

# The level for ONE planned comparison (a fix's before/after): the usual 5%.
SINGLE_LOOK_ALPHA = 0.05
# The level for a verdict that is re-read on every run over a rolling window
# (the dashboards' "real change"). Each look at 5% adds up: a simulated steady
# brand (30% rate, 40 answers a run, three runs a week) showed a false
# "up"/"down" in nearly every simulated year. At this level the same
# simulation shows one in about 5% of years (0.001 gave about 11%;
# tests/test_sweep_stats.py pins the bound at 10%). The price is sensitivity:
# the smallest change that can be called grows by about half, and
# api/sample_plan_service.py plans with this same level so the two agree.
ROLLING_ALPHA = 0.0005
Z_ROLLING = NormalDist().inv_cdf(1 - ROLLING_ALPHA / 2)


def wilson_interval(k: int, n: int, z: float = Z95) -> tuple[float, float]:
    """95% Wilson score interval for k successes in n trials, as proportions.
    Well-behaved at small n and at 0% / 100% (unlike the normal interval)."""
    if n <= 0:
        return (0.0, 1.0)
    p = k / n
    denom = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / denom
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / denom
    lo = 0.0 if k == 0 else max(0.0, centre - half)
    hi = 1.0 if k == n else min(1.0, centre + half)
    return (lo, hi)


def two_proportion_p_value(k1: int, n1: int, k2: int, n2: int) -> float:
    """Two-sided p-value for H0: rate1 == rate2 (pooled z-test)."""
    if n1 <= 0 or n2 <= 0:
        return 1.0
    pooled = (k1 + k2) / (n1 + n2)
    se = math.sqrt(pooled * (1 - pooled) * (1 / n1 + 1 / n2))
    if se == 0:
        return 1.0
    z = (k2 / n2 - k1 / n1) / se
    return math.erfc(abs(z) / math.sqrt(2))


def rate_summary(k: int, n: int) -> dict:
    """Rate (percent) with its 95% range and sample size."""
    lo, hi = wilson_interval(k, n)
    return {
        "rate": round(100.0 * k / n, 1) if n else 0.0,
        "low": round(100.0 * lo, 1) if n else 0.0,
        "high": round(100.0 * hi, 1) if n else 0.0,
        "answers": n,
        "mentioned": k,
    }


def _p_round(p: float) -> float:
    """Six places: the rolling level and a Holm step below it are both far
    smaller than four places can show."""
    return round(p, 6)


def change_verdict(k_before: int, n_before: int, k_after: int, n_after: int,
                   alpha: float = SINGLE_LOOK_ALPHA) -> dict:
    """Is the move from `before` to `after` bigger than the noise?

    'up' / 'down' only when both sides have enough answers AND the two-sided
    p-value is below `alpha`; otherwise 'no real change' or 'not enough data'.
    The default level suits one planned comparison. A verdict that is re-read
    every run must pass ROLLING_ALPHA (and should hold the question mix fixed:
    stratified_change_verdict)."""
    if n_before < MIN_ANSWERS_FOR_CHANGE or n_after < MIN_ANSWERS_FOR_CHANGE:
        return {"verdict": "not enough data", "delta": None, "p_value": None}
    delta = round(100.0 * (k_after / n_after - k_before / n_before), 1)
    p = two_proportion_p_value(k_before, n_before, k_after, n_after)
    if p < alpha:
        verdict = "up" if delta > 0 else "down"
    else:
        verdict = "no real change"
    return {"verdict": verdict, "delta": delta, "p_value": _p_round(p)}


# One stratum of a before/after comparison: (mentioned_before, answers_before,
# mentioned_after, answers_after) for one question on one engine.
Stratum = tuple[int, int, int, int]


def cmh(strata: list[Stratum]) -> dict:
    """Cochran-Mantel-Haenszel test of one before/after difference shared by
    every stratum (no continuity correction).

    Each stratum is a 2x2 table: before/after by named/not named. Within a
    stratum the "after" count is compared with what it would be if the rate
    had not moved, so a window whose second half happens to ask easier
    questions, or lean on a friendlier engine, shows no change: the mix is
    held fixed. A stratum seen on one side only carries no information and
    drops out. Valid for many small strata (the variance is the exact
    hypergeometric one), which is what a question asked a few times a week
    gives.

    Returns the statistic (chi-square, 1 df), its p-value, the
    Mantel-Haenszel risk difference (after minus before, a fraction), the
    Mantel-Haenszel common odds ratio (None when undefined), and how many
    answers on each side sit in strata seen on both sides."""
    diff_sum = var = weight = 0.0
    or_num = or_den = 0.0
    n_before = n_after = used = 0
    for k1, n1, k2, n2 in strata:
        if n1 <= 0 or n2 <= 0:
            continue
        total = n1 + n2
        named = k1 + k2
        used += 1
        n_before += n1
        n_after += n2
        diff_sum += k2 - n2 * named / total          # observed minus expected
        weight += n1 * n2 / total
        if total > 1:
            var += n1 * n2 * named * (total - named) / (total * total * (total - 1))
        or_num += k2 * (n1 - k1) / total
        or_den += k1 * (n2 - k2) / total
    statistic = diff_sum * diff_sum / var if var > 0 else 0.0
    return {
        "statistic": statistic,
        "p_value": math.erfc(math.sqrt(statistic / 2)) if var > 0 else 1.0,
        "risk_difference": diff_sum / weight if weight > 0 else 0.0,
        "odds_ratio": or_num / or_den if or_den > 0 else None,
        "variance": var,
        "weight": weight,
        "strata": used,
        "answers_before": n_before,
        "answers_after": n_after,
    }


def _verdict(diff: float, p: float, alpha: float) -> dict:
    delta = round(100.0 * diff, 1)
    if p < alpha and delta != 0:
        verdict = "up" if delta > 0 else "down"
    else:
        verdict = "no real change"
    return {"verdict": verdict, "delta": delta, "p_value": _p_round(p)}


def stratified_change_verdict(strata: list[Stratum], alpha: float = ROLLING_ALPHA) -> dict:
    """change_verdict with the question mix held fixed: a CMH test over
    (question, engine) strata at the rolling level. `delta` is the
    Mantel-Haenszel difference in points: the average within-question move,
    not the difference of two pooled rates. Needs MIN_ANSWERS_FOR_CHANGE
    answers on each side in questions asked on both sides."""
    t = cmh(strata)
    if min(t["answers_before"], t["answers_after"]) < MIN_ANSWERS_FOR_CHANGE:
        return {"verdict": "not enough data", "delta": None, "p_value": None}
    return _verdict(t["risk_difference"], t["p_value"], alpha)


def weighted_stratified_change_verdict(groups: list[tuple[float, list[Stratum]]],
                                       alpha: float = ROLLING_ALPHA) -> dict:
    """The stratified verdict for a rate pooled across engine families by
    audience weight. Each group is (weight, that family's strata). The
    estimate is the weighted mean of the families' Mantel-Haenszel
    differences; its variance under "nothing moved" is the weighted sum of
    each family's CMH variance, so with one family this is the CMH test.
    A family with no question asked on both sides drops out; if every
    remaining weight is 0 they count equally, as in weighted_rate_summary."""
    tests = [(w, cmh(s)) for w, s in groups]
    tests = [(w, t) for w, t in tests if t["weight"] > 0]
    if (sum(t["answers_before"] for _w, t in tests) < MIN_ANSWERS_FOR_CHANGE
            or sum(t["answers_after"] for _w, t in tests) < MIN_ANSWERS_FOR_CHANGE):
        return {"verdict": "not enough data", "delta": None, "p_value": None}
    live = [(w, t) for w, t in tests if w > 0] or [(1.0, t) for _w, t in tests]
    total_w = sum(w for w, _t in live)
    diff = sum(w / total_w * t["risk_difference"] for w, t in live)
    var = sum((w / total_w) ** 2 * t["variance"] / t["weight"] ** 2 for w, t in live)
    p = math.erfc(abs(diff) / math.sqrt(var) / math.sqrt(2)) if var > 0 else 1.0
    return _verdict(diff, p, alpha)


def _shrunk(k: int, n: int) -> float:
    """Agresti-Coull proportion for a variance: 0 of 5 doesn't claim zero noise."""
    return (k + 2) / (n + 4)


def _weighted(cells: list[tuple[float, int, int]]) -> tuple[float, float, int, int]:
    """(rate, variance, answers, mentioned) for cells of (weight, mentioned,
    answers), pooled by weight over the cells that have answers and a weight.
    If every cell's weight is 0, they count equally rather than not at all."""
    live = [(w, k, n) for w, k, n in cells if n > 0 and w > 0]
    if not live:
        live = [(1.0, k, n) for _w, k, n in cells if n > 0]
    if not live:
        return 0.0, 0.0, 0, 0
    total_w = sum(w for w, _k, _n in live)
    rate = sum(w / total_w * k / n for w, k, n in live)
    var = sum((w / total_w) ** 2 * _shrunk(k, n) * (1 - _shrunk(k, n)) / n for w, k, n in live)
    return rate, var, sum(n for _w, _k, n in live), sum(k for _w, k, _n in live)


def weighted_rate_summary(cells: list[tuple[float, int, int]]) -> dict:
    """A rate pooled across engines by audience weight (api.engine_weights):
    Σ weight × rate over the engines with answers, normalised over those
    weights, with a 95% range from the weighted variance. Each cell is
    (weight, mentioned, answers). An engine with no answers drops out instead
    of pulling the number down; weight 0 is measured but not pooled."""
    rate, var, answers, mentioned = _weighted(cells)
    half = Z95 * math.sqrt(var)
    return {
        "rate": round(100.0 * rate, 1),
        "low": round(100.0 * max(0.0, rate - half), 1) if answers else 0.0,
        "high": round(100.0 * min(1.0, rate + half), 1) if answers else 0.0,
        "answers": answers,
        "mentioned": mentioned,
    }


def weighted_change_verdict(before: list[tuple[float, int, int]],
                            after: list[tuple[float, int, int]],
                            alpha: float = SINGLE_LOOK_ALPHA) -> dict:
    """change_verdict for two weighted pools: the difference of the weighted
    rates against the root of the summed weighted variances. Not stratified
    by question: the dashboards use weighted_stratified_change_verdict."""
    rb, vb, nb, _ = _weighted(before)
    ra, va, na, _ = _weighted(after)
    if nb < MIN_ANSWERS_FOR_CHANGE or na < MIN_ANSWERS_FOR_CHANGE:
        return {"verdict": "not enough data", "delta": None, "p_value": None}
    delta = round(100.0 * (ra - rb), 1)
    se = math.sqrt(vb + va)
    p = math.erfc(abs(ra - rb) / se / math.sqrt(2)) if se > 0 else 1.0
    if p < alpha:
        verdict = "up" if delta > 0 else "down"
    else:
        verdict = "no real change"
    return {"verdict": verdict, "delta": delta, "p_value": _p_round(p)}


Z_POWER80 = 0.8416  # one-sided z for 80% power


def answers_needed(
    p: float, delta: float, *, z_alpha: float = Z95, z_beta: float = Z_POWER80
) -> int:
    """Answers needed on EACH side of a before/after comparison to detect a
    change of `delta` (as a fraction, e.g. 0.10) from baseline rate `p` at
    80% power (two-proportion formula). `z_alpha` is the two-sided critical
    value: Z95 for one planned comparison, Z_ROLLING for the dashboards'
    rolling verdict. Clamped to [MIN_ANSWERS_FOR_CHANGE, 100000]."""
    p1 = min(max(p, 0.01), 0.99)
    p2 = min(max(p1 + delta, 0.01), 0.99)
    if p2 == p1:
        return 100_000
    pbar = (p1 + p2) / 2
    num = (z_alpha * math.sqrt(2 * pbar * (1 - pbar))
           + z_beta * math.sqrt(p1 * (1 - p1) + p2 * (1 - p2))) ** 2
    n = math.ceil(num / (p2 - p1) ** 2)
    return max(MIN_ANSWERS_FOR_CHANGE, min(n, 100_000))


def detectable_change(p: float, n_per_side: int, *, z_alpha: float = Z95) -> float | None:
    """Smallest change (percentage points) detectable with n answers per side
    at 80% power, or None when there's too little data to say."""
    if n_per_side < MIN_ANSWERS_FOR_CHANGE:
        return None
    for pts in range(1, 101):
        if answers_needed(p, pts / 100, z_alpha=z_alpha) <= n_per_side:
            return float(pts)
    return None


def chi_square_sf(x: float, df: int) -> float:
    """P(chi-square with `df` degrees of freedom > x): the regularised upper
    incomplete gamma function Q(df/2, x/2), by series below the mean and a
    continued fraction above it (no SciPy in this project)."""
    if df <= 0:
        return 1.0
    if x <= 0:
        return 1.0
    a, half = df / 2.0, x / 2.0
    log_norm = -half + a * math.log(half) - math.lgamma(a)
    if half < a + 1:
        term = total = 1.0 / a
        n = a
        for _ in range(1000):
            n += 1
            term *= half / n
            total += term
            if abs(term) < abs(total) * 1e-15:
                break
        return max(0.0, min(1.0, 1.0 - total * math.exp(log_norm)))
    tiny = 1e-300
    b = half + 1 - a
    c = 1 / tiny
    d = 1 / b
    h = d
    for i in range(1, 1000):
        an = -i * (i - a)
        b += 2
        d = an * d + b
        d = tiny if abs(d) < tiny else d
        c = b + an / c
        c = tiny if abs(c) < tiny else c
        d = 1 / d
        step = d * c
        h *= step
        if abs(step - 1) < 1e-15:
            break
    return max(0.0, min(1.0, h * math.exp(log_norm)))


# Run-to-run spread: fewer runs or answers than this and the label is "not
# enough data". A run with a handful of answers reads as 0% or 100% by chance.
SPREAD_MIN_RUNS = 4
SPREAD_MIN_ANSWERS_PER_RUN = 10
# The label is re-read every run like the change verdict, but a wrong
# "moves more than chance" costs less than a wrong "real change", and the
# runs it tests overlap heavily from one look to the next.
SPREAD_ALPHA = 0.01


def spread_verdict(runs: list[tuple[int, int]], alpha: float = SPREAD_ALPHA) -> dict:
    """Do per-run rates differ by more than sampling alone predicts?

    `runs` is (mentioned, answers) per run. The test is the chi-square test
    of one shared rate across the runs (binomial overdispersion): with ~50
    answers a run at 30%, max minus min over eight runs is about 18 points
    from sampling alone, so the raw swing says little. Returns verdict
    'steady' | 'varies' | 'not enough data', the p-value, the dispersion
    (chi-square over its degrees of freedom; about 1 when steady) and
    `noise_sd`, the run-to-run standard deviation in points that sampling
    alone predicts."""
    usable = [(k, n) for k, n in runs if n >= SPREAD_MIN_ANSWERS_PER_RUN]
    empty = {"verdict": "not enough data", "p_value": None, "dispersion": None,
             "noise_sd": None, "runs": len(usable)}
    if len(usable) < SPREAD_MIN_RUNS:
        return empty
    total_k = sum(k for k, _n in usable)
    total_n = sum(n for _k, n in usable)
    p = total_k / total_n
    mean_n = total_n / len(usable)
    if p in (0.0, 1.0):  # every run identical: nothing varies
        return {"verdict": "steady", "p_value": 1.0, "dispersion": 0.0,
                "noise_sd": 0.0, "runs": len(usable)}
    chi2 = sum((k - n * p) ** 2 / (n * p * (1 - p)) for k, n in usable)
    df = len(usable) - 1
    p_value = chi_square_sf(chi2, df)
    return {
        "verdict": "varies" if p_value < alpha else "steady",
        "p_value": _p_round(p_value),
        "dispersion": round(chi2 / df, 2),
        "noise_sd": round(100.0 * math.sqrt(p * (1 - p) / mean_n), 1),
        "runs": len(usable),
    }
