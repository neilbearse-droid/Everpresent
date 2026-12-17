"""Neutral error codes with human recovery text. The watch shows `message`
as-is, so every message says what happened and what to do next."""

from __future__ import annotations


class ShellError(Exception):
    def __init__(self, status: int, code: str, message: str, retryable: bool = False, **extra):
        super().__init__(code)
        self.status = status
        self.code = code
        self.message = message
        self.retryable = retryable
        self.extra = extra

    def body(self) -> dict:
        err = {"code": self.code, "message": self.message, "retryable": self.retryable}
        err.update(self.extra)
        return {"error": err}


# Recovery text for job-level failures, keyed by error code.
JOB_ERROR_TEXT: dict[str, tuple[str, bool]] = {
    "silence": ("Couldn't hear anything. Record again closer to the watch.", False),
    "unsupported_audio": ("That recording format isn't supported. Record again.", False),
    "damaged_audio": ("The recording was damaged in transfer. Record again.", False),
    "too_long": ("That clip is over 90 seconds. Record a shorter one.", False),
    "transcriber_unavailable": ("Transcription isn't available on the Mac. Retry shortly.", True),
    "transcriber_failed": ("Transcription failed on the Mac. Retry, or record again.", True),
    "empty_transcript": ("No words came through. Record again.", False),
    "unconfirmed": ("Couldn't confirm completion. Retry to send it again.", True),
    "provider_unavailable": ("Claude isn't reachable right now. Retry shortly.", True),
    "provider_rejected": ("Claude couldn't take that request. Edit it, then ask again.", False),
    "agent_app_missing": ("Claude Code isn't installed on the Mac, or Shell can't find it.", False),
    "agent_too_long": ("That needed too many lookups. Ask something narrower.", False),
    "provider_auth": (
        "The Mac's Claude sign-in didn't work. Run setup-claude.sh, or for Claude Code run claude and /login.",
        False,
    ),
    "provider_billing": (
        "Claude needs billing attention on the Console. Check it, then retry.",
        False,
    ),
    "provider_refused": ("Claude declined that request. Rephrase it and ask again.", False),
    "provider_malformed": ("The reply came back unreadable. Retry to ask again.", True),
    "daily_limit": (
        "The Mac's daily Claude limit is reached. Retry later, or raise it in the config.",
        True,
    ),
    "agent_unavailable": ("That agent's profile isn't available on the Mac.", False),
    "expired": ("This expired after 24 hours.", False),
}


def job_error_message(code: str | None) -> str | None:
    if code is None:
        return None
    return JOB_ERROR_TEXT.get(code, ("Something went wrong. Retry or record again.", True))[0]
