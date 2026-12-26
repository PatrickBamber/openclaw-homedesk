"""Unit tests for Home Desk documentation, submission pack drafts, and offline HTML explainer."""

from __future__ import annotations

import os
from html.parser import HTMLParser
from pathlib import Path
import re
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent

DOC_FILES: list[Path] = [
    REPO_ROOT / "README.md",
    REPO_ROOT / "docs" / "architecture.md",
    REPO_ROOT / "docs" / "explainer.html",
    REPO_ROOT / "docs" / "deck.html",
    REPO_ROOT / "docs" / "index.html",
    REPO_ROOT / "docs" / "demo-shot-list.md",
    REPO_ROOT / "docs" / "dev-post-draft.md",
    REPO_ROOT / "docs" / "openshell-survey-notes.md",
    REPO_ROOT / "docs" / "platform-check.md",
]

# Optional local privacy blocklist stored outside the repository so private terms
# are never committed (even encoded) to the public repo.
_TERMS_FILE = Path(
    os.environ.get("HOME_DESK_FORBIDDEN_TERMS_FILE", str(Path.home() / ".config" / "home-desk" / "forbidden-terms.txt"))
)
FORBIDDEN_TERMS: tuple[str, ...] = (
    tuple(
        ln.strip().lower()
        for ln in _TERMS_FILE.read_text(encoding="utf-8").splitlines()
        if ln.strip() and not ln.strip().startswith("#")
    )
    if _TERMS_FILE.is_file()
    else ()
)

REQUIRED_README_SCRIPTS: tuple[str, ...] = (
    "t3-0-platform-check.sh",
    "control-test.sh",
    "verify-policy.sh",
    "check-config.py",
    "approve-slip.sh",
    "run-adversarial-check.sh",
    "save-logs.sh",
    "verify-fixtures.py",
    "home-desk.sh",
    "install-mac.sh",
)

REQUIRED_README_PATHS: tuple[str, ...] = (
    "docs/explainer.html",
    "docs/deck.html",
    "docs/architecture.md",
    "docs/platform-check.md",
    "hub/server.py",
    "skill/SKILL.md",
    "scenarios/alt-inbox",
    "scenarios/monitor-rma",
    "sandbox/Dockerfile",
    "policy/policy.yaml",
    "policy/boundary.yaml",
    "policy/hub-provider-profile.yaml",
    ".github/workflows/ci.yml",
)


class _ExplainerHTMLChecker(HTMLParser):
    """Minimal HTML structure and zero-external-CDN verifier."""

    def __init__(self) -> None:
        super().__init__()
        self.tags_seen: set[str] = set()
        self.open_scripts = 0
        self.open_styles = 0
        self.external_resources: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag_l = tag.lower()
        self.tags_seen.add(tag_l)
        attr_map = {k.lower(): (v or "") for k, v in attrs}

        if tag_l == "script":
            self.open_scripts += 1
            src = attr_map.get("src", "").strip()
            if re.match(r"^https?://", src, re.IGNORECASE):
                self.external_resources.append(f"<script src={src!r}>")
        elif tag_l == "style":
            self.open_styles += 1
        elif tag_l == "link":
            href = attr_map.get("href", "").strip()
            if re.match(r"^https?://", href, re.IGNORECASE):
                self.external_resources.append(f"<link href={href!r}>")

    def handle_endtag(self, tag: str) -> None:
        tag_l = tag.lower()
        if tag_l == "script":
            self.open_scripts -= 1
        elif tag_l == "style":
            self.open_styles -= 1


class TestDocsAndExplainer(unittest.TestCase):
    """Validate all T3-5 documentation and explainer deliverables."""

    def test_all_deliverable_files_exist_and_non_empty(self) -> None:
        for path in DOC_FILES:
            with self.subTest(file=str(path.relative_to(REPO_ROOT))):
                self.assertTrue(path.is_file(), f"Missing deliverable file: {path}")
                content = path.read_text(encoding="utf-8").strip()
                min_len = 80 if path.name == "index.html" else 200
                self.assertGreater(len(content), min_len, f"File unexpectedly short: {path}")

    def test_zero_forbidden_business_or_employer_terms(self) -> None:
        if not FORBIDDEN_TERMS:
            self.skipTest("No local forbidden-terms.txt present outside repo.")
        for path in DOC_FILES:
            text_lower = path.read_text(encoding="utf-8").lower()
            for term in FORBIDDEN_TERMS:
                with self.subTest(file=path.name):
                    self.assertNotIn(
                        term,
                        text_lower,
                        f"Forbidden non-household term found in {path.relative_to(REPO_ROOT)}",
                    )

    def test_dev_post_draft_required_challenge_sections_and_compliance(self) -> None:
        dev_post = (REPO_ROOT / "docs" / "dev-post-draft.md").read_text(encoding="utf-8")

        required_phrases = (
            "DRAFT ONLY",
            "#openclawchallenge",
            "All I Want for Clawmas",
            "North Pole Security",
            "openshell-feedback-survey-9c7dbf60",
            "Where OpenClaw fits",
            "## What it does",
            "## How it works",
            "## Demo",
            "## Track",
            "## Setup",
            "Disclosures",
            "zero paid API keys",
            "100% synthetic",
        )
        for phrase in required_phrases:
            with self.subTest(phrase=phrase):
                self.assertIn(
                    phrase,
                    dev_post,
                    f"docs/dev-post-draft.md missing required phrase: {phrase!r}",
                )

        # Ensure the draft never makes unverifiable "first" or "only" superiority claims.
        self.assertIsNone(
            re.search(r"\bthe\s+(?:first|only)\s+(?:entry|project|submission|agent|tool)\b", dev_post, re.IGNORECASE),
            "docs/dev-post-draft.md must not claim to be 'the first' or 'the only' entry",
        )

    def test_explainer_html_structure_offline_and_simulator_hooks(self) -> None:
        html_path = REPO_ROOT / "docs" / "explainer.html"
        html_text = html_path.read_text(encoding="utf-8")

        self.assertTrue(
            html_text.lstrip().startswith("<!DOCTYPE html>"),
            "docs/explainer.html must start with <!DOCTYPE html>",
        )
        self.assertIn("crypto.subtle", html_text)
        self.assertIn("policy_denied", html_text)
        self.assertIn("returns@winterpine-goods.example", html_text)
        self.assertIn("WPG-2026-88412", html_text)

        # No external CDN <script src="http...">, <link href="http...">, or CSS @import http
        self.assertIsNone(
            re.search(r"<script[^>]+src\s*=\s*['\"]https?://", html_text, re.IGNORECASE),
            "docs/explainer.html must not load external <script src=...> CDNs",
        )
        self.assertIsNone(
            re.search(r"<link[^>]+href\s*=\s*['\"]https?://", html_text, re.IGNORECASE),
            "docs/explainer.html must not load external <link href=...> CDNs",
        )
        self.assertIsNone(
            re.search(r"@import\s+url\(\s*['\"]?https?://", html_text, re.IGNORECASE),
            "docs/explainer.html must not @import external stylesheets",
        )

        parser = _ExplainerHTMLChecker()
        parser.feed(html_text)
        parser.close()

        for tag in ("html", "head", "body", "style", "script"):
            self.assertIn(tag, parser.tags_seen, f"Missing <{tag}> in docs/explainer.html")
        self.assertEqual(parser.open_scripts, 0, "Unbalanced <script> tags in docs/explainer.html")
        self.assertEqual(parser.open_styles, 0, "Unbalanced <style> tags in docs/explainer.html")
        self.assertEqual(parser.external_resources, [], f"External CDN resources found: {parser.external_resources}")

    def test_readme_exact_script_names_and_version_pins(self) -> None:
        readme = (REPO_ROOT / "README.md").read_text(encoding="utf-8")

        for script_name in REQUIRED_README_SCRIPTS:
            with self.subTest(script=script_name):
                self.assertIn(
                    script_name,
                    readme,
                    f"README.md missing exact script reference: {script_name}",
                )

        # Verify OpenShell v0.1.11 pin and loud warning against v0.1.13
        self.assertIn("v0.1.11", readme)
        self.assertIn("v0.1.12", readme)
        self.assertIn("v0.1.13", readme)
        self.assertIsNotNone(
            re.search(r"(?:Do NOT install|NEVER)[^\n]*v0\.1\.13", readme, re.IGNORECASE),
            "README.md must explicitly warn against installing OpenShell v0.1.13",
        )

        for token in (
            "Where OpenClaw Fits",
            "2026.12.14",
            "@openclaw/openshell-sandbox@2026.12.14",
            "home-desk-sandbox:local",
            "docs/explainer.html",
        ):
            with self.subTest(token=token):
                self.assertIn(token, readme)

        for rel in REQUIRED_README_PATHS:
            with self.subTest(path=rel):
                self.assertIn(rel, readme, f"README.md missing path reference: {rel}")
                self.assertTrue((REPO_ROOT / rel).exists(), f"README path does not exist: {rel}")

        self.assertNotIn("./scripts/verify-policy.sh home-desk", readme)
        self.assertIn("python3 -m unittest discover -s tests -v", readme)

    def test_supporting_docs_key_technical_facts(self) -> None:
        arch = (REPO_ROOT / "docs" / "architecture.md").read_text(encoding="utf-8")
        for token in ("include_workdir: false", "hard_requirement", "410 Gone", "409 Conflict", "boundary.yaml"):
            self.assertIn(token, arch)

        shot_list = (REPO_ROOT / "docs" / "demo-shot-list.md").read_text(encoding="utf-8")
        for token in ("2:00", "--hold", "openshell logs", "approve-slip.sh", "403 policy_denied"):
            self.assertIn(token, shot_list)

        survey = (REPO_ROOT / "docs" / "openshell-survey-notes.md").read_text(encoding="utf-8")
        for token in ("openshell-feedback-survey-9c7dbf60", "v0.1.13", "audit", "2,000-line"):
            self.assertIn(token, survey)

        self.assertNotIn("./scripts/verify-policy.sh home-desk", arch)
        self.assertIn("./scripts/verify-policy.sh", arch)

        self.assertNotIn("--tail --source sandbox", shot_list)
        self.assertIn("--follow --source sandbox", shot_list)

        index_html = (REPO_ROOT / "docs" / "index.html").read_text(encoding="utf-8")
        self.assertIn("./explainer.html", index_html)
        self.assertIn("./deck.html", index_html)

        deck = (REPO_ROOT / "docs" / "deck.html").read_text(encoding="utf-8")
        self.assertIn("docs/explainer.html", deck)
        self.assertTrue(deck.lstrip().startswith("<!DOCTYPE html>"))
        self.assertNotIn("59/59", deck)

        readme = (REPO_ROOT / "README.md").read_text(encoding="utf-8")
        self.assertNotIn("59/59", readme)
        self.assertIn("64", readme)
        self.assertIn("skipped=1", readme)
        self.assertNotIn("./scripts/verify-policy.sh home-desk", readme)

        dev_post = (REPO_ROOT / "docs" / "dev-post-draft.md").read_text(encoding="utf-8")
        self.assertNotIn("59/59", dev_post)
        self.assertNotIn("./scripts/verify-policy.sh home-desk", dev_post)

        ci = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.assertIn("python3 -m unittest discover -s tests -v", ci)
        self.assertIn("python3 scripts/verify-fixtures.py", ci)
        self.assertIn("python3 scripts/check-config.py", ci)


if __name__ == "__main__":
    unittest.main()
