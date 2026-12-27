#!/usr/bin/env python3
"""Summarize merged xcresult test results and xccov code coverage for CI."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


def _extract_test_counts(
    summary_data: dict[str, Any] | None,
    results_data: dict[str, Any] | None,
) -> dict[str, int]:
    if summary_data:
        passed = int(summary_data.get("passedTests", 0))
        failed = int(summary_data.get("failedTests", 0))
        skipped = int(summary_data.get("skippedTests", 0))
        expected_failures = int(summary_data.get("expectedFailures", 0))
        total = int(
            summary_data.get("totalTestCount", passed + failed + skipped + expected_failures)
        )
        return {
            "total": total,
            "passed": passed,
            "failed": failed,
            "skipped": skipped,
            "expectedFailures": expected_failures,
        }

    counts = {"total": 0, "passed": 0, "failed": 0, "skipped": 0, "expectedFailures": 0}
    if not results_data:
        return counts

    def walk(obj: Any) -> None:
        if isinstance(obj, list):
            for item in obj:
                walk(item)
            return
        if not isinstance(obj, dict):
            return
        if obj.get("nodeType") == "Test Case":
            counts["total"] += 1
            result = str(obj.get("result") or "")
            if result == "Passed":
                counts["passed"] += 1
            elif result == "Skipped":
                counts["skipped"] += 1
            elif result == "Expected Failure":
                counts["expectedFailures"] += 1
            else:
                counts["failed"] += 1
        for val in obj.values():
            if isinstance(val, (dict, list)):
                walk(val)

    walk(results_data)
    return counts


def _extract_coverage(coverage_data: dict[str, Any] | None) -> dict[str, Any]:
    if not coverage_data:
        return {
            "available": False,
            "lineCoverage": 0.0,
            "coveredLines": 0,
            "executableLines": 0,
            "targets": [],
        }

    targets_out: list[dict[str, Any]] = []
    for target in coverage_data.get("targets") or []:
        if not isinstance(target, dict):
            continue
        name = str(target.get("name") or "Unknown")
        covered = int(target.get("coveredLines", 0))
        executable = int(target.get("executableLines", 0))
        pct = (
            float(target["lineCoverage"]) * 100.0
            if "lineCoverage" in target
            else ((covered / executable) * 100.0 if executable > 0 else 0.0)
        )
        targets_out.append(
            {
                "name": name,
                "coveredLines": covered,
                "executableLines": executable,
                "lineCoveragePercent": round(pct, 2),
                "fileCount": len(target.get("files") or []),
            }
        )

    # Show Catbird.app first, then sort remaining by executable lines descending
    targets_out.sort(key=lambda t: (0 if t["name"] == "Catbird.app" else 1, -t["executableLines"], t["name"]))

    overall_covered = int(coverage_data.get("coveredLines", 0))
    overall_exec = int(coverage_data.get("executableLines", 0))
    overall_pct = (
        float(coverage_data["lineCoverage"]) * 100.0
        if "lineCoverage" in coverage_data
        else ((overall_covered / overall_exec) * 100.0 if overall_exec > 0 else 0.0)
    )

    return {
        "available": True,
        "lineCoveragePercent": round(overall_pct, 2),
        "coveredLines": overall_covered,
        "executableLines": overall_exec,
        "targets": targets_out,
    }


def _merge_coverage_reports(reports: list[dict[str, Any]]) -> dict[str, Any] | None:
    """Merge multiple per-shard `xccov view --report --json` payloads without macOS/xccov.

    Each shard covers a disjoint set of tests, but two shards can execute
    overlapping lines of the same production file/function. Taking the max
    coveredLines per (target, file, function) — or per (target, file) when
    function entries are absent — yields a conservative lower-bound union that
    never exceeds executableLines.
    """
    valid = [r for r in reports if isinstance(r, dict)]
    if not valid:
        return None
    if len(valid) == 1:
        return valid[0]

    # target_name -> {"files": {file_key: {"functions": {fn_key: [cov, exec]}, "cov": int, "exec": int}}, "cov": int, "exec": int}
    merged_targets: dict[str, dict[str, Any]] = {}
    for report in valid:
        for target in report.get("targets") or []:
            if not isinstance(target, dict):
                continue
            tname = str(target.get("name") or "Unknown")
            entry = merged_targets.setdefault(
                tname,
                {"files": {}, "cov": 0, "exec": 0},
            )
            entry["cov"] = max(entry["cov"], int(target.get("coveredLines", 0)))
            entry["exec"] = max(entry["exec"], int(target.get("executableLines", 0)))

            for file_obj in target.get("files") or []:
                if not isinstance(file_obj, dict):
                    continue
                fkey = str(file_obj.get("path") or file_obj.get("name") or "")
                if not fkey:
                    continue
                fentry = entry["files"].setdefault(
                    fkey,
                    {"name": str(file_obj.get("name") or fkey), "functions": {}, "cov": 0, "exec": 0},
                )
                fentry["cov"] = max(fentry["cov"], int(file_obj.get("coveredLines", 0)))
                fentry["exec"] = max(fentry["exec"], int(file_obj.get("executableLines", 0)))

                for fn_obj in file_obj.get("functions") or []:
                    if not isinstance(fn_obj, dict):
                        continue
                    fn_key = f"{fn_obj.get('name') or ''}@{fn_obj.get('lineNumber', 0)}"
                    prev_cov, prev_exec = fentry["functions"].get(fn_key, (0, 0))
                    fentry["functions"][fn_key] = (
                        max(prev_cov, int(fn_obj.get("coveredLines", 0))),
                        max(prev_exec, int(fn_obj.get("executableLines", 0))),
                    )

    targets_list: list[dict[str, Any]] = []
    total_covered = 0
    total_exec = 0

    for tname, entry in merged_targets.items():
        files_out: list[dict[str, Any]] = []
        if entry["files"]:
            t_cov = 0
            t_exec = 0
            for fkey, fentry in entry["files"].items():
                if fentry["functions"]:
                    f_cov = sum(cov for cov, _ in fentry["functions"].values())
                    f_exec = sum(ex for _, ex in fentry["functions"].values())
                    f_cov = min(f_cov, f_exec)
                else:
                    f_cov = min(fentry["cov"], fentry["exec"])
                    f_exec = fentry["exec"]
                t_cov += f_cov
                t_exec += f_exec
                files_out.append(
                    {
                        "name": fentry["name"],
                        "path": fkey,
                        "coveredLines": f_cov,
                        "executableLines": f_exec,
                        "lineCoverage": (f_cov / f_exec) if f_exec > 0 else 0.0,
                    }
                )
            # Keep target-level executable/covered lines consistent when files had zero metadata
            if t_exec == 0 and entry["exec"] > 0:
                t_cov = min(entry["cov"], entry["exec"])
                t_exec = entry["exec"]
        else:
            t_cov = min(entry["cov"], entry["exec"])
            t_exec = entry["exec"]

        total_covered += t_cov
        total_exec += t_exec
        targets_list.append(
            {
                "name": tname,
                "coveredLines": t_cov,
                "executableLines": t_exec,
                "lineCoverage": (t_cov / t_exec) if t_exec > 0 else 0.0,
                "files": files_out,
            }
        )

    return {
        "coveredLines": total_covered,
        "executableLines": total_exec,
        "lineCoverage": (total_covered / total_exec) if total_exec > 0 else 0.0,
        "targets": targets_list,
    }


def _aggregate_test_counts(
    summary_reports: list[dict[str, Any]],
    results_reports: list[dict[str, Any]],
) -> dict[str, int]:
    totals = {"total": 0, "passed": 0, "failed": 0, "skipped": 0, "expectedFailures": 0}
    if summary_reports:
        for report in summary_reports:
            c = _extract_test_counts(report, None)
            for key in totals:
                totals[key] += c[key]
        return totals
    for report in results_reports:
        c = _extract_test_counts(None, report)
        for key in totals:
            totals[key] += c[key]
    return totals


def _load_json(path: Path | None) -> dict[str, Any] | None:
    if not path or not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def _render_typecheck_section(typecheck_warnings: dict[str, Any], max_rows: int = 15) -> list[str]:
    status = str(typecheck_warnings.get("status") or "UNKNOWN")
    report_only = bool(typecheck_warnings.get("reportOnly", False))
    threshold_ms = int(typecheck_warnings.get("thresholdMs", 200))
    total = int(typecheck_warnings.get("totalWarnings", 0))
    violation_count = int(typecheck_warnings.get("violationCount", 0))
    baselined_count = int(typecheck_warnings.get("baselinedCount", 0))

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
        lines.extend(
            [
                f"_No Swift type-checking warnings exceeded the `{threshold_ms}ms` threshold._",
                "",
            ]
        )
        return lines

    rows = list(typecheck_warnings.get("violations") or []) + list(
        typecheck_warnings.get("baselined") or []
    )
    lines.extend(
        [
            "| Status | Location | Kind / Symbol | Duration | Detail |",
            "| --- | --- | --- | ---: | --- |",
        ]
    )
    unbaselined_badge = "WARN" if report_only else "FAIL"
    for item in rows[:max_rows]:
        badge = unbaselined_badge if item.get("reason") != "baselined" else "BASELINED"
        location = f"`{item.get('file', '')}:{item.get('line', 0)}`"
        symbol = str(item.get("symbol") or item.get("kind") or "expression").replace("|", "\\|")
        duration = item.get("durationMs", 0)
        detail = str(item.get("detail") or "")
        lines.append(f"| {badge} | {location} | `{symbol}` | {duration}ms | {detail} |")
    if len(rows) > max_rows:
        lines.append("")
        lines.append(f"_Showing {max_rows} of {len(rows)} warnings._")
    lines.append("")
    return lines


def build_summary(
    title: str,
    marker: str,
    coverage_data: dict[str, Any] | list[dict[str, Any]] | None,
    summary_data: dict[str, Any] | list[dict[str, Any]] | None,
    results_data: dict[str, Any] | list[dict[str, Any]] | None,
    shard_manifests: list[dict[str, Any]],
    typecheck_warnings: dict[str, Any] | None = None,
) -> tuple[str, dict[str, Any]]:
    summary_list = (
        [s for s in summary_data if s is not None]
        if isinstance(summary_data, list)
        else ([summary_data] if summary_data is not None else [])
    )
    results_list = (
        [r for r in results_data if r is not None]
        if isinstance(results_data, list)
        else ([results_data] if results_data is not None else [])
    )
    coverage_list = (
        [c for c in coverage_data if c is not None]
        if isinstance(coverage_data, list)
        else ([coverage_data] if coverage_data is not None else [])
    )

    counts = _aggregate_test_counts(summary_list, results_list)
    merged_coverage = _merge_coverage_reports(coverage_list)
    coverage = _extract_coverage(merged_coverage)
    coverage_aggregated = len(coverage_list) > 1

    typecheck_failed = bool(
        typecheck_warnings is not None and typecheck_warnings.get("status") == "FAIL"
    )
    status_badge = (
        "PASS" if counts["failed"] == 0 and counts["total"] > 0 and not typecheck_failed else "FAIL"
    )
    lines: list[str] = [
        marker,
        f"## {title}",
        "",
        (
            f"**Status:** {status_badge} · "
            f"**{counts['passed']}** passed · "
            f"**{counts['failed']}** failed · "
            f"**{counts['skipped']}** skipped "
            f"({counts['total']} total)"
        ),
        "",
    ]

    if coverage["available"]:
        note = " _(aggregated across shards)_" if coverage_aggregated else ""
        lines.extend(
            [
                (
                    f"### Code Coverage: **{coverage['lineCoveragePercent']:.2f}%** "
                    f"(`{coverage['coveredLines']:,}` / `{coverage['executableLines']:,}` lines){note}"
                ),
                "",
                "| Target | Line Coverage | Covered / Executable Lines | Files |",
                "| --- | ---: | ---: | ---: |",
            ]
        )
        for t in coverage["targets"][:15]:
            lines.append(
                f"| `{t['name']}` | {t['lineCoveragePercent']:.2f}% | "
                f"{t['coveredLines']:,} / {t['executableLines']:,} | {t['fileCount']} |"
            )
        lines.append("")
    else:
        lines.extend(["### Code Coverage", "", "_No `xccov` coverage report was generated._", ""])

    if typecheck_warnings is not None:
        lines.extend(_render_typecheck_section(typecheck_warnings))

    if shard_manifests:
        has_durations = any(
            "estimatedDurationSeconds" in stats
            for manifest in shard_manifests
            for stats in (manifest.get("shardStats") or {}).values()
        )
        if has_durations:
            lines.extend(
                [
                    "### Shard Distribution",
                    "",
                    "| Target | Shard | Suites | Estimated Tests | Est. Duration | Discovery |",
                    "| --- | --- | ---: | ---: | ---: | --- |",
                ]
            )
            for manifest in shard_manifests:
                target = manifest.get("target", "Unknown")
                source = manifest.get("discoverySource", "unknown")
                for shard_name, stats in (manifest.get("shardStats") or {}).items():
                    dur_val = stats.get("estimatedDurationSeconds")
                    dur_str = f"{dur_val:.1f}s" if isinstance(dur_val, (int, float)) else "-"
                    lines.append(
                        f"| `{target}` | `{shard_name}` | {stats.get('suites', 0)} | "
                        f"{stats.get('estimatedTests', 0)} | {dur_str} | `{source}` |"
                    )
        else:
            lines.extend(
                [
                    "### Shard Distribution",
                    "",
                    "| Target | Shard | Suites | Estimated Tests | Discovery |",
                    "| --- | --- | ---: | ---: | --- |",
                ]
            )
            for manifest in shard_manifests:
                target = manifest.get("target", "Unknown")
                source = manifest.get("discoverySource", "unknown")
                for shard_name, stats in (manifest.get("shardStats") or {}).items():
                    lines.append(
                        f"| `{target}` | `{shard_name}` | {stats.get('suites', 0)} | "
                        f"{stats.get('estimatedTests', 0)} | `{source}` |"
                    )
        lines.append("")

    report = {
        "title": title,
        "status": status_badge,
        "tests": counts,
        "coverage": coverage,
        "coverageAggregatedAcrossShards": coverage_aggregated,
        "shards": [
            {
                "target": m.get("target"),
                "totalSuites": m.get("totalSuites"),
                "totalEstimatedTests": m.get("totalEstimatedTests"),
                "discoverySource": m.get("discoverySource"),
                "shardStats": m.get("shardStats"),
            }
            for m in shard_manifests
        ],
    }

    if typecheck_warnings is not None:
        report["typecheckWarnings"] = typecheck_warnings

    return "\n".join(lines).rstrip() + "\n", report


def build_timing_profile(results_reports: list[dict[str, Any]]) -> dict[str, Any]:
    """Aggregate per-suite durations from xcresult test-results JSON payloads."""
    from shard_tests import extract_suite_durations_from_xcresult

    suites: dict[str, float] = {}
    for report in results_reports:
        extracted = extract_suite_durations_from_xcresult(report, target=None)
        for suite_id, dur in extracted.items():
            suites[suite_id] = round(max(suites.get(suite_id, 0.0), dur), 3)

    sorted_suites = dict(sorted(suites.items(), key=lambda item: (-item[1], item[0])))
    return {
        "version": 1,
        "defaultSecondsPerTest": 0.5,
        "suites": sorted_suites,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--title", default="Catbird iOS Test & Coverage Summary")
    parser.add_argument("--marker", default="<!-- catbird-pr-test-coverage-summary -->")
    parser.add_argument("--coverage-json", type=Path, action="append", default=[])
    parser.add_argument("--test-summary-json", type=Path, action="append", default=[])
    parser.add_argument("--test-results-json", type=Path, action="append", default=[])
    parser.add_argument("--shard-manifest", type=Path, action="append", default=[])
    parser.add_argument("--typecheck-warnings-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument(
        "--output-timings-json",
        type=Path,
        default=None,
        help="Optional output path for aggregated per-suite historical timing profile JSON",
    )
    args = parser.parse_args(argv)

    manifests = [m for p in args.shard_manifest if (m := _load_json(p)) is not None]
    coverages = [c for p in args.coverage_json if (c := _load_json(p)) is not None]
    summaries = [s for p in args.test_summary_json if (s := _load_json(p)) is not None]
    results = [r for p in args.test_results_json if (r := _load_json(p)) is not None]
    typecheck_warnings = _load_json(args.typecheck_warnings_json)
    md, report = build_summary(
        title=args.title,
        marker=args.marker,
        coverage_data=coverages,
        summary_data=summaries,
        results_data=results,
        shard_manifests=manifests,
        typecheck_warnings=typecheck_warnings,
    )

    args.output_md.parent.mkdir(parents=True, exist_ok=True)
    args.output_md.write_text(md, encoding="utf-8")
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    if args.output_timings_json is not None:
        timings = build_timing_profile(results)
        args.output_timings_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_timings_json.write_text(json.dumps(timings, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
