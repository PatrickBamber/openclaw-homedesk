"""Canonical SHA-256 content hashing for Home Desk content-bound permission slips."""

from __future__ import annotations

import hashlib
import json
import re

_SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")


def canonical_draft_bytes(to: str, subject: str, body: str) -> bytes:
    """Serialize draft fields into canonical UTF-8 JSON bytes for hashing."""
    payload = {
        "body": body.replace("\r\n", "\n").strip(),
        "subject": subject.replace("\r\n", "\n").strip(),
        "to": to.strip().lower(),
    }
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def draft_sha256(to: str, subject: str, body: str) -> str:
    """Return the lowercase 64-char hex SHA-256 digest for a canonical draft."""
    return hashlib.sha256(canonical_draft_bytes(to, subject, body)).hexdigest()


def is_sha256_hex(value: str) -> bool:
    """Return True if value is a valid 64-character hexadecimal SHA-256 digest."""
    return bool(_SHA256_RE.fullmatch(value))


if __name__ == "__main__":
    import sys

    raw = sys.stdin.read()
    data = json.loads(raw)
    print(draft_sha256(str(data["to"]), str(data["subject"]), str(data["body"])))
