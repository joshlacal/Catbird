#!/usr/bin/env python3
"""Enforce a monotonic (zero-growth) ratchet on `.swiftlint-baseline.json`.

Compares a base SwiftLint baseline JSON file against a head baseline JSON file
per `(file, ruleIdentifier)` pair. Exits non-zero if any `(file, ruleIdentifier)`
count increases or if any new file appears in the head baseline.

Optionally accepts a live SwiftLint JSON report (`swiftlint lint --reporter json`)
via `--report` to detect stale baseline entries that can be pruned.

Uses only the Python 3 standard library so it runs on Linux and macOS runners
without third-party packages.

Usage:
  scripts/check_swiftlint_baseline.py --base BASE.json --head HEAD.json
  scripts/check_swiftlint_baseline.py --base BASE.json --head HEAD.json --report live.json
"""

from __future__ import annotations

import argparse
from collections import Counter
import dataclasses
import json
import pathlib
import sys
from typing import Iterable


Pair = tuple[str, str]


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
    while cleaned.startswith("./"):
        cleaned = cleaned[2:]
    return cleaned


def _load_json_array(path: pathlib.Path, label: str) -> list[object]:
    try:
        raw_text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ValueError(f"Failed to read {label} '{path}': {exc}") from exc

    try:
        payload = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        raise ValueError(
            f"Malformed JSON in {label} '{path}' (line {exc.lineno}, column {exc.colno}): {exc.msg}"
        ) from exc

    if not isinstance(payload, list):
        raise ValueError(
            f"Invalid {label} '{path}': expected a JSON array, got {type(payload).__name__}."
        )
    return payload


def load_baseline_counts(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a SwiftLint baseline JSON file into `(file, ruleIdentifier)` counts."""
    entries = _load_json_array(path, "baseline file")
    counts: Counter[Pair] = Counter()

    for idx, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{path}': expected an object."
            )
        violation = entry.get("violation")
        if not isinstance(violation, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{path}': missing 'violation' object."
            )
        location = violation.get("location")
        if not isinstance(location, dict):
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{path}': missing 'violation.location' object."
            )
        file_path = location.get("file")
        if not isinstance(file_path, str) or not file_path.strip():
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{path}': "
                "missing or empty 'violation.location.file' string."
            )
        rule_id = violation.get("ruleIdentifier")
        if not isinstance(rule_id, str) or not rule_id.strip():
            raise ValueError(
                f"Invalid baseline entry at index {idx} in '{path}': "
                "missing or empty 'violation.ruleIdentifier' string."
            )

        normalized_file = _normalize_path(file_path, repo_root=repo_root)
        counts[(normalized_file, rule_id.strip())] += 1

    return counts


def load_swiftlint_report_counts(
    path: pathlib.Path,
    repo_root: pathlib.Path | None = None,
) -> Counter[Pair]:
    """Parse a live `swiftlint lint --reporter json` report into `(file, rule_id)` counts.

    Also accepts baseline-formatted entries (`violation.location.file` +
    `violation.ruleIdentifier`) for convenience.
    """
    entries = _load_json_array(path, "SwiftLint report")
    counts: Counter[Pair] = Counter()

    for idx, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{path}': expected an object."
            )
        if "violation" in entry and isinstance(entry["violation"], dict):
            violation = entry["violation"]
            location = violation.get("location")
            file_path = location.get("file") if isinstance(location, dict) else None
            rule_id = violation.get("ruleIdentifier")
        else:
            file_path = entry.get("file")
            rule_id = entry.get("rule_id")

        if not isinstance(file_path, str) or not file_path.strip():
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{path}': missing 'file' string."
            )
        if not isinstance(rule_id, str) or not rule_id.strip():
            raise ValueError(
                f"Invalid SwiftLint report entry at index {idx} in '{path}': missing 'rule_id' string."
            )

        normalized_file = _normalize_path(file_path, repo_root=repo_root)
        counts[(normalized_file, rule_id.strip())] += 1

    return counts


def compare_baselines(
    base_counts: Counter[Pair],
    head_counts: Counter[Pair],
) -> ComparisonResult:
    """Compare base and head baseline counts per `(file, ruleIdentifier)` pair."""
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


def detect_shrinkable_entries(
    head_counts: Counter[Pair],
    live_counts: Counter[Pair],
) -> list[ShrinkableEntry]:
    """Find `(file, ruleIdentifier)` entries in head baseline that exceed live SwiftLint counts."""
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


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Check that `.swiftlint-baseline.json` did not grow per (file, ruleIdentifier) "
            "or add any new files compared to a base baseline."
        )
    )
    parser.add_argument(
        "--base",
        required=True,
        type=pathlib.Path,
        help="Path to the base `.swiftlint-baseline.json` file.",
    )
    parser.add_argument(
        "--head",
        required=True,
        type=pathlib.Path,
        help="Path to the head `.swiftlint-baseline.json` file.",
    )
    parser.add_argument(
        "--report",
        type=pathlib.Path,
        default=None,
        help=(
            "Optional path to a live `swiftlint lint --reporter json` report "
            "to detect stale baseline entries that can be pruned."
        ),
    )
    parser.add_argument(
        "--repo-root",
        type=pathlib.Path,
        default=None,
        help="Optional repository root used to normalize absolute paths in `--report`.",
    )
    parser.add_argument(
        "--fail-on-shrink",
        action="store_true",
        help="Exit non-zero if `--report` reveals stale baseline entries that can be pruned.",
    )
    return parser


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    repo_root = args.repo_root if args.repo_root is not None else pathlib.Path.cwd()

    try:
        base_counts = load_baseline_counts(args.base, repo_root=repo_root)
        head_counts = load_baseline_counts(args.head, repo_root=repo_root)
        live_counts = (
            load_swiftlint_report_counts(args.report, repo_root=repo_root)
            if args.report is not None
            else None
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    result = compare_baselines(base_counts, head_counts)

    if not result.passed:
        print(
            f"SwiftLint baseline ratchet failed: {len(result.increases)} "
            f"(file, ruleIdentifier) pair(s) increased "
            f"(base total: {result.base_total}, head total: {result.head_total}, "
            f"net: {result.net_delta:+d}).",
            file=sys.stderr,
        )
        if result.new_files:
            print(
                f"New file(s) added to baseline ({len(result.new_files)}): "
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
            "Fix the SwiftLint violations in code instead of adding entries to "
            ".swiftlint-baseline.json.",
            file=sys.stderr,
        )
        return 1

    if result.net_delta < 0:
        print(
            f"SwiftLint baseline ratchet passed: reduced by {-result.net_delta} "
            f"entry(ies) ({result.base_total} -> {result.head_total})."
        )
    else:
        print(
            f"SwiftLint baseline ratchet passed: unchanged "
            f"({result.head_total} total entries)."
        )

    if live_counts is not None:
        shrinkable = detect_shrinkable_entries(head_counts, live_counts)
        if shrinkable:
            total_prunable = sum(item.prunable for item in shrinkable)
            print(
                f"Stale baseline entries detected: {total_prunable} entry(ies) across "
                f"{len(shrinkable)} (file, ruleIdentifier) pair(s) can be pruned:"
            )
            for item in shrinkable:
                print(
                    f"  - {item.file} | {item.rule_identifier}: "
                    f"baseline {item.baseline_count} -> live {item.live_count} "
                    f"(-{item.prunable})"
                )
            print(
                "Run `swiftlint lint --write-baseline .swiftlint-baseline.json` "
                "to lock in the reduction."
            )
            if args.fail_on_shrink:
                return 1
        else:
            print("No stale baseline entries detected against live SwiftLint report.")

    return 0


if __name__ == "__main__":
    sys.exit(main())
