#!/usr/bin/env python3
"""Filter `swift format lint` diagnostics to only lines added/modified in a git diff.

Enables strict `swift format lint` enforcement on modified legacy Swift files
without failing on pre-existing formatting violations on untouched lines.

Uses only the Python 3 standard library so it runs on Linux and macOS runners
without third-party packages.

Usage:
  scripts/filter_swift_format_diff.py --diff-range BASE...HEAD -- File1.swift File2.swift
  scripts/filter_swift_format_diff.py --staged -- File1.swift File2.swift
  scripts/filter_swift_format_diff.py --diff-file diff.patch --diagnostics-file lint.txt
"""

from __future__ import annotations

import argparse
import dataclasses
import pathlib
import re
import subprocess
import sys
from typing import Iterable, Mapping, Sequence


_HUNK_RE = re.compile(r"^@@ -\d+(?:,\d+)? \+(?P<start>\d+)(?:,(?P<count>\d+))? @@")
_DIAGNOSTIC_RE = re.compile(
    r"^(?P<path>.+?):(?P<line>\d+)(?::(?P<col>\d+))?:\s*(?P<severity>warning|error|note):\s*(?P<message>.*)$"
)
_TOOL_ERROR_PREFIXES = ("error:", "fatal:", "xcrun:")


@dataclasses.dataclass(frozen=True)
class Diagnostic:
    raw_line: str
    file: str
    line: int
    column: int | None
    severity: str
    message: str


@dataclasses.dataclass(frozen=True)
class FilterResult:
    matched: tuple[Diagnostic, ...]
    ignored_count: int
    total_diagnostics: int
    non_diagnostic_lines: tuple[str, ...]

    @property
    def has_failures(self) -> bool:
        return any(diag.severity in ("error", "warning") for diag in self.matched)


def _normalize_path(raw_path: str, repo_root: pathlib.Path | None = None) -> str:
    cleaned = raw_path.strip()
    if repo_root is not None:
        try:
            candidate = pathlib.Path(cleaned)
            if candidate.is_absolute():
                resolved_root = repo_root.resolve()
                resolved_candidate = candidate.resolve()
                if resolved_candidate.is_relative_to(resolved_root):
                    cleaned = resolved_candidate.relative_to(resolved_root).as_posix()
        except OSError:
            pass
    cleaned = cleaned.replace("\\", "/")
    while cleaned.startswith("./"):
        cleaned = cleaned[2:]
    return cleaned


def _unquote_git_path(raw_path: str) -> str:
    """Decode a git diff header path, stripping optional C-style quotes."""
    path = raw_path.strip()
    if len(path) >= 2 and path[0] == '"' and path[-1] == '"':
        inner = path[1:-1]
        # Decode standard C escapes emitted by git when core.quotepath is true.
        result: list[str] = []
        i = 0
        while i < len(inner):
            ch = inner[i]
            if ch == "\\" and i + 1 < len(inner):
                nxt = inner[i + 1]
                escapes = {
                    '"': '"',
                    "\\": "\\",
                    "t": "\t",
                    "n": "\n",
                    "r": "\r",
                }
                if nxt in escapes:
                    result.append(escapes[nxt])
                    i += 2
                    continue
            result.append(ch)
            i += 1
        path = "".join(result)
    return path


def parse_changed_lines(
    diff_text: str,
    repo_root: pathlib.Path | None = None,
) -> dict[str, set[int]]:
    """Parse unified diff output (`git diff -U0`) into `{file: {line_numbers}}`.

    Only lines added or modified in the new file (`+start,count` with `count > 0`)
    are recorded. Pure deletion hunks (`+start,0`) and deleted files (`+++ /dev/null`)
    contribute no lines.
    """
    changed: dict[str, set[int]] = {}
    current_file: str | None = None

    for raw_line in diff_text.splitlines():
        if raw_line.startswith("+++ "):
            header_path = _unquote_git_path(raw_line[4:])
            if header_path == "/dev/null":
                current_file = None
                continue
            if header_path.startswith("b/"):
                header_path = header_path[2:]
            current_file = _normalize_path(header_path, repo_root=repo_root)
            changed.setdefault(current_file, set())
            continue

        if raw_line.startswith("--- ") or raw_line.startswith("diff --git "):
            continue

        if current_file is None:
            continue

        match = _HUNK_RE.match(raw_line)
        if not match:
            continue

        start = int(match.group("start"))
        count_str = match.group("count")
        count = 1 if count_str is None else int(count_str)
        if count <= 0:
            continue

        changed[current_file].update(range(start, start + count))

    return {path: lines for path, lines in changed.items() if lines}


def parse_diagnostic(
    line: str,
    repo_root: pathlib.Path | None = None,
) -> Diagnostic | None:
    """Parse a single `swift format lint` diagnostic line."""
    stripped = line.rstrip("\r\n")
    match = _DIAGNOSTIC_RE.match(stripped)
    if not match:
        return None

    file_path = _normalize_path(match.group("path"), repo_root=repo_root)
    line_no = int(match.group("line"))
    col_str = match.group("col")
    col_no = int(col_str) if col_str is not None else None
    severity = match.group("severity")
    message = match.group("message")

    return Diagnostic(
        raw_line=stripped,
        file=file_path,
        line=line_no,
        column=col_no,
        severity=severity,
        message=message,
    )


def filter_diagnostics(
    lines: Iterable[str],
    changed_lines: Mapping[str, set[int]],
    repo_root: pathlib.Path | None = None,
) -> FilterResult:
    """Filter diagnostic lines to only those landing on changed lines."""
    matched: list[Diagnostic] = []
    non_diagnostic: list[str] = []
    total_diagnostics = 0
    ignored_count = 0

    for raw_line in lines:
        stripped = raw_line.rstrip("\r\n")
        if not stripped:
            continue
        diag = parse_diagnostic(stripped, repo_root=repo_root)
        if diag is None:
            non_diagnostic.append(stripped)
            continue

        total_diagnostics += 1
        file_changed = changed_lines.get(diag.file)
        if file_changed and diag.line in file_changed:
            matched.append(diag)
        else:
            ignored_count += 1

    return FilterResult(
        matched=tuple(matched),
        ignored_count=ignored_count,
        total_diagnostics=total_diagnostics,
        non_diagnostic_lines=tuple(non_diagnostic),
    )


def _has_tool_error(non_diagnostic_lines: Sequence[str]) -> bool:
    for line in non_diagnostic_lines:
        lower = line.lstrip().lower()
        if any(lower.startswith(prefix) for prefix in _TOOL_ERROR_PREFIXES):
            return True
    return False


def _run_git_diff(
    diff_range: str | None,
    files: Sequence[str],
    repo_root: pathlib.Path,
    *,
    staged: bool = False,
) -> str:
    cmd = ["git", "-c", "core.quotepath=false", "diff"]
    if staged:
        cmd.append("--cached")
    cmd.append("-U0")
    if diff_range is not None:
        cmd.append(diff_range)
    if files:
        cmd.extend(["--", *files])
    proc = subprocess.run(
        cmd,
        cwd=repo_root,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        label = "--cached" if staged else (diff_range or "")
        raise RuntimeError(f"git diff failed ({label}): {detail}")
    return proc.stdout


def _run_swift_format_lint(
    configuration: str,
    files: Sequence[str],
    repo_root: pathlib.Path,
    lint_cmd: Sequence[str] | None = None,
) -> tuple[int, str]:
    if lint_cmd:
        cmd = [*lint_cmd, *files]
    else:
        cmd = [
            "xcrun",
            "swift",
            "format",
            "lint",
            "--strict",
            "--configuration",
            configuration,
            *files,
        ]
    try:
        proc = subprocess.run(
            cmd,
            cwd=repo_root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
        )
    except OSError as exc:
        raise RuntimeError(f"Failed to execute swift format lint ({cmd[0]}): {exc}") from exc
    return proc.returncode, proc.stdout


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Run or filter `swift format lint` diagnostics so only lines added or "
            "modified in a git diff fail the check."
        )
    )
    diff_group = parser.add_mutually_exclusive_group(required=True)
    diff_group.add_argument(
        "--diff-range",
        help="Git diff range passed to `git diff -U0` (e.g. BASE...HEAD or BEFORE..HEAD).",
    )
    diff_group.add_argument(
        "--staged",
        action="store_true",
        help="Read staged changes via `git diff --cached -U0` instead of a commit range.",
    )
    diff_group.add_argument(
        "--diff-file",
        type=pathlib.Path,
        help="Path to a unified diff file (`git diff -U0` output) instead of invoking git.",
    )
    parser.add_argument(
        "--diagnostics-file",
        type=pathlib.Path,
        default=None,
        help=(
            "Optional path to pre-captured `swift format lint` output (or '-' for stdin). "
            "When omitted, invokes `xcrun swift format lint --strict` on the provided files."
        ),
    )
    parser.add_argument(
        "--configuration",
        default=".swift-format",
        help="Path to `.swift-format` configuration file (default: .swift-format).",
    )
    parser.add_argument(
        "--repo-root",
        type=pathlib.Path,
        default=None,
        help="Repository root used to normalize absolute paths (default: current directory).",
    )
    parser.add_argument(
        "files",
        nargs="*",
        help="Modified Swift files to lint when invoking `swift format lint`.",
    )
    return parser


def main(
    argv: Sequence[str] | None = None,
    *,
    lint_cmd: Sequence[str] | None = None,
) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    repo_root = (args.repo_root if args.repo_root is not None else pathlib.Path.cwd()).resolve()

    if (args.diff_range is not None or args.staged) and not args.files and args.diagnostics_file is None:
        print("No modified Swift files to format-check.")
        return 0

    try:
        if args.diff_file is not None:
            diff_text = args.diff_file.read_text(encoding="utf-8")
        elif args.staged:
            diff_text = _run_git_diff(None, args.files, repo_root=repo_root, staged=True)
        else:
            diff_text = _run_git_diff(args.diff_range, args.files, repo_root=repo_root)
    except (OSError, RuntimeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    changed_lines = parse_changed_lines(diff_text, repo_root=repo_root)

    if args.diagnostics_file is not None:
        try:
            if str(args.diagnostics_file) == "-":
                lint_output = sys.stdin.read()
            else:
                lint_output = args.diagnostics_file.read_text(encoding="utf-8")
        except OSError as exc:
            print(f"ERROR: Failed to read diagnostics file '{args.diagnostics_file}': {exc}", file=sys.stderr)
            return 2
        lint_returncode = 0
    else:
        if not changed_lines:
            print("No added or modified lines in modified Swift file(s); skipping swift format lint.")
            return 0
        files_to_lint = [
            f for f in args.files if _normalize_path(f, repo_root=repo_root) in changed_lines
        ]
        if not files_to_lint:
            print("No added or modified lines in modified Swift file(s); skipping swift format lint.")
            return 0
        try:
            lint_returncode, lint_output = _run_swift_format_lint(
                configuration=args.configuration,
                files=files_to_lint,
                repo_root=repo_root,
                lint_cmd=lint_cmd,
            )
        except RuntimeError as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 2

    result = filter_diagnostics(
        lint_output.splitlines(),
        changed_lines=changed_lines,
        repo_root=repo_root,
    )

    if lint_returncode != 0 and (
        result.total_diagnostics == 0 or _has_tool_error(result.non_diagnostic_lines)
    ):
        print(
            f"ERROR: swift format lint failed with exit code {lint_returncode}:",
            file=sys.stderr,
        )
        if lint_output.strip():
            print(lint_output.rstrip(), file=sys.stderr)
        return 2

    if result.has_failures:
        print(
            f"swift format lint failed: {len(result.matched)} diagnostic(s) on changed lines "
            f"({result.ignored_count} pre-existing diagnostic(s) on untouched lines ignored):",
            file=sys.stderr,
        )
        for diag in result.matched:
            print(diag.raw_line, file=sys.stderr)
        return 1

    print(
        f"swift format lint passed on changed lines "
        f"({result.ignored_count} pre-existing diagnostic(s) on untouched lines ignored)."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
