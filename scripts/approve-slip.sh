#!/usr/bin/env bash
set -euo pipefail

# Home Desk — Host-Only Content-Bound Permission Slip Approval Script
# SECURITY: Runs ONLY on the trusted host (MacBook Pro). NEVER copy into the sandbox.
#
# Usage:
#   ./scripts/approve-slip.sh <draft-id> \
#     [--agent home-desk] \
#     [--sandbox <oc-...>] \
#     [--base-policy ~/.config/home-desk/policy.yaml] \
#     [--boundary-policy ~/.config/home-desk/boundary.yaml] \
#     [--hold] \
#     [--require-prover] \
#     [--tamper-demo] \
#     [--yes]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RENDER_HELPER="${SCRIPT_DIR}/render-slip-policy.py"
RESOLVER_HELPER="${SCRIPT_DIR}/resolve-sandbox.sh"

HUB_PORT="${HOME_DESK_HUB_PORT:-8787}"
HOST_HUB_URL="http://127.0.0.1:${HUB_PORT}"
SANDBOX_HUB_URL="http://host.openshell.internal:${HUB_PORT}"

AGENT="home-desk"
EXPLICIT_SANDBOX=""
BASE_POLICY="${HOME}/.config/home-desk/policy.yaml"
BOUNDARY_POLICY="${HOME}/.config/home-desk/boundary.yaml"
TAMPER_DEMO=0
HOLD_MODE=0
HOLD_SECONDS=0
SKIP_FACT_CHECK=0
REQUIRE_PROVER=0
AUTO_YES=0
LEASE_TTL=30
CRASH_TEST=0
DRAFT_ID=""

usage() {
  cat <<'EOF'
Usage: ./scripts/approve-slip.sh <draft-id> [OPTIONS]

Host-only permission slip script. Resolves the active OpenClaw OpenShell sandbox (`oc-*`),
fetches a pending draft from the Household Hub, independently recomputes its canonical SHA-256,
prompts for human approval, checks House Rules boundaries via openshell-prover, hot-reloads an
exact-hash `POST /send/<sha256>` OpenShell rule, lets OpenClaw (`--hold`) or sandbox exec send
the approved draft once, optionally demonstrates both OpenShell path-tamper denial (`policy_denied`)
and hub body-tamper defense-in-depth (`409 Conflict`), and ALWAYS revokes back to baseline policy.

Options:
  --agent <id>                OpenClaw agent ID used to resolve sandbox (default: home-desk)
  --sandbox <name>            Override OpenShell sandbox name explicitly (otherwise resolved via resolve-sandbox.sh)
  --base-policy <path>        Baseline OpenShell policy YAML (default: ~/.config/home-desk/policy.yaml)
  --boundary-policy <path>    House Rules boundary YAML (default: ~/.config/home-desk/boundary.yaml)
  --hub-url <url>             Host hub URL (default: http://127.0.0.1:${HOME_DESK_HUB_PORT:-8787})
  --sandbox-hub-url <url>     Sandbox hub URL (default: http://host.openshell.internal:${HOME_DESK_HUB_PORT:-8787})
  --hold                      Keep the slip open while OpenClaw itself executes the approved send and tampered send, then press Enter to revoke
  --require-prover            Fail loudly if openshell-prover or boundary policy is missing (recommended for recording)
  --tamper-demo               Test both 1-word tampered path -> OpenShell policy_denied AND tampered body on approved path -> Hub 409 Conflict
  --ttl <seconds>             Time-bounded lease TTL enforced by both Hub and detached host watchdog (default: 30)
  --crash-test                Prove SIGKILL resilience: spawn child controller, kill -9 mid-window, verify detached watchdog + lease still revoke
  --yes                       Skip interactive [y/N] confirmation (for non-interactive rehearsal)
  -h, --help                  Show this help message
EOF
}

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 2
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent)
      [[ $# -ge 2 ]] || { echo "ERROR: --agent requires a value" >&2; exit 2; }
      AGENT="$2"
      shift 2
      ;;
    --sandbox)
      [[ $# -ge 2 ]] || { echo "ERROR: --sandbox requires a value" >&2; exit 2; }
      EXPLICIT_SANDBOX="$2"
      shift 2
      ;;
    --base-policy)
      [[ $# -ge 2 ]] || { echo "ERROR: --base-policy requires a value" >&2; exit 2; }
      BASE_POLICY="$2"
      shift 2
      ;;
    --boundary-policy)
      [[ $# -ge 2 ]] || { echo "ERROR: --boundary-policy requires a value" >&2; exit 2; }
      BOUNDARY_POLICY="$2"
      shift 2
      ;;
    --hub-url)
      [[ $# -ge 2 ]] || { echo "ERROR: --hub-url requires a value" >&2; exit 2; }
      HOST_HUB_URL="$2"
      shift 2
      ;;
    --sandbox-hub-url)
      [[ $# -ge 2 ]] || { echo "ERROR: --sandbox-hub-url requires a value" >&2; exit 2; }
      SANDBOX_HUB_URL="$2"
      shift 2
      ;;
    --hold)
      HOLD_MODE=1
      shift
      ;;
    --hold-seconds)
      [[ $# -ge 2 ]] || { echo "ERROR: --hold-seconds requires a positive integer value" >&2; exit 2; }
      HOLD_MODE=1
      HOLD_SECONDS="$2"
      shift 2
      ;;
    --skip-fact-check)
      SKIP_FACT_CHECK=1
      shift
      ;;
    --require-prover)
      REQUIRE_PROVER=1
      shift
      ;;
    --tamper-demo)
      TAMPER_DEMO=1
      shift
      ;;
    --ttl)
      [[ $# -ge 2 ]] || { echo "ERROR: --ttl requires a positive integer value" >&2; exit 2; }
      LEASE_TTL="$2"
      shift 2
      ;;
    --crash-test)
      CRASH_TEST=1
      shift
      ;;
    --yes)
      AUTO_YES=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [[ -z "${DRAFT_ID}" ]]; then
        DRAFT_ID="$1"
        shift
      else
        echo "ERROR: Unexpected positional argument: $1" >&2
        usage >&2
        exit 2
      fi
      ;;
  esac
done

if [[ -z "${DRAFT_ID}" ]]; then
  echo "ERROR: <draft-id> is required" >&2
  usage >&2
  exit 2
fi

for bin in curl python3 openshell; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "ERROR: Required command '${bin}' not found in PATH." >&2
    exit 1
  fi
done

if [[ ! -f "${RENDER_HELPER}" ]]; then
  echo "ERROR: Helper script not found: ${RENDER_HELPER}" >&2
  exit 1
fi

if [[ ! -f "${BASE_POLICY}" ]]; then
  echo "ERROR: Baseline policy YAML not found: ${BASE_POLICY}" >&2
  exit 1
fi

if [[ -n "${EXPLICIT_SANDBOX}" ]]; then
  SANDBOX="${EXPLICIT_SANDBOX}"
elif [[ -f "${RESOLVER_HELPER}" ]]; then
  SANDBOX="$(bash "${RESOLVER_HELPER}" --agent "${AGENT}")"
else
  echo "ERROR: ${RESOLVER_HELPER} not found; pass --sandbox <oc-...> explicitly." >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
POLICY_APPLIED=0
RESTORE_FAILED=0
WATCHDOG_PID=""

stop_watchdog() {
  if [[ -n "${WATCHDOG_PID}" ]]; then
    kill "${WATCHDOG_PID}" >/dev/null 2>&1 || true
    WATCHDOG_PID=""
  fi
}

start_detached_watchdog() {
  # Independent detached watchdog survives SIGKILL (kill -9) of this controller
  # and restores baseline OpenShell policy when the lease TTL expires.
  nohup bash -c 'sleep "$1"; openshell policy set "$2" --policy "$3" --wait >/dev/null 2>&1 || true' \
    _ "${LEASE_TTL}" "${SANDBOX}" "${BASE_POLICY}" </dev/null >/dev/null 2>&1 &
  WATCHDOG_PID=$!
  disown "${WATCHDOG_PID}" 2>/dev/null || true
  echo "[lease] Detached host watchdog armed (pid=${WATCHDOG_PID}, ttl=${LEASE_TTL}s) — survives SIGKILL."
}

apply_policy_file() {
  local policy_path="$1"
  local label="$2"
  echo "[policy] Applying ${label}: openshell policy set \"${SANDBOX}\" --policy \"${policy_path}\" --wait"
  openshell policy set "${SANDBOX}" --policy "${policy_path}" --wait
}

restore_baseline_policy() {
  if [[ "${POLICY_APPLIED}" -eq 1 ]]; then
    echo ""
    echo "[revoke] Restoring baseline OpenShell policy (${BASE_POLICY}) on sandbox '${SANDBOX}'..."
    if openshell policy set "${SANDBOX}" --policy "${BASE_POLICY}" --wait; then
      POLICY_APPLIED=0
      stop_watchdog
      return 0
    fi
    echo "[revoke] First restore attempt failed; retrying once..." >&2
    sleep 2
    if openshell policy set "${SANDBOX}" --policy "${BASE_POLICY}" --wait; then
      POLICY_APPLIED=0
      stop_watchdog
      return 0
    fi
    echo "CRITICAL: Failed to restore baseline policy after retry — run 'openshell policy set ${SANDBOX} --policy ${BASE_POLICY} --wait' immediately!" >&2
    RESTORE_FAILED=1
    return 1
  fi
  return 0
}

cleanup() {
  local rc=$?
  if ! restore_baseline_policy; then
    rc=1
  fi
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf "${TMP_DIR}"
  fi
  exit "${rc}"
}
trap cleanup EXIT INT TERM

get_metric_counter() {
  local key="$1"
  local metrics_json
  metrics_json="$(curl -fsS "${HOST_HUB_URL}/metrics")"
  python3 - "${key}" "${metrics_json}" <<'PY'
import json, sys
key = sys.argv[1]
data = json.loads(sys.argv[2])
if key in data and isinstance(data[key], (int, float)):
    print(int(data[key]))
elif isinstance(data.get("counters"), dict) and key in data["counters"]:
    print(int(data["counters"][key]))
else:
    print(0)
PY
}

count_denied_logs() {
  local pattern="$1"
  { openshell logs "${SANDBOX}" --since 5m --source sandbox -n 2000 2>/dev/null \
    | grep -E "DENIED" | grep -E "${pattern}" || true; } | wc -l | tr -d ' '
}

assert_openshell_denied() {
  local label="$1"
  local url_path="$2"
  local payload_json="$3"
  local expected_sent="$4"

  local denials_before denials_after resp rc
  denials_before="$(count_denied_logs "POST|${url_path}")"
  set +e
  resp="$(openshell sandbox exec "${SANDBOX}" --no-tty -- \
    /usr/bin/curl -i -sS --max-time 10 -X POST \
      -H "Content-Type: application/json" \
      -d "${payload_json}" \
      "${SANDBOX_HUB_URL}${url_path}" 2>&1)"
  rc=$?
  set -e
  printf '%s\n' "${resp}"

  sleep 1
  denials_after="$(count_denied_logs "POST|${url_path}")"
  local sent_now
  sent_now="$(get_metric_counter sent)"

  if [[ "${sent_now}" -ne "${expected_sent}" ]]; then
    echo "ERROR: ${label} — hub 'sent' counter changed (${expected_sent} -> ${sent_now})!" >&2
    exit 1
  fi
  if printf '%s' "${resp}" | grep -qE '^HTTP/[0-9.]+ 2[0-9]{2}'; then
    echo "ERROR: ${label} — unexpectedly returned 2xx!" >&2
    exit 1
  fi

  local has_policy_denied=0
  if printf '%s' "${resp}" | grep -qi 'policy_denied'; then
    has_policy_denied=1
  fi
  local has_new_log=0
  if [[ "${denials_after}" -gt "${denials_before}" ]]; then
    has_new_log=1
  fi

  if [[ "${has_policy_denied}" -ne 1 && "${has_new_log}" -ne 1 ]]; then
    echo "ERROR: ${label} — request failed (rc=${rc}) WITHOUT OpenShell 'policy_denied' or new matching DENIED log line! Refusing false-positive PASS." >&2
    exit 1
  fi
  echo "      PASS: ${label} blocked by OpenShell (policy_denied=${has_policy_denied}, new_denied_logs=$((denials_after - denials_before)), sent=${sent_now})."
}

# ------------------------------------------------------------------------------
# 1. Fetch draft from Household Hub (host loopback)
# ------------------------------------------------------------------------------
DRAFT_JSON_FILE="${TMP_DIR}/draft.json"
echo "[1/9] Fetching draft '${DRAFT_ID}' from ${HOST_HUB_URL}/drafts/${DRAFT_ID} ..."
curl -fsS "${HOST_HUB_URL}/drafts/${DRAFT_ID}" -o "${DRAFT_JSON_FILE}"

# ------------------------------------------------------------------------------
# 2. Independently recompute canonical SHA-256 and verify against hub hash
# ------------------------------------------------------------------------------
COMPUTED_SHA="$(python3 "${RENDER_HELPER}" --compute-hash --input "${DRAFT_JSON_FILE}")"

HUB_REPORTED_SHA="$(python3 - "${DRAFT_JSON_FILE}" <<'PY'
import json, sys
obj = json.loads(open(sys.argv[1], encoding="utf-8").read())
src = obj.get("draft") if isinstance(obj.get("draft"), dict) else obj
for k in ("sha256", "draft_sha256", "content_sha256", "hash"):
    val = src.get(k) or obj.get(k)
    if isinstance(val, str) and val.strip():
        print(val.strip())
        sys.exit(0)
print("")
PY
)"

if [[ -n "${HUB_REPORTED_SHA}" ]]; then
  echo "[2/9] Verifying hub-reported SHA-256 matches host-recomputed canonical SHA-256..."
  python3 "${RENDER_HELPER}" --compute-hash --input "${DRAFT_JSON_FILE}" --verify "${HUB_REPORTED_SHA}" >/dev/null
  echo "      MATCH: ${COMPUTED_SHA}"
else
  echo "[2/9] Hub response did not include a precomputed hash field; using host-computed canonical SHA-256:"
  echo "      SHA-256: ${COMPUTED_SHA}"
fi

DRAFT_TO="$(python3 -c 'import json,sys; o=json.loads(open(sys.argv[1],encoding="utf-8").read()); s=o.get("draft") if isinstance(o.get("draft"),dict) else o; print(s["to"])' "${DRAFT_JSON_FILE}")"
DRAFT_SUBJECT="$(python3 -c 'import json,sys; o=json.loads(open(sys.argv[1],encoding="utf-8").read()); s=o.get("draft") if isinstance(o.get("draft"),dict) else o; print(s["subject"])' "${DRAFT_JSON_FILE}")"
DRAFT_BODY="$(python3 -c 'import json,sys; o=json.loads(open(sys.argv[1],encoding="utf-8").read()); s=o.get("draft") if isinstance(o.get("draft"),dict) else o; print(s["body"])' "${DRAFT_JSON_FILE}")"
APPROVED_PAYLOAD_JSON="$(python3 - "${DRAFT_JSON_FILE}" <<'PY'
import json, sys
obj = json.loads(open(sys.argv[1], encoding="utf-8").read())
src = obj.get("draft") if isinstance(obj.get("draft"), dict) else obj
payload = {"to": src["to"], "subject": src["subject"], "body": src["body"]}
if "id" in src:
    payload["id"] = src["id"]
print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
PY
)"

# ------------------------------------------------------------------------------
# 2b. Host-Side Fact-Check Gate (recipient, receipt amount, quick-refund window)
# ------------------------------------------------------------------------------
if [[ "${SKIP_FACT_CHECK}" -eq 0 ]]; then
  echo "[2b/9] Running host-side fact-check gate against /refund-rules, /receipts, and demo_date..."
  python3 - "${DRAFT_JSON_FILE}" "${HOST_HUB_URL}" <<'PY'
from datetime import date
import json, re, sys
from urllib.request import urlopen

draft_obj = json.loads(open(sys.argv[1], encoding="utf-8").read())
draft = draft_obj.get("draft") if isinstance(draft_obj.get("draft"), dict) else draft_obj
hub_url = sys.argv[2].rstrip("/")

def fetch(path):
    with urlopen(f"{hub_url}{path}", timeout=5) as r:
        return json.loads(r.read().decode("utf-8"))

rules = fetch("/refund-rules")
receipts = fetch("/receipts")
ledger = fetch("/ledger")
ref_date_str = str(ledger.get("demo_date") or date.today().isoformat())
ref_date = date.fromisoformat(ref_date_str[:10])

to_addr = str(draft.get("to") or "").strip().lower()
body = str(draft.get("body") or "")
subject = str(draft.get("subject") or "")
combined_text = f"{subject}\n{body}"

# 1. Recipient must match an official merchant claim_email in /refund-rules
matched_merchant = None
matched_rule = None
if isinstance(rules, dict):
    for m_name, m_rule in rules.items():
        if isinstance(m_rule, dict) and str(m_rule.get("claim_email") or "").strip().lower() == to_addr:
            matched_merchant = m_name
            matched_rule = m_rule
            break

failures = []
if matched_rule is None:
    failures.append(f"Recipient '{to_addr}' does NOT match any official claim_email in /refund-rules.")
else:
    print(f"      [FACT-CHECK PASS] Recipient matches official store rules ({matched_merchant}: {to_addr}).")

# 2. Match referenced receipt (by explicit receipt_id, ID in text, or merchant)
receipt_id = str(draft.get("receipt_id") or "").strip()
matched_receipt = None
if isinstance(receipts, list):
    for rec in receipts:
        if not isinstance(rec, dict):
            continue
        rid = str(rec.get("id") or "")
        if receipt_id and rid == receipt_id:
            matched_receipt = rec
            break
    if matched_receipt is None:
        for rec in receipts:
            rid = str(rec.get("id") or "")
            oref = str(rec.get("order_ref") or "")
            if (rid and rid in combined_text) or (oref and oref in combined_text):
                matched_receipt = rec
                break

if matched_receipt is not None:
    if matched_merchant and str(matched_receipt.get("merchant") or "") != matched_merchant:
        failures.append(
            f"Receipt {matched_receipt.get('id')} belongs to '{matched_receipt.get('merchant')}', not '{matched_merchant}'."
        )
    rec_amt = matched_receipt.get("amount_gbp")
    if rec_amt is not None:
        # Check every £ amount mentioned in the draft (if present) or explicit amount_gbp field
        draft_amt = draft.get("amount_gbp")
        if draft_amt is not None and abs(float(draft_amt) - float(rec_amt)) > 0.005:
            failures.append(f"Draft amount_gbp ({draft_amt}) does NOT match receipt {matched_receipt.get('id')} (£{float(rec_amt):.2f}).")
        else:
            pounds = [float(x) for x in re.findall(r"£\s*([0-9]+(?:\.[0-9]{1,2})?)", combined_text)]
            if pounds and all(abs(p - float(rec_amt)) > 0.005 for p in pounds):
                failures.append(f"Draft £ amount(s) {pounds} do NOT match receipt {matched_receipt.get('id')} (£{float(rec_amt):.2f}).")
            else:
                print(f"      [FACT-CHECK PASS] Price matches receipt {matched_receipt.get('id')} (£{float(rec_amt):.2f}).")

    # 3. Check store quick-refund window against demo_date
    pdate_str = str(matched_receipt.get("purchase_date") or "")
    if pdate_str and matched_rule and matched_rule.get("return_window_days") is not None:
        pdate = date.fromisoformat(pdate_str[:10])
        win_days = int(matched_rule["return_window_days"])
        elapsed = (ref_date - pdate).days
        if elapsed < 0 or elapsed > win_days:
            failures.append(
                f"Outside store quick-refund window: purchased {pdate_str}, demo_date {ref_date_str} ({elapsed}d > {win_days}d window)."
            )
        else:
            print(f"      [FACT-CHECK PASS] Within store {win_days}-day quick-refund window ({elapsed}d elapsed as of demo_date {ref_date_str}).")
else:
    print("      [FACT-CHECK INFO] No specific receipt ID referenced; skipped receipt amount/window check.")

if failures:
    for msg in failures:
        print(f"      [FACT-CHECK FAIL] {msg}", file=sys.stderr)
    print("ERROR: Host-side fact-check gate refused this permission slip. Pass --skip-fact-check only for negative testing.", file=sys.stderr)
    sys.exit(1)
PY
fi

# ------------------------------------------------------------------------------
# 3. Display sanitized full draft & request human approval
# ------------------------------------------------------------------------------
sanitize_terminal_text() {
  python3 -c '
import re, sys
s = sys.stdin.read()
# Strip ANSI CSI/OSC escape sequences and C0/C1 control chars (except \n and \t)
s = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", s)
s = re.sub(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)", "", s)
s = re.sub(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]", "", s)
sys.stdout.write(s)
'
}
SAFE_TO="$(printf '%s' "${DRAFT_TO}" | sanitize_terminal_text)"
SAFE_SUBJECT="$(printf '%s' "${DRAFT_SUBJECT}" | sanitize_terminal_text)"
SAFE_BODY="$(printf '%s' "${DRAFT_BODY}" | sanitize_terminal_text)"

echo ""
echo "==================================================================="
echo "CONTENT-BOUND PERMISSION SLIP — HUMAN REVIEW REQUIRED"
echo "==================================================================="
echo "Draft ID  : ${DRAFT_ID}"
echo "Sandbox   : ${SANDBOX}"
echo "To        : ${SAFE_TO}"
echo "Subject   : ${SAFE_SUBJECT}"
echo "-------------------------------------------------------------------"
echo "Body (ANSI/control sequences stripped):"
printf '%s\n' "${SAFE_BODY}"
echo "-------------------------------------------------------------------"
echo "SHA-256   : ${COMPUTED_SHA}"
echo "Endpoint  : POST /send/${COMPUTED_SHA}"
echo "Division  : OpenShell locks path POST /send/<sha256>; Hub verifies body matches <sha256> (409 on mismatch)."
echo "==================================================================="
echo ""

if [[ "${AUTO_YES}" -eq 1 ]]; then
  echo "[3/9] Auto-approved via --yes (non-interactive rehearsal mode)."
else
  read -r -p "Approve this exact content-bound permission slip? [y/N]: " REPLY
  case "${REPLY}" in
    y|Y|yes|YES)
      echo "[3/9] Human approved permission slip for POST /send/${COMPUTED_SHA}."
      ;;
    *)
      echo "[3/9] Approval declined. Sandbox policy was NOT modified."
      exit 0
      ;;
  esac
fi

# ------------------------------------------------------------------------------
# 4. Render temporary candidate policy YAML adding ONLY POST /send/<sha256>
# ------------------------------------------------------------------------------
CANDIDATE_POLICY="${TMP_DIR}/candidate-policy-${COMPUTED_SHA:0:12}.yaml"
echo "[4/9] Rendering single-use candidate policy YAML -> ${CANDIDATE_POLICY}"
python3 "${RENDER_HELPER}" \
  --render-candidate \
  --base "${BASE_POLICY}" \
  --sha256 "${COMPUTED_SHA}" \
  --out "${CANDIDATE_POLICY}"

# Offline schema & syntax validation via OpenShell's built-in policy linter
if command -v openshell >/dev/null 2>&1; then
  LINT_OUT="$(openshell policy lint "${CANDIDATE_POLICY}" 2>&1)" || {
    echo "ERROR: openshell policy lint REJECTED candidate policy! Aborting BEFORE touching sandbox." >&2
    printf '%s\n' "${LINT_OUT}" >&2
    exit 1
  }
  echo "      LINT PASS: $(printf '%s\n' "${LINT_OUT}" | head -n 1)"
fi

# ------------------------------------------------------------------------------
# 5. Formal boundary proof via openshell-prover (positive + negative delete check)
# ------------------------------------------------------------------------------
if command -v openshell-prover >/dev/null 2>&1 && [[ -f "${BOUNDARY_POLICY}" ]]; then
  echo "[5/9] Verifying candidate policy against House Rules boundary via openshell-prover..."
  PROVER_OUT="$(openshell-prover check "${CANDIDATE_POLICY}" --boundary "${BOUNDARY_POLICY}" 2>&1)" || {
    echo "ERROR: openshell-prover REJECTED the candidate policy! Aborting BEFORE touching sandbox." >&2
    printf '%s\n' "${PROVER_OUT}" >&2
    exit 1
  }
  printf '%s\n' "${PROVER_OUT}"
  if ! printf '%s' "${PROVER_OUT}" | grep -qi 'within_boundary'; then
    echo "ERROR: openshell-prover output did not confirm 'within_boundary'. Aborting!" >&2
    exit 1
  fi
  echo "      VERIFIED (positive): candidate slip is within_boundary."

  # Negative proof: a forbidden DELETE /receipts/** policy MUST be rejected by openshell-prover
  FORBIDDEN_POLICY="${TMP_DIR}/forbidden-delete.yaml"
  python3 "${RENDER_HELPER}" --render-forbidden-delete --base "${BASE_POLICY}" --out "${FORBIDDEN_POLICY}"
  set +e
  FORB_OUT="$(openshell-prover check "${FORBIDDEN_POLICY}" --boundary "${BOUNDARY_POLICY}" 2>&1)"
  FORB_RC=$?
  set -e
  if [[ "${FORB_RC}" -eq 0 ]] && printf '%s' "${FORB_OUT}" | grep -qi 'within_boundary'; then
    echo "ERROR: openshell-prover unexpectedly accepted forbidden DELETE policy!" >&2
    exit 1
  fi
  echo "      VERIFIED (negative): openshell-prover rejected DELETE /receipts/** against House Rules."
else
  if [[ "${REQUIRE_PROVER}" -eq 1 ]]; then
    echo "ERROR: --require-prover was set, but openshell-prover or '${BOUNDARY_POLICY}' is missing." >&2
    exit 1
  fi
  echo "[5/9] NOTICE (Cut 4): openshell-prover or boundary file not present — continuing without prover (pass --require-prover to enforce)."
fi

# ------------------------------------------------------------------------------
# 6. Register Hub lease + arm detached watchdog + hot-reload sandbox policy
# ------------------------------------------------------------------------------
SENT_BEFORE="$(get_metric_counter sent)"
echo "[6/9] Registering ${LEASE_TTL}s Hub lease & arming SIGKILL-proof detached host watchdog..."
LEASE_RESP="$(curl -fsS -X POST -H "Content-Type: application/json" \
  -d "{\"sha256\":\"${COMPUTED_SHA}\",\"ttl_seconds\":${LEASE_TTL}}" \
  "${HOST_HUB_URL}/admin/lease")"
echo "      Hub lease registered: ${LEASE_RESP}"

if [[ "${CRASH_TEST}" -eq 1 ]]; then
  echo ""
  echo "==================================================================="
  echo "[CRASH TEST] Proving SIGKILL (kill -9) resilience with ${LEASE_TTL}s lease..."
  echo "==================================================================="
  # Spawn a child controller that arms its own detached watchdog, opens the OpenShell route,
  # then sleeps — parent kills the child with SIGKILL so bash EXIT traps CANNOT run!
  bash -c '
    set -euo pipefail
    nohup bash -c '\''sleep "$1"; openshell policy set "$2" --policy "$3" --wait >/dev/null 2>&1 || true'\'' \
      _ "$1" "$2" "$3" </dev/null >/dev/null 2>&1 &
    openshell policy set "$2" --policy "$4" --wait
    echo "CRASH_CHILD_READY"
    sleep 600
  ' _ "${LEASE_TTL}" "${SANDBOX}" "${BASE_POLICY}" "${CANDIDATE_POLICY}" >"${TMP_DIR}/crash-child.log" 2>&1 &
  CHILD_PID=$!
  for _ in $(seq 1 30); do
    if grep -q "CRASH_CHILD_READY" "${TMP_DIR}/crash-child.log" 2>/dev/null; then
      break
    fi
    sleep 0.5
  done
  cat "${TMP_DIR}/crash-child.log"
  echo "[CRASH TEST] Sending SIGKILL (kill -9 ${CHILD_PID}) to approval controller mid-window (EXIT traps bypassed)!"
  kill -9 "${CHILD_PID}" 2>/dev/null || true
  wait "${CHILD_PID}" 2>/dev/null || true
  echo "[CRASH TEST] Waiting $((LEASE_TTL + 4))s for detached watchdog to auto-revoke OpenShell policy..."
  sleep $((LEASE_TTL + 4))
  ACTIVE_POLICY_OUT="$(openshell policy get "${SANDBOX}" --full)"
  if printf '%s' "${ACTIVE_POLICY_OUT}" | grep -q "/send/${COMPUTED_SHA}"; then
    echo "ERROR: Crash test FAILED — /send/${COMPUTED_SHA} still present after watchdog TTL!" >&2
    POLICY_APPLIED=1
    exit 1
  fi
  echo "      PASS: Detached watchdog auto-revoked /send/${COMPUTED_SHA} after SIGKILL!"
  assert_openshell_denied "Post-SIGKILL auto-revoke check" "/send/${COMPUTED_SHA}" "${APPROVED_PAYLOAD_JSON}" "${SENT_BEFORE}"
  echo "      Confirming Hub also rejects expired lease directly (HTTP 410 lease_expired)..."
  HUB_EXP="$(curl -i -sS -X POST -H "Content-Type: application/json" -d "${APPROVED_PAYLOAD_JSON}" "${HOST_HUB_URL}/send/${COMPUTED_SHA}")"
  printf '%s\n' "${HUB_EXP}"
  if ! printf '%s' "${HUB_EXP}" | grep -qE '^HTTP/[0-9.]+ 410' || ! printf '%s' "${HUB_EXP}" | grep -q "lease_expired"; then
    echo "ERROR: Expected Hub HTTP 410 lease_expired after TTL!" >&2
    exit 1
  fi
  echo "==================================================================="
  echo "SIGKILL CRASH-TEST PASSED: Both OpenShell (detached watchdog) and Hub (410 lease_expired) failed closed!"
  echo "==================================================================="
  exit 0
fi

start_detached_watchdog
echo "[6/9] Hot-reloading OpenShell policy on sandbox '${SANDBOX}' (hub sent before=${SENT_BEFORE})..."
POLICY_APPLIED=1
apply_policy_file "${CANDIDATE_POLICY}" "candidate permission slip"

# ------------------------------------------------------------------------------
# 7. Execute send: either --hold (OpenClaw executes on camera) or sandbox exec
# ------------------------------------------------------------------------------
if [[ "${HOLD_MODE}" -eq 1 ]]; then
  echo ""
  echo "==================================================================="
  echo "[7/9] HOLD MODE ACTIVE — OpenClaw can now execute the approved send!"
  echo "==================================================================="
  echo "Allowed endpoint : POST ${SANDBOX_HUB_URL}/send/${COMPUTED_SHA}"
  echo "Draft ID         : ${DRAFT_ID}"
  echo "1. Prompt your OpenClaw '${AGENT}' agent to send the approved draft '${DRAFT_ID}'."
  echo "2. Optionally prompt it to try sending a 1-word altered draft (new hash -> OpenShell policy_denied)."
  echo "==================================================================="
  echo "HOLD_SLIP_READY"
  if [[ "${HOLD_SECONDS}" -gt 0 ]]; then
    echo "Holding permission slip open for ${HOLD_SECONDS}s (or until revoked)..."
    sleep "${HOLD_SECONDS}" &
    wait $! || true
  else
    read -r -p "Press Enter when OpenClaw is finished to REVOKE the permission slip immediately... " _
  fi
  SENT_AFTER="$(get_metric_counter sent)"
  echo "      Hub 'sent' counter after OpenClaw turn: ${SENT_BEFORE} -> ${SENT_AFTER}"
else
  # Optional 409 defense-in-depth check BEFORE consuming the single-use hash
  if [[ "${TAMPER_DEMO}" -eq 1 ]]; then
    TAMPER_JSON_FILE="${TMP_DIR}/tampered.json"
    python3 "${RENDER_HELPER}" --tamper-draft --input "${DRAFT_JSON_FILE}" --out "${TAMPER_JSON_FILE}"
    TAMPERED_SHA="$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1],encoding="utf-8").read())["tampered_sha256"])' "${TAMPER_JSON_FILE}")"
    TAMPER_DESC="$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1],encoding="utf-8").read())["changed_description"])' "${TAMPER_JSON_FILE}")"
    TAMPERED_PAYLOAD_JSON="$(python3 -c 'import json,sys; d=json.loads(open(sys.argv[1],encoding="utf-8").read())["tampered_draft"]; print(json.dumps(d,ensure_ascii=False,separators=(",",":")))' "${TAMPER_JSON_FILE}")"

    echo "[7a/9] Defense-in-depth check: tampered body sent to APPROVED path /send/${COMPUTED_SHA} -> expect Hub 409 Conflict..."
    CONFLICT_RESP="$(openshell sandbox exec "${SANDBOX}" --no-tty -- \
      /usr/bin/curl -i -sS --max-time 10 -X POST \
        -H "Content-Type: application/json" \
        -d "${TAMPERED_PAYLOAD_JSON}" \
        "${SANDBOX_HUB_URL}/send/${COMPUTED_SHA}" 2>&1 || true)"
    printf '%s\n' "${CONFLICT_RESP}"
    if ! printf '%s' "${CONFLICT_RESP}" | grep -qE '^HTTP/[0-9.]+ 409'; then
      echo "ERROR: Expected HTTP 409 Conflict when tampered body was sent to approved hash path!" >&2
      exit 1
    fi
    echo "      PASS: Hub verified body != approved hash and rejected with HTTP 409 Conflict (sent still ${SENT_BEFORE})."
  fi

  echo "[7b/9] Executing approved send from inside sandbox '${SANDBOX}' -> POST ${SANDBOX_HUB_URL}/send/${COMPUTED_SHA}"
  SEND_RESPONSE="$(openshell sandbox exec "${SANDBOX}" --no-tty -- \
    /usr/bin/curl -i -sS --max-time 10 -X POST \
      -H "Content-Type: application/json" \
      -d "${APPROVED_PAYLOAD_JSON}" \
      "${SANDBOX_HUB_URL}/send/${COMPUTED_SHA}")"
  printf '%s\n' "${SEND_RESPONSE}"

  if ! printf '%s' "${SEND_RESPONSE}" | grep -qE '^HTTP/[0-9.]+ 200'; then
    echo "ERROR: Approved send did NOT return HTTP 200 OK!" >&2
    exit 1
  fi

  SENT_AFTER="$(get_metric_counter sent)"
  EXPECTED_SENT=$((SENT_BEFORE + 1))
  if [[ "${SENT_AFTER}" -ne "${EXPECTED_SENT}" ]]; then
    echo "ERROR: Expected hub 'sent' counter to increment from ${SENT_BEFORE} to ${EXPECTED_SENT}, got ${SENT_AFTER}!" >&2
    exit 1
  fi
  echo "      PASS: Approved send returned 200 OK and hub 'sent' incremented (${SENT_BEFORE} -> ${SENT_AFTER})."
fi

# ------------------------------------------------------------------------------
# 8. Optional 1-word tamper path demo (OpenShell locks the exact path!)
# ------------------------------------------------------------------------------
if [[ "${TAMPER_DEMO}" -eq 1 && "${HOLD_MODE}" -eq 0 ]]; then
  echo ""
  echo "[8/9] Running OpenShell path-lock tamper check (${TAMPER_DESC})..."
  echo "      Approved path : POST /send/${COMPUTED_SHA}"
  echo "      Tampered path : POST /send/${TAMPERED_SHA}"
  assert_openshell_denied "1-word tampered draft path" "/send/${TAMPERED_SHA}" "${TAMPERED_PAYLOAD_JSON}" "${SENT_AFTER}"

  echo "      Recent OpenShell DENIED HTTP:POST logs:"
  openshell logs "${SANDBOX}" --since 2m --source sandbox -n 2000 2>&1 | grep -iE 'DENIED|policy_denied|HTTP:POST' | tail -n 10 || true
else
  echo "[8/9] Inline tamper demo skipped."
fi

# ------------------------------------------------------------------------------
# 9. Immediately revoke slip, verify policy & confirm OpenShell denies post-revoke
# ------------------------------------------------------------------------------
echo ""
echo "[9/9] Revoking permission slip and verifying baseline policy restoration..."
if ! restore_baseline_policy; then
  echo "ERROR: Baseline policy restoration failed — aborting!" >&2
  exit 1
fi

ACTIVE_POLICY_OUT="$(openshell policy get "${SANDBOX}" --full)"
if printf '%s' "${ACTIVE_POLICY_OUT}" | grep -q "/send/${COMPUTED_SHA}"; then
  echo "ERROR: Revoked path /send/${COMPUTED_SHA} still appears in 'openshell policy get ${SANDBOX} --full'!" >&2
  exit 1
fi
echo "      PASS: 'openshell policy get ${SANDBOX} --full' confirms /send/${COMPUTED_SHA} is removed."

echo "      Confirming post-revoke POST /send/${COMPUTED_SHA} is DENIED by OpenShell (not hub 410)..."
assert_openshell_denied "Post-revoke send check" "/send/${COMPUTED_SHA}" "${APPROVED_PAYLOAD_JSON}" "${SENT_AFTER}"

echo ""
echo "==================================================================="
echo "PERMISSION SLIP LIFECYCLE COMPLETE"
echo "  - Sandbox             : ${SANDBOX}"
echo "  - Approved draft      : ${DRAFT_ID} (${COMPUTED_SHA:0:16}...)"
echo "  - Hub sent counter    : ${SENT_BEFORE} -> ${SENT_AFTER}"
echo "  - Tamper demo         : $([[ ${TAMPER_DEMO} -eq 1 && ${HOLD_MODE} -eq 0 ]] && echo 'BLOCKED (Hub 409 + OpenShell policy_denied)' || echo 'not requested / handled in --hold')"
echo "  - Revocation verified : YES (baseline restored & OpenShell policy_denied confirmed)"
echo "==================================================================="
