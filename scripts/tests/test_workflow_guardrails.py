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

  def test_push_to_main_with_unconditional_cancel_in_progress_fails(self):
    workflow = f"""\
name: Unprotected Push Workflow
on:
  pull_request:
  push:
    branches: [main, staging]
concurrency:
  group: test-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "unprotected.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=8", errors[0])
    self.assertIn("cancel-in-progress: true", errors[0])

  def test_push_to_main_block_list_with_unconditional_cancel_in_progress_fails(self):
    workflow = f"""\
name: Unprotected Block List Push Workflow
on:
  push:
    branches:
      - main
      - staging
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "unprotected-block.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=9", errors[0])
    self.assertIn("cancel-in-progress: true", errors[0])

  def test_push_to_main_with_expression_missing_main_guard_fails(self):
    workflow = f"""\
name: Missing Main Guard Workflow
on:
  pull_request:
  push:
    branches: [main, staging]
concurrency:
  group: test-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: >-
    ${{{{
      github.ref != 'refs/heads/staging'
    }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "missing-main-guard.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=8", errors[0])
    self.assertIn("refs/heads/main", errors[0])

  def test_push_to_main_and_staging_missing_staging_guard_fails(self):
    workflow = f"""\
name: Missing Staging Guard Workflow
on:
  push:
    branches: [main, staging]
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: ${{{{ github.ref != 'refs/heads/main' }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "missing-staging-guard.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=7", errors[0])
    self.assertIn("refs/heads/staging", errors[0])

  def test_push_to_main_and_staging_with_folded_scalar_guards_passes(self):
    workflow = f"""\
name: Protected Push Workflow
on:
  pull_request:
  push:
    branches: [main, staging]
concurrency:
  group: test-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: >-
    ${{{{
      github.ref != 'refs/heads/main' &&
      github.ref != 'refs/heads/staging'
    }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "protected-folded.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_push_to_main_only_with_release_build_style_guard_passes(self):
    workflow = f"""\
name: Protected Main Only Workflow
on:
  pull_request:
    types: [opened, synchronize, reopened, labeled]
  push:
    branches: [main]
concurrency:
  group: >-
    release-build-ios-${{{{ github.event.pull_request.number || github.ref }}}}${{{{
      (github.event_name == 'pull_request' &&
       github.event.action == 'labeled' &&
       github.event.label.name != 'verify-release') &&
      '-label-noop' || ''
    }}}}
  cancel-in-progress: >-
    ${{{{
      github.ref != 'refs/heads/main' &&
      !(github.event_name == 'pull_request' &&
        github.event.action == 'labeled')
    }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "protected-release.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_push_to_main_with_cancel_in_progress_false_passes(self):
    workflow = f"""\
name: Cancel Disabled Push Workflow
on:
  push:
    branches: [main, staging]
concurrency:
  group: test-${{{{ github.ref }}}}
  cancel-in-progress: false
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "cancel-false.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_pr_only_and_tag_only_workflows_allow_cancel_in_progress_true(self):
    pr_only = f"""\
name: PR Only Workflow
on:
  pull_request:
concurrency:
  group: pr-only-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    tag_only = f"""\
name: Tag Only Workflow
on:
  push:
    tags:
      - "v*"
concurrency:
  group: tag-only-${{{{ github.ref_name }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      pr_path = _write_workflow(Path(tmp), "pr-only.yml", pr_only)
      tag_path = _write_workflow(Path(tmp), "tag-only.yml", tag_only)
      self.assertEqual(guardrails.check_workflow(pr_path, root=Path(tmp)), [])
      self.assertEqual(guardrails.check_workflow(tag_path, root=Path(tmp)), [])

  def test_pull_request_labeled_workflow_without_label_group_isolation_fails(self):
    workflow = f"""\
name: Labeled PR Without Group Isolation
on:
  pull_request:
    types: [labeled]
  push:
    branches: [main, staging]
concurrency:
  group: ios-keychain-tests-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: >-
    ${{{{
      github.ref != 'refs/heads/main' &&
      github.ref != 'refs/heads/staging'
    }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "labeled-no-isolation.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=8", errors[0])
    self.assertIn("github.event.label.name", errors[0])

  def test_pull_request_labeled_block_list_without_label_group_isolation_fails(self):
    workflow = f"""\
name: Labeled PR Block List Without Group Isolation
on:
  pull_request:
    types:
      - opened
      - labeled
concurrency:
  group: test-${{{{ github.event.pull_request.number || github.ref }}}}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "labeled-block-no-isolation.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("line=8", errors[0])
    self.assertIn("github.event.label.name", errors[0])

  def test_pr_744_style_labeled_concurrency_with_main_staging_guards_passes(self):
    workflow = f"""\
name: Mac Opt-In Workflow
run-name: >-
  ${{{{
    github.event_name == 'pull_request' &&
    (github.event.label.name != 'run-ci' || !contains(github.event.pull_request.labels.*.name, 'run-ci')) &&
    'Ignored label (no Mac checks)' ||
    (github.event_name == 'pull_request' && format('{{0}} for PR #{{1}}', github.workflow, github.event.pull_request.number)) ||
    format('{{0}} on {{1}}', github.workflow, github.ref_name)
  }}}}
on:
  pull_request:
    types: [labeled]
  push:
    branches: [main, staging]
  merge_group:
    types: [checks_requested]
  workflow_dispatch:
concurrency:
  # Concurrency is evaluated before job conditions. Keep ignored events out of the PR queue.
  group: >-
    ios-keychain-tests-${{{{
      github.event_name == 'pull_request' &&
      (github.event.label.name != 'run-ci' || !contains(github.event.pull_request.labels.*.name, 'run-ci')) &&
      format('ignored-{{0}}', github.run_id) ||
      github.event.pull_request.number || github.ref
    }}}}
  cancel-in-progress: >-
    ${{{{
      github.event_name == 'pull_request' && github.event.label.name == 'run-ci' &&
      contains(github.event.pull_request.labels.*.name, 'run-ci') &&
      github.ref != 'refs/heads/main' &&
      github.ref != 'refs/heads/staging'
    }}}}
permissions:
  contents: read
jobs:
  coverage-and-summary:
    name: >-
      Merge Coverage & PR Summary${{{{
        github.event_name == 'pull_request' &&
        (github.event.label.name != 'run-ci' || !contains(github.event.pull_request.labels.*.name, 'run-ci')) &&
        ' (ignored label)' || ''
      }}}}
    if: always() && !cancelled() && (github.event_name != 'pull_request' || (github.event.label.name == 'run-ci' && contains(github.event.pull_request.labels.*.name, 'run-ci')))
    runs-on: ubuntu-latest
    timeout-minutes: 15
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "pr-744-combined.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(errors, [])

  def test_pr_744_style_labeled_concurrency_missing_staging_guard_fails(self):
    workflow = f"""\
name: Mac Opt-In Missing Staging Guard
on:
  pull_request:
    types: [labeled]
  push:
    branches: [main, staging]
concurrency:
  group: >-
    design-lint-${{{{
      github.event_name == 'pull_request' &&
      (github.event.label.name != 'run-ci' || !contains(github.event.pull_request.labels.*.name, 'run-ci')) &&
      format('ignored-{{0}}', github.run_id) ||
      github.event.pull_request.number || github.ref
    }}}}
  cancel-in-progress: >-
    ${{{{
      github.event_name == 'pull_request' && github.event.label.name == 'run-ci' &&
      contains(github.event.pull_request.labels.*.name, 'run-ci') &&
      github.ref != 'refs/heads/main'
    }}}}
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - name: Checkout
        uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1
        with:
          persist-credentials: false
"""
    with tempfile.TemporaryDirectory() as tmp:
      wf_path = _write_workflow(Path(tmp), "pr-744-missing-staging.yml", workflow)
      errors = guardrails.check_workflow(wf_path, root=Path(tmp))
    self.assertEqual(len(errors), 1, msg=errors)
    self.assertIn("refs/heads/staging", errors[0])

  def test_combined_labeling_pr_main_staging_concurrency_scenarios(self):
    """Verify combined #744 + #722 concurrency semantics across event scenarios."""
    def eval_combined(event_name, ref, pr_number=None, label_name="", pr_labels=(), run_id=9001):
      is_ignored_label = (
        event_name == "pull_request"
        and (label_name != "run-ci" or "run-ci" not in pr_labels)
      )
      suffix = f"ignored-{run_id}" if is_ignored_label else (str(pr_number) if pr_number else ref)
      group = f"ios-keychain-tests-{suffix}"
      cancel = (
        event_name == "pull_request"
        and label_name == "run-ci"
        and "run-ci" in pr_labels
        and ref != "refs/heads/main"
        and ref != "refs/heads/staging"
      )
      return group, cancel

    # Explicit run-ci request enters active PR group and may supersede prior PR run.
    self.assertEqual(
      eval_combined("pull_request", "refs/pull/722/merge", pr_number=722, label_name="run-ci", pr_labels=("run-ci",)),
      ("ios-keychain-tests-722", True),
    )
    # Unrelated label stays outside active PR group even when run-ci is already present.
    self.assertEqual(
      eval_combined("pull_request", "refs/pull/722/merge", pr_number=722, label_name="bug", pr_labels=("run-ci", "bug"), run_id=42),
      ("ios-keychain-tests-ignored-42", False),
    )
    # Unrelated label without run-ci also stays isolated and cannot cancel.
    self.assertEqual(
      eval_combined("pull_request", "refs/pull/722/merge", pr_number=722, label_name="docs", pr_labels=("docs",), run_id=43),
      ("ios-keychain-tests-ignored-43", False),
    )
    # Stale run-ci event after label removal stays isolated and cannot cancel.
    self.assertEqual(
      eval_combined("pull_request", "refs/pull/722/merge", pr_number=722, label_name="run-ci", pr_labels=(), run_id=44),
      ("ios-keychain-tests-ignored-44", False),
    )
    # Protected main and staging pushes serialize per branch and never cancel in-progress runs.
    self.assertEqual(
      eval_combined("push", "refs/heads/main"),
      ("ios-keychain-tests-refs/heads/main", False),
    )
    self.assertEqual(
      eval_combined("push", "refs/heads/staging"),
      ("ios-keychain-tests-refs/heads/staging", False),
    )
    # Merge group and manual dispatch do not cancel in-progress runs.
    self.assertEqual(
      eval_combined("merge_group", "refs/heads/gh-readonly-queue/main/pr-722-abc"),
      ("ios-keychain-tests-refs/heads/gh-readonly-queue/main/pr-722-abc", False),
    )
    self.assertEqual(
      eval_combined("workflow_dispatch", "refs/heads/main"),
      ("ios-keychain-tests-refs/heads/main", False),
    )


if __name__ == "__main__":
  unittest.main()
