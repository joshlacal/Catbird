"""Unit tests for macro trust, workflow guardrails, branch pins, and script sandboxing."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import check_branch_pins
import check_workflow_guardrails
import install_trusted_macros


class TrustedMacrosTests(unittest.TestCase):
  def test_committed_manifest_validates_and_installs(self):
    with tempfile.TemporaryDirectory() as tmp:
      output = Path(tmp) / "security/macros.json"
      proc = subprocess.run(
          [
              sys.executable,
              str(SCRIPTS_DIR / "install_trusted_macros.py"),
              "--install",
              "--output",
              str(output),
          ],
          text=True,
          capture_output=True,
      )
      self.assertEqual(proc.returncode, 0, msg=proc.stderr)
      self.assertTrue(output.is_file())
      installed = json.loads(output.read_text(encoding="utf-8"))
      identities = {(e["packageIdentity"], e["targetName"]) for e in installed}
      self.assertIn(("catbirdmacros", "CatbirdMacrosPlugin"), identities)
      self.assertIn(("catbirdmlscore", "CatbirdMLSCoreMacrosPlugin"), identities)
      self.assertIn(("petrel", "PetrelMacrosPlugin"), identities)
      self.assertIn(("swift-serialization-simd", "SIMDSerializationMacros"), identities)

  def test_tampered_macro_source_fails_validation(self):
    with tempfile.TemporaryDirectory() as tmp:
      fake_root = Path(tmp)
      macro_dir = fake_root / "Packages/CatbirdMacros/Sources/CatbirdMacrosPlugin"
      shutil.copytree(
          REPO_ROOT / "Packages/CatbirdMacros/Sources/CatbirdMacrosPlugin",
          macro_dir,
      )
      # Tamper with a macro source file without updating trusted-macros.json
      target_file = macro_dir / "CatbirdMacrosPlugin.swift"
      target_file.write_text(
          target_file.read_text(encoding="utf-8") + "\n// tampered\n",
          encoding="utf-8",
      )
      with self.assertRaisesRegex(ValueError, "Macro source fingerprint mismatch"):
        install_trusted_macros.validate_manifest(repo_root=fake_root)

  def test_tampered_remote_fingerprint_fails_validation(self):
    with tempfile.TemporaryDirectory() as tmp:
      bad_manifest = Path(tmp) / "trusted-macros.json"
      entries = json.loads(
          (REPO_ROOT / ".github/ci/trusted-macros.json").read_text(encoding="utf-8")
      )
      for entry in entries:
        if entry["packageIdentity"] == "swift-serialization-simd":
          entry["fingerprint"] = "0" * 40
      bad_manifest.write_text(json.dumps(entries, indent=2) + "\n", encoding="utf-8")
      with self.assertRaisesRegex(ValueError, "Remote macro fingerprint mismatch"):
        install_trusted_macros.validate_manifest(manifest_path=bad_manifest)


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
  def test_branch_pins_empty_allowlist_and_zero_warnings(self):
    self.assertEqual(check_branch_pins.ALLOWLIST, {})
    proc = subprocess.run(
        [sys.executable, str(SCRIPTS_DIR / "check_branch_pins.py")],
        text=True,
        capture_output=True,
    )
    self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
    self.assertNotIn("::warning::", proc.stdout + proc.stderr)

  def test_pbxproj_enables_script_sandboxing_everywhere_and_declares_xcfilelists(self):
    pbxproj = (REPO_ROOT / "Catbird.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    self.assertNotIn("ENABLE_USER_SCRIPT_SANDBOXING = NO", pbxproj)
    self.assertGreaterEqual(pbxproj.count("ENABLE_USER_SCRIPT_SANDBOXING = YES"), 10)
    self.assertIn("$(SRCROOT)/scripts/xcode/dsym-inputs.xcfilelist", pbxproj)
    self.assertIn("$(SRCROOT)/scripts/xcode/dsym-outputs.xcfilelist", pbxproj)
    self.assertTrue((REPO_ROOT / "scripts/xcode/dsym-inputs.xcfilelist").is_file())
    self.assertTrue((REPO_ROOT / "scripts/xcode/dsym-outputs.xcfilelist").is_file())

  def test_zero_skip_macro_validation_in_github_dir(self):
    for path in (REPO_ROOT / ".github").rglob("*.yml"):
      text = path.read_text(encoding="utf-8")
      self.assertIsNone(
          re.search(r"-skipMacroValidation", text),
          msg=f"{path.relative_to(REPO_ROOT)} must not contain -skipMacroValidation",
      )


if __name__ == "__main__":
  unittest.main()
