"""The Desk page: static files with a strict policy, and portraits for paired devices only."""

from __future__ import annotations

import json

from shell_service import deskpage
from shell_service.__main__ import _settings, main
from shell_service.config import FIXTURES_DIR


def test_page_and_assets_are_served_with_a_strict_policy(hx):
    for path, kind in [
        ("/desk", "text/html"),
        ("/desk/desk.css", "text/css"),
        ("/desk/desk.js", "text/javascript"),
    ]:
        r = hx.client.get(path)
        assert r.status_code == 200, path
        assert r.headers["content-type"].startswith(kind)
        csp = r.headers["content-security-policy"]
        assert "script-src 'self'" in csp and "frame-ancestors 'none'" in csp
        assert "unsafe-inline" not in csp
        assert r.headers["x-content-type-options"] == "nosniff"
    html = hx.client.get("/desk").text
    assert '<script src="/desk/desk.js"' in html and "onclick" not in html


def test_only_the_three_files_are_reachable(hx):
    for path in ["/desk/index.html", "/desk/..%2Fapp.py", "/desk/deskpage.py", "/desk/nope.js"]:
        assert hx.client.get(path).status_code == 404, path


def test_desk_is_not_in_the_api_contract(hx):
    paths = hx.client.app.openapi()["paths"]
    assert not [p for p in paths if p.startswith("/desk")]


def test_portraits_need_a_paired_device(hx, tmp_path, monkeypatch):
    art = tmp_path / "art"
    art.mkdir()
    (art / "donatello.png").write_bytes(b"\x89PNG\r\n\x1a\nfake")
    monkeypatch.setenv("SHELL_ART_DIR", str(art))
    assert hx.client.get("/desk/art/donatello").status_code == 401
    r = hx.client.get("/desk/art/donatello", headers=hx.h())
    assert r.status_code == 200 and r.headers["content-type"] == "image/png"
    assert r.content.startswith(b"\x89PNG")
    assert hx.client.get("/desk/art/leonardo", headers=hx.h()).status_code == 404
    assert hx.client.get("/desk/art/..%2F..%2Fetc", headers=hx.h()).status_code == 404
    assert deskpage.art_dir() == art


def test_any_audio_demo_uses_the_live_demo_transcript(tmp_path):
    import argparse

    args = argparse.Namespace(
        config=str(tmp_path / "real.toml"),
        demo=True,
        any_audio=True,
        data_dir=str(tmp_path),
        cmd="serve",
    )
    (tmp_path / "real.toml").write_text("this would fail to parse = = =")  # demo ignores it
    s = _settings(args)
    assert s.transcriber.fixture_transcripts == FIXTURES_DIR / "transcripts-live-demo.json"
    data = json.loads(s.transcriber.fixture_transcripts.read_text())
    assert data["default"]


def test_demo_cli_still_parses(capsys, tmp_path):
    main(["--demo", "--any-audio", "--data-dir", str(tmp_path), "devices"])


def test_timing_shows_where_the_time_went(hx):
    job_id = hx.to_review("donnie-cpl.m4a")
    t = hx.client.get(f"/desk/timing/{job_id}", headers=hx.h()).json()
    assert t["audio_seconds"] > 0 and t["transcribe_ms"] >= 0
    assert t["answer_ms"] is None and t["model_ms"] is None  # not asked yet

    assert hx.ask(job_id).status_code == 202
    hx.drain()
    assert hx.job(job_id)["state"] == "ready"
    t = hx.client.get(f"/desk/timing/{job_id}", headers=hx.h()).json()
    assert t["answer_ms"] >= 0 and t["model_ms"] >= 0 and t["provider"] == "mock"
    assert set(t) == {"audio_seconds", "transcribe_ms", "answer_ms", "model_ms", "provider"}


def test_timing_is_private_to_the_device(hx):
    job_id = hx.to_review("donnie-cpl.m4a")
    assert hx.client.get(f"/desk/timing/{job_id}").status_code == 401
    other = hx.pair("Someone else")
    assert hx.client.get(f"/desk/timing/{job_id}", headers=hx.h(other)).status_code == 404


def _try_args(tmp_path, yes=True):
    import argparse

    return argparse.Namespace(
        config=str(tmp_path / "none.toml"),
        demo=False,
        any_audio=False,
        data_dir=None,
        cmd="try-claude",
        yes=yes,
    )


def test_try_claude_needs_yes_and_makes_no_call_without_it(tmp_path, capsys):
    from shell_service.__main__ import cmd_try_claude
    from shell_service.llm import MockLLM

    llm = MockLLM()
    assert cmd_try_claude(_try_args(tmp_path, yes=False), llm=llm) == 2
    assert llm.requests == []
    assert "--yes" in capsys.readouterr().out


def test_try_claude_runs_one_question_end_to_end(tmp_path, capsys):
    from shell_service.__main__ import cmd_try_claude
    from shell_service.llm import MockLLM

    llm = MockLLM()
    assert cmd_try_claude(_try_args(tmp_path), llm=llm) == 0
    assert len(llm.requests) == 1  # exactly one call
    out = capsys.readouterr().out
    assert "Question: Donnie" in out and "Summary:" in out and "It works" in out


def test_try_claude_reports_a_failure_plainly(tmp_path, capsys):
    from shell_service.__main__ import cmd_try_claude
    from shell_service.llm import MockLLM, ProviderError

    llm = MockLLM()
    llm.script.append(ProviderError("provider_rejected"))
    assert cmd_try_claude(_try_args(tmp_path), llm=llm) == 1
    out = capsys.readouterr().out
    assert "FAILED: provider_rejected" in out and "ant auth login" in out
