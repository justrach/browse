#!/usr/bin/env python3
"""Tests for tools/release-notes.py."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = ROOT / "tools" / "release-notes.py"

SPEC = importlib.util.spec_from_file_location("release_notes", SCRIPT_PATH)
assert SPEC and SPEC.loader
release_notes = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release_notes)


class ReleaseNotesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.changelog_text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")

    def test_real_changelog_1_14_4(self) -> None:
        rendered = release_notes.render_release_notes(
            repo="justrach/browse",
            version="1.14.4",
            changelog_text=self.changelog_text,
            build="202611291524",
            min_macos="14.0",
            arch="universal",
            dmg_sha256="sha256:79EC5FDFC4FFE0B5799F24E706AB9AF894342DB3DE617CF8860F5BB667ECD9C9",
            dmg_size=16010361,
            zip_sha256="sha256:e678985693c644a235fd04a5b13b26f1fb8b4fd7148f1f33774822cf6ba5bca4",
            zip_size=13581926,
        )
        self.assertIn(
            "[**browse.dmg**](https://github.com/justrach/browse/releases/download/v1.14.4/browse.dmg) (15.3 MiB)",
            rendered,
        )
        self.assertIn("Universal (Apple Silicon & Intel) · Signed & Apple notarized", rendered)
        self.assertIn("### Improved", rendered)
        self.assertIn("**Isolated transient page overlays**:", rendered)
        self.assertIn("**120 Hz vertical scroll benchmark**:", rendered)
        self.assertNotIn("(`Browser.swift`", rendered)
        self.assertNotIn("(`Bench.swift`", rendered)
        self.assertIn("<details>", rendered)
        self.assertIn("| **Version** | `1.14.4` (build `202611291524`) |", rendered)
        self.assertIn("Universal (`arm64` + `x86_64`)", rendered)
        self.assertIn(
            "79ec5fdfc4ffe0b5799f24e706ab9af894342db3de617cf8860f5bb667ecd9c9  browse.dmg",
            rendered,
        )
        self.assertIn(
            "e678985693c644a235fd04a5b13b26f1fb8b4fd7148f1f33774822cf6ba5bca4  browse.zip",
            rendered,
        )
        self.assertNotIn("sha256:79ec", rendered)
        self.assertIn(
            "[`v1.14.3...v1.14.4`](https://github.com/justrach/browse/compare/v1.14.3...v1.14.4)",
            rendered,
        )

    def test_real_changelog_1_14_3_and_1_14_2(self) -> None:
        rendered_143 = release_notes.render_release_notes(
            repo="justrach/browse",
            version="1.14.3",
            changelog_text=self.changelog_text,
            dmg_sha256="sha256:" + "a" * 64,
            dmg_size=15990784,
        )
        self.assertIn("### Improved", rendered_143)
        self.assertIn("**Opaque WebKit stage & cutout chrome**:", rendered_143)
        self.assertNotIn("(`Design.swift`", rendered_143)
        self.assertIn("`v1.14.2...v1.14.3`", rendered_143)

        rendered_142 = release_notes.render_release_notes(
            repo="justrach/browse",
            version="1.14.2",
            changelog_text=self.changelog_text,
            dmg_sha256="b" * 64,
            dmg_size=15950000,
        )
        self.assertIn("### Fixed", rendered_142)
        self.assertIn("**Out-of-the-box chat slide lag & stuck live-resize**:", rendered_142)
        self.assertNotIn("(`Agent.swift`", rendered_142)
        self.assertIn("`v1.14.1...v1.14.2`", rendered_142)

    def test_real_changelog_1_14_0_and_non_file_parens(self) -> None:
        rendered = release_notes.render_release_notes(
            repo="justrach/browse",
            version="1.14.0",
            changelog_text=self.changelog_text,
            build="202611250739",
            min_macos="14.0",
            dmg_sha256="c" * 64,
            dmg_size=15969812,
        )
        self.assertIn("### Added", rendered)
        self.assertIn("### Fixed", rendered)
        self.assertIn("**Page capture & export**:", rendered)
        self.assertNotIn("(`PageExport.swift`", rendered)
        self.assertIn("(copy visible, save visible, and save full-page PNG off the main thread)", rendered)
        self.assertIn("`v1.13.0...v1.14.0`", rendered)

        synthetic = (
            "## 2.0.0 — 1 December 2026\n\n"
            "### Added\n\n"
            "- **Page Capture & Export (PNG, PDF, Markdown) (`PageExport.swift`, `App.swift`)**: Export any tab.\n"
            "- **Always-Visible Address Bar (`#15`) (`AsideBar.swift`, `Prefs.swift`)**: Opt-in bar.\n"
            "- **Direct Toggle (`#15`)**: Preserved non-file paren.\n"
        )
        cleaned = release_notes.extract_changelog_section(synthetic, "2.0.0")
        assert cleaned is not None
        self.assertIn("**Page Capture & Export (PNG, PDF, Markdown)**:", cleaned)
        self.assertIn("**Always-Visible Address Bar (`#15`)**:", cleaned)
        self.assertIn("**Direct Toggle (`#15`)**:", cleaned)

    def test_patch_line_previous_tag_selection(self) -> None:
        prev = release_notes.find_prev_tag((1, 13, 1), self.changelog_text)
        self.assertEqual(prev, "v1.13.0")

    def test_named_release_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copy(ROOT / "release.sh", root)
            (root / "VERSION").write_text("2.0.0\n")
            (root / "RELEASE_NAME").write_text("Pacific\n")
            (root / "CHANGELOG.md").write_text("## Unreleased\n\n### Added\n\n- One\n\n## 2.0.0\n")
            (root / "NOTES.md").write_text("Earlier.\n")
            # Only emulate the release script's Git preconditions. All files stay here.
            git = root / "git"
            git.write_text("""#!/bin/sh
case "$*" in
  'rev-parse -q --verify '*) exit 1 ;;
  'rev-parse --abbrev-ref HEAD') echo "$FAKE_BRANCH" ;;
  'rev-parse '*) echo commit ;;
  'tag '*) echo "$*" >> tags ;;
esac
""")
            git.chmod(0o700)

            def cut(version, *name, branch="main", ok=True):
                env = dict(os.environ, FAKE_BRANCH=branch, PATH=tmp + os.pathsep + os.environ["PATH"])
                run = subprocess.run(
                    ["/bin/bash", "release.sh", version, "Summary.", *name],
                    cwd=tmp, env=env, capture_output=True, text=True,
                )
                self.assertEqual(run.returncode == 0, ok, run.stderr)

            cut("2.1.0")
            self.assertIn("## 2.1.0 (Pacific) — ", (root / "CHANGELOG.md").read_text())
            cut("2.2.0", "Big Sur")
            cut("2.2.1", "Rename", branch="release/v2.2", ok=False)
            cut("2.2.1", branch="release/v2.2")
            cut("2.3.0", "Bad\nName", ok=False)
            self.assertEqual((root / "VERSION").read_text().strip(), "2.2.1")
            self.assertEqual((root / "RELEASE_NAME").read_text().strip(), "Big Sur")
            self.assertIn("tag -a v2.2.1 -m browse 2.2.1 · Big Sur", (root / "tags").read_text())
            self.assertTrue((root / "NOTES.md").read_text().startswith("Browse Big Sur · Summary.\n"))
            change = (root / "CHANGELOG.md").read_text()
            self.assertIn("## 2.2.1 (Big Sur) — ", change)
            self.assertEqual(release_notes.find_prev_tag((2, 2, 1), change), "v2.2.0")
            self.assertIn("- One", release_notes.extract_changelog_section(change, "2.1.0"))

    def test_notes_fallback_when_changelog_misses_version(self) -> None:
        notes_text = "First line of notes\ncontinued on line two.\n\nOlder release line.\n"
        summary = release_notes.read_first_paragraph(notes_text)
        self.assertEqual(summary, "First line of notes continued on line two.")
        synthetic_changelog = "## Unreleased\n\n## 1.14.4 — 29 November 2026\n\n### Improved\n\n- Earlier note.\n"
        rendered = release_notes.render_release_notes(
            repo="justrach/browse",
            version="9.9.9",
            changelog_text=synthetic_changelog,
            summary_text=summary,
            arch="arm64",
        )
        self.assertIn("### What's New", rendered)
        self.assertIn("First line of notes continued on line two.", rendered)
        self.assertIn("macOS 14.0+ · Apple Silicon · Signed & Apple notarized", rendered)
        self.assertNotIn("<details>", rendered)
        self.assertIn("`v1.14.4...v9.9.9`", rendered)

    def test_arch_variants_and_cli_with_temp_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            dmg_path = tmp_dir / "browse.dmg"
            zip_path = tmp_dir / "browse.zip"
            appcast_path = tmp_dir / "appcast.json"
            out_path = tmp_dir / "release-notes.md"

            dmg_bytes = b"browse-dmg-payload"
            zip_bytes = b"browse-zip-payload"
            dmg_path.write_bytes(dmg_bytes)
            zip_path.write_bytes(zip_bytes)
            appcast_path.write_text(
                json.dumps({
                    "version": "1.14.4",
                    "build": 202611291524,
                    "minimumSystemVersion": "14.0",
                    "sha256": hashlib.sha256(zip_bytes).hexdigest(),
                }),
                encoding="utf-8",
            )

            exit_code = release_notes.main([
                "--repo", "justrach/browse",
                "--version", "1.14.4",
                "--changelog", str(ROOT / "CHANGELOG.md"),
                "--notes", str(ROOT / "NOTES.md"),
                "--appcast", str(appcast_path),
                "--dmg", str(dmg_path),
                "--zip", str(zip_path),
                "--arch", "arm64",
                "--output", str(out_path),
            ])
            self.assertEqual(exit_code, 0)
            content = out_path.read_text(encoding="utf-8")
            self.assertIn("Apple Silicon (`arm64`)", content)
            self.assertIn(f"{hashlib.sha256(dmg_bytes).hexdigest()}  browse.dmg", content)
            self.assertIn(f"{hashlib.sha256(zip_bytes).hexdigest()}  browse.zip", content)


if __name__ == "__main__":
    unittest.main(verbosity=2)
