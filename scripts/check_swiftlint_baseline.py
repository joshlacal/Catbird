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

SCHEMA_VERSION = 2
SUPPORTED_SCHEMA_VERSIONS = frozenset({1, 2})
Pair = tuple[str, str]


def _is_error_severity(severity: str) -> bool:
    return severity.strip().lower() == "error"


@dataclasses.dataclass(frozen=True)
class Violation:
    file: str
    line: int
    column: int
    rule_id: str
    reason: str
    severity: str = ""

    @property
    def is_error(self) -> bool:
        return _is_error_severity(self.severity)


@dataclasses.dataclass(frozen=True)
class BudgetCounts:
    totals: Counter[Pair]
    errors: Counter[Pair]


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
    baseline_errors: int = 0
    live_errors: int = 0

    @property
    def prunable(self) -> int:
        return max(0, self.baseline_count - self.live_count)

    @property
    def prunable_errors(self) -> int:
        return max(0, self.baseline_errors - self.live_errors)


@dataclasses.dataclass(frozen=True)
class ComparisonResult:
    base_total: int
    head_total: int
    increases: tuple[Increase, ...]
    new_files: tuple[str, ...]
    base_errors: int = 0
    head_errors: int = 0
    error_increases: tuple[Increase, ...] = ()

    @property
    def passed(self) -> bool:
        return not self.increases and not self.error_increases and not self.new_files

    @property
    def net_delta(self) -> int:
        return self.head_total - self.base_total

    @property
    def error_net_delta(self) -> int:
        return self.head_errors - self.base_errors


@dataclasses.dataclass(frozen=True)
class BudgetRegression:
    file: str
    rule_id: str
    budget_count: int
    live_count: int
    is_new_file: bool
    violations: tuple[Violation, ...]
    budget_error_count: int = 0
    live_error_count: int = 0

    @property
    def delta(self) -> int:
        return self.live_count - self.budget_count

    @property
    def error_delta(self) -> int:
        return self.live_error_count - self.budget_error_count

    @property
    def total_exceeded(self) -> bool:
        return self.live_count > self.budget_count

    @property
    def error_exceeded(self) -> bool:
        return self.live_error_count > self.budget_error_count


@dataclasses.dataclass(frozen=True)
class CheckResult:
    budget_total: int
    live_total: int
    regressions: tuple[BudgetRegression, ...]
    shrinkable: tuple[ShrinkableEntry, ...]
    budget_errors: int = 0
    live_errors: int = 0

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
) -> BudgetCounts:
    totals: Counter[Pair] = Counter()
    errors: Counter[Pair] = Counter()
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
        pair = (normalized_file, rule_id.strip())
        totals[pair] += 1
        raw_severity = violation.get("severity")
        if isinstance(raw_severity, str) and _is_error_severity(raw_severity):
            errors[pair] += 1

    return BudgetCounts(totals=totals, errors=errors)


def _parse_count_map(
    raw_map: object,
    section_name: str,
    display: str,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    if not isinstance(raw_map, dict):
        raise ValueError(
            f"Invalid budget file '{display}': '{section_name}' must be an object."
        )

    counts: Counter[Pair] = Counter()
    for raw_file, raw_rules in raw_map.items():
        if not isinstance(raw_file, str) or not raw_file.strip():
            raise ValueError(
                f"Invalid budget file '{display}': file keys in '{section_name}' must be non-empty strings."
            )
        if not isinstance(raw_rules, dict):
            raise ValueError(
                f"Invalid budget file '{display}': entry for '{raw_file}' in '{section_name}' must be an object."
            )
        normalized_file = _normalize_path(raw_file, repo_root=repo_root)
        for raw_rule, raw_count in raw_rules.items():
            if not isinstance(raw_rule, str) or not raw_rule.strip():
                raise ValueError(
                    f"Invalid budget file '{display}': rule keys under '{raw_file}' in '{section_name}' "
                    "must be non-empty strings."
                )
            if isinstance(raw_count, bool) or not isinstance(raw_count, int) or raw_count < 0:
                raise ValueError(
                    f"Invalid budget file '{display}': count for ({raw_file!r}, {raw_rule!r}) "
                    f"in '{section_name}' must be a non-negative integer, got {raw_count!r}."
                )
            if raw_count > 0:
                counts[(normalized_file, raw_rule.strip())] += raw_count

    return counts


def _parse_budget_object(
    payload: dict[object, object],
    display: str,
    repo_root: pathlib.Path | None = None,
) -> BudgetCounts:
    schema_version = payload.get("schemaVersion")
    if schema_version is not None:
        if isinstance(schema_version, bool) or schema_version not in SUPPORTED_SCHEMA_VERSIONS:
            supported = ", ".join(str(v) for v in sorted(SUPPORTED_SCHEMA_VERSIONS))
            raise ValueError(
                f"Invalid budget file '{display}': unsupported schemaVersion {schema_version!r} "
                f"(expected one of: {supported})."
            )

    if "files" not in payload or not isinstance(payload.get("files"), dict):
        raise ValueError(
            f"Invalid budget file '{display}': missing or non-object 'files' map."
        )

    totals = _parse_count_map(payload["files"], "files", display, repo_root=repo_root)

    raw_errors = payload.get("errors")
    if raw_errors is None:
        errors: Counter[Pair] = Counter()
    else:
        errors = _parse_count_map(raw_errors, "errors", display, repo_root=repo_root)

    for pair, err_count in errors.items():
        total_count = totals.get(pair, 0)
        if err_count > total_count:
            raise ValueError(
                f"Invalid budget file '{display}': error count ({err_count}) exceeds total count "
                f"({total_count}) for ({pair[0]!r}, {pair[1]!r})."
            )

    return BudgetCounts(totals=totals, errors=errors)


def load_budget(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> BudgetCounts:
    """Parse a `.swiftlint-budget.json` (or legacy `.swiftlint-baseline.json`) into total & error counts."""
    payload, display = _load_json_payload(path, "budget file")
    if isinstance(payload, dict):
        return _parse_budget_object(payload, display, repo_root=repo_root)
    if isinstance(payload, list):
        return _parse_legacy_baseline_entries(payload, display, repo_root=repo_root)
    raise ValueError(
        f"Invalid budget file '{display}': expected a JSON object or array, got {type(payload).__name__}."
    )


def load_budget_counts(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a `.swiftlint-budget.json` (or legacy `.swiftlint-baseline.json`) into total `(file, rule_id)` counts."""
    return load_budget(path, repo_root=repo_root).totals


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


def load_swiftlint_report_budget(
    path: pathlib.Path | str,
    repo_root: pathlib.Path | None = None,
) -> BudgetCounts:
    """Parse a live `swiftlint lint --reporter json` report into total & error `(file, rule_id)` counts."""
    violations = load_swiftlint_report_violations(path, repo_root=repo_root)
    totals: Counter[Pair] = Counter()
    errors: Counter[Pair] = Counter()
    for v in violations:
        pair = (v.file, v.rule_id)
        totals[pair] += 1
        if v.is_error:
            errors[pair] += 1
    return BudgetCounts(totals=totals, errors=errors)


def load_swiftlint_report_counts(
    path: pathlib.Path | str,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a live `swiftlint lint --reporter json` report into total `(file, rule_id)` counts."""
    return load_swiftlint_report_budget(path, repo_root=repo_root).totals


def _coerce_budget(value: BudgetCounts | Counter[Pair]) -> BudgetCounts:
    if isinstance(value, BudgetCounts):
        return value
    return BudgetCounts(totals=value, errors=Counter())


def _counts_to_sorted_map(counts: Counter[Pair]) -> dict[str, dict[str, int]]:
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
    return files_sorted


def build_budget_document(
    counts: BudgetCounts | Counter[Pair],
    error_counts: Counter[Pair] | None = None,
) -> dict[str, Any]:
    """Build a deterministic, sorted `.swiftlint-budget.json` dictionary."""
    budget = _coerce_budget(counts)
    errors = error_counts if error_counts is not None else budget.errors
    return {
        "errors": _counts_to_sorted_map(errors),
        "files": _counts_to_sorted_map(budget.totals),
        "schemaVersion": SCHEMA_VERSION,
    }


def encode_budget(
    counts: BudgetCounts | Counter[Pair],
    error_counts: Counter[Pair] | None = None,
) -> str:
    """Serialize counts as deterministic, 2-space-indented, sorted JSON with trailing newline."""
    return json.dumps(build_budget_document(counts, error_counts=error_counts), indent=2, sort_keys=True) + "\n"


def write_budget_file(
    counts: BudgetCounts | Counter[Pair],
    output_path: pathlib.Path,
    error_counts: Counter[Pair] | None = None,
) -> None:
    """Write a sorted `.swiftlint-budget.json` file atomically-friendly in UTF-8."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(encode_budget(counts, error_counts=error_counts), encoding="utf-8")


def compare_baselines(
    base_counts: BudgetCounts | Counter[Pair],
    head_counts: BudgetCounts | Counter[Pair],
) -> ComparisonResult:
    """Compare base and head budget total & error counts per `(file, ruleIdentifier)` pair."""
    base = _coerce_budget(base_counts)
    head = _coerce_budget(head_counts)

    base_files = {file_path for file_path, _ in base.totals}
    head_files = {file_path for file_path, _ in head.totals}
    new_files = tuple(sorted(head_files - base_files))
    new_file_set = set(new_files)

    increases: list[Increase] = []
    for pair in sorted(head.totals):
        head_count = head.totals[pair]
        base_count = base.totals.get(pair, 0)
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

    error_increases: list[Increase] = []
    for pair in sorted(head.errors):
        head_err = head.errors[pair]
        base_err = base.errors.get(pair, 0)
        if head_err > base_err:
            file_path, rule_id = pair
            error_increases.append(
                Increase(
                    file=file_path,
                    rule_identifier=rule_id,
                    base_count=base_err,
                    head_count=head_err,
                    is_new_file=file_path in new_file_set,
                )
            )

    return ComparisonResult(
        base_total=sum(base.totals.values()),
        head_total=sum(head.totals.values()),
        increases=tuple(increases),
        new_files=new_files,
        base_errors=sum(base.errors.values()),
        head_errors=sum(head.errors.values()),
        error_increases=tuple(error_increases),
    )


compare_budgets = compare_baselines


def detect_shrinkable_entries(
    head_counts: BudgetCounts | Counter[Pair],
    live_counts: BudgetCounts | Counter[Pair],
) -> list[ShrinkableEntry]:
    """Find `(file, ruleIdentifier)` entries in budget whose total or error ceiling exceeds live counts."""
    head = _coerce_budget(head_counts)
    live = _coerce_budget(live_counts)
    shrinkable: list[ShrinkableEntry] = []
    all_pairs = sorted(set(head.totals) | set(head.errors))
    for pair in all_pairs:
        baseline_count = head.totals.get(pair, 0)
        live_count = live.totals.get(pair, 0)
        baseline_errors = head.errors.get(pair, 0)
        live_errors = live.errors.get(pair, 0)
        if baseline_count > live_count or baseline_errors > live_errors:
            file_path, rule_id = pair
            shrinkable.append(
                ShrinkableEntry(
                    file=file_path,
                    rule_identifier=rule_id,
                    baseline_count=baseline_count,
                    live_count=live_count,
                    baseline_errors=baseline_errors,
                    live_errors=live_errors,
                )
            )
    return shrinkable


def check_against_budget(
    budget_counts: BudgetCounts | Counter[Pair],
    violations: list[Violation],
    scoped_files: set[str] | None = None,
) -> CheckResult:
    """Evaluate live SwiftLint violations against per-(file, rule_id) total and error count budgets."""
    budget = _coerce_budget(budget_counts)
    budget_files = {file_path for file_path, _ in budget.totals}
    live_by_pair: dict[Pair, list[Violation]] = defaultdict(list)
    live_errors_by_pair: dict[Pair, list[Violation]] = defaultdict(list)

    for v in violations:
        if scoped_files is not None and v.file not in scoped_files:
            continue
        pair = (v.file, v.rule_id)
        live_by_pair[pair].append(v)
        if v.is_error:
            live_errors_by_pair[pair].append(v)

    live_totals: Counter[Pair] = Counter({pair: len(items) for pair, items in live_by_pair.items()})
    live_errors: Counter[Pair] = Counter(
        {pair: len(items) for pair, items in live_errors_by_pair.items() if items}
    )

    regressions: list[BudgetRegression] = []
    for pair in sorted(live_totals):
        live_count = live_totals[pair]
        budget_count = budget.totals.get(pair, 0)
        live_error_count = live_errors.get(pair, 0)
        budget_error_count = budget.errors.get(pair, 0)
        if live_count > budget_count or live_error_count > budget_error_count:
            file_path, rule_id = pair
            reported_violations = (
                tuple(live_by_pair[pair]) if live_count > budget_count else tuple(live_errors_by_pair[pair])
            )
            regressions.append(
                BudgetRegression(
                    file=file_path,
                    rule_id=rule_id,
                    budget_count=budget_count,
                    live_count=live_count,
                    is_new_file=file_path not in budget_files,
                    violations=reported_violations,
                    budget_error_count=budget_error_count,
                    live_error_count=live_error_count,
                )
            )

    live_budget = BudgetCounts(totals=live_totals, errors=live_errors)
    if scoped_files is not None:
        scoped_budget = BudgetCounts(
            totals=Counter({pair: count for pair, count in budget.totals.items() if pair[0] in scoped_files}),
            errors=Counter({pair: count for pair, count in budget.errors.items() if pair[0] in scoped_files}),
        )
        shrinkable = detect_shrinkable_entries(scoped_budget, live_budget)
        budget_total = sum(scoped_budget.totals.values())
        budget_error_total = sum(scoped_budget.errors.values())
    else:
        shrinkable = detect_shrinkable_entries(budget, live_budget)
        budget_total = sum(budget.totals.values())
        budget_error_total = sum(budget.errors.values())

    return CheckResult(
        budget_total=budget_total,
        live_total=sum(live_totals.values()),
        regressions=tuple(regressions),
        shrinkable=tuple(shrinkable),
        budget_errors=budget_error_total,
        live_errors=sum(live_errors.values()),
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
        base_budget = load_budget(base_path, repo_root=repo_root)
        head_budget = load_budget(head_path, repo_root=repo_root)
        live_budget = (
            load_swiftlint_report_budget(report_path, repo_root=repo_root)
            if report_path is not None
            else None
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    result = compare_baselines(base_budget, head_budget)

    if not result.passed:
        print(
            f"SwiftLint budget ratchet failed: {len(result.increases)} total-count and "
            f"{len(result.error_increases)} error-count (file, ruleIdentifier) pair(s) increased "
            f"(base total: {result.base_total} [{result.base_errors} errors], "
            f"head total: {result.head_total} [{result.head_errors} errors], "
            f"net: {result.net_delta:+d}, errors net: {result.error_net_delta:+d}).",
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
        for inc in result.error_increases:
            tag = " [NEW FILE]" if inc.is_new_file else ""
            print(
                f"  - {inc.file} | {inc.rule_identifier} [errors]: "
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
        err_note = (
            f"; errors reduced by {-result.error_net_delta} ({result.base_errors} -> {result.head_errors})"
            if result.error_net_delta < 0
            else f" (errors: {result.head_errors})"
        )
        print(
            f"SwiftLint budget ratchet passed: reduced by {-result.net_delta} "
            f"entry(ies) ({result.base_total} -> {result.head_total}){err_note}."
        )
    elif result.error_net_delta < 0:
        print(
            f"SwiftLint budget ratchet passed: errors reduced by {-result.error_net_delta} "
            f"({result.base_errors} -> {result.head_errors}; total unchanged at {result.head_total})."
        )
    else:
        print(
            f"SwiftLint budget ratchet passed: unchanged "
            f"({result.head_total} total entries, {result.head_errors} errors)."
        )

    if live_budget is not None:
        shrinkable = detect_shrinkable_entries(head_budget, live_budget)
        if shrinkable:
            total_prunable = sum(item.prunable for item in shrinkable)
            error_prunable = sum(item.prunable_errors for item in shrinkable)
            print(
                f"Stale budget entries detected: {total_prunable} entry(ies) "
                f"({error_prunable} error ceiling(s)) across "
                f"{len(shrinkable)} (file, ruleIdentifier) pair(s) can be pruned:"
            )
            for item in shrinkable:
                parts: list[str] = []
                if item.prunable > 0:
                    parts.append(
                        f"budget {item.baseline_count} -> live {item.live_count} (-{item.prunable})"
                    )
                if item.prunable_errors > 0:
                    parts.append(
                        f"errors {item.baseline_errors} -> live {item.live_errors} (-{item.prunable_errors})"
                    )
                print(f"  - {item.file} | {item.rule_identifier}: {', '.join(parts)}")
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
        budget = load_budget(budget_path, repo_root=repo_root)
        violations = load_swiftlint_report_violations(report_path, repo_root=repo_root)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    scoped_files: set[str] | None = None
    if scoped_file_args is not None:
        scoped_files = {_normalize_path(f, repo_root=repo_root) for f in scoped_file_args if f.strip()}

    result = check_against_budget(budget, violations, scoped_files=scoped_files)

    if not result.passed:
        print(
            f"SwiftLint budget check failed: {len(result.regressions)} "
            f"(file, rule_id) pair(s) exceeded .swiftlint-budget.json:",
            file=sys.stderr,
        )
        for reg in result.regressions:
            tag = " [NEW FILE]" if reg.is_new_file else ""
            if reg.total_exceeded and reg.error_exceeded:
                summary = (
                    f"budget {reg.budget_count} -> live {reg.live_count} (+{reg.delta}), "
                    f"errors {reg.budget_error_count} -> {reg.live_error_count} (+{reg.error_delta})"
                )
            elif reg.total_exceeded:
                summary = f"budget {reg.budget_count} -> live {reg.live_count} (+{reg.delta})"
            else:
                summary = (
                    f"error budget {reg.budget_error_count} -> live {reg.live_error_count} "
                    f"(+{reg.error_delta}) (total {reg.live_count}/{reg.budget_count})"
                )
            print(f"  {reg.file} | {reg.rule_id}: {summary}{tag}", file=sys.stderr)
            error_only = reg.error_exceeded and not reg.total_exceeded
            for v in reg.violations:
                reason_suffix = f" — {v.reason}" if v.reason else ""
                severity_tag = f" [{v.severity or 'Error'}]" if error_only else ""
                print(
                    f"    {v.file}:{v.line}:{v.column}: {v.rule_id}{severity_tag}{reason_suffix}",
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
        f"{result.live_total} live violation(s) within budget of {result.budget_total} "
        f"(errors: {result.live_errors}/{result.budget_errors})."
    )

    if result.shrinkable:
        total_prunable = sum(item.prunable for item in result.shrinkable)
        error_prunable = sum(item.prunable_errors for item in result.shrinkable)
        print(
            f"Note: {total_prunable} grandfathered violation(s) "
            f"({error_prunable} error ceiling(s)) across "
            f"{len(result.shrinkable)} (file, rule_id) pair(s) were fixed or downgraded "
            "and can be pruned from .swiftlint-budget.json with `--write-budget`."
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
        budget = load_swiftlint_report_budget(source_path, repo_root=repo_root)
        write_budget_file(budget, output_path)
    except (ValueError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    file_count = len({file_path for file_path, _ in budget.totals})
    print(
        f"Wrote {output_path}: {sum(budget.totals.values())} violation(s) "
        f"({sum(budget.errors.values())} error(s)) across "
        f"{file_count} file(s) and {len(budget.totals)} (file, rule_id) pair(s)."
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
