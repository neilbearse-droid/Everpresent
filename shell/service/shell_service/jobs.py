"""Jobs: the durable queue and every state transition.

Server states: received -> transcribing -> review -> queued -> working -> ready,
plus failed, cancelled and expired. Work is persisted before it is
acknowledged; the single worker claims one job at a time with a conditional
UPDATE, so a job can't be processed twice. Logs carry opaque IDs, timings and
error categories only.
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import os
import threading
import time
import unicodedata
import uuid
from datetime import timedelta
from pathlib import Path

from .audio import ALLOWED_CONTENT_TYPES, AudioRejected, check_container, decode
from .config import MAX_UPLOAD_BYTES, Settings
from .db import Database, iso, now, parse_iso
from .dojo import Dojo, load_dojo
from .errors import JOB_ERROR_TEXT, ShellError, job_error_message
from .llm import LLM, Exchange, LLMRequest, ProviderError, build_system, parse_answer
from .transcribe import Transcriber, TranscriptionFailed
from .vocabulary import build_hints

log = logging.getLogger("shell")

MAX_TEXT_CHARS = 4000
TERMINAL = {"ready", "failed", "cancelled", "expired"}


def _uuid(value: str, what: str) -> str:
    try:
        return str(uuid.UUID(value))
    except (ValueError, AttributeError, TypeError) as exc:
        raise ShellError(400, "invalid_id", f"The {what} isn't a valid ID.") from exc


class JobService:
    def __init__(self, settings: Settings, db: Database, transcriber: Transcriber, llm: LLM):
        self.settings = settings
        self.db = db
        self.transcriber = transcriber
        self.llm = llm
        self.wake = threading.Event()
        self._dojo_cache: dict[str, tuple[tuple, Dojo]] = {}

    # --- Dojo ----------------------------------------------------------
    def dojo(self, workspace_id: str) -> Dojo:
        ws = self.settings.workspaces.get(workspace_id)
        if ws is None:
            raise ShellError(
                400, "invalid_workspace", "That workspace isn't configured on the Mac."
            )
        d = ws.dojo_dir
        stamp = (
            tuple(sorted((p.name, p.stat().st_mtime_ns) for p in d.iterdir())) if d.is_dir() else ()
        )
        cached = self._dojo_cache.get(workspace_id)
        if cached and cached[0] == stamp:
            return cached[1]
        dojo = load_dojo(workspace_id, d, ws.demo)
        self._dojo_cache[workspace_id] = (stamp, dojo)
        return dojo

    def check_agent(self, dojo: Dojo, agent_id: str) -> None:
        agent = dojo.agents.get(agent_id)
        if agent is None or not agent.chat_selectable:
            raise ShellError(422, "invalid_agent", "That agent isn't in the roster.")

    # --- serialisation -------------------------------------------------
    def to_out(self, row) -> dict:
        state = row["state"]
        out = {
            "id": row["id"],
            "thread_id": row["thread_id"],
            "workspace_id": row["workspace_id"],
            "state": state,
            "selected_agent": row["selected_agent"],
            "assigned_agent": row["assigned_agent"],
            "addressee": row["addressee"],
            "incomplete": bool(row["incomplete"]),
            "transcript": row["transcript"],
            "transcript_revision": row["transcript_revision"],
            "confirmed_text": row["confirmed_text"],
            "summary": row["summary"],
            "details": row["details"],
            "data_gaps": json.loads(row["data_gaps"]) if row["data_gaps"] else [],
            "snapshot_date": row["snapshot_date"],
            "action_status": row["action_status"],
            "provider": row["provider"],
            "profile_revision": row["profile_revision"],
            "processing_started": bool(row["processing_started"]),
            "progress": row["progress"] if state == "working" else None,
            "error": None,
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }
        if row["error_code"]:
            out["error"] = {
                "code": row["error_code"],
                "message": job_error_message(row["error_code"]),
                "retryable": bool(row["retryable"]),
                "stage": row["error_stage"],
            }
        return out

    def _own(self, conn, device_id: str, job_id: str):
        row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
        # Another device's job looks exactly like a missing one.
        if row is None or row["device_id"] != device_id:
            raise ShellError(404, "not_found", "That request isn't on the Mac.")
        return row

    # --- upload --------------------------------------------------------
    def put_audio(
        self,
        device_id: str,
        job_id: str,
        content_type: str,
        body: bytes,
        agent: str,
        thread_id: str | None,
        workspace_id: str | None,
        incomplete: bool,
    ) -> tuple[dict, bool]:
        job_id = _uuid(job_id, "request")
        if thread_id:
            thread_id = _uuid(thread_id, "conversation")
        workspace_id = workspace_id or self.settings.default_workspace
        content_type = content_type.split(";")[0].strip().lower()
        if content_type not in ALLOWED_CONTENT_TYPES:
            raise ShellError(415, "unsupported_audio", "Send M4A (AAC) or WAV audio.")
        if len(body) > MAX_UPLOAD_BYTES:
            raise ShellError(
                413, "too_large", "That recording is over 8 MiB. Record a shorter one."
            )
        if not body:
            raise ShellError(400, "empty_audio", "No audio arrived. Retry the upload.")
        dojo = self.dojo(workspace_id)
        self.check_agent(dojo, agent)
        sha = hashlib.sha256(body).hexdigest()

        existing = self.db.one("SELECT * FROM jobs WHERE id = ?", (job_id,))
        if existing is not None:
            return self._replay_put(existing, device_id, sha), False

        t = now()
        path = self.settings.audio_dir / f"{job_id}.{ALLOWED_CONTENT_TYPES[content_type]}"
        tmp = path.with_suffix(".part")
        with open(tmp, "wb") as fh:
            fh.write(body)
            fh.flush()
            os.fsync(fh.fileno())
        try:
            with self.db.tx() as conn:
                again = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
                if again is not None:  # lost a race with a duplicate PUT
                    tmp.unlink(missing_ok=True)
                    return self._replay_put(again, device_id, sha), False
                if thread_id:
                    th = conn.execute("SELECT * FROM threads WHERE id = ?", (thread_id,)).fetchone()
                    if th is None or th["device_id"] != device_id:
                        raise ShellError(
                            404,
                            "thread_not_found",
                            "That conversation has ended. Start a new one.",
                        )
                    if th["workspace_id"] != workspace_id:
                        raise ShellError(
                            409,
                            "workspace_mismatch",
                            "That conversation belongs to another workspace.",
                        )
                    conn.execute(
                        "UPDATE threads SET updated_at = ? WHERE id = ?", (iso(t), thread_id)
                    )
                else:
                    thread_id = str(uuid.uuid4())
                    conn.execute(
                        "INSERT INTO threads(id, device_id, workspace_id, created_at, updated_at) "
                        "VALUES (?,?,?,?,?)",
                        (thread_id, device_id, workspace_id, iso(t), iso(t)),
                    )
                os.replace(tmp, path)
                conn.execute(
                    "INSERT INTO jobs(id, device_id, workspace_id, thread_id, selected_agent, state,"
                    " audio_path, audio_sha256, audio_bytes, content_type, incomplete, received_at,"
                    " created_at, updated_at) VALUES (?,?,?,?,?,'received',?,?,?,?,?,?,?,?)",
                    (
                        job_id,
                        device_id,
                        workspace_id,
                        thread_id,
                        agent,
                        str(path),
                        sha,
                        len(body),
                        content_type,
                        int(incomplete),
                        iso(t),
                        iso(t),
                        iso(t),
                    ),
                )
        except BaseException:
            tmp.unlink(missing_ok=True)
            path.unlink(missing_ok=True)
            raise
        log.info("job=%s event=received bytes=%d", job_id, len(body))
        self.wake.set()
        row = self.db.one("SELECT * FROM jobs WHERE id = ?", (job_id,))
        return self.to_out(row), True

    def _replay_put(self, row, device_id: str, sha: str) -> dict:
        if row["device_id"] != device_id:
            raise ShellError(409, "id_conflict", "That request ID is already in use.")
        if row["state"] == "cancelled":
            raise ShellError(409, "job_deleted", "That recording was discarded.")
        if row["audio_sha256"] != sha:
            raise ShellError(409, "id_conflict", "A different recording already used this ID.")
        return self.to_out(row)

    # --- reads ---------------------------------------------------------
    def get(self, device_id: str, job_id: str) -> dict:
        job_id = _uuid(job_id, "request")
        conn = self.db.connect()
        try:
            return self.to_out(self._own(conn, device_id, job_id))
        finally:
            conn.close()

    def list(self, device_id: str, cursor: str | None, limit: int) -> dict:
        limit = max(1, min(limit, 50))
        params: list = [device_id]
        where = "device_id = ? AND state != 'cancelled'"
        if cursor:
            try:
                created, cid = base64.urlsafe_b64decode(cursor.encode()).decode().split("|", 1)
            except Exception as exc:
                raise ShellError(400, "invalid_cursor", "Refresh the inbox.") from exc
            where += " AND (created_at < ? OR (created_at = ? AND id < ?))"
            params += [created, created, cid]
        rows = self.db.all(
            f"SELECT * FROM jobs WHERE {where} ORDER BY created_at DESC, id DESC LIMIT ?",
            (*params, limit + 1),
        )
        items = [self.to_out(r) for r in rows[:limit]]
        nxt = None
        if len(rows) > limit:
            last = rows[limit - 1]
            nxt = base64.urlsafe_b64encode(f"{last['created_at']}|{last['id']}".encode()).decode()
        return {"items": items, "next_cursor": nxt}

    # --- ask -----------------------------------------------------------
    def ask(
        self,
        device_id: str,
        job_id: str,
        idem_key: str | None,
        text: str,
        selected_agent: str,
        transcript_revision: int,
        addressee_confirmed: bool,
    ) -> dict:
        job_id = _uuid(job_id, "request")
        if not idem_key or len(idem_key) > 200:
            raise ShellError(400, "idempotency_key_required", "Retry from the watch.")
        text = unicodedata.normalize("NFC", text).strip()
        fingerprint = hashlib.sha256(
            json.dumps([text, selected_agent, transcript_revision]).encode()
        ).hexdigest()
        with self.db.tx() as conn:
            row = self._own(conn, device_id, job_id)
            if row["ask_key"] is not None:
                if row["ask_key"] == idem_key and row["ask_fingerprint"] == fingerprint:
                    return self.to_out(row)  # duplicate Ask: same answer, no new work
                if row["ask_key"] == idem_key:
                    raise ShellError(
                        409, "idempotency_conflict", "That request changed. Ask again."
                    )
                raise ShellError(409, "already_asked", "This was already sent.")
            if row["state"] != "review":
                raise ShellError(409, "invalid_state", "This can't be sent from its current state.")
            if row["transcript_revision"] != transcript_revision:
                raise ShellError(409, "stale_revision", "The transcript changed. Review it again.")
            if not text:
                raise ShellError(422, "empty_text", "There's nothing to ask. Record again.")
            if len(text) > MAX_TEXT_CHARS:
                raise ShellError(
                    422, "text_too_long", "That's too long for one question. Shorten it."
                )
            dojo = self.dojo(row["workspace_id"])
            self.check_agent(dojo, selected_agent)
            addressee = row["addressee"]
            if (
                addressee
                and selected_agent != "splinter"
                and addressee != selected_agent
                and not addressee_confirmed
            ):
                raise ShellError(
                    409,
                    "addressee_conflict",
                    "You named a different agent. Choose who should answer.",
                    addressee=addressee,
                )
            t = now()
            conn.execute(
                "UPDATE jobs SET state='queued', confirmed_text=?, selected_agent=?, ask_key=?,"
                " ask_fingerprint=?, asked_at=?, updated_at=? WHERE id=?",
                (text, selected_agent, idem_key, fingerprint, iso(t), iso(t), job_id),
            )
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
        log.info("job=%s event=queued", job_id)
        self.wake.set()
        return self.to_out(row)

    def retry(self, device_id: str, job_id: str, idem_key: str | None) -> dict:
        job_id = _uuid(job_id, "request")
        if not idem_key:
            raise ShellError(400, "idempotency_key_required", "Retry from the watch.")
        with self.db.tx() as conn:
            row = self._own(conn, device_id, job_id)
            if row["retry_key"] == idem_key:
                return self.to_out(row)
            if row["state"] != "failed" or not row["retryable"]:
                raise ShellError(409, "invalid_state", "This can't be retried. Record again.")
            stage = row["error_stage"]
            if stage == "transcribe" and not (
                row["audio_path"] and Path(row["audio_path"]).exists()
            ):
                raise ShellError(409, "audio_gone", "The recording is gone. Record again.")
            target = "received" if stage == "transcribe" else "queued"
            conn.execute(
                "UPDATE jobs SET state=?, error_code=NULL, error_stage=NULL, retryable=0,"
                " retry_key=?, updated_at=? WHERE id=?",
                (target, idem_key, iso(now()), job_id),
            )
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
        self.wake.set()
        return self.to_out(row)

    # --- delete --------------------------------------------------------
    def _purge(self, conn, row) -> None:
        if row["audio_path"]:
            Path(row["audio_path"]).unlink(missing_ok=True)
        conn.execute(
            "UPDATE jobs SET state='cancelled', audio_path=NULL, transcript=NULL, confirmed_text=NULL,"
            " summary=NULL, details=NULL, data_gaps=NULL, updated_at=? WHERE id=?",
            (iso(now()), row["id"]),
        )
        conn.execute("DELETE FROM exchanges WHERE job_id = ?", (row["id"],))

    def delete(self, device_id: str, job_id: str) -> dict:
        job_id = _uuid(job_id, "request")
        with self.db.tx() as conn:
            row = self._own(conn, device_id, job_id)
            started = row["state"] == "working" or bool(row["processing_started"])
            self._purge(conn, row)
        log.info("job=%s event=deleted started=%d", job_id, int(started))
        return {"id": job_id, "state": "cancelled", "processing_started": started}

    def clear_history(self, device_id: str) -> int:
        with self.db.tx() as conn:
            rows = conn.execute(
                "SELECT * FROM jobs WHERE device_id = ? AND state != 'cancelled'", (device_id,)
            ).fetchall()
            for row in rows:
                self._purge(conn, row)
            threads = [
                r["id"]
                for r in conn.execute("SELECT id FROM threads WHERE device_id = ?", (device_id,))
            ]
            for tid in threads:
                conn.execute("DELETE FROM exchanges WHERE thread_id = ?", (tid,))
            conn.execute("DELETE FROM threads WHERE device_id = ?", (device_id,))
        return len(rows)

    # --- worker side ---------------------------------------------------
    def _claim(self, from_state: str, to_state: str) -> str | None:
        with self.db.tx() as conn:
            row = conn.execute(
                "SELECT id FROM jobs WHERE state = ? ORDER BY updated_at, id LIMIT 1", (from_state,)
            ).fetchone()
            if row is None:
                return None
            extra = ", processing_started=1" if to_state == "working" else ""
            conn.execute(
                f"UPDATE jobs SET state=?, updated_at=?{extra} WHERE id=? AND state=?",
                (to_state, iso(now()), row["id"], from_state),
            )
            return row["id"]

    def _progress(self, job_id: str, text: str) -> None:
        """What the agent is doing right now, shown while the answer is on its way."""
        with self.db.tx() as conn:
            conn.execute(
                "UPDATE jobs SET progress=?, updated_at=? WHERE id=? AND state='working'",
                (text[:80], iso(now()), job_id),
            )

    def _fail(self, job_id: str, expect: str, code: str, stage: str) -> None:
        retryable = JOB_ERROR_TEXT.get(code, ("", False))[1]
        with self.db.tx() as conn:
            conn.execute(
                "UPDATE jobs SET state='failed', error_code=?, error_stage=?, retryable=?,"
                " updated_at=? WHERE id=? AND state=?",
                (code, stage, int(retryable), iso(now()), job_id, expect),
            )
        log.info("job=%s event=failed stage=%s code=%s", job_id, stage, code)

    def process_next(self) -> bool:
        """Run one unit of work. Transcription first: it is local and fast."""
        job_id = self._claim("received", "transcribing")
        if job_id:
            self.transcribe(job_id)
            return True
        job_id = self._claim("queued", "working")
        if job_id:
            self.answer(job_id)
            return True
        return False

    def transcribe(self, job_id: str) -> None:
        row = self.db.one("SELECT * FROM jobs WHERE id = ?", (job_id,))
        if row is None or row["state"] != "transcribing":
            return
        started = time.monotonic()
        try:
            path = Path(row["audio_path"] or "")
            if not path.exists():
                raise AudioRejected("damaged_audio")
            data = path.read_bytes()
            if hashlib.sha256(data).hexdigest() != row["audio_sha256"]:
                raise AudioRejected("damaged_audio")
            check_container(row["content_type"], data)
            audio = decode(
                data,
                row["audio_sha256"],
                ffmpeg=self.settings.ffmpeg,
                silence_rms_threshold=self.settings.silence_rms_threshold,
            )
            dojo = self.dojo(row["workspace_id"])
            ws = self.settings.workspaces[row["workspace_id"]]
            hints = (
                build_hints(dojo, ws.vocabulary_file, row["selected_agent"])
                if self.settings.transcriber.use_hints
                else None
            )
            text = self.transcriber.transcribe(audio, hints)
            if not text:
                raise TranscriptionFailed("empty_transcript")
        except (AudioRejected, TranscriptionFailed) as exc:
            if exc.code not in {"transcriber_unavailable", "transcriber_failed"}:
                Path(row["audio_path"] or "").unlink(missing_ok=True)
            self._fail(job_id, "transcribing", exc.code, "transcribe")
            return
        addressee = dojo.find_addressee(text)
        t = now()
        with self.db.tx() as conn:
            cur = conn.execute(
                "UPDATE jobs SET state='review', transcript=?, transcript_revision=transcript_revision+1,"
                " addressee=?, duration_seconds=?, transcribed_at=?, audio_path=NULL, updated_at=?"
                " WHERE id=? AND state='transcribing'",
                (text, addressee, audio.duration_seconds, iso(t), iso(t), job_id),
            )
            if cur.rowcount == 1:
                # Server audio goes as soon as a transcript is safely stored.
                Path(row["audio_path"]).unlink(missing_ok=True)
        log.info(
            "job=%s event=transcribed ms=%d audio_s=%.1f",
            job_id,
            (time.monotonic() - started) * 1000,
            audio.duration_seconds,
        )

    def _calls_last_day(self) -> int:
        since = iso(now() - timedelta(hours=24))
        row = self.db.one(
            "SELECT COUNT(*) AS n FROM call_manifest WHERE provider = ? AND started_at >= ?",
            (self.llm.name, since),
        )
        return int(row["n"]) if row else 0

    def answer(self, job_id: str) -> None:
        row = self.db.one("SELECT * FROM jobs WHERE id = ?", (job_id,))
        if row is None or row["state"] != "working":
            return
        started = time.monotonic()
        dojo = self.dojo(row["workspace_id"])
        text = row["confirmed_text"]
        route = dojo.route(row["selected_agent"], text)
        agent = dojo.agents.get(route.assigned)
        if agent is None or not agent.available:
            self._fail(job_id, "working", "agent_unavailable", "ask")
            return
        limit = self.settings.llm.daily_call_limit
        if limit and self._calls_last_day() >= limit:
            self._fail(job_id, "working", "daily_limit", "ask")
            return
        files = dojo.files_for(agent.id, text)
        tools = bool(getattr(self.llm, "has_tools", False))
        system = build_system(
            [(f, dojo.read(f)) for f in files], agent.display_name, dojo.demo, tools=tools
        )
        history_rows = self.db.all(
            "SELECT user_text, assistant_text FROM exchanges WHERE thread_id = ?"
            " ORDER BY id DESC LIMIT ?",
            (row["thread_id"], self.settings.history_exchanges),
        )
        history = [Exchange(r["user_text"], r["assistant_text"]) for r in reversed(history_rows)]
        with self.db.tx() as conn:
            conn.execute("UPDATE jobs SET assigned_agent=? WHERE id=?", (agent.id, job_id))
            manifest_id = conn.execute(
                "INSERT INTO call_manifest(job_id, agent_id, provider, model, files, profile_revision,"
                " history_exchanges, tools_enabled, started_at) VALUES (?,?,?,?,?,?,?,?,?)",
                (
                    job_id,
                    agent.id,
                    self.llm.name,
                    self.llm.model,
                    json.dumps(files),
                    dojo.revision,
                    len(history),
                    1 if tools else 0,
                    iso(now()),
                ),
            ).lastrowid
        req = LLMRequest(
            job_id=job_id,
            agent_id=agent.id,
            agent_name=agent.display_name,
            system=system,
            history=history,
            user_text=text,
            files=files,
            cwd=dojo.directory,
            on_progress=lambda text: self._progress(job_id, text),
        )
        self._progress(job_id, f"{agent.display_name} is thinking")
        try:
            raw = self.llm.complete(req)
            answer = parse_answer(raw)
        except ProviderError as exc:
            self._finish_manifest(manifest_id, exc.code)
            self._fail(job_id, "working", exc.code, "ask")
            return
        except Exception:
            log.exception("job=%s event=provider_crash", job_id)
            self._finish_manifest(manifest_id, "unconfirmed")
            self._fail(job_id, "working", "unconfirmed", "ask")
            return
        self._finish_manifest(manifest_id, "ok")
        t = now()
        assistant_text = answer.summary + ("\n\n" + answer.details if answer.details else "")
        with self.db.tx() as conn:
            cur = conn.execute(
                "UPDATE jobs SET state='ready', summary=?, details=?, data_gaps=?, snapshot_date=?,"
                " action_status=?, provider=?, profile_revision=?, answered_at=?, updated_at=?"
                " WHERE id=? AND state='working'",
                (
                    answer.summary,
                    answer.details,
                    json.dumps(answer.data_gaps, ensure_ascii=False),
                    answer.snapshot_date,
                    answer.action_status,
                    self.llm.name,
                    dojo.revision,
                    iso(t),
                    iso(t),
                    job_id,
                ),
            )
            if cur.rowcount == 1:
                conn.execute(
                    "INSERT INTO exchanges(thread_id, job_id, agent_id, user_text, assistant_text,"
                    " created_at) VALUES (?,?,?,?,?,?)",
                    (row["thread_id"], job_id, agent.id, text, assistant_text, iso(t)),
                )
            # rowcount 0: deleted while working. The late result is dropped.
        log.info(
            "job=%s event=answered agent=%s ms=%d dropped=%d",
            job_id,
            agent.id,
            (time.monotonic() - started) * 1000,
            int(cur.rowcount == 0),
        )

    def _finish_manifest(self, manifest_id: int | None, outcome: str) -> None:
        with self.db.tx() as conn:
            conn.execute(
                "UPDATE call_manifest SET finished_at=?, outcome=? WHERE id=?",
                (iso(now()), outcome, manifest_id),
            )

    def recover(self) -> None:
        """After a restart: redo local transcription, never replay a paid call."""
        t = iso(now())
        with self.db.tx() as conn:
            conn.execute(
                "UPDATE jobs SET state='received', updated_at=? WHERE state='transcribing'", (t,)
            )
            conn.execute(
                "UPDATE jobs SET state='failed', error_code='unconfirmed', error_stage='ask',"
                " retryable=1, updated_at=? WHERE state='working'",
                (t,),
            )
            conn.execute(
                "UPDATE call_manifest SET outcome='interrupted', finished_at=? WHERE finished_at IS NULL",
                (t,),
            )

    def cleanup(self) -> dict:
        """Retention: 24 h for unsent audio and for conversations, then removal."""
        t = now()
        retention = timedelta(hours=self.settings.retention_hours)
        unsent = timedelta(hours=self.settings.unsubmitted_audio_hours)
        counts = {"expired": 0, "removed": 0, "orphans": 0}
        with self.db.tx() as conn:
            rows = conn.execute(
                "SELECT * FROM jobs WHERE state NOT IN ('cancelled','expired')"
            ).fetchall()
            for r in rows:
                age = t - parse_iso(r["created_at"])
                pre_ask = r["state"] in {"received", "review"} or (
                    r["state"] == "failed" and r["error_stage"] == "transcribe"
                )
                if (pre_ask and age > unsent) or age > retention:
                    if r["state"] in {"transcribing", "working"}:
                        continue  # let the worker finish; next sweep catches it
                    if r["audio_path"]:
                        Path(r["audio_path"]).unlink(missing_ok=True)
                    conn.execute(
                        "UPDATE jobs SET state='expired', audio_path=NULL, transcript=NULL,"
                        " confirmed_text=NULL, summary=NULL, details=NULL, data_gaps=NULL,"
                        " error_code='expired', error_stage=NULL, retryable=0, updated_at=?"
                        " WHERE id=?",
                        (iso(t), r["id"]),
                    )
                    counts["expired"] += 1
            # Expired and cancelled rows stay one more day as dedupe records.
            cur = conn.execute(
                "DELETE FROM jobs WHERE state IN ('cancelled','expired') AND updated_at < ?",
                (iso(t - retention),),
            )
            counts["removed"] = cur.rowcount
            conn.execute("DELETE FROM exchanges WHERE created_at < ?", (iso(t - retention),))
            conn.execute(
                "DELETE FROM threads WHERE updated_at < ? AND id NOT IN (SELECT thread_id FROM jobs)",
                (iso(t - retention),),
            )
            conn.execute(
                "DELETE FROM call_manifest WHERE started_at < ?", (iso(t - retention * 7),)
            )
            live = {
                r["audio_path"]
                for r in conn.execute("SELECT audio_path FROM jobs WHERE audio_path IS NOT NULL")
            }
        for p in self.settings.audio_dir.iterdir():
            if str(p) not in live and (t.timestamp() - p.stat().st_mtime) > 300:
                p.unlink(missing_ok=True)
                counts["orphans"] += 1
        return counts


class Worker(threading.Thread):
    """The single durable worker for this service instance."""

    def __init__(self, jobs: JobService, cleanup_interval: float):
        super().__init__(name="shell-worker", daemon=True)
        self.jobs = jobs
        self.cleanup_interval = cleanup_interval
        self.stopping = threading.Event()

    def run(self) -> None:
        self.jobs.recover()
        self.jobs.cleanup()
        last_cleanup = time.monotonic()
        while not self.stopping.is_set():
            try:
                busy = self.jobs.process_next()
            except Exception:
                log.exception("event=worker_error")
                busy = False
            if time.monotonic() - last_cleanup > self.cleanup_interval:
                self.jobs.cleanup()
                last_cleanup = time.monotonic()
            if not busy:
                self.jobs.wake.wait(timeout=2.0)
                self.jobs.wake.clear()

    def stop(self) -> None:
        self.stopping.set()
        self.jobs.wake.set()
