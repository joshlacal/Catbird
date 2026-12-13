#!/usr/bin/env python3
"""Validate and install Catbird's committed SwiftPM macro trust manifest.

Reads `.github/ci/trusted-macros.json`, verifies every entry's fingerprint
against:
  - `Package.resolved` for pinned remote Swift packages (e.g.
    `swift-serialization-simd`),
  - `.github/ci/ios-dependencies.json` for pinned sibling packages (e.g.
    `petrel`, `catbirdmlscore`), and
  - a deterministic SHA-256 digest of the target's source tree for in-repo
    local macro plugins (e.g. `catbirdmacros` / `CatbirdMacrosPlugin`).

With `--install`, writes the validated manifest to
`~/Library/org.swift.swiftpm/security/macros.json` (or `--output PATH`) so
`xcodebuild` enforces macro fingerprint validation without
`-skipMacroValidation`.

Uses only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TRUSTED_MACROS_PATH = ROOT / ".github/ci/trusted-macros.json"
IOS_DEPENDENCIES_PATH = ROOT / ".github/ci/ios-dependencies.json"
PACKAGE_RESOLVED_PATH = (
    ROOT / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
)
DEFAULT_OUTPUT_PATH = pathlib.Path.home() / "Library/org.swift.swiftpm/security/macros.json"

REQUIRED_FIELDS = {"fingerprint", "packageIdentity", "targetName"}
SHA1_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
TARGET_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")

# In-repo local macro targets whose source trees are hashed deterministically.
LOCAL_MACRO_TARGETS: dict[tuple[str, str], pathlib.Path] = {
    ("catbirdmacros", "CatbirdMacrosPlugin"): pathlib.Path(
        "Packages/CatbirdMacros/Sources/CatbirdMacrosPlugin"
    ),
}

# Pinned sibling macro targets verified against .github/ci/ios-dependencies.json.
SIBLING_MACRO_TARGETS: dict[tuple[str, str], str] = {
    ("catbirdmlscore", "CatbirdMLSCoreMacrosPlugin"): "CatbirdMLSCore",
    ("petrel", "PetrelMacrosPlugin"): "Petrel",
}


def compute_directory_sha256(directory: pathlib.Path) -> str:
    """Compute a deterministic SHA-256 digest over all files under directory."""
    if not directory.is_dir():
        raise ValueError(f"Macro source directory not found: {directory}")
    files = sorted(p for p in directory.rglob("*") if p.is_file())
    if not files:
        raise ValueError(f"Macro source directory contains no files: {directory}")
    digest = hashlib.sha256()
    for path in files:
        rel = path.relative_to(directory).as_posix()
        data = path.read_bytes()
        digest.update(rel.encode("utf-8"))
        digest.update(b"\0")
        digest.update(str(len(data)).encode("ascii"))
        digest.update(b"\0")
        digest.update(data)
        digest.update(b"\0")
    return digest.hexdigest()


def validate_manifest(
    manifest_path: pathlib.Path = TRUSTED_MACROS_PATH,
    resolved_path: pathlib.Path = PACKAGE_RESOLVED_PATH,
    ios_deps_path: pathlib.Path = IOS_DEPENDENCIES_PATH,
    repo_root: pathlib.Path = ROOT,
) -> list[dict[str, str]]:
    """Validate trusted-macros.json and return the validated entry list."""
    if not manifest_path.is_file():
        raise ValueError(f"Missing macro trust manifest: {manifest_path}")

    entries = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(entries, list) or not entries:
        raise ValueError(f"{manifest_path} must be a non-empty JSON array")

    pins = {
        pin["identity"]: pin
        for pin in json.loads(resolved_path.read_text(encoding="utf-8")).get("pins", [])
    }
    sibling_packages = json.loads(ios_deps_path.read_text(encoding="utf-8")).get("packages", {})

    seen: set[tuple[str, str]] = set()
    for entry in entries:
        if not isinstance(entry, dict) or set(entry.keys()) != REQUIRED_FIELDS:
            raise ValueError(
                f"Trusted macro entry must contain exactly {sorted(REQUIRED_FIELDS)}: {entry!r}"
            )
        identity = entry["packageIdentity"]
        target = entry["targetName"]
        fingerprint = entry["fingerprint"]

        if not isinstance(identity, str) or not identity or identity != identity.lower():
            raise ValueError(f"Invalid packageIdentity (expected non-empty lowercase): {identity!r}")
        if not isinstance(target, str) or not TARGET_NAME_RE.fullmatch(target):
            raise ValueError(f"Invalid targetName: {target!r}")
        if not isinstance(fingerprint, str) or not (
            SHA1_RE.fullmatch(fingerprint) or SHA256_RE.fullmatch(fingerprint)
        ):
            raise ValueError(
                f"Invalid fingerprint for {identity}/{target} (expected 40-char git SHA or 64-char SHA-256): {fingerprint!r}"
            )

        key = (identity, target)
        if key in seen:
            raise ValueError(f"Duplicate trusted macro entry: {identity}/{target}")
        seen.add(key)

        if key in LOCAL_MACRO_TARGETS:
            actual = compute_directory_sha256(repo_root / LOCAL_MACRO_TARGETS[key])
            if fingerprint != actual:
                raise ValueError(
                    f"Macro source fingerprint mismatch for {identity}/{target}: "
                    f"manifest has {fingerprint}, actual source SHA-256 is {actual}. "
                    "Review the macro changes and update .github/ci/trusted-macros.json."
                )
        elif key in SIBLING_MACRO_TARGETS:
            sibling_name = SIBLING_MACRO_TARGETS[key]
            expected_rev = sibling_packages.get(sibling_name, {}).get("revision")
            if not expected_rev or fingerprint != expected_rev:
                raise ValueError(
                    f"Sibling macro fingerprint mismatch for {identity}/{target}: "
                    f"manifest has {fingerprint}, .github/ci/ios-dependencies.json pins {expected_rev!r}. "
                    "Review the macro at the new revision and update .github/ci/trusted-macros.json."
                )
        else:
            pin = pins.get(identity)
            if pin is None or pin.get("kind") != "remoteSourceControl":
                raise ValueError(
                    f"Trusted macro package '{identity}' is not a known local/sibling macro "
                    "or a pinned remoteSourceControl package in Package.resolved."
                )
            expected_rev = pin.get("state", {}).get("revision")
            if fingerprint != expected_rev:
                raise ValueError(
                    f"Remote macro fingerprint mismatch for {identity}/{target}: "
                    f"manifest has {fingerprint}, Package.resolved pins {expected_rev!r}. "
                    "Review the macro at the new revision and update .github/ci/trusted-macros.json."
                )

    for required_local in LOCAL_MACRO_TARGETS:
        if required_local not in seen:
            raise ValueError(
                f"Missing required local macro entry in {manifest_path}: "
                f"{required_local[0]}/{required_local[1]}"
            )
    for required_sibling in SIBLING_MACRO_TARGETS:
        if required_sibling not in seen:
            raise ValueError(
                f"Missing required sibling macro entry in {manifest_path}: "
                f"{required_sibling[0]}/{required_sibling[1]}"
            )

    return entries


def install_manifest(entries: list[dict[str, str]], output_path: pathlib.Path) -> None:
    """Write validated trusted macros to SwiftPM's security/macros.json."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(entries, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--manifest",
        type=pathlib.Path,
        default=TRUSTED_MACROS_PATH,
        help="Path to committed trusted-macros.json",
    )
    parser.add_argument(
        "--output",
        type=pathlib.Path,
        default=DEFAULT_OUTPUT_PATH,
        help="Destination path for SwiftPM macros.json (default: ~/Library/org.swift.swiftpm/security/macros.json)",
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--check",
        action="store_true",
        help="Validate trusted-macros.json without writing any files",
    )
    mode.add_argument(
        "--install",
        action="store_true",
        help="Validate and install trusted-macros.json to SwiftPM's security directory",
    )
    args = parser.parse_args(argv)

    try:
        entries = validate_manifest(manifest_path=args.manifest)
    except ValueError as exc:
        print(f"::error file=.github/ci/trusted-macros.json::{exc}", file=sys.stderr)
        return 1

    if args.install:
        install_manifest(entries, args.output)
        print(f"Installed {len(entries)} trusted macro(s) to {args.output}:")
    else:
        print(f"Validated {len(entries)} trusted macro(s) from {args.manifest}:")

    for entry in entries:
        print(f"  {entry['packageIdentity']} / {entry['targetName']} @ {entry['fingerprint']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
