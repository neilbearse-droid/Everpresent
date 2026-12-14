"""Per-device credentials and local pairing.

Pairing starts on the Mac (`shell-service pair`), which prints a short code
that lives five minutes, works once and burns after five wrong guesses. The
watch trades it for a device token it keeps in Keychain. Only a SHA-256 of
each code and token is stored.
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
import uuid
from dataclasses import dataclass
from datetime import timedelta

from .db import Database, iso, now
from .errors import ShellError

CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O/1/I/L
CODE_LENGTH = 8
GLOBAL_FAILURE_WINDOW = timedelta(minutes=10)
GLOBAL_FAILURE_LIMIT = 20


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def normalise_code(code: str) -> str:
    return "".join(ch for ch in code.upper() if ch.isalnum())


@dataclass
class Device:
    id: str
    name: str


def create_pairing_code(db: Database, ttl_seconds: int) -> str:
    code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
    t = now()
    with db.tx() as conn:
        # One live code at a time: issuing a new one retires the others.
        conn.execute("DELETE FROM pairing_codes WHERE used_at IS NULL")
        conn.execute(
            "INSERT INTO pairing_codes(code_hash, created_at, expires_at) VALUES (?,?,?)",
            (_hash(code), iso(t), iso(t + timedelta(seconds=ttl_seconds))),
        )
    return code


def redeem_pairing_code(
    db: Database, code: str, device_name: str, max_attempts: int
) -> tuple[Device, str]:
    t = now()
    norm = normalise_code(code)
    failure: ShellError | None = None
    device: Device | None = None
    token = ""
    # Failures are committed before the error is raised, so attempts count.
    with db.tx() as conn:
        recent = conn.execute(
            "SELECT COUNT(*) FROM pairing_failures WHERE at > ?", (iso(t - GLOBAL_FAILURE_WINDOW),)
        ).fetchone()[0]
        live = conn.execute(
            "SELECT * FROM pairing_codes WHERE used_at IS NULL AND expires_at > ? "
            "ORDER BY created_at DESC LIMIT 1",
            (iso(t),),
        ).fetchone()
        if recent >= GLOBAL_FAILURE_LIMIT:
            failure = ShellError(
                429, "pairing_locked", "Too many pairing attempts. Wait ten minutes."
            )
        elif live is None:
            conn.execute("INSERT INTO pairing_failures(at) VALUES (?)", (iso(t),))
            failure = ShellError(
                401, "pairing_invalid", "That code isn't valid. Start pairing on the Mac."
            )
        elif not hmac.compare_digest(live["code_hash"], _hash(norm)):
            attempts = live["attempts"] + 1
            conn.execute("INSERT INTO pairing_failures(at) VALUES (?)", (iso(t),))
            if attempts >= max_attempts:
                conn.execute("DELETE FROM pairing_codes WHERE code_hash = ?", (live["code_hash"],))
            else:
                conn.execute(
                    "UPDATE pairing_codes SET attempts = ? WHERE code_hash = ?",
                    (attempts, live["code_hash"]),
                )
            failure = ShellError(
                401, "pairing_invalid", "That code isn't valid. Check it on the Mac."
            )
        else:
            conn.execute(
                "UPDATE pairing_codes SET used_at = ? WHERE code_hash = ?",
                (iso(t), live["code_hash"]),
            )
            device = Device(id=str(uuid.uuid4()), name=(device_name or "Apple Watch")[:64])
            token = "shl_" + secrets.token_urlsafe(32)
            conn.execute(
                "INSERT INTO devices(id, name, token_hash, created_at) VALUES (?,?,?,?)",
                (device.id, device.name, _hash(token), iso(t)),
            )
    if failure is not None or device is None:
        raise failure or ShellError(500, "pairing_failed", "Pairing failed. Try again.")
    return device, token


def authenticate(db: Database, authorization: str | None) -> Device:
    if not authorization or not authorization.startswith("Bearer "):
        raise ShellError(401, "unauthorized", "This watch isn't paired. Pair it from the Mac.")
    token = authorization.removeprefix("Bearer ").strip()
    row = db.one("SELECT id, name, revoked_at FROM devices WHERE token_hash = ?", (_hash(token),))
    if row is None or row["revoked_at"] is not None:
        raise ShellError(401, "unauthorized", "This watch isn't paired. Pair it from the Mac.")
    return Device(id=row["id"], name=row["name"])


def revoke_device(db: Database, device_id: str) -> bool:
    with db.tx() as conn:
        cur = conn.execute(
            "UPDATE devices SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL",
            (iso(now()), device_id),
        )
        return cur.rowcount == 1


def list_devices(db: Database) -> list[dict]:
    return [dict(r) for r in db.all("SELECT id, name, created_at, revoked_at FROM devices")]


def purge_expired_codes(db: Database) -> None:
    t = now()
    with db.tx() as conn:
        conn.execute(
            "DELETE FROM pairing_codes WHERE expires_at < ? OR used_at IS NOT NULL", (iso(t),)
        )
        conn.execute("DELETE FROM pairing_failures WHERE at < ?", (iso(t - GLOBAL_FAILURE_WINDOW),))
