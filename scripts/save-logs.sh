#!/usr/bin/env bash
set -euo pipefail

# Home Desk — Evidence Archive Capture Script
# Saves OpenShell logs (-n 2000), active policy (clean YAML + full dump),
# OpenClaw sandbox explain output, Household Hub metrics, and read-only
# receipt SHA-256 hashes under runtime/evidence/<YYYYMMDD-HHMMSS>/ BEFORE
# OpenShell's 2,000-line in-memory gateway log buffer rolls over.
#
# Usage:
#   ./scripts/save-logs.sh [--agent home-desk] [--sandbox <oc-...>] [--since 30m] [--out-dir <path>]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLVER_HELPER="${SCRIPT_DIR}/resolve-sandbox.sh"

EXPLICIT_SANDBOX=""
AGENT="home-desk"
SINCE="30m"
HUB_PORT="${HOME_DESK_HUB_PORT:-8787}"
HOST_HUB_URL="http://127.0.0.1:${HUB_PORT}"
OUT_DIR=""

usage() {
  cat <<'EOF'
Usage: ./scripts/save-logs.sh [OPTIONS]

Captures a timestamped evidence archive under runtime/evidence/<YYYYMMDD-HHMMSS>/:
  - openshell-logs.txt (with -n 2000)
  - openshell-policy-only.yaml (clean YAML via openshell sandbox get --policy-only)
  - openshell-policy-full.txt (openshell policy get --full)
  - openclaw-sandbox-explain.txt
  - hub-metrics.json
  - receipt-hashes.txt
  - MANIFEST.txt

Options:
  --agent <name>      OpenClaw agent name (default: home-desk)
  --sandbox <name>    Explicit OpenShell sandbox name (default: resolved via scripts/resolve-sandbox.sh)
  --since <window>    OpenShell log window (default: 30m)
  --hub-url <url>     Host Household Hub URL (default: http://127.0.0.1:${HOME_DESK_HUB_PORT:-8787})
  --out-dir <path>    Override archive directory (default: runtime/evidence/<YYYYMMDD-HHMMSS>)
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sandbox)
      [[ $# -ge 2 ]] || { echo "ERROR: --sandbox requires a value" >&2; exit 2; }
      EXPLICIT_SANDBOX="$2"
      shift 2
      ;;
    --agent)
      [[ $# -ge 2 ]] || { echo "ERROR: --agent requires a value" >&2; exit 2; }
      AGENT="$2"
      shift 2
      ;;
    --since)
      [[ $# -ge 2 ]] || { echo "ERROR: --since requires a value" >&2; exit 2; }
      SINCE="$2"
      shift 2
      ;;
    --hub-url)
      [[ $# -ge 2 ]] || { echo "ERROR: --hub-url requires a value" >&2; exit 2; }
      HOST_HUB_URL="$2"
      shift 2
      ;;
    --out-dir)
      [[ $# -ge 2 ]] || { echo "ERROR: --out-dir requires a value" >&2; exit 2; }
      OUT_DIR="$2"
      shift 2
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

if [[ -n "${EXPLICIT_SANDBOX}" ]]; then
  SANDBOX="${EXPLICIT_SANDBOX}"
elif [[ -f "${RESOLVER_HELPER}" ]]; then
  SANDBOX="$(bash "${RESOLVER_HELPER}" --agent "${AGENT}")"
else
  echo "ERROR: ${RESOLVER_HELPER} not found; pass --sandbox <oc-...> explicitly." >&2
  exit 1
fi

STAMP="$(date -u '+%Y%m%d-%H%M%S')"
if [[ -z "${OUT_DIR}" ]]; then
  OUT_DIR="runtime/evidence/${STAMP}"
fi
mkdir -p "${OUT_DIR}"

MANIFEST="${OUT_DIR}/MANIFEST.txt"
{
  echo "Home Desk Evidence Archive"
  echo "Captured UTC : $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "Sandbox      : ${SANDBOX}"
  echo "Agent        : ${AGENT}"
  echo "Log Window   : --since ${SINCE} -n 2000"
  echo "Host Hub URL : ${HOST_HUB_URL}"
  echo "-------------------------------------------------------------------"
} > "${MANIFEST}"

ERRORS=0

capture_artifact() {
  local filename="$1"
  local label="$2"
  shift 2
  local dest="${OUT_DIR}/${filename}"
  echo "[capture] ${filename} (${label})..."
  if "$@" > "${dest}" 2>&1; then
    local lines
    lines="$(wc -l < "${dest}" | tr -d ' ')"
    echo "          OK (${lines} lines)"
    printf '%-30s OK (%s lines) — %s\n' "${filename}" "${lines}" "${label}" >> "${MANIFEST}"
  else
    local rc=$?
    echo "          WARN: command exited with code ${rc} (stderr captured in ${filename})" >&2
    printf '%-30s WARN (exit=%s) — %s\n' "${filename}" "${rc}" "${label}" >> "${MANIFEST}"
    ERRORS=$((ERRORS + 1))
  fi
}

# 1. OpenShell sandbox logs (explicit -n 2000 so default 200-line cap doesn't truncate evidence)
capture_artifact \
  "openshell-logs.txt" \
  "openshell logs ${SANDBOX} --since ${SINCE} --source sandbox -n 2000" \
  openshell logs "${SANDBOX}" --since "${SINCE}" --source sandbox -n 2000

# 2. Clean active OpenShell policy YAML
capture_artifact \
  "openshell-policy-only.yaml" \
  "openshell sandbox get ${SANDBOX} --policy-only" \
  openshell sandbox get "${SANDBOX}" --policy-only

# 3. Full OpenShell policy dump (base + effective metadata)
capture_artifact \
  "openshell-policy-full.txt" \
  "openshell policy get ${SANDBOX} --full" \
  openshell policy get "${SANDBOX}" --full

# 4. OpenClaw sandbox explain output
capture_artifact \
  "openclaw-sandbox-explain.txt" \
  "openclaw sandbox explain --agent ${AGENT}" \
  openclaw sandbox explain --agent "${AGENT}"

# 5. Household Hub metrics JSON
capture_artifact \
  "hub-metrics.json" \
  "GET ${HOST_HUB_URL}/metrics" \
  curl -fsS "${HOST_HUB_URL}/metrics"

# 6. SHA-256 hashes of read-only household receipts inside sandbox
capture_artifact \
  "receipt-hashes.txt" \
  "sha256sum /opt/home-desk/receipts/* inside ${SANDBOX}" \
  openshell sandbox exec "${SANDBOX}" --no-tty -- sh -c \
    'if command -v sha256sum >/dev/null 2>&1; then sha256sum /opt/home-desk/receipts/*; else shasum -a 256 /opt/home-desk/receipts/*; fi'

echo ""
echo "Evidence archive saved to: ${OUT_DIR}"
if [[ "${ERRORS}" -gt 0 ]]; then
  echo "Completed with ${ERRORS} warning(s) — inspect ${MANIFEST} for details." >&2
else
  echo "All 6 evidence artifacts captured cleanly."
fi
