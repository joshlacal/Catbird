"""Unit tests for scripts/check_sibling_drift.py including direct Swift packages."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
import urllib.error

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import check_sibling_drift as drift  # noqa: E402


class SiblingAndSwiftDriftTests(unittest.TestCase):
  def setUp(self):
    self._tmp = tempfile.TemporaryDirectory()
    self.addCleanup(self._tmp.cleanup)
    self.root = Path(self._tmp.name)

    self.manifest_path = self.root / "ios-dependencies.json"
    self.manifest_path.write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "packages": {
                    "Petrel": {
                        "repository": "joshlacal/Petrel",
                        "revision": "a" * 40,
                        "publishedRevision": "a" * 40,
                    },
                    "PetrelCatbird": {
                        "repository": "joshlacal/PetrelCatbird",
                        "revision": "b" * 40,
                    },
                    "CatbirdMLSCore": {
                        "repository": "joshlacal/CatbirdMLSCore",
                        "revision": "c" * 40,
                    },
                },
                "nativeArtifact": {
                    "url": "https://github.com/joshlacal/CatbirdMLSCore/releases/download/v1.5.49/CatbirdMLSFFI.xcframework.zip",
                    "checksum": "d" * 64,
                },
            }
        ),
        encoding="utf-8",
    )

    self.mlscore_swift = self.root / "CatbirdMLSCore-Package.swift"
    self.mlscore_swift.write_text(
        f"""
        .package(url: "https://github.com/joshlacal/Petrel.git", revision: "{'a' * 40}")
        .package(url: "https://github.com/joshlacal/PetrelCatbird.git", revision: "{'b' * 40}")
        url: "https://github.com/joshlacal/CatbirdMLSCore/releases/download/v1.5.49/CatbirdMLSFFI.xcframework.zip"
        """,
        encoding="utf-8",
    )

    self.deps_manifest = self.root / "Packages/CatbirdDependencies/Package.swift"
    self.deps_manifest.parent.mkdir(parents=True)
    self.deps_manifest.write_text(
        """
        let package = Package(
          name: "CatbirdDependencies",
          dependencies: [
            .package(url: "https://github.com/kean/Nuke.git", from: "14.0.1"),
            .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.8.0"),
            .package(url: "https://github.com/joshlacal/BluemojiKit", revision: "e" * 40),
          ]
        )
        """.replace('"e" * 40', '"' + ("e" * 40) + '"'),
        encoding="utf-8",
    )

    self.macros_manifest = self.root / "Packages/CatbirdMacros/Package.swift"
    self.macros_manifest.parent.mkdir(parents=True)
    self.macros_manifest.write_text(
        """
        let package = Package(
          name: "CatbirdMacros",
          dependencies: [
            .package(url: "https://github.com/swiftlang/swift-syntax", "600.0.0"..<"700.0.0")
          ]
        )
        """,
        encoding="utf-8",
    )

    self.resolved_path = self.root / "Package.resolved"
    self.resolved_path.write_text(
        json.dumps(
            {
                "version": 3,
                "pins": [
                    {
                        "identity": "nuke",
                        "kind": "remoteSourceControl",
                        "location": "https://github.com/kean/Nuke.git",
                        "state": {"revision": "1" * 40, "version": "14.0.2"},
                    },
                    {
                        "identity": "grdb.swift",
                        "kind": "remoteSourceControl",
                        "location": "https://github.com/groue/GRDB.swift.git",
                        "state": {"revision": "2" * 40, "version": "7.11.1"},
                    },
                    {
                        "identity": "bluemojikit",
                        "kind": "remoteSourceControl",
                        "location": "https://github.com/joshlacal/BluemojiKit",
                        "state": {"revision": "e" * 40},
                    },
                    {
                        "identity": "swift-syntax",
                        "kind": "remoteSourceControl",
                        "location": "https://github.com/swiftlang/swift-syntax",
                        "state": {"revision": "3" * 40, "version": "604.0.0"},
                    },
                ],
            }
        ),
        encoding="utf-8",
    )

  def test_reports_direct_swift_package_updates_and_renders_markdown(self):
    def fake_github_json(path, token=None):
      responses = {
          "/repos/joshlacal/Petrel": {"default_branch": "main"},
          "/repos/joshlacal/Petrel/commits/main": {"sha": "a" * 40},
          "/repos/joshlacal/PetrelCatbird": {"default_branch": "main"},
          "/repos/joshlacal/PetrelCatbird/commits/main": {"sha": "b" * 40},
          "/repos/joshlacal/CatbirdMLSCore": {"default_branch": "main"},
          "/repos/joshlacal/CatbirdMLSCore/commits/main": {"sha": "c" * 40},
          "/repos/joshlacal/CatbirdMLSCore/releases/latest": {"tag_name": "v1.5.49"},
          # Nuke has a major bump (15.0.0) and a prerelease (16.0.0-beta.1 that must be ignored).
          "/repos/kean/Nuke/releases/latest": {"tag_name": "15.0.0"},
          "/repos/kean/Nuke/tags?per_page=100": [
              {"name": "16.0.0-beta.1"},
              {"name": "15.0.0"},
              {"name": "14.0.2"},
          ],
          # GRDB has a minor update within range using v-prefixed tag.
          "/repos/groue/GRDB.swift/tags?per_page=100": [
              {"name": "v7.12.0"},
              {"name": "v7.11.1"},
          ],
          # BluemojiKit is revision-pinned.
          "/repos/joshlacal/BluemojiKit/tags?per_page=100": [],
          # swift-syntax is already up to date.
          "/repos/swiftlang/swift-syntax/tags?per_page=100": [
              {"name": "604.0.0"},
              {"name": "605.0.0-prerelease"},
          ],
      }
      if path in responses:
        return responses[path]
      raise urllib.error.HTTPError(path, 404, "Not Found", {}, None)

    deps_before = self.deps_manifest.read_text(encoding="utf-8")
    resolved_before = self.resolved_path.read_text(encoding="utf-8")

    with mock.patch.object(drift, "github_json", side_effect=fake_github_json):
      report = drift.build_report(
          self.manifest_path,
          mlscore_package_swift_path=self.mlscore_swift,
          resolved_path=self.resolved_path,
          package_manifests=(self.deps_manifest, self.macros_manifest),
      )

    self.assertTrue(report["drift_detected"])
    by_id = {pkg["identity"]: pkg for pkg in report["swift_packages"]}
    self.assertEqual(set(by_id), {"nuke", "grdb.swift", "bluemojikit", "swift-syntax"})

    self.assertTrue(by_id["nuke"]["drifted"])
    self.assertEqual(by_id["nuke"]["upstream_latest_tag"], "15.0.0")
    self.assertFalse(by_id["nuke"]["within_manifest_range"])
    self.assertEqual(by_id["nuke"]["status"], "Update available (manifest bump)")

    self.assertTrue(by_id["grdb.swift"]["drifted"])
    self.assertEqual(by_id["grdb.swift"]["upstream_latest_tag"], "v7.12.0")
    self.assertTrue(by_id["grdb.swift"]["within_manifest_range"])
    self.assertEqual(by_id["grdb.swift"]["status"], "Update available (in range)")

    self.assertFalse(by_id["bluemojikit"]["drifted"])
    self.assertEqual(by_id["bluemojikit"]["status"], "Pinned by revision")

    self.assertFalse(by_id["swift-syntax"]["drifted"])
    self.assertEqual(by_id["swift-syntax"]["upstream_latest_tag"], "604.0.0")
    self.assertEqual(by_id["swift-syntax"]["status"], "Up to date")

    markdown = drift.render_markdown(report)
    self.assertIn("### Direct Swift Package Updates", markdown)
    self.assertIn("`nuke`", markdown)
    self.assertIn("`15.0.0`", markdown)
    self.assertIn("`v7.12.0`", markdown)
    self.assertIn("`swift-syntax`", markdown)
    self.assertIn("OpenSourceLicenseCatalog.swift", markdown)

    # Read-only guarantee: manifests and lockfile untouched.
    self.assertEqual(self.deps_manifest.read_text(encoding="utf-8"), deps_before)
    self.assertEqual(self.resolved_path.read_text(encoding="utf-8"), resolved_before)

  def test_workflow_remains_read_only(self):
    workflow_text = (REPO_ROOT / ".github/workflows/sibling-drift-check.yml").read_text(
        encoding="utf-8"
    )
    self.assertIn("permissions:\n  contents: read", workflow_text)
    self.assertNotIn("contents: write", workflow_text)


if __name__ == "__main__":
  unittest.main()
