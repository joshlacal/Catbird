"""Integration tests for shared check_swift_format.sh and check_swiftlint_baseline_hook.sh."""

from __future__ import annotations

import json
import os
import pathlib
import stat
import subprocess
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
FORMAT_SCRIPT = REPO_ROOT / "scripts" / "check_swift_format.sh"
BASELINE_HOOK_SCRIPT = REPO_ROOT / "scripts" / "check_swiftlint_baseline_hook.sh"


def _make_baseline_entry(file_path: str, rule_id: str, line: int = 1) -> dict:
    return {
        "text": "let example = 1",
        "violation": {
            "location": {"file": file_path, "line": line, "character": 1},
            "ruleIdentifier": rule_id,
            "severity": "warning",
            "reason": f"Simulated {rule_id}",
        },
    }


def _init_git_repo(root: pathlib.Path) -> None:
    for cmd in (
        ["git", "init"],
        ["git", "config", "user.email", "test@example.com"],
        ["git", "config", "user.name", "Test User"],
    ):
        subprocess.run(cmd, cwd=root, check=True, capture_output=True)


def _install_mock_xcrun(bin_dir: pathlib.Path, script_body: str) -> pathlib.Path:
    xcrun_path = bin_dir / "xcrun"
    xcrun_path.write_text("#!/usr/bin/env bash\n" + script_body, encoding="utf-8")
    xcrun_path.chmod(xcrun_path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return xcrun_path


class CheckSwiftFormatScriptTests(unittest.TestCase):
    def _env_with_bin(self, bin_dir: pathlib.Path) -> dict[str, str]:
        env = os.environ.copy()
        env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
        return env

    def test_staged_skips_open_source_license_catalog_and_build_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            catalog = root / "Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift"
            catalog.parent.mkdir(parents=True)
            catalog.write_text("let catalog = 1\n", encoding="utf-8")
            build_file = root / ".build/Generated.swift"
            build_file.parent.mkdir(parents=True)
            build_file.write_text("let generated = 1\n", encoding="utf-8")

            subprocess.run(
                [
                    "git",
                    "add",
                    "-f",
                    "Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift",
                    ".build/Generated.swift",
                ],
                cwd=root,
                check=True,
            )

            # Even without xcrun installed, excluded files are skipped and exit 0.
            bin_dir = root / "mock_bin"
            bin_dir.mkdir()
            _install_mock_xcrun(bin_dir, 'echo "xcrun should not be invoked" >&2; exit 99\n')

            proc = subprocess.run(
                ["bash", str(FORMAT_SCRIPT), "--staged"],
                cwd=root,
                env=self._env_with_bin(bin_dir),
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("No Swift files to format-check.", proc.stdout)

    def test_staged_checks_modified_legacy_file_diff_scoped_and_new_file_in_full(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            (root / ".swift-format").write_text("{}\n", encoding="utf-8")
            legacy = root / "Catbird/Legacy.swift"
            legacy.parent.mkdir(parents=True)
            legacy.write_text("let a = 1\n    let badLegacy = 2\nlet ok = 3\n", encoding="utf-8")
            subprocess.run(["git", "add", ".swift-format", "Catbird/Legacy.swift"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "initial"], cwd=root, check=True, capture_output=True)

            # Stage a clean 1-line edit on line 3 of Legacy.swift.
            legacy.write_text("let a = 1\n    let badLegacy = 2\nlet ok = 4\n", encoding="utf-8")
            subprocess.run(["git", "add", "Catbird/Legacy.swift"], cwd=root, check=True)

            bin_dir = root / "mock_bin"
            bin_dir.mkdir()
            _install_mock_xcrun(
                bin_dir,
                """
for arg in "$@"; do
  case "$arg" in
    *Legacy.swift)
      echo "Catbird/Legacy.swift:2:1: warning: [Indentation] indent by 2 spaces" >&2
      exit 1
      ;;
  esac
done
exit 0
""",
            )

            proc = subprocess.run(
                ["bash", str(FORMAT_SCRIPT), "--staged"],
                cwd=root,
                env=self._env_with_bin(bin_dir),
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
            self.assertIn("passed on changed lines", proc.stdout)

            # Now stage a brand new Swift file that has a formatting diagnostic -> must fail in full.
            new_file = root / "Catbird/BrandNew.swift"
            new_file.write_text("    let badNew = 1\n", encoding="utf-8")
            subprocess.run(["git", "add", "Catbird/BrandNew.swift"], cwd=root, check=True)

            _install_mock_xcrun(
                bin_dir,
                """
for arg in "$@"; do
  case "$arg" in
    *BrandNew.swift)
      echo "Catbird/BrandNew.swift:1:1: warning: [Indentation] indent by 2 spaces" >&2
      exit 1
      ;;
    *Legacy.swift)
      echo "Catbird/Legacy.swift:2:1: warning: [Indentation] indent by 2 spaces" >&2
      exit 1
      ;;
  esac
done
exit 0
""",
            )

            proc2 = subprocess.run(
                ["bash", str(FORMAT_SCRIPT), "--staged"],
                cwd=root,
                env=self._env_with_bin(bin_dir),
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc2.returncode, 1)
            self.assertIn("Catbird/BrandNew.swift:1:1", proc2.stderr)

    def test_diff_range_mode_matches_staged_filtering(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            (root / ".swift-format").write_text("{}\n", encoding="utf-8")
            legacy = root / "Catbird/Legacy.swift"
            legacy.parent.mkdir(parents=True)
            legacy.write_text("let a = 1\n    let badLegacy = 2\nlet ok = 3\n", encoding="utf-8")
            subprocess.run(["git", "add", ".swift-format", "Catbird/Legacy.swift"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "base"], cwd=root, check=True, capture_output=True)
            base_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()

            legacy.write_text("let a = 1\n    let badLegacy = 2\nlet ok = 4;\n", encoding="utf-8")
            subprocess.run(["git", "add", "Catbird/Legacy.swift"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "edit"], cwd=root, check=True, capture_output=True)

            bin_dir = root / "mock_bin"
            bin_dir.mkdir()
            _install_mock_xcrun(
                bin_dir,
                """
echo "Catbird/Legacy.swift:2:1: warning: [Indentation] indent by 2 spaces" >&2
echo "Catbird/Legacy.swift:3:11: warning: [DoNotUseSemicolons] remove ';'" >&2
exit 1
""",
            )

            proc = subprocess.run(
                ["bash", str(FORMAT_SCRIPT), "--diff-range", f"{base_sha}...HEAD"],
                cwd=root,
                env=self._env_with_bin(bin_dir),
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Catbird/Legacy.swift:3:11", proc.stderr)
            self.assertNotIn("Catbird/Legacy.swift:2:1", proc.stderr)


def _make_budget(files: dict[str, dict[str, int]]) -> dict:
    return {"files": files, "schemaVersion": 1}


class CheckSwiftLintBaselineHookTests(unittest.TestCase):
    def test_staged_growth_fails_and_shrink_passes_including_partial_staging(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            budget = root / ".swiftlint-budget.json"
            base_payload = _make_budget(
                {
                    "Catbird/A.swift": {"identifier_name": 1},
                    "Catbird/B.swift": {"trailing_comma": 1},
                }
            )
            budget.write_text(json.dumps(base_payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            subprocess.run(["git", "add", ".swiftlint-budget.json"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "base"], cwd=root, check=True, capture_output=True)

            # Stage a growth in .swiftlint-budget.json -> must fail.
            grown = _make_budget(
                {
                    "Catbird/A.swift": {"identifier_name": 2},
                    "Catbird/B.swift": {"trailing_comma": 1},
                }
            )
            budget.write_text(json.dumps(grown, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            subprocess.run(["git", "add", ".swiftlint-budget.json"], cwd=root, check=True)

            proc_grow = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--staged"],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_grow.returncode, 1)
            self.assertIn("Catbird/A.swift | identifier_name: 1 -> 2 (+1)", proc_grow.stderr)

            # Stage a shrink, while leaving an unstaged growth in working tree -> staged check must pass.
            shrunk = _make_budget({"Catbird/A.swift": {"identifier_name": 1}})
            budget.write_text(json.dumps(shrunk, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            subprocess.run(["git", "add", ".swiftlint-budget.json"], cwd=root, check=True)
            budget.write_text(json.dumps(grown, indent=2, sort_keys=True) + "\n", encoding="utf-8")

            proc_shrink = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--staged"],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_shrink.returncode, 0, msg=proc_shrink.stderr)
            self.assertIn("reduced by 1", proc_shrink.stdout)

    def test_staged_handles_repo_without_head_commit(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            budget = root / ".swiftlint-budget.json"
            budget.write_text(
                json.dumps(_make_budget({"Catbird/A.swift": {"identifier_name": 1}}), indent=2) + "\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "add", ".swiftlint-budget.json"], cwd=root, check=True)

            proc = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--staged"],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("unchanged", proc.stdout)

    def test_base_ref_mode_for_ci_legacy_fallback_and_empty_base_ref_self_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            _init_git_repo(root)
            # Base commit has legacy .swiftlint-baseline.json.
            legacy = root / ".swiftlint-baseline.json"
            base_entries = [_make_baseline_entry("Catbird/A.swift", "identifier_name", line=10)]
            legacy.write_text(json.dumps(base_entries), encoding="utf-8")
            subprocess.run(["git", "add", ".swiftlint-baseline.json"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "legacy-base"], cwd=root, check=True, capture_output=True)
            base_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()

            # Migrating to equal .swiftlint-budget.json passes against legacy base.
            budget = root / ".swiftlint-budget.json"
            budget.write_text(
                json.dumps(_make_budget({"Catbird/A.swift": {"identifier_name": 1}}), indent=2) + "\n",
                encoding="utf-8",
            )
            proc_migrate = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--base-ref", base_sha],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_migrate.returncode, 0, msg=proc_migrate.stderr)

            # Growing budget over legacy base fails.
            grown = _make_budget(
                {
                    "Catbird/A.swift": {"identifier_name": 1},
                    "Catbird/New.swift": {"trailing_comma": 1},
                }
            )
            budget.write_text(json.dumps(grown, indent=2) + "\n", encoding="utf-8")

            proc_ci_fail = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--base-ref", base_sha],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_ci_fail.returncode, 1)
            self.assertIn("Catbird/New.swift", proc_ci_fail.stderr)

            proc_self = subprocess.run(
                ["bash", str(BASELINE_HOOK_SCRIPT), "--base-ref", ""],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_self.returncode, 0, msg=proc_self.stderr)


if __name__ == "__main__":
    unittest.main()
