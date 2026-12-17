"""Agent portraits for the charm, read from the Mac at run time.

Put one image per agent in ~/ShellService/art/ (or $SHELL_CHARM_ART), named
after the agent id: splinter.png, donatello.jpg and so on. They never go in
the repository or the firmware: the bridge converts each one to 160 x 160
RGB565 and sends it over USB whenever the charm connects. Agents without an
image keep their coloured circle.
"""

from __future__ import annotations

import logging
import os
import struct
from collections.abc import Iterator
from pathlib import Path

from . import protocol

SIZE = 160
CHUNK = protocol.MAX_PAYLOAD - 4  # room for the offset
EXTENSIONS = (".png", ".jpg", ".jpeg", ".webp")
log = logging.getLogger("shell.charm")


def art_dir() -> Path:
    return Path(os.environ.get("SHELL_CHARM_ART", "~/ShellService/art")).expanduser()


def find(agent_id: str, folder: Path | None = None) -> Path | None:
    folder = folder or art_dir()
    for ext in EXTENSIONS:
        path = folder / f"{agent_id}{ext}"
        if path.is_file():
            return path
    return None


def rgb565(path: Path, size: int = SIZE) -> bytes:
    """Fit the image in a size x size square on black, as little-endian RGB565."""
    from PIL import Image  # only the bridge needs Pillow, and only for portraits

    with Image.open(path) as im:
        im = im.convert("RGBA")
        im.thumbnail((size, size), Image.Resampling.LANCZOS)
        canvas = Image.new("RGBA", (size, size), (0, 0, 0, 255))
        canvas.alpha_composite(im, ((size - im.width) // 2, (size - im.height) // 2))
        pixels = canvas.convert("RGB").tobytes()
    out = bytearray(size * size * 2)
    for i in range(size * size):
        r, g, b = pixels[3 * i], pixels[3 * i + 1], pixels[3 * i + 2]
        struct.pack_into("<H", out, 2 * i, ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3))
    return bytes(out)


def frames(agent_id: str, pixels: bytes, size: int = SIZE) -> Iterator[bytes]:
    yield protocol.message("ART", agent_id, str(size), str(size))
    for off in range(0, len(pixels), CHUNK):
        chunk = pixels[off : off + CHUNK]
        yield protocol.encode(protocol.PICTURE, struct.pack("<I", off) + chunk)
    yield protocol.message("ARTEND", agent_id)


class Portraits:
    """Converts each image once and again only when the file changes."""

    def __init__(self, folder: Path | None = None):
        self.folder = folder
        self._cache: dict[str, tuple[float, bytes]] = {}

    def get(self, agent_id: str) -> bytes | None:
        path = find(agent_id, self.folder)
        if path is None:
            return None
        mtime = path.stat().st_mtime
        hit = self._cache.get(agent_id)
        if hit and hit[0] == mtime:
            return hit[1]
        try:
            pixels = rgb565(path)
        except ImportError:
            log.warning("event=charm_art_skipped reason=no_pillow")
            return None
        except Exception:  # a broken image must not stop the bridge
            log.warning("event=charm_art_skipped agent=%s reason=unreadable", agent_id)
            return None
        self._cache[agent_id] = (mtime, pixels)
        return pixels

    def frames_for(self, agent_ids: list[str]) -> Iterator[bytes]:
        for agent_id in agent_ids:
            pixels = self.get(agent_id)
            if pixels is not None:
                yield from frames(agent_id, pixels)
