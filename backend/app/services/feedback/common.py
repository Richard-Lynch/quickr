"""What every feedback source shares when it stores an item (docs/specs/feedback.md, "Adding a
source"): the image signature check and the ``source_data`` size cap."""

from __future__ import annotations

import json
import logging
from typing import Any

log = logging.getLogger("app.services.feedback")

MAX_SOURCE_DATA_BYTES = 64 * 1024
_HEIF_BRANDS = frozenset({b"heic", b"heix", b"mif1", b"msf1"})


def sniff(data: bytes) -> str | None:
    """The image type from the bytes' signature (§4.3), or None for anything else."""
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if len(data) >= 12 and data[4:8] == b"ftyp" and data[8:12] in _HEIF_BRANDS:
        return "image/heic"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


def clean(value: Any) -> Any:
    """Postgres text and jsonb can't hold NUL: replace it (recursively)."""
    if isinstance(value, str):
        return value.replace("\x00", "�")
    if isinstance(value, list):
        return [clean(v) for v in value]
    if isinstance(value, dict):
        return {clean(k): clean(v) for k, v in value.items()}
    return value


def source_data_size(doc: dict[str, Any]) -> int:
    return len(json.dumps(doc, ensure_ascii=False, separators=(",", ":")).encode())


def cap_source_data(
    source: str, source_id: str, doc: dict[str, Any], bulky: tuple[str, ...]
) -> dict[str, Any]:
    """``doc`` if it serialises to at most ``MAX_SOURCE_DATA_BYTES``; otherwise ``doc`` with its
    ``bulky`` keys (the source's verbatim payloads, in the order given) replaced by null one by one
    until it fits, ``"truncated": true`` added, and a ``feedback.source_data_truncated`` warning.
    The source's scalar keys are kept, unless they alone are over the cap: then the document is
    just ``{"truncated": true}``."""
    size = source_data_size(doc)
    if size <= MAX_SOURCE_DATA_BYTES:
        return doc
    capped = {**doc, "truncated": True}
    for key in bulky:
        if source_data_size(capped) <= MAX_SOURCE_DATA_BYTES:
            break
        capped[key] = None
    if source_data_size(capped) > MAX_SOURCE_DATA_BYTES:
        capped = {"truncated": True}
    log.warning(
        "feedback.source_data_truncated source=%s source_id=%s bytes=%d",
        source,
        source_id,
        size,
        extra={
            "event": "feedback.source_data_truncated",
            "source": source,
            "source_id": source_id,
            "bytes": size,
        },
    )
    return capped
