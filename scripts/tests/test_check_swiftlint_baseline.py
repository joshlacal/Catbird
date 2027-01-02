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


def make_baseline_entry(
    file_path: str,
    rule_id: str,
    line: int = 1,
    severity: str = "warning",
) -> dict:
    return {
        "text": "let example = 1",
        "violation": {
            "location": {
                "file": file_path,
                "line": line,
                "character": 1,
            },
            "ruleIdentifier": rule_id,
            "severity": severity,
            "reason": f"Simulated {rule_id}",
        },
    }


def make_budget(
    files: dict[str, dict[str, int]],
    errors: dict[str, dict[str, int]] | None = None,
    schema_version: int = 2,
) -> dict:
    doc: dict = {
        "files": files,
        "schemaVersion": schema_version,
    }
    if errors is not None or schema_version >= 2:
        doc["errors"] = errors if errors is not None else {}
    return doc


def make_report_entry(
    file_path: str,
    rule_id: str,
    line: int = 1,
    character: int | None = 1,
    reason: str | None = None,
    severity: str = "Warning",
) -> dict:
    return {
        "file": file_path,
        "rule_id": rule_id,
        "line": line,
        "character": character,
        "severity": severity,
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
                make_report_entry(str(repo_root / "Catbird/Z.swift"), "type_body_length", line=50, severity="Error"),
                make_report_entry(str(repo_root / "Catbird/A.swift"), "identifier_name", line=10, severity="Warning"),
                make_report_entry(
                    str(repo_root / "Catbird/A.swift"), "cyclomatic_complexity", line=20, severity="Error"
                ),
                make_report_entry(str(repo_root / "Catbird/A.swift"), "identifier_name", line=30, severity="Warning"),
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
                    "errors": {
                        "Catbird/A.swift": {
                            "cyclomatic_complexity": 1,
                        },
                        "Catbird/Z.swift": {
                            "type_body_length": 1,
                        },
                    },
                    "files": {
                        "Catbird/A.swift": {
                            "cyclomatic_complexity": 1,
                            "identifier_name": 2,
                        },
                        "Catbird/Z.swift": {
                            "type_body_length": 1,
                        },
                    },
                    "schemaVersion": 2,
                },
            )
            self.assertEqual(list(parsed["files"].keys()), ["Catbird/A.swift", "Catbird/Z.swift"])
            self.assertEqual(
                list(parsed["files"]["Catbird/A.swift"].keys()),
                ["cyclomatic_complexity", "identifier_name"],
            )
            self.assertEqual(list(parsed["errors"].keys()), ["Catbird/A.swift", "Catbird/Z.swift"])

            # Verify --migrate-baseline produces identical output from legacy baseline format.
            legacy = self._write_json(
                tmp_path,
                "legacy.json",
                [
                    make_baseline_entry("Catbird/Z.swift", "type_body_length", line=50, severity="error"),
                    make_baseline_entry("Catbird/A.swift", "identifier_name", line=10, severity="warning"),
                    make_baseline_entry("Catbird/A.swift", "cyclomatic_complexity", line=20, severity="error"),
                    make_baseline_entry("Catbird/A.swift", "identifier_name", line=30, severity="warning"),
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
                "negative_count.json": json.dumps({"schemaVersion": 2, "files": {"A.swift": {"colon": -1}}}),
                "bool_count.json": json.dumps({"schemaVersion": 2, "files": {"A.swift": {"colon": True}}}),
                "errors_not_object.json": json.dumps({"schemaVersion": 2, "files": {}, "errors": []}),
                "negative_error_count.json": json.dumps(
                    {"schemaVersion": 2, "files": {"A.swift": {"colon": 1}}, "errors": {"A.swift": {"colon": -1}}}
                ),
                "bool_error_count.json": json.dumps(
                    {"schemaVersion": 2, "files": {"A.swift": {"colon": 1}}, "errors": {"A.swift": {"colon": True}}}
                ),
                "errors_exceed_total.json": json.dumps(
                    {"schemaVersion": 2, "files": {"A.swift": {"colon": 1}}, "errors": {"A.swift": {"colon": 2}}}
                ),
                "errors_without_file_entry.json": json.dumps(
                    {"schemaVersion": 2, "files": {}, "errors": {"A.swift": {"colon": 1}}}
                ),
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

    def test_check_error_severity_line_shift_passes_warning_to_error_fails_error_to_warning_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()

            # File A has 1 grandfathered warning (0 errors) for file_length.
            # File B has 1 grandfathered error (1 error) for type_body_length.
            # File C has 2 total (1 warning + 1 error) for function_body_length.
            budget = self._write_json(
                tmp_path,
                "budget.json",
                make_budget(
                    files={
                        "Catbird/App/InlineReplyValidationFixture.swift": {"file_length": 1},
                        "Catbird/App/BigType.swift": {"type_body_length": 1},
                        "Catbird/App/Mixed.swift": {"function_body_length": 2},
                    },
                    errors={
                        "Catbird/App/BigType.swift": {"type_body_length": 1},
                        "Catbird/App/Mixed.swift": {"function_body_length": 1},
                    },
                ),
            )

            # 1. Line shifts with preserved severities -> PASS.
            shifted_report = self._write_json(
                tmp_path,
                "shifted.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/InlineReplyValidationFixture.swift"),
                        "file_length",
                        line=455,
                        severity="Warning",
                        reason="File should contain 400 lines or less: currently contains 455",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/BigType.swift"),
                        "type_body_length",
                        line=310,
                        severity="Error",
                        reason="Type body should span 350 lines or less: currently spans 385",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/Mixed.swift"),
                        "function_body_length",
                        line=120,
                        severity="Warning",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/Mixed.swift"),
                        "function_body_length",
                        line=240,
                        severity="Error",
                    ),
                ],
            )
            proc_shift = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(shifted_report),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc_shift.returncode, 0, msg=proc_shift.stderr)
            self.assertIn("4 live violation(s) within budget of 4 (errors: 2/2)", proc_shift.stdout)

            # 2. Warning-to-error escalation (same total count 1->1, error count 0->1) -> FAIL.
            escalated_report = self._write_json(
                tmp_path,
                "escalated.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/InlineReplyValidationFixture.swift"),
                        "file_length",
                        line=1001,
                        character=1,
                        severity="Error",
                        reason="File should contain 400 lines or less: currently contains 1001",
                    ),
                ],
            )
            proc_escalate = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(escalated_report),
                "--repo-root",
                str(repo_root),
                "--files",
                "Catbird/App/InlineReplyValidationFixture.swift",
            )
            self.assertEqual(proc_escalate.returncode, 1)
            self.assertIn(
                "Catbird/App/InlineReplyValidationFixture.swift | file_length: "
                "error budget 0 -> live 1 (+1) (total 1/1)",
                proc_escalate.stderr,
            )
            self.assertIn(
                "Catbird/App/InlineReplyValidationFixture.swift:1001:1: file_length [Error]",
                proc_escalate.stderr,
            )

            # 3. Mixed file warning-to-error escalation (total 2->2, errors 1->2) -> FAIL.
            mixed_escalated = self._write_json(
                tmp_path,
                "mixed_escalated.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/Mixed.swift"),
                        "function_body_length",
                        line=120,
                        severity="Error",
                    ),
                    make_report_entry(
                        str(repo_root / "Catbird/App/Mixed.swift"),
                        "function_body_length",
                        line=240,
                        severity="Error",
                    ),
                ],
            )
            proc_mixed_fail = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(mixed_escalated),
                "--repo-root",
                str(repo_root),
                "--files",
                "Catbird/App/Mixed.swift",
            )
            self.assertEqual(proc_mixed_fail.returncode, 1)
            self.assertIn("error budget 1 -> live 2 (+1) (total 2/2)", proc_mixed_fail.stderr)

            # 4. Error-to-warning downgrade (same total count 1->1, error count 1->0) -> PASS.
            downgraded_report = self._write_json(
                tmp_path,
                "downgraded.json",
                [
                    make_report_entry(
                        str(repo_root / "Catbird/App/BigType.swift"),
                        "type_body_length",
                        line=310,
                        severity="Warning",
                        reason="Type body should span 250 lines or less: currently spans 290",
                    ),
                ],
            )
            proc_downgrade = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(downgraded_report),
                "--repo-root",
                str(repo_root),
                "--files",
                "Catbird/App/BigType.swift",
            )
            self.assertEqual(proc_downgrade.returncode, 0, msg=proc_downgrade.stderr)
            self.assertIn("1 live violation(s) within budget of 1 (errors: 0/1)", proc_downgrade.stdout)
            self.assertIn("1 error ceiling(s)", proc_downgrade.stdout)

            # Downgrading an error to a warning is also detected by --fail-on-shrink.
            proc_downgrade_strict = self._run_cli(
                "--check",
                "--budget",
                str(budget),
                "--report",
                str(downgraded_report),
                "--repo-root",
                str(repo_root),
                "--files",
                "Catbird/App/BigType.swift",
                "--fail-on-shrink",
            )
            self.assertEqual(proc_downgrade_strict.returncode, 1)

    def test_diff_budgets_blocks_error_count_growth_and_allows_error_reduction(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base_warning = self._write_json(
                tmp_path,
                "base_warning.json",
                make_budget(
                    files={"Catbird/App/A.swift": {"file_length": 1}},
                    errors={},
                ),
            )
            head_error = self._write_json(
                tmp_path,
                "head_error.json",
                make_budget(
                    files={"Catbird/App/A.swift": {"file_length": 1}},
                    errors={"Catbird/App/A.swift": {"file_length": 1}},
                ),
            )

            # Raising error budget from 0 -> 1 while keeping total 1 -> 1 must fail.
            proc_grow = self._run_cli("--diff-budgets", str(base_warning), str(head_error))
            self.assertEqual(proc_grow.returncode, 1)
            self.assertIn("Catbird/App/A.swift | file_length [errors]: 0 -> 1 (+1)", proc_grow.stderr)

            # Reducing error budget from 1 -> 0 while keeping total 1 -> 1 must pass.
            proc_shrink = self._run_cli("--diff-budgets", str(head_error), str(base_warning))
            self.assertEqual(proc_shrink.returncode, 0, msg=proc_shrink.stderr)
            self.assertIn("errors reduced by 1", proc_shrink.stdout)

            # Legacy baseline with error migrates with 0 delta to v2 budget and fails if error count grows.
            legacy_with_error = self._write_json(
                tmp_path,
                "legacy_error.json",
                [make_baseline_entry("Catbird/App/A.swift", "file_length", line=1001, severity="error")],
            )
            proc_mig = self._run_cli("--diff-budgets", str(legacy_with_error), str(head_error))
            self.assertEqual(proc_mig.returncode, 0, msg=proc_mig.stderr)
            self.assertIn("unchanged (1 total entries, 1 errors)", proc_mig.stdout)

            legacy_with_warning = self._write_json(
                tmp_path,
                "legacy_warning.json",
                [make_baseline_entry("Catbird/App/A.swift", "file_length", line=437, severity="warning")],
            )
            proc_mig_fail = self._run_cli("--diff-budgets", str(legacy_with_warning), str(head_error))
            self.assertEqual(proc_mig_fail.returncode, 1)
            self.assertIn("Catbird/App/A.swift | file_length [errors]: 0 -> 1 (+1)", proc_mig_fail.stderr)

    def test_v1_budget_without_errors_key_defaults_error_budget_to_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            v1_budget = self._write_json(
                tmp_path,
                "v1.json",
                make_budget({"Catbird/App/A.swift": {"file_length": 1}}, schema_version=1),
            )
            report = self._write_json(
                tmp_path,
                "error_report.json",
                [make_report_entry("Catbird/App/A.swift", "file_length", line=1001, severity="Error")],
            )
            proc = self._run_cli("--check", "--budget", str(v1_budget), "--report", str(report))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("error budget 0 -> live 1 (+1)", proc.stderr)

    def test_real_repository_budget_parses_quickly_and_blocks_warning_to_error(self) -> None:
        start = time.monotonic()
        budget = ratchet.load_budget(REAL_BUDGET, repo_root=REPO_ROOT)
        elapsed = time.monotonic() - start
        self.assertGreater(sum(budget.totals.values()), 0)
        self.assertGreater(sum(budget.errors.values()), 0)
        self.assertLess(elapsed, 1.0, f"Budget parse took {elapsed:.3f}s, expected < 1s")

        # Reproduce the exact InlineReplyValidationFixture.swift file_length Warning -> Error case.
        fixture = "Catbird/App/InlineReplyValidationFixture.swift"
        self.assertEqual(budget.totals.get((fixture, "file_length"), 0), 1)
        self.assertEqual(budget.errors.get((fixture, "file_length"), 0), 0)
        with tempfile.TemporaryDirectory() as tmp:
            report = self._write_json(
                pathlib.Path(tmp),
                "repro.json",
                [
                    make_report_entry(
                        fixture,
                        "file_length",
                        line=1001,
                        character=1,
                        severity="Error",
                        reason="File should contain 400 lines or less: currently contains 1001",
                    )
                ],
            )
            proc = self._run_cli(
                "--check",
                "--budget",
                str(REAL_BUDGET),
                "--report",
                str(report),
                "--files",
                fixture,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("error budget 0 -> live 1 (+1)", proc.stderr)


if __name__ == "__main__":
    unittest.main()
