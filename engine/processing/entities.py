"""Names an answer presents that the tenant is not tracking (the "who else
shows up" screen), and the matching of a name against the tracked set.

The deterministic mention detector (mentions.py) only finds the brand and the
configured competitors. The names outside that set come from the answer
reader (reader.py), which reads each answer once with a utility model; this
module holds the pure parts that decide whether a name is tracked: whole-word
matching against the brand's and competitors' names and aliases. No network."""

import json
import re

# The version written by the names-only extractor that the answer reader
# replaced. Answers stamped with it are read once more by the reader.
EXTRACTION_VERSION = "entities-v1"


_JSON_ARRAY = re.compile(r"\[.*\]", re.DOTALL)


def parse_entities(raw: str) -> list[str]:
    """Parse the LLM's JSON array of names, tolerant of code fences or prose
    around it. Returns a de-duplicated, order-preserving list of clean strings;
    [] on anything unparseable (extraction never crashes processing)."""
    if not raw:
        return []
    match = _JSON_ARRAY.search(raw)
    if not match:
        return []
    try:
        data = json.loads(match.group(0))
    except (ValueError, json.JSONDecodeError):
        return []
    if not isinstance(data, list):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for item in data:
        if not isinstance(item, str):
            continue
        name = item.strip()
        key = name.lower()
        if name and key not in seen:
            seen.add(key)
            out.append(name)
    return out


def filter_untracked(names: list[str], tracked_aliases: list[str]) -> list[str]:
    """Drop names that are the tracked brand or a tracked competitor (by
    whole-word containment either way, so 'GoDaddy.com' and 'GoDaddy' both
    filter against tracked 'GoDaddy'). What remains is the whitespace: names the
    AI surfaces that the tenant isn't tracking."""
    tracked = [t for t in (_tokens(a) for a in tracked_aliases) if t]
    out: list[str] = []
    for name in names:
        n = _tokens(name)
        if not n:
            continue
        # Whole-word containment, either way: "GoDaddy.com" and "GoDaddy
        # Airo" filter against "GoDaddy", but "Square" is NOT "Squarespace"
        # and "Canvas LMS" is NOT "Canva".
        if any(_contains(n, t) or _contains(t, n) for t in tracked):
            continue
        out.append(name)
    return out


_TOKEN_RE = re.compile(r"[a-z0-9]+")
# Web suffixes that shouldn't stop "GoDaddy.com" matching "GoDaddy".
_WEB_SUFFIXES = {"com", "net", "org", "io", "co", "ai", "dev", "app", "www"}


def _tokens(s: str) -> tuple[str, ...]:
    return tuple(t for t in _TOKEN_RE.findall(s.lower()) if t not in _WEB_SUFFIXES)


def _contains(haystack: tuple[str, ...], needle: tuple[str, ...]) -> bool:
    """needle appears in haystack as a contiguous run of whole tokens."""
    if not needle or len(needle) > len(haystack):
        return False
    width = len(needle)
    return any(haystack[i : i + width] == needle for i in range(len(haystack) - width + 1))


def resolve_tracked(name: str, entities: list[tuple[str, list[str]]]) -> str | None:
    """The tracked entity a name stands for, or None. `entities` is
    [(entity name, [name and aliases])]; the match is the same whole-word
    containment as filter_untracked, so the two never disagree about whether
    a name is tracked."""
    n = _tokens(name)
    if not n:
        return None
    for entity, aliases in entities:
        for alias in aliases:
            t = _tokens(alias)
            if t and (_contains(n, t) or _contains(t, n)):
                return entity
    return None
