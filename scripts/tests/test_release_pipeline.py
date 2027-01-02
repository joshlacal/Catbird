"""Unit tests for the Release gate and tag-driven CD pipeline scripts and workflows."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts" / "ci"))
import select_release_build_targets  # noqa: E402

try:
  import yaml as _pyyaml
except ImportError:
  _pyyaml = None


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

REPO_ROOT = Path(__file__).resolve().parents[2]
PBXPROJ = REPO_ROOT / "Catbird.xcodeproj/project.pbxproj"
UPLOAD_SCRIPT = REPO_ROOT / "scripts/upload-glitchtip-symbols.sh"
TELEMETRY_SCRIPT = REPO_ROOT / "scripts/generate_telemetry_xcconfig.py"
VERIFY_SCRIPT = REPO_ROOT / "scripts/verify_glitchtip_symbols.py"
RELEASE_BUILD_WORKFLOW = REPO_ROOT / ".github/workflows/release-build.yml"
RELEASE_BUILD_MACOS_WORKFLOW = REPO_ROOT / ".github/workflows/release-build-macos.yml"
MACOS_BUILD_WORKFLOW = REPO_ROOT / ".github/workflows/macos-build.yml"
RELEASE_CD_WORKFLOW = REPO_ROOT / ".github/workflows/release-cd.yml"
ENTITLEMENT_AUDIT_WORKFLOW = REPO_ROOT / ".github/workflows/entitlement-audit.yml"

VALID_TOKEN = "a" * 64
VALID_UUID = "12345678-1234-1234-1234-1234567890ab"


def extract_run_script_phase() -> tuple[str, str]:
  text = PBXPROJ.read_text(encoding="utf-8")
  match = re.search(
      r'21AC6E602DD0DDBF00251536 /\* Run Script \*/ = \{.*?shellPath = ([^;]+);.*?shellScript = "(.*?)";\s*\};',
      text,
      re.S,
  )
  assert match is not None, "Could not locate Run Script build phase in project.pbxproj"
  shell_path = match.group(1).strip()
  raw_script = match.group(2)
  # Unescape pbxproj string escapes (\n, \", \\)
  decoded = raw_script.replace(r"\n", "\n").replace(r"\"", '"').replace(r"\\", "\\")
  return shell_path, decoded


class PbxprojRunScriptTests(unittest.TestCase):
  def test_run_script_phase_syntax_and_guardrails(self):
    shell_path, script = extract_run_script_phase()
    self.assertEqual(shell_path, "/bin/bash")
    self.assertIn("set -euo pipefail", script)
    self.assertNotIn("2>/dev/null || true", script)
    self.assertNotIn("|| true", script)
    self.assertIn(
        'dsymutil "$giphy_framework/GiphyUISDK" -o "$BUILT_PRODUCTS_DIR/GiphyUISDK.framework.dSYM"',
        script,
    )
    for lineno, raw_line in enumerate(script.splitlines(), start=1):
      stripped = raw_line.strip()
      if not stripped or stripped.startswith("#"):
        continue
      self.assertIsNone(
          re.search(r"(?:^|[;&|`(\s])find\s+", stripped),
          msg=f"Run Script line {lineno} must not crawl directories with find: {stripped}",
      )
      self.assertIsNone(
          re.search(r"\bfor\s+\w+\s+in\s+[^\n]*BUILT_PRODUCTS_DIR[^\n]*\*", stripped),
          msg=f"Run Script line {lineno} must not glob BUILT_PRODUCTS_DIR: {stripped}",
      )
    proc = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
    self.assertEqual(proc.returncode, 0, msg=proc.stderr)

  def test_run_script_phase_fails_when_dsymutil_fails(self):
    _, script = extract_run_script_phase()
    with tempfile.TemporaryDirectory() as tmp:
      tmp_path = Path(tmp)
      fake_bin = tmp_path / "bin"
      fake_bin.mkdir()
      fake_dsymutil = fake_bin / "dsymutil"
      fake_dsymutil.write_text("#!/usr/bin/env bash\nexit 17\n", encoding="utf-8")
      fake_dsymutil.chmod(0o755)

      products = tmp_path / "Products"
      giphy = products / "GiphyUISDK.framework"
      giphy.mkdir(parents=True)
      (giphy / "GiphyUISDK").write_bytes(b"fake-binary")

      env = os.environ.copy()
      env["PATH"] = f"{fake_bin}:{env['PATH']}"
      env["CONFIGURATION"] = "Release"
      env["BUILT_PRODUCTS_DIR"] = str(products)

      proc = subprocess.run(["bash", "-c", script], env=env, text=True, capture_output=True)
      self.assertNotEqual(proc.returncode, 0, msg="Run Script must fail when dsymutil fails")


class TelemetryXcconfigTests(unittest.TestCase):
  def test_generate_escapes_double_slash_and_sets_0600_without_leaking_secret(self):
    dsn = "https://publickey12345@diagnostics.catbird.blue/42"
    with tempfile.TemporaryDirectory() as tmp:
      out = Path(tmp) / "Telemetry.local.xcconfig"
      env = os.environ.copy()
      env["CATBIRD_GLITCHTIP_DSN"] = dsn
      proc = subprocess.run(
          ["python3", str(TELEMETRY_SCRIPT), "generate", "--output", str(out)],
          env=env,
          text=True,
          capture_output=True,
      )
      self.assertEqual(proc.returncode, 0, msg=proc.stderr)
      self.assertNotIn("publickey12345", proc.stdout + proc.stderr)
      content = out.read_text(encoding="utf-8")
      self.assertIn(
          "CATBIRD_GLITCHTIP_DSN = https:/$()/publickey12345@diagnostics.catbird.blue/42",
          content,
      )
      mode = stat.S_IMODE(out.stat().st_mode)
      self.assertEqual(mode, 0o600)

  def test_rejects_hosted_sentry_and_http_dsns(self):
    for bad_dsn in (
        "http://key@diagnostics.catbird.blue/1",
        "https://key@o123.ingest.sentry.io/1",
        "https://key@wrong.example.com/1",
        "https://key@diagnostics.catbird.blue/not-numeric",
        "",
    ):
      with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "Telemetry.local.xcconfig"
        env = os.environ.copy()
        env["CATBIRD_GLITCHTIP_DSN"] = bad_dsn
        proc = subprocess.run(
            ["python3", str(TELEMETRY_SCRIPT), "generate", "--output", str(out)],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(proc.returncode, 0, msg=f"Should reject DSN: {bad_dsn!r}")
        self.assertFalse(out.exists())

  def test_verify_and_redact_info_plist(self):
    dsn = "https://secretkey999@diagnostics.catbird.blue/7"
    with tempfile.TemporaryDirectory() as tmp:
      src = Path(tmp) / "Info.plist"
      dst = Path(tmp) / "Redacted.plist"
      src.write_bytes(
          plistlib.dumps(
              {
                  "CFBundleExecutable": "Catbird",
                  "CATBIRD_TELEMETRY_BACKEND": "glitchtip",
                  "CATBIRD_GLITCHTIP_ALLOWED_HOST": "diagnostics.catbird.blue",
                  "GLITCHTIP_DSN": dsn,
              }
          )
      )
      verify = subprocess.run(
          ["python3", str(TELEMETRY_SCRIPT), "verify-plist", str(src)],
          text=True,
          capture_output=True,
      )
      self.assertEqual(verify.returncode, 0, msg=verify.stderr)
      self.assertNotIn("secretkey999", verify.stdout + verify.stderr)

      redact = subprocess.run(
          ["python3", str(TELEMETRY_SCRIPT), "redact-plist", str(src), str(dst)],
          text=True,
          capture_output=True,
      )
      self.assertEqual(redact.returncode, 0, msg=redact.stderr)
      redacted = plistlib.loads(dst.read_bytes())
      self.assertNotIn("GLITCHTIP_DSN", redacted)
      self.assertEqual(redacted["CATBIRD_TELEMETRY_BACKEND"], "glitchtip")
      self.assertEqual(redacted["CATBIRD_GLITCHTIP_ALLOWED_HOST"], "diagnostics.catbird.blue")


class GlitchTipVerificationTests(unittest.TestCase):
  def _start_mock_server(self, responses):
    state = {"calls": 0, "auth_headers": []}

    class Handler(BaseHTTPRequestHandler):
      def do_GET(self):
        idx = min(state["calls"], len(responses) - 1)
        state["calls"] += 1
        state["auth_headers"].append(self.headers.get("Authorization"))
        status, body, headers = responses[idx]
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        for k, v in (headers or {}).items():
          self.send_header(k, v)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode("utf-8"))

      def log_message(self, format, *args):
        return

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, state

  def test_verify_succeeds_after_retry_and_normalizes_debug_id(self):
    server, state = self._start_mock_server(
        [
            (200, [], {}),
            (
                200,
                [
                    {
                        "debugId": f"{VALID_UUID.upper()}-0",
                        "cpuName": "arm64",
                        "objectName": "Catbird",
                        "symbolType": "macho",
                    }
                ],
                {},
            ),
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        dwarfdump = Path(tmp) / "symbols.txt"
        report = Path(tmp) / "report.json"
        dwarfdump.write_text(f"UUID: {VALID_UUID.upper()} (arm64) /tmp/Catbird\n", encoding="utf-8")
        env = os.environ.copy()
        env.update(
            {
                "SENTRY_URL": f"http://127.0.0.1:{server.server_port}",
                "SENTRY_ORG": "catbird",
                "SENTRY_PROJECT": "catbird-ios",
                "SENTRY_AUTH_TOKEN": VALID_TOKEN,
            }
        )
        proc = subprocess.run(
            [
                "python3",
                str(VERIFY_SCRIPT),
                "--dwarfdump-file",
                str(dwarfdump),
                "--attempts",
                "3",
                "--interval",
                "0.05",
                "--report",
                str(report),
            ],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertEqual(state["calls"], 2)
        self.assertEqual(state["auth_headers"][0], f"Bearer {VALID_TOKEN}")
        self.assertNotIn(VALID_TOKEN, proc.stdout + proc.stderr)
        data = json.loads(report.read_text(encoding="utf-8"))
        self.assertTrue(data["verified"])
        self.assertEqual(data["identities"][0]["uuid"], VALID_UUID)
        self.assertEqual(data["identities"][0]["arch"], "arm64")
    finally:
      server.shutdown()
      server.server_close()

  def test_verify_fails_when_uuid_or_arch_missing(self):
    server, _ = self._start_mock_server(
        [
            (
                200,
                [{"debugId": VALID_UUID, "cpuName": "x86_64", "objectName": "Catbird"}],
                {},
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        dwarfdump = Path(tmp) / "symbols.txt"
        dwarfdump.write_text(f"UUID: {VALID_UUID} (arm64) /tmp/Catbird\n", encoding="utf-8")
        env = os.environ.copy()
        env.update(
            {
                "SENTRY_URL": f"http://127.0.0.1:{server.server_port}",
                "SENTRY_ORG": "catbird",
                "SENTRY_PROJECT": "catbird-ios",
                "SENTRY_AUTH_TOKEN": VALID_TOKEN,
            }
        )
        proc = subprocess.run(
            [
                "python3",
                str(VERIFY_SCRIPT),
                "--dwarfdump-file",
                str(dwarfdump),
                "--attempts",
                "1",
                "--interval",
                "0",
            ],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotIn(VALID_TOKEN, proc.stdout + proc.stderr)
    finally:
      server.shutdown()
      server.server_close()

  def test_upload_script_refuses_xcode_env_and_supports_upload_and_verify(self):
    server, _ = self._start_mock_server(
        [
            (
                200,
                [{"debugId": f"{VALID_UUID}-0", "cpuName": "arm64", "objectName": "Catbird"}],
                {},
            )
        ]
    )
    try:
      with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        app = tmp_path / "Catbird.app"
        app.mkdir()
        (app / "Catbird").write_bytes(b"binary")
        (app / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleExecutable": "Catbird",
                    "CATBIRD_TELEMETRY_BACKEND": "glitchtip",
                    "CATBIRD_GLITCHTIP_ALLOWED_HOST": "127.0.0.1",
                }
            )
        )
        dwarf = tmp_path / "Catbird.app.dSYM/Contents/Resources/DWARF/Catbird"
        dwarf.parent.mkdir(parents=True)
        dwarf.write_bytes(b"dwarf")

        fake_bin = tmp_path / "bin"
        fake_bin.mkdir()
        (fake_bin / "sentry-cli").write_text(
            '#!/usr/bin/env bash\nif [[ "${1:-}" == "--version" ]]; then echo "sentry-cli 2.42.0"; exit 0; fi\nexit 0\n',
            encoding="utf-8",
        )
        (fake_bin / "sentry-cli").chmod(0o755)
        (fake_bin / "xcrun").write_text(
            f'#!/usr/bin/env bash\necho "UUID: {VALID_UUID.upper()} (arm64) $3"\n',
            encoding="utf-8",
        )
        (fake_bin / "xcrun").chmod(0o755)

        base_env = os.environ.copy()
        base_env.update(
            {
                "PATH": f"{fake_bin}:{base_env['PATH']}",
                "CATBIRD_GLITCHTIP_MANUAL_SYMBOL_UPLOAD": "1",
                "CATBIRD_GLITCHTIP_ALLOW_LOOPBACK_SYMBOL_UPLOAD": "1",
                "CATBIRD_APPROVED_SENTRY_CLI_VERSION": "2.42.0",
                "SENTRY_URL": f"http://127.0.0.1:{server.server_port}",
                "SENTRY_ORG": "catbird",
                "SENTRY_PROJECT": "catbird-ios",
                "SENTRY_AUTH_TOKEN": VALID_TOKEN,
            }
        )

        # 1. Refuses Xcode build phase env
        xcode_env = base_env.copy()
        xcode_env["XCODE_VERSION_ACTUAL"] = "2710"
        refused = subprocess.run(
            ["bash", str(UPLOAD_SCRIPT), "--upload-and-verify", str(app), str(dwarf)],
            env=xcode_env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(refused.returncode, 2)
        self.assertIn("Xcode build environment", refused.stderr)

        # 2. Legacy --upload mode still exits 3 (unverified)
        unverified = subprocess.run(
            ["bash", str(UPLOAD_SCRIPT), "--upload", str(app), str(dwarf)],
            env=base_env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(unverified.returncode, 3)

        # 3. --upload-and-verify exits 0 only after server verification passes
        report = tmp_path / "verified.json"
        verified = subprocess.run(
            [
                "bash",
                str(UPLOAD_SCRIPT),
                "--upload-and-verify",
                str(app),
                str(dwarf),
                "--report",
                str(report),
            ],
            env=base_env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(verified.returncode, 0, msg=verified.stderr)
        self.assertTrue(report.is_file())
        self.assertNotIn(VALID_TOKEN, verified.stdout + verified.stderr)
    finally:
      server.shutdown()
      server.server_close()


class WorkflowValidationTests(unittest.TestCase):
  def _check_workflow_shell_steps(self, workflow_path: Path):
    data = load_yaml(workflow_path)
    self.assertIsInstance(data, dict)
    for job_id, job in data.get("jobs", {}).items():
      for idx, step in enumerate(job.get("steps", [])):
        if "run" not in step:
          continue
        # Substitute GitHub expressions with benign shell tokens so bash -n can syntax-check
        script = re.sub(r"\$\{\{[^}]+\}\}", "GITHUB_EXPR", step["run"])
        proc = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(
            proc.returncode,
            0,
            msg=f"Bash syntax error in {workflow_path.name} job={job_id} step={idx} ({step.get('name')}):\n{proc.stderr}",
        )
    return data

  def test_release_build_workflow_structure_and_shell_syntax(self):
    data = self._check_workflow_shell_steps(RELEASE_BUILD_WORKFLOW)
    on_block = data.get("on", data.get(True, data.get("true")))
    self.assertIn("pull_request", on_block)
    self.assertEqual(
        set(on_block["pull_request"]["types"]),
        {"opened", "synchronize", "reopened", "labeled"},
    )
    # pull_request must not use static paths: so `verify-release` label works on Swift-only PRs.
    self.assertNotIn("paths", on_block["pull_request"])
    self.assertIn("push", on_block)
    self.assertIn("workflow_dispatch", on_block)
    self.assertIn("main", on_block["push"]["branches"])

    concurrency = data["concurrency"]
    self.assertIn("release-build-ios-", concurrency["group"])
    self.assertIn("github.event.action == 'labeled'", concurrency["group"])
    self.assertIn("github.event.label.name != 'verify-release'", concurrency["group"])
    self.assertIn("-label-noop", concurrency["group"])
    cancel_expr = str(concurrency["cancel-in-progress"])
    self.assertIn("github.ref != 'refs/heads/main'", cancel_expr)
    self.assertIn("github.event.action == 'labeled'", cancel_expr)

    selector_job = data["jobs"]["select-targets"]
    self.assertEqual(selector_job["runs-on"], "ubuntu-24.04")
    self.assertIn("should_run", selector_job["outputs"])
    self.assertIn("matrix", selector_job["outputs"])

    job = data["jobs"]["release-build"]
    self.assertEqual(job["name"], "Release Build (${{ matrix.label }})")
    self.assertEqual(job["runs-on"], "xcode-27")
    self.assertGreaterEqual(job["timeout-minutes"], 150)
    self.assertEqual(job["needs"], "select-targets")
    self.assertIn("needs.select-targets.outputs.should_run == 'true'", job["if"])
    self.assertIn("fromJSON(needs.select-targets.outputs.matrix)", job["strategy"]["matrix"]["include"])

    setup_steps = [
        s
        for s in job["steps"]
        if s.get("uses") == "./Catbird/.github/actions/setup-xcode-workspace"
    ]
    self.assertEqual(len(setup_steps), 1)
    self.assertEqual(setup_steps[0]["with"]["cache_derived_data"], "true")
    self.assertEqual(setup_steps[0]["with"]["derived_data_cache_mode"], "restore-only")
    self.assertEqual(setup_steps[0]["with"]["configuration"], "release")

    save_steps = [
        s
        for s in job["steps"]
        if str(s.get("uses", "")).startswith("actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9")
    ]
    self.assertEqual(len(save_steps), 1)
    self.assertIn("always()", save_steps[0].get("if", ""))
    workflow_text = RELEASE_BUILD_WORKFLOW.read_text(encoding="utf-8")
    self.assertNotIn("DEBUG_INFORMATION_FORMAT=dwarf\n", workflow_text)
    self.assertNotIn("DEBUG_INFORMATION_FORMAT=dwarf ", workflow_text)
    self.assertIn("dwarf-with-dsym", workflow_text)
    self.assertIn("wholemodule", workflow_text)
    self.assertIn("VALIDATE_PRODUCT", workflow_text)
    self.assertIn("verify_ios_ci_dependencies.py", workflow_text)

  def test_release_build_macos_workflow_structure_and_shell_syntax(self):
    ios_data = load_yaml(RELEASE_BUILD_WORKFLOW)
    data = self._check_workflow_shell_steps(RELEASE_BUILD_MACOS_WORKFLOW)
    on_block = data.get("on", data.get(True, data.get("true")))
    self.assertIn("schedule", on_block)
    self.assertTrue(
        any(isinstance(entry, dict) and entry.get("cron") for entry in on_block["schedule"]),
        msg="release-build-macos.yml must define at least one cron schedule",
    )
    self.assertIn("workflow_dispatch", on_block)
    self.assertIn("workflow_call", on_block)
    # macOS Release builds must not run on routine PRs or every main push.
    self.assertNotIn("pull_request", on_block)
    self.assertNotIn("push", on_block)

    concurrency = data["concurrency"]
    self.assertIn("release-build-macos-", concurrency["group"])
    self.assertNotEqual(concurrency["group"], ios_data["concurrency"]["group"])
    self.assertIn("workflow_dispatch", concurrency["group"])
    self.assertIn("github.run_id", concurrency["group"])
    self.assertIs(concurrency["cancel-in-progress"], False)

    job = data["jobs"]["release-build-macos"]
    self.assertEqual(job["name"], "Release Build (macOS)")
    self.assertEqual(job["runs-on"], "xcode-27")
    self.assertGreaterEqual(job["timeout-minutes"], 300)

    setup_steps = [
        s
        for s in job["steps"]
        if s.get("uses") == "./Catbird/.github/actions/setup-xcode-workspace"
    ]
    self.assertEqual(len(setup_steps), 1)
    self.assertEqual(setup_steps[0]["with"]["platform"], "macos")
    self.assertEqual(setup_steps[0]["with"]["cache_derived_data"], "true")
    self.assertEqual(setup_steps[0]["with"]["derived_data_cache_mode"], "restore-only")
    self.assertEqual(setup_steps[0]["with"]["configuration"], "release")

    save_steps = [
        s
        for s in job["steps"]
        if str(s.get("uses", "")).startswith("actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9")
    ]
    self.assertEqual(len(save_steps), 1)
    self.assertIn("always()", save_steps[0].get("if", ""))
    self.assertIn("!cancelled()", save_steps[0].get("if", ""))

    workflow_text = RELEASE_BUILD_MACOS_WORKFLOW.read_text(encoding="utf-8")
    self.assertNotIn("DEBUG_INFORMATION_FORMAT=dwarf\n", workflow_text)
    self.assertNotIn("DEBUG_INFORMATION_FORMAT=dwarf ", workflow_text)
    self.assertIn("dwarf-with-dsym", workflow_text)
    self.assertIn("wholemodule", workflow_text)
    self.assertIn("VALIDATE_PRODUCT", workflow_text)
    self.assertIn("generic/platform=macOS", workflow_text)
    self.assertIn("Catbird.app/Contents/MacOS/Catbird", workflow_text)
    self.assertIn("dwarfdump --uuid", workflow_text)

  def test_macos_build_workflow_concurrency_and_schedule(self):
    data = self._check_workflow_shell_steps(MACOS_BUILD_WORKFLOW)
    on_block = data.get("on", data.get(True, data.get("true")))
    self.assertIn("push", on_block)
    self.assertIn("main", on_block["push"]["branches"])
    self.assertIn("staging", on_block["push"]["branches"])
    self.assertIn("schedule", on_block)
    self.assertTrue(
        any(isinstance(entry, dict) and entry.get("cron") for entry in on_block["schedule"]),
        msg="macos-build.yml must define a scheduled cron fallback",
    )
    self.assertIn("workflow_dispatch", on_block)

    concurrency = data["concurrency"]
    self.assertIn("macos-build-", concurrency["group"])
    cancel_expr = concurrency["cancel-in-progress"]
    self.assertIsNot(cancel_expr, True)
    cancel_text = str(cancel_expr)
    self.assertIn("github.ref != 'refs/heads/main'", cancel_text)
    self.assertIn("github.ref != 'refs/heads/staging'", cancel_text)

  def test_setup_xcode_workspace_action_uses_node24_cache_and_valid_shell(self):
    action_path = REPO_ROOT / ".github/actions/setup-xcode-workspace/action.yml"
    data = load_yaml(action_path)
    action_text = action_path.read_text(encoding="utf-8")
    self.assertNotIn("0057852bfaa89a56745cba8c7296529d2fc39830", action_text)
    steps = data["runs"]["steps"]
    for idx, step in enumerate(steps):
      if "run" in step:
        script = re.sub(r"\$\{\{[^}]+\}\}", "GITHUB_EXPR", step["run"])
        proc = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(
            proc.returncode,
            0,
            msg=f"Bash syntax error in setup-xcode-workspace step={idx} ({step.get('name')}):\n{proc.stderr}",
        )
    cache_uses = [s.get("uses", "") for s in steps if str(s.get("uses", "")).startswith("actions/cache")]
    self.assertIn("actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9", cache_uses)
    self.assertIn("actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9", cache_uses)

  def test_release_build_pr_fanout_constraints(self):
    # push to main and workflow_dispatch run ONLY iOS (macOS runs in release-build-macos.yml)
    for event_name in ("push", "workflow_dispatch"):
      decision = select_release_build_targets.select_targets(event_name=event_name)
      self.assertTrue(decision["should_run"])
      self.assertEqual(
          [item["platform"] for item in decision["matrix"]],
          ["ios"],
      )
      self.assertEqual(decision["matrix"][0]["label"], "iOS")
      self.assertEqual(decision["matrix"][0]["setup_platform"], "ios-device")

    # Routine Swift PR without verify-release label schedules zero xcode-27 jobs
    swift_only = select_release_build_targets.select_targets(
        event_name="pull_request",
        event_action="synchronize",
        pr_labels=["enhancement"],
        changed_files=[
            "Catbird/Features/Feed/Views/FeedsStartPage.swift",
            "CatbirdTests/FeedTests.swift",
        ],
    )
    self.assertFalse(swift_only["should_run"])
    self.assertEqual(swift_only["matrix"], [])

    # Build-config path PRs run ONLY iOS (never macOS)
    for config_path in (
        "Catbird.xcodeproj/project.pbxproj",
        "scripts/xcode/dsym-inputs.xcfilelist",
        "Packages/CatbirdShared/Package.swift",
        "Package.resolved",
        "Telemetry.xcconfig",
        ".github/actions/setup-xcode-workspace/action.yml",
        ".github/workflows/release-build.yml",
    ):
      decision = select_release_build_targets.select_targets(
          event_name="pull_request",
          event_action="synchronize",
          changed_files=[config_path],
      )
      self.assertTrue(decision["should_run"], msg=f"Expected iOS Release build for {config_path}")
      self.assertEqual(
          [item["platform"] for item in decision["matrix"]],
          ["ios"],
          msg=f"pull_request must never schedule macOS for {config_path}",
      )
      self.assertEqual(decision["matrix"][0]["setup_platform"], "ios-device")

    # Adding verify-release label on a Swift-only PR runs ONLY iOS
    labeled = select_release_build_targets.select_targets(
        event_name="pull_request",
        event_action="labeled",
        added_label="verify-release",
        pr_labels=["verify-release"],
        changed_files=["Catbird/Features/Feed/Views/FeedsStartPage.swift"],
    )
    self.assertTrue(labeled["should_run"])
    self.assertEqual([item["platform"] for item in labeled["matrix"]], ["ios"])

    # Adding an unrelated label does not re-trigger xcode-27 even on config PRs
    unrelated_label = select_release_build_targets.select_targets(
        event_name="pull_request",
        event_action="labeled",
        added_label="needs-review",
        pr_labels=["needs-review"],
        changed_files=["Catbird.xcodeproj/project.pbxproj"],
    )
    self.assertFalse(unrelated_label["should_run"])
    self.assertEqual(unrelated_label["matrix"], [])

  def test_release_cd_workflow_structure_and_guardrails(self):
    data = self._check_workflow_shell_steps(RELEASE_CD_WORKFLOW)
    on_block = data.get("on", data.get(True, data.get("true")))
    self.assertIn("push", on_block)
    self.assertIn("tags", on_block["push"])

    jobs = data["jobs"]
    # Pre-gate macOS verification jobs must stay outside the protected `release` environment
    check_job = jobs["check-macos-build"]
    self.assertNotIn("environment", check_job)
    self.assertEqual(check_job["runs-on"], "ubuntu-24.04")
    self.assertLessEqual(check_job["timeout-minutes"], 10)
    self.assertEqual(check_job["permissions"], {"contents": "read", "checks": "read"})
    for output_key in ("tag", "commit_sha", "has_passing_build"):
      self.assertIn(output_key, check_job["outputs"])
    check_runs_script = "\n".join(s.get("run", "") for s in check_job["steps"])
    self.assertIn("verify_release_gate.py check-run", check_runs_script)
    self.assertIn('Release Build (macOS)', check_runs_script)
    self.assertIn('--caller-sha "$CALLER_SHA"', check_runs_script)
    check_resolve_step = next(s for s in check_job["steps"] if s.get("id") == "resolve")
    self.assertEqual(check_resolve_step["env"]["CALLER_REF"], "${{ github.ref }}")
    self.assertIn('refs/tags/$tag', check_resolve_step["run"])
    check_step = next(s for s in check_job["steps"] if s.get("id") == "check")
    self.assertEqual(check_step["env"]["CALLER_SHA"], "${{ github.sha }}")
    gate_resolve_step = next(s for s in jobs["release-gate"]["steps"] if s.get("id") == "resolve")
    self.assertEqual(gate_resolve_step["env"]["CALLER_REF"], "${{ github.ref }}")
    self.assertIn('refs/tags/$tag', gate_resolve_step["run"])

    verify_job = jobs["verify-macos-build"]
    self.assertNotIn("environment", verify_job)
    self.assertEqual(verify_job["name"], "Verify macOS Release Build")
    self.assertEqual(verify_job["needs"], ["check-macos-build"])
    self.assertIn("needs.check-macos-build.outputs.has_passing_build != 'true'", verify_job["if"])
    self.assertEqual(verify_job["uses"], "./.github/workflows/release-build-macos.yml")
    self.assertEqual(verify_job["permissions"], {"contents": "read"})

    macos_wf = load_yaml(RELEASE_BUILD_MACOS_WORKFLOW)
    expected_reusable_check_name = (
        f"{verify_job['name']} / {macos_wf['jobs']['release-build-macos']['name']}"
    )
    sys.path.insert(0, str(REPO_ROOT / "scripts"))
    try:
      import verify_release_gate as vrg
      self.assertEqual(expected_reusable_check_name, vrg.MACOS_REUSABLE_WORKFLOW_CHECK_NAME)
    finally:
      if str(REPO_ROOT / "scripts") in sys.path:
        sys.path.remove(str(REPO_ROOT / "scripts"))

    for job_name in (
        "release-gate",
        "archive-ios",
        "archive-macos",
        "upload-glitchtip-symbols",
        "upload-testflight",
        "publish-release",
    ):
      self.assertIn(job_name, jobs)
      self.assertEqual(jobs[job_name]["environment"], "release")

    # release-gate must wait for check-macos-build and verify-macos-build before requesting approval
    self.assertEqual(set(jobs["release-gate"]["needs"]), {"check-macos-build", "verify-macos-build"})
    gate_if = jobs["release-gate"]["if"]
    self.assertIn("always()", gate_if)
    self.assertIn("!cancelled()", gate_if)
    self.assertIn("needs.check-macos-build.result == 'success'", gate_if)
    self.assertIn("needs.verify-macos-build.result == 'success'", gate_if)
    self.assertIn("needs.verify-macos-build.result == 'skipped'", gate_if)

    # Every job after release-gate must explicitly guard against transitive skips from
    # verify-macos-build by starting with !cancelled() and requiring success for every job in its needs list.
    post_gate_jobs = self._assert_post_release_gate_conditions(jobs)
    self.assertEqual(
        post_gate_jobs,
        {
            "archive-ios",
            "archive-macos",
            "upload-glitchtip-symbols",
            "upload-testflight",
            "publish-release",
        },
    )

    # release-gate must have checks: read, export is_prerelease + version outputs,
    # stay within 10 minutes on Linux, and run inline entitlement, dependency, and OSV audits
    self.assertEqual(jobs["release-gate"]["runs-on"], "ubuntu-24.04")
    self.assertLessEqual(jobs["release-gate"]["timeout-minutes"], 10)
    self.assertEqual(jobs["release-gate"]["permissions"]["checks"], "read")
    for output_key in ("tag", "commit_sha", "marketing_version", "build_number", "is_prerelease"):
      self.assertIn(output_key, jobs["release-gate"]["outputs"])

    gate_runs = "\n".join(s.get("run", "") for s in jobs["release-gate"]["steps"])
    self.assertIn("./scripts/audit_entitlements.sh", gate_runs)
    self.assertIn("python3 scripts/check_branch_pins.py", gate_runs)
    self.assertIn("python3 scripts/generate_open_source_licenses.py --check-metadata", gate_runs)
    self.assertIn("osv-scanner", gate_runs)
    self.assertIn("Package.resolved", gate_runs)
    self.assertIn("High/Critical advisory", gate_runs)
    self.assertIn("release-gate", jobs["archive-ios"]["needs"])
    self.assertIn("release-gate", jobs["archive-macos"]["needs"])

    # archive-ios must NOT upload to TestFlight directly, must encrypt IPA before upload,
    # and must keep manageAppVersionAndBuildNumber=false
    archive_ios_runs = "\n".join(s.get("run", "") for s in jobs["archive-ios"]["steps"])
    self.assertNotIn("xcrun altool --upload-app", archive_ios_runs)
    self.assertIn("<key>manageAppVersionAndBuildNumber</key>", archive_ios_runs)
    self.assertIn("<false/>", archive_ios_runs)
    self.assertIn("verify_release_gate.py verify-plist", archive_ios_runs)
    self.assertIn("verify_release_gate.py encrypt-artifact", archive_ios_runs)
    self.assertIn('rm -f "$staged_ipa"', archive_ios_runs)
    ios_ipa_uploads = [
        s
        for s in jobs["archive-ios"]["steps"]
        if str(s.get("uses", "")).startswith("actions/upload-artifact@")
        and s.get("with", {}).get("name") == "release-ios-ipa-encrypted"
    ]
    self.assertEqual(len(ios_ipa_uploads), 1, msg="archive-ios must upload encrypted IPA artifact")

    # archive-ios and upload-testflight must bind IPA_ENCRYPTION_SECRET to the dedicated
    # secrets.IPA_ENCRYPTION_SECRET (never reusing APP_STORE_CONNECT_API_PRIVATE_KEY_BASE64)
    # and fail fast when the secret is missing.
    for job_name, expected_cmd in (
        ("archive-ios", "verify_release_gate.py encrypt-artifact"),
        ("upload-testflight", "verify_release_gate.py decrypt-artifact"),
    ):
      ipa_enc_steps = [
          s for s in jobs[job_name]["steps"] if expected_cmd in s.get("run", "")
      ]
      self.assertEqual(len(ipa_enc_steps), 1, msg=f"{job_name} must have one {expected_cmd} step")
      step_env = ipa_enc_steps[0].get("env", {})
      self.assertEqual(
          step_env.get("IPA_ENCRYPTION_SECRET"),
          "${{ secrets.IPA_ENCRYPTION_SECRET }}",
          msg=f"{job_name} must use dedicated secrets.IPA_ENCRYPTION_SECRET",
      )
      self.assertNotIn(
          "APP_STORE_CONNECT_API_PRIVATE_KEY_BASE64",
          str(step_env.get("IPA_ENCRYPTION_SECRET", "")),
      )
      self.assertIn(
          ': "${IPA_ENCRYPTION_SECRET:?IPA_ENCRYPTION_SECRET secret is required}"',
          ipa_enc_steps[0].get("run", ""),
          msg=f"{job_name} must fail fast when IPA_ENCRYPTION_SECRET is unset",
      )

    # archive-ios and archive-macos must use setup-xcode-workspace with cache_derived_data: "false"
    for archive_job in ("archive-ios", "archive-macos"):
      setup_steps = [
          s
          for s in jobs[archive_job]["steps"]
          if s.get("uses") == "./Catbird/.github/actions/setup-xcode-workspace"
      ]
      self.assertEqual(len(setup_steps), 1, msg=f"{archive_job} must call setup-xcode-workspace")
      self.assertEqual(setup_steps[0].get("with", {}).get("cache_derived_data"), "false")

    # archive-macos must verify archived Info.plist version and build
    archive_macos_runs = "\n".join(s.get("run", "") for s in jobs["archive-macos"]["steps"])
    self.assertIn("verify_release_gate.py verify-plist", archive_macos_runs)

    # upload-testflight must run after iOS/macOS archives and GlitchTip verification
    self.assertEqual(
        set(jobs["upload-testflight"]["needs"]),
        {"release-gate", "archive-ios", "archive-macos", "upload-glitchtip-symbols"},
    )
    testflight_runs = "\n".join(s.get("run", "") for s in jobs["upload-testflight"]["steps"])
    self.assertIn("verify_release_gate.py decrypt-artifact", testflight_runs)
    self.assertIn("xcrun altool --upload-app", testflight_runs)
    testflight_cleanups = [
        s
        for s in jobs["upload-testflight"]["steps"]
        if s.get("if") == "always()" and "private_keys" in s.get("run", "")
    ]
    self.assertEqual(len(testflight_cleanups), 1, msg="upload-testflight must clean up in if: always()")

    # release-cd.yml must use upgraded Node-24 action pins
    workflow_text = RELEASE_CD_WORKFLOW.read_text(encoding="utf-8")
    self.assertNotIn("actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683", workflow_text)
    self.assertNotIn("actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02", workflow_text)
    self.assertNotIn("actions/download-artifact@d3f86a106a0bac45b974a628896c90dbdf5c8093", workflow_text)

    # publish-release must depend on upload-testflight and handle prerelease flags
    self.assertEqual(
        set(jobs["publish-release"]["needs"]),
        {
            "release-gate",
            "archive-ios",
            "archive-macos",
            "upload-glitchtip-symbols",
            "upload-testflight",
        },
    )
    self.assertEqual(jobs["publish-release"]["permissions"]["contents"], "write")
    publish_runs = "\n".join(s.get("run", "") for s in jobs["publish-release"]["steps"])
    self.assertIn("--prerelease", publish_runs)
    self.assertIn("--latest=false", publish_runs)

    for archive_job in ("archive-ios", "archive-macos"):
      cleanup_steps = [
          s
          for s in jobs[archive_job]["steps"]
          if s.get("if") == "always()" and "Telemetry.local.xcconfig" in s.get("run", "")
      ]
      self.assertEqual(len(cleanup_steps), 1, msg=f"{archive_job} must clean up in if: always()")
      self.assertIn("security delete-keychain", cleanup_steps[0]["run"])

  def test_release_cd_manual_dispatch_offline_fixtures(self):
    data = load_yaml(RELEASE_CD_WORKFLOW)
    check_resolve_script = next(
        s["run"] for s in data["jobs"]["check-macos-build"]["steps"] if s.get("id") == "resolve"
    )
    gate_resolve_script = next(
        s["run"] for s in data["jobs"]["release-gate"]["steps"] if s.get("id") == "resolve"
    )
    gate_script = REPO_ROOT / "scripts/verify_release_gate.py"

    def run_git_cmd(repo: Path, *args: str) -> str:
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

    def run_resolve(script: str, env_overrides: dict[str, str], output_file: Path) -> subprocess.CompletedProcess[str]:
      env = os.environ.copy()
      env.update(env_overrides)
      env["GITHUB_OUTPUT"] = str(output_file)
      return subprocess.run(["bash", "-c", script], env=env, text=True, capture_output=True)

    def start_check_runs_server(check_runs: list[dict]):
      state = {"calls": 0, "paths": []}

      class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
          state["calls"] += 1
          state["paths"].append(self.path)
          self.send_response(200)
          self.send_header("Content-Type", "application/json")
          self.end_headers()
          self.wfile.write(json.dumps({"check_runs": check_runs}).encode("utf-8"))

        def log_message(self, format, *args):
          return

      server = HTTPServer(("127.0.0.1", 0), Handler)
      thread = threading.Thread(target=server.serve_forever, daemon=True)
      thread.start()
      return server, state

    with tempfile.TemporaryDirectory() as tmp:
      tmp_path = Path(tmp)
      repo = tmp_path / "repo"
      repo.mkdir()
      run_git_cmd(repo, "init", "-b", "main")
      pbx = repo / "Catbird.xcodeproj/project.pbxproj"
      pbx.parent.mkdir(parents=True)
      pbx.write_text(
          """// !$*UTF8*$!
{
	objects = {
		212E94262D60132A00D3E1DD /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CURRENT_PROJECT_VERSION = 100;
				MARKETING_VERSION = 1.0.0;
				PRODUCT_BUNDLE_IDENTIFIER = blue.catbird;
			};
			name = Release;
		};
	};
}
""",
          encoding="utf-8",
      )
      run_git_cmd(repo, "add", ".")
      run_git_cmd(repo, "commit", "-m", "Release 1.0.0")
      tag_sha = run_git_cmd(repo, "rev-parse", "HEAD")
      run_git_cmd(repo, "tag", "v1.0.0")

      # Advance main past v1.0.0 so caller on main has a different commit SHA.
      (repo / "README.md").write_text("post-release change on main\n", encoding="utf-8")
      run_git_cmd(repo, "add", ".")
      run_git_cmd(repo, "commit", "-m", "Post-release commit on main")
      main_sha = run_git_cmd(repo, "rev-parse", "HEAD")
      run_git_cmd(repo, "update-ref", "refs/remotes/origin/main", main_sha)
      self.assertNotEqual(tag_sha, main_sha)

      # Checkout the requested release tag commit, matching actions/checkout ref: refs/tags/v1.0.0.
      run_git_cmd(repo, "checkout", "--detach", "refs/tags/v1.0.0")

      # Fixture 1: matching tag dispatch with no existing passing macOS build -> allows fallback on exact tag commit.
      server1, state1 = start_check_runs_server(
          [{"id": 1, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"}]
      )
      try:
        resolve_out1 = tmp_path / "resolve_matching.out"
        res1 = run_resolve(
            check_resolve_script,
            {
                "EVENT_NAME": "workflow_dispatch",
                "INPUT_TAG": "v1.0.0",
                "REF_NAME": "v1.0.0",
                "CALLER_REF": "refs/tags/v1.0.0",
            },
            resolve_out1,
        )
        self.assertEqual(res1.returncode, 0, msg=res1.stderr)
        self.assertIn("tag=v1.0.0", resolve_out1.read_text(encoding="utf-8").splitlines())

        check_out1 = tmp_path / "check_matching.out"
        env1 = os.environ.copy()
        env1["GITHUB_TOKEN"] = VALID_TOKEN
        chk1 = subprocess.run(
            [
                "python3",
                str(gate_script),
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
                f"http://127.0.0.1:{server1.server_port}",
                "--github-output",
                str(check_out1),
            ],
            env=env1,
            text=True,
            capture_output=True,
        )
        self.assertEqual(chk1.returncode, 0, msg=chk1.stderr)
        out_map1 = dict(
            line.split("=", 1) for line in check_out1.read_text(encoding="utf-8").splitlines() if "=" in line
        )
        self.assertEqual(out_map1["commit_sha"], tag_sha)
        self.assertEqual(out_map1["has_passing_build"], "false")
        self.assertEqual(state1["calls"], 1)
        self.assertIn(f"/commits/{tag_sha}/check-runs", state1["paths"][0])
      finally:
        server1.shutdown()
        server1.server_close()

      # Fixture 2: different caller branch (`main`) with input tag `v1.0.0` -> rejected by tag resolution and caller-sha check.
      for script_label, script_body in (
          ("check-macos-build", check_resolve_script),
          ("release-gate", gate_resolve_script),
      ):
        resolve_out2 = tmp_path / f"resolve_branch_{script_label}.out"
        res2 = run_resolve(
            script_body,
            {
                "EVENT_NAME": "workflow_dispatch",
                "INPUT_TAG": "v1.0.0",
                "REF_NAME": "main",
                "CALLER_REF": "refs/heads/main",
            },
            resolve_out2,
        )
        self.assertNotEqual(res2.returncode, 0, msg=f"{script_label} must reject caller on refs/heads/main")
        self.assertIn("refs/tags/v1.0.0", res2.stderr)
        self.assertIn("refs/heads/main", res2.stderr)

      server2, state2 = start_check_runs_server([])
      try:
        env2 = os.environ.copy()
        env2["GITHUB_TOKEN"] = VALID_TOKEN
        chk2 = subprocess.run(
            [
                "python3",
                str(gate_script),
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
                f"http://127.0.0.1:{server2.server_port}",
            ],
            env=env2,
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(chk2.returncode, 0)
        self.assertIn(main_sha, chk2.stderr)
        self.assertIn(tag_sha, chk2.stderr)
        self.assertEqual(state2["calls"], 0, msg="Must fail fast before querying GitHub API on SHA mismatch")
      finally:
        server2.shutdown()
        server2.server_close()

      # Fixture 3: existing passing result on the exact tag -> skips fallback and passes final release-gate checks.
      server3, state3 = start_check_runs_server(
          [
              {"id": 10, "name": "Release Build (iOS)", "status": "completed", "conclusion": "success"},
              {"id": 11, "name": "Release Build (macOS)", "status": "completed", "conclusion": "success"},
              {"id": 12, "name": "gitleaks", "status": "completed", "conclusion": "success"},
          ]
      )
      try:
        resolve_out3 = tmp_path / "resolve_passing.out"
        res3 = run_resolve(
            check_resolve_script,
            {
                "EVENT_NAME": "workflow_dispatch",
                "INPUT_TAG": "v1.0.0",
                "REF_NAME": "v1.0.0",
                "CALLER_REF": "refs/tags/v1.0.0",
            },
            resolve_out3,
        )
        self.assertEqual(res3.returncode, 0, msg=res3.stderr)
        self.assertIn("tag=v1.0.0", resolve_out3.read_text(encoding="utf-8").splitlines())

        check_out3 = tmp_path / "check_passing.out"
        env3 = os.environ.copy()
        env3["GITHUB_TOKEN"] = VALID_TOKEN
        chk3 = subprocess.run(
            [
                "python3",
                str(gate_script),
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
                f"http://127.0.0.1:{server3.server_port}",
                "--github-output",
                str(check_out3),
            ],
            env=env3,
            text=True,
            capture_output=True,
        )
        self.assertEqual(chk3.returncode, 0, msg=chk3.stderr)
        out_map3 = dict(
            line.split("=", 1) for line in check_out3.read_text(encoding="utf-8").splitlines() if "=" in line
        )
        self.assertEqual(out_map3["commit_sha"], tag_sha)
        self.assertEqual(out_map3["has_passing_build"], "true")

        # Final release-gate check still passes on the exact tag commit.
        gate_out3 = tmp_path / "gate_passing.out"
        gate3 = subprocess.run(
            [
                "python3",
                str(gate_script),
                "gate",
                "--tag",
                "v1.0.0",
                "--repo-dir",
                str(repo),
                "--github-repo",
                "joshlacal/Catbird",
                "--github-api-url",
                f"http://127.0.0.1:{server3.server_port}",
                "--github-output",
                str(gate_out3),
            ],
            env=env3,
            text=True,
            capture_output=True,
        )
        self.assertEqual(gate3.returncode, 0, msg=gate3.stderr)
        gate_map3 = dict(
            line.split("=", 1) for line in gate_out3.read_text(encoding="utf-8").splitlines() if "=" in line
        )
        self.assertEqual(gate_map3["commit_sha"], tag_sha)
        self.assertEqual(gate_map3["tag"], "v1.0.0")
        self.assertTrue(all(f"/commits/{tag_sha}/check-runs" in p for p in state3["paths"]))
      finally:
        server3.shutdown()
        server3.server_close()

  def _assert_post_release_gate_conditions(self, jobs: dict) -> set[str]:
    def normalize_needs(job_cfg: dict) -> list[str]:
      raw_needs = job_cfg.get("needs", [])
      if isinstance(raw_needs, str):
        return [raw_needs]
      if isinstance(raw_needs, list):
        return list(raw_needs)
      return []

    job_names = list(jobs.keys())
    self.assertIn("release-gate", job_names)
    gate_index = job_names.index("release-gate")

    # Collect every job declared after release-gate as well as every job transitively depending on it.
    post_gate: set[str] = set(job_names[gate_index + 1 :])
    frontier = {"release-gate"}
    while frontier:
      next_frontier: set[str] = set()
      for name, cfg in jobs.items():
        if name == "release-gate" or name in post_gate:
          continue
        if any(dep in frontier for dep in normalize_needs(cfg)):
          post_gate.add(name)
          next_frontier.add(name)
      frontier = next_frontier

    self.assertTrue(post_gate, msg="Expected at least one job after release-gate")

    for name in sorted(post_gate):
      cfg = jobs[name]
      needs = normalize_needs(cfg)
      self.assertTrue(needs, msg=f"Job '{name}' after release-gate must declare needs")

      raw_if = cfg.get("if")
      self.assertIsInstance(
          raw_if,
          str,
          msg=f"Job '{name}' after release-gate must define a string 'if:' condition",
      )
      expr = raw_if.strip()
      if expr.startswith("${{") and expr.endswith("}}"):
        expr = expr[3:-2].strip()

      clauses = [clause.strip() for clause in expr.split("&&")]
      self.assertTrue(
          clauses and clauses[0] == "!cancelled()",
          msg=(
              f"Job '{name}' after release-gate must start its 'if:' condition with '!cancelled()' "
              f"(got {raw_if!r})"
          ),
      )
      for dep in needs:
        expected_clause = f"needs.{dep}.result == 'success'"
        self.assertIn(
            expected_clause,
            clauses[1:],
            msg=(
                f"Job '{name}' after release-gate must require {expected_clause!r} "
                f"via '&&' in its 'if:' condition (got {raw_if!r})"
            ),
        )

    return post_gate

  def test_post_release_gate_condition_validator_rejects_missing_or_incomplete_ifs(self):
    valid_jobs = {
        "check-macos-build": {},
        "verify-macos-build": {"needs": ["check-macos-build"]},
        "release-gate": {"needs": ["check-macos-build", "verify-macos-build"]},
        "archive-ios": {
            "needs": ["release-gate"],
            "if": "${{ !cancelled() && needs.release-gate.result == 'success' }}",
        },
        "publish-release": {
            "needs": ["release-gate", "archive-ios"],
            "if": (
                "${{ !cancelled() && needs.release-gate.result == 'success' "
                "&& needs.archive-ios.result == 'success' }}"
            ),
        },
    }
    self.assertEqual(
        self._assert_post_release_gate_conditions(valid_jobs),
        {"archive-ios", "publish-release"},
    )

    invalid_cases = [
        (
            "missing if",
            {
                **valid_jobs,
                "archive-ios": {"needs": ["release-gate"]},
            },
        ),
        (
            "does not start with !cancelled()",
            {
                **valid_jobs,
                "archive-ios": {
                    "needs": ["release-gate"],
                    "if": "${{ always() && !cancelled() && needs.release-gate.result == 'success' }}",
                },
            },
        ),
        (
            "missing one needed job result check",
            {
                **valid_jobs,
                "publish-release": {
                    "needs": ["release-gate", "archive-ios"],
                    "if": "${{ !cancelled() && needs.release-gate.result == 'success' }}",
                },
            },
        ),
        (
            "uses || instead of &&",
            {
                **valid_jobs,
                "publish-release": {
                    "needs": ["release-gate", "archive-ios"],
                    "if": (
                        "${{ !cancelled() && needs.release-gate.result == 'success' "
                        "|| needs.archive-ios.result == 'success' }}"
                    ),
                },
            },
        ),
    ]
    for label, broken_jobs in invalid_cases:
      with self.subTest(case=label):
        with self.assertRaises(AssertionError):
          self._assert_post_release_gate_conditions(broken_jobs)

  def test_entitlement_audit_workflow_runs_on_linux(self):
    data = self._check_workflow_shell_steps(ENTITLEMENT_AUDIT_WORKFLOW)
    job = data["jobs"]["entitlement-audit"]
    self.assertEqual(job["runs-on"], "ubuntu-24.04")
    runs = "\n".join(s.get("run", "") for s in job["steps"])
    self.assertIn("./scripts/audit_entitlements.sh", runs)


if __name__ == "__main__":
  unittest.main()
