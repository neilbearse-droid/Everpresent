"""Wire format between the charm and the bridge, over USB serial.

Every frame is:

    A5 5A | type (1 byte) | length (uint16, little endian) | payload | check

`check` is the XOR of the type, both length bytes and every payload byte. A
receiver that sees garbage skips forward to the next A5 5A, so a stray log
line or a dropped byte costs one frame, never the session.

Types:
  M  message: UTF-8 fields joined by 0x1F. The first field names the message.
  A  audio (charm to Mac only): 16 kHz, 16-bit little-endian stereo frames.
  P  picture bytes (Mac to charm only): 4-byte little-endian offset, then
     RGB565 pixels. Sent between the messages ART and ARTEND, one frame per
     ARTNEXT from the charm (flow control: bursts overran its USB buffer).

firmware/shell_charm/protocol.h is the C++ side of this file. The tests check
the two against each other.
"""

from __future__ import annotations

from dataclasses import dataclass

MAGIC = b"\xa5\x5a"
SEP = "\x1f"
MAX_PAYLOAD = 4096
MESSAGE = ord("M")
AUDIO = ord("A")
PICTURE = ord("P")
TYPES = {MESSAGE, AUDIO, PICTURE}


@dataclass(frozen=True)
class Frame:
    kind: int
    payload: bytes

    @property
    def fields(self) -> list[str]:
        return self.payload.decode("utf-8", errors="replace").split(SEP)


def _check(kind: int, payload: bytes) -> int:
    c = kind ^ (len(payload) & 0xFF) ^ (len(payload) >> 8)
    for b in payload:
        c ^= b
    return c


def encode(kind: int, payload: bytes) -> bytes:
    if kind not in TYPES:
        raise ValueError("unknown frame type")
    if len(payload) > MAX_PAYLOAD:
        raise ValueError("payload too large")
    n = len(payload)
    return MAGIC + bytes([kind, n & 0xFF, n >> 8]) + payload + bytes([_check(kind, payload)])


def clean_field(text: str) -> str:
    """Fields can't contain the separator. Everything else is kept as is."""
    return text.replace(SEP, " ")


def message(*fields: str) -> bytes:
    """Encode one message. Long text is cut on a character boundary to fit."""
    raw = SEP.join(clean_field(f) for f in fields).encode("utf-8")
    if len(raw) > MAX_PAYLOAD:
        raw = raw[:MAX_PAYLOAD].decode("utf-8", errors="ignore").encode("utf-8")
    return encode(MESSAGE, raw)


class Parser:
    """Feed bytes as they arrive; collect complete, valid frames."""

    def __init__(self) -> None:
        self.buf = bytearray()
        self.dropped = 0  # bytes skipped while resynchronising

    def feed(self, data: bytes) -> list[Frame]:
        self.buf += data
        out: list[Frame] = []
        while True:
            start = self.buf.find(MAGIC)
            if start < 0:
                keep = 1 if self.buf.endswith(MAGIC[:1]) else 0
                self.dropped += len(self.buf) - keep
                del self.buf[: len(self.buf) - keep]
                return out
            if start:
                self.dropped += start
                del self.buf[:start]
            if len(self.buf) < 5:
                return out
            kind, n = self.buf[2], self.buf[3] | (self.buf[4] << 8)
            if kind not in TYPES or n > MAX_PAYLOAD:
                self.dropped += 2
                del self.buf[:2]
                continue
            end = 5 + n + 1
            if len(self.buf) < end:
                return out
            payload = bytes(self.buf[5 : 5 + n])
            if self.buf[5 + n] != _check(kind, payload):
                self.dropped += 2
                del self.buf[:2]
                continue
            del self.buf[:end]
            out.append(Frame(kind, payload))
