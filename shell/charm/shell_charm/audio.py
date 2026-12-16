"""Turn the charm's stereo stream into the mono WAV the service expects."""

from __future__ import annotations

import struct
import sys
from array import array

RATE = 16_000


def pick_channel(stereo: bytes) -> bytes:
    """The codec's microphone lands on one I2S slot. Keep the louder slot."""
    usable = len(stereo) - (len(stereo) % 4)
    samples = array("h")
    samples.frombytes(stereo[:usable])
    if sys.byteorder != "little":
        samples.byteswap()
    left, right = samples[0::2], samples[1::2]
    energy_l = sum(x * x for x in left)
    energy_r = sum(x * x for x in right)
    mono = left if energy_l >= energy_r else right
    if sys.byteorder != "little":
        mono.byteswap()
    return mono.tobytes()


def wav(mono: bytes, rate: int = RATE) -> bytes:
    """A 16-bit mono PCM WAV around raw samples."""
    header = b"RIFF" + struct.pack("<I", 36 + len(mono)) + b"WAVE"
    fmt = b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
    return header + fmt + b"data" + struct.pack("<I", len(mono)) + mono
