"""Unit tests for scripts/check_swiftlint_baseline.py."""

from __future__ import annotations

import json
import pathlib
import subprocess
import sys
import tempfile
import time
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "check_swiftlint_baseline.py"
REAL_BUDGET = REPO_ROOT / ".swiftlint-budget.json"

sys.path.insert(0, str(REPO_ROOT / "scripts"))
import check_swiftlint_baseline as ratchet  # noqa: E402


def make_baseline_entry(file_path: str, rule_id: str, line: int = 1) -> dict:
    return {
        "text": "let example = 1",
        "violation": {
            "location": {
                "file": file_path,
                "line": line,
                "character": 1,
            },
            "ruleIdentifier": rule_id,
            "severity": "warning",
            "reason": f"Simulated {rule_id}",
        },
    }


def make_budget(files: dict[str, dict[str, int]]) -> dict:
    return {
        "files": files,
        "schemaVersion": 1,
    }


def make_report_entry(
    file_path: str,
    rule_id: str,
    line: int = 1,
    character: int | None = 1,
    reason: str | None = None,
) -> dict:
    return {
        "file": file_path,
        "rule_id": rule_id,
        "line": line,
        "character": character,
        "severity": "Warning",
        "reason": reason if reason is not None else f"Simulated {rule_id}",
    }


class SwiftLintBudgetCheckerTests(unittest.TestCase):
    def _write_json(self, directory: pathlib.Path, name: str, payload: object) -> pathlib.Path:
        path = directory / name
        path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        return path

    def _run_cli(self, *args: str, stdin_text: str | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), *args],
            input=stdin_text,
            text=True,
            capture_output=True,
        )

    def test_diff_budgets_equal_counts_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            budget = make_budget(
                {
                    "Catbird/App/A.swift": {"identifier_name": 2},
                    "Catbird/App/B.swift": {"trailing_comma": 1},
                }
            )
            base = self._write_json(tmp_path, "base.json", budget)
            head = self._write_json(tmp_path, "head.json", budget)

            proc = self._run_cli("--diff-budgets", str(base), str(head))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("unchanged", proc.stdout)

    def test_diff_budgets_legacy_baseline_to_budget_migration_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            legacy = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=20),
                make_baseline_entry("Catbird/App/B.swift", "trailing_comma", line=5),
            ]
            budget = make_budget(
                {
                    "Catbird/App/A.swift": {"identifier_name": 2},
                    "Catbird/App/B.swift": {"trailing_comma": 1},
                }
            )
            base = self._write_json(tmp_path, "base-legacy.json", legacy)
            head = self._write_json(tmp_path, "head-budget.json", budget)

            proc = self._run_cli("--diff-budgets", str(base), str(head))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("unchanged", proc.stdout)

    def test_diff_budgets_growth_fails_and_lists_every_increased_pair(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base = self._write_json(
                tmp_path,
                "base.json",
                make_budget(
                    {
                        "Catbird/App/A.swift": {"identifier_name": 1},
                        "Catbird/App/B.swift": {"trailing_comma": 1},
                    }
                ),
            )
            head = self._write_json(
                tmp_path,
                "head.json",
                make_budget(
                    {
                        "Catbird/App/A.swift": {"identifier_name": 2},
                        "Catbird/App/B.swift": {"function_body_length": 1, "trailing_comma": 1},
                    }
                ),
            )

            proc = self._run_cli("--diff-budgets", str(base), str(head))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Catbird/App/A.swift | identifier_name: 1 -> 2 (+1)", proc.stderr)
            self.assertIn("Catbird/App/B.swift | function_body_length: 0 -> 1 (+1)", proc.stderr)

    def test_diff_budgets_new_file_addition_fails_even_if_total_decreased(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base = self._write_json(
                tmp_path,
                "base.json",
                make_budget({"Catbird/App/Old.swift": {"trailing_comma": 3}}),
            )
            head = self._write_json(
                tmp_path,
                "head.json",
                make_budget({"Catbird/App/New.swift": {"cyclomatic_complexity": 1}}),
            )

            proc = self._run_cli("--diff-budgets", str(base), str(head))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Catbird/App/New.swift", proc.stderr)
            self.assertIn("cyclomatic_complexity", proc.stderr)
            self.assertIn("[NEW FILE]", proc.stderr)

    def test_diff_budgets_reductions_pass_and_legacy_base_head_alias_works(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base = self._write_json(
                tmp_path,
                "base.json",
                make_budget(
                    {
                        "Catbird/App/A.swift": {"identifier_name": 2},
                        "Catbird/App/B.swift": {"trailing_comma": 1},
                    }
                ),
            )
            head = self._write_json(
                tmp_path,
                "head.json",
                make_budget({"Catbird/App/A.swift": {"identifier_name": 1}}),
            )

            proc = self._run_cli("--base", str(base), "--head", str(head))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("reduced by 2", proc.stdout)

    def test_check_passes_when_line_numbers_and_reasons_shift_within_budget(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()
            budget = self._write_json(
                tmp_path,
                "budget.json",
                make_budget(
                    {
                        "Catbird/App/CatbirdApp.swift": {
                            "file_length": 1,
                            "identifier_name": 2,
                        }
                    }
                ),
            )
            report = self._write_json(
                tmp_path,
                "live.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/CatbirdApp.swift"),
                        "file_length",
                        line=3715,
                        character=None,
                        reason="File should contain 400 lines or less: currently contains 3715",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/CatbirdApp.swift"),
                        "identifier_name",
                        line=142,
                        character=9,
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/CatbirdApp.swift"),
                        "identifier_name",
                        line=288,
                        character=13,
                    ),
                ],
            )

            proc = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("3 live violation(s) within budget of 3", proc.stdout)

    def test_check_fails_with_exact_locations_on_grandfathered_and_new_file_regressions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()
            budget = self._write_json(
                tmp_path,
                "budget.json",
                make_budget({"Catbird/App/A.swift": {"identifier_name": 1}}),
            )
            report = self._write_json(
                tmp_path,
                "live.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/A.swift"),
                        "identifier_name",
                        line=10,
                        character=7,
                        reason="Variable name 'x' is too short",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/A.swift"),
                        "identifier_name",
                        line=42,
                        character=11,
                        reason="Variable name 'y' is too short",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/NewFile.swift"),
                        "force_cast",
                        line=15,
                        character=20,
                        reason="Force casts should be avoided",
                    ),
                ],
            )

            proc = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Catbird/App/A.swift | identifier_name: budget 1 -> live 2 (+1)", proc.stderr)
            self.assertIn(
                "Catbird/App/A.swift:42:11: identifier_name — Variable name 'y' is too short",
                proc.stderr,
            )
            self.assertIn("Catbird/App/NewFile.swift | force_cast: budget 0 -> live 1 (+1) [NEW FILE]", proc.stderr)
            self.assertIn(
                "Catbird/App/NewFile.swift:15:20: force_cast — Force casts should be avoided",
                proc.stderr,
            )

    def test_check_scoped_files_ignores_unscoped_files_and_supports_stdin(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()
            budget = self._write_json(
                tmp_path,
                "budget.json",
                make_budget({"Catbird/App/A.swift": {"identifier_name": 1}}),
            )
            report_payload = json.dumps(
                [
                    make_report_entry(str(repo_root / "Catbird/App/A.swift"), "identifier_name", line=10),
                    make_report_entry(str(repo_root / "Catbird/App/Other.swift"), "force_cast", line=99),
                ]
            )

            proc = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                "-",
                "--repo-root",
                str(repo_root),
                "--files",
                "Catbird/App/A.swift",
                stdin_text=report_payload,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("1 scoped file(s)", proc.stdout)

    def test_write_budget_and_migrate_baseline_produce_sorted_multiline_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()

            live_entries = [
                make_report_entry(str(repo_root / "Catbird/Z.swift"), "type_body_length", line=50),
                make_report_entry(str(repo_root / "Catbird/A.swift"), "identifier_name", line=10),
                make_report_entry(str(repo_root / "Catbird/A.swift"), "cyclomatic_complexity", line=20),
                make_report_entry(str(repo_root / "Catbird/A.swift"), "identifier_name", line=30),
            ]
            report = self._write_json(tmp_path, "live.json", live_entries)
            out_budget = tmp_path / "out-budget.json"

            proc = self._run_cli(
                "--write-budget",
                "--report",
                str(report),
                "--output",
                str(out_budget),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            raw_text = out_budget.read_text(encoding="utf-8")
            self.assertTrue(raw_text.endswith("\n"))
            self.assertGreater(len(raw_text.splitlines()), 5)
            parsed = json.loads(raw_text)
            self.assertEqual(
                parsed,
                {
                    "files": {
                        "Catbird/A.swift": {
                            "cyclomatic_complexity": 1,
                            "identifier_name": 2,
                        },
                        "Catbird/Z.swift": {
                            "type_body_length": 1,
                        },
                    },
                    "schemaVersion": 1,
                },
            )
            self.assertEqual(list(parsed["files"].keys()), ["Catbird/A.swift", "Catbird/Z.swift"])
            self.assertEqual(
                list(parsed["files"]["Catbird/A.swift"].keys()),
                ["cyclomatic_complexity", "identifier_name"],
            )

            # Verify --migrate-baseline produces identical output from legacy baseline format.
            legacy = self._write_json(
                tmp_path,
                "legacy.json",
                [
                    make_baseline_entry("Catbird/Z.swift", "type_body_length", line=50),
                    make_baseline_entry("Catbird/A.swift", "identifier_name", line=10),
                    make_baseline_entry("Catbird/A.swift", "cyclomatic_complexity", line=20),
                    make_baseline_entry("Catbird/A.swift", "identifier_name", line=30),
                ],
            )
            migrated = tmp_path / "migrated.json"
            proc_mig = self._run_cli(
                "--migrate-baseline",
                str(legacy),
                "--output",
                str(migrated),
            )
            self.assertEqual(proc_mig.returncode, 0, msg=proc_mig.stderr)
            self.assertEqual(migrated.read_text(encoding="utf-8"), raw_text)

    def test_malformed_empty_and_invalid_schemas_fail_with_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            valid_budget = self._write_json(tmp_path, "valid.json", make_budget({}))

            budget_cases = {
                "empty.json": "",
                "syntax_error.json": "{not valid json",
                "wrong_type.json": json.dumps("string"),
                "missing_files.json": json.dumps({"schemaVersion": 1}),
                "bad_schema_version.json": json.dumps({"schemaVersion": 99, "files": {}}),
                "negative_count.json": json.dumps({"schemaVersion": 1, "files": {"A.swift": {"colon": -1}}}),
                "bool_count.json": json.dumps({"schemaVersion": 1, "files": {"A.swift": {"colon": True}}}),
                "legacy_missing_violation.json": json.dumps([{"text": "x"}]),
            }

            for filename, content in budget_cases.items():
                bad = tmp_path / filename
                bad.write_text(content, encoding="utf-8")
                with self.subTest(budget_case=filename):
                    proc = self._run_cli("--diff-budgets", str(valid_budget), str(bad))
                    self.assertEqual(proc.returncode, 2)
                    self.assertIn("ERROR:", proc.stderr)

            report_cases = {
                "empty_report.json": "",
                "whitespace_report.json": "   \n",
                "malformed_report.json": "[{broken",
                "not_array_report.json": json.dumps({"files": {}}),
                "missing_rule_report.json": json.dumps([{"file": "A.swift"}]),
            }

            for filename, content in report_cases.items():
                bad = tmp_path / filename
                bad.write_text(content, encoding="utf-8")
                with self.subTest(report_case=filename):
                    proc = self._run_cli("--check", "--budget", str(valid_budget), "--report", str(bad))
                    self.assertEqual(proc.returncode, 2)
                    self.assertIn("ERROR:", proc.stderr)

    def test_shrink_detection_with_live_swiftlint_report(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()

            budget = self._write_json(
                tmp_path,
                "budget.json",
                make_budget(
                    {
                        "Catbird/App/A.swift": {"identifier_name": 2},
                        "Catbird/App/B.swift": {"trailing_comma": 1},
                    }
                ),
            )
            report = self._write_json(
                tmp_path,
                "live.json",
                [make_report_entry(str(repo_root / "Catbird/App/A.swift"), "identifier_name", line=10)],
            )

            proc = self._run_cli(
                "--diff-budgets",
                str(budget),
                str(budget),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("Stale budget entries detected: 2 entry(ies)", proc.stdout)
            self.assertIn("Catbird/App/A.swift | identifier_name: budget 2 -> live 1 (-1)", proc.stdout)
            self.assertIn("Catbird/App/B.swift | trailing_comma: budget 1 -> live 0 (-1)", proc.stdout)

            proc_strict = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
                "--fail-on-shrink",
            )
            self.assertEqual(proc_strict.returncode, 1)

    def test_real_repository_budget_parses_quickly(self) -> None:
        start = time.monotonic()
        counts = ratchet.load_budget_counts(REAL_BUDGET, repo_root=REPO_ROOT)
        elapsed = time.monotonic() - start
        self.assertGreater(sum(counts.values()), 0)
        self.assertLess(elapsed, 1.0, f"Budget parse took {elapsed:.3f}s, expected < 1s")


if __name__ == "__main__":
    unittest.main()
