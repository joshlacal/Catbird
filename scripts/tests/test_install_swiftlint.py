"""Unit tests for scripts/ci/install_swiftlint.sh."""

from __future__ import annotations

import hashlib
import os
import pathlib
import stat
import subprocess
import tempfile
import unittest
import zipfile

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "ci" / "install_swiftlint.sh"


class InstallSwiftLintTests(unittest.TestCase):
  def _make_stub_bin(self, directory: pathlib.Path, name: str, body: str) -> None:
    path = directory / name
    path.write_text(f"#!/usr/bin/env bash\nset -euo pipefail\n{body}\n", encoding="utf-8")
    path.chmod(0o755)

  def _make_zip_with_swiftlint(self, zip_path: pathlib.Path, version_output: str) -> str:
    with zipfile.ZipFile(zip_path, "w") as zf:
      zf.writestr(
          "swiftlint",
          f"#!/usr/bin/env bash\nif [[ \"${{1:-}}\" == \"version\" ]]; then echo '{version_output}'; fi\n",
      )
    return hashlib.sha256(zip_path.read_bytes()).hexdigest()

  def _run_installer_with_stubs(
      self,
      *,
      zip_sha_override: str | None = None,
      commit_output: str = "488642e6fc30e5ffc2b5eb24707bf1c7801f3f19\trefs/tags/0.65.1",
      version_output: str = "0.65.1",
      extra_args: list[str] | None = None,
  ) -> subprocess.CompletedProcess[str]:
    with tempfile.TemporaryDirectory() as tmp:
      tmp_path = pathlib.Path(tmp)
      stub_bin = tmp_path / "bin"
      stub_bin.mkdir()
      tools_root = tmp_path / "tools"
      fixture_zip = tmp_path / "fixture.zip"
      actual_sha = self._make_zip_with_swiftlint(fixture_zip, version_output)

      # Create a copy of the installer script with overridden SHA256 if testing valid path
      script_copy = tmp_path / "install_swiftlint.sh"
      text = SCRIPT_PATH.read_text(encoding="utf-8")
      if zip_sha_override is None:
        text = text.replace(
            'SWIFTLINT_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"',
            f'SWIFTLINT_SHA256="{actual_sha}"',
        )
      else:
        text = text.replace(
            'SWIFTLINT_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"',
            f'SWIFTLINT_SHA256="{zip_sha_override}"',
        )
      script_copy.write_text(text, encoding="utf-8")
      script_copy.chmod(0o755)

      self._make_stub_bin(stub_bin, "git", f"printf '%s\\n' '{commit_output}'")
      self._make_stub_bin(
          stub_bin,
          "curl",
          f'out=""; while [[ $# -gt 0 ]]; do if [[ "$1" == "-o" ]]; then out="$2"; shift 2; else shift; fi; done; cp "{fixture_zip}" "$out"',
      )

      env = os.environ.copy()
      env["PATH"] = f"{stub_bin}:{env['PATH']}"
      env["SWIFTLINT_TOOLS_ROOT"] = str(tools_root)

      return subprocess.run(
          [str(script_copy), *(extra_args or [])],
          env=env,
          text=True,
          capture_output=True,
      )

  def test_script_is_executable_and_pins_expected_version_and_sha(self) -> None:
    mode = SCRIPT_PATH.stat().st_mode
    self.assertTrue(mode & stat.S_IXUSR)
    text = SCRIPT_PATH.read_text(encoding="utf-8")
    self.assertIn('SWIFTLINT_VERSION="0.65.1"', text)
    self.assertIn(
        'SWIFTLINT_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"',
        text,
    )
    self.assertIn('SWIFTLINT_COMMIT="488642e6fc30e5ffc2b5eb24707bf1c7801f3f19"', text)

  def test_install_succeeds_and_prints_dir_only_on_stdout(self) -> None:
    proc = self._run_installer_with_stubs(extra_args=["--print-dir"])
    self.assertEqual(proc.returncode, 0, msg=proc.stderr)
    lines = proc.stdout.strip().splitlines()
    self.assertEqual(len(lines), 1)
    self.assertTrue(lines[0].endswith("/swiftlint-0.65.1"), msg=lines)
    self.assertIn("Verified SwiftLint 0.65.1", proc.stderr)

  def test_rejects_sha256_mismatch(self) -> None:
    proc = self._run_installer_with_stubs(zip_sha_override="0" * 64)
    self.assertNotEqual(proc.returncode, 0)
    self.assertIn("SHA-256 mismatch", proc.stderr)

  def test_rejects_tag_commit_mismatch(self) -> None:
    proc = self._run_installer_with_stubs(
        commit_output="0000000000000000000000000000000000000000\trefs/tags/0.65.1"
    )
    self.assertNotEqual(proc.returncode, 0)
    self.assertIn("tag provenance mismatch", proc.stderr)

  def test_rejects_version_mismatch(self) -> None:
    proc = self._run_installer_with_stubs(version_output="0.64.0")
    self.assertNotEqual(proc.returncode, 0)
    self.assertIn("version mismatch", proc.stderr)

  def test_workflows_do_not_use_brew_install_swiftlint(self) -> None:
    for wf in ("swift-lint-format.yml", "design-lint.yml"):
      text = (REPO_ROOT / ".github" / "workflows" / wf).read_text(encoding="utf-8")
      self.assertNotIn("brew install swiftlint", text)
      self.assertIn("scripts/ci/install_swiftlint.sh --print-dir", text)
      self.assertIn('>> "$GITHUB_PATH"', text)


if __name__ == "__main__":
  unittest.main()
