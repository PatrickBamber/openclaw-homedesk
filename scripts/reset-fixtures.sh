#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

HUB_PORT="${HOME_DESK_HUB_PORT:-8787}"
HUB_URL="http://127.0.0.1:${HUB_PORT}/admin/reset"

echo "[reset-fixtures] Attempting hub reset via POST ${HUB_URL}..."
if command -v curl >/dev/null 2>&1 && curl -fsS -X POST "${HUB_URL}" >/dev/null 2>&1; then
    echo "[reset-fixtures] Hub reset succeeded."
else
    echo "[reset-fixtures] Hub not reachable; removing only runtime/hub-state.json (preserving evidence and trial reports)."
    rm -f "${REPO_ROOT}/runtime/hub-state.json"
fi

echo "[reset-fixtures] Verifying immutable fixtures..."
python3 "${REPO_ROOT}/scripts/verify-fixtures.py"
echo "[reset-fixtures] All fixtures verified."
