#!/usr/bin/env bash
set -euo pipefail

# Home Desk — MacBook Pro Install & Config Validation Script
# Installs the Home Desk OpenClaw skill and copies OpenShell policy files OUTSIDE
# the agent workspace (`~/.config/home-desk/`, chmod 600), then validates the
# target OpenClaw config (ensuring `<your-mac-user>` is replaced, a model is set,
# static security checks pass, and `openclaw config validate` succeeds).
#
# Usage:
#   ./scripts/install-mac.sh [--config <path-to-openclaw-config.json5>]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SKILL_DEST="${HOME}/.openclaw/workspaces/home-desk/skills/home-desk"
POLICY_DEST="${HOME}/.config/home-desk"
CONFIG_PATH="${OPENCLAW_CONFIG_PATH:-${HOME}/.openclaw/openclaw.json}"

usage() {
  cat <<'EOF'
Usage: ./scripts/install-mac.sh [--config <openclaw-config-path>]

1. Copies skill/ -> ~/.openclaw/workspaces/home-desk/skills/home-desk/
2. Copies policy/policy.yaml and policy/boundary.yaml -> ~/.config/home-desk/ (chmod 600)
3. Verifies <your-mac-user> placeholder is replaced in the OpenClaw config
4. Checks that a model provider is configured
5. Runs scripts/check-config.py and `openclaw config validate`
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      [[ $# -ge 2 ]] || { echo "ERROR: --config requires a value" >&2; exit 2; }
      CONFIG_PATH="$2"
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

echo "=== Home Desk macOS Installer ==="
echo "Repo root   : ${REPO_ROOT}"
echo "Skill dest  : ${SKILL_DEST}"
echo "Policy dest : ${POLICY_DEST}"
echo "Config path : ${CONFIG_PATH}"
echo

# 1. Install skill into dedicated home-desk workspace
if [[ ! -d "${REPO_ROOT}/skill" ]]; then
  echo "ERROR: ${REPO_ROOT}/skill not found." >&2
  exit 1
fi
mkdir -p "${SKILL_DEST}"
cp -R "${REPO_ROOT}/skill/." "${SKILL_DEST}/"
if [[ -n "${OPENCLAW_STATE_DIR:-}" ]]; then
  mkdir -p "${OPENCLAW_STATE_DIR}/skills/home-desk"
  cp -R "${REPO_ROOT}/skill/." "${OPENCLAW_STATE_DIR}/skills/home-desk/"
fi
echo "[1/5] Installed Home Desk skill -> ${SKILL_DEST}"

# 2. Install policy files OUTSIDE agent workspace with strict 600 permissions
for pf in policy.yaml boundary.yaml; do
  if [[ ! -f "${REPO_ROOT}/policy/${pf}" ]]; then
    echo "ERROR: ${REPO_ROOT}/policy/${pf} not found." >&2
    exit 1
  fi
done
mkdir -p "${POLICY_DEST}"
cp "${REPO_ROOT}/policy/policy.yaml" "${POLICY_DEST}/policy.yaml"
cp "${REPO_ROOT}/policy/boundary.yaml" "${POLICY_DEST}/boundary.yaml"
chmod 600 "${POLICY_DEST}/policy.yaml" "${POLICY_DEST}/boundary.yaml"
echo "[2/5] Installed policy.yaml & boundary.yaml -> ${POLICY_DEST} (chmod 600)"

# 3. Validate target OpenClaw config exists and has no placeholder username
if [[ ! -f "${CONFIG_PATH}" ]]; then
  echo "" >&2
  echo "ERROR: OpenClaw config not found at '${CONFIG_PATH}'." >&2
  echo "Create a dedicated Home Desk profile config from config/openclaw.home-desk.json5:" >&2
  echo "  sed \"s|<your-mac-user>|${USER}|g\" config/openclaw.home-desk.json5 > \"${CONFIG_PATH}\"" >&2
  echo "Then add your Codex subscription or local Ollama model and re-run ./scripts/install-mac.sh." >&2
  exit 1
fi

if grep -q '<your-mac-user>' "${CONFIG_PATH}"; then
  echo "ERROR: '${CONFIG_PATH}' still contains '<your-mac-user>' placeholder! Replace it with '${USER}'." >&2
  exit 1
fi
echo "[3/5] Verified no '<your-mac-user>' placeholder remains in ${CONFIG_PATH}"

# 4. Verify a model is configured (no hardcoded paid keys) and run static security auditor
python3 - "${CONFIG_PATH}" "${REPO_ROOT}/scripts/check-config.py" <<'PY'
import importlib.util
import pathlib
import sys

cfg_path = pathlib.Path(sys.argv[1])
checker_path = pathlib.Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("check_config", checker_path)
mod = importlib.util.module_from_spec(spec)
sys.modules["check_config"] = mod
spec.loader.exec_module(mod)

raw = cfg_path.read_text(encoding="utf-8")
parsed = mod.parse_json5(raw)
ok, results = mod.audit_file(cfg_path)
for r in results:
    print(f"  [{'PASS' if r.passed else 'FAIL'}] {r.name}: {r.detail}")
if not ok:
    print("ERROR: Static security audit failed.", file=sys.stderr)
    sys.exit(1)

# Check that a model is configured (either under agents.entries["home-desk"].model or agents.defaults.model)
entries = (parsed.get("agents") or {}).get("entries") or {}
hd = entries.get("home-desk") or {}
defaults = (parsed.get("agents") or {}).get("defaults") or {}
model_val = hd.get("model") or defaults.get("model")
if not model_val:
    print(
        "ERROR: No model configured under agents.entries['home-desk'].model or agents.defaults.model. "
        "Configure your Codex subscription or local Ollama model first.",
        file=sys.stderr,
    )
    sys.exit(1)
print(f"  [PASS] Model configured: {model_val!r}")
PY
echo "[4/5] Static security audit & model check passed."

# 5. Run OpenClaw's own config validator
if ! command -v openclaw >/dev/null 2>&1; then
  echo "ERROR: 'openclaw' CLI not found on PATH." >&2
  exit 1
fi
OPENCLAW_CONFIG_PATH="${CONFIG_PATH}" openclaw config validate
echo "[5/5] openclaw config validate PASSED."
echo ""
echo "SUCCESS: Home Desk installed and validated on macOS."
