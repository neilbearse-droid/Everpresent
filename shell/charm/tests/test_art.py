"""Portraits: read from the Mac's art folder, converted, sent after the roster."""

from __future__ import annotations

import struct

from PIL import Image
from test_session import paired

from shell_charm import art, protocol


def reassemble(pictures: list[bytes]) -> bytes:
    out = bytearray()
    for p in pictures:
        (off,) = struct.unpack_from("<I", p)
        assert off == len(out)  # in order, no gaps
        out += p[4:]
    return bytes(out)


def test_conversion_fits_on_black_as_rgb565(tmp_path):
    # A wide red image with a transparent right half.
    im = Image.new("RGBA", (400, 200), (255, 0, 0, 255))
    im.paste((0, 0, 0, 0), (200, 0, 400, 200))
    path = tmp_path / "raphael.png"
    im.save(path)
    px = art.rgb565(path)
    assert len(px) == art.SIZE * art.SIZE * 2

    def at(x, y):
        return struct.unpack_from("<H", px, 2 * (y * art.SIZE + x))[0]

    assert at(10, 80) == 0xF800  # red, left half
    assert at(150, 80) == 0x0000  # transparent becomes black
    assert at(10, 5) == 0x0000  # letterbox above a wide image is black


def test_frames_fit_the_protocol():
    pixels = bytes(range(256)) * 200  # 51,200 bytes, like a portrait
    frames = protocol.Parser().feed(b"".join(art.frames("leonardo", pixels)))
    assert frames[0].fields == ["ART", "leonardo", "160", "160"]
    assert frames[-1].fields == ["ARTEND", "leonardo"]
    assert all(len(f.payload) <= protocol.MAX_PAYLOAD for f in frames)
    assert reassemble([f.payload for f in frames[1:-1]]) == pixels


def test_unreadable_or_missing_images_are_skipped(tmp_path):
    (tmp_path / "slash.png").write_bytes(b"not an image")
    portraits = art.Portraits(tmp_path)
    assert portraits.get("slash") is None
    assert portraits.get("karai") is None
    assert list(portraits.frames_for(["slash", "karai"])) == []


def test_portraits_follow_the_roster(live, tmp_path, monkeypatch, no_real_art):
    Image.new("RGB", (64, 64), (0, 0, 255)).save(no_real_art / "splinter.png")
    Image.new("RGB", (64, 64), (0, 255, 0)).save(no_real_art / "nobody.png")  # not in roster
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(protocol.Parser().feed(protocol.message("HELLO", "0.1.0", "v1"))[0])
    # Only the first frame goes out until the charm asks for more.
    assert [m[0] for m in charm.seen].count("ART") == 1 and charm.pictures == []
    nxt = protocol.Parser().feed(protocol.message("ARTNEXT"))[0]
    for _ in range(100):
        session.handle(nxt)
    kinds = [m[0] for m in charm.seen]
    assert kinds.index("ROSTER") < kinds.index("ART") < kinds.index("ARTEND")
    assert charm.last("ART") == ["ART", "splinter", "160", "160"]
    assert [m for m in charm.seen if m[0] == "ART"] == [["ART", "splinter", "160", "160"]]
    px = reassemble(charm.pictures)
    assert len(px) == 160 * 160 * 2
    assert struct.unpack_from("<H", px, 2 * (80 * 160 + 80))[0] == 0x001F  # blue


def test_no_art_folder_changes_nothing(live, tmp_path, monkeypatch):
    session, charm = paired(live, tmp_path, monkeypatch)
    session.handle(protocol.Parser().feed(protocol.message("HELLO", "0.1.0", "v1"))[0])
    assert "ROSTER" in [m[0] for m in charm.seen]
    assert charm.pictures == [] and "ART" not in [m[0] for m in charm.seen]


def test_art_stops_when_the_charm_never_asks(live, tmp_path, monkeypatch, no_real_art):
    Image.new("RGB", (64, 64), (0, 0, 255)).save(no_real_art / "splinter.png")
    session, charm = paired(live, tmp_path, monkeypatch)
    now = [0.0]
    session.clock = lambda: now[0]
    session.handle(protocol.Parser().feed(protocol.message("HELLO", "0.1.0", "v1"))[0])
    assert session.art_queue
    now[0] = 10.0
    session.tick()
    assert session.art_queue == []
