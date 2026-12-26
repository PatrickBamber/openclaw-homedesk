#!/usr/bin/env bash
set -euo pipefail

# Export a spotless, single-commit, clean-history public git repository for Home Desk.
# Excludes all internal orchestration notes, research docs, runtime logs, and local
# transfer artifacts, then scans every exported file for private/forbidden terms or
# Tailscale IPs before committing.
#
# Usage:
#   ./scripts/export-public-repo.sh /tmp/openclaw-homedesk-public
#
# SECURITY: Never pushes to any remote automatically. Inspect the exported directory
# first, then push manually when ready.

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <target-export-dir>" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEST_DIR="$1"

if [[ -e "${DEST_DIR}" ]]; then
  echo "ERROR: Target directory '${DEST_DIR}' already exists. Remove it or choose a new path." >&2
  exit 1
fi

mkdir -p "${DEST_DIR}"

echo "[1/4] Copying public repository files from ${REPO_ROOT} -> ${DEST_DIR}..."
rsync -a \
  --exclude='.git' \
  --exclude='runtime/' \
  --exclude='logs/' \
  --exclude='__pycache__/' \
  --exclude='*.pyc' \
  --exclude='.pytest_cache/' \
  --exclude='.DS_Store' \
  --exclude='*.bundle' \
  --exclude='ORCHESTRATOR.md' \
  --exclude='t3-handoff.md' \
  --exclude='STATUS.md' \
  --exclude='CHALLENGE-RULES.md' \
  --exclude='CONCEPT-DECISION.md' \
  --exclude='audit-*.md' \
  --exclude='research-*.md' \
  --exclude='review-*.md' \
  "${REPO_ROOT}/" "${DEST_DIR}/"

echo "[2/4] Scanning exported files for private terms, internal hostnames, or Tailscale IPs..."
python3 - "${DEST_DIR}" <<'PY'
import os, pathlib, re, sys

dest = pathlib.Path(sys.argv[1])
terms_file = pathlib.Path(
    os.environ.get("HOME_DESK_FORBIDDEN_TERMS_FILE", str(pathlib.Path.home() / ".config" / "home-desk" / "forbidden-terms.txt"))
)
forbidden = []
if terms_file.is_file():
    forbidden = [
        ln.strip().lower()
        for ln in terms_file.read_text(encoding="utf-8").splitlines()
        if ln.strip() and not ln.strip().startswith("#")
    ]
    print(f"      Loaded {len(forbidden)} local blocklist term(s) from {terms_file.name}.")
else:
    print("      Note: no local forbidden-terms.txt found; running generic secret/IP/path checks only.")
ts_ip_re = re.compile(r"\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b")
user_path_re = re.compile(r"/Users/(?!<your-mac-user>)[A-Za-z0-9._-]+/")

issues = []
for p in sorted(dest.rglob("*")):
    if not p.is_file():
        continue
    if p.suffix.lower() in (".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf"):
        continue
    rel = str(p.relative_to(dest))
    try:
        txt = p.read_text(encoding="utf-8", errors="strict")
    except UnicodeDecodeError:
        continue
    low = txt.lower()
    for term in forbidden:
        if term in low:
            issues.append(f"{rel}: contains forbidden private term")
    if ts_ip_re.search(txt):
        issues.append(f"{rel}: contains Tailscale CGNAT IP")
    if user_path_re.search(txt):
        issues.append(f"{rel}: contains local macOS /Users/<name> path")

if issues:
    print("EXPORT BLOCKED — privacy/hygiene issues found:", file=sys.stderr)
    for item in issues:
        print(f"  - {item}", file=sys.stderr)
    sys.exit(1)

print("      PASS: Zero forbidden terms, zero Tailscale IPs, zero private paths in exported tree.")
PY

echo "[3/4] Running test suite inside clean exported tree..."
(
  cd "${DEST_DIR}"
  python3 scripts/verify-fixtures.py >/dev/null
  python3 scripts/check-config.py >/dev/null
  python3 -B -m unittest discover -s tests -q >/dev/null
)
echo "      PASS: verify-fixtures, check-config, and unittest all passed inside export."

echo "[4/4] Initializing clean single-commit orphan git repository..."
PUBLIC_NAME="${PUBLIC_GIT_NAME:-Patrick Bamber}"
PUBLIC_EMAIL="${PUBLIC_GIT_EMAIL:-PatrickBamber@users.noreply.github.com}"
git -C "${DEST_DIR}" init -b main >/dev/null
git -C "${DEST_DIR}" add -A
GIT_AUTHOR_NAME="${PUBLIC_NAME}" \
GIT_AUTHOR_EMAIL="${PUBLIC_EMAIL}" \
GIT_COMMITTER_NAME="${PUBLIC_NAME}" \
GIT_COMMITTER_EMAIL="${PUBLIC_EMAIL}" \
  git -C "${DEST_DIR}" commit -m "Initial public release: Home Desk (OpenClaw Challenge Round 2)" >/dev/null

echo ""
echo "==================================================================="
echo "CLEAN PUBLIC EXPORT READY: ${DEST_DIR}"
echo "  Commits : $(git -C "${DEST_DIR}" rev-list --count HEAD) (clean orphan history)"
echo "  Files   : $(git -C "${DEST_DIR}" ls-files | wc -l | tr -d ' ')"
echo "  License : MIT (LICENSE included)"
echo ""
echo "When you are ready to publish manually:"
echo "  cd ${DEST_DIR}"
echo "  git remote add origin git@github.com:<your-user>/openclaw-homedesk.git"
echo "  git push -u origin main --force"
echo "==================================================================="
