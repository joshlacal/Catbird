"""Unit tests for scripts/check_periphery_baseline.py and periphery-dead-code.yml."""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import check_periphery_baseline as cpb  # noqa: E402
import check_workflow_guardrails as cwg  # noqa: E402


class PeripheryBaselineTests(unittest.TestCase):
    def test_parse_location_normalizes_absolute_and_relative_paths(self) -> None:
        root = pathlib.Path("/tmp/workspace/Catbird")
        rel, line, col = cpb.parse_location(
            "/tmp/workspace/Catbird/Catbird/Features/Media/Dead.swift:42:7",
            root,
        )
        self.assertEqual((rel, line, col), ("Catbird/Features/Media/Dead.swift", 42, 7))

        rel2, line2, col2 = cpb.parse_location("./Catbird/Core/Foo.swift:10", root)
        self.assertEqual((rel2, line2, col2), ("Catbird/Core/Foo.swift", 10, 1))

    def test_monotonic_baseline_passes_exact_and_fails_on_new_dead_type(self) -> None:
        root = pathlib.Path("/tmp/repo")
        report = [
            {
                "kind": "struct",
                "name": "ExistingDeadHelper",
                "hints": ["unused"],
                "location": "/tmp/repo/Catbird/Features/Legacy/Old.swift:12:8",
            },
            {
                "kind": "struct",
                "name": "WidgetUnused",
                "hints": ["unused"],
                "location": "/tmp/repo/CatbirdFeedWidget/Widget.swift:5:1",
            },
        ]
        findings = cpb.parse_periphery_report(report, root=root)
        self.assertEqual(len(findings), 1)
        baseline = cpb.build_baseline(findings, initialized=True)
        self.assertEqual(baseline["totalUnused"], 1)
        self.assertTrue(baseline["initialized"])

        passed, msgs = cpb.evaluate_against_baseline(baseline, findings, enforce_shrink=True)
        self.assertTrue(passed)
        self.assertEqual(msgs, [])

        # Adding a brand-new unreferenced Swift type in Catbird/ must fail.
        regressed_report = report + [
            {
                "kind": "struct",
                "name": "BrandNewDeadType",
                "hints": ["unused"],
                "location": "/tmp/repo/Catbird/Features/Feed/DeadNew.swift:3:8",
            }
        ]
        regressed_findings = cpb.parse_periphery_report(regressed_report, root=root)
        passed_reg, msgs_reg = cpb.evaluate_against_baseline(baseline, regressed_findings)
        self.assertFalse(passed_reg)
        self.assertEqual(len(msgs_reg), 1)
        self.assertIn("NEW UNUSED DECLARATION", msgs_reg[0])
        self.assertIn("BrandNewDeadType", msgs_reg[0])

        # Removing dead code without updating baseline fails under enforce_shrink.
        passed_drop, msgs_drop = cpb.evaluate_against_baseline(baseline, [], enforce_shrink=True)
        self.assertFalse(passed_drop)
        self.assertIn("UNRATCHETED DEAD-CODE DROP", msgs_drop[0])

    def test_uninitialized_baseline_with_scoped_files_catches_pr_dead_code_only(self) -> None:
        root = pathlib.Path("/tmp/repo")
        uninitialized = {"files": {}, "initialized": False, "schemaVersion": 1, "totalUnused": 0}
        report = [
            {
                "kind": "class",
                "name": "PreExistingDead",
                "hints": ["unused"],
                "location": "/tmp/repo/Catbird/Features/Other/Untouched.swift:20:7",
            },
            {
                "kind": "struct",
                "name": "PRAddedDead",
                "hints": ["unused"],
                "location": "/tmp/repo/Catbird/Features/Feed/Changed.swift:5:8",
            },
        ]
        findings = cpb.parse_periphery_report(report, root=root)

        # Clean changed file passes even when untouched files have pre-existing findings.
        passed_clean, msgs_clean = cpb.evaluate_against_baseline(
            uninitialized,
            findings,
            scoped_files={"Catbird/Features/Media/Views/VideoProgressBar.swift"},
        )
        self.assertTrue(passed_clean)
        self.assertEqual(msgs_clean, [])

        # Changed file introducing an unused type fails.
        passed_dirty, msgs_dirty = cpb.evaluate_against_baseline(
            uninitialized,
            findings,
            scoped_files={"Catbird/Features/Feed/Changed.swift"},
        )
        self.assertFalse(passed_dirty)
        self.assertEqual(len(msgs_dirty), 1)
        self.assertIn("PRAddedDead", msgs_dirty[0])

    def test_diff_baselines_blocks_ceiling_increases_and_allows_initial_seed(self) -> None:
        uninit = {"files": {}, "initialized": False, "schemaVersion": 1, "totalUnused": 0}
        seeded = {
            "files": {"Catbird/A.swift": {"struct:Foo:unused": 1}},
            "initialized": True,
            "schemaVersion": 1,
            "totalUnused": 1,
        }
        # Initial seed from uninitialized -> initialized is allowed.
        self.assertEqual(cpb.diff_baselines(uninit, seeded), [])

        # Shrinking is allowed.
        shrunk = {"files": {}, "initialized": True, "schemaVersion": 1, "totalUnused": 0}
        self.assertEqual(cpb.diff_baselines(seeded, shrunk), [])

        # Increasing any ceiling is blocked.
        bumped = {
            "files": {"Catbird/A.swift": {"struct:Foo:unused": 2}},
            "initialized": True,
            "schemaVersion": 1,
            "totalUnused": 2,
        }
        errs = cpb.diff_baselines(seeded, bumped)
        self.assertEqual(len(errs), 1)
        self.assertIn("ceiling increased", errs[0])

    def test_diff_baselines_allows_newly_included_scope_but_blocks_existing_scope(self) -> None:
        base_cfg = "report_include:\n  - Catbird/Features/**\n"
        head_cfg = "report_include:\n  - Catbird/Features/**\n  - Catbird/Core/**\n  - Catbird/App/**\n"
        added = cpb.newly_included_prefixes(base_cfg, head_cfg)
        self.assertEqual(added, ("Catbird/Core/", "Catbird/App/"))
        self.assertEqual(cpb.newly_included_prefixes(head_cfg, head_cfg), ())

        base = {
            "files": {"Catbird/Features/A.swift": {"struct:Old:unused": 1}},
            "initialized": True,
            "schemaVersion": 1,
            "totalUnused": 1,
        }
        head_expanded = {
            "files": {
                "Catbird/Features/A.swift": {"struct:Old:unused": 1},
                "Catbird/Core/B.swift": {"struct:CoreDead:unused": 1},
                "Catbird/App/C.swift": {"struct:AppDead:unused": 1},
            },
            "initialized": True,
            "schemaVersion": 1,
            "totalUnused": 3,
        }
        # Without scope expansion, Core/App additions are blocked.
        self.assertEqual(len(cpb.diff_baselines(base, head_expanded)), 2)
        # With newly added report_include prefixes, initial seeding of Core/App is allowed.
        self.assertEqual(cpb.diff_baselines(base, head_expanded, allowed_new_prefixes=added), [])

        # Existing Features/ scope still strictly blocks any ceiling increase during scope expansion.
        head_with_feature_regression = {
            "files": {
                "Catbird/Features/A.swift": {"struct:Old:unused": 2},
                "Catbird/Core/B.swift": {"struct:CoreDead:unused": 1},
            },
            "initialized": True,
            "schemaVersion": 1,
            "totalUnused": 3,
        }
        errs = cpb.diff_baselines(base, head_with_feature_regression, allowed_new_prefixes=added)
        self.assertEqual(len(errs), 1)
        self.assertIn("Catbird/Features/A.swift", errs[0])

    def test_periphery_config_includes_features_core_and_app_only(self) -> None:
        cfg_text = (REPO_ROOT / ".periphery.yml").read_text(encoding="utf-8")
        prefixes = cpb.extract_report_include_prefixes(cfg_text)
        self.assertEqual(prefixes, ["Catbird/Features/", "Catbird/Core/", "Catbird/App/"])
        self.assertNotIn("Catbird/AppIntents/", prefixes)
        self.assertIn("retain_public: true", cfg_text)
        self.assertIn("retain_swift_ui_previews: true", cfg_text)

    def test_cli_write_and_check_round_trip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            report_path = tmp_path / "report.json"
            baseline_path = tmp_path / "baseline.json"
            report_path.write_text(
                json.dumps(
                    [
                        {
                            "kind": "enum",
                            "name": "OrphanedEnum",
                            "hints": ["unused"],
                            "location": f"{tmp_path}/Catbird/Features/Test/Orphan.swift:8:6",
                        }
                    ]
                ),
                encoding="utf-8",
            )
            rc_write = cpb.main(
                ["--root", str(tmp_path), "--report", str(report_path), "--write-baseline", str(baseline_path)]
            )
            self.assertEqual(rc_write, 0)
            rc_check = cpb.main(
                [
                    "--root",
                    str(tmp_path),
                    "--report",
                    str(report_path),
                    "--baseline",
                    str(baseline_path),
                    "--check",
                    "--check-ratchet",
                ]
            )
            self.assertEqual(rc_check, 0)

    def test_periphery_workflow_passes_guardrails(self) -> None:
        wf = REPO_ROOT / ".github" / "workflows" / "periphery-dead-code.yml"
        self.assertTrue(wf.exists(), "periphery-dead-code.yml must exist")
        errors = cwg.check_workflow(wf, root=REPO_ROOT)
        self.assertEqual(errors, [])
        text = wf.read_text(encoding="utf-8")
        self.assertNotIn("peripheryapp/periphery/periphery", text)
        self.assertIn("PERIPHERY_VERSION:", text)
        self.assertIn("PERIPHERY_SHA256:", text)
        self.assertIn("--quiet", text)
        self.assertIn("ONLY_ACTIVE_ARCH=YES", text)
        self.assertIn("ARCHS=arm64", text)
        self.assertIn('cache_derived_data: "true"', text)
        self.assertIn("cache_scope: periphery", text)
        self.assertIn("runs-on: ubuntu-24.04", text)
        self.assertIn("merge_group:", text)


if __name__ == "__main__":
    unittest.main()
