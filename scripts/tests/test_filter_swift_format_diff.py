"""Unit tests for `scripts/filter_swift_format_diff.py`."""

from __future__ import annotations

import contextlib
import io
import pathlib
import sys
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import filter_swift_format_diff as diff_filter  # noqa: E402


class ParseChangedLinesTests(unittest.TestCase):
    def test_parses_single_line_and_multi_line_hunks_and_skips_pure_deletions(self) -> None:
        diff_text = "\n".join(
            [
                "diff --git a/Catbird/App/CatbirdApp.swift b/Catbird/App/CatbirdApp.swift",
                "index 1111111..2222222 100644",
                "--- a/Catbird/App/CatbirdApp.swift",
                "+++ b/Catbird/App/CatbirdApp.swift",
                "@@ -10 +10 @@",
                "-let old = 1",
                "+let new = 1",
                "@@ -20,3 +20,0 @@",
                "-removed1",
                "-removed2",
                "-removed3",
                "@@ -40,0 +37,3 @@",
                "+let a = 1",
                "+let b = 2",
                "+let c = 3",
            ]
        )

        changed = diff_filter.parse_changed_lines(diff_text)
        self.assertEqual(changed, {"Catbird/App/CatbirdApp.swift": {10, 37, 38, 39}})

    def test_skips_deleted_files_and_handles_multiple_files_and_quoted_paths(self) -> None:
        diff_text = "\n".join(
            [
                "diff --git a/Catbird/Deleted.swift b/Catbird/Deleted.swift",
                "deleted file mode 100644",
                "--- a/Catbird/Deleted.swift",
                "+++ /dev/null",
                "@@ -1,5 +0,0 @@",
                "-let gone = true",
                'diff --git "a/Catbird/My File.swift" "b/Catbird/My File.swift"',
                '--- "a/Catbird/My File.swift"',
                '+++ "b/Catbird/My File.swift"',
                "@@ -5,0 +6,2 @@",
                "+let x = 1",
                "+let y = 2",
                "diff --git a/Catbird/OnlyDeletion.swift b/Catbird/OnlyDeletion.swift",
                "--- a/Catbird/OnlyDeletion.swift",
                "+++ b/Catbird/OnlyDeletion.swift",
                "@@ -12,2 +11,0 @@",
                "-let a = 1",
                "-let b = 2",
            ]
        )

        changed = diff_filter.parse_changed_lines(diff_text)
        self.assertEqual(changed, {"Catbird/My File.swift": {6, 7}})


class FilterDiagnosticsTests(unittest.TestCase):
    def test_filters_untouched_lines_and_normalizes_absolute_paths(self) -> None:
        repo_root = pathlib.Path("/tmp/example-repo")
        changed_lines = {"Catbird/App/CatbirdApp.swift": {42, 43}}
        diagnostics = [
            "Catbird/App/CatbirdApp.swift:10:5: warning: [Indentation] indent by 2 spaces",
            "/tmp/example-repo/Catbird/App/CatbirdApp.swift:42:5: warning: [Indentation] indent by 2 spaces",
            "./Catbird/App/CatbirdApp.swift:43:12: error: [DoNotUseSemicolons] remove ';'",
            "Catbird/App/Other.swift:42:1: warning: [OrderedImports] sort imports",
        ]

        result = diff_filter.filter_diagnostics(
            diagnostics,
            changed_lines=changed_lines,
            repo_root=repo_root,
        )

        self.assertTrue(result.has_failures)
        self.assertEqual(result.total_diagnostics, 4)
        self.assertEqual(result.ignored_count, 2)
        self.assertEqual([d.line for d in result.matched], [42, 43])
        self.assertEqual(
            [d.file for d in result.matched],
            ["Catbird/App/CatbirdApp.swift", "Catbird/App/CatbirdApp.swift"],
        )

    def test_passes_when_only_untouched_lines_have_diagnostics(self) -> None:
        changed_lines = {"Catbird/App/CatbirdApp.swift": {100}}
        diagnostics = [
            "Catbird/App/CatbirdApp.swift:1:1: warning: [Indentation] indent by 2 spaces",
            "Catbird/App/CatbirdApp.swift:99:1: warning: [Indentation] indent by 2 spaces",
            "Catbird/App/CatbirdApp.swift:101:1: warning: [Indentation] indent by 2 spaces",
        ]

        result = diff_filter.filter_diagnostics(diagnostics, changed_lines=changed_lines)

        self.assertFalse(result.has_failures)
        self.assertEqual(result.total_diagnostics, 3)
        self.assertEqual(result.ignored_count, 3)
        self.assertEqual(result.matched, ())


class CLITests(unittest.TestCase):
    def _run_main(
        self,
        argv: list[str],
        *,
        lint_cmd: list[str] | None = None,
    ) -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = diff_filter.main(argv, lint_cmd=lint_cmd)
        return code, stdout.getvalue(), stderr.getvalue()

    def test_cli_with_diff_file_and_diagnostics_file_passes_on_untouched_lines(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            diff_file = root / "changes.diff"
            diag_file = root / "lint.txt"
            diff_file.write_text(
                "+++ b/Catbird/Foo.swift\n@@ -10,0 +11,2 @@\n+let a = 1\n+let b = 2\n",
                encoding="utf-8",
            )
            diag_file.write_text(
                "Catbird/Foo.swift:5:1: warning: [Indentation] indent by 2 spaces\n",
                encoding="utf-8",
            )

            code, out, err = self._run_main(
                [
                    "--diff-file",
                    str(diff_file),
                    "--diagnostics-file",
                    str(diag_file),
                    "--repo-root",
                    str(root),
                ]
            )

        self.assertEqual(code, 0, msg=err)
        self.assertIn("1 pre-existing diagnostic(s) on untouched lines ignored", out)
        self.assertEqual(err, "")

    def test_cli_fails_when_diagnostic_is_on_changed_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            diff_file = root / "changes.diff"
            diag_file = root / "lint.txt"
            diff_file.write_text(
                "+++ b/Catbird/Foo.swift\n@@ -10,0 +11,2 @@\n+let a = 1\n+let b = 2\n",
                encoding="utf-8",
            )
            diag_file.write_text(
                "\n".join(
                    [
                        "Catbird/Foo.swift:5:1: warning: [Indentation] indent by 2 spaces",
                        "Catbird/Foo.swift:12:5: warning: [DoNotUseSemicolons] remove ';'",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )

            code, _, err = self._run_main(
                [
                    "--diff-file",
                    str(diff_file),
                    "--diagnostics-file",
                    str(diag_file),
                    "--repo-root",
                    str(root),
                ]
            )

        self.assertEqual(code, 1)
        self.assertIn("1 diagnostic(s) on changed lines", err)
        self.assertIn("Catbird/Foo.swift:12:5: warning: [DoNotUseSemicolons]", err)
        self.assertNotIn("Catbird/Foo.swift:5:1", err)

    def test_cli_invokes_lint_cmd_and_ignores_nonzero_exit_for_untouched_lines(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            diff_file = root / "changes.diff"
            diff_file.write_text(
                "+++ b/Catbird/Foo.swift\n@@ -10,0 +11 @@\n+let a = 1\n",
                encoding="utf-8",
            )

            mock_lint = [
                sys.executable,
                "-c",
                (
                    "import sys; "
                    "print('Catbird/Foo.swift:3:1: warning: [Indentation] indent by 2 spaces', file=sys.stderr); "
                    "sys.exit(1)"
                ),
            ]
            code, out, err = self._run_main(
                [
                    "--diff-file",
                    str(diff_file),
                    "--repo-root",
                    str(root),
                    "--",
                    "Catbird/Foo.swift",
                ],
                lint_cmd=mock_lint,
            )

        self.assertEqual(code, 0, msg=err)
        self.assertIn("passed on changed lines", out)

    def test_cli_propagates_tool_error_when_lint_cmd_fails_without_diagnostics(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            diff_file = root / "changes.diff"
            diff_file.write_text(
                "+++ b/Catbird/Foo.swift\n@@ -10,0 +11 @@\n+let a = 1\n",
                encoding="utf-8",
            )

            mock_lint = [
                sys.executable,
                "-c",
                "import sys; print('error: invalid configuration file', file=sys.stderr); sys.exit(1)",
            ]
            code, _, err = self._run_main(
                [
                    "--diff-file",
                    str(diff_file),
                    "--repo-root",
                    str(root),
                    "--",
                    "Catbird/Foo.swift",
                ],
                lint_cmd=mock_lint,
            )

        self.assertEqual(code, 2)
        self.assertIn("invalid configuration file", err)

    def test_cli_skips_lint_cmd_when_diff_has_only_deletions(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            diff_file = root / "changes.diff"
            diff_file.write_text(
                "+++ b/Catbird/Foo.swift\n@@ -10,2 +9,0 @@\n-let a = 1\n-let b = 2\n",
                encoding="utf-8",
            )

            failing_cmd = [sys.executable, "-c", "import sys; sys.exit(99)"]
            code, out, err = self._run_main(
                [
                    "--diff-file",
                    str(diff_file),
                    "--repo-root",
                    str(root),
                    "--",
                    "Catbird/Foo.swift",
                ],
                lint_cmd=failing_cmd,
            )

        self.assertEqual(code, 0, msg=err)
        self.assertIn("skipping swift format lint", out)

    def _init_git_repo(self, root: pathlib.Path) -> None:
        import subprocess

        for cmd in (
            ["git", "init"],
            ["git", "config", "user.email", "test@example.com"],
            ["git", "config", "user.name", "Test User"],
        ):
            subprocess.run(cmd, cwd=root, check=True, capture_output=True)

    def test_cli_staged_mode_passes_on_untouched_legacy_violations_and_fails_on_changed_line(
        self,
    ) -> None:
        import subprocess

        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            self._init_git_repo(root)
            swift_file = root / "Catbird" / "Legacy.swift"
            swift_file.parent.mkdir(parents=True)
            swift_file.write_text(
                "import Foundation\n    let legacyIndent = 1\nlet keep = 2\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "add", "Catbird/Legacy.swift"], cwd=root, check=True)
            subprocess.run(["git", "commit", "-m", "init"], cwd=root, check=True, capture_output=True)

            # Edit line 3 (clean) while line 2 has a pre-existing violation.
            swift_file.write_text(
                "import Foundation\n    let legacyIndent = 1\nlet updated = 3\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "add", "Catbird/Legacy.swift"], cwd=root, check=True)

            mock_lint_untouched = [
                sys.executable,
                "-c",
                (
                    "import sys; "
                    "print('Catbird/Legacy.swift:2:1: warning: [Indentation] indent by 2 spaces', file=sys.stderr); "
                    "sys.exit(1)"
                ),
            ]
            code, out, err = self._run_main(
                [
                    "--staged",
                    "--repo-root",
                    str(root),
                    "--",
                    "Catbird/Legacy.swift",
                ],
                lint_cmd=mock_lint_untouched,
            )
            self.assertEqual(code, 0, msg=err)
            self.assertIn("1 pre-existing diagnostic(s) on untouched lines ignored", out)

            mock_lint_changed = [
                sys.executable,
                "-c",
                (
                    "import sys; "
                    "print('Catbird/Legacy.swift:2:1: warning: [Indentation] indent by 2 spaces', file=sys.stderr); "
                    "print('Catbird/Legacy.swift:3:16: warning: [DoNotUseSemicolons] remove ;', file=sys.stderr); "
                    "sys.exit(1)"
                ),
            ]
            code2, _, err2 = self._run_main(
                [
                    "--staged",
                    "--repo-root",
                    str(root),
                    "--",
                    "Catbird/Legacy.swift",
                ],
                lint_cmd=mock_lint_changed,
            )
            self.assertEqual(code2, 1)
            self.assertIn("Catbird/Legacy.swift:3:16", err2)
            self.assertNotIn("Catbird/Legacy.swift:2:1", err2)

    def test_cli_staged_mode_handles_no_head_commit_and_empty_files(self) -> None:
        import subprocess

        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            self._init_git_repo(root)
            swift_file = root / "Catbird" / "New.swift"
            swift_file.parent.mkdir(parents=True)
            swift_file.write_text("let x = 1\n", encoding="utf-8")
            subprocess.run(["git", "add", "Catbird/New.swift"], cwd=root, check=True)

            # Empty files list returns 0 cleanly.
            code0, out0, err0 = self._run_main(["--staged", "--repo-root", str(root)])
            self.assertEqual(code0, 0, msg=err0)
            self.assertIn("No modified Swift files", out0)

            # With a staged file and no HEAD commit, git diff --cached works cleanly.
            mock_lint_clean = [sys.executable, "-c", "import sys; sys.exit(0)"]
            code1, out1, err1 = self._run_main(
                ["--staged", "--repo-root", str(root), "--", "Catbird/New.swift"],
                lint_cmd=mock_lint_clean,
            )
            self.assertEqual(code1, 0, msg=err1)
            self.assertIn("passed on changed lines", out1)


if __name__ == "__main__":
    unittest.main()
