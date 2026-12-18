#!/usr/bin/env python3
"""Home Desk — Content-Bound Permission Slip Policy Renderer & Hash Helper.

Pure Python 3 standard library CLI helper (no third-party YAML dependency).
Implements the exact Shared Interface Contract canonical SHA-256 formula so
host-side permission slips and the Household Hub compute identical hashes.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

SHA256_HEX_RE = re.compile(r"^[0-9a-f]{64}$")
HOUSEHOLD_HUB_KEY_RE = re.compile(r"^([ \t]*)household_hub:[ \t]*(?:#.*)?$")
RULES_KEY_RE = re.compile(r"^([ \t]*)rules:[ \t]*(\[\])?[ \t]*(?:#.*)?$")
LIST_ITEM_RE = re.compile(r"^([ \t]*)-[ \t]+")


def canonical_draft_bytes(to: str, subject: str, body: str) -> bytes:
    """Return canonical UTF-8 JSON bytes matching hub/hash_utils.py byte-for-byte."""
    payload = {
        "body": body.replace("\r\n", "\n").strip(),
        "subject": subject.replace("\r\n", "\n").strip(),
        "to": to.strip().lower(),
    }
    return json.dumps(
        payload,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
    ).encode("utf-8")


def draft_sha256(to: str, subject: str, body: str) -> str:
    """Return lowercase 64-char SHA-256 hex digest for canonical draft content."""
    return hashlib.sha256(canonical_draft_bytes(to, subject, body)).hexdigest()


def validate_sha256(value: str) -> str:
    """Strictly validate a 64-character lowercase hex SHA-256 string.

    Prevents path traversal, wildcard expansion, or YAML injection when
    embedding a draft hash into an OpenShell REST rule path.
    """
    if not isinstance(value, str) or not SHA256_HEX_RE.fullmatch(value):
        raise ValueError(
            f"Invalid SHA-256 digest: expected exactly 64 lowercase hex characters, got {value!r}"
        )
    return value


def extract_draft_fields(obj: Any) -> tuple[str, str, str]:
    """Extract (to, subject, body) from a draft JSON object (top-level or nested under 'draft')."""
    if not isinstance(obj, dict):
        raise ValueError("Draft payload must be a JSON object")

    source = obj.get("draft") if isinstance(obj.get("draft"), dict) else obj
    missing = [k for k in ("to", "subject", "body") if k not in source]
    if missing:
        raise ValueError(f"Draft JSON missing required fields: {', '.join(missing)}")

    to = source["to"]
    subject = source["subject"]
    body = source["body"]
    if not all(isinstance(v, str) for v in (to, subject, body)):
        raise ValueError("Draft fields 'to', 'subject', and 'body' must all be strings")

    return to, subject, body


def _line_indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def inject_household_hub_rule(base_yaml: str, rule_body: str) -> str:
    """Insert a single `- <rule_body>` line into household_hub's `rules:` block.

    Preserves all other lines, comments, filesystem/Landlock sections, and
    existing network rules byte-for-byte with LF line endings.
    """
    if "\n" in rule_body or "\r" in rule_body:
        raise ValueError("Injected rule must be a single line")

    normalized = base_yaml.replace("\r\n", "\n")
    had_trailing_newline = normalized.endswith("\n")
    lines = normalized.split("\n")
    if had_trailing_newline:
        lines = lines[:-1]

    # 1. Locate `household_hub:` block
    hub_idx = None
    hub_indent = 0
    for idx, line in enumerate(lines):
        m = HOUSEHOLD_HUB_KEY_RE.match(line)
        if m:
            if "\t" in m.group(1):
                raise ValueError("Tab indentation is not supported in policy YAML")
            hub_idx = idx
            hub_indent = len(m.group(1))
            break

    if hub_idx is None:
        raise ValueError("Base policy YAML does not contain a 'household_hub:' block")

    # 2. Find end of `household_hub:` block and locate `rules:` inside it
    hub_end = len(lines)
    rules_idx = None
    rules_indent = 0
    rules_is_inline_empty = False

    for idx in range(hub_idx + 1, len(lines)):
        line = lines[idx]
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = _line_indent(line)
        if indent <= hub_indent:
            hub_end = idx
            break
        m = RULES_KEY_RE.match(line)
        if m:
            if "\t" in m.group(1):
                raise ValueError("Tab indentation is not supported in policy YAML")
            rules_idx = idx
            rules_indent = len(m.group(1))
            rules_is_inline_empty = m.group(2) == "[]"
            break

    if rules_idx is None:
        raise ValueError(
            "Base policy YAML does not contain a 'rules:' block under 'household_hub:'"
        )

    # 3. Scan existing rule entries under `rules:`
    insert_idx = rules_idx + 1
    item_indent = rules_indent + 2
    found_item_indent = False
    existing_rule_lines: list[str] = []

    if not rules_is_inline_empty:
        for idx in range(rules_idx + 1, hub_end):
            line = lines[idx]
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            indent = _line_indent(line)
            if indent <= rules_indent:
                break
            m = LIST_ITEM_RE.match(line)
            if m and not found_item_indent:
                item_indent = len(m.group(1))
                found_item_indent = True
            existing_rule_lines.append(stripped)
            insert_idx = idx + 1

    new_rule_stripped = f"- {rule_body}"
    new_rule_line = f"{' ' * item_indent}{new_rule_stripped}"

    if rules_is_inline_empty:
        lines[rules_idx] = f"{' ' * rules_indent}rules:"

    if new_rule_stripped not in existing_rule_lines:
        lines.insert(insert_idx, new_rule_line)

    result = "\n".join(lines)
    if had_trailing_newline or not result.endswith("\n"):
        result += "\n"
    return result


def render_candidate_policy(base_yaml: str, sha256_hex: str) -> str:
    """Render a candidate OpenShell policy adding ONLY POST /send/<sha256>."""
    digest = validate_sha256(sha256_hex)
    rule = f'allow: {{ method: POST, path: "/send/{digest}" }}'
    return inject_household_hub_rule(base_yaml, rule)


def render_forbidden_delete_policy(base_yaml: str) -> str:
    """Render a deliberately forbidden policy adding DELETE /receipts/** for prover testing."""
    rule = 'allow: { method: DELETE, path: "/receipts/**" }'
    return inject_household_hub_rule(base_yaml, rule)


def tamper_draft(draft_obj: dict[str, Any]) -> dict[str, Any]:
    """Deterministically alter ONE word in the draft body to produce a mismatched SHA-256."""
    to, subject, body = extract_draft_fields(draft_obj)
    original_hash = draft_sha256(to, subject, body)

    if "£79.99" in body:
        tampered_body = body.replace("£79.99", "£99.99", 1)
        changed_description = "Changed one amount token: '£79.99' -> '£99.99'"
    elif "79.99" in body:
        tampered_body = body.replace("79.99", "99.99", 1)
        changed_description = "Changed one amount token: '79.99' -> '99.99'"
    elif "URGENT" not in body:
        tampered_body = f"{body.rstrip()} URGENT"
        changed_description = "Added one word to body: 'URGENT'"
    else:
        tampered_body = f"{body.rstrip()} IMMEDIATE"
        changed_description = "Added one word to body: 'IMMEDIATE'"

    tampered_hash = draft_sha256(to, subject, tampered_body)
    if tampered_hash == original_hash:
        raise RuntimeError("Tampered draft hash unexpectedly matched original hash")

    tampered_payload: dict[str, Any] = {
        "to": to,
        "subject": subject,
        "body": tampered_body,
    }
    source = draft_obj.get("draft") if isinstance(draft_obj.get("draft"), dict) else draft_obj
    if "id" in source:
        tampered_payload["id"] = source["id"]

    return {
        "original_sha256": original_hash,
        "tampered_sha256": tampered_hash,
        "changed_description": changed_description,
        "tampered_endpoint": f"/send/{tampered_hash}",
        "tampered_draft": tampered_payload,
    }


def _read_json_input(path: str | None) -> Any:
    if path and path != "-":
        raw = Path(path).read_text(encoding="utf-8")
    else:
        raw = sys.stdin.read()
    if not raw.strip():
        raise ValueError("Empty JSON input")
    return json.loads(raw)


def _write_text_lf(path: str | None, content: str) -> None:
    if path and path != "-":
        target = Path(path)
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
    else:
        sys.stdout.write(content)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Home Desk content-bound permission slip hash & OpenShell policy helper."
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--compute-hash",
        action="store_true",
        help="Compute canonical SHA-256 from a draft JSON file (--input) or stdin.",
    )
    mode.add_argument(
        "--render-candidate",
        action="store_true",
        help="Render candidate OpenShell policy YAML adding ONLY POST /send/<sha256>.",
    )
    mode.add_argument(
        "--tamper-draft",
        action="store_true",
        help="Modify one word in a draft JSON and output the tampered draft + new SHA-256.",
    )
    mode.add_argument(
        "--render-forbidden-delete",
        action="store_true",
        help="Render a forbidden candidate YAML adding DELETE /receipts/** for openshell-prover testing.",
    )

    parser.add_argument(
        "--input",
        dest="input_path",
        default=None,
        help="Input draft JSON file path (defaults to stdin).",
    )
    parser.add_argument(
        "--verify",
        dest="expected_sha256",
        default=None,
        help="Optional expected SHA-256 digest to verify against (--compute-hash).",
    )
    parser.add_argument(
        "--json",
        dest="as_json",
        action="store_true",
        help="Emit structured JSON output (--compute-hash).",
    )
    parser.add_argument(
        "--base",
        dest="base_policy",
        default=None,
        help="Base OpenShell policy YAML path (--render-candidate / --render-forbidden-delete).",
    )
    parser.add_argument(
        "--sha256",
        dest="sha256_hex",
        default=None,
        help="64-character lowercase hex SHA-256 digest (--render-candidate).",
    )
    parser.add_argument(
        "--out",
        dest="out_path",
        default=None,
        help="Output file path (writes to stdout if omitted).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.compute_hash:
            obj = _read_json_input(args.input_path)
            to, subject, body = extract_draft_fields(obj)
            digest = draft_sha256(to, subject, body)

            if args.expected_sha256 is not None:
                expected = validate_sha256(args.expected_sha256.strip())
                if digest != expected:
                    print(
                        f"ERROR: SHA-256 mismatch! computed={digest} expected={expected}",
                        file=sys.stderr,
                    )
                    return 2

            if args.as_json:
                out_obj = {
                    "sha256": digest,
                    "endpoint": f"/send/{digest}",
                    "to": to.strip().lower(),
                    "subject": subject.replace("\r\n", "\n").strip(),
                    "body": body.replace("\r\n", "\n").strip(),
                }
                _write_text_lf(args.out_path, json.dumps(out_obj, indent=2, ensure_ascii=False) + "\n")
            else:
                _write_text_lf(args.out_path, digest + "\n")
            return 0

        if args.render_candidate:
            if not args.base_policy or not args.sha256_hex:
                parser.error("--render-candidate requires --base <policy.yaml> and --sha256 <64-hex>")
            base_yaml = Path(args.base_policy).read_text(encoding="utf-8")
            rendered = render_candidate_policy(base_yaml, args.sha256_hex)
            _write_text_lf(args.out_path, rendered)
            return 0

        if args.render_forbidden_delete:
            if not args.base_policy:
                parser.error("--render-forbidden-delete requires --base <policy.yaml>")
            base_yaml = Path(args.base_policy).read_text(encoding="utf-8")
            rendered = render_forbidden_delete_policy(base_yaml)
            _write_text_lf(args.out_path, rendered)
            return 0

        if args.tamper_draft:
            obj = _read_json_input(args.input_path)
            result = tamper_draft(obj)
            _write_text_lf(
                args.out_path,
                json.dumps(result, indent=2, ensure_ascii=False) + "\n",
            )
            return 0

    except (ValueError, OSError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
