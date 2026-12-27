"""Unit tests for scripts/ci/check_typecheck_warnings.py and PR summary integration."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "ci"))

import check_typecheck_warnings  # noqa: E402
import summarize_xcresult_coverage  # noqa: E402


CLEAN_LOG = """\
Build target Catbird of project Catbird with configuration Debug
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/FeedView.swift:42:10: warning: expression took 120ms to type-check (limit: 200ms)
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/FeedView.swift:90:5: warning: unused variable 'x'
** TEST BUILD SUCCEEDED **
"""

REGRESSED_LOG = """\
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Views/FeedsStartPage.swift:245:12: warning: expression took 342ms to type-check (limit: 200ms)
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Views/FeedsStartPage.swift:120:15: warning: instance method 'accountHeaderView()' took 412ms to type-check (limit: 200ms)
/Users/runner/work/_temp/SourcePackages/checkouts/ExternalPkg/Sources/Slow.swift:10:1: warning: expression took 999ms to type-check (limit: 200ms)
"""

BASELINED_LOG = """\
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Views/FeedsStartPage.swift:120:15: warning: instance method 'accountHeaderView()' took 260ms to type-check (limit: 200ms)
/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Views/FeedsStartPage.swift:245:12: warning: expression took 230ms to type-check (limit: 200ms)
"""


class TypecheckWarningsTests(unittest.TestCase):
    def test_clean_log_passes_and_ignores_warnings_below_threshold(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            log_path = tmp_path / "build.log"
            out_json = tmp_path / "out.json"
            out_md = tmp_path / "out.md"
            log_path.write_text(CLEAN_LOG, encoding="utf-8")

            rc = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--threshold-ms",
                    "200",
                    "--output-json",
                    str(out_json),
                    "--output-md",
                    str(out_md),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc, 0)
            report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(report["status"], "PASS")
            self.assertEqual(report["totalWarnings"], 0)
            self.assertEqual(report["violationCount"], 0)
            self.assertIn("No Swift type-checking warnings exceeded", out_md.read_text(encoding="utf-8"))

    def test_regressed_log_fails_and_excludes_external_packages(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            log_path = tmp_path / "build.log"
            out_json = tmp_path / "out.json"
            out_md = tmp_path / "out.md"
            log_path.write_text(REGRESSED_LOG, encoding="utf-8")

            rc = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--threshold-ms",
                    "200",
                    "--output-json",
                    str(out_json),
                    "--output-md",
                    str(out_md),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc, 1)
            report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(report["status"], "FAIL")
            # External SourcePackages warning must be ignored when --repo-root is set
            self.assertEqual(report["totalWarnings"], 2)
            self.assertEqual(report["violationCount"], 2)
            files = {v["file"] for v in report["violations"]}
            self.assertEqual(files, {"Catbird/Features/Feed/Views/FeedsStartPage.swift"})
            kinds = {v["kind"] for v in report["violations"]}
            self.assertEqual(kinds, {"expression", "function"})
            md = out_md.read_text(encoding="utf-8")
            self.assertIn("FeedsStartPage.swift:120", md)
            self.assertIn("FeedsStartPage.swift:245", md)
            self.assertIn("412ms", md)
            self.assertIn("342ms", md)

    def test_baseline_matched_log_passes_and_worsened_or_extra_occurrence_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            baseline_path = tmp_path / "baseline.json"
            log_path = tmp_path / "build.log"
            out_json = tmp_path / "out.json"

            # Seed baseline from BASELINED_LOG via --write-baseline
            log_path.write_text(BASELINED_LOG, encoding="utf-8")
            rc_write = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--threshold-ms",
                    "200",
                    "--tolerance-ms",
                    "50",
                    "--write-baseline",
                    str(baseline_path),
                ]
            )
            self.assertEqual(rc_write, 0)

            # 1. Exact baseline match passes
            rc_match = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--baseline",
                    str(baseline_path),
                    "--output-json",
                    str(out_json),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc_match, 0)
            match_report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(match_report["status"], "PASS")
            self.assertEqual(match_report["baselinedCount"], 2)
            self.assertEqual(match_report["violationCount"], 0)

            # 2. Within tolerance (+50ms: 260 -> 305) still passes
            jitter_log = BASELINED_LOG.replace("260ms", "305ms")
            log_path.write_text(jitter_log, encoding="utf-8")
            rc_jitter = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--baseline",
                    str(baseline_path),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc_jitter, 0)

            # 3. Worsened beyond tolerance (260 + 50 = 310 -> 412ms) fails
            log_path.write_text(REGRESSED_LOG, encoding="utf-8")
            rc_worse = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--baseline",
                    str(baseline_path),
                    "--output-json",
                    str(out_json),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc_worse, 1)
            worse_report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(worse_report["status"], "FAIL")
            reasons = {v["reason"] for v in worse_report["violations"]}
            self.assertEqual(reasons, {"worsened"})

            # 4. Adding a second slow expression in the same baselined file fails
            extra_expr_log = (
                BASELINED_LOG
                + "/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Views/FeedsStartPage.swift:310:8: "
                "warning: expression took 215ms to type-check (limit: 200ms)\n"
            )
            log_path.write_text(extra_expr_log, encoding="utf-8")
            rc_extra = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--baseline",
                    str(baseline_path),
                    "--output-json",
                    str(out_json),
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc_extra, 1)
            extra_report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(extra_report["violationCount"], 1)
            self.assertEqual(extra_report["violations"][0]["reason"], "new_occurrence")

    def test_committed_baseline_file_is_valid_json(self) -> None:
        baseline_path = REPO_ROOT / ".github/ci/typecheck-warnings-baseline.json"
        self.assertTrue(baseline_path.is_file())
        baseline = check_typecheck_warnings.load_baseline(baseline_path)
        self.assertEqual(baseline["thresholdMs"], 200)
        self.assertIsInstance(baseline["entries"], dict)
        # An unseeded (empty) baseline must stay report-only so existing slow
        # expressions do not fail build-for-testing before test shards run.
        if not baseline["entries"]:
            self.assertTrue(baseline["reportOnly"])

    def test_report_only_mode_exits_zero_emits_warnings_and_preserves_passing_summary(self) -> None:
        import io
        from contextlib import redirect_stdout

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            log_path = tmp_path / "build.log"
            out_json = tmp_path / "out.json"
            out_md = tmp_path / "out.md"
            log_path.write_text(REGRESSED_LOG, encoding="utf-8")

            # Using the committed unseeded baseline (reportOnly: true) must exit 0
            # and emit ::warning instead of ::error.
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = check_typecheck_warnings.main(
                    [
                        "--log",
                        str(log_path),
                        "--repo-root",
                        "/Users/runner/work/Catbird/Catbird",
                        "--baseline",
                        str(REPO_ROOT / ".github/ci/typecheck-warnings-baseline.json"),
                        "--output-json",
                        str(out_json),
                        "--output-md",
                        str(out_md),
                    ]
                )
            self.assertEqual(rc, 0)
            stdout = buf.getvalue()
            self.assertIn("::warning file=Catbird/Features/Feed/Views/FeedsStartPage.swift", stdout)
            self.assertNotIn("::error ", stdout)

            report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(report["status"], "WARN")
            self.assertTrue(report["reportOnly"])
            self.assertEqual(report["violationCount"], 2)

            md = out_md.read_text(encoding="utf-8")
            self.assertIn("### Swift Type-Check Warnings: **WARN** (report-only)", md)
            self.assertIn("| WARN |", md)

            # PR summary stays PASS when tests pass and type-check is report-only.
            summary_md, summary_report = summarize_xcresult_coverage.build_summary(
                title="Catbird iOS PR Tests & Code Coverage",
                marker="<!-- catbird-pr-test-coverage-summary -->",
                coverage_data=[],
                summary_data=[{"passedTests": 10, "failedTests": 0, "skippedTests": 0}],
                results_data=[],
                shard_manifests=[],
                typecheck_warnings=report,
            )
            self.assertEqual(summary_report["status"], "PASS")
            self.assertIn("### Swift Type-Check Warnings: **WARN** (report-only)", summary_md)
            self.assertIn("| WARN |", summary_md)

            # --write-baseline flips reportOnly to false when seeding a baseline.
            seeded_path = tmp_path / "seeded.json"
            rc_write = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--write-baseline",
                    str(seeded_path),
                ]
            )
            self.assertEqual(rc_write, 0)
            seeded = check_typecheck_warnings.load_baseline(seeded_path)
            self.assertFalse(seeded["reportOnly"])
            self.assertEqual(len(seeded["entries"]), 2)

            # --report-only CLI flag also forces report-only even with a seeded baseline.
            extra_log = (
                REGRESSED_LOG
                + "/Users/runner/work/Catbird/Catbird/Catbird/Features/Feed/Other.swift:12:4: "
                "warning: expression took 250ms to type-check (limit: 200ms)\n"
            )
            log_path.write_text(extra_log, encoding="utf-8")
            rc_flag = check_typecheck_warnings.main(
                [
                    "--log",
                    str(log_path),
                    "--repo-root",
                    "/Users/runner/work/Catbird/Catbird",
                    "--baseline",
                    str(seeded_path),
                    "--report-only",
                    "--no-annotations",
                ]
            )
            self.assertEqual(rc_flag, 0)

    def test_summarize_xcresult_coverage_renders_typecheck_warnings(self) -> None:
        warnings = check_typecheck_warnings.parse_log_text(
            REGRESSED_LOG,
            repo_root=Path("/Users/runner/work/Catbird/Catbird"),
            threshold_ms=200,
        )
        tc_report = check_typecheck_warnings.evaluate_warnings(
            warnings,
            baseline_entries={},
            threshold_ms=200,
            tolerance_ms=0,
        )
        md, report = summarize_xcresult_coverage.build_summary(
            title="Catbird iOS PR Tests & Code Coverage",
            marker="<!-- catbird-pr-test-coverage-summary -->",
            coverage_data=[],
            summary_data=[],
            results_data=[],
            shard_manifests=[],
            typecheck_warnings=tc_report,
        )
        self.assertEqual(report["status"], "FAIL")
        self.assertIn("typecheckWarnings", report)
        self.assertIn("### Swift Type-Check Warnings: **FAIL**", md)
        self.assertIn("FeedsStartPage.swift:120", md)
        self.assertIn("accountHeaderView()", md)

    def test_ios_keychain_coverage_summary_skips_cancelled_runs(self) -> None:
        workflow_path = REPO_ROOT / ".github" / "workflows" / "ios-keychain-tests.yml"
        text = workflow_path.read_text(encoding="utf-8")
        marker = "  coverage-and-summary:\n"
        self.assertIn(marker, text)
        job_block = text.split(marker, 1)[1].split("\n    steps:\n", 1)[0]
        if_lines = [line.strip() for line in job_block.splitlines() if line.strip().startswith("if:")]
        self.assertEqual(len(if_lines), 1, f"Expected single job-level if: in coverage-and-summary, got {if_lines}")
        self.assertIn("always()", if_lines[0])
        self.assertIn("!cancelled()", if_lines[0])


if __name__ == "__main__":
    unittest.main()
