"""Vocabulary hints for the transcriber.

A short, editable term list per workspace, plus the roster's names and
aliases. Hints only bias recognition; nothing is ever substituted afterwards,
so a misheard client, date, negation, amount or percentage stays visible on
Review for Neil to fix.
"""

from __future__ import annotations

from pathlib import Path

from .dojo import Dojo

MAX_HINT_CHARS = 600  # whisper's prompt window is small; keep the list short

# The tools Neil names out loud. Whisper hears "Asana" as "a sauna" without help.
TOOL_TERMS = [
    "Asana",
    "Gmail",
    "Google Drive",
    "Google Calendar",
    "Granola",
    "QuickBooks",
    "Zapier",
    "Klaviyo",
    "Harvest",
    "Dataslayer",
    "GA4",
    "Meta Ads",
    "Google Ads",
]


def load_terms(path: Path | None) -> list[str]:
    if path is None or not path.exists():
        return []
    terms = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            terms.append(line)
    return terms


def build_hints(dojo: Dojo, vocabulary_file: Path | None, selected_agent: str) -> str:
    terms: list[str] = []
    selected = dojo.agents.get(selected_agent)
    if selected:
        terms += [selected.display_name, *selected.aliases]
    for a in dojo.chat_agents():
        terms += [a.display_name, *a.aliases]
    terms += TOOL_TERMS
    terms += load_terms(vocabulary_file)
    seen: set[str] = set()
    unique = []
    for t in terms:
        if t.lower() not in seen:
            seen.add(t.lower())
            unique.append(t)
    out = ""
    for t in unique:
        nxt = f"{out}, {t}" if out else t
        if len(nxt) > MAX_HINT_CHARS:
            break
        out = nxt
    return out + "." if out else ""
