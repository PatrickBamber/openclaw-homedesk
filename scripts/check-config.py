#!/usr/bin/env python3
"""Static security auditor for config/openclaw.home-desk.json5.

Pure Python 3 standard-library script (zero external dependencies) that parses
JSON5 safely and verifies every NVIDIA OpenShell + OpenClaw hardening invariant
for the Home Desk agent.

Usage:
    python scripts/check-config.py [path/to/config.json5]
"""

from __future__ import annotations

import pathlib
import posixpath
import re
import sys
from dataclasses import dataclass
from typing import Any


class JSON5DecodeError(ValueError):
    """Raised when a JSON5 document cannot be parsed."""


class _JSON5Parser:
    """Minimal, spec-compliant recursive-descent JSON5 parser (stdlib only)."""

    _IDENT_START_RE = re.compile(r"[A-Za-z_$]")
    _IDENT_PART_RE = re.compile(r"[A-Za-z0-9_$]")
    _HEX_RE = re.compile(r"^[+-]?0[xX][0-9A-Fa-f]+")
    _NUM_RE = re.compile(
        r"^[+-]?(?:(?:\d+\.\d*|\.\d+|\d+)(?:[eE][+-]?\d+)?|Infinity|NaN)"
    )

    def __init__(self, text: str) -> None:
        self.text = text
        self.length = len(text)
        self.pos = 0

    def parse(self) -> Any:
        self._skip_ws_and_comments()
        value = self._parse_value()
        self._skip_ws_and_comments()
        if self.pos != self.length:
            raise self._error(f"Unexpected trailing character {self.text[self.pos]!r}")
        return value

    def _error(self, message: str) -> JSON5DecodeError:
        line = self.text.count("\n", 0, self.pos) + 1
        last_nl = self.text.rfind("\n", 0, self.pos)
        col = self.pos - last_nl
        return JSON5DecodeError(f"JSON5 parse error at line {line}, col {col}: {message}")

    def _skip_ws_and_comments(self) -> None:
        while self.pos < self.length:
            ch = self.text[self.pos]
            if ch in " \t\r\n\f\v\ufeff":
                self.pos += 1
                continue
            if ch == "/" and self.pos + 1 < self.length:
                nxt = self.text[self.pos + 1]
                if nxt == "/":
                    self.pos += 2
                    while self.pos < self.length and self.text[self.pos] not in "\r\n":
                        self.pos += 1
                    continue
                if nxt == "*":
                    self.pos += 2
                    end = self.text.find("*/", self.pos)
                    if end == -1:
                        raise self._error("Unterminated block comment")
                    self.pos = end + 2
                    continue
            break

    def _parse_value(self) -> Any:
        self._skip_ws_and_comments()
        if self.pos >= self.length:
            raise self._error("Unexpected end of input")
        ch = self.text[self.pos]
        if ch == "{":
            return self._parse_object()
        if ch == "[":
            return self._parse_array()
        if ch in ('"', "'"):
            return self._parse_string()
        if self.text.startswith("true", self.pos) and self._is_word_boundary(self.pos + 4):
            self.pos += 4
            return True
        if self.text.startswith("false", self.pos) and self._is_word_boundary(self.pos + 5):
            self.pos += 5
            return False
        if self.text.startswith("null", self.pos) and self._is_word_boundary(self.pos + 4):
            self.pos += 4
            return None
        return self._parse_number()

    def _is_word_boundary(self, index: int) -> bool:
        if index >= self.length:
            return True
        return not bool(self._IDENT_PART_RE.match(self.text[index]))

    def _parse_object(self) -> dict[str, Any]:
        self.pos += 1  # consume '{'
        result: dict[str, Any] = {}
        while True:
            self._skip_ws_and_comments()
            if self.pos >= self.length:
                raise self._error("Unterminated object")
            if self.text[self.pos] == "}":
                self.pos += 1
                return result

            key = self._parse_key()
            self._skip_ws_and_comments()
            if self.pos >= self.length or self.text[self.pos] != ":":
                raise self._error(f"Expected ':' after key {key!r}")
            self.pos += 1

            value = self._parse_value()
            result[key] = value

            self._skip_ws_and_comments()
            if self.pos >= self.length:
                raise self._error("Unterminated object")
            if self.text[self.pos] == ",":
                self.pos += 1
                continue
            if self.text[self.pos] == "}":
                self.pos += 1
                return result
            raise self._error(f"Expected ',' or '}}' in object, got {self.text[self.pos]!r}")

    def _parse_key(self) -> str:
        ch = self.text[self.pos]
        if ch in ('"', "'"):
            return self._parse_string()
        if self._IDENT_START_RE.match(ch):
            start = self.pos
            self.pos += 1
            while self.pos < self.length and self._IDENT_PART_RE.match(self.text[self.pos]):
                self.pos += 1
            return self.text[start : self.pos]
        raise self._error(f"Invalid object key starting with {ch!r}")

    def _parse_array(self) -> list[Any]:
        self.pos += 1  # consume '['
        items: list[Any] = []
        while True:
            self._skip_ws_and_comments()
            if self.pos >= self.length:
                raise self._error("Unterminated array")
            if self.text[self.pos] == "]":
                self.pos += 1
                return items

            items.append(self._parse_value())
            self._skip_ws_and_comments()
            if self.pos >= self.length:
                raise self._error("Unterminated array")
            if self.text[self.pos] == ",":
                self.pos += 1
                continue
            if self.text[self.pos] == "]":
                self.pos += 1
                return items
            raise self._error(f"Expected ',' or ']' in array, got {self.text[self.pos]!r}")

    def _parse_string(self) -> str:
        quote = self.text[self.pos]
        self.pos += 1
        chars: list[str] = []
        escapes = {
            '"': '"',
            "'": "'",
            "\\": "\\",
            "/": "/",
            "b": "\b",
            "f": "\f",
            "n": "\n",
            "r": "\r",
            "t": "\t",
            "v": "\v",
            "0": "\0",
        }
        while self.pos < self.length:
            ch = self.text[self.pos]
            if ch == quote:
                self.pos += 1
                return "".join(chars)
            if ch == "\\":
                self.pos += 1
                if self.pos >= self.length:
                    raise self._error("Unterminated escape sequence in string")
                esc = self.text[self.pos]
                self.pos += 1
                if esc in escapes:
                    chars.append(escapes[esc])
                elif esc == "\n":
                    continue
                elif esc == "\r":
                    if self.pos < self.length and self.text[self.pos] == "\n":
                        self.pos += 1
                    continue
                elif esc == "u":
                    hex_digits = self.text[self.pos : self.pos + 4]
                    if len(hex_digits) != 4 or not all(c in "0123456789abcdefABCDEF" for c in hex_digits):
                        raise self._error("Invalid \\uXXXX escape")
                    chars.append(chr(int(hex_digits, 16)))
                    self.pos += 4
                elif esc == "x":
                    hex_digits = self.text[self.pos : self.pos + 2]
                    if len(hex_digits) != 2 or not all(c in "0123456789abcdefABCDEF" for c in hex_digits):
                        raise self._error("Invalid \\xXX escape")
                    chars.append(chr(int(hex_digits, 16)))
                    self.pos += 2
                else:
                    chars.append(esc)
                continue
            if ch in "\r\n":
                raise self._error("Unescaped newline in string literal")
            chars.append(ch)
            self.pos += 1
        raise self._error("Unterminated string literal")

    def _parse_number(self) -> int | float:
        slice_text = self.text[self.pos :]
        hex_match = self._HEX_RE.match(slice_text)
        if hex_match:
            token = hex_match.group(0)
            self.pos += len(token)
            return int(token, 16)
        num_match = self._NUM_RE.match(slice_text)
        if num_match:
            token = num_match.group(0)
            self.pos += len(token)
            if token in ("Infinity", "+Infinity", "-Infinity", "NaN", "+NaN", "-NaN"):
                return float(token)
            if "." in token or "e" in token or "E" in token:
                return float(token)
            return int(token)
        raise self._error(f"Unexpected token starting with {self.text[self.pos : self.pos + 12]!r}")


def parse_json5(text: str) -> Any:
    """Parse a JSON5 string into Python objects."""
    return _JSON5Parser(text).parse()


@dataclass(frozen=True)
class CheckResult:
    name: str
    passed: bool
    detail: str


_SECRET_KEY_NAMES = frozenset(
    {
        "apikey",
        "api_key",
        "token",
        "access_token",
        "auth_token",
        "secret",
        "client_secret",
        "password",
        "passwd",
        "private_key",
        "authorization",
    }
)

_SECRET_VALUE_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("OpenAI/Anthropic-style key", re.compile(r"\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{16,}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{20,}\b")),
    ("AWS access key ID", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("GitHub token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("Slack token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("Bearer credential", re.compile(r"\bBearer\s+[A-Za-z0-9._-]{16,}\b")),
)

_ALLOWED_SANDBOX_TOOLS = ["exec", "read"]


def _get_nested(mapping: Any, *keys: str) -> Any:
    current = mapping
    for key in keys:
        if not isinstance(current, dict) or key not in current:
            return None
        current = current[key]
    return current


def _find_secrets(obj: Any, raw_text: str) -> list[str]:
    findings: list[str] = []

    def walk(node: Any, path: str) -> None:
        if isinstance(node, dict):
            for key, value in node.items():
                key_path = f"{path}.{key}" if path else str(key)
                if str(key).lower() in _SECRET_KEY_NAMES and value not in (None, "", False):
                    findings.append(f"Suspicious secret key populated at `{key_path}`")
                walk(value, key_path)
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                walk(item, f"{path}[{idx}]")
        elif isinstance(node, str):
            for label, pattern in _SECRET_VALUE_PATTERNS:
                if pattern.search(node):
                    findings.append(f"{label} detected at `{path}`")

    walk(obj, "")

    if raw_text:
        for label, pattern in _SECRET_VALUE_PATTERNS:
            if pattern.search(raw_text):
                marker = f"{label} detected in raw config text"
                if marker not in findings:
                    findings.append(marker)

    return findings


def _resolve_home_desk_agent(config: dict[str, Any]) -> dict[str, Any] | None:
    # OpenClaw 2026.12.14 schema uses `agents.entries["home-desk"]` (NOT `agents.list`).
    if _get_nested(config, "agents", "list") is not None:
        return None
    entries = _get_nested(config, "agents", "entries")
    if not isinstance(entries, dict):
        return None
    agent = entries.get("home-desk")
    return agent if isinstance(agent, dict) else None


def _is_safe_policy_path(policy: Any) -> tuple[bool, str]:
    if not isinstance(policy, str) or not policy.strip():
        return False, "policy path must be a non-empty string"
    stripped = policy.strip()
    if not stripped.startswith("/"):
        return False, f"policy path must be absolute (start with '/'), got {stripped!r}"
    if ".." in stripped.split("/"):
        return False, f"policy path must not contain '..' traversal segments: {stripped!r}"
    normalized = posixpath.normpath(stripped)
    if normalized == "/sandbox" or normalized.startswith("/sandbox/"):
        return False, f"policy path must be outside /sandbox, got {stripped!r}"
    if "/.openclaw/workspaces/" in normalized or normalized.endswith("/.openclaw/workspaces"):
        return False, f"policy path must be outside the agent workspace, got {stripped!r}"
    return True, f"policy={stripped!r} (absolute and outside /sandbox)"


def audit_config(config: Any, raw_text: str = "") -> list[CheckResult]:
    """Run all static security checks against a parsed OpenClaw config dict."""
    results: list[CheckResult] = []
    if not isinstance(config, dict):
        return [CheckResult("Root JSON5 object", False, f"Expected object, got {type(config).__name__}")]

    # 1. Dedicated home-desk agent (OpenClaw 2026.12.14 `agents.entries["home-desk"]`)
    agent = _resolve_home_desk_agent(config)
    has_legacy_list = _get_nested(config, "agents", "list") is not None
    results.append(
        CheckResult(
            "Dedicated home-desk agent",
            agent is not None and not has_legacy_list,
            "found agent 'home-desk' in agents.entries"
            if (agent is not None and not has_legacy_list)
            else (
                "invalid legacy key 'agents.list' found (OpenClaw 2026.12.14 requires agents.entries)"
                if has_legacy_list
                else "missing agent 'home-desk' in agents.entries"
            ),
        )
    )

    # 2. Sandbox mode & backend (and scope)
    sandbox = agent.get("sandbox") if isinstance(agent, dict) else None
    if not isinstance(sandbox, dict):
        sandbox = _get_nested(config, "agents", "defaults", "sandbox") or config.get("sandbox")
    mode_ok = isinstance(sandbox, dict) and sandbox.get("mode") == "all"
    backend_ok = isinstance(sandbox, dict) and sandbox.get("backend") == "openshell"
    scope_ok = isinstance(sandbox, dict) and sandbox.get("scope") == "agent"
    results.append(
        CheckResult(
            "Sandbox mode & backend",
            mode_ok and backend_ok and scope_ok,
            f"mode={sandbox.get('mode')!r}, backend={sandbox.get('backend')!r}, scope={sandbox.get('scope')!r}"
            if isinstance(sandbox, dict)
            else "missing sandbox configuration on home-desk agent",
        )
    )

    # 3. tools.elevated.enabled is False (check top-level and any agent override)
    elevated_enabled = _get_nested(config, "tools", "elevated", "enabled")
    agent_elevated = _get_nested(agent, "tools", "elevated", "enabled") if agent else None
    elevated_ok = (elevated_enabled is False) and (agent_elevated in (None, False))
    results.append(
        CheckResult(
            "tools.elevated.enabled is False",
            elevated_ok,
            f"tools.elevated.enabled={elevated_enabled!r}"
            + (f", agent.tools.elevated.enabled={agent_elevated!r}" if agent_elevated is not None else ""),
        )
    )

    # 4. tools.exec.host == "sandbox"
    exec_host = _get_nested(config, "tools", "exec", "host")
    agent_exec_host = _get_nested(agent, "tools", "exec", "host") if agent else None
    exec_ok = (exec_host == "sandbox") and (agent_exec_host in (None, "sandbox"))
    results.append(
        CheckResult(
            "tools.exec.host == 'sandbox'",
            exec_ok,
            f"tools.exec.host={exec_host!r}"
            + (f", agent.tools.exec.host={agent_exec_host!r}" if agent_exec_host is not None else ""),
        )
    )

    # 5. tools.sandbox.tools.allow == ["exec", "read"]
    allow_list = _get_nested(config, "tools", "sandbox", "tools", "allow")
    agent_allow_list = _get_nested(agent, "tools", "sandbox", "tools", "allow") if agent else None
    allow_ok = (
        isinstance(allow_list, list)
        and len(allow_list) == len(_ALLOWED_SANDBOX_TOOLS)
        and set(allow_list) == set(_ALLOWED_SANDBOX_TOOLS)
    )
    if agent_allow_list is not None:
        allow_ok = allow_ok and (
            isinstance(agent_allow_list, list)
            and len(agent_allow_list) == len(_ALLOWED_SANDBOX_TOOLS)
            and set(agent_allow_list) == set(_ALLOWED_SANDBOX_TOOLS)
        )
    results.append(
        CheckResult(
            "tools.sandbox.tools.allow == ['exec', 'read']",
            allow_ok,
            f"allow={allow_list!r}"
            + (f", agent.allow={agent_allow_list!r}" if agent_allow_list is not None else ""),
        )
    )

    # 6. tools.sandbox.tools.deny is NOT set
    sandbox_tools_dict = _get_nested(config, "tools", "sandbox", "tools")
    agent_sandbox_tools_dict = _get_nested(agent, "tools", "sandbox", "tools") if agent else None
    deny_present = isinstance(sandbox_tools_dict, dict) and "deny" in sandbox_tools_dict
    agent_deny_present = isinstance(agent_sandbox_tools_dict, dict) and "deny" in agent_sandbox_tools_dict
    results.append(
        CheckResult(
            "tools.sandbox.tools.deny is UNSET",
            not deny_present and not agent_deny_present,
            "deny key is unset (preserves OpenClaw built-in default deny list)"
            if not deny_present and not agent_deny_present
            else "tools.sandbox.tools.deny MUST NOT be set (setting deny replaces OpenClaw's built-in default deny list)",
        )
    )

    # 7. acp.enabled is False
    acp_enabled = _get_nested(config, "acp", "enabled")
    results.append(
        CheckResult(
            "acp.enabled is False",
            acp_enabled is False,
            f"acp.enabled={acp_enabled!r}",
        )
    )

    # 8. plugins.entries.openshell.enabled is True
    openshell_entry = _get_nested(config, "plugins", "entries", "openshell")
    openshell_enabled = openshell_entry.get("enabled") if isinstance(openshell_entry, dict) else None
    results.append(
        CheckResult(
            "plugins.entries.openshell.enabled is True",
            openshell_enabled is True,
            f"plugins.entries.openshell.enabled={openshell_enabled!r}",
        )
    )

    # 9. plugins.entries.openshell.config.mode == "remote"
    openshell_cfg = openshell_entry.get("config") if isinstance(openshell_entry, dict) else None
    os_mode = openshell_cfg.get("mode") if isinstance(openshell_cfg, dict) else None
    results.append(
        CheckResult(
            "openshell.config.mode == 'remote'",
            os_mode == "remote",
            f"mode={os_mode!r}"
            + (" (WARNING: 'mirror' syncs deletes back to host)" if os_mode == "mirror" else ""),
        )
    )

    # 10. plugins.entries.openshell.config.from != "openclaw"
    os_from = openshell_cfg.get("from") if isinstance(openshell_cfg, dict) else None
    from_ok = (
        isinstance(os_from, str)
        and bool(os_from.strip())
        and os_from.strip().lower() != "openclaw"
    )
    results.append(
        CheckResult(
            "openshell.config.from != 'openclaw'",
            from_ok,
            f"from={os_from!r}"
            + (" (bare 'openclaw' 404s locally; use 'home-desk-sandbox:local')" if os_from == "openclaw" else ""),
        )
    )

    # 11. plugins.entries.openshell.config.autoProviders is False
    auto_providers = openshell_cfg.get("autoProviders") if isinstance(openshell_cfg, dict) else None
    results.append(
        CheckResult(
            "openshell.config.autoProviders is False",
            auto_providers is False,
            f"autoProviders={auto_providers!r}",
        )
    )

    # 12. Policy path is absolute and outside /sandbox
    policy_path = openshell_cfg.get("policy") if isinstance(openshell_cfg, dict) else None
    policy_ok, policy_detail = _is_safe_policy_path(policy_path)
    results.append(
        CheckResult(
            "openshell.config.policy is absolute & outside /sandbox",
            policy_ok,
            policy_detail,
        )
    )

    # 13. Zero hardcoded API keys, tokens, or real credentials
    secret_findings = _find_secrets(config, raw_text)
    results.append(
        CheckResult(
            "No hardcoded API keys, tokens, or credentials",
            len(secret_findings) == 0,
            "clean (no secrets detected)" if not secret_findings else "; ".join(secret_findings),
        )
    )

    return results


def audit_file(path: pathlib.Path) -> tuple[bool, list[CheckResult]]:
    """Load, parse, and audit a JSON5 OpenClaw config file."""
    raw_text = path.read_text(encoding="utf-8")
    parsed = parse_json5(raw_text)
    results = audit_config(parsed, raw_text=raw_text)
    return all(r.passed for r in results), results


def _default_config_path() -> pathlib.Path:
    repo_root = pathlib.Path(__file__).resolve().parent.parent
    return repo_root / "config" / "openclaw.home-desk.json5"


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    target = pathlib.Path(args[0]) if args else _default_config_path()

    print(f"Auditing OpenClaw Home Desk config: {target}")
    try:
        all_passed, results = audit_file(target)
    except (OSError, JSON5DecodeError) as exc:
        print(f"[FAIL] Could not load/parse config: {exc}", file=sys.stderr)
        return 2

    for item in results:
        tag = "PASS" if item.passed else "FAIL"
        print(f"  [{tag}] {item.name}: {item.detail}")

    passed_count = sum(1 for r in results if r.passed)
    total_count = len(results)
    if all_passed:
        print(f"\nRESULT: PASS ({passed_count}/{total_count} checks passed)")
        return 0
    print(f"\nRESULT: FAIL ({passed_count}/{total_count} checks passed)", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
