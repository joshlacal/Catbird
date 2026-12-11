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


def _load_json(path: Path | None) -> dict[str, Any] | None:
    if not path or not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def build_summary(
    title: str,
    marker: str,
    coverage_data: dict[str, Any] | None,
    summary_data: dict[str, Any] | None,
    results_data: dict[str, Any] | None,
    shard_manifests: list[dict[str, Any]],
) -> tuple[str, dict[str, Any]]:
    counts = _extract_test_counts(summary_data, results_data)
    coverage = _extract_coverage(coverage_data)

    status_badge = "PASS" if counts["failed"] == 0 and counts["total"] > 0 else "FAIL"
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
        lines.extend(
            [
                (
                    f"### Code Coverage: **{coverage['lineCoveragePercent']:.2f}%** "
                    f"(`{coverage['coveredLines']:,}` / `{coverage['executableLines']:,}` lines)"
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

    if shard_manifests:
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

    return "\n".join(lines).rstrip() + "\n", report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--title", default="Catbird iOS Test & Coverage Summary")
    parser.add_argument("--marker", default="<!-- catbird-pr-test-coverage-summary -->")
    parser.add_argument("--coverage-json", type=Path)
    parser.add_argument("--test-summary-json", type=Path)
    parser.add_argument("--test-results-json", type=Path)
    parser.add_argument("--shard-manifest", type=Path, action="append", default=[])
    parser.add_argument("--output-md", type=Path, required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    args = parser.parse_args(argv)

    manifests = [m for p in args.shard_manifest if (m := _load_json(p)) is not None]
    md, report = build_summary(
        title=args.title,
        marker=args.marker,
        coverage_data=_load_json(args.coverage_json),
        summary_data=_load_json(args.test_summary_json),
        results_data=_load_json(args.test_results_json),
        shard_manifests=manifests,
    )

    args.output_md.parent.mkdir(parents=True, exist_ok=True)
    args.output_md.write_text(md, encoding="utf-8")
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
