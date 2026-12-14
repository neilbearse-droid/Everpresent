"""Capture real responses from the service into fixtures/api/*.json.

The watch's ShellCore tests decode these files, so both sides are tested
against the same bytes. IDs and timestamps are replaced with fixed values.

    .venv/bin/python tools/capture_api_fixtures.py
"""

from __future__ import annotations

import json
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from conftest import Harness  # noqa: E402

from shell_service.config import FIXTURES_DIR  # noqa: E402

OUT = FIXTURES_DIR / "api"
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
TS = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+Z")


def stable(obj, ids: dict[str, str]):
    text = json.dumps(obj, ensure_ascii=False)

    def sub(m):
        return ids.setdefault(m.group(0), f"00000000-0000-4000-8000-{len(ids) + 1:012d}")

    text = UUID.sub(sub, text)
    text = TS.sub("2026-12-13T16:30:00.000000Z", text)
    return json.loads(text)


def main() -> None:
    ids: dict[str, str] = {}
    out: dict[str, object] = {}
    with tempfile.TemporaryDirectory() as tmp:
        hx = Harness(Path(tmp))
        out["agents"] = hx.client.get("/v1/agents", headers=hx.h()).json()
        job, r = hx.upload("donnie-cpl.m4a", agent="donatello")
        out["job_received"] = r.json()
        hx.drain()
        out["job_review"] = hx.job(job)
        out["job_queued"] = hx.ask(job).json()
        hx.drain()
        out["job_ready"] = hx.job(job)
        other = hx.to_review("donnie-cpl.m4a", agent="leonardo")
        out["error_addressee_conflict"] = hx.ask(other).json()
        silent, _ = hx.upload("silence.m4a")
        hx.drain()
        out["job_failed_silence"] = hx.job(silent)
        out["jobs_page"] = hx.client.get("/v1/jobs?limit=2", headers=hx.h()).json()
        out["delete"] = hx.client.delete(f"/v1/jobs/{other}", headers=hx.h()).json()
    OUT.mkdir(exist_ok=True)
    for name, body in out.items():
        (OUT / f"{name}.json").write_text(
            json.dumps(stable(body, ids), indent=2, ensure_ascii=False, sort_keys=True) + "\n",
            encoding="utf-8",
        )
    print(f"wrote {len(out)} files to {OUT}")


if __name__ == "__main__":
    main()
