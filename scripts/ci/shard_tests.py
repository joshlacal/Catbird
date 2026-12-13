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


def partition_suites(
    suites: dict[str, int],
    target: str,
    dedicated_specs: list[str],
    general_shards: int,
    general_prefix: str,
    allow_missing_dedicated: bool = False,
    suite_overrides: dict[str, str] | None = None,
) -> dict[str, Any]:
    if not suites:
        raise ValueError(f"No test suites discovered for target {target}")
    if general_shards < 0:
        raise ValueError("general_shards must be >= 0")

    overrides = suite_overrides or {}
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
        [(suite_id, weight) for suite_id, weight in suites.items() if suite_id not in assigned],
        key=lambda item: (-item[1], item[0]),
    )

    if remaining and general_shards == 0:
        raise ValueError(
            f"{len(remaining)} suites remain unassigned because --general-shards=0"
        )

    if general_shards > 0:
        buckets: list[tuple[int, int, str, list[str]]] = [
            (0, idx, f"{general_prefix}-{idx}", [])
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
    shard_stats = {
        name: {
            "suites": len(items),
            "estimatedTests": sum(1 if s in overrides else suites[s] for s in items),
        }
        for name, items in shards.items()
    }

    result: dict[str, Any] = {
        "target": target,
        "totalSuites": len(suites),
        "totalEstimatedTests": sum(
            1 if s in overrides else count for s, count in suites.items()
        ),
        "shards": output_shards,
        "shardStats": shard_stats,
    }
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

    overrides = _parse_suite_overrides(args.suite_override, args.target)
    manifest = partition_suites(
        suites=suites,
        target=args.target,
        dedicated_specs=args.dedicated_shard,
        general_shards=args.general_shards,
        general_prefix=args.general_prefix,
        allow_missing_dedicated=args.allow_missing_dedicated,
        suite_overrides=overrides,
    )
    manifest["discoverySource"] = discovery_source
    if excluded_suites:
        manifest["excludedSuites"] = sorted(excluded_suites)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8")

    print(
        f"Sharded {manifest['totalSuites']} suites (~{manifest['totalEstimatedTests']} tests) "
        f"for {args.target} via {discovery_source}:"
    )
    for name, stats in manifest["shardStats"].items():
        print(f"  - {name}: {stats['suites']} suites (~{stats['estimatedTests']} tests)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
