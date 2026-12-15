"""Transcription benchmark: WER, exact entities, critical mistakes, timings.

The manifest (kept outside version control, next to Neil's consented
recordings) lists each clip with its setting and a hand-labelled reference:

    {"clips": [{"file": "quiet/01.m4a", "setting": "quiet",
                "reference": "Donnie, compare MMA and MMAI. Don't combine them.",
                "entities": ["Donnie", "MMA", "MMAI"],
                "agent": "splinter"}]}

Critical tokens (numbers, percentages, amounts, negations, days and months)
are pulled from the reference automatically; any miss or addition counts as a
critical mistake. Audio never leaves the Mac.
"""

from __future__ import annotations

import hashlib
import json
import re
import statistics
import time
import unicodedata
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

from .audio import check_container, decode
from .config import Settings
from .dojo import load_dojo
from .service import make_transcriber
from .vocabulary import build_hints

NUMBER_WORDS = {
    "zero",
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
    "twenty",
    "thirty",
    "forty",
    "fifty",
    "sixty",
    "seventy",
    "eighty",
    "ninety",
    "hundred",
    "thousand",
    "million",
    "billion",
    "half",
    "quarter",
    "first",
    "second",
    "third",
}
NEGATIONS = {
    "no",
    "not",
    "never",
    "don't",
    "doesn't",
    "didn't",
    "isn't",
    "aren't",
    "won't",
    "can't",
    "cannot",
    "shouldn't",
    "wouldn't",
    "nothing",
    "none",
    "without",
    "nor",
}
DAYS = {
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
    "today",
    "tomorrow",
    "yesterday",
}
MONTHS = {
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
}
UNITS = {"per", "percent", "%", "$", "dollars", "dollar", "cents", "k"}


def normalise(text: str) -> list[str]:
    text = unicodedata.normalize("NFKC", text).replace("’", "'").replace("‘", "'").lower()
    text = text.replace("per cent", "percent")
    text = re.sub(r"(\d),(\d)", r"\1\2", text)
    text = re.sub(r"(\d)%", r"\1 %", text)
    text = re.sub(r"\$(\d)", r"$ \1", text)
    text = re.sub(r"[^\w%$'.]+", " ", text)
    words = []
    for w in text.split():
        w = w.strip(".'")
        if w:
            words.append(w)
    return words


def wer(reference: str, hypothesis: str) -> tuple[int, int]:
    """Returns (edit distance, reference length) at word level."""
    r, h = normalise(reference), normalise(hypothesis)
    prev = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        cur = [i] + [0] * len(h)
        for j in range(1, len(h) + 1):
            cost = 0 if r[i - 1] == h[j - 1] else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        prev = cur
    return prev[len(h)], len(r)


def critical_tokens(text: str) -> Counter:
    out: Counter = Counter()
    for w in normalise(text):
        if (
            re.fullmatch(r"\d+(\.\d+)?", w)
            or w in NUMBER_WORDS
            or w in NEGATIONS
            or w in DAYS
            or w in MONTHS
            or w in UNITS
        ):
            out[w] += 1
    return out


def entity_hit(entity: str, hypothesis: str) -> bool:
    """Exact: same characters and punctuation, case-insensitive, whole word."""
    h = unicodedata.normalize("NFC", hypothesis).replace("’", "'")
    e = unicodedata.normalize("NFC", entity).replace("’", "'")
    return re.search(rf"(?<![\w.]){re.escape(e)}(?![\w])", h, re.I) is not None


@dataclass
class ClipResult:
    file: str
    setting: str
    hints: bool
    hypothesis: str
    errors: int
    ref_words: int
    entities_total: int
    entities_hit: int
    critical_missed: list[str]
    critical_added: list[str]
    seconds: float
    error: str | None = None

    @property
    def critical(self) -> bool:
        return bool(self.critical_missed or self.critical_added)


def score_clip(clip: dict, hypothesis: str, seconds: float, hints: bool) -> ClipResult:
    errors, n = wer(clip["reference"], hypothesis)
    ents = clip.get("entities", [])
    ref_c, hyp_c = critical_tokens(clip["reference"]), critical_tokens(hypothesis)
    return ClipResult(
        file=clip["file"],
        setting=clip["setting"],
        hints=hints,
        hypothesis=hypothesis,
        errors=errors,
        ref_words=n,
        entities_total=len(ents),
        entities_hit=sum(entity_hit(e, hypothesis) for e in ents),
        critical_missed=sorted((ref_c - hyp_c).elements()),
        critical_added=sorted((hyp_c - ref_c).elements()),
        seconds=seconds,
    )


def p95(values: list[float]) -> float:
    if not values:
        return 0.0
    s = sorted(values)
    k = max(0, min(len(s) - 1, round(0.95 * (len(s) - 1))))
    return s[k]


@dataclass
class Summary:
    label: str
    clips: int = 0
    wer: float = 0.0
    entity_accuracy: float = 0.0
    critical_mistakes: int = 0
    median_s: float = 0.0
    p95_s: float = 0.0
    failures: int = 0
    misses: list[str] = field(default_factory=list)


def summarise(label: str, results: list[ClipResult]) -> Summary:
    ok = [r for r in results if r.error is None]
    s = Summary(label=label, clips=len(results), failures=len(results) - len(ok))
    if not ok:
        return s
    s.wer = sum(r.errors for r in ok) / max(1, sum(r.ref_words for r in ok))
    total_e = sum(r.entities_total for r in ok)
    s.entity_accuracy = sum(r.entities_hit for r in ok) / total_e if total_e else 1.0
    s.critical_mistakes = sum(1 for r in ok if r.critical)
    times = [r.seconds for r in ok]
    s.median_s, s.p95_s = statistics.median(times), p95(times)
    for r in ok:
        if r.critical:
            s.misses.append(
                f"{r.file}: missed {r.critical_missed or '-'} added {r.critical_added or '-'}"
            )
    return s


def render_report(summaries: list[Summary]) -> str:
    lines = [
        "| Run | Clips | WER | Exact entities | Critical mistakes | Median s | P95 s | Failed |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for s in summaries:
        lines.append(
            f"| {s.label} | {s.clips} | {s.wer:.1%} | {s.entity_accuracy:.1%} | "
            f"{s.critical_mistakes} | {s.median_s:.2f} | {s.p95_s:.2f} | {s.failures} |"
        )
    lines += [
        "",
        "Targets: exact entities ≥ 95%, zero critical mistakes. Review stays mandatory.",
        "",
    ]
    for s in summaries:
        if s.misses:
            lines.append(f"Critical misses, {s.label}:")
            lines += [f"- {m}" for m in s.misses]
    return "\n".join(lines) + "\n"


def run_benchmark(
    settings: Settings, manifest: Path, out_dir: Path, compare_hints: bool = True
) -> str:
    data = json.loads(manifest.read_text(encoding="utf-8"))
    base = manifest.parent
    transcriber = make_transcriber(settings)
    if hasattr(transcriber, "start"):
        transcriber.start()  # whisper-server: load the model before timing anything
    try:
        return _run(settings, data, base, out_dir, compare_hints, transcriber)
    finally:
        if hasattr(transcriber, "stop"):
            transcriber.stop()


def _run(settings, data, base, out_dir, compare_hints, transcriber) -> str:
    ws = settings.workspaces[settings.default_workspace]
    dojo = load_dojo(ws.id, ws.dojo_dir, ws.demo)
    modes = [True, False] if compare_hints else [settings.transcriber.use_hints]
    results: list[ClipResult] = []
    for clip in data["clips"]:
        path = base / clip["file"]
        for use_hints in modes:
            hints = (
                build_hints(dojo, ws.vocabulary_file, clip.get("agent", "splinter"))
                if use_hints
                else None
            )
            started = time.monotonic()
            try:
                raw = path.read_bytes()
                ctype = "audio/wav" if path.suffix.lower() == ".wav" else "audio/mp4"
                check_container(ctype, raw)
                audio = decode(raw, hashlib.sha256(raw).hexdigest(), ffmpeg=settings.ffmpeg)
                hyp = transcriber.transcribe(audio, hints)
                results.append(score_clip(clip, hyp, time.monotonic() - started, use_hints))
            except Exception as exc:  # report, don't hide
                r = score_clip(clip, "", time.monotonic() - started, use_hints)
                r.error = type(exc).__name__ + ":" + str(getattr(exc, "code", exc))
                results.append(r)
    summaries = []
    for use_hints in modes:
        label = "hints" if use_hints else "no hints"
        subset = [r for r in results if r.hints == use_hints]
        summaries.append(summarise(f"{label}, all", subset))
        for setting in sorted({r.setting for r in subset}):
            summaries.append(
                summarise(f"{label}, {setting}", [r for r in subset if r.setting == setting])
            )
    out_dir.mkdir(parents=True, exist_ok=True)
    report = render_report(summaries)
    (out_dir / "report.md").write_text(report, encoding="utf-8")
    (out_dir / "results.json").write_text(
        json.dumps([r.__dict__ for r in results], indent=2, ensure_ascii=False), encoding="utf-8"
    )
    return report
