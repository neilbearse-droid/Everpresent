"""Unit tests: audio decoding, whisper adapter, answer validation, routing,
benchmark metrics, the Anthropic adapter and the committed API contract."""

from __future__ import annotations

import hashlib
import json
import stat
from pathlib import Path
from types import SimpleNamespace

import pytest
from conftest import AUDIO

from shell_service import llm as llm_mod
from shell_service.__main__ import main as cli_main
from shell_service.audio import AudioRejected, check_container, decode, pcm_to_wav, sniff_container
from shell_service.bench import critical_tokens, entity_hit, run_benchmark, score_clip, wer
from shell_service.config import FIXTURES_DIR, REPO_SHELL_DIR, default_settings
from shell_service.dojo import load_dojo
from shell_service.llm import AnthropicLLM, Exchange, LLMRequest, ProviderError, parse_answer
from shell_service.transcribe import WhisperCppTranscriber
from shell_service.vocabulary import build_hints


def _decode(name: str):
    data = (AUDIO / name).read_bytes()
    return decode(data, hashlib.sha256(data).hexdigest())


# --- audio ---------------------------------------------------------------


def test_decode_gives_raw_pcm_at_16k_mono():
    a = _decode("donnie-cpl.m4a")
    assert abs(a.duration_seconds - 3.5) < 0.1
    assert len(a.pcm) % 2 == 0
    assert not a.pcm.startswith(b"RIFF")  # raw PCM, never a WAV header
    assert a.rms > 1000


def test_wav_input_is_decoded_not_passed_through():
    a = _decode("wav-fallback.wav")
    raw = (AUDIO / "wav-fallback.wav").read_bytes()
    assert a.pcm != raw and not a.pcm.startswith(b"RIFF")
    assert abs(a.duration_seconds - 2.0) < 0.05


def test_decode_rejections():
    with pytest.raises(AudioRejected) as e:
        _decode("silence.m4a")
    assert e.value.code == "silence"
    with pytest.raises(AudioRejected) as e:
        _decode("damaged.m4a")
    assert e.value.code == "damaged_audio"
    with pytest.raises(AudioRejected) as e:
        _decode("too-long.m4a")
    assert e.value.code == "too_long"


def test_container_sniffing():
    assert sniff_container((AUDIO / "donnie-cpl.m4a").read_bytes()) == "m4a"
    assert sniff_container((AUDIO / "wav-fallback.wav").read_bytes()) == "wav"
    with pytest.raises(AudioRejected):
        check_container("audio/wav", (AUDIO / "donnie-cpl.m4a").read_bytes())
    with pytest.raises(AudioRejected):
        check_container("audio/mp4", b"garbage bytes here")


def test_pcm_to_wav_round_trip():
    pcm = b"\x01\x00\xff\x7f" * 100
    wav = pcm_to_wav(pcm)
    assert wav.startswith(b"RIFF") and wav.endswith(pcm)


# --- whisper adapter ----------------------------------------------------------


def test_whisper_adapter_uses_isolated_wav_and_keeps_unicode(tmp_path: Path):
    """A fake whisper-cli checks it got a real WAV and writes curly quotes."""
    fake = tmp_path / "whisper-cli"
    log = tmp_path / "args.json"
    fake.write_text(
        "#!/usr/bin/env python3\n"
        "import json, sys, wave\n"
        "a = sys.argv[1:]\n"
        f"json.dump(a, open({str(log)!r}, 'w'))\n"
        "w = wave.open(a[a.index('-f') + 1]); assert w.getframerate() == 16000 and w.getnchannels() == 1\n"
        "open(a[a.index('-of') + 1] + '.txt', 'w', encoding='utf-8').write(' Raph, what’s next?\\n')\n"
    )
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    model = tmp_path / "ggml-large-v3-turbo.bin"
    model.write_bytes(b"x")
    t = WhisperCppTranscriber(str(fake), model)
    out = t.transcribe(_decode("donnie-cpl.m4a"), "Botnia, GA4.")
    assert out == "Raph, what’s next?"
    args = json.loads(log.read_text())
    assert args[args.index("--prompt") + 1] == "Botnia, GA4."
    wav_path = Path(args[args.index("-f") + 1])
    assert not wav_path.exists()  # temporary folder removed


def test_whisper_missing_model_is_unavailable(tmp_path: Path):
    from shell_service.transcribe import TranscriptionFailed

    t = WhisperCppTranscriber("whisper-cli", tmp_path / "missing.bin")
    with pytest.raises(TranscriptionFailed) as e:
        t.transcribe(_decode("donnie-cpl.m4a"), None)
    assert e.value.code == "transcriber_unavailable"


# --- answers -------------------------------------------------------------------


def test_parse_answer_house_style():
    long_summary = "Do this first. " + " ".join(["word"] * 60) + "."
    raw = json.dumps(
        {
            "summary": long_summary + " — then that",
            "details": "Step one — step two.",
            "data_gaps": [],
            "snapshot_date": None,
            "action_status": "draft",
        }
    )
    a = parse_answer(raw)
    assert len(a.summary.split()) <= 50
    assert a.summary == "Do this first."
    assert "—" not in a.details and "word" in a.details
    assert a.data_gaps == ["No account data connected"]
    assert a.action_status == "draft"


@pytest.mark.parametrize(
    "raw",
    [
        "",
        "[]",
        "{",
        '{"summary": "x", "details": "y", "data_gaps": "none"}',
        '{"summary": "x", "action_status": "executed"}',
    ],
)
def test_parse_answer_rejects_malformed(raw):
    with pytest.raises(ProviderError) as e:
        parse_answer(raw)
    assert e.value.code == "provider_malformed"


def test_anthropic_adapter_request_shape_and_errors():
    import anthropic

    calls = []

    class FakeMessages:
        def __init__(self, result):
            self.result = result

        def create(self, **params):
            calls.append(params)
            if isinstance(self.result, Exception):
                raise self.result
            return self.result

    def client(result):
        m = FakeMessages(result)
        return SimpleNamespace(messages=m, beta=SimpleNamespace(messages=m))

    req = LLMRequest("j", "donatello", "Donatello", "SYSTEM", [Exchange("q1", "a1")], "q2")
    ok = SimpleNamespace(
        stop_reason="end_turn", content=[SimpleNamespace(type="text", text='{"a":1}')]
    )
    llm = AnthropicLLM("claude-opus-5-5", client=client(ok))
    assert llm.complete(req) == '{"a":1}'
    p = calls[-1]
    assert p["model"] == "claude-opus-5-5"
    assert [m["role"] for m in p["messages"]] == ["user", "assistant", "user"]
    assert p["fallbacks"] == "default" and "tools" not in p
    assert p["output_config"]["effort"] == "medium"
    # Each agent's files are cached for an hour: watch questions are minutes apart.
    assert p["system"][0]["cache_control"] == {"type": "ephemeral", "ttl": "1h"}
    assert AnthropicLLM("m", client=client(ok), cache_ttl="5m").params(req)["system"][0][
        "cache_control"
    ] == {"type": "ephemeral"}

    refused = SimpleNamespace(stop_reason="refusal", content=[])
    with pytest.raises(ProviderError) as e:
        AnthropicLLM("m", client=client(refused)).complete(req)
    assert e.value.code == "provider_refused"

    timeout = anthropic.APITimeoutError(request=SimpleNamespace())  # type: ignore[arg-type]
    with pytest.raises(ProviderError) as e:
        AnthropicLLM("m", client=client(timeout)).complete(req)
    assert e.value.code == "unconfirmed"

    import httpx

    def status_error(code):
        r = httpx.Response(code, request=httpx.Request("POST", "https://api.anthropic.com"))
        return anthropic.APIStatusError("x", response=r, body=None)

    for code, want in [
        (401, "provider_auth"),
        (403, "provider_auth"),
        (402, "provider_billing"),
        (400, "provider_rejected"),
    ]:
        with pytest.raises(ProviderError) as e:
            AnthropicLLM("m", client=client(status_error(code))).complete(req)
        assert e.value.code == want, code

    no_creds = TypeError("Could not resolve authentication method. Expected api_key ...")
    with pytest.raises(ProviderError) as e:
        AnthropicLLM("m", client=client(no_creds)).complete(req)
    assert e.value.code == "provider_auth"
    # Other TypeErrors are real bugs and must not be hidden.
    with pytest.raises(TypeError):
        AnthropicLLM("m", client=client(TypeError("bad arg"))).complete(req)


def test_house_rules_forbid_fabrication():
    rules = llm_mod.HOUSE_RULES.lower()
    assert "never state or" in rules and "no tools" in rules and "em dash" in rules


# --- dojo, routing and vocabulary ------------------------------------------------


@pytest.fixture
def dojo():
    return load_dojo("synthetic", FIXTURES_DIR / "dojo", demo=True)


@pytest.mark.parametrize(
    "text,expected",
    [
        ("Donnie, compare MMA and MMAI. Don't combine them.", "donatello"),
        ("Hey Raph, what's the risk?", "raphael"),
        ("Mikey, three Botnia hooks. No discount.", "michelangelo"),
        ("Leo: plan my week", "leonardo"),
        ("Splinter, move the review from Tuesday to Thursday.", "splinter"),
        ("Slash, review the search terms.", "slash"),
        ("Compare these two options.", None),
        ("Donnie and Raph should both look", None),
    ],
)
def test_addressee(dojo, text, expected):
    assert dojo.find_addressee(text) == expected


def test_route_with_specialist_selected_keeps_selection(dojo):
    r = dojo.route("leonardo", "Donnie, check GA4.")
    assert r.assigned == "leonardo" and r.addressee == "donatello"


def test_route_named_but_unavailable(dojo):
    r = dojo.route("splinter", "Slash, review the search terms for Patagonia Burlington.")
    assert r.assigned == "splinter" and r.reason == "named_unavailable"


def test_conflicting_drive_copies_are_flagged(tmp_path: Path):
    d = tmp_path / "dojo"
    d.mkdir()
    for f in (FIXTURES_DIR / "dojo").iterdir():
        (d / f.name).write_bytes(f.read_bytes())
    (d / "DONATELLO (1).md").write_text("old copy")
    (d / "SPLINTER.md").unlink()
    dj = load_dojo("x", d, demo=False)
    assert dj.conflicts == ["DONATELLO (1).md"]
    assert dj.missing_root == ["SPLINTER.md"]
    assert not dj.agents["donatello"].available  # needs SPLINTER.md too
    assert dj.revision.startswith("rev-")


def test_hints_are_short_and_scoped(dojo):
    s = default_settings(Path("/tmp/unused"))
    ws = s.workspaces["synthetic"]
    hints = build_hints(dojo, ws.vocabulary_file, "donatello")
    assert hints.startswith("Donatello, Donnie")
    for term in ["TWOSIX.TWO", "Botnia", "Queen's", "GA4", "Mikey"]:
        assert term in hints
    assert "Metalhead" not in hints
    assert len(hints) <= 601


# --- benchmark -----------------------------------------------------------------


def test_wer_and_critical_tokens():
    assert wer("Pacing is fifteen per cent behind", "pacing is fifteen percent behind") == (0, 5)
    assert wer("a b c", "a x c") == (1, 3)
    ref = "Karai, pacing is fifteen per cent behind, not fifty."
    r = score_clip(
        {"file": "f", "setting": "s", "reference": ref, "entities": ["Karai"]},
        "Kari, pacing is fifty per cent behind.",
        1.0,
        True,
    )
    assert r.critical and "not" in r.critical_missed and "fifteen" in r.critical_missed
    assert r.entities_hit == 0
    assert critical_tokens("Move it from Tuesday to Friday, $125,000")["tuesday"] == 1
    assert entity_hit("Queen's", "at Queen’s today") and not entity_hit("MMA", "MMAI only")
    assert entity_hit("TWOSIX.TWO", "the TWOSIX.TWO account")


def test_benchmark_runs_end_to_end_on_fixtures(tmp_path: Path):
    s = default_settings(tmp_path / "data")
    report = run_benchmark(
        s, FIXTURES_DIR / "benchmark" / "manifest.fixture.json", tmp_path / "out"
    )
    assert "| hints, all | 4 | 0.0% | 100.0% | 0 |" in report
    assert "| no hints, all | 4 |" in report
    results = json.loads((tmp_path / "out" / "results.json").read_text())
    silence = [r for r in results if r["file"].endswith("silence.m4a")]
    assert all(r["error"] == "AudioRejected:silence" for r in silence)


# --- contract ------------------------------------------------------------------


def test_committed_openapi_matches_the_app(tmp_path: Path, capsys):
    cli_main(["openapi"])
    generated = json.loads(capsys.readouterr().out)
    committed = json.loads((REPO_SHELL_DIR / "contracts" / "openapi.json").read_text())
    assert generated == committed, (
        "run: python -m shell_service openapi --out ../contracts/openapi.json"
    )


def test_example_config_parses_for_tailscale(tmp_path: Path, capsys):
    from shell_service.config import load_settings

    example = REPO_SHELL_DIR / "service" / "config.example.toml"
    s = load_settings(example)
    assert s.host == "127.0.0.1"  # Funnel reaches it locally; nothing listens on the LAN
    assert s.public_url == "https://your-mac.your-tailnet.ts.net"
    assert s.tls.certfile is None
    assert s.llm.daily_call_limit == 100
    assert s.llm.provider == "mock" and s.transcriber.provider == "fixture"

    cfg = tmp_path / "config.toml"
    cfg.write_text(
        '[service]\ndata_dir = "var"\npublic_url = "https://mac.example.ts.net"\n',
        encoding="utf-8",
    )
    cli_main(["--config", str(cfg), "pair"])
    out = capsys.readouterr().out
    assert "Watch address: https://mac.example.ts.net" in out
    assert "Pairing code:" in out


def test_now_notes_reach_every_agent(tmp_path: Path):
    import json

    d = tmp_path / "dojo"
    d.mkdir()
    for f in (FIXTURES_DIR / "dojo").iterdir():
        (d / f.name).write_bytes(f.read_bytes())
    assert "NOW.md" not in load_dojo("x", d, demo=False).files_for("donatello", "hi")
    (d / "NOW.md").write_text("# Now (Dec 16)\n- Client A launch Friday")
    (d / "CLIENTS.md").write_text("shared")
    roster = json.loads((d / "roster.json").read_text())
    roster["shared_files"] = ["CLIENTS.md"]
    (d / "roster.json").write_text(json.dumps(roster))
    dj = load_dojo("x", d, demo=False)
    assert dj.files_for("donatello", "what's live?") == [
        "SPLINTER.md",
        "OPERATIONS.md",
        "NOW.md",
        "CLIENTS.md",
        "DONATELLO.md",
    ]
    assert dj.files_for("splinter", "hi")[:4] == [
        "SPLINTER.md",
        "OPERATIONS.md",
        "NOW.md",
        "CLIENTS.md",
    ]
    assert "NOW.md" in llm_mod.HOUSE_RULES


def test_hints_name_the_tools_neil_says_out_loud(dojo):
    hints = build_hints(dojo, None, "donatello")
    assert "Asana" in hints and "QuickBooks" in hints  # "a sauna" was the old result
