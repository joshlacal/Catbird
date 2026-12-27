#!/usr/bin/env python3
"""Parse xcodebuild logs for Swift slow type-checking warnings and enforce limits.

Enforces `-warn-long-expression-type-checking` and `-warn-long-function-bodies`
warnings emitted by `swiftc`. Supports a tracked JSON baseline so pre-existing
warnings do not block unrelated work while any new or worsened warning fails CI.
"""

from __future__ import annotations

import argparse
from collections import defaultdict
import dataclasses
import json
import math
import os
from pathlib import Path
import re
import sys
from typing import Any

ANSI_ESCAPE_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
TYPECHECK_WARNING_RE = re.compile(
    r"^(?P<file>.+?):(?P<line>\d+):(?P<column>\d+):\s+warning:\s+"
    r"(?P<subject>.+?)\s+took\s+(?P<duration_ms>\d+(?:\.\d+)?)ms\s+"
    r"to type-check\s+\(limit:\s*(?P<limit_ms>\d+(?:\.\d+)?)\s*ms\)\s*$"
)


@dataclasses.dataclass(frozen=True)
class TypecheckWarning:
    file: str
    line: int
    column: int
    kind: str  # "expression" | "function"
    symbol: str
    duration_ms: float
    limit_ms: float

    @property
    def baseline_key(self) -> str:
        if self.kind == "expression":
            return f"{self.file}::expression"
        return f"{self.file}::function::{self.symbol}"

    @property
    def duration_ms_rounded(self) -> int:
        return int(math.ceil(self.duration_ms))

    def to_dict(self) -> dict[str, Any]:
        return {
            "file": self.file,
            "line": self.line,
            "column": self.column,
            "kind": self.kind,
            "symbol": self.symbol,
            "durationMs": self.duration_ms_rounded,
            "limitMs": int(round(self.limit_ms)),
            "baselineKey": self.baseline_key,
        }


def _normalize_path(raw_path: str, repo_root: Path | None, include_external: bool) -> str | None:
    cleaned = raw_path.strip()
    if not cleaned:
        return None

    if not os.path.isabs(cleaned):
        return Path(os.path.normpath(cleaned)).as_posix()

    if repo_root is None:
        return Path(os.path.normpath(cleaned)).as_posix()

    candidate_roots = [repo_root]
    try:
        resolved_root = repo_root.resolve()
        if resolved_root != repo_root:
            candidate_roots.append(resolved_root)
    except OSError:
        pass

    candidate_paths = [Path(os.path.normpath(cleaned))]
    try:
        resolved_path = Path(cleaned).resolve()
        if resolved_path != candidate_paths[0]:
            candidate_paths.append(resolved_path)
    except OSError:
        pass

    for path_obj in candidate_paths:
        for root_obj in candidate_roots:
            try:
                return path_obj.relative_to(root_obj).as_posix()
            except ValueError:
                continue

    if include_external:
        return Path(os.path.normpath(cleaned)).as_posix()
    return None


def parse_log_text(
    text: str,
    *,
    repo_root: Path | None = None,
    include_external: bool = False,
    threshold_ms: int = 200,
) -> list[TypecheckWarning]:
    """Extract deduplicated slow type-checking warnings above threshold_ms."""
    dedup: dict[tuple[str, int, int, str, str], TypecheckWarning] = {}

    for raw_line in text.splitlines():
        line = ANSI_ESCAPE_RE.sub("", raw_line).strip()
        if "to type-check" not in line or ": warning:" not in line:
            continue
        match = TYPECHECK_WARNING_RE.match(line)
        if not match:
            continue

        norm_file = _normalize_path(match.group("file"), repo_root, include_external)
        if norm_file is None:
            continue

        duration_ms = float(match.group("duration_ms"))
        limit_ms = float(match.group("limit_ms"))
        if duration_ms < threshold_ms:
            continue

        subject = match.group("subject").strip()
        if subject == "expression":
            kind = "expression"
            symbol = "expression"
        else:
            kind = "function"
            symbol = subject

        warning = TypecheckWarning(
            file=norm_file,
            line=int(match.group("line")),
            column=int(match.group("column")),
            kind=kind,
            symbol=symbol,
            duration_ms=duration_ms,
            limit_ms=limit_ms,
        )
        key = (warning.file, warning.line, warning.column, warning.kind, warning.symbol)
        existing = dedup.get(key)
        if existing is None or warning.duration_ms > existing.duration_ms:
            dedup[key] = warning

    return sorted(
        dedup.values(),
        key=lambda w: (-w.duration_ms, w.file, w.line, w.column, w.symbol),
    )


def load_baseline(path: Path | None) -> dict[str, Any]:
    if path is None or not path.is_file():
        return {"thresholdMs": 200, "toleranceMs": 0, "reportOnly": False, "entries": {}}
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Baseline file {path} must contain a JSON object")
    entries = data.get("entries")
    if entries is None:
        entries = {}
    if not isinstance(entries, dict):
        raise ValueError(f"Baseline file {path} 'entries' must be a JSON object")
    return {
        "thresholdMs": int(data.get("thresholdMs", 200)),
        "toleranceMs": int(data.get("toleranceMs", 0)),
        "reportOnly": bool(data.get("reportOnly", False)),
        "entries": entries,
    }


def build_baseline_entries(warnings: list[TypecheckWarning]) -> dict[str, dict[str, int]]:
    grouped: dict[str, list[TypecheckWarning]] = defaultdict(list)
    for warning in warnings:
        grouped[warning.baseline_key].append(warning)
    return {
        key: {
            "count": len(items),
            "maxMs": max(w.duration_ms_rounded for w in items),
        }
        for key, items in sorted(grouped.items())
    }


def evaluate_warnings(
    warnings: list[TypecheckWarning],
    *,
    baseline_entries: dict[str, dict[str, Any]],
    threshold_ms: int,
    tolerance_ms: int,
    max_duration_ms: int | None = None,
    report_only: bool = False,
) -> dict[str, Any]:
    """Compare warnings against baseline entries and ceilings."""
    grouped: dict[str, list[TypecheckWarning]] = defaultdict(list)
    for warning in warnings:
        grouped[warning.baseline_key].append(warning)

    violations: list[dict[str, Any]] = []
    baselined: list[dict[str, Any]] = []

    for key, items in grouped.items():
        # Sort slowest first so the worst offenders are flagged if count exceeds baseline.
        items_sorted = sorted(items, key=lambda w: (-w.duration_ms, w.line, w.column))
        base = baseline_entries.get(key)
        base_count = int(base.get("count", 0)) if isinstance(base, dict) else 0
        base_max_ms = int(base.get("maxMs", 0)) if isinstance(base, dict) else 0
        allowed_ms = base_max_ms + tolerance_ms

        for idx, warning in enumerate(items_sorted):
            entry = warning.to_dict()
            duration = warning.duration_ms_rounded

            if max_duration_ms is not None and duration > max_duration_ms:
                entry["reason"] = "exceeds_ceiling"
                entry["detail"] = f"{duration}ms exceeds hard ceiling ({max_duration_ms}ms)"
                violations.append(entry)
                continue

            if base is None:
                entry["reason"] = "new"
                entry["detail"] = f"{duration}ms exceeds {threshold_ms}ms threshold (not baselined)"
                violations.append(entry)
            elif duration > allowed_ms:
                entry["reason"] = "worsened"
                entry["baselineMaxMs"] = base_max_ms
                entry["detail"] = (
                    f"{duration}ms exceeds baseline {base_max_ms}ms"
                    + (f" (+{tolerance_ms}ms tolerance)" if tolerance_ms > 0 else "")
                )
                violations.append(entry)
            elif idx >= base_count:
                entry["reason"] = "new_occurrence"
                entry["baselineCount"] = base_count
                entry["detail"] = (
                    f"occurrence #{idx + 1} exceeds baseline count ({base_count}) for {key}"
                )
                violations.append(entry)
            else:
                entry["reason"] = "baselined"
                entry["baselineMaxMs"] = base_max_ms
                entry["detail"] = f"within baseline ({base_max_ms}ms)"
                baselined.append(entry)

    violations.sort(key=lambda item: (-item["durationMs"], item["file"], item["line"]))
    baselined.sort(key=lambda item: (-item["durationMs"], item["file"], item["line"]))

    status = ("WARN" if report_only else "FAIL") if violations else "PASS"
    return {
        "status": status,
        "reportOnly": report_only,
        "thresholdMs": threshold_ms,
        "toleranceMs": tolerance_ms,
        "maxDurationMs": max_duration_ms,
        "totalWarnings": len(warnings),
        "violationCount": len(violations),
        "baselinedCount": len(baselined),
        "violations": violations,
        "baselined": baselined,
    }


def render_markdown(report: dict[str, Any], *, max_rows: int = 15) -> str:
    status = report["status"]
    report_only = bool(report.get("reportOnly", False))
    threshold_ms = report["thresholdMs"]
    total = report["totalWarnings"]
    violation_count = report["violationCount"]
    baselined_count = report["baselinedCount"]

    mode_suffix = " (report-only)" if report_only else ""
    lines = [
        f"### Swift Type-Check Warnings: **{status}**{mode_suffix}",
        "",
        (
            f"Threshold: `{threshold_ms}ms` · "
            f"**{violation_count}** new/worsened · "
            f"**{baselined_count}** baselined · "
            f"**{total}** total"
        ),
        "",
    ]

    if report_only:
        lines.extend(
            [
                "_Report-only mode: warnings are reported without failing CI until `.github/ci/typecheck-warnings-baseline.json` is seeded._",
                "",
            ]
        )

    if total == 0:
        lines.append(f"_No Swift type-checking warnings exceeded the `{threshold_ms}ms` threshold._")
        return "\n".join(lines) + "\n"

    rows = report["violations"] + report["baselined"]
    lines.extend(
        [
            "| Status | Location | Kind / Symbol | Duration | Detail |",
            "| --- | --- | --- | ---: | --- |",
        ]
    )
    unbaselined_badge = "WARN" if report_only else "FAIL"
    for item in rows[:max_rows]:
        badge = unbaselined_badge if item["reason"] != "baselined" else "BASELINED"
        location = f"`{item['file']}:{item['line']}`"
        symbol = item["symbol"].replace("|", "\\|")
        lines.append(
            f"| {badge} | {location} | `{symbol}` | {item['durationMs']}ms | {item['detail']} |"
        )
    if len(rows) > max_rows:
        lines.append("")
        lines.append(f"_Showing {max_rows} of {len(rows)} warnings._")

    return "\n".join(lines) + "\n"


def emit_github_annotations(report: dict[str, Any]) -> None:
    level = "warning" if report.get("reportOnly") else "error"
    for item in report["violations"]:
        print(
            f"::{level} file={item['file']},line={item['line']},col={item['column']}::"
            f"Swift type-checking warning ({item['symbol']}): {item['detail']}"
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--log",
        type=Path,
        action="append",
        required=True,
        help="Path to xcodebuild log file (repeatable).",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=None,
        help="Repository root used to normalize file paths and exclude external dependencies.",
    )
    parser.add_argument(
        "--include-external",
        action="store_true",
        help="Include warnings outside --repo-root (for example SourcePackages).",
    )
    parser.add_argument(
        "--baseline",
        type=Path,
        default=None,
        help="Optional baseline JSON file of grandfathered slow type-checking warnings.",
    )
    parser.add_argument(
        "--threshold-ms",
        type=int,
        default=None,
        help="Minimum warning duration in milliseconds to enforce (default: baseline or 200).",
    )
    parser.add_argument(
        "--tolerance-ms",
        type=int,
        default=None,
        help="Allowed jitter in milliseconds above a baselined duration (default: baseline or 0).",
    )
    parser.add_argument(
        "--max-duration-ms",
        type=int,
        default=None,
        help="Optional hard ceiling in milliseconds that fails even if baselined.",
    )
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument(
        "--write-baseline",
        type=Path,
        default=None,
        help="Write observed warnings to the given baseline JSON path and exit 0.",
    )
    parser.add_argument(
        "--report-only",
        action="store_true",
        help="Report warnings without failing (exit 0 and emit ::warning annotations).",
    )
    parser.add_argument(
        "--no-annotations",
        action="store_true",
        help="Do not emit GitHub Actions ::error/::warning annotations.",
    )
    args = parser.parse_args(argv)

    missing_logs = [p for p in args.log if not p.is_file()]
    if missing_logs:
        missing_str = ", ".join(str(p) for p in missing_logs)
        print(f"Error: build log not found: {missing_str}", file=sys.stderr)
        return 2

    baseline = load_baseline(args.baseline)
    threshold_ms = args.threshold_ms if args.threshold_ms is not None else baseline["thresholdMs"]
    tolerance_ms = args.tolerance_ms if args.tolerance_ms is not None else baseline["toleranceMs"]
    report_only = bool(args.report_only or baseline["reportOnly"])

    combined_text = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in args.log)
    warnings = parse_log_text(
        combined_text,
        repo_root=args.repo_root,
        include_external=args.include_external,
        threshold_ms=threshold_ms,
    )

    if args.write_baseline is not None:
        payload = {
            "thresholdMs": threshold_ms,
            "toleranceMs": tolerance_ms,
            "reportOnly": False,
            "entries": build_baseline_entries(warnings),
        }
        args.write_baseline.parent.mkdir(parents=True, exist_ok=True)
        args.write_baseline.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
        print(
            f"Wrote {len(payload['entries'])} baseline entry(ies) to {args.write_baseline}"
        )
        return 0

    report = evaluate_warnings(
        warnings,
        baseline_entries=baseline["entries"],
        threshold_ms=threshold_ms,
        tolerance_ms=tolerance_ms,
        max_duration_ms=args.max_duration_ms,
        report_only=report_only,
    )
    markdown = render_markdown(report)

    if args.output_json is not None:
        args.output_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if args.output_md is not None:
        args.output_md.parent.mkdir(parents=True, exist_ok=True)
        args.output_md.write_text(markdown, encoding="utf-8")

    if not args.no_annotations:
        emit_github_annotations(report)

    print(
        f"Swift type-check warning check: {report['status']} "
        f"(threshold={threshold_ms}ms, total={report['totalWarnings']}, "
        f"violations={report['violationCount']}, baselined={report['baselinedCount']})"
    )
    return 1 if report["status"] == "FAIL" else 0


if __name__ == "__main__":
    raise SystemExit(main())
