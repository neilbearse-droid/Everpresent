"""One charm, one job at a time: record, review, ask, read.

The charm sends what the person did (REC, STOP, ASK, ...). The bridge turns
that into service calls and tells the charm what to show (PHASE ...). Nothing
here touches the serial port, so tests drive it directly.

Messages, charm to Mac:
  HELLO <fw> <board>      on boot, and when the link comes back
  PING                    every 2 s; answered with LINK
  REC <agent>             start of a recording; audio frames follow
  STOP <0|1>              end of the recording; 1 = cut short (incomplete)
  CANCEL                  drop the recording
  ASK <agent> <0|1>       send the transcript; 1 = the agent choice is confirmed
  RETRY                   try the failed step again
  DISCARD                 delete the job on the Mac
  DONE                    leave the answer screen

Messages, Mac to charm:
  ROSTER <demo> (<id> <name> <accent>)...
  LINK <ok|down> <text>
  PHASE sending|transcribing|working [<agent name> [<progress note>]]
  PHASE review <transcript>
  PHASE conflict <addressee id> <addressee name> <selected name>
  PHASE ready <agent name> <summary> <details> <data gaps> <provider>
  PHASE failed <message> <0|1 retryable>
  PHASE idle

Logs hold job IDs, step names and timings only, never words.
"""

from __future__ import annotations

import logging
import time
import uuid
from collections.abc import Callable

from . import protocol
from .art import Portraits
from .audio import pick_channel, wav
from .client import ApiError, ServiceClient, ServiceDown

log = logging.getLogger("shell.charm")

MAX_STEREO_BYTES = 90 * 16_000 * 4 + 64_000  # 90 s, with a little slack
ART_TIMEOUT = 3.0  # no ARTNEXT this long: older firmware, or unplugged. Stop sending art.
POLL_SECONDS = 0.25  # the service is on this Mac: checking often is cheap
WAIT_BUDGET = 300.0  # Claude Code with lookups can take a few minutes
UNREACHABLE = "Can't reach the Shell service on the Mac. Retry when it's running."


class Session:
    def __init__(
        self,
        client: ServiceClient,
        send: Callable[[bytes], None],
        clock: Callable[[], float] = time.monotonic,
        portraits: Portraits | None = None,
    ):
        self.client = client
        self.portraits = portraits or Portraits()
        self.send = send
        self.clock = clock
        self.agents: dict[str, str] = {}
        self.recording = False
        self.audio = bytearray()
        self.agent = "splinter"
        self.job_id: str | None = None
        self.last_note = ""
        self.job: dict | None = None
        self.waiting_for: set[str] = set()  # job states that end the current wait
        self.next_poll = 0.0
        self.wait_until = 0.0
        self.step: str | None = None  # the step to repeat on RETRY after a network failure
        self.ask_key: str | None = None
        self.ask_args: tuple[str, bool] | None = None
        self.started = 0.0
        self.thread: str | None = None  # thread this recording continues, if any
        self.last_thread: str | None = None  # thread of the answer on screen
        self.art_queue: list[bytes] = []  # portrait frames not yet sent
        self.art_deadline = 0.0

    # --- output ----------------------------------------------------------
    def tell(self, *fields: str) -> None:
        self.send(protocol.message(*fields))

    def fail(self, message: str, retryable: bool) -> None:
        self.waiting_for = set()
        self.tell("PHASE", "failed", message, "1" if retryable else "0")

    # --- input -----------------------------------------------------------
    def handle(self, frame: protocol.Frame) -> None:
        if frame.kind == protocol.AUDIO:
            if self.recording and len(self.audio) + len(frame.payload) <= MAX_STEREO_BYTES:
                self.audio += frame.payload
            return
        fields = frame.fields
        cmd, args = fields[0], fields[1:]
        handler = getattr(self, "on_" + cmd.lower(), None)
        if handler is None:
            log.info("event=unknown_message")
            return
        handler(*args)

    def on_hello(self, *args: str) -> None:
        log.info("event=charm_hello fw=%s board=%s", *(list(args) + ["?", "?"])[:2])
        self.send_roster()

    def on_ping(self, *args: str) -> None:
        try:
            self.client.health()
            self.tell("LINK", "ok", "")
        except (ServiceDown, ApiError):
            self.tell("LINK", "down", "Shell service not running")

    def send_roster(self) -> None:
        try:
            data = self.client.agents()
        except ServiceDown:
            self.tell("LINK", "down", "Shell service not running")
            return
        except ApiError as e:
            msg = "Pair the charm again" if e.status == 401 else e.message
            self.tell("LINK", "down", msg)
            return
        agents = [a for a in data.get("agents", []) if a.get("available")]
        agents.sort(key=lambda a: (a["id"] != "splinter", not a.get("favourite"), 0))
        self.agents = {a["id"]: a["display_name"] for a in agents}
        demo = any(a.get("demo") for a in agents)
        fields = ["ROSTER", "1" if demo else "0"]
        for a in agents:
            fields += [a["id"], a["display_name"], a.get("accent") or "#8FB339"]
        self.tell(*fields)
        self.tell("LINK", "ok", "")
        # Portraits go one frame at a time: the charm asks for the next with
        # ARTNEXT once it has handled the last. Sent all at once (~50 KB each),
        # they overran its USB buffer and the garbled tail swallowed the roster.
        self.art_queue = list(self.portraits.frames_for([a["id"] for a in agents]))
        self.send_next_art()

    def send_next_art(self) -> None:
        if not self.art_queue:
            self.art_deadline = 0.0
            return
        self.send(self.art_queue.pop(0))
        self.art_deadline = self.clock() + ART_TIMEOUT

    def on_artnext(self, *args: str) -> None:
        self.send_next_art()

    def on_rec(self, agent: str = "splinter", follow: str = "0", *rest: str) -> None:
        thread = self.last_thread if follow == "1" else None
        self.reset()
        self.thread = thread
        self.agent = agent
        self.recording = True
        self.started = self.clock()

    def on_cancel(self, *args: str) -> None:
        self.reset()
        self.tell("PHASE", "idle")

    def on_stop(self, incomplete: str = "0", *rest: str) -> None:
        if not self.recording:
            return
        self.recording = False
        self.job_id = str(uuid.uuid4())
        self.incomplete = incomplete == "1"
        self.wav = wav(pick_channel(bytes(self.audio)))
        self.audio = bytearray()
        log.info("job=%s event=recorded seconds=%.1f", self.job_id, (len(self.wav) - 44) / 32000)
        self.upload()

    def upload(self) -> None:
        self.step = "upload"
        self.tell("PHASE", "sending")
        t = self.clock()
        try:
            self.job = self.client.put_audio(
                self.job_id, self.wav, self.agent, self.incomplete, self.thread
            )
        except ServiceDown:
            self.fail(UNREACHABLE, True)
            return
        except ApiError as e:
            self.fail(e.message, False)
            return
        log.info("job=%s event=uploaded ms=%d", self.job_id, (self.clock() - t) * 1000)
        self.tell("PHASE", "transcribing")
        self.wait({"review", "failed", "cancelled", "expired"})

    def on_ask(self, agent: str = "", confirmed: str = "0", *rest: str) -> None:
        if not self.job or self.job.get("state") != "review":
            return
        agent = agent or self.agent
        args = (agent, confirmed == "1")
        if self.ask_args != args or self.ask_key is None:
            self.ask_key = str(uuid.uuid4())  # a new decision; a resend keeps its key
            self.ask_args = args
        self.agent = agent
        self.send_ask()

    def send_ask(self) -> None:
        self.step = "ask"
        agent, confirmed = self.ask_args  # type: ignore[misc]
        job = self.job or {}
        try:
            self.job = self.client.ask(
                self.job_id,
                job.get("transcript") or "",
                agent,
                job.get("transcript_revision", 0),
                confirmed,
                self.ask_key,
            )
        except ServiceDown:
            self.fail(UNREACHABLE, True)
            return
        except ApiError as e:
            if e.code == "addressee_conflict":
                named = e.extra.get("addressee", "")
                self.tell(
                    "PHASE",
                    "conflict",
                    named,
                    self.agents.get(named, named.title()),
                    self.agents.get(agent, agent.title()),
                )
                return
            self.fail(e.message, False)
            return
        log.info("job=%s event=asked", self.job_id)
        self.last_note = ""
        self.tell("PHASE", "working", self.agents.get(agent, agent.title()))
        self.wait({"ready", "failed", "cancelled", "expired"})

    def on_retry(self, *args: str) -> None:
        if self.step == "upload" and self.job_id and getattr(self, "wav", None):
            self.upload()
            return
        if self.step == "ask" and self.ask_args:
            self.send_ask()
            return
        if self.job_id and self.job and self.job.get("state") == "failed":
            self.step = "retry"
            try:
                self.job = self.client.retry(self.job_id, str(uuid.uuid4()))
            except ServiceDown:
                self.fail(UNREACHABLE, True)
                return
            except ApiError as e:
                self.fail(e.message, False)
                return
            if self.job.get("state") == "received":
                self.tell("PHASE", "transcribing")
                self.wait({"review", "failed", "cancelled", "expired"})
            else:
                self.tell("PHASE", "working", self.agents.get(self.agent, self.agent.title()))
                self.wait({"ready", "failed", "cancelled", "expired"})

    def on_discard(self, *args: str) -> None:
        if self.job_id:
            try:
                self.client.delete(self.job_id)
            except (ServiceDown, ApiError):
                pass  # it expires on its own within 24 hours
        self.reset()
        self.tell("PHASE", "idle")

    def on_done(self, *args: str) -> None:
        self.last_thread = None  # Done ends the conversation
        self.reset()
        self.tell("PHASE", "idle")

    # --- waiting ---------------------------------------------------------
    def wait(self, until: set[str]) -> None:
        self.waiting_for = until
        now = self.clock()
        self.next_poll = now + POLL_SECONDS
        self.wait_until = now + WAIT_BUDGET
        self.started = now

    def tick(self) -> None:
        """Call often. Polls the current job while something is pending."""
        if self.art_queue and self.clock() > self.art_deadline:
            log.info("event=art_stopped left=%d", len(self.art_queue))
            self.art_queue = []
        if not self.waiting_for or self.clock() < self.next_poll:
            return
        self.next_poll = self.clock() + POLL_SECONDS
        try:
            self.job = self.client.job(self.job_id)  # type: ignore[arg-type]
        except ServiceDown:
            self.fail(UNREACHABLE, True)
            return
        except ApiError as e:
            self.fail(e.message, False)
            return
        state = self.job.get("state")
        note = self.job.get("progress") or ""
        if state == "working" and note and note != self.last_note:
            self.last_note = note
            agent = self.job.get("assigned_agent") or self.agent or ""
            self.tell("PHASE", "working", self.agents.get(agent, agent.title()), note)
        if state in self.waiting_for:
            self.waiting_for = set()
            self.step = None
            self.show(self.job)
        elif self.clock() > self.wait_until:
            self.fail("Still working on the Mac. Check again in a minute.", True)

    def show(self, job: dict) -> None:
        state = job.get("state")
        ms = (self.clock() - self.started) * 1000
        log.info("job=%s event=%s ms=%d", self.job_id, state, ms)
        if state == "review":
            self.ask_key = None
            self.ask_args = None
            self.tell("PHASE", "review", job.get("transcript") or "")
        elif state == "ready":
            agent = job.get("assigned_agent") or self.agent
            self.last_thread = job.get("thread_id") or None
            gaps = "; ".join(job.get("data_gaps") or [])
            self.tell(
                "PHASE",
                "ready",
                self.agents.get(agent, agent.title()),
                job.get("summary") or "",
                job.get("details") or "",
                gaps,
                job.get("provider") or "",
            )
        elif state == "failed":
            err = job.get("error") or {}
            self.tell(
                "PHASE",
                "failed",
                err.get("message", "That didn't work. Record again."),
                "1" if err.get("retryable") else "0",
            )
        else:
            self.reset()
            self.tell("PHASE", "idle")

    def reset(self) -> None:
        self.last_note = ""
        self.recording = False
        self.audio = bytearray()
        self.job_id = None
        self.job = None
        self.waiting_for = set()
        self.step = None
        self.ask_key = None
        self.ask_args = None
        self.thread = None
