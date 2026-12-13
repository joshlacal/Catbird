#!/usr/bin/env python3
"""Unit tests for scripts/ci/shard_tests.py and summarize_xcresult_coverage.py."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import shard_tests
import summarize_xcresult_coverage


REPO_ROOT = Path(__file__).resolve().parents[2]


class ShardTestsUnitTest(unittest.TestCase):
    def test_enumeration_discovery_and_lpt_sharding(self) -> None:
        enum_payload = {
            "values": [
                {
                    "kind": "testPlanConfiguration",
                    "name": "PR Unit Tests",
                    "children": [
                        {
                            "kind": "testBundle",
                            "name": "CatbirdTests",
                            "testIdentifier": "CatbirdTests",
                            "children": [
                                {
                                    "kind": "testSuite",
                                    "name": "GatewaySessionRejectionTests",
                                    "testIdentifier": "CatbirdTests/GatewaySessionRejectionTests",
                                    "children": [
                                        {"kind": "testCase", "name": f"t{i}()"} for i in range(6)
                                    ],
                                },
                                {
                                    "kind": "testSuite",
                                    "name": "FeedTests",
                                    "testIdentifier": "CatbirdTests/FeedTests",
                                    "children": [
                                        {"kind": "testCase", "name": f"t{i}()"} for i in range(20)
                                    ],
                                },
                                {
                                    "kind": "testSuite",
                                    "name": "ProfileTests",
                                    "testIdentifier": "CatbirdTests/ProfileTests",
                                    "children": [
                                        {"kind": "testCase", "name": f"t{i}()"} for i in range(15)
                                    ],
                                },
                                {
                                    "kind": "testSuite",
                                    "name": "ModerationTests",
                                    "testIdentifier": "CatbirdTests/ModerationTests",
                                    "children": [
                                        {"kind": "testCase", "name": f"t{i}()"} for i in range(10)
                                    ],
                                },
                                {
                                    "kind": "testSuite",
                                    "name": "SettingsTests",
                                    "testIdentifier": "CatbirdTests/SettingsTests",
                                    "children": [
                                        {"kind": "testCase", "name": f"t{i}()"} for i in range(5)
                                    ],
                                },
                            ],
                        }
                    ],
                }
            ]
        }

        with tempfile.TemporaryDirectory() as tmpdir:
            enum_path = Path(tmpdir) / "enum.json"
            enum_path.write_text(json.dumps(enum_payload), encoding="utf-8")

            suites = shard_tests.discover_from_enumeration(enum_path, "CatbirdTests")
            self.assertEqual(len(suites), 5)
            self.assertEqual(suites["CatbirdTests/FeedTests"], 20)

            manifest = shard_tests.partition_suites(
                suites=suites,
                target="CatbirdTests",
                dedicated_specs=["critical:GatewaySessionRejectionTests"],
                general_shards=2,
                general_prefix="unit",
            )
            self.assertEqual(
                manifest["shards"]["critical"],
                ["CatbirdTests/GatewaySessionRejectionTests"],
            )
            # LPT bin packing: [20, 5] = 25 and [15, 10] = 25
            self.assertEqual(manifest["shardStats"]["unit-1"]["estimatedTests"], 25)
            self.assertEqual(manifest["shardStats"]["unit-2"]["estimatedTests"], 25)
            self.assertEqual(manifest["totalSuites"], 5)
            self.assertEqual(manifest["totalEstimatedTests"], 56)

    def test_missing_dedicated_suite_raises_by_default(self) -> None:
        suites = {"CatbirdTests/AlphaTests": 3}
        with self.assertRaises(ValueError):
            shard_tests.partition_suites(
                suites=suites,
                target="CatbirdTests",
                dedicated_specs=["critical:DoesNotExistTests"],
                general_shards=1,
                general_prefix="unit",
            )

    def test_suite_override_and_min_suites_floor(self) -> None:
        enum_payload = {
            "values": [
                {
                    "kind": "testBundle",
                    "name": "CatbirdTests",
                    "testIdentifier": "CatbirdTests",
                    "children": [
                        {
                            "kind": "testSuite",
                            "name": "MediaAndImagePerformanceTests",
                            "testIdentifier": "CatbirdTests/MediaAndImagePerformanceTests",
                            "children": [
                                {"kind": "testCase", "name": f"bench{i}()"} for i in range(6)
                            ],
                        },
                        {
                            "kind": "testSuite",
                            "name": "OtherTests",
                            "testIdentifier": "CatbirdTests/OtherTests",
                            "children": [
                                {"kind": "testCase", "name": "t1()"},
                                {"kind": "testCase", "name": "t2()"},
                            ],
                        },
                    ],
                }
            ]
        }

        with tempfile.TemporaryDirectory() as tmpdir:
            enum_path = Path(tmpdir) / "enum.json"
            out_path = Path(tmpdir) / "shards.json"
            enum_path.write_text(json.dumps(enum_payload), encoding="utf-8")

            # Below --min-suites floor must fail
            rc_fail = shard_tests.main(
                [
                    "--target",
                    "CatbirdTests",
                    "--enumeration-json",
                    str(enum_path),
                    "--general-shards",
                    "1",
                    "--min-suites",
                    "5",
                    "--output",
                    str(out_path),
                ]
            )
            self.assertEqual(rc_fail, 1)
            self.assertFalse(out_path.exists())

            # At floor with --suite-override must succeed and replace suite in critical
            rc_ok = shard_tests.main(
                [
                    "--target",
                    "CatbirdTests",
                    "--enumeration-json",
                    str(enum_path),
                    "--dedicated-shard",
                    "critical:MediaAndImagePerformanceTests",
                    "--suite-override",
                    "MediaAndImagePerformanceTests=CatbirdTests/MediaAndImagePerformanceTests/hlsFeedPreviewWaitsForBuffer()",
                    "--general-shards",
                    "1",
                    "--general-prefix",
                    "unit",
                    "--min-suites",
                    "2",
                    "--output",
                    str(out_path),
                ]
            )
            self.assertEqual(rc_ok, 0)
            manifest = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(
                manifest["shards"]["critical"],
                ["CatbirdTests/MediaAndImagePerformanceTests/hlsFeedPreviewWaitsForBuffer()"],
            )
            self.assertEqual(manifest["shards"]["unit-1"], ["CatbirdTests/OtherTests"])
            self.assertEqual(manifest["shardStats"]["critical"]["estimatedTests"], 1)

    def test_source_fallback_covers_real_repo_unit_and_ui_tests(self) -> None:
        unit_suites = shard_tests.discover_from_source(REPO_ROOT / "CatbirdTests", "CatbirdTests")
        self.assertGreaterEqual(len(unit_suites), 450)
        self.assertIn("CatbirdTests/GatewaySessionRejectionTests", unit_suites)
        self.assertIn("CatbirdTests/MLSSendBlockingTests", unit_suites)

        manifest = shard_tests.partition_suites(
            suites=unit_suites,
            target="CatbirdTests",
            dedicated_specs=["critical:GatewaySessionRejectionTests,CrossLanguageRealFFITests"],
            general_shards=4,
            general_prefix="unit",
        )
        # Verify balanced distribution across 4 general shards
        loads = [manifest["shardStats"][f"unit-{i}"]["estimatedTests"] for i in range(1, 5)]
        self.assertLessEqual(max(loads) - min(loads), 50)

        ui_suites = shard_tests.discover_from_source(REPO_ROOT / "CatbirdUITests", "CatbirdUITests")
        # Lower bounds plus a known suite: exact counts break whenever a UI
        # suite or test is added on main.
        self.assertGreaterEqual(len(ui_suites), 20)
        self.assertGreaterEqual(sum(ui_suites.values()), 100)
        self.assertIn("CatbirdUITests/InlineReplyComposerUITests", ui_suites)
        self.assertTrue(all(count > 0 for count in ui_suites.values()))

    def test_test_plan_skipped_tests_and_exclude_suites(self) -> None:
        pr_plan = REPO_ROOT / "TestPlans" / "PRUnitTests.xctestplan"
        skipped = shard_tests.load_skipped_suites_from_test_plan(pr_plan, "CatbirdTests")
        self.assertIn("CatbirdTests/BulkheadSealTests", skipped)
        self.assertIn("CatbirdTests/MLSResurrectionWave0Tests", skipped)
        self.assertGreaterEqual(len(skipped), 17)

        with tempfile.TemporaryDirectory() as tmpdir:
            out_path = Path(tmpdir) / "shards.json"
            rc = shard_tests.main(
                [
                    "--target",
                    "CatbirdTests",
                    "--source-dir",
                    str(REPO_ROOT / "CatbirdTests"),
                    "--test-plan",
                    str(pr_plan),
                    "--exclude-suites",
                    "ExtraExcludedSuite",
                    "--dedicated-shard",
                    "critical:GatewaySessionRejectionTests,CrossLanguageRealFFITests",
                    "--general-shards",
                    "2",
                    "--general-prefix",
                    "unit",
                    "--min-suites",
                    "350",
                    "--output",
                    str(out_path),
                ]
            )
            self.assertEqual(rc, 0)
            manifest = json.loads(out_path.read_text(encoding="utf-8"))
            assigned = {s for items in manifest["shards"].values() for s in items}
            for quarantined in skipped:
                self.assertNotIn(quarantined, assigned)
            self.assertIn("CatbirdTests/ExtraExcludedSuite", manifest["excludedSuites"])
            self.assertIn("CatbirdTests/GatewaySessionRejectionTests", manifest["shards"]["critical"])


class SummarizeCoverageUnitTest(unittest.TestCase):
    def test_build_summary_markdown_and_json(self) -> None:
        coverage_json = {
            "lineCoverage": 0.625,
            "coveredLines": 5000,
            "executableLines": 8000,
            "targets": [
                {
                    "name": "Catbird.app",
                    "lineCoverage": 0.65,
                    "coveredLines": 4550,
                    "executableLines": 7000,
                    "files": [{"name": "A.swift"}, {"name": "B.swift"}],
                },
                {
                    "name": "CatbirdTests.xctest",
                    "lineCoverage": 0.45,
                    "coveredLines": 450,
                    "executableLines": 1000,
                    "files": [{"name": "ATests.swift"}],
                },
            ],
        }
        summary_json = {
            "totalTestCount": 120,
            "passedTests": 119,
            "failedTests": 0,
            "skippedTests": 1,
            "expectedFailures": 0,
        }
        shard_manifest = {
            "target": "CatbirdTests",
            "totalSuites": 50,
            "totalEstimatedTests": 120,
            "discoverySource": "enumeration",
            "shardStats": {
                "critical": {"suites": 10, "estimatedTests": 30},
                "unit-1": {"suites": 40, "estimatedTests": 90},
            },
        }

        md, report = summarize_xcresult_coverage.build_summary(
            title="PR Coverage",
            marker="<!-- test-marker -->",
            coverage_data=coverage_json,
            summary_data=summary_json,
            results_data=None,
            shard_manifests=[shard_manifest],
        )

        self.assertIn("<!-- test-marker -->", md)
        self.assertIn("**Status:** PASS", md)
        self.assertIn("62.50%", md)
        self.assertIn("`Catbird.app`", md)
        self.assertEqual(report["status"], "PASS")
        self.assertEqual(report["tests"]["passed"], 119)
        self.assertEqual(report["coverage"]["targets"][0]["name"], "Catbird.app")

    def test_multi_shard_aggregation(self) -> None:
        cov_shard_1 = {
            "coveredLines": 10,
            "executableLines": 30,
            "targets": [
                {
                    "name": "Catbird.app",
                    "coveredLines": 10,
                    "executableLines": 30,
                    "files": [
                        {
                            "name": "Feed.swift",
                            "path": "/src/Feed.swift",
                            "coveredLines": 10,
                            "executableLines": 30,
                            "functions": [
                                {"name": "a()", "lineNumber": 1, "coveredLines": 10, "executableLines": 10},
                                {"name": "b()", "lineNumber": 20, "coveredLines": 0, "executableLines": 20},
                            ],
                        }
                    ],
                }
            ],
        }
        cov_shard_2 = {
            "coveredLines": 20,
            "executableLines": 30,
            "targets": [
                {
                    "name": "Catbird.app",
                    "coveredLines": 20,
                    "executableLines": 30,
                    "files": [
                        {
                            "name": "Feed.swift",
                            "path": "/src/Feed.swift",
                            "coveredLines": 20,
                            "executableLines": 30,
                            "functions": [
                                {"name": "a()", "lineNumber": 1, "coveredLines": 5, "executableLines": 10},
                                {"name": "b()", "lineNumber": 20, "coveredLines": 15, "executableLines": 20},
                            ],
                        }
                    ],
                }
            ],
        }
        sum_1 = {"totalTestCount": 40, "passedTests": 40, "failedTests": 0, "skippedTests": 0}
        sum_2 = {"totalTestCount": 60, "passedTests": 59, "failedTests": 0, "skippedTests": 1}

        md, report = summarize_xcresult_coverage.build_summary(
            title="Sharded PR Coverage",
            marker="<!-- sharded -->",
            coverage_data=[cov_shard_1, cov_shard_2],
            summary_data=[sum_1, sum_2],
            results_data=[],
            shard_manifests=[],
        )

        self.assertEqual(report["status"], "PASS")
        self.assertEqual(report["tests"]["total"], 100)
        self.assertEqual(report["tests"]["passed"], 99)
        self.assertEqual(report["tests"]["skipped"], 1)
        # Function a() max=10/10, function b() max=15/20 => 25/30 = 83.33%
        self.assertEqual(report["coverage"]["coveredLines"], 25)
        self.assertEqual(report["coverage"]["executableLines"], 30)
        self.assertTrue(report["coverageAggregatedAcrossShards"])
        self.assertIn("aggregated across shards", md)


class WorkflowSummaryCancellationGuardTest(unittest.TestCase):
    """Ensure fan-in summary jobs skip on cancelled workflows instead of failing."""

    def _job_if_condition(self, workflow_path: Path, job_id: str) -> str:
        lines = workflow_path.read_text(encoding="utf-8").splitlines()
        in_jobs = False
        in_target_job = False
        for line in lines:
            if line.startswith("jobs:"):
                in_jobs = True
                continue
            if not in_jobs:
                continue
            if line.startswith(f"  {job_id}:"):
                in_target_job = True
                continue
            if in_target_job:
                if line and not line.startswith("    "):
                    break
                stripped = line.strip()
                if stripped.startswith("if:"):
                    return stripped[len("if:"):].strip()
        self.fail(f"Could not find job-level 'if:' for {job_id} in {workflow_path}")

    def test_pr_and_nightly_summary_jobs_skip_when_cancelled(self) -> None:
        checks = [
            (
                REPO_ROOT / ".github" / "workflows" / "ios-keychain-tests.yml",
                "coverage-and-summary",
                ["build-for-testing", "test-shards"],
            ),
            (
                REPO_ROOT / ".github" / "workflows" / "ios-nightly-full-tests.yml",
                "nightly-merge-and-report",
                ["build-nightly", "nightly-unit-and-mls-tests", "nightly-ui-tests"],
            ),
        ]
        for wf_path, job_id, upstream_jobs in checks:
            cond = self._job_if_condition(wf_path, job_id)
            self.assertNotEqual(
                cond,
                "always()",
                msg=f"{wf_path.name}:{job_id} must not use 'if: always()' (fails cancelled runs)",
            )
            self.assertIn("!cancelled()", cond, msg=f"{wf_path.name}:{job_id} missing !cancelled()")
            for upstream in upstream_jobs:
                self.assertIn(
                    f"needs.{upstream}.result != 'cancelled'",
                    cond,
                    msg=f"{wf_path.name}:{job_id} missing cancellation check for {upstream}",
                )


if __name__ == "__main__":
    unittest.main()
