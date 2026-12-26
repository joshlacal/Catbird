#!/usr/bin/env python3
"""Deterministically partition Xcode test suites into balanced CI shards.

Primary discovery parses `xcodebuild test-without-building -enumerate-tests
-test-enumeration-format json` so newly added Swift Testing or XCTest files are
automatically picked up without editing workflow YAML. A Swift source-scan
fallback is also supported for offline verification or resilience.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
from typing import Any


TEST_CASE_KINDS = {"testCase", "test", "testMethod"}
TEST_TARGET_KINDS = {"testBundle", "testTarget", "testContainer", "unitTestBundle", "uiTestBundle"}
TEST_SUITE_KINDS = {"testSuite", "testClass", "swiftTestingSuite", "xcTestClass"}


def _count_leaf_tests(node: dict[str, Any]) -> int:
    children = node.get("children") or []
    kind = str(node.get("kind") or "")
    if not children:
        return 1
    if kind in TEST_CASE_KINDS:
        return 1
    total = sum(_count_leaf_tests(child) for child in children if isinstance(child, dict))
    return max(total, 1)


def _node_identifier(node: dict[str, Any], target: str) -> str:
    raw = (
        node.get("testIdentifier")
        or node.get("identifier")
        or node.get("name")
        or ""
    )
    raw = str(raw).strip()
    if not raw:
        return ""
    if raw.startswith(f"{target}/"):
        return raw
    if "/" in raw:
        return raw
    return f"{target}/{raw}"


def _find_target_nodes(obj: Any, target: str, found: list[dict[str, Any]]) -> None:
    if isinstance(obj, list):
        for item in obj:
            _find_target_nodes(item, target, found)
        return
    if not isinstance(obj, dict):
        return

    name = str(obj.get("name") or "")
    ident = str(obj.get("testIdentifier") or obj.get("identifier") or "")
    kind = str(obj.get("kind") or "")
    children = obj.get("children")

    if isinstance(children, list) and (
        name == target
        or ident == target
        or name == f"{target}.xctest"
        or (kind in TEST_TARGET_KINDS and (name.startswith(target) or ident.startswith(target)))
    ):
        found.append(obj)
        return

    for key in ("values", "children", "testNodes", "tests"):
        if key in obj:
            _find_target_nodes(obj[key], target, found)


def discover_from_enumeration(path: Path, target: str) -> dict[str, int]:
    """Return { 'Target/Suite': estimated_test_count } from xcodebuild enumeration JSON."""
    data = json.loads(path.read_text(encoding="utf-8"))
    target_nodes: list[dict[str, Any]] = []
    _find_target_nodes(data, target, target_nodes)

    suites: dict[str, int] = {}
    for target_node in target_nodes:
        for child in target_node.get("children") or []:
            if not isinstance(child, dict):
                continue
            ident = _node_identifier(child, target)
            if not ident or ident == target:
                continue
            # Normalize to Target/TopLevelSuite (keep Target/freeFunc() for free @Test functions)
            parts = ident.split("/")
            if len(parts) >= 2:
                suite_id = f"{parts[0]}/{parts[1]}"
            else:
                suite_id = f"{target}/{parts[0]}"
            suites[suite_id] = suites.get(suite_id, 0) + _count_leaf_tests(child)

    return suites


def discover_from_source(source_dir: Path, target: str) -> dict[str, int]:
    """Fallback static discovery of Swift Testing suites and XCTestCase classes."""
    suites: dict[str, int] = {}
    xctest_re = re.compile(
        r"^\s*(?:@MainActor\s+)?(?:final\s+)?(?:public\s+|internal\s+)?class\s+(\w+)\s*:\s*[^{\n]*\bXCTestCase\b",
        re.MULTILINE,
    )
    type_decl_re = re.compile(
        r"^(?:@\w+(?:\([^)]*\))?\s*)*(?:final\s+)?(?:public\s+|internal\s+)?(?:struct|class|actor|enum)\s+(\w+)\b",
        re.MULTILINE,
    )
    ext_decl_re = re.compile(
        r"^(?:@\w+(?:\([^)]*\))?\s*)*extension\s+(\w+)\b",
        re.MULTILINE,
    )
    at_test_re = re.compile(r"^\s*@Test(?:\s*\(|\s|$)", re.MULTILINE)
    func_test_re = re.compile(r"^\s*func\s+(test\w+)\s*\(", re.MULTILINE)

    for swift_file in sorted(source_dir.rglob("*.swift")):
        text = swift_file.read_text(encoding="utf-8", errors="ignore")
        at_tests = len(at_test_re.findall(text))
        func_tests = func_test_re.findall(text)
        if at_tests == 0 and not func_tests:
            continue

        matched_any = False
        for m in xctest_re.finditer(text):
            suite_id = f"{target}/{m.group(1)}"
            suites[suite_id] = suites.get(suite_id, 0) + max(len(func_tests), 1)
            matched_any = True

        if at_tests > 0:
            types = type_decl_re.findall(text)
            if not types:
                types = ext_decl_re.findall(text)
            if types:
                per_type = max(1, at_tests // len(types))
                for tname in types:
                    suite_id = f"{target}/{tname}"
                    suites[suite_id] = suites.get(suite_id, 0) + per_type
                matched_any = True
            else:
                # Free @Test functions in file scope
                free_funcs = re.findall(
                    r"@Test(?:\([^)]*\))?\s*(?:@\w+(?:\([^)]*\))?\s*)*func\s+(\w+)\s*\(",
                    text,
                )
                for fn in free_funcs:
                    suite_id = f"{target}/{fn}()"
                    suites[suite_id] = suites.get(suite_id, 0) + 1
                    matched_any = True

        if not matched_any:
            suite_id = f"{target}/{swift_file.stem}"
            suites[suite_id] = suites.get(suite_id, 0) + max(at_tests + len(func_tests), 1)

    return suites


def _normalize_suite_ref(ref: str, target: str) -> str:
    ref = ref.strip()
    if not ref:
        return ""
    if ref.startswith(f"{target}/"):
        return ref
    return f"{target}/{ref}"


def load_skipped_suites_from_test_plan(path: Path, target: str) -> set[str]:
    """Extract suite-level skippedTests entries for target from an .xctestplan JSON file."""
    data = json.loads(path.read_text(encoding="utf-8"))
    excluded: set[str] = set()
    for entry in data.get("testTargets") or []:
        if not isinstance(entry, dict):
            continue
        target_info = entry.get("target") or {}
        if str(target_info.get("name") or "") != target:
            continue
        for item in entry.get("skippedTests") or []:
            raw = str(item).strip()
            if not raw:
                continue
            # Only exclude whole-suite entries from shard_tests.py (individual
            # test-case skips are honored natively by the .xctestplan).
            if raw.startswith(f"{target}/"):
                suffix = raw[len(target) + 1 :]
            else:
                suffix = raw
            if "/" not in suffix:
                excluded.add(f"{target}/{suffix}")
    return excluded


def _parse_exclude_suites(specs: list[str], target: str) -> set[str]:
    excluded: set[str] = set()
    for spec in specs:
        for item in spec.split(","):
            norm = _normalize_suite_ref(item, target)
            if norm:
                excluded.add(norm)
    return excluded


def _parse_suite_overrides(specs: list[str], target: str) -> dict[str, str]:
    overrides: dict[str, str] = {}
    for spec in specs:
        if "=" not in spec:
            raise ValueError(
                f"Invalid --suite-override spec (expected Suite=Target/Suite/testCase): {spec}"
            )
        raw_suite, raw_replacement = spec.split("=", 1)
        suite_id = _normalize_suite_ref(raw_suite, target)
        replacement = _normalize_suite_ref(raw_replacement, target)
        if not suite_id or not replacement:
            raise ValueError(f"Empty suite or replacement in --suite-override: {spec}")
        overrides[suite_id] = replacement
    return overrides


DURATION_COMPONENT_RE = re.compile(r"(\d+(?:\.\d+)?)\s*(h|m|s|ms)\b", re.IGNORECASE)


def parse_duration_seconds(raw: Any) -> float | None:
    """Parse numeric seconds or xcresult duration strings (e.g. '12.5s', '2m 15s') to seconds."""
    if isinstance(raw, bool) or raw is None:
        return None
    if isinstance(raw, (int, float)):
        val = float(raw)
        return val if val > 0 else None
    if isinstance(raw, str):
        text = raw.strip()
        if not text:
            return None
        try:
            val = float(text)
            return val if val > 0 else None
        except ValueError:
            pass
        matches = DURATION_COMPONENT_RE.findall(text)
        if not matches:
            return None
        total = 0.0
        for num_str, unit in matches:
            num = float(num_str)
            u = unit.lower()
            if u == "h":
                total += num * 3600.0
            elif u == "m":
                total += num * 60.0
            elif u == "s":
                total += num
            elif u == "ms":
                total += num / 1000.0
        return total if total > 0 else None
    return None


def _suite_id_from_xcresult_identifier(raw: str, target: str) -> str:
    raw = raw.strip()
    if not raw:
        return ""
    parts = [p for p in raw.split("/") if p]
    if not parts:
        return ""
    if parts[0] == target or parts[0] == f"{target}.xctest":
        if len(parts) < 2:
            return ""
        return f"{target}/{parts[1]}"
    # If the identifier starts with a different known target bundle name, ignore it.
    if parts[0].endswith("Tests") and len(parts) >= 3:
        return ""
    if parts[0].endswith(".xctest"):
        return ""
    return f"{target}/{parts[0]}"


def extract_suite_durations_from_xcresult(
    data: Any, target: str | None = None
) -> dict[str, float]:
    """Extract { 'Target/Suite': duration_seconds } from xcresulttool test-results tests JSON."""
    case_totals: dict[str, float] = {}
    suite_totals: dict[str, float] = {}

    def walk(obj: Any, current_target: str | None) -> None:
        if isinstance(obj, list):
            for item in obj:
                walk(item, current_target)
            return
        if not isinstance(obj, dict):
            return

        node_type = str(obj.get("nodeType") or "")
        name = str(obj.get("name") or "").strip()
        ident = str(obj.get("nodeIdentifier") or obj.get("testIdentifier") or name).strip()

        next_target = current_target
        if node_type in ("Unit test bundle", "UI test bundle", "Test Bundle", "testBundle"):
            bundle_name = name[:-7] if name.endswith(".xctest") else name
            if bundle_name:
                next_target = bundle_name

        dur = parse_duration_seconds(
            obj.get("durationInSeconds")
            if obj.get("durationInSeconds") is not None
            else obj.get("duration")
        )

        effective_target = target or next_target
        if effective_target and (target is None or next_target in (None, target)):
            if node_type == "Test Case" and dur is not None:
                suite_id = _suite_id_from_xcresult_identifier(ident, effective_target)
                if suite_id:
                    case_totals[suite_id] = case_totals.get(suite_id, 0.0) + dur
            elif node_type == "Test Suite" and dur is not None:
                suite_id = _suite_id_from_xcresult_identifier(ident, effective_target)
                if suite_id:
                    suite_totals[suite_id] = max(suite_totals.get(suite_id, 0.0), dur)

        for key in ("testNodes", "children", "values"):
            child_val = obj.get(key)
            if isinstance(child_val, (list, dict)):
                walk(child_val, next_target)

    walk(data, None)

    merged = dict(suite_totals)
    for suite_id, total in case_totals.items():
        merged[suite_id] = round(total, 3)
    return {k: round(v, 3) for k, v in merged.items() if v > 0}


def load_timing_profile(
    path: Path, target: str
) -> tuple[dict[str, float], float | None]:
    """Load per-suite historical execution durations (seconds) from a timing profile or xcresult JSON.

    Returns (suite_durations, default_seconds_per_test).
    """
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Timing profile at {path} must be a JSON object")

    # Direct xcresulttool `get test-results tests` payload
    if "testNodes" in data or "devices" in data:
        return extract_suite_durations_from_xcresult(data, target=target), None

    default_spt: float | None = None
    if "defaultSecondsPerTest" in data:
        parsed_spt = parse_duration_seconds(data["defaultSecondsPerTest"])
        if parsed_spt is not None:
            default_spt = parsed_spt

    raw_suites = data.get("suites") if isinstance(data.get("suites"), dict) else data
    durations: dict[str, float] = {}
    for raw_key, raw_val in raw_suites.items():
        if raw_key in ("version", "defaultSecondsPerTest", "generatedAt", "source"):
            continue
        dur = parse_duration_seconds(raw_val)
        if dur is None:
            continue
        key = str(raw_key).strip()
        if not key:
            continue
        if "/" in key:
            prefix, rest = key.split("/", 1)
            if prefix != target:
                continue
            suite_id = f"{target}/{rest.split('/', 1)[0]}"
        else:
            suite_id = f"{target}/{key}"
        durations[suite_id] = round(dur, 3)

    return durations, default_spt


def partition_suites(
    suites: dict[str, int],
    target: str,
    dedicated_specs: list[str],
    general_shards: int,
    general_prefix: str,
    allow_missing_dedicated: bool = False,
    suite_overrides: dict[str, str] | None = None,
    timing_profile: dict[str, float] | None = None,
    default_seconds_per_test: float = 1.0,
) -> dict[str, Any]:
    if not suites:
        raise ValueError(f"No test suites discovered for target {target}")
    if general_shards < 0:
        raise ValueError("general_shards must be >= 0")
    if default_seconds_per_test <= 0:
        raise ValueError("default_seconds_per_test must be > 0")

    overrides = suite_overrides or {}
    timings = timing_profile or {}
    use_duration_weights = bool(timings)

    def _suite_weight(suite_id: str) -> float:
        leaf_count = 1 if suite_id in overrides else max(suites[suite_id], 1)
        if not use_duration_weights:
            return float(leaf_count)
        if suite_id in overrides:
            override_id = overrides[suite_id]
            override_dur = timings.get(override_id)
            if override_dur is not None and override_dur > 0:
                return float(override_dur)
            return float(default_seconds_per_test)
        dur = timings.get(suite_id)
        if dur is not None and dur > 0:
            return float(dur)
        return float(leaf_count) * float(default_seconds_per_test)

    shards: dict[str, list[str]] = {}
    assigned: set[str] = set()

    for spec in dedicated_specs:
        if ":" not in spec:
            raise ValueError(f"Invalid --dedicated-shard spec (expected name:suite1,suite2): {spec}")
        shard_name, raw_list = spec.split(":", 1)
        shard_name = shard_name.strip()
        if not shard_name:
            raise ValueError(f"Empty shard name in spec: {spec}")
        requested = [
            _normalize_suite_ref(item, target)
            for item in raw_list.split(",")
            if item.strip()
        ]
        selected: list[str] = []
        missing: list[str] = []
        for suite_id in requested:
            if suite_id in assigned:
                continue
            if suite_id in suites:
                selected.append(suite_id)
                assigned.add(suite_id)
            else:
                missing.append(suite_id)
        if missing and not allow_missing_dedicated:
            raise ValueError(
                f"Dedicated shard '{shard_name}' references suites not discovered in {target}: {missing}"
            )
        shards[shard_name] = sorted(selected)

    remaining = sorted(
        [(suite_id, _suite_weight(suite_id)) for suite_id in suites if suite_id not in assigned],
        key=lambda item: (-item[1], -suites[item[0]], item[0]),
    )

    if remaining and general_shards == 0:
        raise ValueError(
            f"{len(remaining)} suites remain unassigned because --general-shards=0"
        )

    if general_shards > 0:
        buckets: list[tuple[float, int, str, list[str]]] = [
            (0.0, idx, f"{general_prefix}-{idx}", [])
            for idx in range(1, general_shards + 1)
        ]
        for suite_id, weight in remaining:
            buckets.sort(key=lambda b: (b[0], len(b[3]), b[1]))
            load, idx, name, items = buckets[0]
            items.append(suite_id)
            buckets[0] = (load + weight, idx, name, items)

        for _, _, name, items in sorted(buckets, key=lambda b: b[1]):
            shards[name] = sorted(items)

    # Strict coverage invariant: union == all suites, zero duplicates.
    all_assigned: list[str] = []
    for items in shards.values():
        all_assigned.extend(items)
    if len(all_assigned) != len(set(all_assigned)):
        raise AssertionError("Duplicate suite detected across shards")
    if set(all_assigned) != set(suites.keys()):
        dropped = sorted(set(suites.keys()) - set(all_assigned))
        raise AssertionError(f"Suites dropped during sharding: {dropped}")

    # Apply explicit suite-to-test-case overrides (e.g. restricting a perf
    # benchmark suite on PRs to a single regression case) after verifying exact
    # suite-level coverage.
    output_shards = {
        name: [overrides.get(suite_id, suite_id) for suite_id in items]
        for name, items in shards.items()
    }
    shard_stats: dict[str, dict[str, Any]] = {}
    for name, items in shards.items():
        stats: dict[str, Any] = {
            "suites": len(items),
            "estimatedTests": sum(1 if s in overrides else suites[s] for s in items),
        }
        if use_duration_weights:
            stats["estimatedDurationSeconds"] = round(sum(_suite_weight(s) for s in items), 2)
        shard_stats[name] = stats

    result: dict[str, Any] = {
        "target": target,
        "totalSuites": len(suites),
        "totalEstimatedTests": sum(
            1 if s in overrides else count for s, count in suites.items()
        ),
        "weightingMode": "duration" if use_duration_weights else "test-count",
        "shards": output_shards,
        "shardStats": shard_stats,
    }
    if use_duration_weights:
        result["totalEstimatedDurationSeconds"] = round(
            sum(_suite_weight(s) for s in suites), 2
        )
    if overrides:
        result["suiteOverrides"] = overrides
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", required=True, help="Xcode test target name (e.g. CatbirdTests)")
    parser.add_argument("--enumeration-json", type=Path, help="Path to xcodebuild -enumerate-tests JSON")
    parser.add_argument("--source-dir", type=Path, help="Fallback directory to scan Swift test files")
    parser.add_argument(
        "--dedicated-shard",
        action="append",
        default=[],
        help="Isolate specific suites into a named shard: name:SuiteA,SuiteB",
    )
    parser.add_argument(
        "--suite-override",
        action="append",
        default=[],
        help="Replace a suite identifier with a narrower test-case filter: Suite=Target/Suite/testCase",
    )
    parser.add_argument(
        "--test-plan",
        type=Path,
        help="Optional .xctestplan path whose skippedTests suites for --target are excluded from sharding",
    )
    parser.add_argument(
        "--exclude-suites",
        action="append",
        default=[],
        help="Comma-separated suite names to exclude from sharding (repeatable)",
    )
    parser.add_argument(
        "--timing-profile",
        type=Path,
        help="Optional JSON file with historical suite durations (seconds) or xcresult test-results JSON",
    )
    parser.add_argument(
        "--default-seconds-per-test",
        type=float,
        default=None,
        help="Fallback seconds per leaf test for suites absent from --timing-profile (default: profile value or 1.0)",
    )
    parser.add_argument("--general-shards", type=int, default=4, help="Number of balanced general shards")
    parser.add_argument("--general-prefix", default="unit", help="Name prefix for general shards")
    parser.add_argument(
        "--min-suites",
        type=int,
        default=0,
        help="Fail if fewer than this many suites are discovered (guards against silent under-sharding)",
    )
    parser.add_argument(
        "--allow-missing-dedicated",
        action="store_true",
        help="Do not fail if a dedicated shard suite is not present in discovery output",
    )
    parser.add_argument("--output", type=Path, required=True, help="Output shard manifest JSON path")
    args = parser.parse_args(argv)

    discovery_source = ""
    suites: dict[str, int] = {}

    if args.enumeration_json and args.enumeration_json.is_file():
        try:
            suites = discover_from_enumeration(args.enumeration_json, args.target)
            if suites:
                discovery_source = "enumeration"
        except Exception as exc:
            print(f"Warning: failed to parse enumeration JSON ({exc})", file=sys.stderr)

    if not suites and args.source_dir and args.source_dir.is_dir():
        suites = discover_from_source(args.source_dir, args.target)
        discovery_source = "source-fallback"

    if not suites:
        print(f"Error: no suites discovered for target {args.target}", file=sys.stderr)
        return 1

    excluded_suites: set[str] = _parse_exclude_suites(args.exclude_suites, args.target)
    if args.test_plan:
        excluded_suites |= load_skipped_suites_from_test_plan(args.test_plan, args.target)
    removed_suites = sorted(s for s in excluded_suites if s in suites)
    if removed_suites:
        suites = {k: v for k, v in suites.items() if k not in excluded_suites}

    if args.min_suites > 0 and len(suites) < args.min_suites:
        print(
            f"Error: discovered only {len(suites)} suites for {args.target} via {discovery_source}, "
            f"which is below the required floor of --min-suites {args.min_suites}",
            file=sys.stderr,
        )
        return 1

    timing_profile: dict[str, float] | None = None
    profile_default_spt: float | None = None
    if args.timing_profile:
        if not args.timing_profile.is_file():
            print(f"Error: timing profile not found: {args.timing_profile}", file=sys.stderr)
            return 1
        timing_profile, profile_default_spt = load_timing_profile(args.timing_profile, args.target)

    default_spt = (
        args.default_seconds_per_test
        if args.default_seconds_per_test is not None
        else (profile_default_spt if profile_default_spt is not None else 1.0)
    )

    overrides = _parse_suite_overrides(args.suite_override, args.target)
    manifest = partition_suites(
        suites=suites,
        target=args.target,
        dedicated_specs=args.dedicated_shard,
        general_shards=args.general_shards,
        general_prefix=args.general_prefix,
        allow_missing_dedicated=args.allow_missing_dedicated,
        suite_overrides=overrides,
        timing_profile=timing_profile,
        default_seconds_per_test=default_spt,
    )
    manifest["discoverySource"] = discovery_source
    if excluded_suites:
        manifest["excludedSuites"] = sorted(excluded_suites)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8")

    print(
        f"Sharded {manifest['totalSuites']} suites (~{manifest['totalEstimatedTests']} tests) "
        f"for {args.target} via {discovery_source} ({manifest['weightingMode']}-weighted):"
    )
    for name, stats in manifest["shardStats"].items():
        dur_suffix = (
            f", ~{stats['estimatedDurationSeconds']:.1f}s"
            if "estimatedDurationSeconds" in stats
            else ""
        )
        print(f"  - {name}: {stats['suites']} suites (~{stats['estimatedTests']} tests{dur_suffix})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
