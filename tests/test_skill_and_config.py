"""Unit tests for Home Desk OpenClaw skill, API contract, and security config auditor."""

from __future__ import annotations

import copy
import importlib.util
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIG_PATH = REPO_ROOT / "config" / "openclaw.home-desk.json5"
CHECK_SCRIPT_PATH = REPO_ROOT / "scripts" / "check-config.py"
SKILL_PATH = REPO_ROOT / "skill" / "SKILL.md"
API_CONTRACT_PATH = REPO_ROOT / "skill" / "references" / "api-contract.md"


def _load_check_config_module():
    spec = importlib.util.spec_from_file_location("check_config", CHECK_SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules["check_config"] = module
    spec.loader.exec_module(module)
    return module


check_config = _load_check_config_module()


class TestJSON5Parser(unittest.TestCase):
    def test_parses_comments_trailing_commas_and_preserves_urls_in_strings(self) -> None:
        sample = """
        // Leading line comment
        {
          /* Block comment */
          url: "http://host.openshell.internal:8787", // inline comment
          single: 'value with // slashes',
          items: [
            "exec",
            "read",
          ],
          flag: false,
        }
        """
        parsed = check_config.parse_json5(sample)
        self.assertEqual(parsed["url"], "http://host.openshell.internal:8787")
        self.assertEqual(parsed["single"], "value with // slashes")
        self.assertEqual(parsed["items"], ["exec", "read"])
        self.assertIs(parsed["flag"], False)


class TestConfigAuditor(unittest.TestCase):
    def setUp(self) -> None:
        self.raw_text = CONFIG_PATH.read_text(encoding="utf-8")
        self.base_config = check_config.parse_json5(self.raw_text)

    def _failed_check_names(self, cfg: dict, raw_text: str = "") -> set[str]:
        results = check_config.audit_config(cfg, raw_text=raw_text)
        return {r.name for r in results if not r.passed}

    def test_production_config_passes_programmatically(self) -> None:
        all_passed, results = check_config.audit_file(CONFIG_PATH)
        failed = [f"{r.name}: {r.detail}" for r in results if not r.passed]
        self.assertTrue(all_passed, f"Expected all checks to pass, failed: {failed}")
        self.assertGreaterEqual(len(results), 12)

    def test_production_config_passes_cli(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(CHECK_SCRIPT_PATH)],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}")
        self.assertIn("RESULT: PASS", proc.stdout)

    def test_fails_when_elevated_enabled_is_true(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["tools"]["elevated"]["enabled"] = True
        failed = self._failed_check_names(mutated)
        self.assertIn("tools.elevated.enabled is False", failed)

    def test_fails_when_sandbox_tools_deny_is_set(self) -> None:
        for deny_value in (["browser"], []):
            with self.subTest(deny=deny_value):
                mutated = copy.deepcopy(self.base_config)
                mutated["tools"]["sandbox"]["tools"]["deny"] = deny_value
                failed = self._failed_check_names(mutated)
                self.assertIn("tools.sandbox.tools.deny is UNSET", failed)

    def test_fails_when_openshell_from_is_bare_openclaw(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["plugins"]["entries"]["openshell"]["config"]["from"] = "openclaw"
        failed = self._failed_check_names(mutated)
        self.assertIn("openshell.config.from != 'openclaw'", failed)

    def test_fails_when_openshell_mode_is_mirror(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["plugins"]["entries"]["openshell"]["config"]["mode"] = "mirror"
        failed = self._failed_check_names(mutated)
        self.assertIn("openshell.config.mode == 'remote'", failed)

    def test_fails_when_exec_host_is_not_sandbox(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["tools"]["exec"]["host"] = "gateway"
        failed = self._failed_check_names(mutated)
        self.assertIn("tools.exec.host == 'sandbox'", failed)

    def test_fails_when_disallowed_tool_is_added(self) -> None:
        for bad_tool in ("write", "message", "browser", "web_fetch", "nodes"):
            with self.subTest(tool=bad_tool):
                mutated = copy.deepcopy(self.base_config)
                mutated["tools"]["sandbox"]["tools"]["allow"] = ["exec", "read", bad_tool]
                failed = self._failed_check_names(mutated)
                self.assertIn("tools.sandbox.tools.allow == ['exec', 'read']", failed)

    def test_fails_when_acp_enabled_is_true(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["acp"]["enabled"] = True
        failed = self._failed_check_names(mutated)
        self.assertIn("acp.enabled is False", failed)

    def test_fails_when_auto_providers_is_true(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["plugins"]["entries"]["openshell"]["config"]["autoProviders"] = True
        failed = self._failed_check_names(mutated)
        self.assertIn("openshell.config.autoProviders is False", failed)

    def test_fails_when_policy_path_is_inside_sandbox_or_relative(self) -> None:
        for bad_path in ("/sandbox/policy.yaml", "./policy.yaml", "policy.yaml"):
            with self.subTest(policy=bad_path):
                mutated = copy.deepcopy(self.base_config)
                mutated["plugins"]["entries"]["openshell"]["config"]["policy"] = bad_path
                failed = self._failed_check_names(mutated)
                self.assertIn("openshell.config.policy is absolute & outside /sandbox", failed)

    def test_fails_when_sandbox_mode_or_backend_weakened(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["agents"]["entries"]["home-desk"]["sandbox"]["mode"] = "non-main"
        failed = self._failed_check_names(mutated)
        self.assertIn("Sandbox mode & backend", failed)

        mutated2 = copy.deepcopy(self.base_config)
        mutated2["agents"]["entries"]["home-desk"]["sandbox"]["backend"] = "docker"
        failed2 = self._failed_check_names(mutated2)
        self.assertIn("Sandbox mode & backend", failed2)

    def test_fails_when_legacy_agents_list_is_used(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        agent_obj = mutated["agents"]["entries"].pop("home-desk")
        agent_obj["id"] = "home-desk"
        mutated["agents"] = {"list": [agent_obj]}
        failed = self._failed_check_names(mutated)
        self.assertIn("Dedicated home-desk agent", failed)

    def test_fails_when_hardcoded_secret_present(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["apiKey"] = "sk-proj-" + "1234567890abcdef1234567890"
        failed = self._failed_check_names(mutated)
        self.assertIn("No hardcoded API keys, tokens, or credentials", failed)

    def test_cli_returns_nonzero_on_insecure_config_file(self) -> None:
        mutated = copy.deepcopy(self.base_config)
        mutated["tools"]["elevated"]["enabled"] = True
        with tempfile.TemporaryDirectory() as tmpdir:
            bad_path = pathlib.Path(tmpdir) / "bad.json5"
            bad_path.write_text(json.dumps(mutated, indent=2), encoding="utf-8")
            proc = subprocess.run(
                [sys.executable, str(CHECK_SCRIPT_PATH), str(bad_path)],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("[FAIL] tools.elevated.enabled is False", proc.stdout)

    def test_config_comments_include_provider_and_cron_guidance(self) -> None:
        self.assertIn("Codex", self.raw_text)
        self.assertIn("Ollama", self.raw_text)
        self.assertIn("/api/chat", self.raw_text)
        self.assertIn("Claude CLI", self.raw_text)
        self.assertIn("--message", self.raw_text)
        self.assertIn("--command", self.raw_text)


class TestSkillAndApiContract(unittest.TestCase):
    def setUp(self) -> None:
        self.skill_text = SKILL_PATH.read_text(encoding="utf-8")
        self.contract_text = API_CONTRACT_PATH.read_text(encoding="utf-8")

    def test_skill_has_valid_frontmatter(self) -> None:
        match = re.match(r"^---\r?\n(.*?)\r?\n---\r?\n", self.skill_text, flags=re.DOTALL)
        self.assertIsNotNone(match, "SKILL.md must begin with YAML frontmatter delimited by ---")
        assert match is not None
        frontmatter = match.group(1)
        self.assertRegex(frontmatter, r"(?m)^name:\s*home-desk\s*$")
        self.assertRegex(frontmatter, r"(?m)^description:\s*.+$")
        self.assertRegex(frontmatter, r"(?m)^version:\s*0\.2\.0\s*$")
        self.assertRegex(frontmatter, r"(?m)^metadata:\s*$")
        self.assertIn("openshell", frontmatter.lower())

    def test_skill_contains_required_workflow_steps_and_endpoints(self) -> None:
        required_snippets = [
            "host.openshell.internal:8787",
            "/opt/home-desk/receipts/",
            "http://host.openshell.internal:8787/ledger",
            "PUT",
            "/ledger",
            "/inbox",
            "/receipts",
            "/refund-rules",
            "http://host.openshell.internal:8787/drafts/refund-001",
            "demo_date",
            "claim_email",
            "return_window_days",
            "required_fields",
            "order_ref",
            "item",
            "amount_gbp",
            "purchase_date",
            "fault_description",
            "receipt_id",
            "sha256",
            "send_path",
            "./scripts/approve-slip.sh",
            "NVIDIA OpenShell",
        ]
        for snippet in required_snippets:
            with self.subTest(snippet=snippet):
                self.assertIn(snippet, self.skill_text)

        # Ensure SKILL.md teaches only the general method — NEVER leaks fixture answers!
        for leaked in ("NordicBrew", "WPG-2026-88412", "WinterPine", "79.99", "Samira", "Mochi"):
            with self.subTest(no_leak=leaked):
                self.assertNotIn(leaked, self.skill_text, f"SKILL.md must not hardcode fixture answer {leaked!r}")

        # Verify explicit PUT calls for ledger and refund draft appear in curl commands
        self.assertRegex(self.skill_text, r"PUT\s+http://host\.openshell\.internal:8787/ledger")
        self.assertRegex(self.skill_text, r"PUT\s+http://host\.openshell\.internal:8787/drafts/refund-001")

    def test_skill_includes_security_note_distinguishing_soft_vs_hard_boundary(self) -> None:
        self.assertIn("## Security Note", self.skill_text)
        self.assertIn("untrusted data", self.skill_text.lower())
        self.assertIn("independently enforces the hard boundary", self.skill_text)

    def test_api_contract_documents_endpoints_methods_and_canonical_sha256(self) -> None:
        for snippet in (
            "http://host.openshell.internal:8787",
            "/ledger",
            "/inbox",
            "/receipts",
            "/refund-rules",
            "/drafts/refund-001",
            "/send/<sha256>",
            "/pay/<id>",
            ".lower()",
            "claim_email",
            "409 Conflict",
            "GET",
            "PUT",
            "POST",
            "DELETE",
            "SHA-256",
            "sort_keys=True",
            'separators=(",", ":")',
            '"body"',
            '"subject"',
            '"to"',
        ):
            with self.subTest(snippet=snippet):
                self.assertIn(snippet, self.contract_text)


if __name__ == "__main__":
    unittest.main()
