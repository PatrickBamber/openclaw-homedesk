#!/usr/bin/env bash
set -euo pipefail

# Shared helper to resolve the exact NVIDIA OpenShell sandbox name (`oc-*`)
# owned by the dedicated OpenClaw `home-desk` agent.
# Fails loudly if zero or multiple sandboxes match so security checks never
# silently inspect a manually created or unrelated sandbox.

AGENT="home-desk"
EXPLICIT_SANDBOX=""

usage() {
  cat <<'EOF'
Usage: ./scripts/resolve-sandbox.sh [--agent <id>] [--sandbox <name>]

Resolves the active OpenShell sandbox name for the given OpenClaw agent using
`openclaw sandbox list --json`. Prints the single matching sandbox name on stdout.
EOF
}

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
  printf '%s\n' "${EXPLICIT_SANDBOX}"
  exit 0
fi

# Prefer the isolated Home Desk OpenClaw 2026.12.14 installation when present
# and the caller has not explicitly overridden OPENCLAW_STATE_DIR, so scripts
# never collide with any unrelated OpenClaw profile on the host.
if [[ -z "${OPENCLAW_STATE_DIR:-}" && -f "${HOME}/.openclaw-home-desk/openclaw.json" ]]; then
  export OPENCLAW_STATE_DIR="${HOME}/.openclaw-home-desk"
  export OPENCLAW_CONFIG_PATH="${HOME}/.openclaw-home-desk/openclaw.json"
  if [[ -d "${HOME}/.local/share/home-desk-openclaw/node_modules/.bin" ]]; then
    export PATH="${HOME}/.local/share/home-desk-openclaw/node_modules/.bin:${PATH}"
  fi
fi

if ! command -v openclaw >/dev/null 2>&1; then
  echo "ERROR: 'openclaw' CLI not found on PATH; cannot resolve sandbox for agent '${AGENT}'." >&2
  exit 1
fi

RAW_JSON="$(openclaw sandbox list --json)" || {
  echo "ERROR: 'openclaw sandbox list --json' failed." >&2
  exit 1
}

python3 - "${AGENT}" "${RAW_JSON}" <<'PY'
import json
import sys

agent_id = sys.argv[1]
raw = sys.argv[2]

try:
    data = json.loads(raw)
except json.JSONDecodeError as exc:
    print(f"ERROR: Could not parse 'openclaw sandbox list --json' output: {exc}", file=sys.stderr)
    sys.exit(1)

items = data if isinstance(data, list) else (
    data.get("containers")
    or data.get("sandboxes")
    or data.get("items")
    or []
)
if not isinstance(items, list):
    print("ERROR: Unexpected JSON structure from 'openclaw sandbox list --json'.", file=sys.stderr)
    sys.exit(1)

matches = []
for entry in items:
    if not isinstance(entry, dict):
        continue
    backend = str(entry.get("backendId") or entry.get("backend") or entry.get("runtime") or "").lower()
    entry_agent = str(entry.get("agent") or entry.get("agentId") or entry.get("agent_id") or "")
    session_key = str(entry.get("sessionKey") or entry.get("scopeKey") or "")
    name = (
        entry.get("sandboxName")
        or entry.get("sandbox")
        or entry.get("runtimeLabel")
        or entry.get("containerName")
        or entry.get("name")
        or entry.get("id")
        or ""
    )
    name = str(name).strip()
    if not name:
        continue
    agent_match = (entry_agent == agent_id) or (f"agent:{agent_id}" in session_key) or (session_key == agent_id)
    backend_ok = (not backend) or ("openshell" in backend)
    if agent_match and backend_ok:
        matches.append(name)

# Deduplicate preserving order
unique = list(dict.fromkeys(matches))
if len(unique) == 0:
    print(
        f"ERROR: No OpenShell sandbox found for OpenClaw agent '{agent_id}'. "
        f"Run one OpenClaw turn for '{agent_id}' first so the plugin creates its sandbox.",
        file=sys.stderr,
    )
    sys.exit(1)
if len(unique) > 1:
    print(
        f"ERROR: Multiple OpenShell sandboxes matched agent '{agent_id}': {unique}. "
        f"Pass --sandbox <name> explicitly or clean up stale sandboxes.",
        file=sys.stderr,
    )
    sys.exit(1)

print(unique[0])
PY
