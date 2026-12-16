from __future__ import annotations

import subprocess
from pathlib import Path

import pytest
from conftest import tone_stereo

from shell_charm import protocol
from shell_charm.audio import pick_channel, wav


def test_message_round_trip_keeps_unicode():
    raw = protocol.message("PHASE", "review", "Donnie’s CPL is up 12% — café")
    (frame,) = protocol.Parser().feed(raw)
    assert frame.fields == ["PHASE", "review", "Donnie’s CPL is up 12% — café"]


def test_separator_inside_text_cannot_split_fields():
    (frame,) = protocol.Parser().feed(protocol.message("PHASE", "review", "a\x1fb"))
    assert frame.fields == ["PHASE", "review", "a b"]


def test_long_text_is_cut_on_a_character_boundary():
    (frame,) = protocol.Parser().feed(protocol.message("X", "é" * 5000))
    assert len(frame.payload) <= protocol.MAX_PAYLOAD
    assert frame.fields[1] == "é" * (len(frame.fields[1]))


def test_parser_resyncs_after_noise_and_bad_frames():
    good = protocol.message("PING")
    corrupt = bytearray(protocol.message("PHASE", "idle"))
    corrupt[-1] ^= 0xFF  # bad check byte
    stream = b"boot log line\r\n" + bytes(corrupt) + b"\xa5" + good
    p = protocol.Parser()
    frames = []
    for i in range(0, len(stream), 3):  # arrives in small pieces
        frames += p.feed(stream[i : i + 3])
    assert [f.fields for f in frames] == [["PING"]]
    assert p.dropped > 0


def test_audio_frames_and_size_limits():
    f = protocol.encode(protocol.AUDIO, b"\x01\x02" * 1024)
    (frame,) = protocol.Parser().feed(f)
    assert frame.kind == protocol.AUDIO and len(frame.payload) == 2048
    with pytest.raises(ValueError):
        protocol.encode(protocol.AUDIO, b"\x00" * (protocol.MAX_PAYLOAD + 1))


@pytest.mark.parametrize("right", [False, True])
def test_louder_slot_becomes_the_mono_clip(right):
    stereo = tone_stereo(0.25, mic_on_right=right)
    mono = pick_channel(stereo)
    assert len(mono) == len(stereo) // 2
    assert any(mono)  # the silent slot was not chosen
    w = wav(mono)
    assert w[:4] == b"RIFF" and w[8:12] == b"WAVE" and len(w) == 44 + len(mono)


def test_cpp_parser_agrees_with_python(tmp_path: Path):
    """firmware/shell_charm/protocol.h decodes what Python encodes, and back."""
    header = Path(__file__).resolve().parents[1] / "firmware" / "shell_charm" / "protocol.h"
    src = tmp_path / "t.cpp"
    src.write_text(
        '#include "protocol.h"\n#include <cstdio>\n#include <vector>\n'
        "int main(){std::vector<unsigned char> in; int c; while((c=getchar())!=EOF) in.push_back(c);\n"
        "charm::Parser p; for(auto b: in){ if(p.feed(b)){ const auto&f=p.frame();\n"
        "  unsigned char out[charm::kMaxFrame]; size_t n=charm::encode(f.type,f.payload,f.length,out);\n"
        "  fwrite(out,1,n,stdout);} }\n return 0;}\n",
        encoding="utf-8",
    )
    exe = tmp_path / "t"
    subprocess.run(
        [
            "g++",
            "-std=c++17",
            "-Wall",
            "-Werror",
            "-I",
            str(header.parent),
            str(src),
            "-o",
            str(exe),
        ],
        check=True,
    )
    stream = (
        b"noise"
        + protocol.message("PHASE", "ready", "Donatello", "Check tracking — first.", "", "", "mock")
        + protocol.encode(protocol.AUDIO, bytes(range(256)) * 8)
        + protocol.encode(protocol.PICTURE, bytes(range(256)) * 16)
        + b"\xa5\x5a\x4d\xff\xff"  # impossible length: skipped
        + protocol.message("PING")
    )
    out = subprocess.run([str(exe)], input=stream, capture_output=True, check=True).stdout
    frames = protocol.Parser().feed(out)
    kinds = [protocol.MESSAGE, protocol.AUDIO, protocol.PICTURE, protocol.MESSAGE]
    assert [f.kind for f in frames] == kinds
    assert frames[0].fields[3] == "Check tracking — first."
    assert frames[1].payload == bytes(range(256)) * 8
    assert frames[2].payload == bytes(range(256)) * 16
    assert frames[3].fields == ["PING"]
