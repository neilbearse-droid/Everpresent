"""The Dojo: agent roster, trusted Markdown profiles and routing.

Profiles are read from an explicitly configured directory and never written.
The directory holds approved exports (SPLINTER.md, OPERATIONS.md, ...) plus a
roster.json that says which agents exist, their aliases and which files they
need. A missing file leaves that agent visibly unavailable; nothing is
invented in its place.
"""

from __future__ import annotations

import hashlib
import json
import re
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

ROOT_FILES = ("SPLINTER.md", "OPERATIONS.md")
# Neil's own current notes ("what's live this week"). Optional; every agent
# reads it when present. roster.json "shared_files" can add more.
NOTES_FILES = ("NOW.md",)
SPLINTER_LIBRARY = "SPLINTER-LIBRARY.md"
SPLINTER_LIBRARY_TOPICS = (
    "coach",
    "coaching",
    "workload",
    "difficult conversation",
    "hard conversation",
    "feedback",
    "burnout",
    "one-on-one",
    "1:1",
    "performance review",
)
# Names Drive gives a duplicate: "X (1).md", "X copy.md", "Copy of X.md".
CONFLICT_PATTERNS = (
    re.compile(r"^(?P<base>.+?) \(\d+\)\.md$", re.I),
    re.compile(r"^(?P<base>.+?) copy\.md$", re.I),
    re.compile(r"^Copy of (?P<base>.+?)\.md$", re.I),
)


@dataclass
class Agent:
    id: str
    display_name: str
    role: str
    accent: str
    aliases: list[str]
    files: list[str]
    lanes: list[str] = field(default_factory=list)
    favourite: bool = False
    patrol: bool = False
    enabled: bool = True
    missing: list[str] = field(default_factory=list)

    @property
    def chat_selectable(self) -> bool:
        return self.enabled and not self.patrol

    @property
    def available(self) -> bool:
        return self.chat_selectable and not self.missing


@dataclass
class FileRecord:
    name: str
    sha256: str
    bytes: int


@dataclass
class Dojo:
    workspace_id: str
    directory: Path
    demo: bool
    agents: dict[str, Agent]
    manifest: dict[str, FileRecord]
    conflicts: list[str]
    missing_root: list[str]
    shared_files: list[str] = field(default_factory=list)

    @property
    def revision(self) -> str:
        if self.demo and not self.manifest:
            return "fixture-0"
        h = hashlib.sha256()
        for name in sorted(self.manifest):
            h.update(f"{name}:{self.manifest[name].sha256}\n".encode())
        prefix = "fixture" if self.demo else "rev"
        return f"{prefix}-{h.hexdigest()[:10]}"

    def chat_agents(self) -> list[Agent]:
        return [a for a in self.agents.values() if a.chat_selectable]

    def read(self, name: str) -> str:
        if name not in self.manifest:
            raise FileNotFoundError(name)
        # Opened read-only; the Dojo directory is never written.
        with open(self.directory / name, encoding="utf-8") as fh:
            return fh.read()

    # --- routing -------------------------------------------------------
    def alias_index(self) -> dict[str, str]:
        idx: dict[str, str] = {}
        for a in self.agents.values():
            for name in [a.id, a.display_name, *a.aliases]:
                idx[_fold(name)] = a.id
        return idx

    def find_addressee(self, transcript: str) -> str | None:
        """An agent named at the very start: "Donnie, ..." or "Hey Raph, ..."."""
        text = unicodedata.normalize("NFC", transcript).strip()
        m = re.match(r"^(?:(?:hey|hi|ok|okay)\s+)?([A-Za-z][\w’'. -]{0,40}?)\s*[,:!.?]", text, re.I)
        if not m:
            return None
        return self.alias_index().get(_fold(m.group(1)))

    def route(self, selected: str, transcript: str) -> Route:
        addressee = self.find_addressee(transcript)
        if selected != "splinter":
            return Route(
                selected=selected, assigned=selected, addressee=addressee, reason="selected"
            )
        if addressee and addressee != "splinter":
            agent = self.agents.get(addressee)
            if agent and agent.available:
                return Route(selected, addressee, addressee, "named")
            return Route(selected, "splinter", addressee, "named_unavailable")
        lane = self.infer_lane(transcript)
        if lane:
            return Route(selected, lane, addressee, "lane")
        return Route(selected, "splinter", addressee, "splinter")

    def infer_lane(self, transcript: str) -> str | None:
        text = " " + _fold(transcript) + " "
        best: tuple[int, str] | None = None
        for a in self.agents.values():
            if a.id == "splinter" or not a.available:
                continue
            score = sum(1 for kw in a.lanes if f" {_fold(kw)} " in text)
            if score and (best is None or score > best[0]):
                best = (score, a.id)
        return best[1] if best else None

    def files_for(self, agent_id: str, text: str) -> list[str]:
        """Load order: SPLINTER.md, OPERATIONS.md, then the library or the specialist."""
        files = [f for f in ROOT_FILES if f in self.manifest]
        for f in (*NOTES_FILES, *self.shared_files):
            if f in self.manifest and f not in files:
                files.append(f)
        if agent_id == "splinter":
            folded = _fold(text)
            if SPLINTER_LIBRARY in self.manifest and any(
                t in folded for t in SPLINTER_LIBRARY_TOPICS
            ):
                files.append(SPLINTER_LIBRARY)
        agent = self.agents[agent_id]
        for f in agent.files:
            if f not in files and f in self.manifest:
                files.append(f)
        return files


@dataclass
class Route:
    selected: str
    assigned: str
    addressee: str | None
    reason: str


def _fold(s: str) -> str:
    s = unicodedata.normalize("NFKC", s).replace("’", "'").lower()
    s = re.sub(r"[^\w%$'. ]+", " ", s)
    return re.sub(r"\s+", " ", s).strip(" .")


def load_dojo(workspace_id: str, directory: Path, demo: bool) -> Dojo:
    roster_path = directory / "roster.json"
    roster = json.loads(roster_path.read_text(encoding="utf-8"))
    manifest: dict[str, FileRecord] = {}
    conflicts: list[str] = []
    present = {p.name for p in directory.glob("*.md")} if directory.is_dir() else set()
    for name in sorted(present):
        for pat in CONFLICT_PATTERNS:
            m = pat.match(name)
            if m:
                conflicts.append(name)
                break
        else:
            data = (directory / name).read_bytes()
            manifest[name] = FileRecord(name, hashlib.sha256(data).hexdigest(), len(data))
    missing_root = [f for f in ROOT_FILES if f not in manifest]
    agents: dict[str, Agent] = {}
    for entry in roster["agents"]:
        agent = Agent(
            id=entry["id"],
            display_name=entry["display_name"],
            role=entry.get("role", ""),
            accent=entry.get("accent", "#FFFFFF"),
            aliases=list(entry.get("aliases", [])),
            files=list(entry.get("files", [])),
            lanes=list(entry.get("lanes", [])),
            favourite=bool(entry.get("favourite", False)),
            patrol=bool(entry.get("patrol", False)),
            enabled=bool(entry.get("enabled", True)),
        )
        agent.missing = [f for f in [*ROOT_FILES, *agent.files] if f not in manifest]
        agents[agent.id] = agent
    if "splinter" not in agents:
        raise ValueError("roster.json must include splinter")
    shared = [str(f) for f in roster.get("shared_files", [])]
    return Dojo(workspace_id, directory, demo, agents, manifest, conflicts, missing_root, shared)
