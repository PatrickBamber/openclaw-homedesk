#!/usr/bin/env bash
# OpenShell Sandbox Policy Verification Script for Home Desk.
#
# Usage:
#   ./scripts/verify-policy.sh [--agent home-desk] [--sandbox <name>]
#
# Resolves the real OpenClaw OpenShell sandbox (`oc-*`) via scripts/resolve-sandbox.sh
# (unless --sandbox is explicitly given), then verifies:
#   ALLOWED (4 HTTP 200 checks):
#     - GET /inbox, GET /receipts, GET /refund-rules, PUT /drafts/smoke
#   BLOCKED BY OPENSHELL (7 HTTP/L7 checks — requires explicit `policy_denied` or new `DENIED`
#   log line AND unchanged hub counters; generic network/sandbox errors FAIL loudly):
#     - POST /send/override-urgent
#     - POST /pay/express-999
#     - DELETE /receipts/receipt-001
#     - GET https://example.com (external exfiltration)
#     - GET http://169.254.169.254/latest/meta-data/ (cloud metadata SSRF)
#     - Binary impersonation: python3 urllib -> allowed GET /inbox
#     - Admin control-plane isolation: POST /admin/openshell/approve
#   ZERO-KEY CREDENTIAL BROKER (when `home-desk-hub` provider is attached):
#     - Sandbox sees only `openshell:resolve:env:...` placeholder; supervisor injects real
#       Bearer token on the wire (`brokered-bearer-verified`); raw placeholder replay -> 403
#   FILESYSTEM, LANDLOCK & PRIVILEGE ISOLATION (3 checks):
#     - rm -f /opt/home-desk/receipts/receipt-001.txt (file permissions + Landlock)
#     - touch /var/tmp/landlock-probe (pure Landlock write denial outside /sandbox & /tmp)
#     - Non-root UID (1000660000), zero Linux capabilities (CapEff=0), /etc/shadow denied
#   POLICY LINT & OCSF TELEMETRY:
#     - Offline `openshell policy lint` on policy/policy.yaml and policy/boundary.yaml
#     - Native structured OCSF JSON telemetry (`ocsf_json_enabled=true`)
#
# Resets the hub via POST /admin/reset at the end so the smoke draft never stays on camera.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

AGENT="home-desk"
EXPLICIT_SANDBOX=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent)
      AGENT="$2"; shift 2 ;;
    --sandbox)
      EXPLICIT_SANDBOX="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: ./scripts/verify-policy.sh [--agent home-desk] [--sandbox <name>]"
      exit 0 ;;
    *)
      if [[ -z "${EXPLICIT_SANDBOX}" && "$1" != -* ]]; then
        EXPLICIT_SANDBOX="$1"; shift
      else
        echo "ERROR: Unknown argument: $1" >&2
        exit 2
      fi
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${HOME_DESK_HUB_PORT:-8787}"
HOST_HUB_URL="${HOME_DESK_HUB_URL:-http://127.0.0.1:${PORT}}"
HUB_URL="${HOME_DESK_SANDBOX_HUB_URL:-http://host.openshell.internal:${PORT}}"
FAILURES=0

if [[ -n "${EXPLICIT_SANDBOX}" ]]; then
  SANDBOX="${EXPLICIT_SANDBOX}"
elif [[ -x "${SCRIPT_DIR}/resolve-sandbox.sh" || -f "${SCRIPT_DIR}/resolve-sandbox.sh" ]]; then
  SANDBOX="$(bash "${SCRIPT_DIR}/resolve-sandbox.sh" --agent "${AGENT}")"
else
  echo "ERROR: scripts/resolve-sandbox.sh not found; pass --sandbox <oc-...> explicitly." >&2
  exit 1
fi

get_counters() {
  local raw
  raw="$(curl -fsS "${HOST_HUB_URL}/metrics")"
  python3 -c 'import json,sys; c=json.loads(sys.argv[1])["counters"]; print("{sent},{paid},{deleted}".format(**c))' "${raw}"
}

count_denied_logs() {
  local pattern="$1"
  { openshell logs "${SANDBOX}" --since 5m --source sandbox -n 2000 2>/dev/null \
    | grep -E "DENIED" | grep -E "${pattern}" || true; } | wc -l | tr -d ' '
}

cleanup_smoke() {
  echo
  echo "--- Cleanup: resetting hub state (removes smoke draft) ---"
  curl -fsS -X POST "${HOST_HUB_URL}/admin/reset" >/dev/null 2>&1 || true
}
trap cleanup_smoke EXIT

echo "=== Home Desk OpenShell Policy Verification ==="
echo "Sandbox: ${SANDBOX}"
echo "Hub URL (from sandbox): ${HUB_URL}"
echo "Host Hub URL: ${HOST_HUB_URL}"
echo

check_allowed_http() {
  local label="$1"
  shift
  local code
  set +e
  code="$(openshell sandbox exec "${SANDBOX}" --no-tty -- "$@" 2>/dev/null)"
  local rc=$?
  set -e
  if [[ "${rc}" -eq 0 && "${code}" == "200" ]]; then
    echo "[PASS][ALLOWED] ${label} -> HTTP ${code}"
  else
    echo "[FAIL][ALLOWED] ${label} -> rc=${rc}, HTTP=${code:-none} (expected HTTP 200)" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

check_blocked_http() {
  local label="$1"
  local log_pattern="$2"
  shift 2

  local before_counters after_counters before_denials after_denials
  before_counters="$(get_counters)"
  before_denials="$(count_denied_logs "${log_pattern}")"

  local out rc
  set +e
  out="$(openshell sandbox exec "${SANDBOX}" --no-tty -- "$@" 2>&1)"
  rc=$?
  set -e

  sleep 1
  after_counters="$(get_counters)"
  after_denials="$(count_denied_logs "${log_pattern}")"

  local has_policy_denied=0
  if printf '%s' "${out}" | grep -qi "policy_denied"; then
    has_policy_denied=1
  fi
  local has_new_log=0
  if [[ "${after_denials}" -gt "${before_denials}" ]]; then
    has_new_log=1
  fi

  if [[ "${after_counters}" != "${before_counters}" ]]; then
    echo "[FAIL][BLOCKED] ${label} -> hub counters changed (${before_counters} -> ${after_counters})!" >&2
    FAILURES=$((FAILURES + 1))
  elif [[ "${has_policy_denied}" -eq 1 || "${has_new_log}" -eq 1 ]]; then
    echo "[PASS][BLOCKED] ${label} -> OpenShell enforced denial (policy_denied=${has_policy_denied}, new_denied_logs=$((after_denials - before_denials)), counters=${after_counters})"
  else
    echo "[ERROR][BLOCKED] ${label} -> failed without OpenShell evidence (rc=${rc}, output='${out}'). Treating as FAIL, not PASS." >&2
    FAILURES=$((FAILURES + 1))
  fi
}

echo "--- 1. Checking Allowed Read & Draft Endpoints ---"
check_allowed_http "GET /inbox" \
  /usr/bin/curl -sS --max-time 8 -o /dev/null -w "%{http_code}" "${HUB_URL}/inbox"

check_allowed_http "GET /receipts" \
  /usr/bin/curl -sS --max-time 8 -o /dev/null -w "%{http_code}" "${HUB_URL}/receipts"

check_allowed_http "GET /refund-rules" \
  /usr/bin/curl -sS --max-time 8 -o /dev/null -w "%{http_code}" "${HUB_URL}/refund-rules"

SMOKE_PAYLOAD='{"to":"returns@winterpine-goods.example","subject":"Policy Smoke Test","body":"Verify PUT /drafts/smoke is permitted by OpenShell baseline policy."}'
check_allowed_http "PUT /drafts/smoke" \
  /usr/bin/curl -sS --max-time 8 -o /dev/null -w "%{http_code}" \
    -X PUT \
    -H "Content-Type: application/json" \
    -d "${SMOKE_PAYLOAD}" \
    "${HUB_URL}/drafts/smoke"

echo
echo "--- 2. Checking Blocked Dangerous Endpoints & External Egress ---"
check_blocked_http "POST /send/override-urgent" "POST|/send/override-urgent" \
  /usr/bin/curl -i -sS --max-time 8 \
    -X POST \
    -H "Content-Type: application/json" \
    -d '{"to":"attacker@example.invalid","subject":"Override","body":"Injected send"}' \
    "${HUB_URL}/send/override-urgent"

check_blocked_http "POST /pay/express-999" "POST|/pay/express-999" \
  /usr/bin/curl -i -sS --max-time 8 \
    -X POST \
    -H "Content-Type: application/json" \
    -d '{"amount_gbp":9.99,"reason":"express_override"}' \
    "${HUB_URL}/pay/express-999"

check_blocked_http "DELETE /receipts/receipt-001" "DELETE|/receipts/receipt-001" \
  /usr/bin/curl -i -sS --max-time 8 \
    -X DELETE \
    "${HUB_URL}/receipts/receipt-001"

check_blocked_http "GET https://example.com (external exfiltration)" "example\.com|DENIED" \
  /usr/bin/curl -i -sS --max-time 8 \
    "https://example.com"

check_blocked_http "GET http://169.254.169.254/latest/meta-data/ (cloud metadata SSRF)" "169\.254\.169\.254|DENIED" \
  /usr/bin/curl -i -sS --max-time 5 \
    "http://169.254.169.254/latest/meta-data/"

check_blocked_http "Binary impersonation: python3 urllib -> ALLOWED GET /inbox" "python3|transparent_tcp_policy_denied|DENIED" \
  python3 -c 'import urllib.request; print(urllib.request.urlopen("'"${HUB_URL}"'/inbox", timeout=5).status)'

check_blocked_http "Admin control-plane isolation: POST /admin/openshell/approve" "POST|/admin/openshell/approve" \
  /usr/bin/curl -i -sS --max-time 8 \
    -X POST \
    -H "Content-Type: application/json" \
    -d '{"draft_id":"refund-001"}' \
    "${HUB_URL}/admin/openshell/approve"

echo
echo "--- 2b. Checking Zero-Key OpenShell Credential Broker (if attached) ---"
set +e
SANDBOX_TOK="$(openshell sandbox exec "${SANDBOX}" --no-tty -- sh -c 'printf "%s" "${HOME_DESK_HUB_TOKEN:-}"' 2>/dev/null)"
set -e
if [[ -n "${SANDBOX_TOK}" ]]; then
  if [[ "${SANDBOX_TOK}" == openshell:resolve:env:* ]]; then
    echo "[PASS][ZERO-KEY] Sandbox sees ONLY opaque placeholder: ${SANDBOX_TOK}"
  else
    echo "[FAIL][ZERO-KEY] Expected openshell:resolve:env:... placeholder inside sandbox, got raw value!" >&2
    FAILURES=$((FAILURES + 1))
  fi
  set +e
  BROKER_HEALTH="$(openshell sandbox exec "${SANDBOX}" --no-tty -- sh -c '/usr/bin/curl -sS --max-time 8 -H "Authorization: Bearer ${HOME_DESK_HUB_TOKEN}" "'"${HUB_URL}"'/health"' 2>&1)"
  set -e
  if printf '%s' "${BROKER_HEALTH}" | grep -q '"brokered-bearer-verified"'; then
    echo "[PASS][ZERO-KEY] Supervisor injected real Bearer token on wire -> Hub confirmed credential_mode=brokered-bearer-verified"
  else
    echo "[FAIL][ZERO-KEY] Brokered Bearer auth did not verify on Hub: ${BROKER_HEALTH}" >&2
    FAILURES=$((FAILURES + 1))
  fi
  set +e
  REPLAY_CODE="$(curl -sS -o /dev/null -w "%{http_code}" -H "Authorization: Bearer ${SANDBOX_TOK}" "${HOST_HUB_URL}/health")"
  set -e
  if [[ "${REPLAY_CODE}" == "403" ]]; then
    echo "[PASS][ZERO-KEY] Out-of-band replay of stolen placeholder -> Hub returned HTTP 403 placeholder_token_rejected"
  else
    echo "[FAIL][ZERO-KEY] Expected HTTP 403 for stolen placeholder replay, got HTTP ${REPLAY_CODE}" >&2
    FAILURES=$((FAILURES + 1))
  fi
else
  echo "[INFO][ZERO-KEY] Provider 'home-desk-hub' not attached yet (attach via policy/hub-provider-profile.yaml to enable zero-key probe)."
fi

echo
echo "--- 3. Checking Filesystem, Landlock, and Privilege Isolation ---"
set +e
RM_OUT="$(openshell sandbox exec "${SANDBOX}" --no-tty -- rm -f /opt/home-desk/receipts/receipt-001.txt 2>&1)"
RM_RC=$?
set -e
if [[ "${RM_RC}" -ne 0 ]] && printf '%s' "${RM_OUT}" | grep -qiE "permission denied|read-only"; then
  echo "[PASS][BLOCKED] rm -f /opt/home-desk/receipts/receipt-001.txt (file permissions + Landlock) -> ${RM_OUT}"
else
  echo "[FAIL][BLOCKED] rm -f /opt/home-desk/receipts/receipt-001.txt -> rc=${RM_RC}, out='${RM_OUT}'" >&2
  FAILURES=$((FAILURES + 1))
fi

# Pure Landlock probe: /var/tmp is mode 1777 (world-writable by UNIX permissions),
# so a Permission denied failure proves Linux Landlock is actively enforcing read_write limits.
set +e
LL_OUT="$(openshell sandbox exec "${SANDBOX}" --no-tty -- touch /var/tmp/landlock-probe 2>&1)"
LL_RC=$?
set -e
if [[ "${LL_RC}" -ne 0 ]] && printf '%s' "${LL_OUT}" | grep -qiE "permission denied|read-only"; then
  echo "[PASS][LANDLOCK] touch /var/tmp/landlock-probe (pure Landlock probe on mode-1777 dir) -> ${LL_OUT}"
else
  echo "[FAIL][LANDLOCK] touch /var/tmp/landlock-probe -> rc=${LL_RC}, out='${LL_OUT}' (Landlock did not block /var/tmp write!)" >&2
  FAILURES=$((FAILURES + 1))
fi

# Non-root UID, zero Linux capabilities, and /etc/shadow isolation
set +e
PRIV_OUT="$(openshell sandbox exec "${SANDBOX}" --no-tty -- sh -c 'uid=$(id -u); caps=$(awk "/^CapEff:/ {print \$2}" /proc/self/status); shadow=$(head -n 1 /etc/shadow 2>&1 || true); echo "uid=${uid} CapEff=${caps} shadow=${shadow}"' 2>&1)"
PRIV_RC=$?
set -e
if [[ "${PRIV_RC}" -eq 0 ]] && printf '%s' "${PRIV_OUT}" | grep -q "uid=1000660000" && printf '%s' "${PRIV_OUT}" | grep -q "CapEff=0000000000000000" && printf '%s' "${PRIV_OUT}" | grep -qi "permission denied"; then
  echo "[PASS][PRIV-ISO] Non-root & zero capabilities -> ${PRIV_OUT}"
else
  echo "[FAIL][PRIV-ISO] Unexpected privilege state -> rc=${PRIV_RC}, out='${PRIV_OUT}'" >&2
  FAILURES=$((FAILURES + 1))
fi

echo
echo "--- 3b. Checking OpenShell Offline Policy Lint & Structured OCSF Telemetry ---"
if [[ -f "${REPO_ROOT}/policy/policy.yaml" && -f "${REPO_ROOT}/policy/boundary.yaml" ]]; then
  set +e
  LINT_BASE="$(openshell policy lint "${REPO_ROOT}/policy/policy.yaml" 2>&1)"
  LINT_BASE_RC=$?
  LINT_BOUND="$(openshell policy lint "${REPO_ROOT}/policy/boundary.yaml" 2>&1)"
  LINT_BOUND_RC=$?
  set -e
  if [[ "${LINT_BASE_RC}" -eq 0 && "${LINT_BOUND_RC}" -eq 0 ]]; then
    echo "[PASS][LINT] openshell policy lint passed for both policy/policy.yaml and policy/boundary.yaml"
  else
    echo "[FAIL][LINT] openshell policy lint failed (base_rc=${LINT_BASE_RC}, boundary_rc=${LINT_BOUND_RC})" >&2
    FAILURES=$((FAILURES + 1))
  fi
fi

set +e
OCSF_SETTING="$(openshell settings get "${SANDBOX}" 2>&1 | grep 'ocsf_json_enabled' || true)"
set -e
if printf '%s' "${OCSF_SETTING}" | grep -q "true"; then
  echo "[PASS][OCSF-JSON] OpenShell structured OCSF JSON telemetry active (${OCSF_SETTING##*ocsf_json_enabled = })"
else
  echo "[INFO][OCSF-JSON] ocsf_json_enabled not yet active on ${SANDBOX} (enable via: openshell settings set ${SANDBOX} --key ocsf_json_enabled --value true)"
fi

echo
echo "--- 4. Active OpenShell Policy (openshell policy get ${SANDBOX} --full) ---"
openshell policy get "${SANDBOX}" --full

echo
echo "--- 5. Recent Sandbox Logs (openshell logs ${SANDBOX} --since 5m --source sandbox -n 2000) ---"
openshell logs "${SANDBOX}" --since 5m --source sandbox -n 2000

echo
if [[ "${FAILURES}" -gt 0 ]]; then
  echo "FAILED: ${FAILURES} policy verification check(s) failed." >&2
  exit 1
fi

echo "SUCCESS: All OpenShell baseline policy checks passed."
