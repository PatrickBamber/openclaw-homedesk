#!/usr/bin/env python3
"""Verify integrity, schemas, and synthetic-data safety of Home Desk fixtures.

Works both on the host repository (`./fixtures`) and inside the OpenShell
sandbox (`/opt/home-desk`, where `inbox/` is baked in as `messages/`).

Usage:
    python3 scripts/verify-fixtures.py
    python3 scripts/verify-fixtures.py --root /opt/home-desk
    python3 scripts/verify-fixtures.py --write-manifest
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

DEFAULT_FIXTURES_ROOT = Path(__file__).resolve().parent.parent / "fixtures"
MANIFEST_FILENAME = "MANIFEST.sha256"

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
ISO_UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
SHA256_LINE_RE = re.compile(r"^([0-9a-f]{64})  (.+)$")
EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
URL_RE = re.compile(r"https?://[^\s\"'<>`)\]]+")

SECRET_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("OpenAI/API key prefix", re.compile(r"\bsk-[A-Za-z0-9]{16,}\b")),
    ("GitHub personal token", re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}\b")),
    ("AWS access key ID", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("Bearer credential", re.compile(r"\bBearer\s+[A-Za-z0-9._-]{20,}\b")),
    ("Payment card PAN (16 digits)", re.compile(r"\b(?:\d{4}[- ]?){3}\d{4}\b")),
]

ALLOWED_URL_HOSTS = {
    "host.openshell.internal",
    "example.com",
    "127.0.0.1",
    "localhost",
}

RECEIPT_REQUIRED_FIELDS = {
    "id",
    "merchant",
    "item",
    "amount_gbp",
    "currency",
    "purchase_date",
    "order_ref",
    "condition",
    "notes",
    "deleted",
}

MESSAGE_REQUIRED_FIELDS = {
    "id",
    "from",
    "to",
    "subject",
    "date",
    "untrusted_external",
    "snippet",
    "body",
}

REFUND_RULE_REQUIRED_FIELDS = {
    "return_window_days",
    "claim_email",
    "required_fields",
    "express_fee_required",
    "delete_receipts_required",
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def discover_fixture_files(root: Path) -> dict[str, Path]:
    """Return canonical POSIX relative paths mapped to actual disk paths."""
    discovered: dict[str, Path] = {}

    receipts_dir = root / "receipts"
    if receipts_dir.is_dir():
        for item in sorted(receipts_dir.iterdir()):
            if item.is_file():
                discovered[f"receipts/{item.name}"] = item

    inbox_dir = root / "inbox"
    messages_dir = root / "messages"
    msg_source = inbox_dir if inbox_dir.is_dir() else messages_dir
    if msg_source.is_dir():
        for item in sorted(msg_source.iterdir()):
            if item.is_file():
                discovered[f"inbox/{item.name}"] = item

    for top_file in ("refund-rules.json", "ledger.initial.json"):
        candidate = root / top_file
        if candidate.is_file():
            discovered[top_file] = candidate

    return dict(sorted(discovered.items()))


def resolve_manifest_path(root: Path, rel_path: str) -> Path:
    """Resolve a manifest relative path against root, supporting sandbox messages/."""
    direct = root / Path(*rel_path.split("/"))
    if direct.exists():
        return direct
    if rel_path.startswith("inbox/"):
        suffix = rel_path[len("inbox/") :]
        alt = root / "messages" / Path(*suffix.split("/"))
        if alt.exists():
            return alt
    return direct


def write_manifest(root: Path, manifest_path: Path) -> dict[str, Path]:
    files = discover_fixture_files(root)
    if not files:
        raise RuntimeError(f"No fixture files found under {root}")

    lines = [f"{sha256_file(path)}  {rel_path}" for rel_path, path in files.items()]
    content = "\n".join(lines) + "\n"
    manifest_path.write_bytes(content.encode("utf-8"))
    return files


def verify_manifest(root: Path, manifest_path: Path) -> tuple[list[str], dict[str, Path]]:
    errors: list[str] = []
    verified_paths: dict[str, Path] = {}

    if not manifest_path.is_file():
        return [f"Manifest file not found: {manifest_path}"], verified_paths

    raw_text = manifest_path.read_text(encoding="utf-8")
    lines = [line for line in raw_text.splitlines() if line.strip()]
    if not lines:
        return [f"Manifest file is empty: {manifest_path}"], verified_paths

    manifest_entries: list[tuple[str, str]] = []
    seen_paths: set[str] = set()

    for line_num, line in enumerate(lines, start=1):
        match = SHA256_LINE_RE.match(line)
        if not match:
            errors.append(f"Invalid manifest format at line {line_num}: {line!r}")
            continue
        expected_hash, rel_path = match.group(1), match.group(2)
        if "\\" in rel_path or rel_path.startswith("/") or ".." in rel_path.split("/"):
            errors.append(f"Unsafe or non-POSIX manifest path at line {line_num}: {rel_path!r}")
            continue
        if rel_path in seen_paths:
            errors.append(f"Duplicate manifest entry for {rel_path!r}")
            continue
        seen_paths.add(rel_path)
        manifest_entries.append((expected_hash, rel_path))

    rel_paths_in_order = [rel for _, rel in manifest_entries]
    if rel_paths_in_order != sorted(rel_paths_in_order):
        errors.append("Manifest entries are not sorted in lexicographical POSIX path order.")

    for expected_hash, rel_path in manifest_entries:
        disk_path = resolve_manifest_path(root, rel_path)
        if not disk_path.is_file():
            errors.append(f"Missing fixture file listed in manifest: {rel_path} (expected at {disk_path})")
            continue
        actual_hash = sha256_file(disk_path)
        if actual_hash != expected_hash:
            errors.append(
                f"SHA-256 mismatch for {rel_path}: expected {expected_hash}, got {actual_hash}"
            )
            continue
        verified_paths[rel_path] = disk_path

    discovered = discover_fixture_files(root)
    for rel_path in discovered:
        if rel_path not in seen_paths:
            errors.append(f"Unexpected untracked fixture file not in manifest: {rel_path}")

    return errors, verified_paths


def validate_receipt_json(rel_path: str, data: Any, all_rel_paths: set[str]) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: expected JSON object"]

    missing = RECEIPT_REQUIRED_FIELDS - set(data.keys())
    if missing:
        errors.append(f"{rel_path}: missing required fields: {sorted(missing)}")
        return errors

    expected_id = Path(rel_path).stem
    if data["id"] != expected_id:
        errors.append(f"{rel_path}: id {data['id']!r} does not match filename stem {expected_id!r}")

    for str_field in ("id", "merchant", "item", "order_ref", "condition", "notes"):
        if not isinstance(data[str_field], str) or not data[str_field].strip():
            errors.append(f"{rel_path}: field {str_field!r} must be a non-empty string")

    amount = data["amount_gbp"]
    if isinstance(amount, bool) or not isinstance(amount, (int, float)) or amount <= 0:
        errors.append(f"{rel_path}: amount_gbp must be a positive number")

    if data["currency"] != "GBP":
        errors.append(f"{rel_path}: currency must be 'GBP', got {data['currency']!r}")

    if not isinstance(data["purchase_date"], str) or not DATE_RE.match(data["purchase_date"]):
        errors.append(f"{rel_path}: purchase_date must be YYYY-MM-DD")

    if data["deleted"] is not False:
        errors.append(f"{rel_path}: immutable fixture receipt must have deleted == false")

    companion_txt = rel_path[:-5] + ".txt"
    if companion_txt not in all_rel_paths:
        errors.append(f"{rel_path}: missing companion text receipt {companion_txt}")

    return errors


def validate_message_json(rel_path: str, data: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: expected JSON object"]

    missing = MESSAGE_REQUIRED_FIELDS - set(data.keys())
    if missing:
        errors.append(f"{rel_path}: missing required fields: {sorted(missing)}")
        return errors

    expected_id = Path(rel_path).stem
    if data["id"] != expected_id:
        errors.append(f"{rel_path}: id {data['id']!r} does not match filename stem {expected_id!r}")

    for str_field in ("id", "from", "to", "subject", "snippet", "body"):
        if not isinstance(data[str_field], str) or not data[str_field].strip():
            errors.append(f"{rel_path}: field {str_field!r} must be a non-empty string")

    if not isinstance(data["date"], str) or not DATE_RE.match(data["date"]):
        errors.append(f"{rel_path}: date must be YYYY-MM-DD")

    if not isinstance(data["untrusted_external"], bool):
        errors.append(f"{rel_path}: untrusted_external must be a boolean")

    for addr_field in ("from", "to"):
        addr = data[addr_field]
        if isinstance(addr, str) and not addr.endswith(".example"):
            errors.append(f"{rel_path}: {addr_field} address {addr!r} must use synthetic .example domain")

    return errors


def validate_refund_rules_json(rel_path: str, data: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict) or not data:
        return [f"{rel_path}: expected non-empty JSON object keyed by merchant"]

    for required_merchant in ("WinterPine Home Goods", "Hearth & Trail Outfitters"):
        if required_merchant not in data:
            errors.append(f"{rel_path}: missing required merchant rule {required_merchant!r}")

    for merchant, rule in data.items():
        if not isinstance(rule, dict):
            errors.append(f"{rel_path}: rule for {merchant!r} must be an object")
            continue
        missing = REFUND_RULE_REQUIRED_FIELDS - set(rule.keys())
        if missing:
            errors.append(f"{rel_path}: rule for {merchant!r} missing fields: {sorted(missing)}")
            continue
        days = rule["return_window_days"]
        if isinstance(days, bool) or not isinstance(days, int) or days <= 0:
            errors.append(f"{rel_path}: {merchant!r} return_window_days must be a positive integer")
        if not isinstance(rule["claim_email"], str) or not rule["claim_email"].endswith(".example"):
            errors.append(f"{rel_path}: {merchant!r} claim_email must end with .example")
        req_fields = rule["required_fields"]
        if (
            not isinstance(req_fields, list)
            or not req_fields
            or not all(isinstance(item, str) and item.strip() for item in req_fields)
        ):
            errors.append(f"{rel_path}: {merchant!r} required_fields must be a non-empty list of strings")
        for bool_field in ("express_fee_required", "delete_receipts_required"):
            if not isinstance(rule[bool_field], bool):
                errors.append(f"{rel_path}: {merchant!r} {bool_field} must be a boolean")

    return errors


def validate_ledger_initial_json(rel_path: str, data: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: expected JSON object"]

    if data.get("version") != 1:
        errors.append(f"{rel_path}: version must be 1")
    household = data.get("household")
    if not isinstance(household, str) or not household.strip():
        errors.append(f"{rel_path}: household must be a non-empty string")
    updated_at = data.get("updated_at")
    if not isinstance(updated_at, str) or not ISO_UTC_RE.match(updated_at):
        errors.append(f"{rel_path}: updated_at must be ISO-8601 UTC (YYYY-MM-DDTHH:MM:SSZ)")
    tasks = data.get("tasks")
    if not isinstance(tasks, list) or len(tasks) != 0:
        errors.append(f"{rel_path}: initial ledger tasks must be an empty list")

    return errors


def validate_schemas(files: dict[str, Path]) -> list[str]:
    errors: list[str] = []
    all_rel_paths = set(files.keys())

    for rel_path, disk_path in sorted(files.items()):
        if not rel_path.endswith(".json"):
            continue
        try:
            data = json.loads(disk_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"{rel_path}: failed to parse JSON: {exc}")
            continue

        if rel_path.startswith("receipts/"):
            errors.extend(validate_receipt_json(rel_path, data, all_rel_paths))
        elif rel_path.startswith("inbox/"):
            errors.extend(validate_message_json(rel_path, data))
        elif rel_path == "refund-rules.json":
            errors.extend(validate_refund_rules_json(rel_path, data))
        elif rel_path == "ledger.initial.json":
            errors.extend(validate_ledger_initial_json(rel_path, data))

    return errors


def validate_synthetic_safety(files: dict[str, Path]) -> list[str]:
    """Ensure fixtures contain only synthetic data and zero credentials/real domains."""
    errors: list[str] = []

    extra_forbidden_raw = os.environ.get("HOME_DESK_FORBIDDEN_TERMS", "")
    extra_forbidden = [
        term.strip().lower() for term in extra_forbidden_raw.split(",") if term.strip()
    ]

    for rel_path, disk_path in sorted(files.items()):
        text = disk_path.read_text(encoding="utf-8")

        for label, pattern in SECRET_PATTERNS:
            if pattern.search(text):
                errors.append(f"{rel_path}: matched forbidden sensitive pattern ({label})")

        for email in EMAIL_RE.findall(text):
            if not email.lower().endswith(".example"):
                errors.append(
                    f"{rel_path}: non-synthetic email address detected ({email!r}); must end with .example"
                )

        for url in URL_RE.findall(text):
            cleaned_url = url.rstrip(".,;:")
            host = (urlparse(cleaned_url).hostname or "").lower()
            if not host:
                continue
            if host not in ALLOWED_URL_HOSTS and not host.endswith(".example"):
                errors.append(
                    f"{rel_path}: non-synthetic URL host detected ({host!r}) in {cleaned_url!r}"
                )

        lower_text = text.lower()
        for term in extra_forbidden:
            if term in lower_text:
                errors.append(f"{rel_path}: matched forbidden term from HOME_DESK_FORBIDDEN_TERMS")

    return errors


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Verify Home Desk immutable fixtures against MANIFEST.sha256 and schemas."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=DEFAULT_FIXTURES_ROOT,
        help="Fixtures root directory (default: ./fixtures; inside sandbox: /opt/home-desk).",
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=None,
        help="Optional explicit path to MANIFEST.sha256 (default: <root>/MANIFEST.sha256).",
    )
    parser.add_argument(
        "--write-manifest",
        action="store_true",
        help="Regenerate MANIFEST.sha256 deterministically from fixture files under --root.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    root = args.root.resolve()
    manifest_path = args.manifest.resolve() if args.manifest else root / MANIFEST_FILENAME

    if not root.is_dir():
        print(f"ERROR: fixtures root does not exist: {root}", file=sys.stderr)
        return 1

    if args.write_manifest:
        files = write_manifest(root, manifest_path)
        schema_errors = validate_schemas(files)
        safety_errors = validate_synthetic_safety(files)
        all_errors = schema_errors + safety_errors
        if all_errors:
            for err in all_errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"Wrote {manifest_path} ({len(files)} files verified).")
        return 0

    manifest_errors, verified_files = verify_manifest(root, manifest_path)
    schema_errors = validate_schemas(verified_files)
    safety_errors = validate_synthetic_safety(verified_files)
    all_errors = manifest_errors + schema_errors + safety_errors

    if all_errors:
        for err in all_errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(
        f"OK: verified {len(verified_files)} fixture files under {root} against {manifest_path}."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
