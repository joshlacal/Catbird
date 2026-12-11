#!/usr/bin/env python3
"""Enforce GitHub Actions security and reliability guardrails.

Checks every workflow file under .github/workflows/ (or explicit FILE arguments):
  1. Top-level `concurrency:` is declared.
  2. Every job declares explicit `permissions:` (at top-level or job-level).
  3. Every job declares `timeout-minutes:`.
  4. Every external `uses:` pins to a 40-character lowercase hex commit SHA.
  5. Every `actions/checkout` step sets `persist-credentials: false`.

Usage: scripts/check_workflow_guardrails.py [FILE ...]
"""

from dataclasses import dataclass, field
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BLOCK_SCALAR_RE = re.compile(r"^[|>](?:[+-]?\d*|\d*[+-]?)$")
PINNED_SHA_RE = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")
KEY_VALUE_RE = re.compile(r"""^(?P<key>'[^']+'|"[^"]+"|[^:\s][^:]*?)\s*:\s*(?P<val>.*)$""")
FLOW_PERSIST_FALSE_RE = re.compile(
    r"""(?:^|[{,\s])['"]?persist-credentials['"]?\s*:\s*['"]?false['"]?(?=\s*[,}])""",
    re.IGNORECASE,
)


@dataclass
class StepInfo:
    line: int
    uses: tuple[int, str] | None = None
    has_persist_credentials_false: bool = False


@dataclass
class JobInfo:
    name: str
    line: int
    has_permissions: bool = False
    has_timeout: bool = False
    uses: tuple[int, str] | None = None
    steps: list[StepInfo] = field(default_factory=list)


def strip_comment(line: str) -> str:
    """Remove YAML comments starting with `#` outside single/double quotes."""
    in_single = False
    in_double = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if in_double and ch == "\\":
            escaped = True
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            if idx == 0 or line[idx - 1].isspace():
                return line[:idx]
    return line


def unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        return value[1:-1]
    return value


def parse_key_value(text: str) -> tuple[str, str] | None:
    match = KEY_VALUE_RE.match(text)
    if not match:
        return None
    return unquote(match.group("key")), match.group("val").strip()


def default_files() -> list[pathlib.Path]:
    workflows_dir = ROOT / ".github" / "workflows"
    if not workflows_dir.is_dir():
        return []
    files = list(workflows_dir.glob("*.yml")) + list(workflows_dir.glob("*.yaml"))
    return sorted(files)


def parse_workflow(text: str) -> tuple[bool, bool, list[JobInfo]]:
    has_top_concurrency = False
    has_top_permissions = False
    jobs: list[JobInfo] = []

    in_jobs = False
    job_indent: int | None = None
    current_job: JobInfo | None = None
    in_steps = False
    steps_indent: int | None = None
    step_list_indent: int | None = None
    current_step: StepInfo | None = None
    in_with = False
    with_indent: int | None = None
    block_scalar_indent: int | None = None

    for lineno, raw_line in enumerate(text.splitlines(), start=1):
        expanded = raw_line.rstrip("\r\n")
        if block_scalar_indent is not None:
            if not expanded.strip():
                continue
            cur_indent = len(expanded) - len(expanded.lstrip(" "))
            if cur_indent > block_scalar_indent:
                continue
            block_scalar_indent = None

        cleaned = strip_comment(expanded).rstrip()
        if not cleaned.strip():
            continue
        stripped = cleaned.lstrip(" ")
        if stripped in ("---", "..."):
            continue
        indent = len(cleaned) - len(stripped)

        if indent == 0:
            in_jobs = False
            job_indent = None
            current_job = None
            in_steps = False
            steps_indent = None
            step_list_indent = None
            current_step = None
            in_with = False
            with_indent = None

            kv = parse_key_value(stripped)
            if kv:
                key, val = kv
                if key == "concurrency":
                    has_top_concurrency = True
                elif key == "permissions":
                    has_top_permissions = True
                elif key == "jobs":
                    in_jobs = True
                if BLOCK_SCALAR_RE.match(val):
                    block_scalar_indent = indent
            continue

        if not in_jobs:
            kv = parse_key_value(stripped.lstrip("- ").strip() if stripped.startswith("- ") else stripped)
            if kv and BLOCK_SCALAR_RE.match(kv[1]):
                block_scalar_indent = indent
            continue

        if job_indent is None:
            job_indent = indent

        if indent == job_indent:
            in_steps = False
            steps_indent = None
            step_list_indent = None
            current_step = None
            in_with = False
            with_indent = None

            kv = parse_key_value(stripped)
            if kv:
                key, val = kv
                current_job = JobInfo(name=key, line=lineno)
                jobs.append(current_job)
                if BLOCK_SCALAR_RE.match(val):
                    block_scalar_indent = indent
            continue

        if current_job is None:
            continue

        if in_steps and steps_indent is not None and indent <= steps_indent:
            in_steps = False
            steps_indent = None
            step_list_indent = None
            current_step = None
            in_with = False
            with_indent = None

        if not in_steps:
            kv = parse_key_value(stripped)
            if kv:
                key, val = kv
                if key == "permissions":
                    current_job.has_permissions = True
                elif key == "timeout-minutes" and val:
                    current_job.has_timeout = True
                elif key == "uses" and val:
                    current_job.uses = (lineno, unquote(val))
                elif key == "steps":
                    in_steps = True
                    steps_indent = indent
                    step_list_indent = None
                    current_step = None
                    in_with = False
                    with_indent = None
                if BLOCK_SCALAR_RE.match(val):
                    block_scalar_indent = indent
            continue

        # Inside steps:
        is_list_item = stripped == "-" or stripped.startswith("- ")
        if is_list_item and (step_list_indent is None or indent == step_list_indent):
            step_list_indent = indent
            current_step = StepInfo(line=lineno)
            current_job.steps.append(current_step)
            in_with = False
            with_indent = None
            remainder = stripped[2:].lstrip(" ") if stripped.startswith("- ") else ""
            if remainder:
                kv = parse_key_value(remainder)
                if kv:
                    key, val = kv
                    if key == "uses" and val:
                        current_step.uses = (lineno, unquote(val))
                    elif key == "with":
                        if val.startswith("{"):
                            if FLOW_PERSIST_FALSE_RE.search(val):
                                current_step.has_persist_credentials_false = True
                        else:
                            in_with = True
                            with_indent = indent + 2
                    if BLOCK_SCALAR_RE.match(val):
                        block_scalar_indent = indent
            continue

        if current_step is None:
            continue

        if in_with and with_indent is not None and indent > with_indent:
            kv = parse_key_value(stripped)
            if kv:
                key, val = kv
                if key == "persist-credentials" and unquote(val).lower() == "false":
                    current_step.has_persist_credentials_false = True
                if BLOCK_SCALAR_RE.match(val):
                    block_scalar_indent = indent
            continue

        in_with = False
        with_indent = None
        kv = parse_key_value(stripped)
        if kv:
            key, val = kv
            if key == "uses" and val:
                current_step.uses = (lineno, unquote(val))
            elif key == "with":
                if val.startswith("{"):
                    if FLOW_PERSIST_FALSE_RE.search(val):
                        current_step.has_persist_credentials_false = True
                else:
                    in_with = True
                    with_indent = indent
            if BLOCK_SCALAR_RE.match(val):
                block_scalar_indent = indent

    return has_top_concurrency, has_top_permissions, jobs


def check_uses(shown: pathlib.Path, lineno: int, ref: str, failures: list[str]) -> None:
    if ref.startswith("./") or ref.startswith("docker://"):
        return
    if not PINNED_SHA_RE.fullmatch(ref):
        failures.append(
            f"::error file={shown},line={lineno}::External action '{ref}' must be pinned to a 40-character commit SHA."
        )


def check_workflow(path: pathlib.Path) -> list[str]:
    shown = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
    text = path.read_text(encoding="utf-8")
    has_top_concurrency, has_top_permissions, jobs = parse_workflow(text)
    failures: list[str] = []

    if not has_top_concurrency:
        failures.append(
            f"::error file={shown},line=1::Workflow is missing top-level 'concurrency' configuration."
        )

    if not jobs:
        failures.append(
            f"::error file={shown},line=1::Workflow defines no jobs under 'jobs:'."
        )

    for job in jobs:
        if not (has_top_permissions or job.has_permissions):
            failures.append(
                f"::error file={shown},line={job.line}::Job '{job.name}' is missing explicit 'permissions' (top-level or job-level)."
            )
        if job.uses is not None:
            check_uses(shown, job.uses[0], job.uses[1], failures)
        elif not job.has_timeout:
            failures.append(
                f"::error file={shown},line={job.line}::Job '{job.name}' is missing 'timeout-minutes'."
            )

        for step in job.steps:
            if step.uses is None:
                continue
            uses_line, uses_ref = step.uses
            check_uses(shown, uses_line, uses_ref, failures)
            action_name = uses_ref.split("@", 1)[0].lower()
            if action_name == "actions/checkout" and not step.has_persist_credentials_false:
                failures.append(
                    f"::error file={shown},line={uses_line}::Checkout step '{uses_ref}' must set 'persist-credentials: false'."
                )

    return failures


def main(argv: list[str]) -> int:
    files = [pathlib.Path(arg) for arg in argv] if argv else default_files()
    if not files:
        print("::error::No workflow files found to validate.")
        return 1

    failures: list[str] = []
    for path in files:
        failures.extend(check_workflow(path))

    for line in failures:
        print(line)

    if failures:
        return 1

    print(f"All workflow guardrails passed in {len(files)} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
