#!/usr/bin/env python3
"""Verify GitHub Actions workflow supply-chain hygiene.

Checks every workflow file in .github/workflows/*.yml (or paths passed on the
command line) for:
  1. Full 40-character lowercase hex commit SHA pinning on every external
     `uses:` reference.
  2. `persist-credentials: false` on every `actions/checkout` step.
  3. Explicit `permissions:` block at either workflow level or on every job.
  4. No direct `${{ ... github.ref_name ... }}` interpolation inside `run:`
     scripts (pass untrusted refs through step `env:` variables instead).

Usage: scripts/check_workflow_hygiene.py [FILE ...]
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

USES_RE = re.compile(
    r"^(?P<indent>[ \t]*)(?P<dash>-[ \t]+)?uses:[ \t]*(?P<ref>[^#\s]+)"
)
SHA_PIN_RE = re.compile(r"^[^@]+@[0-9a-f]{40}$")
RUN_RE = re.compile(
    r"^(?P<indent>[ \t]*)(?P<dash>-[ \t]+)?run:[ \t]*(?P<rest>.*)$"
)
UNSAFE_REF_NAME_RE = re.compile(
    r"\$\{\{(?:(?!\}\}).)*\bgithub\.ref_name\b(?:(?!\}\}).)*\}\}"
)
CHECKOUT_RE = re.compile(r"^actions/checkout@")


def default_files():
    return sorted((ROOT / ".github/workflows").glob("*.yml"))


def strip_comment(line):
    """Strip YAML comments outside single/double quotes (simple heuristic)."""
    in_single = False
    in_double = False
    for idx, ch in enumerate(line):
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            if idx == 0 or line[idx - 1].isspace():
                return line[:idx]
    return line


def indent_of(line):
    return len(line) - len(line.lstrip(" "))


def check_workflow(path):
    """Return a list of GitHub Actions error annotations for path."""
    errors = []
    shown = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
    lines = path.read_text(encoding="utf-8").splitlines()

    # 1. Track top-level `permissions:` and per-job `permissions:`
    has_top_level_permissions = False
    in_jobs = False
    jobs_indent = None
    job_indent = None
    current_job = None
    jobs_permissions = {}

    for idx, raw in enumerate(lines, start=1):
        stripped = strip_comment(raw).rstrip()
        if not stripped.strip():
            continue
        ind = indent_of(raw)
        content = stripped.lstrip(" ")

        if ind == 0:
            if content.startswith("permissions:"):
                has_top_level_permissions = True
            if content == "jobs:" or content.startswith("jobs:"):
                in_jobs = True
                jobs_indent = 0
                job_indent = None
                current_job = None
            else:
                in_jobs = False
                current_job = None
            continue

        if in_jobs:
            if job_indent is None and ind > jobs_indent:
                job_indent = ind
            if ind == job_indent and re.match(r"^[A-Za-z0-9_-]+:\s*$", content):
                current_job = content.rstrip(":").strip()
                jobs_permissions.setdefault(current_job, False)
            elif current_job is not None and ind > job_indent:
                # Direct child key of the current job (first indent level deeper)
                if content.startswith("permissions:"):
                    # Only count job-level permissions (not nested inside steps)
                    if not jobs_permissions[current_job] and ind <= job_indent + 4:
                        jobs_permissions[current_job] = True

    if not has_top_level_permissions:
        missing = [job for job, has_perm in jobs_permissions.items() if not has_perm]
        if not jobs_permissions or missing:
            detail = (
                f"job(s) {', '.join(missing)} omit"
                if missing
                else "workflow omits"
            )
            errors.append(
                f"::error file={shown}::{detail} an explicit `permissions:` block."
            )

    # 2. Check SHA pinning on every external `uses:` and `persist-credentials: false` on actions/checkout
    i = 0
    n = len(lines)
    while i < n:
        raw = lines[i]
        m = USES_RE.match(raw)
        if m:
            ref = m.group("ref")
            # Ignore local actions (./...) and docker:// references
            if not ref.startswith("./") and not ref.startswith("docker://"):
                if not SHA_PIN_RE.match(ref):
                    errors.append(
                        f"::error file={shown},line={i + 1}::Unpinned action `{ref}`; "
                        "pin to a full 40-character commit SHA with a version comment."
                    )
                if CHECKOUT_RE.match(ref):
                    # Inspect the rest of this step for `persist-credentials: false`
                    step_indent = len(m.group("indent"))
                    has_dash = m.group("dash") is not None
                    # Step body keys live at step_indent + 2 if `- uses:`, or step_indent if `  uses:`
                    key_indent = step_indent + len(m.group("dash")) if has_dash else step_indent
                    step_start = i
                    # Also look backwards in case `with:` preceded `uses:` in the same step
                    j = i - 1
                    while j >= 0:
                        prev = lines[j]
                        if not prev.strip() or prev.lstrip(" ").startswith("#"):
                            j -= 1
                            continue
                        prev_ind = indent_of(prev)
                        if prev_ind < key_indent:
                            if re.match(r"^[ \t]*-[ \t]+", prev) and prev_ind == step_indent - 2:
                                step_start = j
                            break
                        j -= 1
                    # Scan forward until next step or dedent
                    has_persist_false = False
                    k = step_start
                    while k < n:
                        line = lines[k]
                        if k > i and line.strip() and not line.lstrip(" ").startswith("#"):
                            cur_ind = indent_of(line)
                            if has_dash and cur_ind <= step_indent:
                                break
                            if not has_dash and (
                                cur_ind < key_indent
                                or (cur_ind == key_indent - 2 and line.lstrip(" ").startswith("- "))
                            ):
                                break
                        if re.search(r"\bpersist-credentials:\s*false\b", strip_comment(line)):
                            has_persist_false = True
                            break
                        k += 1
                    if not has_persist_false:
                        errors.append(
                            f"::error file={shown},line={i + 1}::`actions/checkout` step omits "
                            "`persist-credentials: false`."
                        )
        i += 1

    # 3. Check for unsafe `${{ ... github.ref_name ... }}` inside `run:` blocks
    i = 0
    while i < n:
        raw = lines[i]
        m = RUN_RE.match(raw)
        if m:
            rest = strip_comment(m.group("rest")).strip()
            run_indent = len(m.group("indent")) + (len(m.group("dash")) if m.group("dash") else 0)
            if rest and not re.match(r"^[|>][+-]?\d*$", rest):
                if UNSAFE_REF_NAME_RE.search(m.group("rest")):
                    errors.append(
                        f"::error file={shown},line={i + 1}::Unsafe direct `github.ref_name` "
                        "interpolation in `run:`; pass it via step `env:` instead."
                    )
            else:
                # Multiline block scalar: read subsequent lines indented deeper than run_indent
                j = i + 1
                while j < n:
                    block_line = lines[j]
                    if block_line.strip() == "":
                        j += 1
                        continue
                    if indent_of(block_line) <= run_indent:
                        break
                    if UNSAFE_REF_NAME_RE.search(block_line):
                        errors.append(
                            f"::error file={shown},line={j + 1}::Unsafe direct `github.ref_name` "
                            "interpolation in `run:`; pass it via step `env:` instead."
                        )
                    j += 1
                i = j - 1
        i += 1

    return errors


def main(argv):
    files = [pathlib.Path(arg) for arg in argv] if argv else default_files()
    all_errors = []
    for path in files:
        all_errors.extend(check_workflow(path))
    for err in all_errors:
        print(err)
    if all_errors:
        return 1
    print(f"Workflow hygiene checks passed for {len(files)} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
