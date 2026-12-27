"""Unit tests for macro trust, workflow guardrails, branch pins, and script sandboxing."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import check_branch_pins
import check_workflow_guardrails
import verify_ios_ci_dependencies


class TrustedMacrosTests(unittest.TestCase):
  def test_committed_macro_trust_validates_via_verifier_cli(self):
    proc = subprocess.run(
        [
            sys.executable,
            str(SCRIPTS_DIR / "verify_ios_ci_dependencies.py"),
            "macro-trust",
        ],
        text=True,
        capture_output=True,
    )
    self.assertEqual(proc.returncode, 0, msg=proc.stderr)
    entries = json.loads(proc.stdout)
    identities = {(e["packageIdentity"], e["targetName"]) for e in entries}
    self.assertIn(("swift-serialization-simd", "SIMDSerializationMacros"), identities)

  def test_tampered_remote_fingerprint_fails_validation(self):
    with tempfile.TemporaryDirectory() as tmp:
      bad_manifest = Path(tmp) / "macros.json"
      entries = json.loads(
          (REPO_ROOT / "ci_scripts/macros.json").read_text(encoding="utf-8")
      )
      for entry in entries:
        if entry["packageIdentity"] == "swift-serialization-simd":
          entry["fingerprint"] = "0" * 40
      bad_manifest.write_text(json.dumps(entries, indent=2) + "\n", encoding="utf-8")
      with mock.patch.object(verify_ios_ci_dependencies, "MACRO_TRUST", bad_manifest):
        with self.assertRaisesRegex(ValueError, "ci_scripts/macros.json trusts"):
          verify_ios_ci_dependencies.macro_trust()

  def test_setup_xcode_workspace_uses_single_source_macro_trust(self):
    action_text = (
        REPO_ROOT / ".github/actions/setup-xcode-workspace/action.yml"
    ).read_text(encoding="utf-8")
    self.assertIn("python3 scripts/verify_ios_ci_dependencies.py macro-trust", action_text)
    self.assertIn("$HOME/Library/org.swift.swiftpm/security", action_text)
    self.assertNotIn("install_trusted_macros.py", action_text)
    self.assertNotIn("trusted-macros.json", action_text)
    self.assertFalse((REPO_ROOT / ".github/ci/trusted-macros.json").exists())
    self.assertFalse((REPO_ROOT / "scripts/install_trusted_macros.py").exists())


class WorkflowGuardrailsTests(unittest.TestCase):
  def test_all_committed_workflows_pass_guardrails(self):
    proc = subprocess.run(
        [sys.executable, str(SCRIPTS_DIR / "check_workflow_guardrails.py")],
        text=True,
        capture_output=True,
    )
    self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)

  def test_rejects_skip_macro_validation_in_run_block(self):
    wf_yaml = """\
name: Bad Macro Workflow
on: workflow_dispatch
concurrency:
  group: test-${{ github.ref }}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: macos-15
    timeout-minutes: 10
    steps:
      - name: Build
        run: |
          xcodebuild build -scheme Catbird -skipMacroValidation
"""
    with tempfile.TemporaryDirectory() as tmp:
      path = Path(tmp) / "bad.yml"
      path.write_text(wf_yaml, encoding="utf-8")
      errors = check_workflow_guardrails.check_workflow(path, root=Path(tmp))
      self.assertTrue(
          any("-skipMacroValidation" in e for e in errors),
          msg=f"Expected -skipMacroValidation error, got: {errors}",
      )

  def test_rejects_untrusted_ref_name_and_head_ref_in_run_block(self):
    wf_yaml = """\
name: Bad Interpolation Workflow
on: pull_request
concurrency:
  group: test-${{ github.ref_name }}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Safe env step
        env:
          REF_NAME: ${{ github.ref_name }}
          HEAD_REF: ${{ github.head_ref }}
        run: echo "$REF_NAME $HEAD_REF"
      - name: Unsafe ref_name step
        run: |
          echo "${{ github.ref_name }}"
      - name: Unsafe head_ref step
        run: echo "${{ github.head_ref }}"
"""
    with tempfile.TemporaryDirectory() as tmp:
      path = Path(tmp) / "bad.yml"
      path.write_text(wf_yaml, encoding="utf-8")
      errors = check_workflow_guardrails.check_workflow(path, root=Path(tmp))
      self.assertEqual(len(errors), 2, msg=f"Expected 2 interpolation errors, got: {errors}")
      self.assertTrue(any("github.ref_name" in e for e in errors))
      self.assertTrue(any("github.head_ref" in e for e in errors))

  def test_visual_qa_pr_label_handles_shell_metacharacters_safely(self):
    wf_text = (REPO_ROOT / ".github/workflows/ios-visual-qa.yml").read_text(encoding="utf-8")
    self.assertIn("PR_NUMBER: ${{ github.event.pull_request.number }}", wf_text)
    self.assertIn("REF_NAME: ${{ github.ref_name }}", wf_text)

    snippet = """\
set -euo pipefail
if [[ -n "$PR_NUMBER" ]]; then
  PR_LABEL="PR #${PR_NUMBER}"
else
  PR_LABEL="$REF_NAME"
fi
printf '%s' "$PR_LABEL"
"""
    malicious_ref = 'feat/$(echo INJECTED);`id`"quoted"'
    env = os.environ.copy()
    env["PR_NUMBER"] = ""
    env["REF_NAME"] = malicious_ref
    proc = subprocess.run(["bash", "-c", snippet], env=env, text=True, capture_output=True)
    self.assertEqual(proc.returncode, 0, msg=proc.stderr)
    self.assertEqual(proc.stdout, malicious_ref)

    env["PR_NUMBER"] = "123"
    proc_pr = subprocess.run(["bash", "-c", snippet], env=env, text=True, capture_output=True)
    self.assertEqual(proc_pr.returncode, 0, msg=proc_pr.stderr)
    self.assertEqual(proc_pr.stdout, "PR #123")


class BranchPinsAndSandboxingTests(unittest.TestCase):
  def test_branch_pins_allowlist_and_resolved_file(self):
    self.assertEqual(check_branch_pins.ALLOWLIST, {})
    proc = subprocess.run(
        [sys.executable, str(SCRIPTS_DIR / "check_branch_pins.py")],
        text=True,
        capture_output=True,
    )
    self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
    resolved = json.loads(
        (
            REPO_ROOT
            / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        ).read_text(encoding="utf-8")
    )
    pins = {pin["identity"]: pin["state"] for pin in resolved["pins"]}
    for package in ("petrelbluemoji", "bluemojikit"):
      with self.subTest(package=package):
        self.assertNotIn("branch", pins[package])
        self.assertRegex(pins[package]["revision"], r"^[a-f0-9]{40}$")

  def _parse_shell_script_phases(self, pbxproj_text: str) -> list[dict[str, object]]:
    section_match = re.search(
        r"/\* Begin PBXShellScriptBuildPhase section \*/(.*?)/\* End PBXShellScriptBuildPhase section \*/",
        pbxproj_text,
        re.S,
    )
    if not section_match:
      return []
    phases = []
    block_re = re.compile(
        r"([0-9A-F]{24})\s*/\*\s*(.*?)\s*\*/\s*=\s*\{(.*?)\n\t\t\};",
        re.S,
    )
    for match in block_re.finditer(section_match.group(1)):
      body = match.group(3)
      script_match = re.search(r'shellScript = "(.*?)";', body, re.S)
      raw_script = script_match.group(1) if script_match else ""
      decoded = raw_script.replace(r"\n", "\n").replace(r"\"", '"').replace(r"\\", "\\")
      has_inputs = bool(
          re.search(r"input(?:FileList)?Paths = \(\s*[^)]+\S", body, re.S)
      )
      has_outputs = bool(
          re.search(r"output(?:FileList)?Paths = \(\s*[^)]+\S", body, re.S)
      )
      phases.append(
          {
              "id": match.group(1),
              "name": match.group(2),
              "script": decoded,
              "has_inputs": has_inputs,
              "has_outputs": has_outputs,
          }
      )
    return phases

  def _find_undeclared_directory_scans(self, script: str) -> list[str]:
    violations: list[str] = []
    forbidden_patterns = (
        (
            re.compile(r"(?:^|[;&|`(\s])find\s+"),
            "uses `find` to crawl directories",
        ),
        (
            re.compile(
                r"(?:^|[;&|`(\s])(?:ls|tree|du)\s+[^\n]*(?:BUILT_PRODUCTS_DIR|TARGET_BUILD_DIR|CONFIGURATION_BUILD_DIR|FRAMEWORKS_FOLDER_PATH)"
            ),
            "lists build output directories",
        ),
        (
            re.compile(
                r"\bfor\s+\w+\s+in\s+[^\n]*(?:BUILT_PRODUCTS_DIR|TARGET_BUILD_DIR|CONFIGURATION_BUILD_DIR|FRAMEWORKS_FOLDER_PATH)[^\n]*\*"
            ),
            "iterates wildcard glob over build output directory",
        ),
    )
    for lineno, raw_line in enumerate(script.splitlines(), start=1):
      stripped = raw_line.strip()
      if not stripped or stripped.startswith("#"):
        continue
      for pattern, desc in forbidden_patterns:
        if pattern.search(stripped):
          violations.append(f"line {lineno}: {desc} ({stripped})")
    return violations

  def test_pbxproj_enables_script_sandboxing_everywhere_and_declares_xcfilelists(self):
    pbxproj = (REPO_ROOT / "Catbird.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    self.assertNotIn("ENABLE_USER_SCRIPT_SANDBOXING = NO", pbxproj)
    self.assertGreaterEqual(pbxproj.count("ENABLE_USER_SCRIPT_SANDBOXING = YES"), 10)
    self.assertIn("$(SRCROOT)/scripts/xcode/dsym-inputs.xcfilelist", pbxproj)
    self.assertIn("$(SRCROOT)/scripts/xcode/dsym-outputs.xcfilelist", pbxproj)
    self.assertTrue((REPO_ROOT / "scripts/xcode/dsym-inputs.xcfilelist").is_file())
    self.assertTrue((REPO_ROOT / "scripts/xcode/dsym-outputs.xcfilelist").is_file())

    phases = self._parse_shell_script_phases(pbxproj)
    self.assertGreaterEqual(len(phases), 1, msg="Expected at least one PBXShellScriptBuildPhase")
    for phase in phases:
      self.assertTrue(
          phase["has_inputs"],
          msg=f"PBXShellScriptBuildPhase {phase['name']} must declare inputPaths or inputFileListPaths",
      )
      self.assertTrue(
          phase["has_outputs"],
          msg=f"PBXShellScriptBuildPhase {phase['name']} must declare outputPaths or outputFileListPaths",
      )
      scans = self._find_undeclared_directory_scans(str(phase["script"]))
      self.assertEqual(
          scans,
          [],
          msg=(
              f"PBXShellScriptBuildPhase {phase['name']} must not perform undeclared "
              f"directory scans under ENABLE_USER_SCRIPT_SANDBOXING=YES: {scans}"
          ),
      )

  def test_directory_scan_detector_rejects_find_ls_and_globs(self):
    bad_script = '\n'.join(
        [
            '# Comment mentioning find "$BUILT_PRODUCTS_DIR" is allowed',
            'find "$BUILT_PRODUCTS_DIR" -name "*.framework"',
            'ls "$BUILT_PRODUCTS_DIR"',
            'for fw in "$BUILT_PRODUCTS_DIR"/*.framework; do echo "$fw"; done',
        ]
    )
    violations = self._find_undeclared_directory_scans(bad_script)
    self.assertEqual(len(violations), 3, msg=f"Expected 3 violations, got: {violations}")

  def test_zero_skip_macro_validation_in_github_dir(self):
    for path in (REPO_ROOT / ".github").rglob("*.yml"):
      text = path.read_text(encoding="utf-8")
      self.assertIsNone(
          re.search(r"-skipMacroValidation", text),
          msg=f"{path.relative_to(REPO_ROOT)} must not contain -skipMacroValidation",
      )


if __name__ == "__main__":
  unittest.main()
