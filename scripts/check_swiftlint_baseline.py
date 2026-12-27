#!/usr/bin/env python3
"""Per-(file, rule) SwiftLint count budget checker and monotonic ratchet.

Replaces exact-match `.swiftlint-baseline.json` verification with a sorted,
multi-line `.swiftlint-budget.json` count budget so routine edits (line-number
shifts and count-in-reason drift) in grandfathered Swift files do not fail CI
or trigger single-line merge conflicts, while strictly blocking any new or
increased `(file, rule_id)` violations.

Modes:
  --check --budget BUDGET.json --report REPORT.json [--files FILE ...]
      Parse live `swiftlint lint --reporter json --quiet` output (or `-` for
      stdin), compare per-(file, rule_id) counts against BUDGET.json, fail if
      any count exceeds the budget, and print `file:line:column: rule_id — reason`
      for every regressed violation.

  --diff-budgets BASE.json HEAD.json [--report live.json] [--fail-on-shrink]
      Enforce a monotonic zero-growth ratchet between BASE and HEAD budget files
      (accepts both `.swiftlint-budget.json` and legacy `.swiftlint-baseline.json`).
      Legacy alias: `--base BASE.json --head HEAD.json`.

  --write-budget --report REPORT.json --output .swiftlint-budget.json
      Generate a deterministic, sorted, 2-space-indented `.swiftlint-budget.json`
      from a live SwiftLint JSON report (or `-` for stdin), pruning fixed entries.

  --migrate-baseline .swiftlint-baseline.json --output .swiftlint-budget.json
      One-time lossless migration from a legacy exact-match baseline to a count
      budget with identical per-(file, rule_id) ceilings.

Uses only the Python 3 standard library so it runs on Linux and macOS runners
without third-party packages.

Usage:
  scripts/check_swiftlint_baseline.py --check --budget .swiftlint-budget.json --report live.json
  scripts/check_swiftlint_baseline.py --diff-budgets BASE.json HEAD.json
  scripts/check_swiftlint_baseline.py --write-budget --report live.json --output .swiftlint-budget.json
  scripts/check_swiftlint_baseline.py --migrate-baseline .swiftlint-baseline.json --output .swiftlint-budget.json
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import dataclasses
import json
import pathlib
import sys
from typing import Any, Iterable

SCHEMA_VERSION = 1
Pair = tuple[str, str]


@dataclasses.dataclass(frozen=True)
class Violation:
    file: str
    line: int
    column: int
    rule_id: str
    reason: str
    severity: str = ""


@dataclasses.dataclass(frozen=True)
class Increase:
    file: str
    rule_identifier: str
    base_count: int
    head_count: int
    is_new_file: bool

    @property
    def delta(self) -> int:
        return self.head_count - self.base_count


@dataclasses.dataclass(frozen=True)
class ShrinkableEntry:
    file: str
    rule_identifier: str
    baseline_count: int
    live_count: int

    @property
    def prunable(self) -> int:
        return self.baseline_count - self.live_count


@dataclasses.dataclass(frozen=True)
class ComparisonResult:
    base_total: int
    head_total: int
    increases: tuple[Increase, ...]
    new_files: tuple[str, ...]

    @property
    def passed(self) -> bool:
        return not self.increases and not self.new_files

    @property
    def net_delta(self) -> int:
        return self.head_total - self.base_total


@dataclasses.dataclass(frozen=True)
class BudgetRegression:
    file: str
    rule_id: str
    budget_count: int
    live_count: int
    is_new_file: bool
    violations: tuple[Violation, ...]

    @property
    def delta(self) -> int:
        return self.live_count - self.budget_count


@dataclasses.dataclass(frozen=True)
class CheckResult:
    budget_total: int
    live_total: int
    regressions: tuple[BudgetRegression, ...]
    shrinkable: tuple[ShrinkableEntry, ...]

    @property
    def passed(self) -> bool:
        return not self.regressions


def _normalize_path(raw_path: str, repo_root: pathlib.Path | None = None) -> str:
    cleaned = raw_path.strip().replace("\\", "/")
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
    while cleaned.startswith("./"):
        cleaned = cleaned[2:]
    return cleaned


def _read_json_text(path: pathlib.Path | str, label: str) -> tuple[str, str]:
    if str(path) == "-":
        raw_text = sys.stdin.read()
        display = "<stdin>"
    else:
        file_path = pathlib.Path(path)
        display = str(file_path)
        try:
            raw_text = file_path.read_text(encoding="utf-8")
        except OSError as exc:
            raise ValueError(f"Failed to read {label} '{display}': {exc}") from exc

    if not raw_text.strip():
        raise ValueError(
            f"Empty {label} '{display}': expected valid JSON (SwiftLint may have crashed or failed to run)."
        )
    return raw_text, display


def _load_json_payload(path: pathlib.Path | str, label: str) -> tuple[object, str]:
    raw_text, display = _read_json_text(path, label)
    try:
        payload = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        raise ValueError(
            f"Malformed JSON in {label} '{display}' (line {exc.lineno}, column {exc.colno}): {exc.msg}"
        ) from exc
    return payload, display


def _load_json_array(path: pathlib.Path | str, label: str) -> list[object]:
    payload, display = _load_json_payload(path, label)
    if not isinstance(payload, list):
        raise ValueError(
            f"Invalid {label} '{display}': expected a JSON array, got {type(payload).__name__}."
        )
    return payload


def _parse_legacy_baseline_entries(
    entries: list[object],
    display: str,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    counts: Counter[Pair] = Counter()
    for idx, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{display}': expected an object."
            )
        violation = entry.get("violation")
        if not isinstance(violation, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{display}': missing 'violation' object."
            )
        location = violation.get("location")
        if not isinstance(location, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{display}': missing 'violation.location' object."
            )
        file_path = location.get("file")
        if not isinstance(file_path, str) or not file_path.strip():
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{display}': "
                "missing or empty 'violation.location.file' string."
            )
        rule_id = violation.get("ruleIdentifier")
        if not isinstance(rule_id, str) or not rule_id.strip():
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{display}': "
                "missing or empty 'violation.ruleIdentifier' string."
            )

        normalized_file = _normalize_path(file_path, repo_root=repo_root)
        counts[(normalized_file, rule_id.strip())] += 1

    return counts


def _parse_budget_object(
    payload: dict[object, object],
    display: str,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    schema_version = payload.get("schemaVersion")
    if schema_version is not None:
        if isinstance(schema_version, bool) or schema_version != SCHEMA_VERSION:
            raise ValueError(
                f"Invalid budget file '{display}': unsupported schemaVersion {schema_version!r} "
                f"(expected {SCHEMA_VERSION})."
            )

    files_obj = payload.get("files")
    if not isinstance(files_obj, dict):
        raise ValueError(
            f"Invalid budget file '{display}': missing or non-object 'files' map."
        )

    counts: Counter[Pair] = Counter()
    for raw_file, raw_rules in files_obj.items():
        if not isinstance(raw_file, str) or not raw_file.strip():
            raise ValueError(
                f"Invalid budget file '{display}': file keys must be non-empty strings."
            )
        if not isinstance(raw_rules, dict):
            raise ValueError(
                f"Invalid budget file '{display}': entry for '{raw_file}' must be an object."
            )
        normalized_file = _normalize_path(raw_file, repo_root=repo_root)
        for raw_rule, raw_count in raw_rules.items():
            if not isinstance(raw_rule, str) or not raw_rule.strip():
                raise ValueError(
                    f"Invalid budget file '{display}': rule keys under '{raw_file}' must be non-empty strings."
                )
            if isinstance(raw_count, bool) or not isinstance(raw_count, int) or raw_count < 0:
                raise ValueError(
                    f"Invalid budget file '{display}': count for ({raw_file!r}, {raw_rule!r}) "
                    f"must be a non-negative integer, got {raw_count!r}."
                )
            if raw_count > 0:
                counts[(normalized_file, raw_rule.strip())] += raw_count

    return counts


def load_budget_counts(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a `.swiftlint-budget.json` (or legacy `.swiftlint-baseline.json`) into `(file, rule_id)` counts."""
    payload, display = _load_json_payload(path, "budget file")
    if isinstance(payload, dict):
        return _parse_budget_object(payload, display, repo_root=repo_root)
    if isinstance(payload, list):
        return _parse_legacy_baseline_entries(payload, display, repo_root=repo_root)
    raise ValueError(
        f"Invalid budget file '{display}': expected a JSON object or array, got {type(payload).__name__}."
    )


def load_baseline_counts(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Backward-compatible alias for `load_budget_counts`."""
    return load_budget_counts(path, repo_root=repo_root)


def load_swiftlint_report_violations(
    path: pathlib.Path | str,
    repo_root: pathlib.Path | None = None,
) -> list[Violation]:
    """Parse a live `swiftlint lint --reporter json` report into Violation records.

    Also accepts legacy baseline-formatted entries (`violation.location.file` +
    `violation.ruleIdentifier`) for migration and convenience.
    """
    entries = _load_json_array(path, "SwiftLint report")
    display = "<stdin>" if str(path) == "-" else str(path)
    violations: list[Violation] = []

    for idx, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{display}': expected an object."
            )
        if "violation" in entry and isinstance(entry["violation"], dict):
            violation = entry["violation"]
            location = violation.get("location")
            file_path = location.get("file") if isinstance(location, dict) else None
            raw_line = location.get("line") if isinstance(location, dict) else None
            raw_col = location.get("character") if isinstance(location, dict) else None
            rule_id = violation.get("ruleIdentifier")
            reason = violation.get("reason")
            severity = violation.get("severity")
        else:
            file_path = entry.get("file")
            raw_line = entry.get("line")
            raw_col = entry.get("character")
            rule_id = entry.get("rule_id")
            reason = entry.get("reason")
            severity = entry.get("severity")

        if not isinstance(file_path, str) or not file_path.strip():
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{display}': missing 'file' string."
            )
        if not isinstance(rule_id, str) or not rule_id.strip():
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{display}': missing 'rule_id' string."
            )

        line = raw_line if isinstance(raw_line, int) and not isinstance(raw_line, bool) and raw_line > 0 else 1
        column = raw_col if isinstance(raw_col, int) and not isinstance(raw_col, bool) and raw_col > 0 else 1
        reason_str = reason.strip() if isinstance(reason, str) else ""
        severity_str = severity.strip() if isinstance(severity, str) else ""

        normalized_file = _normalize_path(file_path, repo_root=repo_root)
        violations.append(
            Violation(
                file=normalized_file,
                line=line,
                column=column,
                rule_id=rule_id.strip(),
                reason=reason_str,
                severity=severity_str,
            )
        )

    return sorted(
        violations,
        key=lambda v: (v.file, v.line, v.column, v.rule_id, v.reason),
    )


def load_swiftlint_report_counts(
    path: pathlib.Path | str,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a live `swiftlint lint --reporter json` report into `(file, rule_id)` counts."""
    violations = load_swiftlint_report_violations(path, repo_root=repo_root)
    counts: Counter[Pair] = Counter()
    for v in violations:
        counts[(v.file, v.rule_id)] += 1
    return counts


def build_budget_document(counts: Counter[Pair]) -> dict[str, Any]:
    """Build a deterministic, sorted `.swiftlint-budget.json` dictionary."""
    by_file: dict[str, dict[str, int]] = defaultdict(dict)
    for (file_path, rule_id), count in counts.items():
        if count > 0:
            by_file[file_path][rule_id] = count

    files_sorted: dict[str, dict[str, int]] = {}
    for file_path in sorted(by_file):
        rules = {
            rule_id: by_file[file_path][rule_id]
            for rule_id in sorted(by_file[file_path])
            if by_file[file_path][rule_id] > 0
        }
        if rules:
            files_sorted[file_path] = rules

    return {
        "files": files_sorted,
        "schemaVersion": SCHEMA_VERSION,
    }


def encode_budget(counts: Counter[Pair]) -> str:
    """Serialize counts as deterministic, 2-space-indented, sorted JSON with trailing newline."""
    return json.dumps(build_budget_document(counts), indent=2, sort_keys=True) + "\n"


def write_budget_file(counts: Counter[Pair], output_path: pathlib.Path) -> None:
    """Write a sorted `.swiftlint-budget.json` file atomically-friendly in UTF-8."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(encode_budget(counts), encoding="utf-8")


def compare_baselines(
    base_counts: Counter[Pair],
    head_counts: Counter[Pair],
) -> ComparisonResult:
    """Compare base and head budget counts per `(file, ruleIdentifier)` pair."""
    base_files = {file_path for file_path, _ in base_counts}
    head_files = {file_path for file_path, _ in head_counts}
    new_files = tuple(sorted(head_files - base_files))
    new_file_set = set(new_files)

    increases: list[Increase] = []
    for pair in sorted(head_counts):
        head_count = head_counts[pair]
        base_count = base_counts.get(pair, 0)
        if head_count > base_count:
            file_path, rule_id = pair
            increases.append(
                Increase(
                    file=file_path,
                    rule_identifier=rule_id,
                    base_count=base_count,
                    head_count=head_count,
                    is_new_file=file_path in new_file_set,
                )
            )

    return ComparisonResult(
        base_total=sum(base_counts.values()),
        head_total=sum(head_counts.values()),
        increases=tuple(increases),
        new_files=new_files,
    )


compare_budgets = compare_baselines


def detect_shrinkable_entries(
    head_counts: Counter[Pair],
    live_counts: Counter[Pair],
) -> list[ShrinkableEntry]:
    """Find `(file, ruleIdentifier)` entries in budget that exceed live SwiftLint counts."""
    shrinkable: list[ShrinkableEntry] = []
    for pair in sorted(head_counts):
        baseline_count = head_counts[pair]
        live_count = live_counts.get(pair, 0)
        if baseline_count > live_count:
            file_path, rule_id = pair
            shrinkable.append(
                ShrinkableEntry(
                    file=file_path,
                    rule_identifier=rule_id,
                    baseline_count=baseline_count,
                    live_count=live_count,
                )
            )
    return shrinkable


def check_against_budget(
    budget_counts: Counter[Pair],
    violations: list[Violation],
    scoped_files: set[str] | None = None,
) -> CheckResult:
    """Evaluate live SwiftLint violations against a per-(file, rule_id) count budget."""
    budget_files = {file_path for file_path, _ in budget_counts}
    live_by_pair: dict[Pair, list[Violation]] = defaultdict(list)

    for v in violations:
        if scoped_files is not None and v.file not in scoped_files:
            continue
        live_by_pair[(v.file, v.rule_id)].append(v)

    live_counts: Counter[Pair] = Counter({pair: len(items) for pair, items in live_by_pair.items()})

    regressions: list[BudgetRegression] = []
    for pair in sorted(live_counts):
        live_count = live_counts[pair]
        budget_count = budget_counts.get(pair, 0)
        if live_count > budget_count:
            file_path, rule_id = pair
            regressions.append(
                BudgetRegression(
                    file=file_path,
                    rule_id=rule_id,
                    budget_count=budget_count,
                    live_count=live_count,
                    is_new_file=file_path not in budget_files,
                    violations=tuple(live_by_pair[pair]),
                )
            )

    if scoped_files is not None:
        scoped_budget = Counter(
            {pair: count for pair, count in budget_counts.items() if pair[0] in scoped_files}
        )
        shrinkable = detect_shrinkable_entries(scoped_budget, live_counts)
        budget_total = sum(scoped_budget.values())
    else:
        shrinkable = detect_shrinkable_entries(budget_counts, live_counts)
        budget_total = sum(budget_counts.values())

    return CheckResult(
        budget_total=budget_total,
        live_total=sum(live_counts.values()),
        regressions=tuple(regressions),
        shrinkable=tuple(shrinkable),
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Enforce per-(file, rule_id) SwiftLint count budgets (`.swiftlint-budget.json`) "
            "and monotonic zero-growth ratchets."
        )
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--check",
        action="store_true",
        help="Check a live SwiftLint JSON report against `--budget`.",
    )
    mode_group.add_argument(
        "--diff-budgets",
        nargs=2,
        metavar=("BASE", "HEAD"),
        type=pathlib.Path,
        help="Compare BASE and HEAD budget/baseline files and reject any increase or new file.",
    )
    mode_group.add_argument(
        "--write-budget",
        action="store_true",
        help="Write a sorted `.swiftlint-budget.json` from `--report` (or stdin `-`).",
    )
    mode_group.add_argument(
        "--migrate-baseline",
        metavar="BASELINE",
        type=pathlib.Path,
        help="One-time lossless migration from a legacy `.swiftlint-baseline.json` to `--output`.",
    )

    parser.add_argument(
        "--budget",
        type=pathlib.Path,
        default=pathlib.Path(".swiftlint-budget.json"),
        help="Path to `.swiftlint-budget.json` (default: .swiftlint-budget.json).",
    )
    parser.add_argument(
        "--output",
        type=pathlib.Path,
        default=None,
        help="Output path for `--write-budget` / `--migrate-baseline` (defaults to `--budget`).",
    )
    parser.add_argument(
        "--base",
        type=pathlib.Path,
        default=None,
        help="Legacy alias for `--diff-budgets BASE HEAD` (base file).",
    )
    parser.add_argument(
        "--head",
        type=pathlib.Path,
        default=None,
        help="Legacy alias for `--diff-budgets BASE HEAD` (head file).",
    )
    parser.add_argument(
        "--report",
        type=str,
        default=None,
        help="Path to a live `swiftlint lint --reporter json --quiet` report (or `-` for stdin).",
    )
    parser.add_argument(
        "--files",
        nargs="*",
        default=None,
        help="Optional list of file paths to scope `--check` to (e.g. PR-changed Swift files).",
    )
    parser.add_argument(
        "--repo-root",
        type=pathlib.Path,
        default=None,
        help="Optional repository root used to normalize absolute paths in reports and `--files`.",
    )
    parser.add_argument(
        "--fail-on-shrink",
        action="store_true",
        help="Exit non-zero if stale budget entries can be pruned against `--report`.",
    )
    return parser


def _run_diff_budgets(
    base_path: pathlib.Path,
    head_path: pathlib.Path,
    report_path: str | None,
    repo_root: pathlib.Path,
    fail_on_shrink: bool,
) -> int:
    try:
        base_counts = load_budget_counts(base_path, repo_root=repo_root)
        head_counts = load_budget_counts(head_path, repo_root=repo_root)
        live_counts = (
            load_swiftlint_report_counts(report_path, repo_root=repo_root)
            if report_path is not None
            else None
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    result = compare_baselines(base_counts, head_counts)

    if not result.passed:
        print(
            f"SwiftLint budget ratchet failed: {len(result.increases)} "
            f"(file, ruleIdentifier) pair(s) increased "
            f"(base total: {result.base_total}, head total: {result.head_total}, "
            f"net: {result.net_delta:+d}).",
            file=sys.stderr,
        )
        if result.new_files:
            print(
                f"New file(s) added to budget ({len(result.new_files)}): "
                + ", ".join(result.new_files),
                file=sys.stderr,
            )
        for inc in result.increases:
            tag = " [NEW FILE]" if inc.is_new_file else ""
            print(
                f"  - {inc.file} | {inc.rule_identifier}: "
                f"{inc.base_count} -> {inc.head_count} (+{inc.delta}){tag}",
                file=sys.stderr,
            )
        print(
            "Fix the SwiftLint violations in code instead of raising ceilings in "
            ".swiftlint-budget.json.",
            file=sys.stderr,
        )
        return 1

    if result.net_delta < 0:
        print(
            f"SwiftLint budget ratchet passed: reduced by {-result.net_delta} "
            f"entry(ies) ({result.base_total} -> {result.head_total})."
        )
    else:
        print(
            f"SwiftLint budget ratchet passed: unchanged "
            f"({result.head_total} total entries)."
        )

    if live_counts is not None:
        shrinkable = detect_shrinkable_entries(head_counts, live_counts)
        if shrinkable:
            total_prunable = sum(item.prunable for item in shrinkable)
            print(
                f"Stale budget entries detected: {total_prunable} entry(ies) across "
                f"{len(shrinkable)} (file, ruleIdentifier) pair(s) can be pruned:"
            )
            for item in shrinkable:
                print(
                    f"  - {item.file} | {item.rule_identifier}: "
                    f"budget {item.baseline_count} -> live {item.live_count} "
                    f"(-{item.prunable})"
                )
            print(
                "Regenerate .swiftlint-budget.json with `--write-budget` to lock in the reduction."
            )
            if fail_on_shrink:
                return 1
        else:
            print("No stale budget entries detected against live SwiftLint report.")

    return 0


def _run_check(
    budget_path: pathlib.Path,
    report_path: str | None,
    scoped_file_args: list[str] | None,
    repo_root: pathlib.Path,
    fail_on_shrink: bool,
) -> int:
    if report_path is None:
        print("ERROR: `--check` requires `--report PATH` (or `-` for stdin).", file=sys.stderr)
        return 2

    if scoped_file_args is not None and len(scoped_file_args) == 0:
        print("SwiftLint budget check passed: no scoped files to check.")
        return 0

    try:
        budget_counts = load_budget_counts(budget_path, repo_root=repo_root)
        violations = load_swiftlint_report_violations(report_path, repo_root=repo_root)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    scoped_files: set[str] | None = None
    if scoped_file_args is not None:
        scoped_files = {_normalize_path(f, repo_root=repo_root) for f in scoped_file_args if f.strip()}

    result = check_against_budget(budget_counts, violations, scoped_files=scoped_files)

    if not result.passed:
        print(
            f"SwiftLint budget check failed: {len(result.regressions)} "
            f"(file, rule_id) pair(s) exceeded .swiftlint-budget.json:",
            file=sys.stderr,
        )
        for reg in result.regressions:
            tag = " [NEW FILE]" if reg.is_new_file else ""
            print(
                f"  {reg.file} | {reg.rule_id}: "
                f"budget {reg.budget_count} -> live {reg.live_count} (+{reg.delta}){tag}",
                file=sys.stderr,
            )
            for v in reg.violations:
                reason_suffix = f" — {v.reason}" if v.reason else ""
                print(
                    f"    {v.file}:{v.line}:{v.column}: {v.rule_id}{reason_suffix}",
                    file=sys.stderr,
                )
        print(
            "Fix the reported SwiftLint violations in code instead of raising .swiftlint-budget.json.",
            file=sys.stderr,
        )
        return 1

    scope_desc = f"{len(scoped_files)} scoped file(s)" if scoped_files is not None else "full repository"
    print(
        f"SwiftLint budget check passed ({scope_desc}): "
        f"{result.live_total} live violation(s) within budget of {result.budget_total}."
    )

    if result.shrinkable:
        total_prunable = sum(item.prunable for item in result.shrinkable)
        print(
            f"Note: {total_prunable} grandfathered violation(s) across "
            f"{len(result.shrinkable)} (file, rule_id) pair(s) were fixed and can be pruned "
            "from .swiftlint-budget.json with `--write-budget`."
        )
        if fail_on_shrink:
            return 1

    return 0


def _run_write_budget(
    source_path: str | None,
    output_path: pathlib.Path,
    repo_root: pathlib.Path,
) -> int:
    if source_path is None:
        print(
            "ERROR: `--write-budget` requires `--report PATH` (or `-` for stdin).",
            file=sys.stderr,
        )
        return 2

    try:
        counts = load_swiftlint_report_counts(source_path, repo_root=repo_root)
        write_budget_file(counts, output_path)
    except (ValueError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    file_count = len({file_path for file_path, _ in counts})
    print(
        f"Wrote {output_path}: {sum(counts.values())} violation(s) across "
        f"{file_count} file(s) and {len(counts)} (file, rule_id) pair(s)."
    )
    return 0


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    repo_root = args.repo_root if args.repo_root is not None else pathlib.Path.cwd()

    if args.check:
        return _run_check(
            budget_path=args.budget,
            report_path=args.report,
            scoped_file_args=args.files,
            repo_root=repo_root,
            fail_on_shrink=args.fail_on_shrink,
        )

    if args.diff_budgets is not None:
        return _run_diff_budgets(
            base_path=args.diff_budgets[0],
            head_path=args.diff_budgets[1],
            report_path=args.report,
            repo_root=repo_root,
            fail_on_shrink=args.fail_on_shrink,
        )

    if args.write_budget:
        output_path = args.output if args.output is not None else args.budget
        return _run_write_budget(
            source_path=args.report,
            output_path=output_path,
            repo_root=repo_root,
        )

    if args.migrate_baseline is not None:
        output_path = args.output if args.output is not None else args.budget
        return _run_write_budget(
            source_path=str(args.migrate_baseline),
            output_path=output_path,
            repo_root=repo_root,
        )

    if args.base is not None and args.head is not None:
        return _run_diff_budgets(
            base_path=args.base,
            head_path=args.head,
            report_path=args.report,
            repo_root=repo_root,
            fail_on_shrink=args.fail_on_shrink,
        )

    parser.error(
        "Specify one of `--check`, `--diff-budgets BASE HEAD`, `--write-budget`, "
        "`--migrate-baseline BASELINE`, or legacy `--base BASE --head HEAD`."
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
