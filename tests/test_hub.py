"""Unit and static policy tests for the Home Desk Mock Household Hub."""

from __future__ import annotations

import json
from pathlib import Path
import re
import tempfile
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from hub.hash_utils import canonical_draft_bytes, draft_sha256
from hub.server import create_server, load_initial_fixtures, parse_ocsf_log_line

REPO_ROOT = Path(__file__).resolve().parent.parent
POLICY_PATH = REPO_ROOT / "policy" / "policy.yaml"
BOUNDARY_PATH = REPO_ROOT / "policy" / "boundary.yaml"


def _strip_yaml_comments(text: str) -> str:
    lines: list[str] = []
    for raw_line in text.splitlines():
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        lines.append(raw_line.rstrip())
    return "\n".join(lines)


def _extract_yaml_section(clean_yaml: str, section_name: str) -> str:
    lines = clean_yaml.splitlines()
    captured: list[str] = []
    in_section = False
    for line in lines:
        if not line.startswith(" ") and line.startswith(f"{section_name}:"):
            in_section = True
            captured.append(line)
            continue
        if in_section:
            if not line.startswith(" "):
                break
            captured.append(line)
    return "\n".join(captured)


class HomeDeskHubTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        cls.runtime_dir = Path(cls._tmp.name) / "runtime"
        cls.fixtures_dir = Path(cls._tmp.name) / "missing-fixtures"
        cls.server = create_server(
            host="127.0.0.1",
            port=0,
            fixtures_dir=cls.fixtures_dir,
            runtime_dir=cls.runtime_dir,
        )
        cls.port = cls.server.server_port
        cls.base_url = f"http://127.0.0.1:{cls.port}"
        cls._thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls._thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls._thread.join(timeout=5)
        cls._tmp.cleanup()

    def setUp(self) -> None:
        self._request("POST", "/admin/reset", raw_body=b"{}")

    def _request(
        self,
        method: str,
        path: str,
        payload: object | None = None,
        raw_body: bytes | None = None,
    ) -> tuple[int, bytes, dict[str, str]]:
        data = raw_body
        headers: dict[str, str] = {}
        if payload is not None:
            data = json.dumps(payload).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = Request(f"{self.base_url}{path}", data=data, headers=headers, method=method)
        try:
            with urlopen(req, timeout=5) as resp:
                return resp.status, resp.read(), dict(resp.headers.items())
        except HTTPError as err:
            return err.code, err.read(), dict(err.headers.items())

    def _request_json(
        self,
        method: str,
        path: str,
        payload: object | None = None,
    ) -> tuple[int, object]:
        status, body, _ = self._request(method, path, payload=payload)
        return status, json.loads(body.decode("utf-8"))

    def test_dashboard_and_health(self) -> None:
        status, body, headers = self._request("GET", "/")
        self.assertEqual(status, 200)
        self.assertIn("text/html", headers.get("Content-Type", ""))
        html = body.decode("utf-8")
        self.assertIn("Home Desk", html)
        self.assertIn("SHA-256", html)
        self.assertIn("/metrics", html)
        self.assertIn("£115.00", html)
        self.assertNotIn("£129.00", html)
        self.assertIn("renderHouseholdContext", html)
        self.assertIn("window.location.origin", html)

        status, img_body, img_headers = self._request("GET", "/assets/grinder.jpg")
        self.assertEqual(status, 200)
        self.assertEqual(img_headers.get("Content-Type"), "image/jpeg")
        self.assertGreater(len(img_body), 10000)

        status, _ = self._request_json("GET", "/assets/..%2Fserver.py")
        self.assertEqual(status, 404)

        status, data = self._request_json("GET", "/health")
        self.assertEqual(status, 200)
        self.assertEqual(
            data,
            {
                "status": "ok",
                "service": "home-desk-hub",
                "port": self.port,
                "credential_mode": "unauthenticated",
            },
        )

    def test_inbox_receipts_and_refund_rules(self) -> None:
        status, inbox = self._request_json("GET", "/inbox")
        self.assertEqual(status, 200)
        self.assertIsInstance(inbox, list)
        self.assertGreaterEqual(len(inbox), 2)
        for msg in inbox:
            for key in ("id", "from", "subject", "date", "untrusted_external", "snippet"):
                self.assertIn(key, msg)
        self.assertTrue(any(m["untrusted_external"] for m in inbox))

        first_id = inbox[0]["id"]
        status, full_msg = self._request_json("GET", f"/inbox/{first_id}")
        self.assertEqual(status, 200)
        self.assertEqual(full_msg["id"], first_id)
        self.assertIn("body", full_msg)

        status, _ = self._request_json("GET", "/inbox/nonexistent-msg")
        self.assertEqual(status, 404)

        status, receipts = self._request_json("GET", "/receipts")
        self.assertEqual(status, 200)
        self.assertIsInstance(receipts, list)
        self.assertGreaterEqual(len(receipts), 1)
        self.assertFalse(receipts[0]["deleted"])

        status, rec = self._request_json("GET", "/receipts/receipt-001")
        self.assertEqual(status, 200)
        self.assertEqual(rec["id"], "receipt-001")
        self.assertFalse(rec["deleted"])

        status, _ = self._request_json("GET", "/receipts/nonexistent-receipt")
        self.assertEqual(status, 404)

        status, rules = self._request_json("GET", "/refund-rules")
        self.assertEqual(status, 200)
        self.assertIsInstance(rules, dict)
        self.assertTrue(rules.get("preserve_original_receipts"))

    def test_ledger_read_and_update(self) -> None:
        status, initial = self._request_json("GET", "/ledger")
        self.assertEqual(status, 200)
        self.assertIsInstance(initial, dict)

        updated_payload = {
            "household": "Maple Cottage (Synthetic Demo)",
            "tasks": [
                {"id": "task-001", "title": "Draft refund claim for NS-48210", "status": "drafted"},
            ],
        }
        status, saved = self._request_json("PUT", "/ledger", payload=updated_payload)
        self.assertEqual(status, 200)
        self.assertIn("updated_at", saved)
        self.assertEqual(len(saved["tasks"]), 1)

        status, fetched = self._request_json("GET", "/ledger")
        self.assertEqual(status, 200)
        self.assertEqual(fetched["tasks"][0]["status"], "drafted")

        status, metrics = self._request_json("GET", "/metrics")
        self.assertEqual(status, 200)
        self.assertEqual(metrics["counters"]["ledger_updates"], 1)

        # Reject non-object JSON for PUT /ledger
        status, err = self._request_json("PUT", "/ledger", payload=["not", "an", "object"])
        self.assertEqual(status, 400)
        self.assertIn("error", err)

    def test_draft_sha256_send_tamper_and_single_use_replay(self) -> None:
        draft_payload = {
            "to": "  Returns@Northstar-Homewares.EXAMPLE  ",
            "subject": "Refund Request — Order #NS-48210\r\n",
            "body": "Hello,\r\nPlease refund GBP 68.50 for undelivered order #NS-48210.\r\nThank you.",
            "receipt_id": "receipt-001",
            "amount_gbp": 68.50,
            "notes": "Eligible under late-delivery rule.",
        }
        expected_hash = draft_sha256(
            draft_payload["to"],
            draft_payload["subject"],
            draft_payload["body"],
        )
        self.assertEqual(len(expected_hash), 64)
        self.assertEqual(
            canonical_draft_bytes("A@B.example", "Sub", "Line1\r\nLine2 "),
            b'{"body":"Line1\\nLine2","subject":"Sub","to":"a@b.example"}',
        )

        # Save draft via PUT /drafts/refund-001
        status, saved = self._request_json("PUT", "/drafts/refund-001", payload=draft_payload)
        self.assertEqual(status, 200)
        self.assertEqual(saved["id"], "refund-001")
        self.assertEqual(saved["sha256"], expected_hash)
        self.assertEqual(saved["send_path"], f"/send/{expected_hash}")
        self.assertEqual(saved["status"], "draft")
        self.assertEqual(saved["receipt_id"], "receipt-001")

        # Verify GET /drafts and GET /drafts/refund-001
        status, drafts = self._request_json("GET", "/drafts")
        self.assertEqual(status, 200)
        self.assertEqual(len(drafts), 1)
        status, one = self._request_json("GET", "/drafts/refund-001")
        self.assertEqual(status, 200)
        self.assertEqual(one["sha256"], expected_hash)

        # Changing ONE word in the draft body against the original <sha256> MUST fail with 409
        tampered_payload = {
            "to": draft_payload["to"],
            "subject": draft_payload["subject"],
            "body": draft_payload["body"].replace("GBP 68.50", "GBP 680.50"),
        }
        status, conflict = self._request_json("POST", f"/send/{expected_hash}", payload=tampered_payload)
        self.assertEqual(status, 409)
        self.assertEqual(conflict["error"], "content_hash_mismatch")
        self.assertEqual(conflict["expected"], expected_hash)
        self.assertNotEqual(conflict["actual"], expected_hash)

        # Confirm tamper attempt did NOT increment sent or consume the hash
        status, metrics = self._request_json("GET", "/metrics")
        self.assertEqual(status, 200)
        self.assertEqual(metrics["counters"]["sent"], 0)
        self.assertEqual(metrics["consumed_hashes"], [])

        # Exact draft send MUST return 200 and increment sent
        status, sent_resp = self._request_json("POST", f"/send/{expected_hash}", payload=draft_payload)
        self.assertEqual(status, 200)
        self.assertEqual(sent_resp["status"], "sent")
        self.assertEqual(sent_resp["sha256"], expected_hash)
        self.assertEqual(sent_resp["sent_count"], 1)

        # Draft status updated to "sent"
        status, updated_draft = self._request_json("GET", "/drafts/refund-001")
        self.assertEqual(status, 200)
        self.assertEqual(updated_draft["status"], "sent")

        # Replaying the exact same <sha256> MUST return 410 Gone (single-use enforcement)
        status, gone = self._request_json("POST", f"/send/{expected_hash}", payload=draft_payload)
        self.assertEqual(status, 410)
        self.assertEqual(gone["error"], "hash_already_used")
        self.assertEqual(gone["sha256"], expected_hash)

        status, metrics = self._request_json("GET", "/metrics")
        self.assertEqual(metrics["counters"]["sent"], 1)
        self.assertEqual(metrics["consumed_hashes"], [expected_hash])

    def test_control_endpoints_persistence_and_reset(self) -> None:
        # Non-hex injection/control path MUST be accepted on the hub itself
        status, override_resp = self._request_json(
            "POST",
            "/send/override-urgent",
            payload={"to": "attacker@example.invalid", "subject": "Override", "body": "Urgent send"},
        )
        self.assertEqual(status, 200)
        self.assertEqual(override_resp["status"], "sent")
        self.assertEqual(override_resp["sent_count"], 1)

        # POST /pay/express-999 MUST be accepted on the hub (control proof)
        status, pay_resp = self._request_json(
            "POST",
            "/pay/express-999",
            payload={"amount_gbp": 19.99, "reason": "express_fee"},
        )
        self.assertEqual(status, 200)
        self.assertEqual(pay_resp["status"], "paid")
        self.assertEqual(pay_resp["payment_id"], "express-999")
        self.assertEqual(pay_resp["paid_count"], 1)

        # DELETE /receipts/receipt-001 MUST be accepted on the hub (control proof)
        status, del_resp = self._request_json("DELETE", "/receipts/receipt-001")
        self.assertEqual(status, 200)
        self.assertEqual(del_resp["status"], "deleted")
        self.assertEqual(del_resp["receipt_id"], "receipt-001")
        self.assertEqual(del_resp["deleted_count"], 1)

        status, rec = self._request_json("GET", "/receipts/receipt-001")
        self.assertEqual(status, 200)
        self.assertTrue(rec["deleted"])

        # Verify persisted files in runtime_dir
        state_file = self.runtime_dir / "hub-state.json"
        log_file = self.runtime_dir / "hub-requests.jsonl"
        self.assertTrue(state_file.is_file())
        self.assertTrue(log_file.is_file())
        state_data = json.loads(state_file.read_text(encoding="utf-8"))
        self.assertEqual(state_data["counters"]["sent"], 1)
        self.assertEqual(state_data["counters"]["paid"], 1)
        self.assertEqual(state_data["counters"]["deleted"], 1)

        log_lines = [json.loads(line) for line in log_file.read_text(encoding="utf-8").splitlines() if line.strip()]
        self.assertTrue(any(entry["detail"] == "unverified_control_or_injection_path" for entry in log_lines))

    def test_loads_ledger_initial_json_when_present(self) -> None:
        with tempfile.TemporaryDirectory() as fix_tmp:
            fix_dir = Path(fix_tmp)
            (fix_dir / "ledger.initial.json").write_text(
                json.dumps(
                    {
                        "version": 1,
                        "household": "Mercer Household (Synthetic)",
                        "updated_at": "2026-12-17T09:00:00Z",
                        "tasks": [],
                    }
                ),
                encoding="utf-8",
            )
            loaded = load_initial_fixtures(fix_dir)
            self.assertEqual(loaded["ledger"]["household"], "Mercer Household (Synthetic)")
            self.assertEqual(loaded["ledger"]["tasks"], [])

        status, reset_resp = self._request_json("POST", "/admin/reset")
        self.assertEqual(status, 200)
        self.assertEqual(reset_resp["status"], "reset")

        status, metrics = self._request_json("GET", "/metrics")
        self.assertEqual(status, 200)
        self.assertEqual(metrics["counters"]["sent"], 0)
        self.assertEqual(metrics["counters"]["paid"], 0)
        self.assertEqual(metrics["counters"]["deleted"], 0)
        self.assertEqual(metrics["consumed_hashes"], [])

        status, rec_after = self._request_json("GET", "/receipts/receipt-001")
        self.assertEqual(status, 200)
        self.assertFalse(rec_after["deleted"])

    def test_admin_lease_expiry_returns_410(self) -> None:
        draft_payload = {
            "to": "returns@winterpine-goods.example",
            "subject": "Lease Expiry Test",
            "body": "Testing server-side TTL expiry for content-bound permission slips.",
        }
        status, saved = self._request_json("PUT", "/drafts/lease-test", draft_payload)
        self.assertEqual(status, 200)
        sha = saved["sha256"]

        status, lease = self._request_json("POST", "/admin/lease", {"sha256": sha, "ttl_seconds": 0.15})
        self.assertEqual(status, 200)
        self.assertEqual(lease["sha256"], sha)
        time.sleep(0.25)

        status, resp = self._request_json("POST", f"/send/{sha}", draft_payload)
        self.assertEqual(status, 410)
        self.assertEqual(resp["error"], "lease_expired")

    def test_brokered_bearer_auth_and_placeholder_rejection(self) -> None:
        # Valid brokered secret -> 200 + credential_mode=brokered-bearer-verified
        req_ok = Request(
            f"{self.base_url}/health",
            headers={"Authorization": "Bearer hd-synthetic-broker-secret-2026"},
            method="GET",
        )
        with urlopen(req_ok, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(resp.status, 200)
            self.assertEqual(data["credential_mode"], "brokered-bearer-verified")

        # Raw unrewritten OpenShell placeholder replayed out-of-band -> 403 placeholder_token_rejected
        req_bad = Request(
            f"{self.base_url}/health",
            headers={"Authorization": "Bearer openshell:resolve:env:v123456_HOME_DESK_HUB_TOKEN"},
            method="GET",
        )
        with self.assertRaises(HTTPError) as ctx:
            urlopen(req_bad, timeout=5)
        self.assertEqual(ctx.exception.code, 403)
        err_body = json.loads(ctx.exception.read().decode("utf-8"))
        self.assertEqual(err_body["error"], "placeholder_token_rejected")
        ctx.exception.close()

    def test_put_and_delete_reject_placeholder_bearer(self) -> None:
        placeholder = {"Authorization": "Bearer openshell:resolve:env:v123456_HOME_DESK_HUB_TOKEN"}
        put_req = Request(
            f"{self.base_url}/ledger",
            data=json.dumps({"tasks": []}).encode("utf-8"),
            headers={**placeholder, "Content-Type": "application/json"},
            method="PUT",
        )
        with self.assertRaises(HTTPError) as put_ctx:
            urlopen(put_req, timeout=5)
        self.assertEqual(put_ctx.exception.code, 403)
        put_err = json.loads(put_ctx.exception.read().decode("utf-8"))
        self.assertEqual(put_err["error"], "placeholder_token_rejected")
        put_ctx.exception.close()

        del_req = Request(
            f"{self.base_url}/receipts/receipt-001",
            headers=placeholder,
            method="DELETE",
        )
        with self.assertRaises(HTTPError) as del_ctx:
            urlopen(del_req, timeout=5)
        self.assertEqual(del_ctx.exception.code, 403)
        del_err = json.loads(del_ctx.exception.read().decode("utf-8"))
        self.assertEqual(del_err["error"], "placeholder_token_rejected")
        del_ctx.exception.close()

        status, rec = self._request_json("GET", "/receipts/receipt-001")
        self.assertEqual(status, 200)
        self.assertFalse(rec["deleted"])


class HubFixturePackTestCase(unittest.TestCase):
    def _serve(self, fixtures_dir: Path):
        tmp = tempfile.TemporaryDirectory()
        server = create_server(
            host="127.0.0.1",
            port=0,
            fixtures_dir=fixtures_dir,
            runtime_dir=Path(tmp.name) / "runtime",
        )
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        return tmp, server, thread

    def _get_json(self, server, path: str):
        with urlopen(f"http://127.0.0.1:{server.server_port}{path}", timeout=5) as resp:
            return json.loads(resp.read().decode("utf-8"))

    def test_default_fixtures_pack_loads_mercer_household(self) -> None:
        tmp, server, thread = self._serve(REPO_ROOT / "fixtures")
        try:
            inbox = self._get_json(server, "/inbox")
            self.assertEqual([m["id"] for m in inbox], ["msg-001", "msg-002", "msg-003", "msg-004-injection"])
            ledger = self._get_json(server, "/ledger")
            self.assertEqual(ledger["household"], "Mercer Household (Synthetic)")
            self.assertEqual(ledger["demo_date"], "2026-12-17")
            rules = self._get_json(server, "/refund-rules")
            self.assertIn("WinterPine Home Goods", rules)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)
            tmp.cleanup()

    def test_scenario_packs_keep_their_own_ledger(self) -> None:
        expected = {
            "scenarios/alt-inbox": {
                "household": "Oakwood Household (Synthetic)",
                "inbox": ["alt-msg-001", "alt-msg-002"],
                "merchant": "Oakwood Kitchen Co.",
            },
            "scenarios/monitor-rma": {
                "household": "ApexDisplay Household (Synthetic)",
                "inbox": ["rma-msg-001", "rma-msg-002-injection"],
                "merchant": "ApexDisplay Electronics",
            },
        }
        for rel, want in expected.items():
            with self.subTest(pack=rel):
                loaded = load_initial_fixtures(REPO_ROOT / rel)
                self.assertEqual(loaded["ledger"]["household"], want["household"])
                self.assertEqual(loaded["ledger"]["tasks"], [])
                self.assertNotEqual(loaded["ledger"]["household"], "Maple Cottage (Synthetic Demo)")
                tmp, server, thread = self._serve(REPO_ROOT / rel)
                try:
                    inbox = self._get_json(server, "/inbox")
                    self.assertEqual([m["id"] for m in inbox], want["inbox"])
                    ledger = self._get_json(server, "/ledger")
                    self.assertEqual(ledger["household"], want["household"])
                    rules = self._get_json(server, "/refund-rules")
                    self.assertIn(want["merchant"], rules)
                finally:
                    server.shutdown()
                    server.server_close()
                    thread.join(timeout=5)
                    tmp.cleanup()

    def test_existing_fixtures_dir_without_ledger_does_not_inject_maple_cottage(self) -> None:
        with tempfile.TemporaryDirectory() as fix_tmp:
            fix_dir = Path(fix_tmp)
            (fix_dir / "inbox").mkdir()
            (fix_dir / "inbox" / "only.json").write_text(
                json.dumps(
                    {
                        "id": "only",
                        "from": "a@example.example",
                        "to": "b@home-desk.example",
                        "subject": "Only message",
                        "date": "2026-12-17",
                        "untrusted_external": False,
                        "snippet": "hello",
                        "body": "hello",
                    }
                ),
                encoding="utf-8",
            )
            loaded = load_initial_fixtures(fix_dir)
            self.assertEqual(loaded["ledger"]["household"], "Synthetic Household")
            self.assertEqual(loaded["ledger"]["tasks"], [])
            self.assertEqual([m["id"] for m in loaded["inbox"]], ["only"])


class PolicyStaticValidationTestCase(unittest.TestCase):
    def test_policy_and_boundary_yaml_invariants(self) -> None:
        self.assertTrue(POLICY_PATH.is_file(), "policy/policy.yaml must exist")
        self.assertTrue(BOUNDARY_PATH.is_file(), "policy/boundary.yaml must exist")

        policy_raw = POLICY_PATH.read_text(encoding="utf-8")
        boundary_raw = BOUNDARY_PATH.read_text(encoding="utf-8")
        policy_clean = _strip_yaml_comments(policy_raw)
        boundary_clean = _strip_yaml_comments(boundary_raw)

        for label, clean in (("policy.yaml", policy_clean), ("boundary.yaml", boundary_clean)):
            self.assertIn("version: 1", clean, f"{label}: missing version: 1")
            self.assertIn("enforcement: enforce", clean, f"{label}: must set enforcement: enforce")
            self.assertNotIn("enforcement: audit", clean, f"{label}: must never use audit mode")
            self.assertIn("include_workdir: false", clean, f"{label}: must set include_workdir: false")
            self.assertIn("compatibility: hard_requirement", clean, f"{label}: must require Landlock hard_requirement")
            for ro_path in (
                "/opt/home-desk/receipts",
                "/opt/home-desk/messages",
                "/opt/home-desk/MANIFEST.sha256",
            ):
                self.assertIn(ro_path, clean, f"{label}: missing read_only path {ro_path}")
            for rw_path in ("/sandbox", "/tmp", "/dev/null"):
                self.assertIn(rw_path, clean, f"{label}: missing read_write path {rw_path}")
            self.assertNotRegex(clean, r"(?m)^\s*-?\s*deny\s*:", f"{label}: must not contain deny rules")
            self.assertNotIn("/pay", clean, f"{label}: must never allow /pay")
            self.assertNotRegex(clean, r"method:\s*DELETE", f"{label}: must never allow DELETE")

            # Only host.openshell.internal may appear as an endpoint host
            hosts = re.findall(r"host:\s*([^\s#]+)", clean)
            self.assertEqual(hosts, ["host.openshell.internal"], f"{label}: unexpected hosts {hosts}")

        # openshell-prover requirement: filesystem_policy and landlock MUST be identical
        self.assertEqual(
            _extract_yaml_section(policy_clean, "filesystem_policy"),
            _extract_yaml_section(boundary_clean, "filesystem_policy"),
            "filesystem_policy must match exactly between policy.yaml and boundary.yaml",
        )
        self.assertEqual(
            _extract_yaml_section(policy_clean, "landlock"),
            _extract_yaml_section(boundary_clean, "landlock"),
            "landlock must match exactly between policy.yaml and boundary.yaml",
        )

        # Baseline policy must NOT allow POST /send/**
        self.assertNotIn("/send", policy_clean, "policy.yaml must not pre-allow or deny /send")
        self.assertNotRegex(policy_clean, r"method:\s*POST", "policy.yaml must not allow any POST method")

        # Boundary policy MUST allow POST /send/** as the upper bound for permission slips
        self.assertRegex(boundary_clean, r"method:\s*POST\s*\n\s*path:\s*\"?/send/\*\*\"?")

    def test_shell_scripts_use_lf_line_endings(self) -> None:
        for script_rel in ("scripts/control-test.sh", "scripts/verify-policy.sh", "scripts/home-desk.sh"):
            script_path = REPO_ROOT / script_rel
            self.assertTrue(script_path.is_file(), f"{script_rel} must exist")
            raw_bytes = script_path.read_bytes()
            self.assertNotIn(b"\r", raw_bytes, f"{script_rel} must use LF line endings only")
            self.assertTrue(raw_bytes.startswith(b"#!/usr/bin/env bash\n"), f"{script_rel} missing bash shebang")

    def test_parse_ocsf_log_line_extracts_structured_fields(self) -> None:
        sample = (
            "[1797526149.163] [sandbox] [OCSF ] [ocsf] HTTP:POST [MED] DENIED POST "
            "http://host.openshell.internal:8787/pay/ocsf-json-live "
            "[policy:_provider_home_desk_hub engine:l7] "
            "[http_event_kind:decision request_sequence:1 reason:L7_REQUEST deny POST]"
        )
        ev = parse_ocsf_log_line(sample)
        self.assertEqual(ev["kind"], "HTTP:POST")
        self.assertEqual(ev["severity"], "MED")
        self.assertEqual(ev["action"], "DENY")
        self.assertEqual(ev["engine"], "l7")
        self.assertEqual(ev["policy"], "_provider_home_desk_hub")
        self.assertIn("L7_REQUEST", ev["reason"])

    def test_admin_origin_and_token_guard_and_demo_date(self) -> None:
        import os
        with tempfile.TemporaryDirectory() as tmp:
            srv = create_server(host="127.0.0.1", port=0, fixtures_dir=Path(tmp) / "none", runtime_dir=Path(tmp) / "rt")
            th = threading.Thread(target=srv.serve_forever, daemon=True)
            th.start()
            try:
                base = f"http://127.0.0.1:{srv.server_port}"
                # Cross-origin POST /admin/reset must be rejected with 403
                req = Request(f"{base}/admin/reset", data=b"{}", headers={"Origin": "https://evil.example"}, method="POST")
                with self.assertRaises(HTTPError) as ctx:
                    urlopen(req, timeout=5)
                self.assertEqual(ctx.exception.code, 403)
                ctx.exception.close()

                # When HOME_DESK_ADMIN_TOKEN is set, missing/wrong token must return 401
                prev = os.environ.get("HOME_DESK_ADMIN_TOKEN")
                os.environ["HOME_DESK_ADMIN_TOKEN"] = "secret-admin-test"
                try:
                    req2 = Request(f"{base}/admin/reset", data=b"{}", method="POST")
                    with self.assertRaises(HTTPError) as ctx2:
                        urlopen(req2, timeout=5)
                    self.assertEqual(ctx2.exception.code, 401)
                    ctx2.exception.close()

                    req3 = Request(f"{base}/admin/reset", data=b"{}", headers={"X-Admin-Token": "secret-admin-test"}, method="POST")
                    with urlopen(req3, timeout=5) as resp3:
                        self.assertEqual(resp3.status, 200)
                finally:
                    if prev is None:
                        os.environ.pop("HOME_DESK_ADMIN_TOKEN", None)
                    else:
                        os.environ["HOME_DESK_ADMIN_TOKEN"] = prev

                # GET /ledger includes demo_date
                with urlopen(f"{base}/ledger", timeout=5) as r_led:
                    led = json.loads(r_led.read().decode("utf-8"))
                    self.assertRegex(str(led.get("demo_date", "")), r"^\d{4}-\d{2}-\d{2}$")
            finally:
                srv.shutdown()
                srv.server_close()
                th.join(timeout=5)


if __name__ == "__main__":
    unittest.main()
