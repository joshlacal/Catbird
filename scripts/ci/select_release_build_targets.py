#!/usr/bin/env python3
"""Select Release Build matrix targets for push, workflow_dispatch, and selective PRs.

- `push` (main) and `workflow_dispatch`: run the full iOS + macOS Release matrix.
- `pull_request`: never run macOS; run only the iOS Release build when the PR has
  the `verify-release` label or modifies build-configuration / script / package
  pin paths. Routine Swift-only PRs without the label run zero `xcode-27` jobs.
"""

from __future__ import annotations

import argparse
from fnmatch import fnmatch
import json
from pathlib import Path
import sys
from typing import Any

VERIFY_RELEASE_LABEL = "verify-release"

IOS_MATRIX_ENTRY: dict[str, str] = {
    "platform": "ios",
    "setup_platform": "ios-device",
    "label": "iOS",
    "destination": "generic/platform=iOS",
    "products_dir": "Release-iphoneos",
    "binary_rel": "Catbird.app/Catbird",
}

MACOS_MATRIX_ENTRY: dict[str, str] = {
    "platform": "macos",
    "setup_platform": "macos",
    "label": "macOS",
    "destination": "generic/platform=macOS",
    "products_dir": "Release",
    "binary_rel": "Catbird.app/Contents/MacOS/Catbird",
}

# Build-configuration, Xcode script, and dependency pin paths that trigger
# a selective iOS-only Release verification on pull requests.
PR_BUILD_CONFIG_PATTERNS: tuple[str, ...] = (
    "Catbird.xcodeproj/**",
    "scripts/xcode/**",
    "Packages/**",
    "Package.resolved",
    "Telemetry.xcconfig",
    "ReleaseDeadStrip.xcconfig",
    ".github/actions/setup-xcode-workspace/**",
    ".github/workflows/release-build.yml",
    ".github/ci/ios-dependencies.json",
    "ci_scripts/macros.json",
    "scripts/verify_ios_ci_dependencies.py",
    "scripts/ci/select_release_build_targets.py",
)


def matches_build_config_path(path: str) -> bool:
    normalized = path.strip()
    while normalized.startswith("./"):
        normalized = normalized[2:]
    normalized = normalized.lstrip("/")
    if not normalized:
        return False
    for pattern in PR_BUILD_CONFIG_PATTERNS:
        if pattern.endswith("/**"):
            prefix = pattern[:-3]
            if normalized == prefix or normalized.startswith(prefix + "/"):
                return True
        elif fnmatch(normalized, pattern):
            return True
    return False


def select_targets(
    *,
    event_name: str,
    event_action: str = "",
    added_label: str = "",
    pr_labels: list[str] | None = None,
    changed_files: list[str] | None = None,
) -> dict[str, Any]:
    labels = {label.strip() for label in (pr_labels or []) if label.strip()}
    files = [f.strip() for f in (changed_files or []) if f.strip()]

    if event_name in ("push", "workflow_dispatch"):
        return {
            "should_run": True,
            "matrix": [IOS_MATRIX_ENTRY, MACOS_MATRIX_ENTRY],
            "reason": f"{event_name} runs full iOS and macOS Release matrix",
        }

    if event_name != "pull_request":
        return {
            "should_run": False,
            "matrix": [],
            "reason": f"unsupported event {event_name!r}",
        }

    # Only re-run on `labeled` events when the added label is `verify-release`.
    if event_action == "labeled" and added_label != VERIFY_RELEASE_LABEL:
        return {
            "should_run": False,
            "matrix": [],
            "reason": f"label {added_label!r} does not request Release verification",
        }

    if VERIFY_RELEASE_LABEL in labels:
        return {
            "should_run": True,
            "matrix": [IOS_MATRIX_ENTRY],
            "reason": f"pull request carries '{VERIFY_RELEASE_LABEL}' label (iOS only)",
        }

    matched_files = [f for f in files if matches_build_config_path(f)]
    if matched_files:
        preview = ", ".join(matched_files[:3])
        if len(matched_files) > 3:
            preview += f" (+{len(matched_files) - 3} more)"
        return {
            "should_run": True,
            "matrix": [IOS_MATRIX_ENTRY],
            "reason": f"pull request modified build-configuration path(s): {preview} (iOS only)",
        }

    return {
        "should_run": False,
        "matrix": [],
        "reason": "pull request has no build-configuration path changes and no 'verify-release' label",
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--event-name", required=True)
    parser.add_argument("--event-action", default="")
    parser.add_argument("--added-label", default="")
    parser.add_argument("--pr-labels-json", default="[]")
    parser.add_argument("--changed-files-file", type=Path, default=None)
    parser.add_argument("--github-output", type=Path, default=None)
    args = parser.parse_args(argv)

    raw_labels = json.loads(args.pr_labels_json or "[]")
    pr_labels = [str(item) for item in raw_labels] if isinstance(raw_labels, list) else []

    changed_files: list[str] = []
    if args.changed_files_file is not None and args.changed_files_file.is_file():
        changed_files = args.changed_files_file.read_text(encoding="utf-8").splitlines()

    decision = select_targets(
        event_name=args.event_name,
        event_action=args.event_action,
        added_label=args.added_label,
        pr_labels=pr_labels,
        changed_files=changed_files,
    )

    should_run_str = "true" if decision["should_run"] else "false"
    matrix_json = json.dumps(decision["matrix"], separators=(",", ":"))

    if args.github_output is not None:
        with args.github_output.open("a", encoding="utf-8") as fh:
            fh.write(f"should_run={should_run_str}\n")
            fh.write(f"matrix={matrix_json}\n")
            fh.write(f"reason={decision['reason']}\n")

    print(
        f"Release target selection: should_run={should_run_str} "
        f"platforms={[item['platform'] for item in decision['matrix']]} "
        f"({decision['reason']})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
