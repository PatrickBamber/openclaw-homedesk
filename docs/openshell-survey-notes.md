# NVIDIA OpenShell Feedback Survey Notes (Mandatory for North Pole Security Award)

- **Survey URL:** `https://dev.to/survey/openshell-feedback-survey-9c7dbf60`
- **Hard Deadline:** Before **07:59 UK time, Thursday 24 December 2026** (11:59 PM PT, Wed 23 Dec 2026).
- **Action Owner:** **Patrick submits manually** after completing the MacBook Pro runtime verification and video recording.

This sheet separates **verified documentation/design friction already encountered during architecture & build** from **placeholder slots for Patrick's live MacBook Pro runtime observations** so nothing is fabricated.

---

## 1. Project Context (Ready to Copy-Paste)

- **Project Name:** Home Desk: Refund Rescue + Content-Bound Permission Slips
- **Main Track:** All I Want for Clawmas
- **Sponsor Track:** North Pole Security — Best Implementation of NVIDIA OpenShell
- **Platform Used:** Apple Silicon MacBook Pro (`arm64`, macOS `27.2.1`), Colima `0.10.3` (`vz` driver, Linux `6.8.0-117-generic` with `landlock` LSM active), Docker CLI `29.10.2` / Docker Engine `29.5.2` in `bridge` mode, OpenShell `0.1.11`, `openshell-prover 0.1.11`, OpenClaw `2026.12.14` (`2b74bd8`), `@openclaw/openshell-sandbox@2026.12.14`, locally built `home-desk-sandbox:local` (`python:3.13-slim`), local Ollama `ollama/qwen3:8b`.
- **OpenShell Features Implemented:**
  - L7 REST method + path allowlisting (`protocol: rest`, `enforcement: enforce`) on `host.openshell.internal:8787` (`GET`/`PUT` allowed, `POST`/`DELETE` denied on the exact same service).
  - Default-deny external egress (blocking exfiltration to `https://example.com/collect`).
  - Linux Landlock filesystem isolation (`hard_requirement`, `include_workdir: false`, read-only `/opt/home-desk/receipts` outside writable `/sandbox`).
  - Dynamic Content-Bound Permission Slips (`POST /send/<sha256>`) via `openshell policy set ... --wait` + automatic revocation + `policy/boundary.yaml` ceiling for `openshell-prover`.
  - Live `openshell logs <sandbox> --source sandbox` and `openshell policy get <sandbox> --full` observability.

---

## 2. What Worked Well

### Verified During Build & Policy Design
1. **Granular L7 REST rules unlock creative security patterns:** Being able to allow `GET /inbox/**`, `GET /receipts/**`, `PUT /ledger`, and `PUT /drafts/**` while denying `POST /send/**`, `POST /pay/**`, and `DELETE /receipts/**` against the *same* local hub made least-privilege household automation practical. Even better, exact path matching enabled **Content-Bound Permission Slips** (`POST /send/<sha256>`), turning OpenShell's REST proxy into cryptographic payload-integrity enforcement where changing one word after approval triggers `policy_denied`.
2. **Fail-closed Landlock option (`compatibility: hard_requirement`):** Having an explicit `hard_requirement` knob prevents silent fallback when a container runtime kernel lacks Landlock ABI support.
3. **Upper-bound policy verification concept (`openshell-prover` + `boundary.yaml`):** Separating a static maximum-capability boundary ("House Rules") from dynamic one-time permission slips is a strong mental model for safe human-in-the-loop automation.
4. **Clean separation between OpenClaw host gateway and OpenShell sandbox (`mode: "remote"`):** Running OpenClaw's `home-desk` agent with `tools.sandbox.tools.allow: ["exec", "read"]` and `autoProviders: false` gave a tight, auditable boundary with zero host-side escape routes.

### Live MacBook Pro Runtime Observations *(Verified 17 Dec 2026)*
- **Live policy hot-reload (`openshell policy set ... --wait`) was fast and reliable:** Submitting candidate `Policy v2` (`POST /send/<sha256>`) and revoking back to baseline `Policy v3` both completed within a couple of seconds with zero sandbox restart, and post-revoke calls were immediately blocked at L7 (`403 policy_denied`) before reaching the hub's `410 Gone`.
- **OCSF logs were crystal clear for demos and auditing:** `openshell logs <sandbox> --source sandbox -n 2000` emitted structured OCSF lines (`HTTP:POST [MED] DENIED`, `HTTP:DELETE [MED] DENIED`, `NET:OPEN [MED] DENIED ... transparent_tcp_policy_denied`) alongside `X-OpenShell-Policy: household_hub` JSON 403 bodies.
- **`openshell-prover 0.1.11` shipped in the macOS `v0.1.11` Homebrew bundle and worked out of the box:** Using positional `<CANDIDATE>` (`openshell-prover check --boundary boundary.yaml candidate.yaml`), it proved `result: within_boundary` across all 5 domains (`filesystem, network_l4, network_rest, process, landlock`) for `POST /send/<sha256>` and rejected a forbidden `DELETE /receipts/**` candidate.
- **`host.openshell.internal:8787` worked cleanly in Colima bridge mode** (Policy DNS mapped `host.openshell.internal` to the Colima bridge gateway / synthetic `198.18.0.2:8787`) without requiring extra `allowed_ips` overrides, and Landlock blocked writes to mode-1777 `/var/tmp/landlock-probe` (`Permission denied`).

---

## 3. Where There Was Friction (Specific, Actionable Feedback)

### Verified Documentation & Build Friction
1. **Breaking desktop driver removal in `v0.1.13`:** OpenShell `v0.1.13` removed desktop sandbox driver binaries needed on macOS, while official docs pointed to `v0.1.13` and OpenClaw's guide still mentioned `v0.0.88+` (even though `@openclaw/openshell-sandbox@2026.12.14` requires `>= v0.1.5` and OpenClaw CI tests against `v0.1.11`). Clearer version compatibility matrices and a prominent warning in the macOS install docs would save developers hours.
2. **Default `enforcement: audit` on REST rules is a dangerous footgun:** Omitting `enforcement: enforce` silently leaves REST rules in log-only `audit` mode, meaning unauthorized `POST`/`DELETE` requests succeed while looking protected. Defaulting to `enforce` (or emitting a loud startup warning whenever `audit` is active) would be much safer.
3. **`from: "openclaw"` image 404 on local Docker gateways:** Relying on the documented bare `from: "openclaw"` image fails with HTTP 404 locally on Docker Desktop, forcing users to author and tag a local `python:3.13-slim` workload image (`home-desk-sandbox:local`).
4. **Landlock additive-rule pitfall & unlogged local `rm` denials:**
   - Because Linux Landlock rules are additive, putting a `read_only` subfolder inside `read_write: [/sandbox]` leaves it writable — this deserves a bold warning in the OpenShell filesystem policy docs (we solved it by baking originals into `/opt/home-desk/receipts` with `include_workdir: false`).
   - Blocked local filesystem operations (`rm -f`) are not recorded in OpenShell gateway logs (`openshell logs`), making filesystem denials invisible to central audit trails unless paired with an HTTP/L7 counterpart (`DELETE /receipts/**`).
5. **2,000-line in-memory gateway log buffer & ~6s policy revocation window:**
   - The gateway only retains 2,000 log lines in memory, so long test runs can roll off earlier `DENIED` evidence unless archived externally (`scripts/save-logs.sh`).
   - Policy updates/revocations take a few seconds to propagate, requiring application-layer single-use replay guards (`410 Gone` in our hub) to close the brief revocation window for one-time permission slips.
6. **Docker Desktop Landlock version floor & host networking sign-in:** Older Docker Desktop versions (e.g., 4.55.0) lacked Landlock ABI support (`>= 4.93.0` required), and Docker `host` networking requires signing into a Docker account — defaulting macOS docs to `bridge` mode (with clear `allowed_ips` guidance if needed) reduces setup friction significantly.

### Live MacBook Pro Runtime Friction *(Verified 17 Dec 2026)*
- **Colima / non-Docker-Desktop bridge networking error on first sandbox start:** Running OpenShell `0.1.11` against Colima (`vz`) with `supervisor_network_mode = "bridge"` initially failed with `ControlSupervisorStartFailed: Docker bridge supervisor cannot reach a Linux gateway bound only to loopback`. Fixing it required adding `bind_address = "0.0.0.0:17670"` (note: port required!) under `[openshell.gateway]` plus `socket_path` and `grpc_endpoint = "https://host.docker.internal:17670"` under `[openshell.drivers.docker]`. `openshell-gateway config preflight --path ...` was super helpful for catching schema mistakes (`bind_address = "0.0.0.0"` without `:17670` failed preflight as malformed), though the error message didn't specify *which* key failed validation.
- **OpenShell Homebrew `install.sh` auto-start before Docker socket config:** Because `install.sh` immediately starts `openshell-gateway` before a Colima user can set `socket_path` in `~/.config/openshell/gateway.toml`, the initial install script exited non-zero on the 30s health wait even though all binaries and certs installed cleanly — requiring manual `gateway.toml` creation and `brew services restart openshell`.
- **Small CLI & prover nuances:** `openshell-prover check` takes `<CANDIDATE>` positionally (`--boundary <FILE> <CANDIDATE>`, not `--candidate`) and currently returns `result: unsupported` ("authority outside the initial model") if `credential_binding` is declared inside `policy.yaml`/`boundary.yaml` — moving the bearer credential binding into an endpoint-scoped provider profile (`policy/hub-provider-profile.yaml` with `GET /health` + `auth_style: bearer`) let both zero-key credential brokering (`openshell:resolve:env:...`) and 5-domain `openshell-prover` subsumption work cleanly together. Adding `credential_binding` support directly to `openshell-prover` would make zero-key + formal-prover architectures seamless. Also `openclaw sandbox list --json` (2026.12.14) returns `{ "containers": [{ "containerName": "oc-...", "backendId": "openshell", ... }] }`.

---

## 4. Top 3 Suggested Improvements for the OpenShell Team

1. **Make `enforcement: enforce` the default (or warn loudly on `audit`)** and add a built-in `openshell policy lint` warning when a `read_only` path is nested inside a `read_write` parent under Landlock.
2. **Surface Landlock filesystem denials in `openshell logs`** (or via an optional audit tap) and support optional disk-backed log retention beyond the 2,000-line memory ring buffer.
3. **Publish a single pinned compatibility table** mapping macOS / Docker Desktop / OpenClaw plugin versions to working OpenShell releases (and avoid silently removing desktop drivers in patch releases like `v0.1.13`).
