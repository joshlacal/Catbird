#!/usr/bin/env python3
"""Enforce GitHub Actions workflow security and reliability guardrails.

Checks every workflow file under .github/workflows/ (or explicit FILE arguments)
and fails if any of the following guardrails are violated:

  1. Every external `uses:` reference (step-level or reusable workflow) must pin
     to a full 40-character lowercase hexadecimal commit SHA.
  2. Every workflow must declare top-level `concurrency`.
  3. Every job must declare explicit `permissions` (either on the job or at the
     workflow top level).
  4. Every non-reusable job must declare a positive integer `timeout-minutes`.
  5. Every `actions/checkout` step must set `with.persist-credentials: false`.
  6. Every job whose steps invoke `xcodebuild` must call
     `./Catbird/.github/actions/setup-xcode-workspace` and must not directly
     invoke `xcodebuild -downloadComponent MetalToolchain` or
     `xcodebuild -resolvePackageDependencies`.
  7. No `run:` block may pass `-skipMacroValidation`.
  8. No `run:` block may interpolate untrusted GitHub contexts (such as
     `github.ref_name`, `github.head_ref`, `github.base_ref`, or PR/issue/commit
     titles/bodies/messages) directly via `${{ ... }}`; pass them through `env:`.
  9. Every job-level `if:` condition that uses `always()` must also guard
     against cancellation with `!cancelled()`.

Uses only the Python 3 standard library so it runs without third-party packages
on GitHub-hosted Linux runners and local developer machines.

Usage: scripts/check_workflow_guardrails.py [FILE ...]
"""

from __future__ import annotations

import dataclasses
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

SHA_PIN_RE = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")
DOCKER_DIGEST_RE = re.compile(r"^docker://.+@sha256:[0-9a-f]{64}$")
BLOCK_SCALAR_RE = re.compile(r"^[|>][0-9+-]*$")
KEY_VALUE_RE = re.compile(
    r"""^(?P<key>'[^']*'|"[^"]*"|[A-Za-z0-9_.-]+)\s*:(?:\s+(?P<val>.*))?$"""
)
GITHUB_EXPR_RE = re.compile(r"\$\{\{(.*?)\}\}")
UNTRUSTED_RUN_CONTEXT_RE = re.compile(
    r"\b("
    r"github\.ref_name"
    r"|github\.head_ref"
    r"|github\.base_ref"
    r"|github\.event\.pull_request\.(?:title|body|head\.(?:ref|label))"
    r"|github\.event\.issue\.(?:title|body)"
    r"|github\.event\.comment\.body"
    r"|github\.event\.review\.body"
    r"|github\.event\.head_commit\.message"
    r"|github\.event\.commits"
    r")\b"
)
SKIP_MACRO_VALIDATION_RE = re.compile(r"(?:^|[\s'\"=])-skipMacroValidation(?=$|[\s'\"\\])")
SETUP_XCODE_WORKSPACE_ACTION = "./Catbird/.github/actions/setup-xcode-workspace"
XCODEBUILD_CMD_RE = re.compile(
    r"""(?:^|[;&|(`]|(?:\b(?:then|do|else|elif|if)\s+)|(?:!\s+)|(?:\b[A-Za-z_][A-Za-z0-9_]*=\S+\s+))\s*(?:[^\s;&|(`]*/)?xcodebuild(?:\s|$)"""
)
XCODEBUILD_TEST_WITHOUT_BUILDING_RE = re.compile(
    r"""\bxcodebuild\b[^\n]*\btest-without-building\b"""
)
DIRECT_METAL_TOOLCHAIN_RE = re.compile(
    r"""\bxcodebuild\b[^\n]*-downloadComponent\s+MetalToolchain\b"""
)
DIRECT_RESOLVE_PACKAGES_RE = re.compile(
    r"""\bxcodebuild\b[^\n]*-resolvePackageDependencies\b"""
)
ALWAYS_CALL_RE = re.compile(r"\balways\s*\(\s*\)", re.IGNORECASE)
NOT_CANCELLED_CALL_RE = re.compile(r"!\s*\(?\s*cancelled\s*\(\s*\)\s*\)?", re.IGNORECASE)


@dataclasses.dataclass
class Step:
    line: int
    uses: tuple[str, int] | None = None
    persist_credentials: str | None = None
    run_lines: list[tuple[int, str]] = dataclasses.field(default_factory=list)


@dataclasses.dataclass
class Job:
    name: str
    line: int
    has_permissions: bool = False
    has_timeout: bool = False
    timeout_value: str | None = None
    timeout_line: int | None = None
    if_expr: str | None = None
    if_line: int | None = None
    uses: tuple[str, int] | None = None
    steps: list[Step] = dataclasses.field(default_factory=list)


@dataclasses.dataclass
class Workflow:
    path: pathlib.Path
    has_concurrency: bool = False
    has_top_level_permissions: bool = False
    jobs: list[Job] = dataclasses.field(default_factory=list)


def strip_comment(line: str) -> str:
    """Remove trailing YAML comments outside single/double quotes."""
    in_single = False
    in_double = False
    escaped = False
    for idx, ch in enumerate(line):
        if in_double:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_double = False
        elif in_single:
            if ch == "'":
                in_single = False
        else:
            if ch == "'":
                in_single = True
            elif ch == '"':
                in_double = True
            elif ch == "#" and (idx == 0 or line[idx - 1].isspace()):
                return line[:idx].rstrip()
    return line.rstrip()


def unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        return value[1:-1]
    return value


def parse_flow_mapping(text: str) -> dict[str, str]:
    """Parse a simple single-line YAML flow mapping like `{ a: b, c: d }`."""
    inner = text.strip()
    if not (inner.startswith("{") and inner.endswith("}")):
        return {}
    inner = inner[1:-1].strip()
    if not inner:
        return {}
    result: dict[str, str] = {}
    for item in inner.split(","):
        if ":" not in item:
            continue
        k, v = item.split(":", 1)
        result[unquote(k)] = unquote(v)
    return result


def parse_workflow(path: pathlib.Path) -> Workflow:
    """Parse the workflow fields needed for guardrail checks."""
    wf = Workflow(path=path)
    lines = path.read_text(encoding="utf-8").splitlines()

    block_scalar_parent_indent: int | None = None
    capturing_step_run = False
    capturing_job_if = False
    in_job_if_plain = False
    in_jobs = False
    job_indent: int | None = None
    current_job: Job | None = None
    job_prop_indent: int | None = None
    in_steps = False
    step_dash_indent: int | None = None
    current_step: Step | None = None
    in_step_with = False
    step_with_indent: int | None = None

    def process_step_kv(key: str, val: str, lineno: int, key_indent: int) -> None:
        nonlocal in_step_with, step_with_indent, block_scalar_parent_indent, capturing_step_run
        assert current_step is not None
        if key == "uses":
            current_step.uses = (unquote(val), lineno)
            in_step_with = False
        elif key == "run":
            in_step_with = False
            if BLOCK_SCALAR_RE.match(val):
                block_scalar_parent_indent = key_indent
                capturing_step_run = True
            elif val:
                current_step.run_lines.append((lineno, unquote(val)))
        elif key == "with":
            if val.startswith("{"):
                flow = parse_flow_mapping(val)
                if "persist-credentials" in flow:
                    current_step.persist_credentials = flow["persist-credentials"]
                in_step_with = False
            else:
                in_step_with = True
                step_with_indent = key_indent
        else:
            in_step_with = False
            if BLOCK_SCALAR_RE.match(val):
                block_scalar_parent_indent = key_indent
                capturing_step_run = False

    for lineno, raw_line in enumerate(lines, start=1):
        stripped_raw = raw_line.strip()
        if not stripped_raw:
            continue

        indent = len(raw_line) - len(raw_line.lstrip(" "))

        if block_scalar_parent_indent is not None:
            if indent > block_scalar_parent_indent:
                if capturing_step_run and current_step is not None:
                    current_step.run_lines.append((lineno, raw_line[indent:]))
                elif capturing_job_if and current_job is not None:
                    part = raw_line[indent:].strip()
                    if part:
                        current_job.if_expr = (
                            f"{current_job.if_expr} {part}"
                            if current_job.if_expr
                            else part
                        )
                continue
            block_scalar_parent_indent = None
            capturing_step_run = False
            capturing_job_if = False

        cleaned = strip_comment(raw_line)
        if not cleaned.strip():
            continue

        content = cleaned[indent:]

        if indent == 0:
            in_jobs = False
            job_indent = None
            current_job = None
            job_prop_indent = None
            in_job_if_plain = False
            in_steps = False
            step_dash_indent = None
            current_step = None
            in_step_with = False
            step_with_indent = None

            m = KEY_VALUE_RE.match(content)
            if not m:
                continue
            key = unquote(m.group("key"))
            val = (m.group("val") or "").strip()
            if BLOCK_SCALAR_RE.match(val):
                block_scalar_parent_indent = indent
                continue
            if key == "concurrency":
                wf.has_concurrency = True
            elif key == "permissions":
                wf.has_top_level_permissions = True
            elif key == "jobs":
                in_jobs = True
            continue

        if not in_jobs:
            m = KEY_VALUE_RE.match(content)
            if m and BLOCK_SCALAR_RE.match((m.group("val") or "").strip()):
                block_scalar_parent_indent = indent
            continue

        # Inside top-level `jobs:`
        if job_indent is None:
            job_indent = indent

        if indent == job_indent:
            in_steps = False
            step_dash_indent = None
            current_step = None
            in_step_with = False
            step_with_indent = None
            job_prop_indent = None
            in_job_if_plain = False

            m = KEY_VALUE_RE.match(content)
            if m:
                job_name = unquote(m.group("key"))
                current_job = Job(name=job_name, line=lineno)
                wf.jobs.append(current_job)
            continue

        if current_job is None or indent < job_indent:
            continue

        # Inside a specific job
        if job_prop_indent is None:
            job_prop_indent = indent

        if indent == job_prop_indent:
            in_steps = False
            step_dash_indent = None
            current_step = None
            in_step_with = False
            step_with_indent = None
            in_job_if_plain = False

            m = KEY_VALUE_RE.match(content)
            if not m:
                continue
            key = unquote(m.group("key"))
            val = (m.group("val") or "").strip()
            if BLOCK_SCALAR_RE.match(val):
                block_scalar_parent_indent = indent
                capturing_step_run = False
                if key == "if":
                    current_job.if_line = lineno
                    current_job.if_expr = ""
                    capturing_job_if = True
                continue
            if key == "permissions":
                current_job.has_permissions = True
            elif key == "timeout-minutes":
                current_job.has_timeout = True
                current_job.timeout_value = unquote(val)
                current_job.timeout_line = lineno
            elif key == "if":
                current_job.if_line = lineno
                current_job.if_expr = unquote(val)
                in_job_if_plain = True
            elif key == "uses":
                current_job.uses = (unquote(val), lineno)
            elif key == "steps":
                in_steps = True
            continue

        if not in_steps:
            if in_job_if_plain and current_job is not None:
                part = content.strip()
                if part:
                    current_job.if_expr = (
                        f"{current_job.if_expr} {part}"
                        if current_job.if_expr
                        else part
                    )
                continue
            m = KEY_VALUE_RE.match(content)
            if m and BLOCK_SCALAR_RE.match((m.group("val") or "").strip()):
                block_scalar_parent_indent = indent
            continue

        # Inside `steps:`
        if step_dash_indent is None and content.startswith("-"):
            step_dash_indent = indent

        if step_dash_indent is not None and indent == step_dash_indent and content.startswith("-"):
            in_step_with = False
            step_with_indent = None
            current_step = Step(line=lineno)
            current_job.steps.append(current_step)

            after_dash = content[1:]
            if after_dash.strip():
                leading_spaces = len(after_dash) - len(after_dash.lstrip(" "))
                inline_indent = indent + 1 + leading_spaces
                m = KEY_VALUE_RE.match(after_dash.strip())
                if m:
                    key = unquote(m.group("key"))
                    val = (m.group("val") or "").strip()
                    process_step_kv(key, val, lineno, inline_indent)
            continue

        if current_step is None:
            continue

        if in_step_with and step_with_indent is not None and indent > step_with_indent:
            m = KEY_VALUE_RE.match(content)
            if m:
                key = unquote(m.group("key"))
                val = (m.group("val") or "").strip()
                if BLOCK_SCALAR_RE.match(val):
                    block_scalar_parent_indent = indent
                elif key == "persist-credentials":
                    current_step.persist_credentials = unquote(val)
            continue

        if in_step_with and step_with_indent is not None and indent <= step_with_indent:
            in_step_with = False
            step_with_indent = None

        if step_dash_indent is not None and indent > step_dash_indent:
            m = KEY_VALUE_RE.match(content)
            if m:
                key = unquote(m.group("key"))
                val = (m.group("val") or "").strip()
                process_step_kv(key, val, lineno, indent)

    return wf


def iter_shell_commands(run_lines: list[tuple[int, str]]) -> list[tuple[int, str]]:
    """Collapse backslash-continued shell lines into logical commands."""
    commands: list[tuple[int, str]] = []
    start_line: int | None = None
    parts: list[str] = []

    for lineno, raw in run_lines:
        stripped = raw.strip()
        if not stripped:
            continue
        if not parts and stripped.startswith("#"):
            continue
        if start_line is None:
            start_line = lineno
        if stripped.endswith("\\") and not stripped.endswith("\\\\"):
            parts.append(stripped[:-1].rstrip())
        else:
            parts.append(stripped)
            commands.append((start_line, " ".join(p for p in parts if p)))
            start_line = None
            parts = []

    if parts and start_line is not None:
        commands.append((start_line, " ".join(p for p in parts if p)))

    return commands


def validate_uses(shown: pathlib.Path, uses_ref: str, lineno: int) -> str | None:
    if uses_ref.startswith("./"):
        return None
    if uses_ref.startswith("docker://"):
        if DOCKER_DIGEST_RE.match(uses_ref):
            return None
        return (
            f"::error file={shown},line={lineno}::Container action '{uses_ref}' "
            "must pin to an immutable sha256 digest."
        )
    if SHA_PIN_RE.match(uses_ref):
        return None
    return (
        f"::error file={shown},line={lineno}::External action '{uses_ref}' "
        "must pin to a full 40-character commit SHA (with version comment)."
    )


def check_workflow(path: pathlib.Path, root: pathlib.Path = ROOT) -> list[str]:
    wf = parse_workflow(path)
    shown = path.relative_to(root) if path.is_relative_to(root) else path
    errors: list[str] = []

    if not wf.has_concurrency:
        errors.append(
            f"::error file={shown},line=1::Workflow is missing top-level 'concurrency'."
        )

    if not wf.jobs:
        errors.append(
            f"::error file={shown},line=1::Workflow defines no jobs."
        )
        return errors

    for job in wf.jobs:
        if job.uses is not None:
            err = validate_uses(shown, job.uses[0], job.uses[1])
            if err:
                errors.append(err)

        if job.if_expr is not None and ALWAYS_CALL_RE.search(job.if_expr):
            if not NOT_CANCELLED_CALL_RE.search(job.if_expr):
                errors.append(
                    f"::error file={shown},line={job.if_line or job.line}::Job '{job.name}' "
                    "uses 'always()' in its 'if:' condition without '!cancelled()'."
                )

        if not (job.has_permissions or wf.has_top_level_permissions):
            errors.append(
                f"::error file={shown},line={job.line}::Job '{job.name}' is missing "
                "explicit 'permissions' (declare on the job or at workflow top level)."
            )

        if job.uses is None:
            if not job.has_timeout:
                errors.append(
                    f"::error file={shown},line={job.line}::Job '{job.name}' is missing "
                    "'timeout-minutes'."
                )
            else:
                try:
                    minutes = int(job.timeout_value or "")
                except ValueError:
                    minutes = 0
                if minutes <= 0:
                    errors.append(
                        f"::error file={shown},line={job.timeout_line or job.line}::"
                        f"Job '{job.name}' must set 'timeout-minutes' to a positive integer "
                        f"(got '{job.timeout_value}')."
                    )

        uses_setup_xcode = False
        first_xcodebuild_line: int | None = None

        for step in job.steps:
            if step.uses is not None:
                uses_ref, uses_line = step.uses
                err = validate_uses(shown, uses_ref, uses_line)
                if err:
                    errors.append(err)
                if uses_ref == "actions/checkout" or uses_ref.startswith("actions/checkout@"):
                    if (step.persist_credentials or "").lower() != "false":
                        errors.append(
                            f"::error file={shown},line={uses_line}::actions/checkout step in job "
                            f"'{job.name}' must set 'with.persist-credentials: false'."
                        )
                if uses_ref == SETUP_XCODE_WORKSPACE_ACTION:
                    uses_setup_xcode = True

            for run_lineno, run_line in step.run_lines:
                # GitHub Actions substitutes `${{ ... }}` before bash parses comments,
                # so inspect every line in the run block for untrusted expressions.
                for expr_match in GITHUB_EXPR_RE.finditer(run_line):
                    expr_body = expr_match.group(1)
                    for ctx_match in UNTRUSTED_RUN_CONTEXT_RE.finditer(expr_body):
                        errors.append(
                            f"::error file={shown},line={run_lineno}::Step in job '{job.name}' "
                            f"interpolates untrusted GitHub context '{ctx_match.group(1)}' "
                            "directly inside a 'run:' block. Pass it via step 'env:' instead."
                        )

                stripped_run = run_line.lstrip()
                if not stripped_run.startswith("#") and SKIP_MACRO_VALIDATION_RE.search(run_line):
                    errors.append(
                        f"::error file={shown},line={run_lineno}::Step in job '{job.name}' "
                        "passes '-skipMacroValidation'. Trust approved macros via "
                        "ci_scripts/macros.json instead."
                    )

            for cmd_line, cmd in iter_shell_commands(step.run_lines):
                if XCODEBUILD_CMD_RE.search(cmd):
                    if first_xcodebuild_line is None and not XCODEBUILD_TEST_WITHOUT_BUILDING_RE.search(cmd):
                        first_xcodebuild_line = cmd_line
                    if DIRECT_METAL_TOOLCHAIN_RE.search(cmd):
                        errors.append(
                            f"::error file={shown},line={cmd_line}::Job '{job.name}' must not "
                            "directly invoke 'xcodebuild -downloadComponent MetalToolchain' "
                            f"(use '{SETUP_XCODE_WORKSPACE_ACTION}')."
                        )
                    if DIRECT_RESOLVE_PACKAGES_RE.search(cmd):
                        errors.append(
                            f"::error file={shown},line={cmd_line}::Job '{job.name}' must not "
                            "directly invoke 'xcodebuild -resolvePackageDependencies' "
                            f"(use '{SETUP_XCODE_WORKSPACE_ACTION}')."
                        )

        if first_xcodebuild_line is not None and not uses_setup_xcode:
            errors.append(
                f"::error file={shown},line={first_xcodebuild_line}::Job '{job.name}' invokes "
                f"'xcodebuild' without calling '{SETUP_XCODE_WORKSPACE_ACTION}'."
            )

    return errors


def default_files(root: pathlib.Path = ROOT) -> list[pathlib.Path]:
    workflows_dir = root / ".github" / "workflows"
    files = list(workflows_dir.glob("*.yml")) + list(workflows_dir.glob("*.yaml"))
    return sorted(files)


def main(argv: list[str]) -> int:
    files = [pathlib.Path(arg).resolve() for arg in argv] if argv else default_files()
    if not files:
        print("::error::No workflow files found to check.")
        return 1

    all_errors: list[str] = []
    for path in files:
        all_errors.extend(check_workflow(path))

    for err in all_errors:
        print(err)

    if all_errors:
        print(
            f"Workflow guardrail check failed with {len(all_errors)} violation(s) "
            f"across {len(files)} file(s).",
            file=sys.stderr,
        )
        return 1

    print(f"All workflow guardrails passed across {len(files)} workflow file(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
