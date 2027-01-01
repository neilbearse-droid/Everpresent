#!/usr/bin/env python
"""Score the answer reader (engine/processing/reader.py) against hand-labelled
answers.

NO REAL LABELLED SET EXISTS YET. seeds/reader_gold.example.yaml holds a few
hand-written sentences that show the file format and catch a broken prompt or
parser; they are not a sample of real answers and a pass on them says nothing
about accuracy in production. Until the owner labels real stored answers and
this script is run on them, the reader is UNVALIDATED and its output must be
presented as a model's reading, never as a measurement.

The gold file is a YAML list. Each item:

    - answer: "the answer text"
      brand: {name: GoDaddy, aliases: [Go Daddy]}     # or just a name
      competitors: [{name: Namecheap, aliases: []}]   # or just names
      top_pick: Namecheap                             # optional
      expected:
        - {name: Namecheap, stance: recommended, position: 1}
        - {name: GoDaddy, stance: warned_against, position: null}

What is printed:
  name precision   of the names the reader returned, the share that are labelled
  name recall      of the labelled names, the share the reader returned
  stance accuracy  over names both agree on, the share with the labelled stance
  position match   over names both agree on, the share with exactly the labelled
                   position (null must match null)
  top pick         over examples that label one (or label none with `top_pick:
                   null`), the share the reader got exactly
An example whose reply does not parse counts as unread: all its labelled names
are misses.

    python scripts/reader_eval.py seeds/reader_gold.example.yaml \\
        --min-precision 0.9 --min-recall 0.9 --min-stance 0.8 --min-position 0.7

Exit code 0 when every threshold given is met, 1 when one is not, 2 when the
file is unusable. With no threshold the script only reports.

By default each example is one call to the utility model through the governed
router (engine/llm/router.py), with the extract model and key from the
settings. This is an operator tool run by hand, outside any tenant: it books
no tenant spend, so only put text in the gold file that may be sent to the
model provider. Tests pass their own `complete` and never touch the network.
"""

import argparse
import sys
from collections.abc import Callable
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from engine.processing.entities import _tokens  # noqa: E402
from engine.processing.reader import (  # noqa: E402
    READER_MAX_TOKENS,
    READER_SYSTEM,
    READER_VERSION,
    STANCES,
    build_reader_prompt,
    link_tracked,
    parse_reading,
)

Complete = Callable[[str, str], str]


class GoldError(ValueError):
    """The gold file is not in the expected shape."""


def _entity(value) -> tuple[str, list[str]]:
    if isinstance(value, str) and value.strip():
        return value.strip(), []
    if isinstance(value, dict) and isinstance(value.get("name"), str) and value["name"].strip():
        return value["name"].strip(), [str(a) for a in value.get("aliases") or []]
    raise GoldError(f"not a brand or competitor: {value!r}")


def load_gold(path: str | Path) -> list[dict]:
    import yaml

    data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    if not isinstance(data, list) or not data:
        raise GoldError("the gold file must be a non-empty YAML list")
    out = []
    for i, item in enumerate(data):
        if not isinstance(item, dict) or not isinstance(item.get("answer"), str):
            raise GoldError(f"item {i}: needs an `answer` string")
        expected = item.get("expected")
        if not isinstance(expected, list):
            raise GoldError(f"item {i}: needs an `expected` list")
        for e in expected:
            if not isinstance(e, dict) or not isinstance(e.get("name"), str):
                raise GoldError(f"item {i}: every expected entry needs a `name`")
            if e.get("stance") not in STANCES:
                raise GoldError(f"item {i}: stance {e.get('stance')!r} is not one of {STANCES}")
            if e.get("position") is not None and not isinstance(e["position"], int):
                raise GoldError(f"item {i}: position must be a whole number or null")
        out.append({
            "answer": item["answer"],
            "brand": _entity(item.get("brand")),
            "competitors": [_entity(c) for c in item.get("competitors") or []],
            "expected": expected,
            "has_top_pick": "top_pick" in item,
            "top_pick": item.get("top_pick"),
        })
    return out


def _key(name: str, ex: dict) -> tuple[str, ...]:
    """What a name is compared by: the tracked entity it stands for, so
    "Go Daddy" and "GoDaddy" are one name, else its words."""
    entity, _kind = link_tracked(name, None, ex["brand"], ex["competitors"])
    return ("tracked", entity) if entity is not None else _tokens(name)


def evaluate(gold: list[dict], complete: Complete) -> dict:
    """Run the reader over the gold examples and count. `complete(prompt,
    system)` returns the model's reply; an exception or an unparseable reply
    is an unread example."""
    predicted = expected_n = matched = stance_ok = position_ok = 0
    unread = top_n = top_ok = 0
    misses: list[str] = []
    for i, ex in enumerate(gold):
        try:
            raw = complete(build_reader_prompt(ex["answer"], ex["brand"], ex["competitors"]),
                           READER_SYSTEM)
        except Exception as exc:  # noqa: BLE001 — a failed call is an unread example
            raw = ""
            misses.append(f"example {i}: call failed ({exc})")
        reading = parse_reading(raw, ex["brand"], ex["competitors"])
        want = {_key(e["name"], ex): e for e in ex["expected"]}
        expected_n += len(want)
        if ex["has_top_pick"]:
            top_n += 1
        if reading is None:
            unread += 1
            misses.append(f"example {i}: not read")
            continue
        got = {_key(b.name, ex): b for b in reading.brands}
        predicted += len(got)
        for key, b in got.items():
            label = want.get(key)
            if label is None:
                misses.append(f"example {i}: returned {b.name!r}, which is not labelled")
                continue
            matched += 1
            if b.stance == label["stance"]:
                stance_ok += 1
            else:
                misses.append(f"example {i}: {b.name} read as {b.stance}, "
                              f"labelled {label['stance']}")
            if b.position == label.get("position"):
                position_ok += 1
            else:
                misses.append(f"example {i}: {b.name} at position {b.position}, "
                              f"labelled {label.get('position')}")
        for key, label in want.items():
            if key not in got:
                misses.append(f"example {i}: missed {label['name']!r}")
        if ex["has_top_pick"]:
            want_top = _key(str(ex["top_pick"]), ex) if ex["top_pick"] else ()
            got_top = _key(reading.top_pick, ex) if reading.top_pick else ()
            if want_top == got_top:
                top_ok += 1
            else:
                misses.append(f"example {i}: top pick {reading.top_pick!r}, "
                              f"labelled {ex['top_pick']!r}")

    def ratio(k: int, n: int) -> float | None:
        return round(k / n, 4) if n else None

    return {
        "reader_version": READER_VERSION,
        "examples": len(gold),
        "unread": unread,
        "name_precision": ratio(matched, predicted),
        "name_recall": ratio(matched, expected_n),
        "stance_accuracy": ratio(stance_ok, matched),
        "position_exact": ratio(position_ok, matched),
        "top_pick_accuracy": ratio(top_ok, top_n),
        "counts": {"predicted": predicted, "expected": expected_n, "matched": matched,
                   "stance_ok": stance_ok, "position_ok": position_ok,
                   "top_pick_labelled": top_n, "top_pick_ok": top_ok},
        "misses": misses,
    }


THRESHOLDS = (
    ("min_precision", "name_precision", "name precision"),
    ("min_recall", "name_recall", "name recall"),
    ("min_stance", "stance_accuracy", "stance accuracy"),
    ("min_position", "position_exact", "position match"),
)


def failures(report: dict, thresholds: dict[str, float | None]) -> list[str]:
    """The thresholds the report misses. A metric with nothing to measure
    (no matched names) fails a threshold set on it: "no data" is not a pass."""
    out = []
    for flag, metric, label in THRESHOLDS:
        floor = thresholds.get(flag)
        if floor is None:
            continue
        value = report[metric]
        if value is None:
            out.append(f"{label}: nothing to measure (threshold {floor})")
        elif value < floor:
            out.append(f"{label}: {value:.2f} is below {floor:.2f}")
    return out


def _router_complete() -> Complete:
    from api.config import get_settings
    from engine.llm import router

    settings = get_settings()

    def complete(prompt: str, system: str) -> str:
        return router.complete(
            prompt, model=settings.utility_model_extract, api_key=settings.anthropic_api_key,
            system=system, max_tokens=READER_MAX_TOKENS, timeout_s=settings.utility_llm_timeout_s,
        )

    return complete


def main(argv: list[str] | None = None, complete: Complete | None = None) -> int:
    parser = argparse.ArgumentParser(description="Score the answer reader against a gold file.")
    parser.add_argument("gold", help="YAML file of labelled answers")
    for flag, _metric, label in THRESHOLDS:
        parser.add_argument("--" + flag.replace("_", "-"), type=float, default=None,
                            help=f"fail when {label} is below this (0 to 1)")
    parser.add_argument("--show-misses", action="store_true",
                        help="list every difference from the labels")
    args = parser.parse_args(argv)
    try:
        gold = load_gold(args.gold)
    except (OSError, GoldError) as exc:
        print(f"Cannot use {args.gold}: {exc}")
        return 2
    report = evaluate(gold, complete or _router_complete())

    def show(value: float | None) -> str:
        return "no data" if value is None else f"{value:.2f}"

    c = report["counts"]
    print(f"Answer reader {report['reader_version']} on {report['examples']} labelled answers"
          f" ({report['unread']} not read)")
    print(f"  name precision   {show(report['name_precision'])}  "
          f"({c['matched']} of {c['predicted']} returned names are labelled)")
    print(f"  name recall      {show(report['name_recall'])}  "
          f"({c['matched']} of {c['expected']} labelled names were returned)")
    print(f"  stance accuracy  {show(report['stance_accuracy'])}  "
          f"({c['stance_ok']} of {c['matched']})")
    print(f"  position match   {show(report['position_exact'])}  "
          f"({c['position_ok']} of {c['matched']})")
    print(f"  top pick         {show(report['top_pick_accuracy'])}  "
          f"({c['top_pick_ok']} of {c['top_pick_labelled']})")
    if args.show_misses:
        for line in report["misses"]:
            print("  - " + line)
    failed = failures(report, {flag: getattr(args, flag) for flag, _m, _l in THRESHOLDS})
    for line in failed:
        print("BELOW THRESHOLD  " + line)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
