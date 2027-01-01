"""Golden regression set for the search-likelihood classifier. v4 reads the
observed search rate over a window, with a minimum count; the dual-query
divergence rule (v3.0.0, DECISIONS.md M3.1) had no noise floor and is gone
from the decision (sweep, stream E2)."""

from engine.processing.classify import (
    CLASSIFIER_VERSION,
    MIN_ANSWERS,
    WebSearchSignals,
    classify_web_search_likelihood,
    compute_divergence,
)


def test_buckets():
    # Pinned to the new rule (was: searched + cited + divergence >= 0.45).
    cases = [
        # (answers that searched, answers) -> bucket
        ((10, 10), "very_likely"),
        ((7, 10), "very_likely"),  # threshold inclusive
        ((5, 10), "likely"),
        ((4, 10), "likely"),       # threshold inclusive
        ((2, 10), "possible"),
        ((3, 20), "possible"),     # 15%, inclusive
        ((1, 10), "unlikely"),
        ((0, 10), "unlikely"),     # it could search and never did
        # Too few answers: no confident label either way.
        ((2, 2), "possible"),
        ((0, 2), "possible"),
        ((0, 0), "possible"),
        ((3, 3), "very_likely"),
        ((0, 3), "unlikely"),
    ]
    for (searched, answers), expected in cases:
        signals = WebSearchSignals(searched, answers)
        assert classify_web_search_likelihood(signals) == expected, signals
    assert MIN_ANSWERS == 3
    assert WebSearchSignals(0, 0).rate is None and WebSearchSignals(1, 4).rate == 0.25


def test_divergence_bounds_and_normalization():
    assert compute_divergence("same answer", "same  answer") == 0.0
    assert compute_divergence("", "") == 0.0
    assert compute_divergence("alpha beta gamma", "delta epsilon zeta") > 0.8
    mid = compute_divergence(
        "The best MBA is Smith, followed by Rotman.",
        "The best MBA is Rotman, followed by Ivey.",
    )
    assert 0.1 < mid < 0.6


def test_version_is_pinned():
    # Bumped with the rule: labels made before it are not comparable.
    assert CLASSIFIER_VERSION == "v4.0.0-search-rate"
