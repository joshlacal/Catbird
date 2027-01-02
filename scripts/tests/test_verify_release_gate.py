"""Unit tests for scripts/verify_release_gate.py."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

try:
  import yaml as _pyyaml
except ImportError:
  _pyyaml = None

REPO_ROOT = Path(__file__).resolve().parents[2]
GATE_SCRIPT = REPO_ROOT / "scripts/verify_release_gate.py"
REAL_PBXPROJ = REPO_ROOT / "Catbird.xcodeproj/project.pbxproj"
WORKFLOW_LINT_WORKFLOW = REPO_ROOT / ".github/workflows/workflow-lint.yml"
FAKE_TOKEN = "a" * 40


def load_yaml(path: Path) -> dict:
  if _pyyaml is not None:
    return _pyyaml.safe_load(path.read_text(encoding="utf-8"))
  out = subprocess.check_output(
      [
          "ruby",
          "-ryaml",
          "-rjson",
          "-e",
          "puts JSON.generate(YAML.safe_load(File.read(ARGV[0]), aliases: true))",
          str(path),
      ],
      text=True,
  )
  return json.loads(out)


def make_pbxproj(
    app_version: str = "1.2.0",
    widget_version: str | None = None,
    app_build: str = "416",
    widget_build: str | None = None,
    quote_values: bool = False,
) -> str:
  w_ver = widget_version if widget_version is not None else app_version
  w_bld = widget_build if widget_build is not None else app_build
  q = '"' if quote_values else ""
  return f"""// !$*UTF8*$!
{{
	objects = {{
		212E94252D60132A00D3E1DD /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				CURRENT_PROJECT_VERSION = {q}{app_build}{q};
				MARKETING_VERSION = {q}{app_version}{q};
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
			}};
			name = Debug;
		}};
		212E94262D60132A00D3E1DD /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				CURRENT_PROJECT_VERSION = {q}{app_build}{q};
				MARKETING_VERSION = {q}{app_version}{q};
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
			}};
			name = Release;
		}};
		21DDE6002DF4EDB5009E9825 /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				CURRENT_PROJECT_VERSION = {q}{w_bld}{q};
				MARKETING_VERSION = {q}{w_ver}{q};
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird.CatbirdFeedWidget;
			}};
			name = Release;
		}};
	}};
}}
"""


def git(repo: Path, *args: str) -> str:
  env = os.environ.copy()
  env.update(
      {
          "GIT_AUTHOR_NAME": "Test Bot",
          "GIT_AUTHOR_EMAIL": "test@catbird.blue",
          "GIT_COMMITTER_NAME": "Test Bot",
          "GIT_COMMITTER_EMAIL": "test@catbird.blue",
      }
  )
  proc = subprocess.run(
      ["git", *args],
      cwd=str(repo),
      env=env,
      text=True,
      capture_output=True,
      check=True,
  )
  return proc.stdout.strip()


def init_test_repo(tmp_path: Path) -> Path:
  repo = tmp_path / "repo"
  repo.mkdir()
  git(repo, "init", "-b", "main")
  pbx = repo / "Catbird.xcodeproj/project.pbxproj"
  pbx.parent.mkdir(parents=True)
  pbx.write_text(make_pbxproj(app_version="1.1.0", app_build="415"), encoding="utf-8")
  git(repo, "add", ".")
  git(repo, "commit", "-m", "Initial release 1.1.0")
  git(repo, "tag", "mls-chat-init")
  git(repo, "tag", "v1.1.0")
  # Create origin/main ref pointing to main
  main_sha = git(repo, "rev-parse", "HEAD")
  git(repo, "update-ref", "refs/remotes/origin/main", main_sha)
  return repo


def start_mock_github_server(pages: list[tuple[int, dict]]):
  state = {"calls": 0, "paths": [], "auth_headers": []}

  class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
      idx = min(state["calls"], len(pages) - 1)
      state["calls"] += 1
      state["paths"].append(self.path)
      state["auth_headers"].append(self.headers.get("Authorization"))
      status, body = pages[idx]
      self.send_response(status)
      self.send_header("Content-Type", "application/json")
      if idx + 1 < len(pages):
        next_url = f"http://127.0.0.1:{self.server.server_port}{self.path}&page={idx + 2}"
        self.send_header("Link", f'<{next_url}>; rel="next"')
      self.end_headers()
      self.wfile.write(json.dumps(body).encode("utf-8"))

    def log_message(self, format, *args):
      return

  server = HTTPServer(("127.0.0.1", 0), Handler)
  thread = threading.Thread(target=server.serve_forever, daemon=True)
  thread.start()
  return server, state


def run_gate(
    repo: Path,
    tag: str,
    api_url: str,
    github_output: Path | None = None,
    extra_args: list[str] | None = None,
) -> subprocess.CompletedProcess[str]:
  cmd = [
      "python3",
      str(GATE_SCRIPT),
      "gate",
      "--tag",
      tag,
      "--repo-dir",
      str(repo),
      "--github-repo",
      "joshlacal/Catbird",
      "--github-api-url",
      api_url,
  ]
  if github_output is not None:
    cmd.extend(["--github-output", str(github_output)])
  if extra_args:
    cmd.extend(extra_args)

  env = os.environ.copy()
  env["GITHUB_TOKEN"] = FAKE_TOKEN
  return subprocess.run(cmd, env=env, text=True, capture_output=True)


def parse_github_output(path: Path) -> dict[str, str]:
  result: dict[str, str] = {}
  for line in path.read_text(encoding="utf-8").splitlines():
    if "=" in line:
      k, v = line.split("=", 1)
      result[k] = v
  return result


class ReleaseGateTests(unittest.TestCase):
  def test_stable_release_passes_all_checks_and_writes_outputs(self):
    server, state = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416", quote_values=True),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Bump to 1.2.0 (416)")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        out_file = tmp_path / "github_output.txt"
        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}", out_file)
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)
        self.assertEqual(state["auth_headers"][0], f"Bearer {FAKE_TOKEN}")

        outputs = parse_github_output(out_file)
        self.assertEqual(outputs["tag"], "v1.2.0")
        self.assertEqual(outputs["commit_sha"], sha)
        self.assertEqual(outputs["marketing_version"], "1.2.0")
        self.assertEqual(outputs["build_number"], "416")
        self.assertEqual(outputs["is_prerelease"], "false")
    finally:
      server.shutdown()
      server.server_close()

  def test_prerelease_tag_sets_is_prerelease_true(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 10, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 11, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 12, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 13, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Cut 1.2.0-rc.1")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0-rc.1")

        out_file = tmp_path / "github_output.txt"
        proc = run_gate(repo, "v1.2.0-rc.1", f"http://127.0.0.1:{server.server_port}", out_file)
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        outputs = parse_github_output(out_file)
        self.assertEqual(outputs["is_prerelease"], "true")
        self.assertEqual(outputs["marketing_version"], "1.2.0")
        self.assertEqual(outputs["build_number"], "416")
    finally:
      server.shutdown()
      server.server_close()

  def test_rejects_unmerged_branch_tag(self):
    server, state = start_mock_github_server([(200, {"check_runs": []})])
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        git(repo, "checkout", "-b", "feature/unmerged")
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Unmerged release bump")
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("not an ancestor of origin/main", proc.stderr)
        self.assertEqual(state["calls"], 0, msg="Should fail fast before querying GitHub API")
    finally:
      server.shutdown()
      server.server_close()

  def test_rejects_marketing_version_drift_in_single_target(self):
    server, _ = start_mock_github_server([(200, {"check_runs": []})])
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", widget_version="1.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Widget version forgot to bump")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("MARKETING_VERSION drift", proc.stderr)
        self.assertIn("3-part MAJOR.MINOR.PATCH", proc.stderr)
        self.assertIn("CatbirdFeedWidget", proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_excludes_test_targets_from_marketing_version_and_build_parity(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    pbxproj_with_tests = """// !$*UTF8*$!
{
	objects = {
		212E93FC2D60132700D3E1DD /* Catbird */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 212E94242D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "Catbird" */;
			name = Catbird;
			productType = "com.apple.product-type.application";
		};
		212E94102D60132A00D3E1DD /* CatbirdTests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 212E94292D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdTests" */;
			name = CatbirdTests;
			productType = "com.apple.product-type.bundle.unit-test";
		};
		212E941A2D60132A00D3E1DD /* CatbirdUITests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 212E942C2D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdUITests" */;
			name = CatbirdUITests;
			productType = "com.apple.product-type.bundle.ui-testing";
		};
		212E94242D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "Catbird" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				212E94262D60132A00D3E1DD /* Release */,
			);
		};
		212E94292D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdTests" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				212E942B2D60132A00D3E1DD /* Release */,
			);
		};
		212E942C2D60132A00D3E1DD /* Build configuration list for PBXNativeTarget "CatbirdUITests" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				212E942E2D60132A00D3E1DD /* Release */,
			);
		};
		212E94262D60132A00D3E1DD /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CURRENT_PROJECT_VERSION = 416;
				MARKETING_VERSION = 1.2.0;
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
			};
			name = Release;
		};
		212E942B2D60132A00D3E1DD /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CURRENT_PROJECT_VERSION = 1;
				MARKETING_VERSION = 1.0;
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird.CatbirdTests;
			};
			name = Release;
		};
		212E942E2D60132A00D3E1DD /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CURRENT_PROJECT_VERSION = 1;
				MARKETING_VERSION = 1.0;
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird.CatbirdUITests;
			};
			name = Release;
		};
	};
}
"""
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            pbxproj_with_tests,
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Bump shipping targets only")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertIn("across 1 shipping target configuration(s)", proc.stdout)
    finally:
      server.shutdown()
      server.server_close()

  def test_real_pbxproj_scopes_to_shipping_targets_excluding_tests(self):
    sys.path.insert(0, str(REPO_ROOT / "scripts"))
    try:
      import verify_release_gate as vrg
      text = REAL_PBXPROJ.read_text(encoding="utf-8")
      shipping = vrg.parse_pbxproj_versions(text, include_tests=False)
      all_configs = vrg.parse_pbxproj_versions(text, include_tests=True)
      self.assertGreater(len(all_configs), len(shipping))
      shipping_targets = {cfg.target_name for cfg in shipping}
      self.assertIn("Catbird", shipping_targets)
      self.assertNotIn("CatbirdTests", shipping_targets)
      self.assertNotIn("CatbirdUITests", shipping_targets)
    finally:
      if str(REPO_ROOT / "scripts") in sys.path:
        sys.path.remove(str(REPO_ROOT / "scripts"))

  def test_rejects_non_increasing_build_number_vs_previous_tag(self):
    server, _ = start_mock_github_server([(200, {"check_runs": []})])
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="415"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Same build number 415")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("strictly greater than previous release tag v1.1.0 (415)", proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_rejects_mismatched_build_number_across_targets(self):
    server, _ = start_mock_github_server([(200, {"check_runs": []})])
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416", widget_build="417"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Mismatched target build numbers")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("CURRENT_PROJECT_VERSION mismatch", proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_first_semver_tag_passes_without_previous_release_tag(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = tmp_path / "fresh"
        repo.mkdir()
        git(repo, "init", "-b", "main")
        pbx = repo / "Catbird.xcodeproj/project.pbxproj"
        pbx.parent.mkdir(parents=True)
        pbx.write_text(make_pbxproj(app_version="1.0.0", app_build="1"), encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Initial commit")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "mls-chat-init")
        git(repo, "tag", "v1.0.0")

        proc = run_gate(repo, "v1.0.0", f"http://127.0.0.1:{server.server_port}")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertIn("No previous semantic version release tag found", proc.stdout)
    finally:
      server.shutdown()
      server.server_close()

  def test_check_runs_handles_reruns_pagination_and_failures(self):
    # Page 1 has an old failed run for Release Build (iOS); Page 2 has the passing rerun + other checks.
    server, state = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 10, "name": "Release Build (iOS)", "status": "completed", "conclusion": "failure"},
                        {"id": 11, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                    ]
                },
            ),
            (
                200,
                {
                    "check_runs": [
                        {"id": 20, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 21, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 22, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            ),
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Release 1.2.0")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertEqual(state["calls"], 2)
    finally:
      server.shutdown()
      server.server_close()

  def test_check_runs_rejects_missing_or_failing_check(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "failure"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "in_progress", "conclusion": None},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Release 1.2.0")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Release Build (iOS)", proc.stderr)
        self.assertIn("Release Build (macOS)", proc.stderr)
        self.assertIn(".github/workflows/release-build-macos.yml", proc.stderr)
        self.assertIn("gitleaks", proc.stderr)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_gate_accepts_reusable_workflow_macos_check_run(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {
                            "id": 2,
                            "name": "Verify macOS Release Build / Release Build (macOS)",
                            "status": "completed",
                            "conclusion": "success",
                        },
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        repo = init_test_repo(Path(tmp))
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Release 1.2.0")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertIn("Verify macOS Release Build / Release Build (macOS)", proc.stdout)
    finally:
      server.shutdown()
      server.server_close()

  def test_gate_accepts_passing_macos_alias_after_other_alias_failed(self):
    for check_runs in (
        [
            {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
            {"id": 10, "name": "Release Build (macOS)", "status": "completed", "conclusion": "failure"},
            {
                "id": 20,
                "name": "Verify macOS Release Build / Release Build (macOS)",
                "status": "completed",
                "conclusion": "success",
            },
            {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
            {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
        ],
        [
            {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
            {
                "id": 10,
                "name": "Verify macOS Release Build / Release Build (macOS)",
                "status": "completed",
                "conclusion": "failure",
            },
            {"id": 20, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
            {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
            {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
        ],
    ):
      server, _ = start_mock_github_server([(200, {"check_runs": check_runs})])
      try:
        with tempfile.TemporaryDirectory() as tmp:
          repo = init_test_repo(Path(tmp))
          (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
              make_pbxproj(app_version="1.2.0", app_build="416"),
              encoding="utf-8",
          )
          git(repo, "add", ".")
          git(repo, "commit", "-m", "Release 1.2.0")
          sha = git(repo, "rev-parse", "HEAD")
          git(repo, "update-ref", "refs/remotes/origin/main", sha)
          git(repo, "tag", "v1.2.0")

          proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
          self.assertEqual(proc.returncode, 0, msg=proc.stderr)
      finally:
        server.shutdown()
        server.server_close()

  def test_gate_rejects_unrecognized_or_failing_macos_check_with_remediation(self):
    cases = [
        (
            [
                {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                {
                    "id": 2,
                    "name": "Other Workflow / Release Build (macOS)",
                    "status": "completed",
                    "conclusion": "success",
                },
                {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
            ],
            "has not run on this commit",
        ),
        (
            [
                {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                {
                    "id": 2,
                    "name": "Verify macOS Release Build / Release Build (macOS)",
                    "status": "completed",
                    "conclusion": "failure",
                },
                {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
            ],
            "conclusion='failure'",
        ),
    ]
    for check_runs, expected_snippet in cases:
      server, _ = start_mock_github_server([(200, {"check_runs": check_runs})])
      try:
        with tempfile.TemporaryDirectory() as tmp:
          repo = init_test_repo(Path(tmp))
          (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
              make_pbxproj(app_version="1.2.0", app_build="416"),
              encoding="utf-8",
          )
          git(repo, "add", ".")
          git(repo, "commit", "-m", "Release 1.2.0")
          sha = git(repo, "rev-parse", "HEAD")
          git(repo, "update-ref", "refs/remotes/origin/main", sha)
          git(repo, "tag", "v1.2.0")

          proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
          self.assertNotEqual(proc.returncode, 0)
          self.assertIn(expected_snippet, proc.stderr)
          self.assertIn(".github/workflows/release-build-macos.yml", proc.stderr)
          self.assertIn("workflow_dispatch", proc.stderr)
      finally:
        server.shutdown()
        server.server_close()

  def test_check_run_subcommand_detects_passing_and_missing_macos_builds(self):
    scenarios = [
        (
            [{"id": 1, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"}],
            "true",
        ),
        (
            [
                {
                    "id": 2,
                    "name": "Verify macOS Release Build / Release Build (macOS)",
                    "status": "completed",
                    "conclusion": "success",
                }
            ],
            "true",
        ),
        (
            [{"id": 3, "name": "Release Build (macOS)", "status": "completed", "conclusion": "failure"}],
            "false",
        ),
        (
            [{"id": 4, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"}],
            "false",
        ),
    ]
    for check_runs, expected_has_passing in scenarios:
      server, _ = start_mock_github_server([(200, {"check_runs": check_runs})])
      try:
        with tempfile.TemporaryDirectory() as tmp:
          tmp_path = Path(tmp)
          repo = init_test_repo(tmp_path)
          sha = git(repo, "rev-parse", "HEAD")
          out_file = tmp_path / "github_output.txt"
          env = os.environ.copy()
          env["GITHUB_TOKEN"] = FAKE_TOKEN
          proc = subprocess.run(
              [
                  "python3",
                  str(GATE_SCRIPT),
                  "check-run",
                  "--check",
                  "Release Build (macOS)",
                  "--repo-dir",
                  str(repo),
                  "--github-repo",
                  "joshlacal/Catbird",
                  "--github-api-url",
                  f"http://127.0.0.1:{server.server_port}",
                  "--github-output",
                  str(out_file),
              ],
              env=env,
              text=True,
              capture_output=True,
          )
          self.assertEqual(proc.returncode, 0, msg=proc.stderr)
          self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)
          outputs = parse_github_output(out_file)
          self.assertEqual(outputs["commit_sha"], sha)
          self.assertEqual(outputs["has_passing_build"], expected_has_passing)
      finally:
        server.shutdown()
        server.server_close()

  def test_check_run_caller_sha_verification(self):
    server, state = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        tag_sha = git(repo, "rev-parse", "HEAD")

        # Advance main past the tag commit to simulate a caller on a different branch commit.
        (repo / "README.md").write_text("newer main commit\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Newer main commit")
        main_sha = git(repo, "rev-parse", "HEAD")
        git(repo, "checkout", "--detach", tag_sha)

        env = os.environ.copy()
        env["GITHUB_TOKEN"] = FAKE_TOKEN

        # Mismatched caller SHA fails closed before hitting the GitHub API.
        mismatch = subprocess.run(
            [
                "python3",
                str(GATE_SCRIPT),
                "check-run",
                "--check",
                "Release Build (macOS)",
                "--caller-sha",
                main_sha,
                "--repo-dir",
                str(repo),
                "--github-repo",
                "joshlacal/Catbird",
                "--github-api-url",
                f"http://127.0.0.1:{server.server_port}",
            ],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn(main_sha, mismatch.stderr)
        self.assertIn(tag_sha, mismatch.stderr)
        self.assertEqual(state["calls"], 0)

        # Empty/invalid caller SHA fails closed before hitting the GitHub API.
        invalid = subprocess.run(
            [
                "python3",
                str(GATE_SCRIPT),
                "check-run",
                "--check",
                "Release Build (macOS)",
                "--caller-sha",
                "",
                "--repo-dir",
                str(repo),
                "--github-repo",
                "joshlacal/Catbird",
                "--github-api-url",
                f"http://127.0.0.1:{server.server_port}",
            ],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn("Invalid caller commit SHA", invalid.stderr)
        self.assertEqual(state["calls"], 0)

        # Exact matching caller SHA succeeds and queries check runs on the tag commit.
        out_file = tmp_path / "github_output.txt"
        matching = subprocess.run(
            [
                "python3",
                str(GATE_SCRIPT),
                "check-run",
                "--check",
                "Release Build (macOS)",
                "--caller-sha",
                tag_sha,
                "--repo-dir",
                str(repo),
                "--github-repo",
                "joshlacal/Catbird",
                "--github-api-url",
                f"http://127.0.0.1:{server.server_port}",
                "--github-output",
                str(out_file),
            ],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(matching.returncode, 0, msg=matching.stderr)
        outputs = parse_github_output(out_file)
        self.assertEqual(outputs["commit_sha"], tag_sha)
        self.assertEqual(outputs["has_passing_build"], "true")
        self.assertEqual(state["calls"], 1)
    finally:
      server.shutdown()
      server.server_close()

  def test_workflow_lint_required_when_workflow_modified(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        repo = init_test_repo(tmp_path)
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        wf = repo / ".github/workflows/release-cd.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text("name: Release CD\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Touch workflow and bump to 1.2.0")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("workflow-lint", proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_workflow_lint_paths_match_workflow_lint_yaml(self):
    sys.path.insert(0, str(REPO_ROOT / "scripts"))
    try:
      import verify_release_gate as vrg

      wf = load_yaml(WORKFLOW_LINT_WORKFLOW)
      on_block = wf.get("on", wf.get(True, wf.get("true")))
      pr_paths = on_block["pull_request"]["paths"]
      push_paths = on_block["push"]["paths"]
      self.assertEqual(pr_paths, push_paths)
      self.assertEqual(
          set(vrg.WORKFLOW_LINT_PATHS),
          set(pr_paths),
          msg="WORKFLOW_LINT_PATHS in verify_release_gate.py must match workflow-lint.yml paths",
      )

      for watched in (
          ".github/actions/setup-xcode-workspace/action.yml",
          ".github/workflows/release-cd.yml",
          ".github/actionlint.yaml",
          "scripts/check_workflow_guardrails.py",
          "scripts/verify_release_gate.py",
          "scripts/tests/test_verify_release_gate.py",
          "scripts/ci/local_checks.sh",
          "ci_scripts/ci_post_clone.sh",
          "Catbird.xcodeproj/project.pbxproj",
      ):
        self.assertTrue(
            vrg.matches_workflow_lint_path(watched),
            msg=f"Expected {watched!r} to match WORKFLOW_LINT_PATHS",
        )

      for unwatched in (
          "README.md",
          "Catbird/App/CatbirdApp.swift",
          "scripts2/foo.py",
          "other/scripts/foo.py",
          "Catbird/Catbird.entitlements",
      ):
        self.assertFalse(
            vrg.matches_workflow_lint_path(unwatched),
            msg=f"Expected {unwatched!r} NOT to match WORKFLOW_LINT_PATHS",
        )
    finally:
      if str(REPO_ROOT / "scripts") in sys.path:
        sys.path.remove(str(REPO_ROOT / "scripts"))

  def test_commit_touches_workflow_lint_paths_handles_merge_and_non_merge_commits(self):
    sys.path.insert(0, str(REPO_ROOT / "scripts"))
    try:
      import verify_release_gate as vrg

      with tempfile.TemporaryDirectory() as tmp:
        repo = init_test_repo(Path(tmp))

        # 1. Non-merge commit touching only an unwatched file -> False
        (repo / "README.md").write_text("hello\n", encoding="utf-8")
        git(repo, "add", "README.md")
        git(repo, "commit", "-m", "Update README")
        readme_sha = git(repo, "rev-parse", "HEAD")
        self.assertFalse(vrg.commit_touches_workflow_lint_paths(repo, readme_sha))

        # 2. Non-merge commit touching scripts/tests/** -> True
        test_file = repo / "scripts/tests/example_test.py"
        test_file.parent.mkdir(parents=True, exist_ok=True)
        test_file.write_text("# test\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Add script test")
        script_sha = git(repo, "rev-parse", "HEAD")
        self.assertTrue(vrg.commit_touches_workflow_lint_paths(repo, script_sha))

        # 3. True 2-parent merge commit whose PR branch modified .github/workflows/release-cd.yml -> True
        git(repo, "checkout", "-b", "pr/workflow-edit")
        wf = repo / ".github/workflows/release-cd.yml"
        wf.parent.mkdir(parents=True, exist_ok=True)
        wf.write_text("name: Release CD\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Edit release-cd workflow")

        git(repo, "checkout", "main")
        (repo / "NOTES.txt").write_text("main commit\n", encoding="utf-8")
        git(repo, "add", "NOTES.txt")
        git(repo, "commit", "-m", "Main branch advance")
        git(repo, "merge", "--no-ff", "pr/workflow-edit", "-m", "Merge PR modifying workflow")
        merge_wf_sha = git(repo, "rev-parse", "HEAD")
        self.assertTrue(vrg.commit_touches_workflow_lint_paths(repo, merge_wf_sha))

        # 4. True 2-parent merge commit whose PR branch modified only an unwatched file
        # while main advanced with a watched file -> False (--first-parent diffs against main)
        git(repo, "checkout", "-b", "pr/docs-only")
        (repo / "README.md").write_text("docs update\n", encoding="utf-8")
        git(repo, "add", "README.md")
        git(repo, "commit", "-m", "Docs only change")

        git(repo, "checkout", "main")
        action = repo / ".github/actions/setup/action.yml"
        action.parent.mkdir(parents=True, exist_ok=True)
        action.write_text("name: setup\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Main edits action")
        git(repo, "merge", "--no-ff", "pr/docs-only", "-m", "Merge docs-only PR")
        merge_docs_sha = git(repo, "rev-parse", "HEAD")
        self.assertFalse(vrg.commit_touches_workflow_lint_paths(repo, merge_docs_sha))
    finally:
      if str(REPO_ROOT / "scripts") in sys.path:
        sys.path.remove(str(REPO_ROOT / "scripts"))

  def test_workflow_lint_required_on_merge_commit_modifying_workflow(self):
    missing_lint_server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    passing_lint_server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                        {"id": 4, "name": "workflow-lint", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        repo = init_test_repo(Path(tmp))
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Bump version on main")

        git(repo, "checkout", "-b", "pr/release-cd")
        wf = repo / ".github/workflows/release-cd.yml"
        wf.parent.mkdir(parents=True, exist_ok=True)
        wf.write_text("name: Release CD\n", encoding="utf-8")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Update release-cd.yml")

        git(repo, "checkout", "main")
        git(repo, "merge", "--no-ff", "pr/release-cd", "-m", "Merge PR #999")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        failed = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{missing_lint_server.server_port}")
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("workflow-lint", failed.stderr)

        passed = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{passing_lint_server.server_port}")
        self.assertEqual(passed.returncode, 0, msg=passed.stderr)
    finally:
      missing_lint_server.shutdown()
      missing_lint_server.server_close()
      passing_lint_server.shutdown()
      passing_lint_server.server_close()

  def test_workflow_lint_not_required_when_only_unwatched_file_modified(self):
    server, _ = start_mock_github_server(
        [
            (
                200,
                {
                    "check_runs": [
                        {"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
                        {"id": 2, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
                        {"id": 3, "name": "gitleaks", "status": "completed", "conclusion": "success"},
                    ]
                },
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        repo = init_test_repo(Path(tmp))
        (repo / "Catbird.xcodeproj/project.pbxproj").write_text(
            make_pbxproj(app_version="1.2.0", app_build="416"),
            encoding="utf-8",
        )
        git(repo, "add", ".")
        git(repo, "commit", "-m", "Bump version")
        (repo / "README.md").write_text("Release notes\n", encoding="utf-8")
        git(repo, "add", "README.md")
        git(repo, "commit", "-m", "Update README before tagging")
        sha = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", sha)
        git(repo, "tag", "v1.2.0")

        proc = run_gate(repo, "v1.2.0", f"http://127.0.0.1:{server.server_port}")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_rejects_invalid_release_tags(self):
    for bad_tag in ("1.2.0", "v1.2", "v1.2.0-", "v1.2.0-rc..1", "v1.2.0+build1"):
      with tempfile.TemporaryDirectory() as tmp:
        repo = init_test_repo(Path(tmp))
        proc = run_gate(repo, bad_tag, "http://127.0.0.1:1")
        self.assertNotEqual(proc.returncode, 0, msg=f"Should reject tag {bad_tag!r}")
        self.assertIn("does not match semantic version pattern", proc.stderr)


class ArchivedPlistVerificationTests(unittest.TestCase):
  def test_verify_plist_accepts_matching_xml_and_binary_plists(self):
    for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
      with tempfile.TemporaryDirectory() as tmp:
        plist_path = Path(tmp) / "Info.plist"
        plist_path.write_bytes(
            plistlib.dumps(
                {
                    "CFBundleShortVersionString": "1.2.0",
                    "CFBundleVersion": "416",
                },
                fmt=fmt,
            )
        )
        proc = subprocess.run(
            [
                "python3",
                str(GATE_SCRIPT),
                "verify-plist",
                str(plist_path),
                "--expected-version",
                "1.2.0",
                "--expected-build",
                "416",
            ],
            text=True,
            capture_output=True,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)

  def test_verify_plist_rejects_version_or_build_mismatch(self):
    with tempfile.TemporaryDirectory() as tmp:
      plist_path = Path(tmp) / "Info.plist"
      plist_path.write_bytes(
          plistlib.dumps(
              {
                  "CFBundleShortVersionString": "1.0",
                  "CFBundleVersion": "415",
              }
          )
      )
      bad_version = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "verify-plist",
              str(plist_path),
              "--expected-version",
              "1.2.0",
              "--expected-build",
              "415",
          ],
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(bad_version.returncode, 0)
      self.assertIn("CFBundleShortVersionString mismatch", bad_version.stderr)

      bad_build = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "verify-plist",
              str(plist_path),
              "--expected-version",
              "1.0",
              "--expected-build",
              "416",
          ],
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(bad_build.returncode, 0)
      self.assertIn("CFBundleVersion mismatch", bad_build.stderr)


class ArtifactEncryptionTests(unittest.TestCase):
  def test_encrypt_and_decrypt_round_trip_and_tamper_rejection(self):
    secret = "test-asc-private-key-secret-material"
    context = "catbird-release-ios-ipa:v1.2.0:987654321"
    plaintext = b"PK\x03\x04fake-ipa-payload-https://secret@diagnostics.catbird.blue/1" * 200
    with tempfile.TemporaryDirectory() as tmp:
      tmp_path = Path(tmp)
      src = tmp_path / "Catbird-v1.2.0-iOS.ipa"
      enc = tmp_path / "Catbird-v1.2.0-iOS.ipa.enc"
      dst = tmp_path / "decrypted.ipa"
      src.write_bytes(plaintext)

      env = os.environ.copy()
      env["IPA_ENCRYPTION_SECRET"] = secret

      enc_proc = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "encrypt-artifact",
              "--input",
              str(src),
              "--output",
              str(enc),
              "--context",
              context,
          ],
          env=env,
          text=True,
          capture_output=True,
      )
      self.assertEqual(enc_proc.returncode, 0, msg=enc_proc.stderr)
      self.assertNotIn(secret, enc_proc.stdout + enc_proc.stderr)
      ciphertext = enc.read_bytes()
      self.assertTrue(ciphertext.startswith(b"CATBIRD_ENC_V2\x00\x00"))
      self.assertNotIn(b"diagnostics.catbird.blue", ciphertext)

      # Round-trip decrypt with matching secret + context succeeds
      dec_proc = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "decrypt-artifact",
              "--input",
              str(enc),
              "--output",
              str(dst),
              "--context",
              context,
          ],
          env=env,
          text=True,
          capture_output=True,
      )
      self.assertEqual(dec_proc.returncode, 0, msg=dec_proc.stderr)
      self.assertNotIn(secret, dec_proc.stdout + dec_proc.stderr)
      self.assertEqual(dst.read_bytes(), plaintext)
      self.assertEqual(stat.S_IMODE(dst.stat().st_mode), 0o600)

      # Wrong context must fail authentication
      wrong_ctx_dst = tmp_path / "wrong-ctx.ipa"
      wrong_ctx = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "decrypt-artifact",
              "--input",
              str(enc),
              "--output",
              str(wrong_ctx_dst),
              "--context",
              "catbird-release-ios-ipa:v1.2.0:different-run",
          ],
          env=env,
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(wrong_ctx.returncode, 0)
      self.assertIn("authentication failed", wrong_ctx.stderr)
      self.assertFalse(wrong_ctx_dst.exists())

      # Wrong secret must fail authentication
      wrong_secret_env = os.environ.copy()
      wrong_secret_env["IPA_ENCRYPTION_SECRET"] = "wrong-secret"
      wrong_sec = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "decrypt-artifact",
              "--input",
              str(enc),
              "--output",
              str(wrong_ctx_dst),
              "--context",
              context,
          ],
          env=wrong_secret_env,
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(wrong_sec.returncode, 0)
      self.assertIn("authentication failed", wrong_sec.stderr)

      # Tampered ciphertext must fail authentication before decryption
      tampered = tmp_path / "tampered.enc"
      buf = bytearray(ciphertext)
      buf[-1] ^= 0xFF
      tampered.write_bytes(bytes(buf))
      tampered_proc = subprocess.run(
          [
              "python3",
              str(GATE_SCRIPT),
              "decrypt-artifact",
              "--input",
              str(tampered),
              "--output",
              str(wrong_ctx_dst),
              "--context",
              context,
          ],
          env=env,
          text=True,
          capture_output=True,
      )
      self.assertNotEqual(tampered_proc.returncode, 0)
      self.assertIn("authentication failed", tampered_proc.stderr)
      self.assertFalse(wrong_ctx_dst.exists())

  def test_openssl_receives_derived_key_via_stdin_never_argv(self):
    spec = importlib.util.spec_from_file_location("verify_release_gate_mod", GATE_SCRIPT)
    self.assertIsNotNone(spec)
    self.assertIsNotNone(spec.loader)
    gate_mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = gate_mod
    try:
      spec.loader.exec_module(gate_mod)
      secret = "dedicated-ipa-encryption-secret-material"
      context = "catbird-release-ios-ipa:v1.2.0:5551234"
      plaintext = b"PK\x03\x04mock-signed-ipa-content" * 32

      real_run = gate_mod.subprocess.run
      calls: list[tuple[list[str], dict]] = []

      def spy_run(cmd, *args, **kwargs):
        calls.append((list(cmd), dict(kwargs)))
        return real_run(cmd, *args, **kwargs)

      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        src = tmp_path / "Catbird.ipa"
        enc = tmp_path / "Catbird.ipa.enc"
        dst = tmp_path / "Catbird-out.ipa"
        src.write_bytes(plaintext)

        with mock.patch.object(gate_mod.subprocess, "run", side_effect=spy_run):
          gate_mod.encrypt_artifact(src, enc, secret, context)
          gate_mod.decrypt_artifact(enc, dst, secret, context)

        self.assertEqual(dst.read_bytes(), plaintext)
        raw_enc = enc.read_bytes()
        magic_len = len(gate_mod.ARTIFACT_ENC_MAGIC)
        salt = raw_enc[magic_len : magic_len + gate_mod.ARTIFACT_ENC_SALT_LEN]
        enc_key, _ = gate_mod._derive_artifact_keys(secret, salt, context)
        enc_key_hex = enc_key.hex()

        self.assertEqual(len(calls), 2)
        for cmd, kwargs in calls:
          self.assertEqual(cmd[:3], ["openssl", "enc", "-aes-256-cbc"])
          self.assertNotIn("-K", cmd)
          self.assertNotIn("-iv", cmd)
          joined_argv = " ".join(cmd)
          self.assertNotIn(enc_key_hex, joined_argv)
          self.assertNotIn(secret, joined_argv)
          self.assertIn("-pbkdf2", cmd)
          self.assertIn("-pass", cmd)
          pass_idx = cmd.index("-pass")
          self.assertEqual(cmd[pass_idx + 1], "stdin")
          self.assertTrue(kwargs.get("text"))
          self.assertEqual(kwargs.get("input"), f"{enc_key_hex}\n")
    finally:
      sys.modules.pop(spec.name, None)


if __name__ == "__main__":
  unittest.main()
