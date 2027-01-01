"""Mention detection: brand + competitor aliases, position, sentiment,
context snippet (§6.4).

v3-NATIVE IMPLEMENTATION, not a v1 port — the v1 source was unavailable
(DECISIONS.md M3.1). tests/test_mentions.py and tests/test_sweep_detector.py
are the regression sets that pin this behavior.

What counts as a mention (detector v3.1.0):

- The name has to be written in the answer's prose. Link targets, bare URLs,
  e-mail addresses and lowercase domain tokens ("godaddy.com",
  "wix.com/pricing") are blanked before matching, because a source link is a
  citation (tracked in the Citation table), not the answer naming the brand.
  Before this, a link to godaddy.com counted for GoDaddy while a link to
  hostinger.com did not count for Hostinger, only because of how the two
  names are capitalised. A domain written as a name ("Booking.com",
  "GoDaddy.com", capital first letter, no path) still counts, for every
  brand alike.
- A CamelCase name also matches its spaced form ("Go Daddy" for "GoDaddy")
  when each part is capitalised.

Sentiment and rejection are a RULE-BASED reading, not a validated
classifier: nobody has scored it against hand-labelled answers. It reads the
clause that contains the mention (split on sentence ends, ";" and contrast
words such as "but" or "however"), counts words from two short lists, and
turns a positive word negative when a negator governs it ("not
recommended"). An explicit rejection of the entity ("avoid X", "would not
recommend X", "X is not recommended") is negative whatever else the clause
says. It misses sarcasm, comparisons ("better than X" reads positive for
X), rejections spread over a comma list, and anything said about the brand
in a later sentence that does not start with a pronoun. No model is called.

Rank: order of first appearance among the entities the answer does not
explicitly reject. A rejected entity keeps its Mention (it was named, so it
still counts toward the mention rate, which reads presence) but is ranked
after every non-rejected one and never at 1, so "I would not recommend X;
Y is the best" leads with Y. Mention.rank is a NOT NULL integer, which is
why a rejected mention gets a late rank and not None.
"""

import re
from dataclasses import dataclass

DETECTOR_VERSION = "v3.1.0"

_POSITIVE = {
    "best", "top", "leading", "strong", "strongest", "excellent", "renowned",
    "recommended", "recommend", "praised", "outstanding", "premier", "trusted",
    "popular", "well-regarded", "highly", "affordable", "innovative", "ideal",
}
_NEGATIVE = {
    "worst", "weak", "weakest", "poor", "poorly", "expensive", "avoid",
    "criticized", "criticised", "declining", "limited", "lacking", "slow",
    "complaints", "underwhelming", "outdated",
}
# Words that turn a following positive word around. Contractions ending in
# "n't" and "steer clear" are handled in _negated.
_NEGATORS = {"not", "never", "no", "avoid", "hardly", "cannot", "neither", "nor"}
# How many words back a negator still governs ("would not really recommend").
_NEGATION_REACH = 3

_SNIPPET_RADIUS = 120
# A clause with no sentence punctuation (a long table row) is capped so a
# far-away word can't colour the mention.
_CLAUSE_RADIUS = 240

# --- text that is an address, not prose ------------------------------------
_MD_TARGET = re.compile(r"(?<=\])\((?:[^()\s]|\([^()\s]*\))*(?:\s+\"[^\"]*\")?\)")
_EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_URL = re.compile(r"(?:https?://|www\.)[^\s<>\[\]\"']+", re.IGNORECASE)
# Endings that are not also ordinary English words ("it", "is", "in", "me",
# "us" are left out), so a missing space after a full stop is not read as a
# domain.
_TLD = (
    "com|org|net|edu|gov|io|co|ai|app|dev|ca|uk|au|nz|ie|de|fr|es|nl|eu|ch|se|jp|br|mx|"
    "info|biz|xyz|tech|shop|store|online|site|blog|cloud|tv"
)
_DOMAIN = re.compile(
    r"(?<![\w@./-])((?:[A-Za-z0-9-]+\.)+(?:" + _TLD + r"))(?![\w-])(/[^\s<>\[\]\"')]*)?"
)

_CLAUSE_BREAK = re.compile(
    r"[.!?]+(?=\s|$)|[;\n]"
    r"|\b(?:but|however|whereas|while|although|though|yet)\b"
    r"|\bon the other hand\b|\bin contrast\b",
    re.IGNORECASE,
)
_WORD = re.compile(r"[a-z][a-z'-]*")
_PRONOUN_START = re.compile(r"\s*(?:it|they|its|their|it's|they're|this|these)\b")

# Explicit rejection, read on the clause with every tracked name blanked.
# Before the name: "avoid X", "steer clear of X", "would not recommend X",
# with up to two plain words in between ("avoid using X", "avoid X and Y").
# A comma in between stops it, so "to avoid downtime, X ..." is not one.
_REJECT_BEFORE = re.compile(
    r"(?:\b(?:avoid(?:ing)?|skip(?:ping)?|stay(?:ing)? away from|steer(?:ing)? clear of"
    r"|(?:do not|don't) bother with)"
    r"|(?:\bnot|\bnever|n't|\bcannot)\s+(?:[a-z]+\s+)?"
    r"(?:recommend(?:ing)?|suggest(?:ing)?|trust|choose|pick|go with))"
    r"\s+(?:[a-z'-]+\s+){0,2}$"
)
# After the name: "X is not recommended", "X should be avoided".
_REJECT_AFTER = re.compile(
    r"^\s*(?:(?:is|are|was|were)\s*)?(?:not|n't|never)\s+(?:[a-z]+\s+)?recommended\b"
    r"|^\s*(?:should|is best|are best|is one to|is to)\s+(?:be\s+)?avoid(?:ed)?\b"
)


@dataclass
class DetectedMention:
    entity_type: str  # "brand" | "competitor"
    entity_name: str  # canonical name, not the alias that matched
    competitor_id: int | None
    matched_alias: str
    position: int  # character offset of first occurrence in the original text
    # 1-based. Non-rejected entities in order of first appearance, then the
    # rejected ones; a rejected entity is never 1 (see module docstring).
    rank: int
    sentiment: str  # "positive" | "negative" | "neutral"
    context_snippet: str
    rejected: bool = False  # the answer explicitly advises against it


def _spaces(match: re.Match[str]) -> str:
    return " " * len(match.group(0))


def _blank_url(match: re.Match[str]) -> str:
    """Blank a URL but keep the punctuation that ends the sentence around it."""
    url = match.group(0)
    kept = len(url) - len(url.rstrip(".,;:!?)"))
    return " " * (len(url) - kept) + url[len(url) - kept:]


def prose_only(text: str, keep_domains: frozenset[str] = frozenset()) -> str:
    """`text` with link targets, URLs, e-mail addresses and lowercase domain
    tokens replaced by spaces of equal length, so offsets in the result are
    offsets in `text`. `keep_domains` are tracked names that are themselves
    a domain ("booking.com"); those are left alone."""

    def blank_domain(match: re.Match[str]) -> str:
        host, path = match.group(1), match.group(2)
        if not path and (host[0].isupper() or host.lower() in keep_domains):
            return match.group(0)  # written as a name, or it is the name
        return " " * len(match.group(0))

    cleaned = _MD_TARGET.sub(_spaces, text)
    cleaned = _EMAIL.sub(_spaces, cleaned)
    cleaned = _URL.sub(_blank_url, cleaned)
    return _DOMAIN.sub(blank_domain, cleaned)


def _first_match(text_lower: str, alias: str) -> int:
    """Word-boundary match; -1 if absent. Aliases are matched literally.
    Used by engine/audit/presence.py on page text; it does not strip links."""
    pattern = r"(?<![\w])" + re.escape(alias.lower()) + r"(?![\w])"
    found = re.search(pattern, text_lower)
    return found.start() if found else -1


def _snippet(text: str, position: int, length: int) -> str:
    start = max(0, position - _SNIPPET_RADIUS)
    end = min(len(text), position + length + _SNIPPET_RADIUS)
    prefix = "…" if start > 0 else ""
    suffix = "…" if end < len(text) else ""
    return prefix + text[start:end].strip() + suffix


def _spaced_camel(alias: str) -> str | None:
    """"GoDaddy" -> "Go Daddy"; None when the alias has no inner capital."""
    if " " in alias:
        return None
    spaced = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", alias)
    return spaced if spaced != alias else None


def _alias_matches(
    text: str, text_lower: str, alias: str, *, capitalised_parts: bool = False
) -> list[tuple[int, int]]:
    """All word-boundary (start, end) spans of `alias`. A single-word alias
    written as a proper noun ("Horizon", "Lovable") only matches where the text
    also capitalizes it, so ordinary words ("on the horizon", "a lovable UI")
    don't count as a brand. Multi-word and mixed-case aliases ("GoDaddy",
    "Hostinger Horizon") match case-insensitively, as before.

    `capitalised_parts` is for the spaced form of a CamelCase name: "Site
    Ground" matches, "the site ground to a halt" does not."""
    pattern = r"(?<![\w])" + re.escape(alias.lower()) + r"(?![\w])"
    proper_word = " " not in alias and alias[:1].isupper() and alias[1:] == alias[1:].lower()
    part_starts: list[int] = []
    if capitalised_parts:
        offset = 0
        for part in alias.split(" "):
            if part[:1].isupper():
                part_starts.append(offset)
            offset += len(part) + 1
    spans = []
    for m in re.finditer(pattern, text_lower):
        if proper_word and not text[m.start()].isupper():
            continue
        if any(not text[m.start() + offset].isupper() for offset in part_starts):
            continue
        spans.append((m.start(), m.end()))
    return spans


def _clause_bounds(breaks: list[tuple[int, int, bool]], start: int, end: int,
                   text_len: int) -> tuple[int, int, bool]:
    """(clause start, clause end, whether it ends at a sentence end) for the
    clause holding the span start..end."""
    left, right, sentence_end = 0, text_len, True
    for b_start, b_end, is_sentence in breaks:
        if b_end <= start:
            left = b_end
        elif b_start >= end:
            right, sentence_end = b_start, is_sentence
            break
    return max(left, start - _CLAUSE_RADIUS), min(right, end + _CLAUSE_RADIUS), sentence_end


def _negated(clause: str, words: list[re.Match[str]], index: int) -> bool:
    """Whether a negator governs words[index]: one of the few words before it,
    with no comma in between. "not only/just" and "can't recommend it enough"
    are emphasis, not negation."""
    if any(w.group(0) == "enough" for w in words[index + 1 : index + 1 + _NEGATION_REACH]):
        return False
    target_start = words[index].start()
    for back in range(max(0, index - _NEGATION_REACH), index):
        word = words[back].group(0)
        following = words[back + 1].group(0)
        is_negator = (
            word in _NEGATORS
            or word.endswith("n't")
            or (word == "steer" and following == "clear")
        )
        if not is_negator or (word == "not" and following in ("only", "just")):
            continue
        if "," not in clause[words[back].end() : target_start]:
            return True
    return False


def _score(clause: str) -> tuple[int, int]:
    """(positive, negative) word counts for a lowercased clause. A negated
    positive counts as negative; a negated negative ("not expensive") counts
    as nothing, since "not bad" is not praise."""
    words = list(_WORD.finditer(clause))
    positive = negative = 0
    for index, match in enumerate(words):
        word = match.group(0)
        if word in _POSITIVE:
            following = words[index + 1].group(0) if index + 1 < len(words) else ""
            if word == "highly" and following in _NEGATIVE:
                continue  # "highly criticized": an intensifier, not praise
            if _negated(clause, words, index):
                negative += 1
            else:
                positive += 1
        elif word in _NEGATIVE and not _negated(clause, words, index):
            negative += 1
    return positive, negative


def _read_clause(
    masked_lower: str,
    breaks: list[tuple[int, int, bool]],
    claimed: list[tuple[int, int]],
    start: int,
    end: int,
) -> tuple[str, bool]:
    """(sentiment, rejected) for the mention at start..end. `masked_lower` is
    the lowercased prose with every tracked name blanked, so a name such as
    "Best Buy" is not read as praise."""
    left, right, sentence_end = _clause_bounds(breaks, start, end, len(masked_lower))
    before, after = masked_lower[left:start], masked_lower[end:right]
    if (
        _REJECT_BEFORE.search(before) and not re.match(r"\s*enough\b", after)
    ) or _REJECT_AFTER.search(after):
        return "negative", True

    positive, negative = _score(masked_lower[left:right])
    if positive == negative == 0 and sentence_end:
        # "X is a registrar. It is highly recommended." The next sentence is
        # about X when it opens with a pronoun and names nobody else.
        next_start = next((b_end for b_start, b_end, _s in breaks if b_start >= right), None)
        if next_start is not None:
            n_left, n_right, _ = _clause_bounds(breaks, next_start, next_start,
                                                len(masked_lower))
            names_another = any(c_start < n_right and n_left < c_end
                                for c_start, c_end in claimed)
            if not names_another and _PRONOUN_START.match(masked_lower[n_left:n_right]):
                positive, negative = _score(masked_lower[n_left:n_right])
    if positive > negative:
        return "positive", False
    if negative > positive:
        return "negative", False
    return "neutral", False


def detect_mentions(
    text: str,
    brand_name: str,
    brand_aliases: list[str],
    competitors: list[tuple[int | None, str, list[str]]],
) -> list[DetectedMention]:
    """Finds the first occurrence of each entity (canonical name or any alias)
    in the answer's prose and returns the mentions in rank order: entities
    the answer does not reject by position, then rejected ones by position.

    Overlaps resolve longest-first across ALL entities: in "Hostinger Horizon"
    the longer competitor claims the span, so the shorter "Hostinger" isn't
    also counted there (it still counts where it appears on its own).

    Sentiment and rejection are read at the entity's FIRST occurrence only."""
    entities: list[tuple[str, str, int | None, list[str]]] = [
        ("brand", brand_name, None, [brand_name, *brand_aliases])
    ]
    for competitor_id, name, aliases in competitors:
        entities.append(("competitor", name, competitor_id, [name, *aliases]))

    keep_domains = frozenset(
        alias.lower() for _t, _n, _c, aliases in entities for alias in aliases if "." in alias
    )
    prose = prose_only(text, keep_domains)
    prose_lower = prose.lower()

    candidates: list[tuple[int, int, int, str]] = []  # (start, end, entity index, alias)
    for index, (_etype, _name, _cid, aliases) in enumerate(entities):
        given = set(a for a in aliases if a)
        for alias in given:
            for start, end in _alias_matches(prose, prose_lower, alias):
                candidates.append((start, end, index, alias))
            spaced = _spaced_camel(alias)
            if spaced and spaced not in given:
                for start, end in _alias_matches(prose, prose_lower, spaced,
                                                 capitalised_parts=True):
                    candidates.append((start, end, index, spaced))

    # Longest span first; an accepted span blocks any overlapping shorter one.
    candidates.sort(key=lambda c: (-(c[1] - c[0]), c[0]))
    claimed: list[tuple[int, int]] = []
    first: dict[int, tuple[int, str]] = {}
    for start, end, index, alias in candidates:
        if any(start < c_end and c_start < end for c_start, c_end in claimed):
            continue
        claimed.append((start, end))
        if index not in first or start < first[index][0]:
            first[index] = (start, alias)

    masked = list(prose_lower)
    for c_start, c_end in claimed:
        masked[c_start:c_end] = " " * (c_end - c_start)
    masked_lower = "".join(masked)
    breaks = [
        (m.start(), m.end(), m.group(0)[0] in ".!?\n")
        for m in _CLAUSE_BREAK.finditer(masked_lower)
    ]

    found: list[DetectedMention] = []
    for index, (position, alias) in first.items():
        entity_type, name, competitor_id, _aliases = entities[index]
        sentiment, rejected = _read_clause(
            masked_lower, breaks, claimed, position, position + len(alias)
        )
        found.append(
            DetectedMention(
                entity_type=entity_type,
                entity_name=name,
                competitor_id=competitor_id,
                matched_alias=alias,
                position=position,
                rank=0,  # assigned below
                sentiment=sentiment,
                context_snippet=_snippet(text, position, len(alias)),
                rejected=rejected,
            )
        )

    found.sort(key=lambda m: (m.rejected, m.position))
    recommended = sum(1 for m in found if not m.rejected)
    for order, mention in enumerate(found, start=1):
        # Rejected entities start at 2 even when nothing else is named: rank 1
        # is read downstream as "the answer's first pick".
        mention.rank = order + 1 if mention.rejected and recommended == 0 else order
    return found
