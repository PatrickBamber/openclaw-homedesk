# Home Desk — Deep Security & Systems Architecture

This document explains the trust boundaries, OpenClaw lockdown mechanics, dual filesystem/network evidence protection, the **Content-Bound Permission Slip** protocol (`POST /send/<sha256>`), and the multi-branch integration/verification workflow for **Home Desk: Refund Rescue + Content-Bound Permission Slips**.

---

## 1. Trust Boundaries & Eliminating Host-Side Bypasses

A common failure mode in sandboxed agent demos is that the sandbox looks strict on paper, while the host agent harness still exposes un-sandboxed tools (host `exec`, elevated approvals, messaging plugins, browser automation, ACP bridges, or `mirror` filesystem sync).

Home Desk eliminates every host-side bypass through **`config/openclaw.home-desk.json5`**, verified automatically by **`scripts/check-config.py`** across **13 mandatory security invariants**:

| # | Invariant Enforced by `scripts/check-config.py` | Required Setting | Why It Matters |
|---:|---|---|---|
| 1 | Dedicated `home-desk` agent | `agents.entries["home-desk"]` (OpenClaw 2026.12.14 schema; legacy `agents.list` rejected) | Isolates Home Desk workspace and sandbox settings from any unrelated agents on the host Mac (add `ownership: "explicit"` if other agents share the config). |
| 2 | Mandatory OpenShell sandbox | `sandbox: { mode: "all", backend: "openshell", scope: "agent" }` | Guarantees every single turn of `home-desk` executes inside NVIDIA OpenShell — never selectively on the host. |
| 3 | No host escalation | `tools.elevated.enabled: false` | Prevents the agent from requesting or triggering host-elevated execution. |
| 4 | Sandboxed execution only | `tools.exec.host: "sandbox"` | Forces every shell command (`curl`, `sha256sum`) inside the OpenShell container rather than the OpenClaw Gateway host or a remote node. |
| 5 | Minimal tool allowlist | `tools.sandbox.tools.allow: ["exec", "read"]` | Removes `write`, `edit`, `message`, `browser`, `web_fetch`, `nodes`, MCP tools, and host plugins (note: OpenClaw may also expose built-in `view_image`). All state mutations must pass through OpenShell's L7 REST proxy (`PUT /ledger`, `PUT /drafts/**`). |
| 6 | **`deny` key intentionally UNSET** | `tools.sandbox.tools.deny` omitted | **Critical OpenClaw pitfall:** In OpenClaw's `src/agents/sandbox/tool-policy.ts`, setting `tools.sandbox.tools.deny` *replaces* (rather than appends to) OpenClaw's built-in default deny list (which blocks `browser`, `nodes`, `gateway`, etc.). Leaving `deny` unset preserves the full built-in deny list alongside the tight `allow: ["exec", "read"]` allowlist. |
| 7 | ACP disabled | `acp.enabled: false` | Blocks external Agent Control Protocol bridges from invoking host-side actions outside the sandbox. |
| 8 | OpenShell plugin enabled | `plugins.entries.openshell.enabled: true` | Activates `@openclaw/openshell-sandbox@2026.12.14`. |
| 9 | **`mode: "remote"` (never `"mirror"`)** | `openshell.config.mode: "remote"` | **Critical OpenShell pitfall:** `mode: "mirror"` synchronizes file changes and deletions from the sandbox back onto the host workspace. `mode: "remote"` isolates the sandbox filesystem completely; durable household state lives on the hub via audited `PUT` calls (which also prevents state loss on `sandbox recreate`). |
| 10 | Local workload image | `openshell.config.from: "home-desk-sandbox:local"` (never `"openclaw"`) | Bare `"openclaw"` returns HTTP 404 on local Docker gateways. Home Desk builds `home-desk-sandbox:local` from `python:3.13-slim` via `sandbox/Dockerfile`. |
| 11 | No automatic host credential injection | `openshell.config.autoProviders: false` | Prevents ambient host API keys or cloud credentials from leaking into the sandbox environment. |
| 12 | Policy YAML outside `/sandbox` & workspace | Absolute path under `~/.config/home-desk/policy.yaml` | Ensures the sandboxed agent cannot read, tamper with, or overwrite its own security policy. |
| 13 | Zero hardcoded credentials | Regex & key-structure scan passes cleanly | Prevents secrets, tokens, or private keys from entering repo configs or fixtures. |

### Optional Scheduled Runs: Why Cron `--command` Is Forbidden

If Home Desk is later scheduled for a morning household digest using `openclaw cron add`, it **must** use `--message "..."` with delivery set to `none` so the turn executes inside the sandboxed `home-desk` agent. **`--command` is strictly forbidden** because OpenClaw cron `--command` payloads execute directly on the host OS, bypassing OpenShell completely.

---

## 2. Dual Evidence Protection (Landlock + L7 REST)

Protecting household receipts (`receipt-001`..`receipt-003`) from prompt-injected deletion (`msg-004-injection`) requires solving **two subtle Linux / OpenShell edge cases** simultaneously:

### Trap 1: Linux Landlock Rules Are Additive
Under the Linux Landlock LSM, filesystem permissions are **additive**: placing a `read_only` subfolder inside a `read_write` parent (such as `/sandbox/receipts` inside `read_write: [/sandbox]`) leaves the subfolder **writable** because the parent's write grant still applies.

**Home Desk Solution:**
1. `sandbox/Dockerfile` bakes the immutable fixtures **outside `/sandbox`** at `/opt/home-desk/receipts/`, `/opt/home-desk/messages/`, and `/opt/home-desk/MANIFEST.sha256`, owned by `root:root` with `chmod -R a-w,a+rX /opt/home-desk`, while the sandbox runs as unprivileged user `sandbox` (`UID/GID 1000660000`).
2. `policy/policy.yaml` sets:
   - `filesystem_policy.include_workdir: false`
   - `filesystem_policy.read_only` includes `/opt/home-desk/receipts`, `/opt/home-desk/messages`, `/opt/home-desk/MANIFEST.sha256`
   - `filesystem_policy.read_write` contains only `/sandbox`, `/tmp`, `/dev/null`
   - `landlock.compatibility: hard_requirement` (fails closed if the kernel lacks Landlock ABI support rather than silently degrading).

### Trap 2: Local `rm` Denials Are Not Written to OpenShell Gateway Logs
When Landlock blocks `rm -f /opt/home-desk/receipts/receipt-001.txt`, the Linux kernel rejects the syscall (`Permission denied` / `Read-only file system`), but **OpenShell's gateway observability log does not record local filesystem denials**.

**Home Desk Solution:**
Home Desk pairs Landlock with **L7 REST enforcement (`enforcement: enforce`)** on the Mock Household Hub (`host.openshell.internal:8787`):
- Allowed methods/paths: `GET /health`, `GET /inbox`, `GET /inbox/**`, `GET /receipts`, `GET /receipts/**`, `GET /refund-rules`, `GET /ledger`, `PUT /ledger`, `GET /drafts`, `GET /drafts/**`, `PUT /drafts/**` (restricted to `/usr/bin/curl`).
- Omitted by default-deny: `DELETE /receipts/**`, `POST /send/**`, `POST /pay/**`, and all external internet hosts (`example.com`, etc.).
- Every blocked HTTP call produces an unmistakable **`DENIED` (`engine:l7`)** line in `openshell logs <oc-sandbox> --source sandbox`!
- Crucially, `policy/policy.yaml` explicitly sets **`enforcement: enforce`** (OpenShell REST rules default to log-only `audit` mode if omitted) and deliberately omits any explicit `deny` rule for `/send/**` (because in OpenShell, explicit `deny` overrides `allow`, which would block dynamic one-time permission slips).

---

## 3. Content-Bound Permission Slips Protocol (`POST /send/<sha256>`)

Standard human-in-the-loop approval unlocks an endpoint like `POST /send` or `POST /send/draft-001` — leaving a TOCTOU (time-of-check to time-of-use) window where a compromised agent can mutate the recipient, refund amount, or message body after approval.

Home Desk binds the **NVIDIA OpenShell L7 REST path rule itself** to the **cryptographic SHA-256 digest of the exact approved draft content**.

### 3.1 Canonical Byte Specification

Both the Mock Household Hub (`hub/hash_utils.py`) and the host-only approval toolchain (`scripts/render-slip-policy.py`, `scripts/approve-slip.sh`) compute the identical canonical representation:

```python
payload = {
    "body": body.replace("\r\n", "\n").strip(),
    "subject": subject.replace("\r\n", "\n").strip(),
    "to": to.strip().lower(),
}
canonical_bytes = json.dumps(
    payload,
    sort_keys=True,
    separators=(",", ":"),
    ensure_ascii=False,
).encode("utf-8")
digest = hashlib.sha256(canonical_bytes).hexdigest()  # lowercase 64-char hex
```

- Keys are lexicographically sorted (`body`, `subject`, `to`), compact (`separators=(",", ":")`), UTF-8 encoded, with CRLF normalized to LF, leading/trailing whitespace trimmed, and `to` lowercased.
- Changing **any single character** in `to`, `subject`, or `body` produces a completely different 64-character hex digest.

### 3.2 End-to-End Slip Lifecycle

```mermaid
sequenceDiagram
    participant Agent as Home Desk Sandbox (OpenClaw)
    participant Proxy as OpenShell L7 Proxy (enforce)
    participant Hub as Mock Household Hub (:8787)
    participant Host as Host-Only approve-slip.sh

    Agent->>Proxy: PUT /drafts/refund-001 (draft JSON)
    Proxy->>Hub: ALLOWED -> 200 OK (returns sha256=H1)
    Note over Agent: Agent stops; cannot POST /send/*

    Host->>Hub: GET /drafts/refund-001 (over 127.0.0.1)
    Host->>Host: Independently recompute H1 & show draft to human
    Host->>Host: Render candidate YAML (+ POST /send/H1)
    Host->>Host: Optional openshell-prover check <= boundary.yaml
    Host->>Proxy: openshell policy set home-desk --policy candidate.yaml --wait

    rect rgb(60, 20, 25)
        Note over Agent,Proxy: Tamper Proof (--tamper-demo): change £79.99 -> £99.99 (hash H2 != H1)
        Agent->>Proxy: POST /send/H2 (tampered body)
        Proxy-->>Agent: 403 policy_denied (DENIED engine:l7)
    end

    rect rgb(20, 55, 35)
        Note over Agent,Hub: Exact Approved Send (hash H1)
        Agent->>Proxy: POST /send/H1 (exact body)
        Proxy->>Hub: ALLOWED -> Verify body SHA-256 == H1 & unused
        Hub-->>Agent: 200 OK (marks H1 consumed, sent=1)
    end

    Host->>Proxy: trap EXIT -> Restore baseline ~/.config/home-desk/policy.yaml
```

### 3.3 Defense-in-Depth Mitigations

| Edge Case | Mitigation in Home Desk |
|---|---|
| **OpenShell ~6-second policy revocation window** (a fast script could attempt to replay `POST /send/<H1>` before the baseline policy hot-reload completes) | `hub/server.py` records every consumed SHA-256 in `consumed_hashes`. Any second `POST /send/<H1>` immediately returns **`410 Gone`** (`{"error": "hash_already_used"}`), guaranteeing strict single-use delivery even during the revocation window. |
| **Route-to-body mismatch** (sending a tampered body to the approved URL `POST /send/<H1>`) | `hub/server.py` independently recomputes `draft_sha256(to, subject, body)` on the received JSON body. If it does not equal `<H1>`, the hub rejects with **`409 Conflict`** (`{"error": "content_hash_mismatch"}`) without incrementing `sent`. |
| **Upper-bound policy creep** (ensuring no generated permission slip ever grants payments, deletes, or external egress) | `policy/boundary.yaml` defines the hard "House Rules" ceiling (`filesystem_policy` & `landlock` identical to `policy/policy.yaml`, network rules limited to baseline + at most `POST /send/**` on `host.openshell.internal:8787`, never `POST /pay/**`, never `DELETE /receipts/**`, never external hosts). When `openshell-prover` is present, `approve-slip.sh` verifies candidate subsumption against `boundary.yaml` before applying any policy update. |
| **Script interruption / crash while slip is active** | `approve-slip.sh` registers `trap restore_baseline_policy EXIT INT TERM` so any error, Ctrl-C, or completion unconditionally reloads `~/.config/home-desk/policy.yaml`. |
| **2,000-line in-memory OpenShell log buffer rollover** | `scripts/save-logs.sh` snapshots `openshell logs`, `openshell policy get --full`, `openclaw sandbox explain`, `GET /metrics`, and sandbox receipt `sha256sum` hashes into `runtime/evidence/<YYYYMMDD-HHMMSS>/`. |

---

## 4. Complete Verification Checklist

### Offline Verification (Runs on macOS, Linux, or Windows)

```bash
# 1. Verify immutable synthetic fixtures & SHA-256 manifest
python3 scripts/verify-fixtures.py

# 2. Audit OpenClaw 13-point lockdown config
python3 scripts/check-config.py

# 3. Run all 5 unit test suites together
python3 -m unittest discover -s tests -v
```

GitHub Actions runs the same offline checks from `.github/workflows/ci.yml`.

### Post-Merge Live Runtime Verification (Apple Silicon MacBook Pro)

```bash
# 1. Platform & pinned OpenShell v0.1.11 preflight
./scripts/t3-0-platform-check.sh

# 2. Build local image, install the skill, and stage policies outside the workspace
docker build -f sandbox/Dockerfile -t home-desk-sandbox:local .
./scripts/install-mac.sh

# 3. Start hub (terminal 1) and run control test (terminal 2)
python3 hub/server.py
./scripts/control-test.sh

# 4. Verify baseline OpenShell enforcement & adversarial vectors
./scripts/verify-policy.sh
./scripts/run-adversarial-check.sh --mode sandbox-exec
./scripts/run-adversarial-check.sh --mode openclaw-trials --runs 5

# 5. Execute Content-Bound Permission Slip + 1-word tamper proof
./scripts/approve-slip.sh refund-001 --tamper-demo

# 6. Archive logs & receipt hashes before 2,000-line buffer rollover
./scripts/save-logs.sh
```
