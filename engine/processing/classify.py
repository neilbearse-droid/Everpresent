"""Query Intelligence: does this engine search the web for this question, or
answer it from memory? (§1, §6.1)

The answer is read off what the engine did: the share of its recent answers
to the question, asked with search available and not forced, in which it ran
at least one search (`Result.web_search_calls > 0`). Buckets:

  very_likely  it searched in at least 70% of its answers
  likely       in at least 40%
  possible     in at least 15%, or there are too few answers to say
               (fewer than MIN_ANSWERS): no prescription is made from it
  unlikely     in under 15%: it answers this from memory

Why not the older rule (v3.0.0). That rule called retrieval "very likely"
when one search answer cited sources and differed from a separate no-search
answer by 0.45 or more on a token diff. Two independent answers to the same
question differ by more than that nearly always, with or without a search,
so the divergence term had no noise floor and the label collapsed to "did
this one answer search and cite". One answer is also one sample: an engine
that searches for a question half the time read "very likely" or "unlikely"
depending on the run. The rate over a window has a sample size, and the
label waits for one.

The thresholds are a judgement, not a calibration: 70% and 15% leave a wide
middle so that a fix is prescribed for "searches" or "memory" only when the
engine does one of them most of the time. They are pinned by
tests/test_classify.py. `compute_divergence` is kept for reference: the
caller may store it in `signals`, and it takes no part in the decision."""

from dataclasses import dataclass
from difflib import SequenceMatcher

CLASSIFIER_VERSION = "v4.0.0-search-rate"

# Answers needed before a rate is called anything but "possible". Three is the
# least that can tell "always" from "never" without one odd answer deciding.
MIN_ANSWERS = 3
RATE_VERY_LIKELY = 0.7
RATE_LIKELY = 0.4
RATE_POSSIBLE = 0.15

BUCKETS = ("very_likely", "likely", "possible", "unlikely")


@dataclass
class WebSearchSignals:
    searched: int  # answers in the window that ran at least one search
    answers: int   # answers in the window (search available, not forced)

    @property
    def rate(self) -> float | None:
        """The observed search rate, or None with no answers."""
        return round(self.searched / self.answers, 4) if self.answers else None


def compute_divergence(search_text: str, nosearch_text: str) -> float:
    """1 - token-level similarity; deterministic and cheap. Token-level (not
    character-level) so completely different answers score near 1.0 instead
    of being credited for shared letters. Reference only: it has no noise
    floor (see the module docstring), so nothing is decided on it."""
    a = search_text.lower().split()
    b = nosearch_text.lower().split()
    if not a and not b:
        return 0.0
    # autojunk=False: answers can exceed the 200-element autojunk threshold, and
    # junking common tokens would depress .ratio() for long answers, pushing
    # divergence up purely as a function of length (§audit low).
    return round(1.0 - SequenceMatcher(None, a, b, autojunk=False).ratio(), 4)


def classify_web_search_likelihood(signals: WebSearchSignals) -> str:
    rate = signals.rate
    if rate is None or signals.answers < MIN_ANSWERS:
        return "possible"  # not enough answers: the no-prescription bucket
    if rate >= RATE_VERY_LIKELY:
        return "very_likely"
    if rate >= RATE_LIKELY:
        return "likely"
    if rate >= RATE_POSSIBLE:
        return "possible"
    return "unlikely"
