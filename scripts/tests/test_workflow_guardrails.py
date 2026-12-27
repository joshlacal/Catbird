"""Unit tests for scripts/check_workflow_guardrails.py."""

from pathlib import Path
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import check_workflow_guardrails as guardrails  # noqa: E402

CHECKOUT_SHA = "3d3c42e5aac5ba805825da76410c181273ba90b1"


def _write_workflow(tmp_dir: Path, name: str, content: str) -> Path:
  path = tmp_dir / name
  path.write_text(content, encoding="utf-8")
  return path


class WorkflowGuardrailsTests(unittest.TestCase):
  def test_all_repo_workflows_pass_guardrails(self):
    files = guardrails.default_files(REPO_ROOT)
    self.assertGreater(len(files), 0)
    all_errors = []
    for path in files:
      all_errors.extend(guardrails.check_workflow(path, root=REPO_ROOT))
    self.assertEqual(all_errors, [], msg="\n".join(all_errors))

  def test_xcodebuild_without_setup_action_fails(self):
    workflow = f"""\
name: Uncached Xcode Job
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: xcode-27
    timeout-minutes: 30
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Build
        run: |
          set -euo pipefail
          xcodebuild build -project Catbird.xcodeproj -scheme Catbird
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "uncached.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("without calling './Catbird/.github/actions/setup-xcode-workspace'", errors[0])

  def test_direct_metal_toolchain_download_fails(self):
    workflow = f"""\
name: Direct Metal Download
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: xcode-27
    timeout-minutes: 30
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Setup Xcode workspace
        uses: ./Catbird/.github/actions/setup-xcode-workspace
        with:
          reports_dir: /tmp/reports
      - name: Download Metal
        run: xcodebuild -downloadComponent MetalToolchain
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "metal.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("xcodebuild -downloadComponent MetalToolchain", errors[0])

  def test_direct_resolve_package_dependencies_multiline_fails(self):
    workflow = f"""\
name: Direct Resolve Packages
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: xcode-27
    timeout-minutes: 30
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Setup Xcode workspace
        uses: ./Catbird/.github/actions/setup-xcode-workspace
        with:
          reports_dir: /tmp/reports
      - name: Resolve
        run: |
          set -euo pipefail
          xcodebuild \\
            -resolvePackageDependencies \\
            -project Catbird.xcodeproj -scheme Catbird
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "resolve.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("xcodebuild -resolvePackageDependencies", errors[0])

  def test_xcodebuild_with_setup_action_passes(self):
    workflow = f"""\
name: Valid Xcode Job
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: xcode-27
    timeout-minutes: 30
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Setup Xcode workspace
        uses: ./Catbird/.github/actions/setup-xcode-workspace
        with:
          reports_dir: /tmp/reports
      - name: Build
        run: |
          set -euo pipefail
          xcodebuild build -project Catbird.xcodeproj -scheme Catbird
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "valid.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_non_xcodebuild_job_does_not_require_setup_action(self):
    workflow = f"""\
name: Symbol Upload Job
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  upload-glitchtip-symbols:
    runs-on: xcode-27
    timeout-minutes: 30
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Upload symbols
        run: |
          # Note: does not invoke xcodebuild
          echo "skipping xcodebuild for symbol upload"
          xcrun dwarfdump --uuid /tmp/Catbird
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "symbols.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_test_without_building_shard_does_not_require_setup_action(self):
    workflow = f"""\
name: Sharded Test Runner
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  test-shards:
    runs-on: xcode-27
    timeout-minutes: 60
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          path: Catbird
          persist-credentials: false
      - name: Run shard
        run: |
          set -euo pipefail
          xcodebuild test-without-building \\
            -xctestrun /tmp/Products/Catbird.xctestrun \\
            -destination "platform=iOS Simulator,id=1234"
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "shards.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_job_if_always_without_not_cancelled_fails(self):
    workflow = f"""\
name: Unguarded Always Job
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  summary:
    if: always()
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "unguarded.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=11", errors[0])
    self.assertIn("without '!cancelled()'", errors[0])

  def test_job_multiline_if_always_without_not_cancelled_fails(self):
    workflow = f"""\
name: Unguarded Multiline Always Job
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  summary:
    if: >-
      always() &&
      github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "unguarded-multiline.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=11", errors[0])
    self.assertIn("without '!cancelled()'", errors[0])

  def test_job_if_always_with_not_cancelled_passes(self):
    workflow = f"""\
name: Guarded Always Jobs
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  summary-single:
    if: always() && !cancelled()
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
  summary-multiline:
    if: >-
      always() &&
      !cancelled() &&
      github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "guarded.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_step_if_always_without_not_cancelled_is_allowed(self):
    workflow = f"""\
name: Step Always Cleanup
on:
  workflow_dispatch:
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
      - name: Cleanup
        if: always()
        run: echo "cleanup"
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "step-always.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_workflow_lint_covers_all_script_test_directories(self):
    workflow_lint = (REPO_ROOT / ".github" / "workflows" / "workflow-lint.yml").read_text(encoding="utf-8")
    self.assertIn('"scripts/**"', workflow_lint)
    self.assertIn('"ci_scripts/**"', workflow_lint)
    script_test_dirs = sorted(
      {p.parent.relative_to(REPO_ROOT).as_posix() for p in (REPO_ROOT / "scripts").rglob("test_*.py")}
    )
    self.assertGreaterEqual(len(script_test_dirs), 2)
    for test_dir in script_test_dirs:
      self.assertIn(f"unittest discover -s {test_dir}", workflow_lint)


if __name__ == "__main__":
  unittest.main()
