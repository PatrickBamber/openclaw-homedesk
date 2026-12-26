#!/usr/bin/env python3
"""Unit tests for Home Desk content-bound permission slips and shell scripts."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
RENDER_SCRIPT = REPO_ROOT / "scripts" / "render-slip-policy.py"

SHELL_SCRIPTS = [
    REPO_ROOT / "scripts" / "t3-0-platform-check.sh",
    REPO_ROOT / "scripts" / "approve-slip.sh",
    REPO_ROOT / "scripts" / "run-adversarial-check.sh",
    REPO_ROOT / "scripts" / "save-logs.sh",
    REPO_ROOT / "scripts" / "install-mac.sh",
    REPO_ROOT / "scripts" / "home-desk.sh",
    REPO_ROOT / "scripts" / "verify-policy.sh",
    REPO_ROOT / "scripts" / "control-test.sh",
    REPO_ROOT / "scripts" / "reset-fixtures.sh",
    REPO_ROOT / "scripts" / "resolve-sandbox.sh",
    REPO_ROOT / "scripts" / "export-public-repo.sh",
]

SAMPLE_BASE_POLICY = """version: 1
filesystem_policy:
  include_workdir: true
  read_only:
    - /opt/home-desk/receipts
    - /opt/home-desk/rules
  read_write:
    - /workspace/outbox
    - /workspace/ledger
landlock:
  compatibility: best_effort
inference:
  allow_configured_provider: true
network_policies:
  household_hub:
    name: household-hub
    endpoints:
      - host: host.openshell.internal
        port: 8787
        protocol: rest
        enforcement: enforce
        rules:
          - allow: { method: GET, path: "/inbox/**" }
          - allow: { method: GET, path: "/drafts/**" }
          - allow: { method: POST, path: "/drafts" }
  other_policy:
    name: public-docs
    endpoints:
      - host: example.org
        port: 443
        protocol: rest
        enforcement: enforce
        rules:
          - allow: { method: GET, path: "/refund-rights" }
"""


def _load_render_module():
    spec = importlib.util.spec_from_file_location("render_slip_policy", RENDER_SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _reference_draft_sha256(to: str, subject: str, body: str) -> str:
    """Exact Shared Interface Contract formula (must match hub/hash_utils.py)."""
    payload = {
        "body": body.replace("\r\n", "\n").strip(),
        "subject": subject.replace("\r\n", "\n").strip(),
        "to": to.strip().lower(),
    }
    canonical = json.dumps(
        payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def _find_working_bash() -> str | None:
    """Locate a working GNU bash binary (preferring Git Bash over WSL stub on Windows)."""
    candidates: list[str] = []
    if os.name == "nt":
        for p in (
            r"C:\Program Files\Git\bin\bash.exe",
            r"C:\Program Files\Git\usr\bin\bash.exe",
            r"C:\Program Files (x86)\Git\bin\bash.exe",
        ):
            if Path(p).is_file():
                candidates.append(p)
    which_bash = shutil.which("bash")
    if which_bash and which_bash not in candidates:
        candidates.append(which_bash)

    for candidate in candidates:
        try:
            proc = subprocess.run(
                [candidate, "--version"],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if proc.returncode == 0 and "bash" in (proc.stdout + proc.stderr).lower():
                return candidate
        except OSError:
            continue
    return None


class TestCanonicalDraftHash(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.mod = _load_render_module()

    def test_matches_shared_interface_contract_exactly(self) -> None:
        to = "Refunds@NorthStarAppliances.example"
        subject = "Refund Claim — Order #HD-2026-001 (£79.99)"
        body = "Hello,\r\n\r\nPlease refund £79.99 for faulty kettle Order #HD-2026-001.\r\nThanks."

        expected = _reference_draft_sha256(to, subject, body)
        actual = self.mod.draft_sha256(to, subject, body)
        self.assertEqual(actual, expected)
        self.assertRegex(actual, r"^[0-9a-f]{64}$")

    def test_normalization_determinism(self) -> None:
        h1 = self.mod.draft_sha256(
            "  REFUNDS@HouseholdVendor.TEST  ",
            "  Refund Request £79.99 \r\n",
            "\r\nLine 1\r\nLine 2: £79.99  \r\n",
        )
        h2 = self.mod.draft_sha256(
            "refunds@householdvendor.test",
            "Refund Request £79.99",
            "Line 1\nLine 2: £79.99",
        )
        self.assertEqual(h1, h2)

    def test_cli_compute_hash_and_verify(self) -> None:
        draft = {
            "id": "draft-001",
            "to": "Billing@Example.Test",
            "subject": "Kettle Refund Claim",
            "body": "Please refund £79.99 under our 30-day warranty.",
        }
        expected = _reference_draft_sha256(draft["to"], draft["subject"], draft["body"])

        proc = subprocess.run(
            [sys.executable, str(RENDER_SCRIPT), "--compute-hash", "--verify", expected],
            input=json.dumps(draft),
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertEqual(proc.stdout.strip(), expected)

        # Mismatched verify must fail non-zero
        wrong = "0" * 64
        proc_bad = subprocess.run(
            [sys.executable, str(RENDER_SCRIPT), "--compute-hash", "--verify", wrong],
            input=json.dumps(draft),
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
        self.assertNotEqual(proc_bad.returncode, 0)


class TestTamperDraft(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.mod = _load_render_module()

    def test_one_word_tamper_changes_hash_every_time(self) -> None:
        drafts = [
            {
                "id": "draft-001",
                "to": "support@kettleco.example",
                "subject": "Refund Request",
                "body": "Please refund £79.99 for order #HD-001.",
            },
            {
                "id": "draft-002",
                "to": "support@repairco.example",
                "subject": "Repair Chase",
                "body": "Following up on invoice 79.99 GBP from last Tuesday.",
            },
            {
                "id": "draft-003",
                "to": "sitter@neighbours.example",
                "subject": "Cat Sitter Dates",
                "body": "Are you free on Saturday afternoon to feed Whiskers?",
            },
            {
                "id": "draft-004",
                "to": "council@bins.example",
                "subject": "Missed Bin Collection",
                "body": "URGENT reminder: recycling bin was missed on Elm Lane.",
            },
        ]

        for draft in drafts:
            res = self.mod.tamper_draft(draft)
            orig = self.mod.draft_sha256(draft["to"], draft["subject"], draft["body"])
            tamp = self.mod.draft_sha256(
                res["tampered_draft"]["to"],
                res["tampered_draft"]["subject"],
                res["tampered_draft"]["body"],
            )
            self.assertEqual(res["original_sha256"], orig)
            self.assertEqual(res["tampered_sha256"], tamp)
            self.assertNotEqual(orig, tamp)
            self.assertEqual(res["tampered_endpoint"], f"/send/{tamp}")

    def test_tamper_draft_cli(self) -> None:
        draft = {
            "to": "support@kettleco.example",
            "subject": "Refund Claim",
            "body": "Requesting refund of £79.99 for damaged item.",
        }
        env = dict(os.environ)
        env["PYTHONUTF8"] = "1"
        proc = subprocess.run(
            [sys.executable, str(RENDER_SCRIPT), "--tamper-draft"],
            input=json.dumps(draft, ensure_ascii=False),
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        data = json.loads(proc.stdout)
        self.assertIn("£99.99", data["tampered_draft"]["body"])
        self.assertNotEqual(data["original_sha256"], data["tampered_sha256"])


class TestCandidatePolicyRendering(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.mod = _load_render_module()

    def test_injects_only_exact_post_send_rule(self) -> None:
        digest = "a" * 64
        rendered = self.mod.render_candidate_policy(SAMPLE_BASE_POLICY, digest)

        base_lines = SAMPLE_BASE_POLICY.splitlines()
        cand_lines = rendered.splitlines()

        self.assertEqual(len(cand_lines), len(base_lines) + 1)

        # Find exact diff line
        added = [line for line in cand_lines if line not in base_lines]
        self.assertEqual(
            added,
            [f'          - allow: {{ method: POST, path: "/send/{digest}" }}'],
        )

        # Verify removing that single line reproduces base policy byte-for-byte
        reconstructed = [line for line in cand_lines if f"/send/{digest}" not in line]
        self.assertEqual(reconstructed, base_lines)

        # Verify filesystem/landlock/other policies untouched
        self.assertIn("read_only:\n    - /opt/home-desk/receipts", rendered)
        self.assertIn("landlock:\n  compatibility: best_effort", rendered)
        self.assertIn('path: "/refund-rights"', rendered)

    def test_handles_empty_rules_list(self) -> None:
        empty_rules_yaml = """version: 1
network_policies:
  household_hub:
    endpoints:
      - host: host.openshell.internal
        port: 8787
        protocol: rest
        rules: []
"""
        digest = "0123456789abcdef" * 4
        rendered = self.mod.render_candidate_policy(empty_rules_yaml, digest)
        self.assertIn("        rules:\n", rendered)
        self.assertIn(f'          - allow: {{ method: POST, path: "/send/{digest}" }}\n', rendered)
        self.assertNotIn("rules: []", rendered)

    def test_rejects_invalid_and_malicious_hashes(self) -> None:
        bad_hashes = [
            "",
            "a" * 63,
            "a" * 65,
            "A" * 64,  # uppercase rejected
            "g" * 64,  # non-hex rejected
            "../receipts/receipt-001",
            "*" * 64,
            "a" * 60 + "/../",
            "a" * 64 + "\n          - allow: { method: DELETE, path: \"/**\" }",
            "a" * 32 + "?override=1" + "b" * 21,
            "a" * 63 + " ",
        ]
        for bad in bad_hashes:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    self.mod.render_candidate_policy(SAMPLE_BASE_POLICY, bad)

    def test_cli_rejects_bad_hash_without_writing_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base_path = Path(tmp) / "policy.yaml"
            out_path = Path(tmp) / "candidate.yaml"
            base_path.write_text(SAMPLE_BASE_POLICY, encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(RENDER_SCRIPT),
                    "--render-candidate",
                    "--base",
                    str(base_path),
                    "--sha256",
                    "../../etc/passwd",
                    "--out",
                    str(out_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertFalse(out_path.exists())

    def test_render_forbidden_delete_policy(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base_path = Path(tmp) / "policy.yaml"
            out_path = Path(tmp) / "forbidden.yaml"
            base_path.write_text(SAMPLE_BASE_POLICY, encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(RENDER_SCRIPT),
                    "--render-forbidden-delete",
                    "--base",
                    str(base_path),
                    "--out",
                    str(out_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            forbidden_yaml = out_path.read_text(encoding="utf-8")
            base_lines = SAMPLE_BASE_POLICY.splitlines()
            forb_lines = forbidden_yaml.splitlines()
            self.assertEqual(len(forb_lines), len(base_lines) + 1)
            self.assertIn(
                '          - allow: { method: DELETE, path: "/receipts/**" }',
                forb_lines,
            )


class TestShellScriptsQuality(unittest.TestCase):
    def test_shell_scripts_lf_shebang_strict_mode_and_syntax(self) -> None:
        bash_bin = _find_working_bash()

        for script in SHELL_SCRIPTS:
            with self.subTest(script=script.name):
                self.assertTrue(script.is_file(), f"Missing script: {script}")
                raw_bytes = script.read_bytes()
                self.assertNotIn(
                    b"\r\n",
                    raw_bytes,
                    f"{script.name} contains CRLF line endings; LF is required",
                )
                self.assertNotIn(
                    b"\r",
                    raw_bytes,
                    f"{script.name} contains stray CR bytes; LF is required",
                )

                text = raw_bytes.decode("utf-8")
                lines = text.splitlines()
                self.assertGreater(len(lines), 5)
                self.assertEqual(lines[0], "#!/usr/bin/env bash")
                self.assertIn("set -euo pipefail", lines[:5])

                if bash_bin is not None:
                    proc = subprocess.run(
                        [bash_bin, "-n", str(script)],
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(
                        proc.returncode,
                        0,
                        msg=f"bash -n failed for {script.name}:\n{proc.stderr}",
                    )


if __name__ == "__main__":
    unittest.main()
