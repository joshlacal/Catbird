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
REAL_BASELINE = REPO_ROOT / ".swiftlint-baseline.json"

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


def make_report_entry(file_path: str, rule_id: str, line: int = 1) -> dict:
    return {
        "file": file_path,
        "rule_id": rule_id,
        "line": line,
        "character": 1,
        "severity": "Warning",
        "reason": f"Simulated {rule_id}",
    }


class SwiftLintBaselineRatchetTests(unittest.TestCase):
    def _write_json(self, directory: pathlib.Path, name: str, payload: object) -> pathlib.Path:
        path = directory / name
        path.write_text(json.dumps(payload), encoding="utf-8")
        return path

    def _run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), *args],
            text=True,
            capture_output=True,
        )

    def test_equal_counts_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            entries = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=20),
                make_baseline_entry("Catbird/App/B.swift", "trailing_comma", line=5),
            ]
            base = self._write_json(tmp_path, "base.json", entries)
            # Reordered entries with identical (file, ruleIdentifier) counts.
            head = self._write_json(tmp_path, "head.json", list(reversed(entries)))

            proc = self._run_cli("--base", str(base), "--head", str(head))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("unchanged", proc.stdout)

    def test_baseline_growth_fails_and_lists_every_increased_pair(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base_entries = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
                make_baseline_entry("Catbird/App/B.swift", "trailing_comma", line=5),
            ]
            head_entries = [
                *base_entries,
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=25),
                make_baseline_entry("Catbird/App/B.swift", "function_body_length", line=40),
            ]
            base = self._write_json(tmp_path, "base.json", base_entries)
            head = self._write_json(tmp_path, "head.json", head_entries)

            proc = self._run_cli("--base", str(base), "--head", str(head))
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("Catbird/App/A.swift | identifier_name: 1 -> 2 (+1)", proc.stderr)
            self.assertIn("Catbird/App/B.swift | function_body_length: 0 -> 1 (+1)", proc.stderr)

    def test_new_file_addition_fails_even_if_total_entries_decreased(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base_entries = [
                make_baseline_entry("Catbird/App/Old.swift", "trailing_comma", line=1),
                make_baseline_entry("Catbird/App/Old.swift", "trailing_comma", line=2),
                make_baseline_entry("Catbird/App/Old.swift", "trailing_comma", line=3),
            ]
            head_entries = [
                make_baseline_entry("Catbird/App/New.swift", "cyclomatic_complexity", line=12),
            ]
            base = self._write_json(tmp_path, "base.json", base_entries)
            head = self._write_json(tmp_path, "head.json", head_entries)

            proc = self._run_cli("--base", str(base), "--head", str(head))
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("Catbird/App/New.swift", proc.stderr)
            self.assertIn("cyclomatic_complexity", proc.stderr)
            self.assertIn("[NEW FILE]", proc.stderr)

    def test_reductions_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            base_entries = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=20),
                make_baseline_entry("Catbird/App/B.swift", "trailing_comma", line=5),
            ]
            head_entries = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
            ]
            base = self._write_json(tmp_path, "base.json", base_entries)
            head = self._write_json(tmp_path, "head.json", head_entries)

            proc = self._run_cli("--base", str(base), "--head", str(head))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("reduced by 2", proc.stdout)

    def test_malformed_json_and_invalid_schemas_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            valid = self._write_json(tmp_path, "valid.json", [])

            cases = {
                "syntax_error.json": "{not valid json",
                "not_array.json": json.dumps({"violation": {}}),
                "entry_not_object.json": json.dumps(["oops"]),
                "missing_violation.json": json.dumps([{"text": "x"}]),
                "missing_location.json": json.dumps([{"violation": {"ruleIdentifier": "colon"}}]),
                "missing_file.json": json.dumps(
                    [{"violation": {"location": {}, "ruleIdentifier": "colon"}}]
                ),
                "missing_rule.json": json.dumps(
                    [{"violation": {"location": {"file": "A.swift"}}}]
                ),
                "empty_rule.json": json.dumps(
                    [{"violation": {"location": {"file": "A.swift"}, "ruleIdentifier": "  "}}]
                ),
            }

            for filename, content in cases.items():
                bad = tmp_path / filename
                bad.write_text(content, encoding="utf-8")
                with self.subTest(case=filename):
                    proc = self._run_cli("--base", str(valid), "--head", str(bad))
                    self.assertNotEqual(proc.returncode, 0)
                    self.assertIn("ERROR:", proc.stderr)

    def test_shrink_detection_with_live_swiftlint_report(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            repo_root = tmp_path / "repo"
            repo_root.mkdir()

            baseline_entries = [
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=10),
                make_baseline_entry("Catbird/App/A.swift", "identifier_name", line=20),
                make_baseline_entry("Catbird/App/B.swift", "trailing_comma", line=5),
            ]
            live_report_entries = [
                make_report_entry(str(repo_root / "Catbird/App/A.swift"), "identifier_name", line=10),
            ]
            base = self._write_json(tmp_path, "base.json", baseline_entries)
            head = self._write_json(tmp_path, "head.json", baseline_entries)
            report = self._write_json(tmp_path, "live.json", live_report_entries)

            proc = self._run_cli(
                "--base",
                str(base),
                "--head",
                str(head),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("Stale baseline entries detected: 2 entry(ies)", proc.stdout)
            self.assertIn("Catbird/App/A.swift | identifier_name: baseline 2 -> live 1 (-1)", proc.stdout)
            self.assertIn("Catbird/App/B.swift | trailing_comma: baseline 1 -> live 0 (-1)", proc.stdout)

            proc_strict = self._run_cli(
                "--base",
                str(base),
                "--head",
                str(head),
                "--report",
                str(report),
                "--repo-root",
                str(repo_root),
                "--fail-on-shrink",
            )
            self.assertEqual(proc_strict.returncode, 1)

    def test_real_repository_baseline_parses_quickly(self) -> None:
        start = time.monotonic()
        counts = ratchet.load_baseline_counts(REAL_BASELINE, repo_root=REPO_ROOT)
        elapsed = time.monotonic() - start
        self.assertGreater(sum(counts.values()), 0)
        self.assertLess(elapsed, 1.0, f"Baseline parse took {elapsed:.3f}s, expected < 1s")


if __name__ == "__main__":
    unittest.main()
