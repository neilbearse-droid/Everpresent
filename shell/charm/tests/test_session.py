"""A fake charm drives the real bridge against the real service (fixture
transcriber, mock model). No board, no network, no voice."""

from __future__ import annotations

import json
import time

from conftest import SPOKEN, LiveService, audio_frames, msg, tone_stereo

from shell_charm import __main__ as cli
from shell_charm import protocol
from shell_charm.client import ServiceClient
from shell_charm.session import Session


class Charm:
    """Collects what the bridge tells the charm."""

    def __init__(self):
        self.parser = protocol.Parser()
        self.seen: list[list[str]] = []
        self.pictures: list[bytes] = []

    def __call__(self, data: bytes) -> None:
        for f in self.parser.feed(data):
            if f.kind == protocol.PICTURE:
                self.pictures.append(f.payload)
            else:
                self.seen.append(f.fields)

    def phases(self) -> list[str]:
        return [m[1] for m in self.seen if m[0] == "PHASE"]

    def last(self, kind: str) -> list[str]:
        return [m for m in self.seen if m[0] == kind][-1]


def paired(live: LiveService, tmp_path, monkeypatch) -> tuple[Session, Charm]:
    monkeypatch.setattr(cli, "CONFIG", tmp_path / "charm.json")
    cli.main(["pair", "--service", live.url, "--code", live.code[:4] + "-" + live.code[4:]])
    cfg = json.loads((tmp_path / "charm.json").read_text())
    assert (tmp_path / "charm.json").stat().st_mode & 0o777 == 0o600
    charm = Charm()
    return Session(ServiceClient(cfg["service_url"], cfg["token"]), charm), charm


def until(session: Session, charm: Charm, phase: str, timeout: float = 15) -> list[str]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        session.tick()
        if charm.phases() and charm.phases()[-1] == phase:
            return charm.last("PHASE")
        time.sleep(0.05)
    raise AssertionError(f"never reached {phase}: {charm.phases()}")


def record(session: Session, agent: str = "splinter", seconds: float = 1.0, right=False):
    session.handle(msg("REC", agent))
    for f in audio_frames(tone_stereo(seconds, mic_on_right=right)):
        session.handle(f)
    session.handle(msg("STOP", "0"))


def test_tap_talk_review_ask_read(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(msg("HELLO", "0.1.0", "v1"))
    roster = charm.last("ROSTER")
    assert roster[1] == "1"  # synthetic demo workspace
    assert roster[2] == "splinter"  # Splinter first: the default
    assert "donatello" in roster and charm.last("LINK")[1] == "ok"

    record(session, right=True)  # mic on the right slot still works
    assert charm.phases()[:2] == ["sending", "transcribing"]
    review = until(session, charm, "review")
    assert review[2] == SPOKEN  # the exact transcript, shown before anything is sent
    assert live.llm.requests == []

    session.handle(msg("ASK", "splinter", "0"))
    assert charm.phases()[-1] == "working"
    ready = until(session, charm, "ready")
    assert ready[2] == "Donatello"  # Splinter routed it to the named agent
    assert ready[3]  # summary
    assert ready[6] == "mock"  # a mock is always labelled as one
    assert len(live.llm.requests) == 1

    session.handle(msg("DONE"))
    assert charm.phases()[-1] == "idle"


def test_named_agent_conflict_then_confirmed(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(msg("HELLO", "0.1.0", "v1"))
    record(session, agent="leonardo")
    until(session, charm, "review")
    session.handle(msg("ASK", "leonardo", "0"))
    conflict = charm.last("PHASE")
    assert conflict[1:5] == ["conflict", "donatello", "Donatello", "Leonardo"]
    assert live.llm.requests == []
    session.handle(msg("ASK", "donatello", "1"))
    assert until(session, charm, "ready")[2] == "Donatello"


def test_discard_and_cancel_send_nothing(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    record(session)
    until(session, charm, "review")
    job_id = session.job_id
    session.handle(msg("DISCARD"))
    assert charm.phases()[-1] == "idle"
    assert live.svc.jobs.db.one("SELECT state FROM jobs WHERE id=?", (job_id,))["state"] == (
        "cancelled"
    )
    session.handle(msg("REC", "splinter"))
    session.handle(msg("CANCEL"))
    assert charm.phases()[-1] == "idle" and session.job_id is None
    assert live.llm.requests == []


def test_silence_fails_cleanly(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(msg("REC", "splinter"))
    session.handle(protocol.Frame(protocol.AUDIO, b"\x00" * 64_000))
    session.handle(msg("STOP", "0"))
    failed = until(session, charm, "failed")
    assert "Couldn't hear anything" in failed[2] and failed[3] == "0"


def test_service_down_offers_retry_then_recovers(tmp_path, monkeypatch):
    live = LiveService(tmp_path / "svc")
    try:
        session, charm = paired(live, tmp_path, monkeypatch)
        real = session.client.base
        session.client.base = "http://127.0.0.1:9"  # nothing listens here
        record(session)
        failed = charm.last("PHASE")
        assert failed[1] == "failed" and failed[3] == "1"
        session.client.base = real
        session.handle(msg("RETRY"))  # same recording, same job ID
        assert until(session, charm, "review")[2] == SPOKEN
    finally:
        live.close()


def test_unpaired_charm_is_told_to_pair(live):
    charm = Charm()
    session = Session(ServiceClient(live.url, "shl_not_a_real_token"), charm)
    session.handle(msg("HELLO", "0.1.0", "v1"))
    assert charm.last("LINK")[1:] == ["down", "Pair the charm again"]


def test_serial_loop_reads_frames_from_the_port(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)

    class FakePort:
        def __init__(self, data: bytes):
            self.data = data

        def read(self, n: int) -> bytes:
            out, self.data = self.data[:7], self.data[7:]  # odd chunk sizes
            return out

    port = FakePort(b"\x00garbage" + protocol.message("HELLO", "0.1.0", "v2"))
    cli.run(port, session, protocol.Parser(), stop=lambda: not port.data)
    assert charm.last("ROSTER")[2] == "splinter"


def test_status_reports_ok_unpaired_and_down(live, tmp_path, monkeypatch, capsys):
    import pytest

    monkeypatch.setattr(cli, "CONFIG", tmp_path / "missing.json")
    with pytest.raises(SystemExit) as e:
        cli.main(["status"])
    assert e.value.code == 3

    paired(live, tmp_path, monkeypatch)
    capsys.readouterr()  # drop the pairing message
    cli.main(["status"])
    assert capsys.readouterr().out.startswith("OK: paired with")

    cfg = json.loads((tmp_path / "charm.json").read_text())
    (tmp_path / "charm.json").write_text(json.dumps({**cfg, "token": "shl_wrong"}))
    with pytest.raises(SystemExit) as e:
        cli.main(["status"])
    assert e.value.code == 3

    (tmp_path / "charm.json").write_text(json.dumps({**cfg, "service_url": "http://127.0.0.1:9"}))
    with pytest.raises(SystemExit) as e:
        cli.main(["status"])
    assert e.value.code == 2


def test_follow_up_continues_the_conversation(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(msg("HELLO", "0.1.0", "v1"))
    record(session, agent="donatello")
    until(session, charm, "review")
    session.handle(msg("ASK", "donatello", "0"))
    until(session, charm, "ready")
    first = session.job["thread_id"]

    # Follow up: the charm sends REC with the follow flag, straight from the answer.
    session.handle(msg("REC", "donatello", "1"))
    for f in audio_frames(tone_stereo(0.8)):
        session.handle(f)
    session.handle(msg("STOP", "0"))
    until(session, charm, "review")
    assert session.job["thread_id"] == first
    session.handle(msg("ASK", "donatello", "0"))
    until(session, charm, "ready")
    assert len(live.llm.requests) == 2
    assert live.llm.requests[0].history == []
    assert len(live.llm.requests[1].history) == 1  # the first exchange came along

    # Done ends the conversation: the next recording starts a new thread,
    # even if a (stale) follow flag arrives.
    session.handle(msg("DONE"))
    session.handle(msg("REC", "donatello", "1"))
    for f in audio_frames(tone_stereo(0.8)):
        session.handle(f)
    session.handle(msg("STOP", "0"))
    until(session, charm, "review")
    assert session.job["thread_id"] != first


def test_progress_notes_reach_the_charm_once_each():
    class Stub:
        def __init__(self):
            self.jobs = [
                {"state": "working", "assigned_agent": "donatello", "progress": "Checking Asana"},
                {"state": "working", "assigned_agent": "donatello", "progress": "Checking Asana"},
                {"state": "working", "assigned_agent": "donatello", "progress": "Searching Gmail"},
                {"state": "ready", "assigned_agent": "donatello", "summary": "Done."},
            ]

        def job(self, _):
            return self.jobs.pop(0)

    charm = Charm()
    s = Session(Stub(), charm)
    s.agents = {"donatello": "Donatello"}
    s.job_id, s.agent = "j1", "donatello"
    s.waiting_for = {"ready", "failed"}
    s.wait_until = time.monotonic() + 60
    for _ in range(4):
        s.next_poll = 0
        s.tick()
    notes = [m[3] for m in charm.seen if m[:2] == ["PHASE", "working"] and len(m) > 3]
    assert notes == ["Checking Asana", "Searching Gmail"]
    assert charm.phases()[-1] == "ready"
