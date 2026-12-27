#!/usr/bin/env python3
"""Monotonic Periphery dead-code baseline checker for Catbird.

Compares Periphery JSON output (`periphery scan --format json`) against a
committed monotonic baseline (`.periphery-baseline.json`) so pull requests
cannot introduce new unreferenced Swift declarations without being blocked,
while pre-existing unrelated dead declarations remain grandfathered.

Modes:
  --check            Compare Periphery JSON report against --baseline.
                     When the baseline has `initialized: false` and scoped files
                     are provided (e.g. PR-changed Swift files), enforces zero
                     new unused declarations in the scoped files.
  --write-baseline   Write a sorted, deterministic `.periphery-baseline.json`
                     from a Periphery JSON report (`initialized: true`).
  --diff-budgets A B Compare two baseline files and fail if B increases any
                     `(file, symbol)` ceiling over A.

Uses only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import collections
import dataclasses
import json
import pathlib
import sys
from typing import Any

SCHEMA_VERSION = 1


@dataclasses.dataclass(frozen=True)
class Finding:
    file: str
    line: int
    column: int
    kind: str
    name: str
    hints: tuple[str, ...]

    @property
    def symbol_key(self) -> str:
        hints_str = ",".join(self.hints) if self.hints else "unused"
        return f"{self.kind}:{self.name}:{hints_str}"


def parse_location(raw_location: str, root: pathlib.Path) -> tuple[str, int, int]:
    """Normalize a Periphery `path:line:column` location to a repo-relative path."""
    path_str = raw_location
    line = 1
    col = 1

    parts = raw_location.rsplit(":", 2)
    if len(parts) == 3 and parts[1].isdigit() and parts[2].isdigit():
        path_str, line, col = parts[0], int(parts[1]), int(parts[2])
    else:
        parts2 = raw_location.rsplit(":", 1)
        if len(parts2) == 2 and parts2[1].isdigit():
            path_str, line = parts2[0], int(parts2[1])

    normalized = path_str.replace("\\", "/")
    root_resolved = root.resolve().as_posix().rstrip("/")
    candidate = pathlib.Path(normalized)
    if candidate.is_absolute():
        resolved_str = candidate.resolve().as_posix()
        if resolved_str.startswith(root_resolved + "/"):
            rel = resolved_str[len(root_resolved) + 1 :]
        elif normalized.startswith(root_resolved + "/"):
            rel = normalized[len(root_resolved) + 1 :]
        else:
            rel = normalized.lstrip("/")
    else:
        rel = normalized.lstrip("./")
    return rel, line, col


def parse_periphery_report(
    report_data: list[dict[str, Any]],
    root: pathlib.Path,
    target_prefix: str = "Catbird/",
) -> list[Finding]:
    """Parse Periphery JSON entries into normalized Finding records."""
    findings: list[Finding] = []
    for entry in report_data:
        raw_loc = str(entry.get("location", "")).strip()
        if not raw_loc:
            continue
        rel_file, line, col = parse_location(raw_loc, root)
        if target_prefix and not rel_file.startswith(target_prefix):
            continue
        kind = str(entry.get("kind", "unknown")).strip() or "unknown"
        name = str(entry.get("name", "<anonymous>")).strip() or "<anonymous>"
        raw_hints = entry.get("hints") or []
        hints = tuple(sorted(str(h) for h in raw_hints if str(h)))
        findings.append(
            Finding(
                file=rel_file,
                line=line,
                column=col,
                kind=kind,
                name=name,
                hints=hints,
            )
        )
    return sorted(
        findings,
        key=lambda f: (f.file, f.line, f.column, f.symbol_key),
    )


def build_baseline(findings: list[Finding], initialized: bool = True) -> dict[str, Any]:
    """Build a deterministic monotonic baseline dictionary from findings."""
    counts: dict[str, dict[str, int]] = collections.defaultdict(lambda: collections.defaultdict(int))
    for finding in findings:
        counts[finding.file][finding.symbol_key] += 1

    files_sorted: dict[str, dict[str, int]] = {}
    total = 0
    for rel_file in sorted(counts.keys()):
        sym_map = {k: counts[rel_file][k] for k in sorted(counts[rel_file].keys()) if counts[rel_file][k] > 0}
        if sym_map:
            files_sorted[rel_file] = sym_map
            total += sum(sym_map.values())

    return {
        "files": files_sorted,
        "initialized": initialized,
        "schemaVersion": SCHEMA_VERSION,
        "totalUnused": total,
    }


def encode_baseline(baseline: dict[str, Any]) -> str:
    return json.dumps(baseline, indent=2, sort_keys=True) + "\n"


def evaluate_against_baseline(
    baseline: dict[str, Any],
    findings: list[Finding],
    scoped_files: set[str] | None = None,
    enforce_shrink: bool = False,
) -> tuple[bool, list[str]]:
    """Evaluate findings against a monotonic baseline.

    Returns `(passed, messages)`.
    """
    baseline_files: dict[str, dict[str, int]] = baseline.get("files", {})
    actual_by_file: dict[str, dict[str, int]] = collections.defaultdict(lambda: collections.defaultdict(int))
    locations_by_key: dict[tuple[str, str], list[Finding]] = collections.defaultdict(list)

    for finding in findings:
        if scoped_files is not None and finding.file not in scoped_files:
            continue
        actual_by_file[finding.file][finding.symbol_key] += 1
        locations_by_key[(finding.file, finding.symbol_key)].append(finding)

    if scoped_files is not None:
        files_to_check = sorted(scoped_files | set(actual_by_file.keys()))
    else:
        files_to_check = sorted(set(baseline_files.keys()) | set(actual_by_file.keys()))

    messages: list[str] = []
    for rel_file in files_to_check:
        budgeted_syms = baseline_files.get(rel_file, {})
        actual_syms = actual_by_file.get(rel_file, {})
        all_keys = sorted(set(budgeted_syms.keys()) | set(actual_syms.keys()))
        for sym_key in all_keys:
            budgeted = int(budgeted_syms.get(sym_key, 0))
            actual = int(actual_syms.get(sym_key, 0))
            if actual > budgeted:
                sample = locations_by_key[(rel_file, sym_key)][0]
                kind_label = "NEW UNUSED DECLARATION" if budgeted == 0 else "DEAD-CODE REGRESSION"
                messages.append(
                    f"::error file={rel_file},line={sample.line},col={sample.column}::"
                    f"{kind_label} [{sym_key}]: baseline {budgeted} -> actual {actual} "
                    "(remove dead code or mark intentional entry point)"
                )
            elif actual < budgeted and enforce_shrink and scoped_files is None:
                messages.append(
                    f"::error file={rel_file},line=1::"
                    f"UNRATCHETED DEAD-CODE DROP [{sym_key}]: baseline {budgeted} -> actual {actual}; "
                    "regenerate .periphery-baseline.json with scripts/check_periphery_baseline.py --write-baseline"
                )

    return len(messages) == 0, messages


def _normalize_report_include_prefix(pattern: str) -> str:
    """Convert a `.periphery.yml` `report_include` glob into a relative directory prefix."""
    cleaned = pattern.strip().strip("\"'").replace("\\", "/").lstrip("./")
    for wildcard in ("/**", "/*"):
        if cleaned.endswith(wildcard):
            cleaned = cleaned[: -len(wildcard)]
            break
    if cleaned and not cleaned.endswith("/"):
        cleaned += "/"
    return cleaned


def extract_report_include_prefixes(config_text: str) -> list[str]:
    """Parse `report_include` entries from a `.periphery.yml` file using stdlib only."""
    prefixes: list[str] = []
    in_report_include = False
    section_indent: int | None = None

    for raw_line in config_text.splitlines():
        line_no_comment = raw_line.split("#", 1)[0].rstrip()
        stripped = line_no_comment.strip()
        if not stripped:
            continue
        indent = len(line_no_comment) - len(line_no_comment.lstrip(" "))

        if in_report_include:
            if stripped.startswith("-"):
                item = stripped[1:].strip()
                if item:
                    prefix = _normalize_report_include_prefix(item)
                    if prefix and prefix not in prefixes:
                        prefixes.append(prefix)
                continue
            if section_indent is not None and indent <= section_indent:
                in_report_include = False

        if stripped.startswith("report_include:"):
            in_report_include = True
            section_indent = indent
            inline_val = stripped[len("report_include:") :].strip()
            if inline_val.startswith("[") and inline_val.endswith("]"):
                for part in inline_val[1:-1].split(","):
                    prefix = _normalize_report_include_prefix(part)
                    if prefix and prefix not in prefixes:
                        prefixes.append(prefix)
                in_report_include = False

    return prefixes


def newly_included_prefixes(base_config_text: str, head_config_text: str) -> tuple[str, ...]:
    """Return `report_include` prefixes present in head config that were not covered by base config."""
    base_prefixes = extract_report_include_prefixes(base_config_text)
    head_prefixes = extract_report_include_prefixes(head_config_text)
    added: list[str] = []
    for head_prefix in head_prefixes:
        if any(head_prefix.startswith(bp) for bp in base_prefixes):
            continue
        added.append(head_prefix)
    return tuple(added)


def diff_baselines(
    base: dict[str, Any],
    head: dict[str, Any],
    allowed_new_prefixes: tuple[str, ...] = (),
) -> list[str]:
    """Return errors for any `(file, symbol_key)` ceiling increase from base to head."""
    if not base.get("initialized", False) and head.get("initialized", False):
        return []

    base_files: dict[str, dict[str, int]] = base.get("files", {})
    head_files: dict[str, dict[str, int]] = head.get("files", {})
    errors: list[str] = []
    for rel_file in sorted(head_files.keys()):
        if (
            allowed_new_prefixes
            and rel_file not in base_files
            and any(rel_file.startswith(prefix) for prefix in allowed_new_prefixes)
        ):
            continue
        b_syms = base_files.get(rel_file, {})
        h_syms = head_files[rel_file]
        for sym_key in sorted(h_syms.keys()):
            b_count = int(b_syms.get(sym_key, 0))
            h_count = int(h_syms[sym_key])
            if h_count > b_count:
                errors.append(
                    f"::error file=.periphery-baseline.json,line=1::"
                    f"Periphery baseline ceiling increased for {rel_file} [{sym_key}]: "
                    f"{b_count} -> {h_count}"
                )
    return errors


def load_json(path: pathlib.Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Monotonic Periphery dead-code baseline checker.")
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path.cwd(), help="Repository root path")
    parser.add_argument("--report", type=pathlib.Path, help="Periphery JSON report path")
    parser.add_argument("--baseline", type=pathlib.Path, default=pathlib.Path(".periphery-baseline.json"))
    parser.add_argument("--target-prefix", default="Catbird/", help="Only track files under this relative prefix")
    parser.add_argument("--scoped-file", action="append", default=[], help="Limit check to specific relative file(s)")
    parser.add_argument("--scoped-files-from", type=pathlib.Path, help="Read newline-delimited scoped files")
    parser.add_argument("--check", action="store_true", help="Check report against baseline")
    parser.add_argument("--check-ratchet", action="store_true", help="Also fail on unratcheted drops")
    parser.add_argument("--write-baseline", type=pathlib.Path, help="Write baseline JSON from --report")
    parser.add_argument("--diff-budgets", nargs=2, metavar=("BASE", "HEAD"), help="Fail on baseline ceiling increases")
    parser.add_argument("--base-config", type=pathlib.Path, help="Base .periphery.yml for --diff-budgets scope checks")
    parser.add_argument("--head-config", type=pathlib.Path, help="Head .periphery.yml for --diff-budgets scope checks")

    args = parser.parse_args(argv)
    root = args.root.resolve()

    if args.diff_budgets:
        base_data = load_json(pathlib.Path(args.diff_budgets[0]))
        head_data = load_json(pathlib.Path(args.diff_budgets[1]))
        allowed_prefixes: tuple[str, ...] = ()
        if args.base_config and args.head_config and args.base_config.exists() and args.head_config.exists():
            allowed_prefixes = newly_included_prefixes(
                args.base_config.read_text(encoding="utf-8"),
                args.head_config.read_text(encoding="utf-8"),
            )
        errors = diff_baselines(base_data, head_data, allowed_new_prefixes=allowed_prefixes)
        for err in errors:
            print(err)
        if errors:
            print(f"Periphery baseline diff failed with {len(errors)} ceiling increase(s).", file=sys.stderr)
            return 1
        print("Periphery baseline diff passed (no ceiling increases).")
        return 0

    if not args.report:
        parser.error("--report is required for --check or --write-baseline")

    raw_report = load_json(args.report)
    if not isinstance(raw_report, list):
        print("::error::Periphery report JSON must be a list of findings.", file=sys.stderr)
        return 2
    findings = parse_periphery_report(raw_report, root=root, target_prefix=args.target_prefix)

    if args.write_baseline:
        baseline = build_baseline(findings, initialized=True)
        args.write_baseline.write_text(encode_baseline(baseline), encoding="utf-8")
        print(
            f"Wrote {args.write_baseline} ({baseline['totalUnused']} unused declaration(s) "
            f"across {len(baseline['files'])} file(s))."
        )
        return 0

    baseline = load_json(args.baseline)
    scoped: set[str] = set()
    for f in args.scoped_file:
        norm = f.strip().replace("\\", "/").lstrip("./")
        if norm and (not args.target_prefix or norm.startswith(args.target_prefix)):
            scoped.add(norm)
    if args.scoped_files_from and args.scoped_files_from.exists():
        for line in args.scoped_files_from.read_text(encoding="utf-8").splitlines():
            norm = line.strip().replace("\\", "/").lstrip("./")
            if norm and (not args.target_prefix or norm.startswith(args.target_prefix)):
                scoped.add(norm)

    initialized = bool(baseline.get("initialized", False))
    effective_scope: set[str] | None = None
    if scoped:
        effective_scope = scoped
    elif not initialized:
        print(
            "Periphery baseline is not yet initialized and no scoped files were provided; "
            f"report found {len(findings)} unused declaration(s). "
            "Run with --write-baseline to seed .periphery-baseline.json."
        )
        return 0

    passed, messages = evaluate_against_baseline(
        baseline=baseline,
        findings=findings,
        scoped_files=effective_scope,
        enforce_shrink=args.check_ratchet and initialized and effective_scope is None,
    )
    for msg in messages:
        print(msg)
    if not passed:
        print(f"Periphery dead-code check failed with {len(messages)} issue(s).", file=sys.stderr)
        return 1

    scope_desc = f"{len(effective_scope)} scoped file(s)" if effective_scope is not None else "full repository"
    print(f"Periphery dead-code check passed ({scope_desc}, {len(findings)} total report finding(s)).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
