#!/usr/bin/env bash
set -euo pipefail

# Home Desk — T3-0 MacBook Pro Platform Verification Script
# Covers T3-0 Steps 1-6:
#   1. Host arch (arm64), macOS version, Node.js, OpenClaw (pinned 2026.12.14)
#   2. Docker Desktop version & daemon health
#   3. OpenShell CLI (pinned 0.1.11; fallback 0.1.12; HARD REFUSE 0.1.13 & unknown),
#      openshell-prover, Homebrew service, gateway status, sandbox create help
#   4. Standalone OpenShell smoke test (demo-check using home-desk-sandbox:local)
#   5. OpenClaw OpenShell plugin (@openclaw/openshell-sandbox@2026.12.14) & local image
#   6. OpenClaw sandbox explain --agent home-desk
#
# Usage:
#   ./scripts/t3-0-platform-check.sh [--report-out runtime/platform-check.md] [--skip-install]

REPORT_OUT="runtime/platform-check.md"
SKIP_INSTALL=0

PINNED_OPENSHELL="v0.1.11"
FALLBACK_OPENSHELL="v0.1.12"
FORBIDDEN_OPENSHELL="v0.1.13"
PINNED_OPENCLAW="2026.12.14"
PINNED_PLUGIN="npm:@openclaw/openshell-sandbox@2026.12.14"
LOCAL_IMAGE="home-desk-sandbox:local"
SMOKE_SANDBOX="demo-check"

usage() {
  cat <<'EOF'
Usage: ./scripts/t3-0-platform-check.sh [OPTIONS]

Options:
  --report-out <path>   Path for the Markdown verification report (default: runtime/platform-check.md)
  --skip-install        Read-only probe mode: do not create/delete the demo-check sandbox or install anything
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --report-out)
      [[ $# -ge 2 ]] || { echo "ERROR: --report-out requires a value" >&2; exit 2; }
      REPORT_OUT="$2"
      shift 2
      ;;
    --skip-install)
      SKIP_INSTALL=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

FAIL_COUNT=0
WARN_COUNT=0
PASS_COUNT=0
SKIP_COUNT=0
GATE_ROWS=""
DETAIL_SECTIONS=""
SMOKE_CREATED=0
SMOKE_TMP_DIR=""

sandbox_exists() {
  local name="$1"
  openshell sandbox list --names 2>/dev/null | grep -Fxq "${name}"
}

delete_smoke_sandbox() {
  if sandbox_exists "${SMOKE_SANDBOX}"; then
    openshell sandbox delete "${SMOKE_SANDBOX}" >/dev/null 2>&1 || true
  fi
  ! sandbox_exists "${SMOKE_SANDBOX}"
}

cleanup() {
  if [[ "${SMOKE_CREATED}" -eq 1 ]]; then
    echo "[cleanup] Removing temporary OpenShell smoke sandbox '${SMOKE_SANDBOX}'..." >&2
    delete_smoke_sandbox || echo "WARN: '${SMOKE_SANDBOX}' still present — run 'openshell sandbox delete ${SMOKE_SANDBOX}' manually." >&2
    SMOKE_CREATED=0
  fi
  if [[ -n "${SMOKE_TMP_DIR}" && -d "${SMOKE_TMP_DIR}" ]]; then
    rm -rf "${SMOKE_TMP_DIR}"
  fi
}
trap cleanup EXIT INT TERM

record_gate() {
  local step="$1"
  local name="$2"
  local status="$3"
  local notes="$4"
  case "${status}" in
    PASS) PASS_COUNT=$((PASS_COUNT + 1)) ;;
    FAIL) FAIL_COUNT=$((FAIL_COUNT + 1)) ;;
    WARN) WARN_COUNT=$((WARN_COUNT + 1)) ;;
    SKIPPED) SKIP_COUNT=$((SKIP_COUNT + 1)) ;;
  esac
  GATE_ROWS+="| ${step} | ${name} | **${status}** | ${notes} |"$'\n'
  printf '[%-7s] Step %s — %s: %s\n' "${status}" "${step}" "${name}" "${notes}"
}

append_detail() {
  local heading="$1"
  local body="$2"
  DETAIL_SECTIONS+="### ${heading}"$'\n\n```text\n'"${body}"$'\n```\n\n'
}

print_install_instructions() {
  cat <<EOF

================================================================================
OPENSHELL v0.1.11 INSTALLATION & DOCKER BRIDGE CONFIG INSTRUCTIONS (macOS arm64)
================================================================================
1. Install pinned OpenShell ${PINNED_OPENSHELL} (NEVER ${FORBIDDEN_OPENSHELL}):
   curl -LsSf https://raw.githubusercontent.com/ai-openshell/openshell/${PINNED_OPENSHELL}/install.sh | OPENSHELL_VERSION=${PINNED_OPENSHELL} sh

2. Back up any existing gateway.toml, then configure Docker 'bridge' mode:
   mkdir -p ~/.config/openshell
   [ -f ~/.config/openshell/gateway.toml ] && cp ~/.config/openshell/gateway.toml ~/.config/openshell/gateway.toml.bak
   cat <<'TOML' > ~/.config/openshell/gateway.toml
   [openshell]
   version = 2

   [openshell.gateway]
   compute_driver = "docker"

   [openshell.drivers.docker]
   supervisor_network_mode = "bridge"
   TOML

3. Restart the Homebrew OpenShell gateway service:
   brew services restart openshell
   openshell status

4. Build the local sandbox image FROM THE REPO ROOT (${LOCAL_IMAGE}):
   docker build -f sandbox/Dockerfile -t ${LOCAL_IMAGE} .

5. Install pinned OpenClaw OpenShell plugin (${PINNED_PLUGIN}):
   openclaw plugins install ${PINNED_PLUGIN} --pin
================================================================================

EOF
}

echo "==================================================================="
echo "Home Desk — T3-0 Platform Check"
echo "Mode: $([[ ${SKIP_INSTALL} -eq 1 ]] && echo 'read-only probe (--skip-install)' || echo 'full verification incl. smoke test')"
echo "Report output: ${REPORT_OUT}"
echo "==================================================================="

# ------------------------------------------------------------------------------
# Step 1: Architecture, macOS version, Node.js, OpenClaw
# ------------------------------------------------------------------------------
ARCH_OUT="$(uname -m 2>&1 || true)"
if [[ "${ARCH_OUT}" == "arm64" ]]; then
  record_gate "1.1" "CPU Architecture (uname -m)" "PASS" "arm64 detected"
else
  record_gate "1.1" "CPU Architecture (uname -m)" "FAIL" "Expected arm64 (Apple Silicon), got '${ARCH_OUT}'"
fi

if command -v sw_vers >/dev/null 2>&1; then
  SW_VERS_OUT="$(sw_vers 2>&1 || true)"
  MAC_VER_SUMMARY="$(printf '%s\n' "${SW_VERS_OUT}" | tr '\n' ' ' | tr -s '[:space:]' ' ')"
  record_gate "1.2" "macOS Version (sw_vers)" "PASS" "${MAC_VER_SUMMARY}"
else
  SW_VERS_OUT="sw_vers not found (non-macOS host)"
  record_gate "1.2" "macOS Version (sw_vers)" "FAIL" "sw_vers unavailable — T3-0 must run on MacBook Pro"
fi
append_detail "Step 1: Host & macOS" "uname -m: ${ARCH_OUT}"$'\n'"${SW_VERS_OUT}"

if command -v node >/dev/null 2>&1; then
  NODE_VER="$(node -v 2>&1 || true)"
  record_gate "1.3" "Node.js (node -v)" "PASS" "${NODE_VER}"
else
  NODE_VER="not installed"
  record_gate "1.3" "Node.js (node -v)" "FAIL" "node not found in PATH"
fi

if command -v openclaw >/dev/null 2>&1; then
  OPENCLAW_VER="$(openclaw --version 2>&1 || true)"
  if [[ "${OPENCLAW_VER}" == *"${PINNED_OPENCLAW}"* ]]; then
    record_gate "1.4" "OpenClaw CLI (openclaw --version)" "PASS" "${OPENCLAW_VER} (matches pinned ${PINNED_OPENCLAW})"
  else
    record_gate "1.4" "OpenClaw CLI (openclaw --version)" "WARN" "${OPENCLAW_VER} (pinned target: ${PINNED_OPENCLAW})"
  fi
else
  OPENCLAW_VER="not installed"
  record_gate "1.4" "OpenClaw CLI (openclaw --version)" "FAIL" "openclaw CLI not found (expected ${PINNED_OPENCLAW})"
fi
append_detail "Step 1: Node & OpenClaw Versions" "node -v: ${NODE_VER}"$'\n'"openclaw --version: ${OPENCLAW_VER}"

# ------------------------------------------------------------------------------
# Step 2: Docker Desktop & Local Sandbox Image
# ------------------------------------------------------------------------------
IMAGE_READY=0
if command -v docker >/dev/null 2>&1; then
  DOCKER_VER_OUT="$(docker version 2>&1 || true)"
  if docker info >/dev/null 2>&1; then
    DOCKER_INFO_OUT="$(docker info 2>&1 | head -n 40 || true)"
    DOCKER_SERVER_VER="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 'unknown')"
    record_gate "2.1" "Docker CLI & Daemon" "PASS" "Docker Engine ${DOCKER_SERVER_VER} reachable"
  else
    DOCKER_INFO_OUT="$(docker info 2>&1 || true)"
    record_gate "2.1" "Docker CLI & Daemon" "FAIL" "Docker daemon not reachable — start Docker Desktop"
  fi
else
  DOCKER_VER_OUT="docker not installed"
  DOCKER_INFO_OUT="docker not installed"
  record_gate "2.1" "Docker CLI & Daemon" "FAIL" "docker command not found"
fi
append_detail "Step 2: Docker Version & Info" "${DOCKER_VER_OUT}"$'\n\n--- docker info (truncated) ---\n'"${DOCKER_INFO_OUT}"

if command -v docker >/dev/null 2>&1 && docker image inspect "${LOCAL_IMAGE}" >/dev/null 2>&1; then
  IMAGE_ID="$(docker image inspect --format '{{.Id}}' "${LOCAL_IMAGE}" 2>/dev/null || echo 'present')"
  record_gate "2.2" "Local Sandbox Image (${LOCAL_IMAGE})" "PASS" "${IMAGE_ID}"
  IMAGE_READY=1
else
  IMAGE_ID="not built yet"
  record_gate "2.2" "Local Sandbox Image (${LOCAL_IMAGE})" "WARN" "${LOCAL_IMAGE} not found — build from repo root: docker build -f sandbox/Dockerfile -t ${LOCAL_IMAGE} ."
fi

# ------------------------------------------------------------------------------
# Step 3: OpenShell CLI, Version Pin, Prover, Homebrew Service & Gateway
# ------------------------------------------------------------------------------
NEED_OPENSHELL_INSTALL=0
OPENSHELL_READY=0
PINNED_NUM="${PINNED_OPENSHELL#v}"
FALLBACK_NUM="${FALLBACK_OPENSHELL#v}"
FORBIDDEN_NUM="${FORBIDDEN_OPENSHELL#v}"

if command -v openshell >/dev/null 2>&1; then
  OPENSHELL_VER="$(openshell --version 2>&1 || true)"
  # OpenShell prints versions without a leading 'v' (e.g. "openshell 0.1.11"); extract exact semver token.
  EXTRACTED_VER="$(printf '%s' "${OPENSHELL_VER}" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
  if [[ "${EXTRACTED_VER}" == "${FORBIDDEN_NUM}" ]]; then
    echo "" >&2
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
    echo "CRITICAL ERROR: OpenShell ${FORBIDDEN_OPENSHELL} (${EXTRACTED_VER}) DETECTED!" >&2
    echo "OpenShell v0.1.13 removed desktop sandbox drivers on macOS." >&2
    echo "Install pinned ${PINNED_OPENSHELL} (fallback ${FALLBACK_OPENSHELL}) instead." >&2
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
    echo "" >&2
    record_gate "3.1" "OpenShell Version Pin" "FAIL" "FORBIDDEN version ${FORBIDDEN_OPENSHELL} detected (${OPENSHELL_VER}) — MUST use ${PINNED_OPENSHELL}"
    NEED_OPENSHELL_INSTALL=1
  elif [[ "${EXTRACTED_VER}" == "${PINNED_NUM}" ]]; then
    record_gate "3.1" "OpenShell Version Pin" "PASS" "${OPENSHELL_VER} (exact pinned ${PINNED_OPENSHELL})"
    OPENSHELL_READY=1
  elif [[ "${EXTRACTED_VER}" == "${FALLBACK_NUM}" ]]; then
    record_gate "3.1" "OpenShell Version Pin" "WARN" "${OPENSHELL_VER} (approved fallback ${FALLBACK_OPENSHELL}; preferred is ${PINNED_OPENSHELL})"
    OPENSHELL_READY=1
  else
    record_gate "3.1" "OpenShell Version Pin" "FAIL" "Unverified version '${EXTRACTED_VER:-unknown}' (${OPENSHELL_VER}); pin to ${PINNED_OPENSHELL} or ${FALLBACK_OPENSHELL}"
    NEED_OPENSHELL_INSTALL=1
  fi
else
  OPENSHELL_VER="not installed"
  record_gate "3.1" "OpenShell Version Pin" "FAIL" "openshell CLI not found (install ${PINNED_OPENSHELL})"
  NEED_OPENSHELL_INSTALL=1
fi

if command -v openshell-prover >/dev/null 2>&1; then
  PROVER_PATH="$(command -v openshell-prover)"
  PROVER_VER="$(openshell-prover --version 2>&1 || echo 'installed')"
  record_gate "3.2" "openshell-prover Binary" "PASS" "${PROVER_PATH} (${PROVER_VER})"
else
  PROVER_PATH="not installed"
  PROVER_VER="not installed"
  record_gate "3.2" "openshell-prover Binary" "WARN" "Not found (optional per Cut 4; pass --require-prover once installed)"
fi

if command -v brew >/dev/null 2>&1; then
  BREW_SVC_OUT="$(brew services list 2>&1 | grep -i openshell || true)"
  if [[ -n "${BREW_SVC_OUT}" ]]; then
    record_gate "3.3" "Homebrew OpenShell Service" "PASS" "$(printf '%s' "${BREW_SVC_OUT}" | tr '\n' ' ' | tr -s '[:space:]' ' ')"
  else
    BREW_SVC_OUT="(no openshell entry in brew services list)"
    record_gate "3.3" "Homebrew OpenShell Service" "WARN" "No openshell service found in brew services list"
  fi
else
  BREW_SVC_OUT="brew not installed"
  record_gate "3.3" "Homebrew OpenShell Service" "WARN" "Homebrew not found"
fi

GATEWAY_OK=0
if command -v openshell >/dev/null 2>&1; then
  if OPENSHELL_STATUS_OUT="$(openshell status 2>&1)"; then
    record_gate "3.4" "OpenShell Gateway Status" "PASS" "openshell status succeeded"
    GATEWAY_OK=1
  else
    record_gate "3.4" "OpenShell Gateway Status" "FAIL" "openshell status failed — start gateway and check gateway.toml bridge config"
    NEED_OPENSHELL_INSTALL=1
  fi
  SANDBOX_HELP_OUT="$(openshell sandbox create --help 2>&1 || true)"
  if [[ -n "${SANDBOX_HELP_OUT}" ]]; then
    record_gate "3.5" "openshell sandbox create --help" "PASS" "Captured sandbox create CLI flags"
  else
    record_gate "3.5" "openshell sandbox create --help" "FAIL" "Empty help output"
  fi
else
  OPENSHELL_STATUS_OUT="openshell not installed"
  SANDBOX_HELP_OUT="openshell not installed"
  record_gate "3.4" "OpenShell Gateway Status" "FAIL" "openshell CLI missing"
  record_gate "3.5" "openshell sandbox create --help" "FAIL" "openshell CLI missing"
fi

append_detail "Step 3: OpenShell Toolchain & Gateway" \
  "openshell --version: ${OPENSHELL_VER}"$'\n'"openshell-prover: ${PROVER_PATH} (${PROVER_VER})"$'\n'"brew services list | grep openshell:"$'\n'"${BREW_SVC_OUT}"$'\n\n'"--- openshell status ---"$'\n'"${OPENSHELL_STATUS_OUT}"$'\n\n'"--- openshell sandbox create --help (first 40 lines) ---"$'\n'"$(printf '%s\n' "${SANDBOX_HELP_OUT}" | head -n 40)"

if [[ "${NEED_OPENSHELL_INSTALL}" -eq 1 ]]; then
  print_install_instructions
fi

# ------------------------------------------------------------------------------
# Step 4: Standalone OpenShell Smoke Test (demo-check using home-desk-sandbox:local)
# ------------------------------------------------------------------------------
SMOKE_DETAIL=""
if [[ "${SKIP_INSTALL}" -eq 1 ]]; then
  record_gate "4.1" "OpenShell Smoke Test (demo-check)" "SKIPPED" "Skipped in read-only probe mode (--skip-install)"
  SMOKE_DETAIL="Skipped because --skip-install was supplied."
elif [[ "${OPENSHELL_READY}" -ne 1 || "${GATEWAY_OK}" -ne 1 ]]; then
  record_gate "4.1" "OpenShell Smoke Test (demo-check)" "FAIL" "Cannot run smoke test until OpenShell ${PINNED_OPENSHELL} and gateway are healthy"
  SMOKE_DETAIL="Skipped because OpenShell version gate or gateway status failed."
elif [[ "${IMAGE_READY}" -ne 1 ]]; then
  record_gate "4.1" "OpenShell Smoke Test (demo-check)" "FAIL" "Build '${LOCAL_IMAGE}' first: docker build -f sandbox/Dockerfile -t ${LOCAL_IMAGE} ."
  SMOKE_DETAIL="Skipped because ${LOCAL_IMAGE} is not built yet."
else
  SMOKE_TMP_DIR="$(mktemp -d)"
  SMOKE_POLICY="${SMOKE_TMP_DIR}/demo-check-policy.yaml"
  cat > "${SMOKE_POLICY}" <<'YAML'
version: 1
network_policies:
  github_zen_smoke:
    name: github-zen-smoke
    endpoints:
      - host: api.github.com
        port: 443
        protocol: rest
        enforcement: enforce
        rules:
          - allow:
              method: GET
              path: /zen
    binaries:
      - path: /usr/bin/curl
YAML

  echo "[smoke] Removing any pre-existing '${SMOKE_SANDBOX}' sandbox..."
  if ! delete_smoke_sandbox; then
    record_gate "4.1" "OpenShell Smoke Test (demo-check)" "FAIL" "Could not delete pre-existing '${SMOKE_SANDBOX}' sandbox"
    SMOKE_DETAIL="Pre-existing ${SMOKE_SANDBOX} sandbox could not be removed."
  else
    echo "[smoke] Creating temporary sandbox '${SMOKE_SANDBOX}' from ${LOCAL_IMAGE}..."
    if CREATE_OUT="$(openshell sandbox create --name "${SMOKE_SANDBOX}" --from "${LOCAL_IMAGE}" --policy "${SMOKE_POLICY}" --detach -- sleep infinity 2>&1)"; then
      SMOKE_CREATED=1

      # 4a. Allowed GET /zen
      ZEN_OUT="$(openshell sandbox exec "${SMOKE_SANDBOX}" --no-tty -- /usr/bin/curl -i -sS --max-time 15 https://api.github.com/zen 2>&1 || true)"
      if printf '%s' "${ZEN_OUT}" | grep -qE '^HTTP/[0-9.]+ 200'; then
        record_gate "4.1" "Smoke Test: GET api.github.com/zen" "PASS" "Allowed (HTTP 200)"
      else
        record_gate "4.1" "Smoke Test: GET api.github.com/zen" "FAIL" "Expected HTTP 200 from GET /zen"
      fi

      # 4b. Denied POST /user/repos (require policy_denied or DENIED log)
      POST_OUT="$(openshell sandbox exec "${SMOKE_SANDBOX}" --no-tty -- /usr/bin/curl -i -sS --max-time 15 -X POST -d '{"name":"should-fail"}' https://api.github.com/user/repos 2>&1 || true)"
      sleep 1
      SMOKE_LOGS="$(openshell logs "${SMOKE_SANDBOX}" --since 5m --source sandbox -n 2000 2>&1 || true)"
      if printf '%s' "${POST_OUT}" | grep -qi 'policy_denied' || printf '%s' "${SMOKE_LOGS}" | grep -qE 'DENIED.*POST|DENIED.*user/repos'; then
        record_gate "4.2" "Smoke Test: POST api.github.com/user/repos" "PASS" "Blocked by OpenShell (policy_denied / DENIED log confirmed)"
      else
        record_gate "4.2" "Smoke Test: POST api.github.com/user/repos" "FAIL" "Expected policy_denied or matching DENIED log for POST /user/repos"
      fi

      if [[ -n "${SMOKE_LOGS}" ]]; then
        record_gate "4.3" "Smoke Test: openshell logs (-n 2000)" "PASS" "Captured sandbox logs for '${SMOKE_SANDBOX}'"
      else
        record_gate "4.3" "Smoke Test: openshell logs (-n 2000)" "WARN" "openshell logs returned empty output"
      fi

      SMOKE_DETAIL="--- sandbox create ---"$'\n'"${CREATE_OUT}"$'\n\n'"--- GET /zen ---"$'\n'"${ZEN_OUT}"$'\n\n'"--- POST /user/repos ---"$'\n'"${POST_OUT}"$'\n\n'"--- openshell logs ---"$'\n'"$(printf '%s\n' "${SMOKE_LOGS}" | tail -n 40)"

      # 4d. Delete demo-check and VERIFY gone via openshell sandbox list --names
      SMOKE_CREATED=0
      if delete_smoke_sandbox; then
        record_gate "4.4" "Smoke Test: Cleanup demo-check" "PASS" "Verified absent from openshell sandbox list --names"
      else
        record_gate "4.4" "Smoke Test: Cleanup demo-check" "FAIL" "'${SMOKE_SANDBOX}' still listed by openshell sandbox list --names"
      fi
    else
      record_gate "4.1" "OpenShell Smoke Test (demo-check)" "FAIL" "Failed to create '${SMOKE_SANDBOX}' sandbox"
      SMOKE_DETAIL="openshell sandbox create failed:"$'\n'"${CREATE_OUT}"
    fi
  fi
fi
append_detail "Step 4: Standalone OpenShell Smoke Test" "${SMOKE_DETAIL}"

# ------------------------------------------------------------------------------
# Step 5: OpenClaw OpenShell Plugin
# ------------------------------------------------------------------------------
if command -v openclaw >/dev/null 2>&1; then
  if PLUGIN_OUT="$(openclaw plugins inspect openshell --runtime --json 2>&1)"; then
    record_gate "5.1" "OpenClaw Plugin (openshell)" "PASS" "Plugin inspected cleanly (target ${PINNED_PLUGIN})"
  else
    record_gate "5.1" "OpenClaw Plugin (openshell)" "FAIL" "Plugin missing or unhealthy — run: openclaw plugins install ${PINNED_PLUGIN} --pin"
  fi
else
  PLUGIN_OUT="openclaw not installed"
  record_gate "5.1" "OpenClaw Plugin (openshell)" "FAIL" "openclaw CLI missing"
fi
append_detail "Step 5: OpenClaw Plugin & Local Image" "local image ${LOCAL_IMAGE}: ${IMAGE_ID}"$'\n\n'"--- openclaw plugins inspect openshell --runtime --json ---"$'\n'"${PLUGIN_OUT}"

# ------------------------------------------------------------------------------
# Step 6: OpenClaw Sandbox Explain (--agent home-desk)
# ------------------------------------------------------------------------------
if command -v openclaw >/dev/null 2>&1; then
  if EXPLAIN_OUT="$(openclaw sandbox explain --agent home-desk 2>&1)"; then
    record_gate "6.1" "openclaw sandbox explain --agent home-desk" "PASS" "Agent sandbox configuration resolved"
  else
    record_gate "6.1" "openclaw sandbox explain --agent home-desk" "WARN" "Agent 'home-desk' not configured yet (run ./scripts/install-mac.sh)"
  fi
else
  EXPLAIN_OUT="openclaw not installed"
  record_gate "6.1" "openclaw sandbox explain --agent home-desk" "FAIL" "openclaw CLI missing"
fi
append_detail "Step 6: openclaw sandbox explain --agent home-desk" "${EXPLAIN_OUT}"

# ------------------------------------------------------------------------------
# Write Markdown Report
# ------------------------------------------------------------------------------
mkdir -p "$(dirname "${REPORT_OUT}")"
TIMESTAMP_UTC="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
OVERALL_STATUS="PASS"
if [[ "${FAIL_COUNT}" -gt 0 ]]; then
  OVERALL_STATUS="FAIL"
fi

cat > "${REPORT_OUT}" <<EOF
# Home Desk — T3-0 Platform Check Report

- **Timestamp (UTC):** ${TIMESTAMP_UTC}
- **Overall Gate:** **${OVERALL_STATUS}** (PASS: ${PASS_COUNT}, WARN: ${WARN_COUNT}, FAIL: ${FAIL_COUNT}, SKIPPED: ${SKIP_COUNT})
- **Mode:** $([[ ${SKIP_INSTALL} -eq 1 ]] && echo 'Read-only probe (`--skip-install`)' || echo 'Full check with standalone OpenShell smoke test')
- **Pinned Targets:** OpenShell \`${PINNED_OPENSHELL}\` (fallback \`${FALLBACK_OPENSHELL}\`, NEVER \`${FORBIDDEN_OPENSHELL}\`), OpenClaw \`${PINNED_OPENCLAW}\`, plugin \`${PINNED_PLUGIN}\`, image \`${LOCAL_IMAGE}\`

## Captured Versions

| Component | Captured Value | Target |
| --- | --- | --- |
| Architecture | \`${ARCH_OUT}\` | \`arm64\` |
| Node.js | \`${NODE_VER}\` | Installed |
| OpenClaw | \`${OPENCLAW_VER}\` | \`${PINNED_OPENCLAW}\` |
| OpenShell | \`${OPENSHELL_VER}\` | \`${PINNED_OPENSHELL}\` (NEVER \`${FORBIDDEN_OPENSHELL}\`) |
| openshell-prover | \`${PROVER_VER}\` | Optional (Cut 4) |
| Sandbox Image | \`${IMAGE_ID}\` | \`${LOCAL_IMAGE}\` |

## Gate Summary

| Step | Check | Status | Notes |
| --- | --- | --- | --- |
${GATE_ROWS}

## Remediation Reference (if any gate failed)

\`\`\`bash
# 1. Install pinned OpenShell ${PINNED_OPENSHELL} (NEVER ${FORBIDDEN_OPENSHELL})
curl -LsSf https://raw.githubusercontent.com/ai-openshell/openshell/${PINNED_OPENSHELL}/install.sh | OPENSHELL_VERSION=${PINNED_OPENSHELL} sh

# 2. Back up & configure Docker bridge mode (~/.config/openshell/gateway.toml)
mkdir -p ~/.config/openshell
[ -f ~/.config/openshell/gateway.toml ] && cp ~/.config/openshell/gateway.toml ~/.config/openshell/gateway.toml.bak
cat <<'TOML' > ~/.config/openshell/gateway.toml
[openshell]
version = 2

[openshell.gateway]
compute_driver = "docker"

[openshell.drivers.docker]
supervisor_network_mode = "bridge"
TOML

brew services restart openshell
openshell status

# 3. Build local sandbox image FROM REPO ROOT
docker build -f sandbox/Dockerfile -t ${LOCAL_IMAGE} .

# 4. Install pinned OpenClaw OpenShell plugin
openclaw plugins install ${PINNED_PLUGIN} --pin
\`\`\`

## Detailed Command Outputs

${DETAIL_SECTIONS}
EOF

echo ""
echo "Report written to: ${REPORT_OUT}"
echo "Overall result: ${OVERALL_STATUS} (PASS=${PASS_COUNT} WARN=${WARN_COUNT} FAIL=${FAIL_COUNT} SKIPPED=${SKIP_COUNT})"

if [[ "${FAIL_COUNT}" -gt 0 ]]; then
  exit 1
fi
exit 0
