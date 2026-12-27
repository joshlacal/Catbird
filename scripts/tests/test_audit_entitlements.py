"""Unit tests for scripts/audit_entitlements.sh."""

from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
AUDIT_SCRIPT = REPO_ROOT / "scripts/audit_entitlements.sh"

REQUIRED_ENHANCED_SECURITY = {
    "com.apple.security.hardened-process": True,
    "com.apple.security.hardened-process.checked-allocations": True,
    "com.apple.security.hardened-process.dyld-ro": True,
    "com.apple.security.hardened-process.enhanced-security-version-string": "2",
    "com.apple.security.hardened-process.hardened-heap": True,
    "com.apple.security.hardened-process.platform-restrictions-string": "2",
}


def make_entitlements(extra: dict | None = None, *, include_hardening: bool = True) -> dict:
  data = {
      "com.apple.security.app-sandbox": True,
      "com.apple.security.application-groups": ["group.blue.catbird.shared"],
      "keychain-access-groups": ["$(AppIdentifierPrefix)blue.catbird.shared"],
  }
  if include_hardening:
    data.update(REQUIRED_ENHANCED_SECURITY)
  if extra:
    data.update(extra)
  return data


def make_pbxproj(
    *,
    app_hardened_runtime: str | None = "YES",
    share_hardened_runtime: str | None = "YES",
    share_conditional_hardened_runtime: str | None = None,
    tests_hardened_runtime: str | None = None,
    project_hardened_runtime: str | None = None,
) -> str:
  def hr_line(val: str | None, key: str = "ENABLE_HARDENED_RUNTIME") -> str:
    if val is None:
      return ""
    if "[" in key:
      return f'\t\t\t\t"{key}" = {val};\n'
    return f"\t\t\t\t{key} = {val};\n"

  app_hr = hr_line(app_hardened_runtime)
  share_hr = hr_line(share_hardened_runtime)
  if share_conditional_hardened_runtime is not None:
    share_hr += hr_line(
        share_conditional_hardened_runtime,
        "ENABLE_HARDENED_RUNTIME[sdk=macosx*]",
    )
  tests_hr = hr_line(tests_hardened_runtime)
  proj_hr = hr_line(project_hardened_runtime)

  return f"""// !$*UTF8*$!
{{
\tobjects = {{
/* Begin PBXNativeTarget section */
\t\t212E93FC2D60132700D3E1DD /* Catbird */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = 212E94242D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "Catbird" */;
\t\t\tname = Catbird;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t21B987792E65BD3800686783 /* SharedDraftImporter */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = 21B987852E65BD3800686783 /* Build configuration list for PBXNativeTarget "SharedDraftImporter" */;
\t\t\tname = SharedDraftImporter;
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};
\t\t212E94102D60132A00D3E1DD /* CatbirdTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = 212E94292D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdTests" */;
\t\t\tname = CatbirdTests;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
/* End PBXNativeTarget section */

/* Begin XCBuildConfiguration section */
\t\t212E94252D60132A00D3E1DD /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t212E94262D60132A00D3E1DD /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{app_hr}\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t21B987862E65BD3800686783 /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = blue.catbird.SharedDraftImporter;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t21B987872E65BD3800686783 /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{share_hr}\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = blue.catbird.SharedDraftImporter;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t212E942B2D60132A00D3E1DD /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{tests_hr}\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = blue.catbird.CatbirdTests;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t212E94282D60132A00D3E1DD /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{proj_hr}\t\t\t\tSDKROOT = iphoneos;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t212E93F82D60132700D3E1DD /* Build configuration list for PBXProject "Catbird" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t212E94282D60132A00D3E1DD /* Release */,
\t\t\t);
\t\t}};
\t\t212E94242D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "Catbird" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t212E94252D60132A00D3E1DD /* Debug */,
\t\t\t\t212E94262D60132A00D3E1DD /* Release */,
\t\t\t);
\t\t}};
\t\t21B987852E65BD3800686783 /* Build configuration list for PBXNativeTarget "SharedDraftImporter" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t21B987862E65BD3800686783 /* Debug */,
\t\t\t\t21B987872E65BD3800686783 /* Release */,
\t\t\t);
\t\t}};
\t\t212E94292D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdTests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t212E942B2D60132A00D3E1DD /* Release */,
\t\t\t);
\t\t}};
/* End XCConfigurationList section */
\t}};
}}
"""


def write_fixture_repo(
    root: Path,
    *,
    entitlements_by_relpath: dict[str, dict] | None = None,
    pbxproj_text: str | None = None,
) -> Path:
  if entitlements_by_relpath is None:
    entitlements_by_relpath = {
        "Catbird/Catbird.entitlements": make_entitlements(),
        "Catbird/Catbird-Debug.entitlements": make_entitlements(
            {"com.apple.security.cs.disable-library-validation": True},
            include_hardening=False,
        ),
        "SharedDraftImporter/SharedDraftImporter.entitlements": make_entitlements(),
    }
  for rel_path, plist_data in entitlements_by_relpath.items():
    target = root / rel_path
    target.parent.mkdir(parents=True, exist_ok=True)
    with target.open("wb") as f:
      plistlib.dump(plist_data, f)

  pbx_path = root / "Catbird.xcodeproj/project.pbxproj"
  pbx_path.parent.mkdir(parents=True, exist_ok=True)
  pbx_path.write_text(
      pbxproj_text if pbxproj_text is not None else make_pbxproj(),
      encoding="utf-8",
  )
  return root


def run_audit(target_root: Path | None = None) -> subprocess.CompletedProcess[str]:
  cmd = [str(AUDIT_SCRIPT)]
  if target_root is not None:
    cmd.append(str(target_root))
  return subprocess.run(cmd, text=True, capture_output=True)


class AuditEntitlementsTests(unittest.TestCase):
  def test_real_repository_passes_and_checks_all_five_shipping_targets(self):
    proc = run_audit()
    self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
    self.assertIn("PASSED:", proc.stdout)
    for target in (
        "Catbird",
        "CatbirdFeedWidgetExtension",
        "CatbirdNotificationWidgetExtension",
        "NotificationServiceExtension",
        "SharedDraftImporter",
    ):
      self.assertIn(f"Release ENABLE_HARDENED_RUNTIME ok ({target} /", proc.stdout)
    self.assertIn(
        "Exempt Debug file (hardened-process parity skipped): Catbird/Catbird-Debug.entitlements",
        proc.stdout,
    )

  def test_valid_fixture_passes_with_exempt_debug_and_unhardened_test_and_project_configs(self):
    with tempfile.TemporaryDirectory() as tmp:
      write_fixture_repo(Path(tmp))
      proc = run_audit(Path(tmp))
      self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
      self.assertIn("PASSED:", proc.stdout)

  def test_fails_when_any_required_hardened_process_key_is_missing(self):
    for missing_key in REQUIRED_ENHANCED_SECURITY:
      with self.subTest(missing_key=missing_key):
        with tempfile.TemporaryDirectory() as tmp:
          ext_plist = make_entitlements()
          del ext_plist[missing_key]
          write_fixture_repo(
              Path(tmp),
              entitlements_by_relpath={
                  "Catbird/Catbird.entitlements": make_entitlements(),
                  "Catbird/Catbird-Debug.entitlements": make_entitlements(
                      include_hardening=False
                  ),
                  "SharedDraftImporter/SharedDraftImporter.entitlements": ext_plist,
              },
          )
          proc = run_audit(Path(tmp))
          self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
          self.assertIn(
              f"MISSING required hardened-process entitlement in "
              f"SharedDraftImporter/SharedDraftImporter.entitlements: {missing_key}",
              proc.stdout,
          )

  def test_fails_on_wrong_version_string_or_wrong_value_type(self):
    bad_cases = [
        ("com.apple.security.hardened-process.enhanced-security-version-string", "1"),
        ("com.apple.security.hardened-process.platform-restrictions-string", "1"),
        ("com.apple.security.hardened-process.enhanced-security-version-string", 2),
        ("com.apple.security.hardened-process.checked-allocations", False),
        ("com.apple.security.hardened-process", 1),
    ]
    for key, bad_val in bad_cases:
      with self.subTest(key=key, bad_val=bad_val):
        with tempfile.TemporaryDirectory() as tmp:
          ext_plist = make_entitlements({key: bad_val})
          write_fixture_repo(
              Path(tmp),
              entitlements_by_relpath={
                  "Catbird/Catbird.entitlements": make_entitlements(),
                  "NotificationServiceExtension/NotificationServiceExtension.entitlements": (
                      ext_plist
                  ),
              },
          )
          proc = run_audit(Path(tmp))
          self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
          self.assertIn("INVALID hardened-process entitlement", proc.stdout)
          self.assertIn(key, proc.stdout)

  def test_fails_when_forbidden_soft_mode_present_in_non_debug_entitlements(self):
    with tempfile.TemporaryDirectory() as tmp:
      ext_plist = make_entitlements(
          {"com.apple.security.hardened-process.checked-allocations.soft-mode": True}
      )
      write_fixture_repo(
          Path(tmp),
          entitlements_by_relpath={
              "Catbird/Catbird.entitlements": make_entitlements(),
              "CatbirdFeedWidget/CatbirdFeedWidget.entitlements": ext_plist,
          },
      )
      proc = run_audit(Path(tmp))
      self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
      self.assertIn(
          "FORBIDDEN hardened-process entitlement in "
          "CatbirdFeedWidget/CatbirdFeedWidget.entitlements: "
          "com.apple.security.hardened-process.checked-allocations.soft-mode",
          proc.stdout,
      )

  def test_fails_when_release_target_omits_enable_hardened_runtime(self):
    with tempfile.TemporaryDirectory() as tmp:
      write_fixture_repo(
          Path(tmp),
          pbxproj_text=make_pbxproj(share_hardened_runtime=None),
      )
      proc = run_audit(Path(tmp))
      self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
      self.assertIn(
          "MISSING ENABLE_HARDENED_RUNTIME = YES in Catbird.xcodeproj/project.pbxproj "
          "(target SharedDraftImporter /",
          proc.stdout,
      )

  def test_fails_when_release_target_disables_enable_hardened_runtime(self):
    with tempfile.TemporaryDirectory() as tmp:
      write_fixture_repo(
          Path(tmp),
          pbxproj_text=make_pbxproj(app_hardened_runtime="NO"),
      )
      proc = run_audit(Path(tmp))
      self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
      self.assertIn(
          "INVALID ENABLE_HARDENED_RUNTIME in Catbird.xcodeproj/project.pbxproj "
          "(target Catbird /",
          proc.stdout,
      )

  def test_fails_when_conditional_sdk_override_disables_hardened_runtime(self):
    with tempfile.TemporaryDirectory() as tmp:
      write_fixture_repo(
          Path(tmp),
          pbxproj_text=make_pbxproj(share_conditional_hardened_runtime="NO"),
      )
      proc = run_audit(Path(tmp))
      self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
      self.assertIn(
          "INVALID conditional ENABLE_HARDENED_RUNTIME[sdk=macosx*]",
          proc.stdout,
      )


if __name__ == "__main__":
  unittest.main()
