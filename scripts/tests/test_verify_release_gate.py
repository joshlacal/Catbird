"""Unit tests for scripts/verify_release_gate.py."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
GATE_SCRIPT = REPO_ROOT / "scripts/verify_release_gate.py"
FAKE_TOKEN = "a" * 40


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
        self.assertIn("CatbirdFeedWidget", proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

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
        self.assertIn("gitleaks", proc.stderr)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)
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


if __name__ == "__main__":
  unittest.main()
