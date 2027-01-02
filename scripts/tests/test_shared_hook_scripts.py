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


class RunSwiftLintWrapperTests(unittest.TestCase):
    RUN_SWIFTLINT_SCRIPT = REPO_ROOT / "scripts" / "run_swiftlint.sh"

    def _make_stub_swiftlint(
        self,
        tools_root: pathlib.Path,
        args_log: pathlib.Path,
        report_json: str = "[]",
        exit_code: int = 0,
    ) -> None:
        stub = tools_root / "swiftlint-0.65.1" / "swiftlint"
        stub.parent.mkdir(parents=True, exist_ok=True)
        stub.write_text(
            f"""#!/usr/bin/env bash
if [[ "${{1:-}}" == "version" ]]; then
  echo "0.65.1"
  exit 0
fi
printf '%s\\n' "$@" > "{args_log}"
cat <<'JSON'
{report_json}
JSON
exit {exit_code}
""",
            encoding="utf-8",
        )
        stub.chmod(0o755)

    def _make_poisoned_path(self, fake_bin_dir: pathlib.Path) -> str:
        fake_bin_dir.mkdir(parents=True, exist_ok=True)
        poison = fake_bin_dir / "swiftlint"
        poison.write_text(
            "#!/usr/bin/env bash\necho 'ERROR: unpinned PATH swiftlint invoked' >&2\nexit 99\n",
            encoding="utf-8",
        )
        poison.chmod(0o755)
        return f"{fake_bin_dir}:{os.environ.get('PATH', '')}"

    def test_uses_cached_pinned_binary_for_full_repo_and_file_scoped_modes(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp_path = pathlib.Path(tmpdir)
            tools_root = tmp_path / "tools"
            args_log = tmp_path / "args.log"
            self._make_stub_swiftlint(tools_root, args_log)

            env = os.environ.copy()
            env["SWIFTLINT_TOOLS_ROOT"] = str(tools_root)
            env["PATH"] = self._make_poisoned_path(tmp_path / "bad-path")

            cases = [
                (
                    "full_default",
                    [],
                    ["lint", "--reporter", "json", "--quiet"],
                ),
                (
                    "full_quiet",
                    ["--quiet"],
                    ["lint", "--reporter", "json", "--quiet"],
                ),
                (
                    "scoped_default",
                    ["Catbird/App/CatbirdApp.swift", "Catbird/Features/With Space.swift"],
                    [
                        "lint",
                        "--reporter",
                        "json",
                        "--quiet",
                        "--force-exclude",
                        "--",
                        "Catbird/App/CatbirdApp.swift",
                        "Catbird/Features/With Space.swift",
                    ],
                ),
                (
                    "scoped_quiet",
                    ["--quiet", "Catbird/App/CatbirdApp.swift"],
                    [
                        "lint",
                        "--reporter",
                        "json",
                        "--quiet",
                        "--force-exclude",
                        "--",
                        "Catbird/App/CatbirdApp.swift",
                    ],
                ),
            ]

            for label, cli_args, expected_args in cases:
                with self.subTest(mode=label):
                    if args_log.exists():
                        args_log.unlink()
                    proc = subprocess.run(
                        ["/bin/bash", str(self.RUN_SWIFTLINT_SCRIPT), *cli_args],
                        cwd=REPO_ROOT,
                        env=env,
                        capture_output=True,
                        text=True,
                    )
                    self.assertEqual(proc.returncode, 0, msg=proc.stderr)
                    self.assertEqual(
                        args_log.read_text(encoding="utf-8").splitlines(),
                        expected_args,
                    )

    def test_enforces_budget_and_propagates_swiftlint_crash_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp_path = pathlib.Path(tmpdir)
            tools_root = tmp_path / "tools"
            args_log = tmp_path / "args.log"
            env = os.environ.copy()
            env["SWIFTLINT_TOOLS_ROOT"] = str(tools_root)
            env["PATH"] = self._make_poisoned_path(tmp_path / "bad-path")

            unbudgeted_report = json.dumps(
                [
                    {
                        "file": str(REPO_ROOT / "Catbird/UnbudgetedExample.swift"),
                        "line": 12,
                        "character": 5,
                        "rule_id": "force_unwrapping",
                        "severity": "Warning",
                        "reason": "Force unwrapping should be avoided",
                    }
                ]
            )
            self._make_stub_swiftlint(tools_root, args_log, report_json=unbudgeted_report, exit_code=2)

            proc_fail = subprocess.run(
                ["/bin/bash", str(self.RUN_SWIFTLINT_SCRIPT), "Catbird/UnbudgetedExample.swift"],
                cwd=REPO_ROOT,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_fail.returncode, 1)
            self.assertIn("Catbird/UnbudgetedExample.swift:12:5: force_unwrapping", proc_fail.stderr)

            self._make_stub_swiftlint(tools_root, args_log, report_json="", exit_code=132)
            proc_crash = subprocess.run(
                ["/bin/bash", str(self.RUN_SWIFTLINT_SCRIPT)],
                cwd=REPO_ROOT,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc_crash.returncode, 132)
            self.assertIn("exited unexpectedly with status 132", proc_crash.stderr)

    def test_lefthook_and_local_checks_use_pinned_wrapper_and_workflow_guardrails(self) -> None:
        lefthook = (REPO_ROOT / "lefthook.yml").read_text(encoding="utf-8")
        self.assertNotIn("brew install lefthook swiftlint", lefthook)
        self.assertIn("./scripts/run_swiftlint.sh {staged_files}", lefthook)
        self.assertIn("python3 scripts/check_workflow_guardrails.py", lefthook)

        local_checks = (REPO_ROOT / "scripts" / "ci" / "local_checks.sh").read_text(encoding="utf-8")
        self.assertIn("./scripts/run_swiftlint.sh --quiet", local_checks)
        self.assertNotIn("\n  swiftlint lint ", local_checks)


if __name__ == "__main__":
    unittest.main()
