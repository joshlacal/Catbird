"""Unit tests for scripts/check_package_lockfile.py and Dependabot config."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import check_package_lockfile as lockfile  # noqa: E402


def _write_json(path: Path, payload: dict) -> None:
  path.parent.mkdir(parents=True, exist_ok=True)
  path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _pin(identity: str, location: str, *, version: str | None = None, revision: str = "a" * 40, branch: str | None = None) -> dict:
  state: dict[str, str] = {"revision": revision}
  if version is not None:
    state["version"] = version
  if branch is not None:
    state["branch"] = branch
  return {
      "identity": identity,
      "kind": "remoteSourceControl",
      "location": location,
      "state": state,
  }


class SemVerTests(unittest.TestCase):
  def test_ordering_and_prerelease_precedence(self):
    ordered = [
        "0.2.1",
        "1.0.0-alpha",
        "1.0.0-alpha.1",
        "1.0.0-alpha.beta",
        "1.0.0-beta",
        "1.0.0-beta.2",
        "1.0.0-beta.11",
        "1.0.0-rc.1",
        "1.0.0",
        "1.0.1",
        "1.1.0",
        "2.0.0",
        "604.0.0",
    ]
    parsed = [lockfile.SemVer.parse(v) for v in ordered]
    for left, right in zip(parsed, parsed[1:]):
      self.assertLess(left, right)
      self.assertGreater(right, left)
      self.assertNotEqual(left, right)

  def test_build_metadata_ignored_for_equality(self):
    self.assertEqual(
        lockfile.SemVer.parse("1.2.3+build.1"),
        lockfile.SemVer.parse("1.2.3+build.2"),
    )

  def test_v_prefix_optional_flag(self):
    self.assertEqual(
        lockfile.SemVer.parse("v14.0.2", allow_v_prefix=True),
        lockfile.SemVer.parse("14.0.2"),
    )
    with self.assertRaises(ValueError):
      lockfile.SemVer.parse("v14.0.2")


class ManifestParsingTests(unittest.TestCase):
  def test_parses_all_supported_requirement_forms_and_ignores_comments_and_local_paths(self):
    manifest = """
    // swift-tools-version: 6.0
    import PackageDescription
    /*
      .package(url: "https://github.com/ignored/commented-out.git", from: "1.0.0")
      /* nested block comment */
    */
    let package = Package(
      name: "Fixture",
      dependencies: [
        .package(path: "../LocalSibling"),
        // .package(url: "https://github.com/ignored/line-comment.git", from: "2.0.0"),
        .package(url: "https://github.com/kean/Nuke.git", from: "14.0.1"),
        .package(name: "ExactPkg", url: "https://github.com/org/ExactPkg.git", exact: "1.2.3"),
        .package(url: "https://github.com/org/LegacyExact.git", .exact("2.3.4")),
        .package(
          url: "https://github.com/joshlacal/BluemojiKit",
          revision: "b816b25fdcbed70359979f1ae57ef6e7843334e9"
        ),
        .package(url: "https://github.com/org/LegacyRev.git", .revision("0123456789abcdef0123456789abcdef01234567")),
        .package(url: "https://github.com/org/ClosedRange.git", "1.0.0"..."2.0.0"),
        .package(url: "https://github.com/swiftlang/swift-syntax", "600.0.0"..<"700.0.0"),
        .package(url: "https://github.com/org/MajorPkg.git", .upToNextMajor(from: "3.4.0")),
        .package(url: "https://github.com/org/MinorPkg.git", .upToNextMinor(from: "3.4.0")),
      ]
    )
    """
    reqs = {r.identity: r for r in lockfile.parse_package_swift(manifest)}
    self.assertEqual(
        set(reqs),
        {
            "nuke",
            "exactpkg",
            "legacyexact",
            "bluemojikit",
            "legacyrev",
            "closedrange",
            "swift-syntax",
            "majorpkg",
            "minorpkg",
        },
    )

    self.assertTrue(reqs["nuke"].satisfies_version(lockfile.SemVer.parse("14.0.1")))
    self.assertTrue(reqs["nuke"].satisfies_version(lockfile.SemVer.parse("14.99.0")))
    self.assertFalse(reqs["nuke"].satisfies_version(lockfile.SemVer.parse("14.0.0")))
    self.assertFalse(reqs["nuke"].satisfies_version(lockfile.SemVer.parse("15.0.0")))
    self.assertFalse(reqs["nuke"].satisfies_version(lockfile.SemVer.parse("15.0.0-alpha.1")))

    self.assertTrue(reqs["exactpkg"].satisfies_version(lockfile.SemVer.parse("1.2.3")))
    self.assertFalse(reqs["exactpkg"].satisfies_version(lockfile.SemVer.parse("1.2.4")))
    self.assertTrue(reqs["legacyexact"].satisfies_version(lockfile.SemVer.parse("2.3.4")))

    self.assertTrue(reqs["closedrange"].satisfies_version(lockfile.SemVer.parse("1.0.0")))
    self.assertTrue(reqs["closedrange"].satisfies_version(lockfile.SemVer.parse("2.0.0")))
    self.assertFalse(reqs["closedrange"].satisfies_version(lockfile.SemVer.parse("2.0.1")))

    self.assertTrue(reqs["swift-syntax"].satisfies_version(lockfile.SemVer.parse("604.0.0")))
    self.assertFalse(reqs["swift-syntax"].satisfies_version(lockfile.SemVer.parse("700.0.0")))

    self.assertTrue(reqs["majorpkg"].satisfies_version(lockfile.SemVer.parse("3.9.9")))
    self.assertFalse(reqs["majorpkg"].satisfies_version(lockfile.SemVer.parse("4.0.0")))

    self.assertTrue(reqs["minorpkg"].satisfies_version(lockfile.SemVer.parse("3.4.9")))
    self.assertFalse(reqs["minorpkg"].satisfies_version(lockfile.SemVer.parse("3.5.0")))

    ok, _ = reqs["bluemojikit"].satisfies_pin_state(
        {"revision": "b816b25fdcbed70359979f1ae57ef6e7843334e9"}
    )
    self.assertTrue(ok)
    ok_mismatch, _ = reqs["bluemojikit"].satisfies_pin_state({"revision": "f" * 40})
    self.assertFalse(ok_mismatch)


class LockfileValidationTests(unittest.TestCase):
  def test_committed_repo_passes_cli(self):
    proc = subprocess.run(
        [sys.executable, str(SCRIPTS_DIR / "check_package_lockfile.py")],
        text=True,
        capture_output=True,
    )
    self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
    self.assertIn("Validated", proc.stdout)

  def _copy_minimal_workspace(self, tmp_root: Path) -> Path:
    ws_resolved = tmp_root / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    ws_resolved.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(lockfile.DEFAULT_WORKSPACE_RESOLVED, ws_resolved)
    for rel in (
        "Packages/CatbirdDependencies/Package.swift",
        "Packages/CatbirdMacros/Package.swift",
        "Packages/CatbirdMacros/Package.resolved",
        "Packages/CatbirdShared/Package.swift",
        "Packages/CatbirdStoryCanvas/Package.swift",
    ):
      dest = tmp_root / rel
      dest.parent.mkdir(parents=True, exist_ok=True)
      shutil.copy2(REPO_ROOT / rel, dest)
    return ws_resolved

  def test_major_bump_in_catbird_dependencies_without_lockfile_update_fails(self):
    with tempfile.TemporaryDirectory() as td:
      tmp_root = Path(td)
      ws_resolved = self._copy_minimal_workspace(tmp_root)
      deps_manifest = tmp_root / "Packages/CatbirdDependencies/Package.swift"
      deps_manifest.write_text(
          deps_manifest.read_text(encoding="utf-8").replace(
              '.package(url: "https://github.com/kean/Nuke.git", from: "14.0.1")',
              '.package(url: "https://github.com/kean/Nuke.git", from: "15.0.0")',
          ),
          encoding="utf-8",
      )
      proc = subprocess.run(
          [
              sys.executable,
              str(SCRIPTS_DIR / "check_package_lockfile.py"),
              "--root",
              str(tmp_root),
              "--workspace-resolved",
              str(ws_resolved),
          ],
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(proc.returncode, 0)
      self.assertIn("nuke", proc.stdout)
      self.assertIn('from: "15.0.0"', proc.stdout)
      self.assertIn("14.0.2", proc.stdout)
      self.assertIn("OpenSourceLicenseCatalog.swift", proc.stdout)

  def test_major_bump_in_catbird_macros_without_lockfile_update_fails(self):
    with tempfile.TemporaryDirectory() as td:
      tmp_root = Path(td)
      ws_resolved = self._copy_minimal_workspace(tmp_root)
      macros_manifest = tmp_root / "Packages/CatbirdMacros/Package.swift"
      macros_manifest.write_text(
          macros_manifest.read_text(encoding="utf-8").replace(
              '"600.0.0"..<"700.0.0"',
              '"700.0.0"..<"800.0.0"',
          ),
          encoding="utf-8",
      )
      errors = lockfile.validate_workspace_lockfile(root=tmp_root, workspace_resolved=ws_resolved)
      self.assertEqual(len(errors), 1)
      self.assertIn("swift-syntax", errors[0])
      self.assertIn('"700.0.0"..<"800.0.0"', errors[0])
      self.assertIn("604.0.0", errors[0])

  def test_missing_pin_and_url_mismatch_and_revision_mismatch_fail(self):
    with tempfile.TemporaryDirectory() as td:
      tmp_root = Path(td)
      manifest = tmp_root / "Packages/Sample/Package.swift"
      manifest.parent.mkdir(parents=True)
      manifest.write_text(
          """
          let package = Package(
            name: "Sample",
            dependencies: [
              .package(url: "https://github.com/org/MissingPkg.git", from: "1.0.0"),
              .package(url: "https://github.com/org/ForkedPkg.git", from: "1.0.0"),
              .package(url: "https://github.com/org/RevPkg.git", revision: "1111111111111111111111111111111111111111"),
            ]
          )
          """,
          encoding="utf-8",
      )
      ws_resolved = tmp_root / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
      _write_json(
          ws_resolved,
          {
              "version": 3,
              "pins": [
                  _pin("forkedpkg", "https://github.com/other-org/ForkedPkg.git", version="1.2.0"),
                  _pin("revpkg", "https://github.com/org/RevPkg", revision="2" * 40),
              ],
          },
      )
      errors = lockfile.validate_workspace_lockfile(root=tmp_root, workspace_resolved=ws_resolved)
      self.assertEqual(len(errors), 3, msg=errors)
      self.assertTrue(any("missingpkg" in e and "missing from" in e for e in errors))
      self.assertTrue(any("forkedpkg" in e and "URL mismatch" in e for e in errors))
      self.assertTrue(any("revpkg" in e and "222222" in e for e in errors))

  def test_subpackage_lockfile_revision_and_version_mismatch_fails(self):
    with tempfile.TemporaryDirectory() as td:
      tmp_root = Path(td)
      ws_resolved = self._copy_minimal_workspace(tmp_root)
      macros_resolved = tmp_root / "Packages/CatbirdMacros/Package.resolved"
      data = json.loads(macros_resolved.read_text(encoding="utf-8"))
      data["pins"][0]["state"]["revision"] = "f" * 40
      macros_resolved.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")

      errors = lockfile.validate_workspace_lockfile(root=tmp_root, workspace_resolved=ws_resolved)
      self.assertEqual(len(errors), 1, msg=errors)
      self.assertIn("swift-syntax", errors[0])
      self.assertIn("revision", errors[0])

      data["pins"][0]["state"]["revision"] = "050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf"
      data["pins"][0]["state"]["version"] = "603.0.0"
      macros_resolved.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
      errors = lockfile.validate_workspace_lockfile(root=tmp_root, workspace_resolved=ws_resolved)
      self.assertEqual(len(errors), 1, msg=errors)
      self.assertIn("swift-syntax", errors[0])
      self.assertIn("version", errors[0])


class DependabotConfigTests(unittest.TestCase):
  def test_dependabot_scopes_swift_to_design_lint_only_and_keeps_github_actions(self):
    dependabot_path = REPO_ROOT / ".github/dependabot.yml"
    # Validate YAML via ruby (preinstalled on Linux runners; PyYAML is not in stdlib).
    proc = subprocess.run(
        [
            "ruby",
            "-ryaml",
            "-rjson",
            "-e",
            "puts JSON.generate(YAML.load_file(ARGV[0]))",
            str(dependabot_path),
        ],
        text=True,
        capture_output=True,
        check=True,
    )
    config = json.loads(proc.stdout)
    self.assertEqual(config["version"], 2)
    updates = config["updates"]
    ecosystems = [entry["package-ecosystem"] for entry in updates]
    self.assertEqual(ecosystems, ["github-actions", "swift"])

    swift_entry = next(entry for entry in updates if entry["package-ecosystem"] == "swift")
    directories = (
        swift_entry["directories"]
        if "directories" in swift_entry
        else [swift_entry["directory"]]
    )
    self.assertEqual(directories, ["/tools/design-lint"])
    self.assertNotIn("/Packages/CatbirdDependencies", directories)
    self.assertNotIn("/Packages/CatbirdMacros", directories)


if __name__ == "__main__":
  unittest.main()
