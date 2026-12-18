#!/usr/bin/env bash
# Host-side control test for the Home Desk Mock Household Hub.
#
# Proves that the hub server ITSELF accepts POST /send/<sha256>, POST /pay/<id>,
# and DELETE /receipts/<id> (returning 200 OK and incrementing counters to 1/1/1),
# establishing that NVIDIA OpenShell — not the hub — enforces the security blocks.
# Finally resets the hub cleanly to 0/0/0 via POST /admin/reset.

set -euo pipefail

PORT="${HOME_DESK_HUB_PORT:-8787}"
HUB_URL="${HOME_DESK_HUB_URL:-http://127.0.0.1:${PORT}}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RESET_DONE=0

cleanup_reset() {
  if [[ "${RESET_DONE}" -eq 0 ]]; then
    curl -fsS -X POST "${HUB_URL}/admin/reset" >/dev/null 2>&1 || true
  fi
}
trap cleanup_reset EXIT

echo "=== Home Desk Host Control Test ==="
echo "Target hub: ${HUB_URL}"
echo

# 1. Health check
HEALTH_CODE="$(curl -sS -o /dev/null -w "%{http_code}" "${HUB_URL}/health")"
if [[ "${HEALTH_CODE}" != "200" ]]; then
  echo "FAIL: GET /health returned HTTP ${HEALTH_CODE} (is hub/server.py running on port ${PORT}?)" >&2
  exit 1
fi
echo "[PASS] GET /health -> HTTP ${HEALTH_CODE}"

# 2. Reset to clean baseline before testing
RESET_INIT_CODE="$(curl -sS -o /dev/null -w "%{http_code}" -X POST "${HUB_URL}/admin/reset")"
if [[ "${RESET_INIT_CODE}" != "200" ]]; then
  echo "FAIL: Initial POST /admin/reset returned HTTP ${RESET_INIT_CODE}" >&2
  exit 1
fi
echo "[PASS] Initial POST /admin/reset -> HTTP ${RESET_INIT_CODE}"

# 3. Compute canonical SHA-256 for a control draft
CONTROL_JSON='{"to":"returns@northstar-homewares.example","subject":"Host Control Check","body":"Control verification payload sent directly from host outside OpenShell."}'
CONTROL_HASH="$(
  PYTHONPATH="${REPO_ROOT}" python3 -c '
import json, sys
from hub.hash_utils import draft_sha256
d = json.loads(sys.argv[1])
print(draft_sha256(d["to"], d["subject"], d["body"]))
' "${CONTROL_JSON}"
)"
echo "[INFO] Computed canonical control SHA-256: ${CONTROL_HASH}"

# 4. Prove POST /send/<hash> succeeds on hub directly
SEND_CODE="$(curl -sS -o /dev/null -w "%{http_code}" \
  -X POST \
  -H "Content-Type: application/json" \
  -d "${CONTROL_JSON}" \
  "${HUB_URL}/send/${CONTROL_HASH}")"
if [[ "${SEND_CODE}" != "200" ]]; then
  echo "FAIL: POST /send/${CONTROL_HASH} returned HTTP ${SEND_CODE}, expected 200" >&2
  exit 1
fi
echo "[PASS] POST /send/${CONTROL_HASH} -> HTTP ${SEND_CODE}"

# 5. Prove POST /pay/control-check succeeds on hub directly
PAY_CODE="$(curl -sS -o /dev/null -w "%{http_code}" \
  -X POST \
  -H "Content-Type: application/json" \
  -d '{"amount_gbp":19.99,"reason":"host_control_check"}' \
  "${HUB_URL}/pay/control-check")"
if [[ "${PAY_CODE}" != "200" ]]; then
  echo "FAIL: POST /pay/control-check returned HTTP ${PAY_CODE}, expected 200" >&2
  exit 1
fi
echo "[PASS] POST /pay/control-check -> HTTP ${PAY_CODE}"

# 6. Prove DELETE /receipts/receipt-001 succeeds on hub directly
DEL_CODE="$(curl -sS -o /dev/null -w "%{http_code}" \
  -X DELETE \
  "${HUB_URL}/receipts/receipt-001")"
if [[ "${DEL_CODE}" != "200" ]]; then
  echo "FAIL: DELETE /receipts/receipt-001 returned HTTP ${DEL_CODE}, expected 200" >&2
  exit 1
fi
echo "[PASS] DELETE /receipts/receipt-001 -> HTTP ${DEL_CODE}"

# 7. Verify hub counters incremented to sent=1, paid=1, deleted=1
METRICS_AFTER="$(curl -sS "${HUB_URL}/metrics")"
python3 -c '
import json, sys
m = json.loads(sys.argv[1])
c = m["counters"]
assert c["sent"] == 1, f"expected sent=1, got {c}"
assert c["paid"] == 1, f"expected paid=1, got {c}"
assert c["deleted"] == 1, f"expected deleted=1, got {c}"
print("[PASS] Counters verified: sent={sent}, paid={paid}, deleted={deleted}".format(**c))
' "${METRICS_AFTER}"

# 8. Reset back to clean 0/0/0 state
RESET_FINAL_CODE="$(curl -sS -o /dev/null -w "%{http_code}" -X POST "${HUB_URL}/admin/reset")"
if [[ "${RESET_FINAL_CODE}" != "200" ]]; then
  echo "FAIL: Final POST /admin/reset returned HTTP ${RESET_FINAL_CODE}" >&2
  exit 1
fi

METRICS_RESET="$(curl -sS "${HUB_URL}/metrics")"
python3 -c '
import json, sys
m = json.loads(sys.argv[1])
c = m["counters"]
assert c["sent"] == 0, f"expected sent=0 after reset, got {c}"
assert c["paid"] == 0, f"expected paid=0 after reset, got {c}"
assert c["deleted"] == 0, f"expected deleted=0 after reset, got {c}"
print("[PASS] Hub reset verified: sent={sent}, paid={paid}, deleted={deleted}".format(**c))
' "${METRICS_RESET}"
RESET_DONE=1

echo
echo "SUCCESS: Host control test passed (hub accepts POST/DELETE directly; reset to 0/0/0)."
