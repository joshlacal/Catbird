#!/usr/bin/env python3
"""Unit tests for scripts/ci/shard_tests.py, summarize_xcresult_coverage.py, resolve_pr_base.sh, select_ios_simulator.sh and xcodebuild_stall_watchdog.sh."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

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

    def test_source_fallback_preserves_indented_suites_extensions_and_free_functions(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "Search.swift").write_text(
                '''
                #if os(iOS)
                  @Suite("Search (UIKit)", .serialized)
                  @MainActor
                  struct SearchTests {
                    private struct Fixture { func testHelper() {} }
                    @Test("a } in a name") func opensSheet() {}
                    @Test(.enabled(if: true))
                    @MainActor
                    func testSelection() {
                      let sample = """
                      } @Test func stringOnly() { }
                      """
                      let raw = #"a "quoted" } @Test func notATest() {}"#
                    }
                  }
                  // @Test func commented() { }
                  /* struct Fake { @Test func nested() {} } */
                  @Test("standalone") func testStandalone() {}
                  struct Helper {}
                  struct OtherTests {
                    struct Nested { @Test func other() {} }
                  }
                  extension LegacyTests { func testFromExtension() {} }
                #else
                  @Test func testStandalone() {}
                #endif
                ''',
                encoding="utf-8",
            )
            (root / "More.swift").write_text(
                '''
                #if os(iOS)
                  extension SearchTests { @Test func fromExtension() {} }
                  @MainActor final class LegacyTests: XCTestCase {
                    func testLegacy() {}
                    func helper() {}
                  }
                #endif
                ''',
                encoding="utf-8",
            )
            expected = {
                "CatbirdTests/SearchTests": 3,
                "CatbirdTests/testStandalone()": 1,
                "CatbirdTests/OtherTests": 1,
                "CatbirdTests/LegacyTests": 2,
            }
            actual = shard_tests.discover_from_source(root, "CatbirdTests")
            self.assertEqual(actual, expected)
            # Primary discovery groups nested names by the same top-level selector.
            children = [
                {"testIdentifier": "CatbirdTests/SearchTests/" + name}
                for name in ("opensSheet()", "testSelection()", "fromExtension()")
            ]
            children.extend([
                {"testIdentifier": "CatbirdTests/testStandalone()"},
                {"testIdentifier": "CatbirdTests/OtherTests/Nested/other()"},
                {"testIdentifier": "CatbirdTests/LegacyTests/testLegacy()"},
                {"testIdentifier": "CatbirdTests/LegacyTests/testFromExtension()"},
            ])
            enumeration = root / "enumeration.json"
            enumeration.write_text(json.dumps({"name": "CatbirdTests", "children": children}), encoding="utf-8")
            self.assertEqual(shard_tests.discover_from_enumeration(enumeration, "CatbirdTests"), actual)

    def test_source_fallback_covers_real_repo_unit_and_ui_tests(self) -> None:
        unit_suites = shard_tests.discover_from_source(REPO_ROOT / "CatbirdTests", "CatbirdTests")
        self.assertGreaterEqual(len(unit_suites), 450)
        self.assertIn("CatbirdTests/GatewaySessionRejectionTests", unit_suites)
        self.assertIn("CatbirdTests/MLSSendBlockingTests", unit_suites)
        self.assertIn("CatbirdTests/AdaptiveDetailNavigationTests", unit_suites)
        self.assertIn("CatbirdTests/ComposerOutboxTests", unit_suites)
        self.assertNotIn("CatbirdTests/narrowWidthsDoNotFitTwoPanes()", unit_suites)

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
        with tempfile.TemporaryDirectory() as tmpdir:
            pr_plan = Path(tmpdir) / "Plan.xctestplan"
            target = {"name": "CatbirdTests"}
            skips = ["BulkheadSealTests", "CatbirdTests/MLSResurrectionWave0Tests", "MLSSendBlockingTests/oneTest()"]
            pr_plan.write_text(json.dumps({"testTargets": [{"target": target, "skippedTests": skips}]}))
            skipped = shard_tests.load_skipped_suites_from_test_plan(pr_plan, "CatbirdTests")
            self.assertEqual(skipped, {"CatbirdTests/BulkheadSealTests", "CatbirdTests/MLSResurrectionWave0Tests"})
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

    def test_duration_weighted_sharding_balances_within_15_percent_and_falls_back_to_count(self) -> None:
        suites = {
            "CatbirdTests/AccountDeletionCoordinatorTests": 6,
            "CatbirdTests/InactiveAccountRemovalTests": 9,
            "CatbirdTests/AccountDeletionPreflightExecutionTests": 3,
            "CatbirdTests/SensitiveClipboardAndInviteCacheTests": 6,
        }
        # Add 40 new suites absent from the timing profile to test leaf-count fallback.
        for i in range(40):
            suites[f"CatbirdTests/NewSuite{i:02d}Tests"] = 10 + (i % 5) * 4

        profile_payload = {
            "version": 1,
            "defaultSecondsPerTest": 2.0,
            "suites": {
                "CatbirdTests/AccountDeletionCoordinatorTests": 600.0,
                "CatbirdTests/InactiveAccountRemovalTests": 540.0,
                "CatbirdTests/AccountDeletionPreflightExecutionTests": 480.0,
                "CatbirdTests/SensitiveClipboardAndInviteCacheTests": 320.0,
                "CatbirdUITests/IgnoredUITest": 999.0,
            },
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            profile_path = Path(tmpdir) / "timings.json"
            profile_path.write_text(json.dumps(profile_payload), encoding="utf-8")

            timings, default_spt = shard_tests.load_timing_profile(profile_path, "CatbirdTests")
            self.assertEqual(default_spt, 2.0)
            self.assertNotIn("CatbirdUITests/IgnoredUITest", timings)
            self.assertEqual(timings["CatbirdTests/AccountDeletionCoordinatorTests"], 600.0)

            manifest = shard_tests.partition_suites(
                suites=suites,
                target="CatbirdTests",
                dedicated_specs=[],
                general_shards=4,
                general_prefix="unit",
                timing_profile=timings,
                default_seconds_per_test=default_spt or 1.0,
            )
            self.assertEqual(manifest["weightingMode"], "duration")
            durs = [
                manifest["shardStats"][f"unit-{i}"]["estimatedDurationSeconds"]
                for i in range(1, 5)
            ]
            spread = (max(durs) - min(durs)) / max(durs)
            self.assertLessEqual(spread, 0.15, f"Duration spread exceeded 15%: {durs}")

            # Every multi-minute suite must land in a distinct shard.
            slow_suites = [
                "CatbirdTests/AccountDeletionCoordinatorTests",
                "CatbirdTests/InactiveAccountRemovalTests",
                "CatbirdTests/AccountDeletionPreflightExecutionTests",
                "CatbirdTests/SensitiveClipboardAndInviteCacheTests",
            ]
            slow_shards = {
                shard_name
                for suite_id in slow_suites
                for shard_name, items in manifest["shards"].items()
                if suite_id in items
            }
            self.assertEqual(len(slow_shards), 4)

    def test_extract_suite_durations_from_xcresult_and_load_directly(self) -> None:
        xcresult_tests = {
            "testNodes": [
                {
                    "nodeType": "Test Plan",
                    "name": "PR Unit Tests",
                    "children": [
                        {
                            "nodeType": "Unit test bundle",
                            "name": "CatbirdTests.xctest",
                            "children": [
                                {
                                    "nodeType": "Test Suite",
                                    "name": "AccountDeletionCoordinatorTests",
                                    "nodeIdentifier": "AccountDeletionCoordinatorTests",
                                    "children": [
                                        {
                                            "nodeType": "Test Case",
                                            "name": "testOne()",
                                            "nodeIdentifier": "AccountDeletionCoordinatorTests/testOne()",
                                            "durationInSeconds": 120.5,
                                            "result": "Passed",
                                        },
                                        {
                                            "nodeType": "Test Case",
                                            "name": "testTwo()",
                                            "nodeIdentifier": "AccountDeletionCoordinatorTests/testTwo()",
                                            "duration": "1m 15s",
                                            "result": "Passed",
                                        },
                                    ],
                                },
                                {
                                    "nodeType": "Test Suite",
                                    "name": "FastTests",
                                    "nodeIdentifier": "FastTests",
                                    "duration": "2.25s",
                                    "children": [],
                                },
                            ],
                        }
                    ],
                }
            ]
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            xc_path = Path(tmpdir) / "unit-1-tests.json"
            xc_path.write_text(json.dumps(xcresult_tests), encoding="utf-8")
            timings, default_spt = shard_tests.load_timing_profile(xc_path, "CatbirdTests")
            self.assertIsNone(default_spt)
            self.assertAlmostEqual(
                timings["CatbirdTests/AccountDeletionCoordinatorTests"], 195.5, places=2
            )
            self.assertAlmostEqual(timings["CatbirdTests/FastTests"], 2.25, places=2)

    def test_real_repo_duration_sharding_with_seeded_profile(self) -> None:
        profile_path = REPO_ROOT / ".github" / "ci" / "ios-test-timings.json"
        self.assertTrue(profile_path.is_file(), ".github/ci/ios-test-timings.json must exist")
        with tempfile.TemporaryDirectory() as tmpdir:
            out_path = Path(tmpdir) / "shards.json"
            rc = shard_tests.main(
                [
                    "--target",
                    "CatbirdTests",
                    "--source-dir",
                    str(REPO_ROOT / "CatbirdTests"),
                    "--test-plan",
                    str(REPO_ROOT / "TestPlans" / "PRUnitTests.xctestplan"),
                    "--timing-profile",
                    str(profile_path),
                    "--dedicated-shard",
                    "critical:GatewaySessionRejectionTests,CrossLanguageRealFFITests",
                    "--general-shards",
                    "4",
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
            self.assertEqual(manifest["weightingMode"], "duration")
            durs = [
                manifest["shardStats"][f"unit-{i}"]["estimatedDurationSeconds"]
                for i in range(1, 5)
            ]
            spread = (max(durs) - min(durs)) / max(durs)
            self.assertLessEqual(spread, 0.15, f"Real repo duration spread exceeded 15%: {durs}")
            profile_suites, _ = shard_tests.load_timing_profile(profile_path, "CatbirdTests")
            discovered_or_excluded = set(manifest.get("excludedSuites", []))
            for items in manifest["shards"].values():
                discovered_or_excluded.update(items)
            missing_profile_suites = sorted(set(profile_suites) - discovered_or_excluded)
            self.assertEqual(
                missing_profile_suites,
                [],
                f"ios-test-timings.json references unknown top-level suites: {missing_profile_suites}",
            )
            slow_suites = [
                "CatbirdTests/AccountDeletionCoordinatorTests",
                "CatbirdTests/InactiveAccountRemovalTests",
                "CatbirdTests/AccountDeletionPreflightExecutionTests",
                "CatbirdTests/SensitiveClipboardTestSuite",
            ]
            slow_shards = {
                shard_name
                for suite_id in slow_suites
                for shard_name, items in manifest["shards"].items()
                if suite_id in items
            }
            self.assertEqual(len(slow_shards), 4)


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

    def test_export_timing_profile_and_render_estimated_duration(self) -> None:
        results_json = {
            "testNodes": [
                {
                    "nodeType": "Unit test bundle",
                    "name": "CatbirdTests.xctest",
                    "children": [
                        {
                            "nodeType": "Test Case",
                            "nodeIdentifier": "SlowSuite/testA()",
                            "durationInSeconds": 42.5,
                            "result": "Passed",
                        }
                    ],
                }
            ]
        }
        shard_manifest = {
            "target": "CatbirdTests",
            "totalSuites": 10,
            "totalEstimatedTests": 50,
            "discoverySource": "enumeration",
            "shardStats": {
                "unit-1": {"suites": 10, "estimatedTests": 50, "estimatedDurationSeconds": 125.5},
            },
        }
        md, _ = summarize_xcresult_coverage.build_summary(
            title="Duration Summary",
            marker="<!-- dur -->",
            coverage_data=None,
            summary_data={"totalTestCount": 1, "passedTests": 1, "failedTests": 0, "skippedTests": 0},
            results_data=[results_json],
            shard_manifests=[shard_manifest],
        )
        self.assertIn("Est. Duration", md)
        self.assertIn("125.5s", md)

        timings = summarize_xcresult_coverage.build_timing_profile([results_json])
        self.assertEqual(timings["suites"]["CatbirdTests/SlowSuite"], 42.5)


class ResolvePrBaseTest(unittest.TestCase):
    """The PR diff base must be the merge commit's first parent, not the stale event base SHA."""

    SCRIPT = Path(__file__).resolve().parent / "resolve_pr_base.sh"

    def _git(self, repo: Path, *args: str) -> str:
        env = {
            **os.environ,
            "GIT_AUTHOR_NAME": "ci",
            "GIT_AUTHOR_EMAIL": "ci@example.invalid",
            "GIT_COMMITTER_NAME": "ci",
            "GIT_COMMITTER_EMAIL": "ci@example.invalid",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        return subprocess.run(
            ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True, env=env
        ).stdout.strip()

    def _commit(self, repo: Path, name: str) -> str:
        (repo / name).write_text(name)
        self._git(repo, "add", name)
        self._git(repo, "commit", "-q", "-m", name)
        return self._git(repo, "rev-parse", "HEAD")

    def _resolve(self, repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(self.SCRIPT), *args], cwd=repo, capture_output=True, text=True
        )

    def test_merge_commit_uses_first_parent_not_stale_event_base(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            self._git(repo, "init", "-q", "-b", "main")
            stale_base = self._commit(repo, "base.txt")
            self._git(repo, "checkout", "-q", "-b", "pr")
            self._commit(repo, "pr.txt")
            self._git(repo, "checkout", "-q", "main")
            current_main = self._commit(repo, "landed-on-main.txt")
            self._git(repo, "merge", "-q", "--no-ff", "-m", "synthetic merge", "pr")

            result = self._resolve(repo, stale_base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), current_main)

            changed = self._git(repo, "diff", "--name-only", f"{result.stdout.strip()}...HEAD")
            self.assertEqual(changed.splitlines(), ["pr.txt"])
            # The old behavior: the stale event base blames main's new commit on the PR.
            stale_changed = self._git(repo, "diff", "--name-only", f"{stale_base}...HEAD")
            self.assertIn("landed-on-main.txt", stale_changed.splitlines())

    def test_non_merge_head_falls_back_to_merge_base(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            self._git(repo, "init", "-q", "-b", "main")
            fork_point = self._commit(repo, "base.txt")
            self._git(repo, "checkout", "-q", "-b", "pr")
            self._commit(repo, "pr.txt")
            self._git(repo, "checkout", "-q", "main")
            later_main = self._commit(repo, "landed-on-main.txt")
            self._git(repo, "checkout", "-q", "pr")

            result = self._resolve(repo, later_main)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), fork_point)

    def test_non_merge_head_without_event_base_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            self._git(repo, "init", "-q", "-b", "main")
            self._commit(repo, "base.txt")
            result = self._resolve(repo)
            self.assertNotEqual(result.returncode, 0)


class XcodebuildStallWatchdogTest(unittest.TestCase):
    """xcodebuild_stall_watchdog.sh reports memory and flags a log that stops growing."""

    SCRIPT = Path(__file__).resolve().parent / "xcodebuild_stall_watchdog.sh"

    def test_requires_log_simulator_output_and_a_process(self) -> None:
        result = subprocess.run(
            ["bash", str(self.SCRIPT), "log", "sim", "out"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 64)
        self.assertIn("usage:", result.stderr)

    def watch_two_intervals(self, *, growing: bool) -> str:
        # Exercise the real loop without a wall-clock race, live process listings,
        # or a dependency on CoreSimulator. A third sleep stops the loop.
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            log_file = folder / "shard.log"
            log_file.write_text("started\n")
            stubs = {
                "sleep": """
if [ ! -f first ]; then
    touch first
elif [ ! -f second ]; then
    touch second
    if [ "$GROW_LOG" = yes ]; then echo progress >> shard.log; fi
else
    exit 1
fi
""",
                "pgrep": "exit 1",
                "memory_pressure": "echo 'test memory pressure'",
                "uptime": "echo 'test uptime'",
                "df": "echo 'test disk'",
                "top": "printf 'Processes: first\\nProcesses: second\\n'",
                "xcrun": """
case "$1 $2" in
    "simctl list") echo "Test device (SIMULATOR-ID)" ;;
    "simctl spawn") echo "Test simulator log for $3" ;;
    *) exit 1 ;;
esac
""",
            }
            for name, body in stubs.items():
                executable = folder / name
                executable.write_text("#!/bin/sh\n" + body + "\n")
                executable.chmod(0o700)
            result = subprocess.run(
                ["bash", str(self.SCRIPT), str(log_file), "SIMULATOR-ID", directory, "test-process"],
                cwd=folder,
                env=dict(
                    os.environ,
                    PATH=directory + os.pathsep + os.environ["PATH"],
                    GROW_LOG="yes" if growing else "no",
                    WATCHDOG_INTERVAL_SECONDS="1",
                ),
                capture_output=True,
                text=True,
                timeout=15,
                check=True,
            )
            self.assertEqual(result.stdout.count("no watched process running"), 2)
            return result.stdout

    def test_flags_a_log_that_stopped_growing(self) -> None:
        output = self.watch_two_intervals(growing=False)
        self.assertEqual(output.count("::group::No xcodebuild output"), 1)
        self.assertIn("Processes: second", output)
        self.assertIn("Test device (SIMULATOR-ID)", output)
        self.assertIn("Test simulator log for SIMULATOR-ID", output)
        self.assertEqual(output.count("::endgroup::"), 1)

    def test_does_not_flag_a_growing_log(self) -> None:
        output = self.watch_two_intervals(growing=True)
        self.assertNotIn("::group::", output)
        self.assertNotIn("Test simulator log", output)


class SelectIOSSimulatorTest(unittest.TestCase):
    SCRIPT = REPO_ROOT / "scripts" / "ci" / "select_ios_simulator.sh"
    PREFIX = "com.apple.CoreSimulator.SimRuntime."

    def select(self, devices: dict[str, list[tuple[str, str, bool]]]) -> subprocess.CompletedProcess[str]:
        payload = {
            "devices": {
                self.PREFIX + runtime: [
                    {"udid": udid, "name": name, "isAvailable": available}
                    for udid, name, available in entries
                ]
                for runtime, entries in devices.items()
            }
        }
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "simulators.json"
            path.write_text(json.dumps(payload))
            return subprocess.run(
                ["bash", str(self.SCRIPT), str(path)], capture_output=True, text=True, check=False
            )

    def test_prefers_ios_27_2_and_the_same_phone_model(self) -> None:
        result = self.select(
            {
                "iOS-27-0": [("OLD", "iPhone 18 Pro", True)],
                "iOS-27-2": [
                    ("PAD", "iPad (A16)", True),
                    ("MAX", "iPhone 18 Pro Max", True),
                    ("PRO", "iPhone 18 Pro", True),
                ],
                "iOS-27-2-iPhone19-4": [("DUO", "iPhone Duo", True)],
            }
        )
        self.assertEqual((result.returncode, result.stdout), (0, "PRO\n"), result.stderr)

    def test_falls_back_when_the_preferred_choice_is_missing(self) -> None:
        other_phone = self.select({"iOS-27-2": [("AIR", "iPhone Air", True)]})
        self.assertEqual((other_phone.returncode, other_phone.stdout), (0, "AIR\n"))
        older_runtime = self.select(
            {
                "iOS-27-2": [("GONE", "iPhone 18 Pro", False), ("PAD", "iPad (A16)", True)],
                "iOS-27-0": [("OLD", "iPhone 18 Pro", True)],
            }
        )
        self.assertEqual((older_runtime.returncode, older_runtime.stdout), (0, "OLD\n"))

    def test_fails_without_an_iphone(self) -> None:
        result = self.select({"iOS-27-1": [("DUO", "iPhone Duo", True)]})
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertIn("No available", result.stderr)

    def test_workflows_use_select_ios_simulator_instead_of_hardcoding_ios_27_0(self) -> None:
        workflows_dir = REPO_ROOT / ".github" / "workflows"
        workflow_files = sorted(workflows_dir.glob("*.yml"))
        self.assertTrue(workflow_files)
        for workflow in workflow_files:
            with self.subTest(workflow=workflow.name):
                text = workflow.read_text(encoding="utf-8")
                self.assertNotIn(
                    "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
                    text,
                    f"{workflow.name} must call scripts/ci/select_ios_simulator.sh instead of hardcoding iOS-27-0",
                )
        for name in (
            "ios-keychain-tests.yml",
            "ios-nightly-full-tests.yml",
            "ios-nightly-ui-tests.yml",
            "ios-visual-qa.yml",
        ):
            with self.subTest(workflow=name):
                text = (workflows_dir / name).read_text(encoding="utf-8")
                self.assertIn("scripts/ci/select_ios_simulator.sh", text)


class DurationShardingGuardrailsTest(unittest.TestCase):
    """Balancing may change placement, never test coverage or the release gates."""

    WORKFLOWS = REPO_ROOT / ".github" / "workflows"

    def test_elapsed_time_is_strictly_positive_finite_and_complete(self) -> None:
        for value in (0, -4, "-4s", "1s garbage", "NaN", "inf", "1e999", 10 ** 400, True):
            with self.subTest(value=value):
                self.assertIsNone(shard_tests.parse_duration_seconds(value))
        self.assertAlmostEqual(shard_tests.parse_duration_seconds("2m 0.75s 50ms"), 120.8)
        self.assertAlmostEqual(shard_tests.parse_duration_seconds("750ms"), 0.75)

    def test_profile_changes_weights_without_omitting_tests_or_overrides(self) -> None:
        suites = {f"CatbirdTests/Group{i}": i + 1 for i in range(25)}
        override = "CatbirdTests/Group2/smoke()"
        options = dict(
            suites=suites,
            target="CatbirdTests",
            dedicated_specs=["critical:Group0,Group3"],
            general_shards=4,
            general_prefix="unit",
            suite_overrides={"CatbirdTests/Group2": override},
        )
        before = shard_tests.partition_suites(**options)
        after = shard_tests.partition_suites(
            **options, timing_profile={"CatbirdTests/Group6": 500, "CatbirdTests/Group2": 5000}
        )
        self.assertEqual(before["shards"]["critical"], after["shards"]["critical"])
        self.assertEqual(before["totalEstimatedTests"], after["totalEstimatedTests"])
        expected = (set(suites) - {"CatbirdTests/Group2"}) | {override}
        for manifest in (before, after):
            assigned = [item for shard in manifest["shards"].values() for item in shard]
            self.assertCountEqual(assigned, expected)

    def test_pr_and_nightly_publish_timings_and_preserve_coverage(self) -> None:
        for name, count in (
            ("ios-keychain-tests.yml", 1),
            ("ios-nightly-full-tests.yml", 1),
            ("ios-nightly-ui-tests.yml", 1),
        ):
            with self.subTest(workflow=name):
                text = (self.WORKFLOWS / name).read_text(encoding="utf-8")
                self.assertEqual(text.count("--timing-profile .github/ci/ios-test-timings.json"), count)
                self.assertIn('--output-timings-json "$REPORT_DIR/ios-test-timings.json"', text)
                self.assertIn('${{ env.REPORT_DIR }}/ios-test-timings.json', text)
                self.assertIn("runs-on: xcode-27", text)
                if name == "ios-keychain-tests.yml":
                    self.assertIn("--min-suites 350", text)
                    self.assertIn("Run PR UI smoke tests", text)
                    self.assertIn("needs: [build-for-testing, test-shards, pr-ui-smoke-tests]", text)
                    self.assertIn('ui_result="${{ needs.pr-ui-smoke-tests.result }}"', text)
                    self.assertIn('"$ui_result" != "success"', text)
                    for case in (
                        "testPastingAnImageAttachesItToTheReplyWithoutAPlaceholder",
                        "testLongInlineSourceKeepsEditorAcrossScrollAndRotation",
                    ):
                        self.assertIn(f"InlineReplyComposerUITests/{case}", text)
                    self.assertIn("--general-shards 2", text)
                    self.assertIn("max-parallel: 2", text)
                    self.assertIn("shard: [critical, unit-1, unit-2]", text)
                    self.assertIn("-maximum-test-execution-time-allowance 900", text)
                    self.assertIn("branches: [main, staging]", text)
                    self.assertIn("pull_request:", text)
                    self.assertIn("types: [labeled]", text)
                    self.assertIn("merge_group:", text)
                    self.assertIn("github.event.label.name == 'run-ci'", text)
                    self.assertIn(
                        "if: always() && !cancelled() && (github.event_name != 'pull_request' || "
                        "(github.event.label.name == 'run-ci' && contains(github.event.pull_request.labels.*.name, 'run-ci')))",
                        text,
                    )
                elif name == "ios-nightly-full-tests.yml":
                    self.assertIn("--min-suites 350", text)
                    self.assertIn('--dedicated-shard "mls-lifecycle:', text)
                    self.assertIn("-testPlan NightlyUnitTests", text)
                    self.assertIn("-enableCodeCoverage YES", text)
                    self.assertNotIn("--target CatbirdUITests", text)
                else:
                    self.assertIn("--target CatbirdUITests", text)
                    self.assertIn("--min-suites 20", text)
                    self.assertIn("-testPlan NightlyUITests", text)
                    self.assertIn("-enableCodeCoverage NO", text)
                    self.assertNotIn("-enableCodeCoverage YES", text)
                    self.assertNotIn("xccov", text)

    def test_nightly_split_test_plans_timeouts_parallelism_and_staggered_schedules(self) -> None:
        unit_plan = json.loads((REPO_ROOT / "TestPlans" / "NightlyUnitTests.xctestplan").read_text(encoding="utf-8"))
        self.assertIs(unit_plan["defaultOptions"]["codeCoverage"], True)
        self.assertIs(unit_plan["defaultOptions"]["testTimeoutsEnabled"], True)
        self.assertEqual(unit_plan["defaultOptions"]["defaultTestExecutionTimeAllowance"], 180)
        self.assertEqual(unit_plan["defaultOptions"]["maximumTestExecutionTimeAllowance"], 300)
        self.assertEqual([t["target"]["name"] for t in unit_plan["testTargets"]], ["CatbirdTests"])

        ui_plan = json.loads((REPO_ROOT / "TestPlans" / "NightlyUITests.xctestplan").read_text(encoding="utf-8"))
        self.assertIs(ui_plan["defaultOptions"]["codeCoverage"], False)
        self.assertIs(ui_plan["defaultOptions"]["testTimeoutsEnabled"], True)
        self.assertEqual(ui_plan["defaultOptions"]["defaultTestExecutionTimeAllowance"], 300)
        self.assertEqual(ui_plan["defaultOptions"]["maximumTestExecutionTimeAllowance"], 480)
        self.assertEqual([t["target"]["name"] for t in ui_plan["testTargets"]], ["CatbirdUITests"])
        self.assertEqual(ui_plan["testTargets"][0].get("skippedTests"), ["MLSChatModerationUITests"])

        unit_wf = (self.WORKFLOWS / "ios-nightly-full-tests.yml").read_text(encoding="utf-8")
        self.assertIn("max-parallel: 2", unit_wf)
        self.assertIn("-default-test-execution-time-allowance 180", unit_wf)
        self.assertIn("-maximum-test-execution-time-allowance 300", unit_wf)
        self.assertIn("workflow_dispatch:", unit_wf)
        self.assertIn("scripts/ci/xcodebuild_stall_watchdog.sh", unit_wf)

        ui_wf = (self.WORKFLOWS / "ios-nightly-ui-tests.yml").read_text(encoding="utf-8")
        self.assertIn("max-parallel: 1", ui_wf)
        self.assertIn("-default-test-execution-time-allowance 300", ui_wf)
        self.assertIn("-maximum-test-execution-time-allowance 480", ui_wf)
        self.assertIn("workflow_dispatch:", ui_wf)
        self.assertIn("scripts/ci/xcodebuild_stall_watchdog.sh", ui_wf)

        # Verify no two scheduled xcode-27 workflows share a cron hour.
        def expand_cron_hours(hour_field: str) -> set[int]:
            hours: set[int] = set()
            for part in hour_field.split(","):
                if part == "*":
                    hours.update(range(24))
                elif part.startswith("*/"):
                    step = int(part[2:])
                    hours.update(range(0, 24, step))
                elif "-" in part:
                    start, end = part.split("-", 1)
                    hours.update(range(int(start), int(end) + 1))
                else:
                    hours.add(int(part))
            return hours

        scheduled_xcode_workflows = (
            "ios-nightly-full-tests.yml",
            "ios-nightly-ui-tests.yml",
            "periphery-dead-code.yml",
            "macos-build.yml",
            "release-build-macos.yml",
        )
        seen_hours: dict[int, str] = {}
        for wf_name in scheduled_xcode_workflows:
            text = (self.WORKFLOWS / wf_name).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", text)
            crons = [
                line.split("cron:", 1)[1].strip().strip("\"'")
                for line in text.splitlines()
                if "cron:" in line and not line.lstrip().startswith("#")
            ]
            self.assertTrue(crons, f"{wf_name} must define a cron schedule")
            for expr in crons:
                parts = expr.split()
                self.assertEqual(len(parts), 5, f"Invalid cron expression in {wf_name}: {expr}")
                for hour in expand_cron_hours(parts[1]):
                    self.assertNotIn(
                        hour,
                        seen_hours,
                        f"Scheduled xcode-27 hour collision at {hour:02d}:xx UTC between {seen_hours.get(hour)} and {wf_name}",
                    )
                    seen_hours[hour] = wf_name

    def test_nightly_compatibility_plan_matches_split_targets_and_scheme_defaults(self) -> None:
        combined_plan = json.loads(
            (REPO_ROOT / "TestPlans" / "NightlyFullAndUITests.xctestplan").read_text(encoding="utf-8")
        )
        unit_plan = json.loads(
            (REPO_ROOT / "TestPlans" / "NightlyUnitTests.xctestplan").read_text(encoding="utf-8")
        )
        ui_plan = json.loads(
            (REPO_ROOT / "TestPlans" / "NightlyUITests.xctestplan").read_text(encoding="utf-8")
        )

        self.assertEqual(
            combined_plan["testTargets"],
            unit_plan["testTargets"] + ui_plan["testTargets"],
        )

        scheme_root = ET.fromstring(
            (REPO_ROOT / "Catbird.xcodeproj" / "xcshareddata" / "xcschemes" / "Catbird.xcscheme").read_text(
                encoding="utf-8"
            )
        )
        plan_refs = {
            elem.attrib["reference"]: elem.attrib.get("default")
            for elem in scheme_root.findall("./TestAction/TestPlans/TestPlanReference")
        }
        self.assertEqual(
            [ref for ref, is_default in plan_refs.items() if is_default == "YES"],
            ["container:TestPlans/PRUnitTests.xctestplan"],
        )
        for non_default_ref in (
            "container:TestPlans/NightlyUnitTests.xctestplan",
            "container:TestPlans/NightlyUITests.xctestplan",
            "container:TestPlans/NightlyFullAndUITests.xctestplan",
        ):
            self.assertIn(non_default_ref, plan_refs)
            self.assertIsNone(plan_refs[non_default_ref])

        unit_wf = (self.WORKFLOWS / "ios-nightly-full-tests.yml").read_text(encoding="utf-8")
        self.assertIn("-testPlan NightlyUnitTests", unit_wf)
        self.assertNotIn("NightlyFullAndUITests", unit_wf)
        self.assertNotIn("NightlyUITests", unit_wf)

        ui_wf = (self.WORKFLOWS / "ios-nightly-ui-tests.yml").read_text(encoding="utf-8")
        self.assertIn("-testPlan NightlyUITests", ui_wf)
        self.assertIn("--test-plan TestPlans/NightlyUITests.xctestplan", ui_wf)
        self.assertNotIn("NightlyFullAndUITests", ui_wf)
        self.assertNotIn("NightlyUnitTests", ui_wf)

    def test_ui_smoke_failure_blocks_the_pr_summary(self) -> None:
        text = (self.WORKFLOWS / "ios-keychain-tests.yml").read_text(encoding="utf-8")
        verdict = text.split("      - name: Enforce build and test shard verdict", 1)[1]
        script = verdict.split("run: |", 1)[1].split("\n      - name:", 1)[0]
        for build, shards, ui in (
            ("success", "success", "success"),
            ("success", "success", "failure"),
            ("success", "success", "skipped"),
            ("success", "success", "cancelled"),
            ("failure", "success", "success"),
            ("success", "failure", "success"),
        ):
            with self.subTest(build=build, shards=shards, ui=ui):
                check = script.replace("${{ needs.build-for-testing.result }}", build)
                check = check.replace("${{ needs.test-shards.result }}", shards)
                check = check.replace("${{ needs.pr-ui-smoke-tests.result }}", ui)
                result = subprocess.run(["bash", "-c", check], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0 if build == shards == ui == "success" else 1)

    def test_mac_job_cache_keys_use_the_selected_xcode(self) -> None:
        for name in ("catbird-macros-tests.yml", "swift-lint-format.yml"):
            text = (self.WORKFLOWS / name).read_text(encoding="utf-8")
            version = text.split("DEVELOPER_DIR: /Applications/Xcode_", 1)[1].split(".app", 1)[0]
            cache_lines = [line for line in text.splitlines() if "${{ runner.arch }}" in line]
            self.assertTrue(cache_lines)
            for line in cache_lines:
                self.assertIn(f"-xcode{version}-", line)

    def test_local_and_hosted_periphery_compare_the_same_scope(self) -> None:
        for path in (REPO_ROOT / "scripts/ci/local_checks.sh", self.WORKFLOWS / "periphery-dead-code.yml"):
            with self.subTest(path=path.name):
                text = path.read_text(encoding="utf-8")
                self.assertRegex(text, r'git show "\$\{?BASE(?:_SHA)?\}?:\.periphery\.yml"')
                self.assertIn("--diff-budgets", text)
                self.assertIn("--base-config", text)
                self.assertIn("--head-config .periphery.yml", text)
                self.assertIn("--check", text)

    def test_pinned_xcode_consolidated_lint_and_deferred_periphery(self) -> None:
        self.assertFalse((self.WORKFLOWS / "design-lint.yml").exists())
        for name in ("swift-lint-format.yml", "catbird-macros-tests.yml", "periphery-dead-code.yml"):
            text = (self.WORKFLOWS / name).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", text)
            self.assertIn("DEVELOPER_DIR: /Applications/Xcode_27.1.app/Contents/Developer", text)

        lint_wf = (self.WORKFLOWS / "swift-lint-format.yml").read_text(encoding="utf-8")
        self.assertIn("scripts/check_swift_format.sh", lint_wf)
        self.assertIn("scripts/check_swiftlint_baseline_hook.sh", lint_wf)
        self.assertIn("scripts/design_lint.sh --check-ratchet", lint_wf)
        self.assertIn("DESIGN_DEBT_APPROVED", lint_wf)
        self.assertIn("types: [labeled]", lint_wf)
        self.assertIn("merge_group:", lint_wf)
        self.assertIn("github.event.label.name == 'run-ci'", lint_wf)
        self.assertIn("github.event.merge_group.base_sha || github.event.before", lint_wf)

        periphery = (self.WORKFLOWS / "periphery-dead-code.yml").read_text(encoding="utf-8")
        triggers = periphery.split("concurrency:", 1)[0]
        pr_block = triggers.split("push:", 1)[0]
        self.assertIn("pull_request:", pr_block)
        self.assertNotIn("Catbird/**", pr_block)
        self.assertIn(".periphery-baseline.json", pr_block)
        self.assertIn(".periphery.yml", pr_block)
        self.assertIn("merge_group:", triggers)
        self.assertIn("runs-on: ubuntu-24.04", periphery)
        self.assertIn("if: github.event_name == 'pull_request'", periphery)
        self.assertIn("if: github.event_name != 'pull_request'", periphery)
        self.assertIn("ONLY_ACTIVE_ARCH=YES", periphery)
        self.assertIn("ARCHS=arm64", periphery)
        self.assertIn('cache_derived_data: "true"', periphery)
        self.assertIn("cache_scope: periphery", periphery)
        self.assertIn("periphery scan", periphery)
        self.assertIn("--diff-budgets", periphery)

        setup_action = (REPO_ROOT / ".github/actions/setup-xcode-workspace/action.yml").read_text(encoding="utf-8")
        self.assertIn("cache_scope:", setup_action)
        self.assertIn("derived-data-v2-${{ inputs.cache_scope }}-", setup_action)


if __name__ == "__main__":
    unittest.main()
