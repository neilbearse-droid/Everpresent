"""Statistics for judging a fix: did the fixed questions move more than the
control did, and is that more than chance?

Answers are not independent draws. They cluster by question (and by engine
within a question): one question's answers rise and fall together. A test
that treats every answer as its own coin flip is too confident, so the unit
resampled here is the question. Pure functions, no DB.
"""

import math
import random
from bisect import bisect_left
from collections.abc import Sequence
from itertools import accumulate

# One question's answers in the two windows:
# (hits before, answers before, hits after, answers after).
Cell = tuple[int, int, int, int]

DRAWS = 2000
# With fewer questions than this on a side, resampling whole questions says
# little about the noise inside each one (with a single question, nothing),
# so each resampled question's answers are redrawn as well.
MIN_CLUSTERS = 8
# Control questions needed before their spread is used as an estimate of how
# much any one question drifts between two windows on its own.
MIN_DRIFT_QUESTIONS = 4
ALPHA = 0.05


def _binomial_cdf(k: int, n: int) -> list[float]:
    """Cumulative chances of 0..n hits in n answers at the observed rate k/n,
    for redrawing a window by one uniform number."""
    p = k / n
    return list(accumulate(math.comb(n, j) * p**j * (1 - p) ** (n - j) for j in range(n + 1)))


def _redraw(rng: random.Random, cdf: list[float]) -> int:
    return min(bisect_left(cdf, rng.random()), len(cdf) - 1)


def _pooled_change(cells: Sequence[Cell], picked: Sequence[int], rng: random.Random | None,
                   cdfs: Sequence[tuple[list[float], list[float]]] = ()) -> float | None:
    """After-rate minus before-rate over the picked questions, pooled by
    answers. With `rng`, each question's hits are redrawn at its own rate."""
    kb = nb = ka = na = 0
    for i in picked:
        b_k, b_n, a_k, a_n = cells[i]
        if rng is not None:
            b_k = _redraw(rng, cdfs[i][0]) if b_n else 0
            a_k = _redraw(rng, cdfs[i][1]) if a_n else 0
        kb, nb, ka, na = kb + b_k, nb + b_n, ka + a_k, na + a_n
    if not nb or not na:
        return None
    return ka / na - kb / nb


def question_drift(cells: Sequence[Cell]) -> list[float]:
    """How far each question's own change sits from the pooled change of all
    of them.

    Questions drift between two windows for reasons of their own (a news
    story, a new page somewhere). A fix on one or two questions gives no way
    to see that drift in the fixed questions themselves, so it is read off
    the control questions, which were not touched. The spread includes the
    control questions' own sampling noise, which makes the range a little
    too wide rather than too narrow: taking that noise out (tried, by
    moments) left one-question fixes passing by chance about twice as often
    as they should. Empty when there are too few questions to estimate it.
    """
    live = [c for c in cells if c[1] and c[3]]
    if len(live) < MIN_DRIFT_QUESTIONS:
        return []
    pooled = _pooled_change(live, range(len(live)), None) or 0.0
    return [ak / an - bk / bn - pooled for bk, bn, ak, an in live]


def did_interval(treated: Sequence[Cell], control: Sequence[Cell], *, seed: int | str,
                 paired: bool = False, draws: int = DRAWS) -> dict | None:
    """The difference-in-differences (treated change minus control change, in
    percentage points) with a 95% range and a two-sided p-value, from a
    bootstrap over questions. Seeded, so the same data and seed give the
    same answer on every read.

    `paired` means the two lists describe the same questions in the same
    order (an engine-wide fix, controlled by the other engines on the same
    questions): a question is then drawn once for both sides, which keeps
    what the two sides share.

    With few fixed questions (under MIN_CLUSTERS) and an unpaired control,
    each resampled fixed question also takes a drift drawn from the control
    questions (question_drift): one question's answers can move by
    themselves, and the range has to allow for it.

    None when either side has no answers in a window, or when too many
    resamples come out empty to give a range.
    """
    every_t, every_c = range(len(treated)), range(len(control))
    t0 = _pooled_change(treated, every_t, None)
    c0 = _pooled_change(control, every_c, None)
    if t0 is None or c0 is None:
        return None
    if paired and len(treated) != len(control):
        raise ValueError("paired cells must describe the same questions")
    rng = random.Random(f"did:{seed}")
    redraw_t = rng if len(treated) < MIN_CLUSTERS else None
    redraw_c = rng if len(control) < MIN_CLUSTERS else None

    def tables(cells: Sequence[Cell]) -> list[tuple[list[float], list[float]]]:
        return [(_binomial_cdf(bk, bn) if bn else [], _binomial_cdf(ak, an) if an else [])
                for bk, bn, ak, an in cells]

    cdf_t = tables(treated) if redraw_t else []
    cdf_c = tables(control) if redraw_c else []
    drift = question_drift(control) if redraw_t and not paired else []
    answers_t = [bn + an for _bk, bn, _ak, an in treated]
    diffs: list[float] = []
    for _ in range(draws):
        pick_t = rng.choices(every_t, k=len(treated))
        pick_c = pick_t if paired else rng.choices(every_c, k=len(control))
        t = _pooled_change(treated, pick_t, redraw_t, cdf_t)
        c = _pooled_change(control, pick_c, redraw_c, cdf_c)
        if t is None or c is None:
            continue
        if drift:
            weight = sum(answers_t[i] for i in pick_t)
            t += sum(answers_t[i] / weight * rng.choice(drift) for i in pick_t)
        diffs.append(t - c)
    if 2 * len(diffs) < draws:
        return None
    diffs.sort()
    n = len(diffs)
    low, high = diffs[int(0.025 * n)], diffs[min(n - 1, int(0.975 * n))]
    at_or_below = sum(1 for d in diffs if d <= 0)
    at_or_above = sum(1 for d in diffs if d >= 0)
    p = min(1.0, 2 * (min(at_or_below, at_or_above) + 1) / (n + 1))
    return {"net_pts": round(100 * (t0 - c0), 1), "low_pts": round(100 * low, 1),
            "high_pts": round(100 * high, 1), "p_value": round(p, 4)}


def benjamini_hochberg(p_values: Sequence[float], alpha: float = ALPHA) -> list[bool]:
    """Which of several tests still count once they are read together
    (Benjamini-Hochberg: at most `alpha` of the ones kept are expected to be
    false). Returned in the order given."""
    m = len(p_values)
    order = sorted(range(m), key=lambda i: p_values[i])
    cutoff = 0
    for rank, i in enumerate(order, start=1):
        if p_values[i] <= alpha * rank / m:
            cutoff = rank
    keep = [False] * m
    for i in order[:cutoff]:
        keep[i] = True
    return keep
