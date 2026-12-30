"""The app's own INFO lines reach a handler (the feedback.* events the IaaC plays and Loki read)."""

from __future__ import annotations

import io
import logging

from app.main import configure_logging


def test_app_info_lines_are_emitted() -> None:
    configure_logging()
    configure_logging()  # idempotent: one handler, one line
    ours = [h for h in logging.getLogger("app").handlers if getattr(h, "_quickr_app", False)]
    assert len(ours) == 1
    handler = ours[0]
    assert isinstance(handler, logging.StreamHandler)
    stream = io.StringIO()
    old = handler.setStream(stream)
    try:
        logging.getLogger("app.services.feedback").info("%s", "feedback.webhook_ping event_id=e1")
    finally:
        if old is not None:
            handler.setStream(old)
    assert stream.getvalue() == "INFO:     app.services.feedback feedback.webhook_ping event_id=e1\n"
