"""Dev-only: seed TestFlight feedback into a local database through the real ingest and the fake
App Store Connect (``fake_asc.py``), for looking at the PWA and iOS screens. Never touches Apple.

    QUICKR_DATABASE_URL=postgresql+asyncpg://quickr:quickr@localhost:5433/<db> \\
        uv run python -m tests.seed_feedback

Adds five items: a screenshot whose second image is unavailable, a crash with its log, one
triaged by hand (a note and an issue link, as a person would set them in the app), one without a
comment, and a crash without a build. Running it again changes nothing (ingest dedupes by
``asc_id``, and the triage is only applied to newly stored rows).
"""

from __future__ import annotations

import asyncio
import struct
import zlib
from collections.abc import Sequence
from uuid import UUID

from app.db import get_engine, get_sessionmaker
from app.schemas.feedback import FeedbackUpdate
from app.services.feedback.queries import update_feedback
from app.services.feedback.sources.testflight.ingest import ingest
from tests.fake_asc import CDN, HTML, FakeAsc, submission

RGB = tuple[int, int, int]


def screen_png(accent: RGB, rows: int, width: int = 402, height: int = 874) -> bytes:
    """A phone-sized PNG that reads as an app screen: a coloured bar, then ``rows`` cards."""
    paper: RGB = (246, 244, 239)
    card: RGB = (255, 255, 255)
    line: RGB = (222, 218, 210)

    def row(spans: Sequence[tuple[int, int, RGB]]) -> bytes:
        px = bytearray(bytes(paper) * width)
        for x0, x1, colour in spans:
            px[x0 * 3 : x1 * 3] = bytes(colour) * (x1 - x0)
        return b"\x00" + bytes(px)

    lines: list[bytes] = []
    for y in range(height):
        if y < 120:
            lines.append(row([(0, width, accent)]))
            continue
        top = y - 140
        i, off = divmod(top, 110)
        if top >= 0 and i < rows and off < 92:
            spans: list[tuple[int, int, RGB]] = [(16, width - 16, line if off in (0, 91) else card)]
            if 24 <= off < 36:
                spans.append((32, 32 + 140 + 30 * (i % 3), accent))
            if 52 <= off < 62:
                spans.append((32, width - 90, line))
            lines.append(row(spans))
        else:
            lines.append(row([]))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(b"".join(lines), 6))
        + chunk(b"IEND", b"")
    )


async def seed() -> list[UUID]:
    fake = FakeAsc.create()
    client = fake.client()
    db = get_sessionmaker()
    ids: list[UUID] = []
    triage: list[tuple[UUID, FeedbackUpdate]] = []

    async def add(
        kind: str, asc_id: str, created: str, *, update: FeedbackUpdate | None = None, **kw: object
    ) -> None:
        fake.add(submission(kind, asc_id, created, **kw))  # type: ignore[arg-type]
        outcome = await ingest(db, client, kind, asc_id, source="reconcile")  # type: ignore[arg-type]
        assert outcome.feedback_id is not None, outcome
        ids.append(outcome.feedback_id)
        if update is not None and outcome.result == "stored":
            triage.append((outcome.feedback_id, update))

    try:
        a, b = f"{CDN}/eimg/dev-1/0.png", f"{CDN}/eimg/dev-1/1.png"
        fake.images[a] = screen_png((44, 96, 214), 5)
        fake.images[b] = HTML
        await add(
            "screenshot",
            "DEV-SHOT-1",
            "2026-12-03T08:41:00Z",
            comment="The lap timer skips a lap when I lock the phone\n\nHappened twice on the morning run.",
            images=[a, b],
        )
        fake.crash_logs["DEV-CRASH-1"] = "\n".join(
            [
                "Incident Identifier: 0B9E0000-0000-4000-8000-0000000000AA",
                "Hardware Model:      iPhone17,1",
                "Process:             trackR [812]",
                "Exception Type:  EXC_BREAKPOINT (SIGTRAP)",
                "Triggered by Thread:  0",
                "",
                "Thread 0 Crashed:",
                *[
                    f"{i:<3} trackR  0x1{i:04x}a8c0 RunStore.fold(_:) (RunStore.swift:{214 + i})"
                    for i in range(14)
                ],
            ]
        )
        await add("crash", "DEV-CRASH-1", "2026-12-02T19:05:00Z", comment="Crashed after stopping a run")
        c = f"{CDN}/eimg/dev-3/0.png"
        fake.images[c] = screen_png((22, 150, 110), 3)
        await add(
            "screenshot",
            "DEV-SHOT-3",
            "2026-12-01T12:30:00Z",
            comment="Theme picker clips on iPhone SE",
            images=[c],
            update=FeedbackUpdate(
                status="triaged",
                note="Repro on the SE simulator.",
                issue_url="https://github.com/Richard-Lynch/quickr/issues/1",
            ),
        )
        d = f"{CDN}/eimg/dev-4/0.png"
        fake.images[d] = screen_png((190, 80, 40), 4)
        done = FeedbackUpdate(status="done")
        await add("screenshot", "DEV-SHOT-4", "2026-11-28T09:15:00Z", comment=None, images=[d], update=done)
        await add(
            "crash", "DEV-CRASH-2", "2026-11-20T07:00:00Z", comment="Closed it from the widget", build=False
        )

        async with db() as session:
            for feedback_id, body in triage:
                await update_feedback(session, feedback_id, body)
            await session.commit()
    finally:
        await client.aclose()
        await get_engine().dispose()
    return ids


if __name__ == "__main__":
    for feedback_id in asyncio.run(seed()):
        print(feedback_id)
