#!/usr/bin/env python3
"""Detect drift in Catbird's sibling pins, CatbirdMLSFFI, and direct Swift packages.

Compares:
  * .github/ci/ios-dependencies.json (Petrel, PetrelCatbird, CatbirdMLSCore
    revisions and CatbirdMLSFFI nativeArtifact release tag)
  * CatbirdMLSCore/Package.swift (Petrel and PetrelCatbird revision pins and
    CatbirdMLSFFI binaryTarget release tag)
  * Direct remote Swift packages declared in Packages/CatbirdDependencies/Package.swift
    and Packages/CatbirdMacros/Package.swift against the workspace Package.resolved
    and latest upstream GitHub tags.

Read-only report generator: never mutates files or automates CatbirdMLSFFI
checksum changes (which require paired native receipt verification enforced by
CatbirdMLSCore/Package.swift).
"""

import argparse
import json
import os
import pathlib
import re
import sys
import urllib.error
import urllib.request

SCRIPTS_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from check_package_lockfile import (  # noqa: E402
    DEFAULT_WORKSPACE_RESOLVED,
    SemVer,
    extract_github_repo,
    load_resolved_pins,
    parse_package_swift,
)

ROOT = SCRIPTS_DIR.parent
DEFAULT_MANIFEST = ROOT / ".github/ci/ios-dependencies.json"
DEFAULT_SWIFT_PACKAGE_MANIFESTS = (
    ROOT / "Packages/CatbirdDependencies/Package.swift",
    ROOT / "Packages/CatbirdMacros/Package.swift",
)
API_BASE = "https://api.github.com"

FFI_TAG_PATTERN = re.compile(
    r"https://github\.com/joshlacal/CatbirdMLSCore/releases/download/(?P<tag>[^/]+)/CatbirdMLSFFI\.xcframework\.zip"
)
SWIFT_REV_PATTERN = re.compile(
    r'url:\s*"https://github\.com/(?P<repo>joshlacal/(?:Petrel|PetrelCatbird))(?:\.git)?",\s*revision:\s*"(?P<rev>[0-9a-f]{40})"',
    re.DOTALL,
)


def github_get(url, token=None, accept="application/vnd.github+json"):
    headers = {
        "Accept": accept,
        "User-Agent": "catbird-sibling-drift-check",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode("utf-8")


def github_json(path, token=None):
    return json.loads(github_get(f"{API_BASE}{path}", token=token))


def parse_ffi_tag(url):
    match = FFI_TAG_PATTERN.search(url)
    return match.group("tag") if match else None


def parse_mlscore_package_swift(text):
    revisions = {}
    for match in SWIFT_REV_PATTERN.finditer(text):
        repo = match.group("repo")
        name = repo.split("/")[-1]
        revisions[name] = match.group("rev")
    ffi_tag = parse_ffi_tag(text)
    return revisions, ffi_tag


def fetch_latest_repo_info(repo, token=None):
    meta = github_json(f"/repos/{repo}", token=token)
    default_branch = meta.get("default_branch", "main")
    commit = github_json(f"/repos/{repo}/commits/{default_branch}", token=token)
    latest_sha = commit["sha"]
    latest_release = None
    try:
        release = github_json(f"/repos/{repo}/releases/latest", token=token)
        latest_release = release.get("tag_name")
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
    return {
        "repository": repo,
        "default_branch": default_branch,
        "latest_sha": latest_sha,
        "latest_release": latest_release,
    }


def fetch_mlscore_package_swift(repo, ref, token=None, local_path=None):
    if local_path is not None:
        return pathlib.Path(local_path).read_text()
    url = f"https://raw.githubusercontent.com/{repo}/{ref}/Package.swift"
    return github_get(url, token=token, accept="text/plain")


def fetch_latest_semver_tag(repo, token=None, include_prerelease=False):
    """Return (tag_name, SemVer) for the highest matching upstream GitHub tag."""
    candidates = []

    try:
        release = github_json(f"/repos/{repo}/releases/latest", token=token)
        tag_name = release.get("tag_name")
        if tag_name:
            candidates.append(tag_name)
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise

    try:
        tags = github_json(f"/repos/{repo}/tags?per_page=100", token=token)
        if isinstance(tags, list):
            for tag in tags:
                name = tag.get("name")
                if name:
                    candidates.append(name)
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise

    best_tag = None
    best_ver = None
    for tag_name in candidates:
        try:
            ver = SemVer.parse(tag_name, allow_v_prefix=True)
        except ValueError:
            continue
        if ver.prerelease and not include_prerelease:
            continue
        if best_ver is None or ver > best_ver:
            best_ver = ver
            best_tag = tag_name
    return best_tag, best_ver


def collect_swift_package_drift(package_manifests, resolved_path, token=None):
    """Compare direct remote Swift packages against workspace Package.resolved and upstream tags."""
    workspace_pins = load_resolved_pins(resolved_path) if resolved_path and resolved_path.is_file() else {}
    entries = []
    drift_items = []

    for manifest_path in package_manifests:
        manifest_path = pathlib.Path(manifest_path)
        if not manifest_path.is_file():
            continue
        manifest_rel = (
            manifest_path.relative_to(ROOT).as_posix()
            if manifest_path.is_relative_to(ROOT)
            else str(manifest_path)
        )
        for req in parse_package_swift(manifest_path.read_text(encoding="utf-8")):
            pin = workspace_pins.get(req.identity)
            state = pin.get("state", {}) if pin else {}
            pinned_version = state.get("version")
            pinned_revision = state.get("revision")
            pinned_semver = None
            if pinned_version:
                try:
                    pinned_semver = SemVer.parse(pinned_version)
                except ValueError:
                    pinned_semver = None

            github_repo = extract_github_repo(req.url)
            latest_tag = None
            latest_semver = None
            if github_repo:
                latest_tag, latest_semver = fetch_latest_semver_tag(
                    github_repo,
                    token=token,
                    include_prerelease=bool(pinned_semver and pinned_semver.prerelease),
                )

            drifted = False
            within_range = None
            if req.kind == "revision":
                status = "Pinned by revision"
            elif pinned_semver is not None and latest_semver is not None:
                if latest_semver > pinned_semver:
                    drifted = True
                    within_range = req.satisfies_version(latest_semver)
                    if within_range:
                        status = "Update available (in range)"
                        scope = "within current requirement"
                    else:
                        status = "Update available (manifest bump)"
                        scope = "requires manifest update"
                    drift_items.append(
                        f"`{req.identity}` (`{manifest_rel}`) is pinned to `{pinned_version}` "
                        f"(declares `{req.raw}`), while upstream `{github_repo}` has newer tag "
                        f"`{latest_tag}` ({scope})."
                    )
                else:
                    status = "Up to date"
            elif pinned_semver is None and pinned_revision is None:
                drifted = True
                status = "Missing from Package.resolved"
                drift_items.append(
                    f"`{req.identity}` (`{manifest_rel}`) is missing from `Package.resolved`."
                )
            elif latest_tag is None:
                status = "No SemVer tags"
            else:
                status = "Up to date"

            entries.append({
                "identity": req.identity,
                "manifest": manifest_rel,
                "repository": github_repo or req.url,
                "requirement": req.raw,
                "pinned_version": pinned_version,
                "pinned_revision": pinned_revision,
                "upstream_latest_tag": latest_tag,
                "within_manifest_range": within_range,
                "status": status,
                "drifted": drifted,
            })

    return entries, drift_items


def build_report(
    manifest_path,
    token=None,
    mlscore_package_swift_path=None,
    resolved_path=DEFAULT_WORKSPACE_RESOLVED,
    package_manifests=DEFAULT_SWIFT_PACKAGE_MANIFESTS,
):
    manifest = json.loads(manifest_path.read_text())
    packages = manifest["packages"]
    manifest_ffi_tag = parse_ffi_tag(manifest["nativeArtifact"]["url"])

    mlscore_repo = packages["CatbirdMLSCore"]["repository"]
    mlscore_rev = packages["CatbirdMLSCore"]["revision"]
    mlscore_swift = fetch_mlscore_package_swift(
        mlscore_repo,
        mlscore_rev,
        token=token,
        local_path=mlscore_package_swift_path,
    )
    mlscore_pins, mlscore_ffi_tag = parse_mlscore_package_swift(mlscore_swift)

    siblings = []
    drift_items = []

    for name in ("Petrel", "PetrelCatbird", "CatbirdMLSCore"):
        repo = packages[name]["repository"]
        pinned = packages[name]["revision"]
        upstream = fetch_latest_repo_info(repo, token=token)
        latest = upstream["latest_sha"]
        mlscore_pin = mlscore_pins.get(name)
        manifest_drifted = pinned != latest
        mlscore_drifted = mlscore_pin is not None and mlscore_pin != latest
        pin_mismatch = mlscore_pin is not None and mlscore_pin != pinned

        if manifest_drifted:
            drift_items.append(
                f"`{name}` in `.github/ci/ios-dependencies.json` is pinned to `{pinned[:12]}` "
                f"(upstream `{upstream['default_branch']}` is `{latest[:12]}`)."
            )
        if pin_mismatch:
            drift_items.append(
                f"`{name}` in `CatbirdMLSCore/Package.swift` (`{mlscore_pin[:12]}`) differs from "
                f"`.github/ci/ios-dependencies.json` (`{pinned[:12]}`)."
            )
        elif mlscore_drifted:
            drift_items.append(
                f"`{name}` in `CatbirdMLSCore/Package.swift` is pinned to `{mlscore_pin[:12]}` "
                f"(upstream `{upstream['default_branch']}` is `{latest[:12]}`)."
            )

        siblings.append({
            "name": name,
            "repository": repo,
            "manifest_revision": pinned,
            "mlscore_package_revision": mlscore_pin,
            "upstream_branch": upstream["default_branch"],
            "upstream_revision": latest,
            "upstream_latest_release": upstream["latest_release"],
            "drifted": manifest_drifted or mlscore_drifted or pin_mismatch,
        })

    mlscore_latest_release = next(
        (s["upstream_latest_release"] for s in siblings if s["name"] == "CatbirdMLSCore"),
        None,
    )
    ffi_drifted = False
    if mlscore_latest_release and manifest_ffi_tag != mlscore_latest_release:
        ffi_drifted = True
        drift_items.append(
            f"`CatbirdMLSFFI` in `.github/ci/ios-dependencies.json` is `{manifest_ffi_tag}`, "
            f"while latest `CatbirdMLSCore` release is `{mlscore_latest_release}`."
        )
    if mlscore_ffi_tag and manifest_ffi_tag != mlscore_ffi_tag:
        ffi_drifted = True
        drift_items.append(
            f"`CatbirdMLSFFI` in `CatbirdMLSCore/Package.swift` (`{mlscore_ffi_tag}`) differs from "
            f"`.github/ci/ios-dependencies.json` (`{manifest_ffi_tag}`)."
        )

    swift_packages = []
    if package_manifests:
        swift_packages, swift_drift_items = collect_swift_package_drift(
            package_manifests,
            resolved_path,
            token=token,
        )
        drift_items.extend(swift_drift_items)

    return {
        "siblings": siblings,
        "native_artifact": {
            "manifest_tag": manifest_ffi_tag,
            "mlscore_package_tag": mlscore_ffi_tag,
            "upstream_latest_release": mlscore_latest_release,
            "drifted": ffi_drifted,
        },
        "swift_packages": swift_packages,
        "drift_detected": bool(drift_items),
        "drift_items": drift_items,
    }


def render_markdown(report):
    lines = [
        "## Sibling & CatbirdMLSFFI Dependency Drift Report",
        "",
        "| Dependency | `ios-dependencies.json` | `CatbirdMLSCore/Package.swift` | Upstream HEAD | Latest Release | Status |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for s in report["siblings"]:
        mlscore_col = f"`{s['mlscore_package_revision'][:12]}`" if s["mlscore_package_revision"] else "—"
        rel_col = f"`{s['upstream_latest_release']}`" if s["upstream_latest_release"] else "—"
        status = "Drift detected" if s["drifted"] else "Up to date"
        lines.append(
            f"| `{s['name']}` | `{s['manifest_revision'][:12]}` | {mlscore_col} | "
            f"`{s['upstream_revision'][:12]}` (`{s['upstream_branch']}`) | {rel_col} | {status} |"
        )

    ffi = report["native_artifact"]
    ffi_status = "Drift detected" if ffi["drifted"] else "Up to date"
    lines.append(
        f"| `CatbirdMLSFFI` | `{ffi['manifest_tag'] or 'unknown'}` | "
        f"`{ffi['mlscore_package_tag'] or 'unknown'}` | — | "
        f"`{ffi['upstream_latest_release'] or '—'}` | {ffi_status} |"
    )
    lines.append("")

    swift_packages = report.get("swift_packages") or []
    if swift_packages:
        lines.extend([
            "### Direct Swift Package Updates",
            "",
            "| Package | Manifest | Requirement | Pinned (`Package.resolved`) | Latest Upstream Tag | Status |",
            "| --- | --- | --- | --- | --- | --- |",
        ])
        for pkg in swift_packages:
            if pkg["pinned_version"]:
                pinned_col = f"`{pkg['pinned_version']}`"
            elif pkg["pinned_revision"]:
                pinned_col = f"`{pkg['pinned_revision'][:12]}`"
            else:
                pinned_col = "—"
            tag_col = f"`{pkg['upstream_latest_tag']}`" if pkg["upstream_latest_tag"] else "—"
            lines.append(
                f"| `{pkg['identity']}` | `{pkg['manifest']}` | `{pkg['requirement']}` | "
                f"{pinned_col} | {tag_col} | {pkg['status']} |"
            )
        lines.append("")

    if report["drift_detected"]:
        lines.append("### Drift Details")
        for item in report["drift_items"]:
            lines.append(f"- {item}")
        lines.append("")
        lines.append(
            "> **Guardrail**: Do not automate `CatbirdMLSFFI` URL/checksum updates without verifying the "
            "paired native receipts (`DevelopmentIntegration/spaces-apple-artifact-manifest.json`, "
            "`DevelopmentIntegration/spaces-selected-inputs.json`, and `Scripts/ffi-release-inputs.json`) "
            "enforced by `CatbirdMLSCore/Package.swift`. When updating direct Swift packages, re-resolve "
            "`Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` and regenerate "
            "`Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift`."
        )
    else:
        lines.append(
            "All sibling repository pins, `CatbirdMLSFFI` release tags, and direct Swift packages are up to date."
        )

    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=pathlib.Path, default=DEFAULT_MANIFEST,
                        help="Path to .github/ci/ios-dependencies.json")
    parser.add_argument("--mlscore-package-swift", type=pathlib.Path, default=None,
                        help="Optional local CatbirdMLSCore/Package.swift path instead of fetching from GitHub")
    parser.add_argument("--workspace-resolved", type=pathlib.Path, default=DEFAULT_WORKSPACE_RESOLVED,
                        help="Path to the workspace Package.resolved lockfile")
    parser.add_argument("--package-manifest", type=pathlib.Path, action="append", default=None,
                        help="Swift Package.swift manifest to check for upstream tag updates (repeatable)")
    parser.add_argument("--summary-file", type=pathlib.Path, default=None,
                        help="Optional path to append Markdown summary (e.g. $GITHUB_STEP_SUMMARY)")
    parser.add_argument("--json-file", type=pathlib.Path, default=None,
                        help="Optional path to write structured JSON report")
    parser.add_argument("--fail-on-drift", action="store_true",
                        help="Exit with non-zero status when drift is detected")
    args = parser.parse_args()

    package_manifests = (
        tuple(args.package_manifest)
        if args.package_manifest is not None
        else DEFAULT_SWIFT_PACKAGE_MANIFESTS
    )

    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    report = build_report(
        args.manifest,
        token=token,
        mlscore_package_swift_path=args.mlscore_package_swift,
        resolved_path=args.workspace_resolved,
        package_manifests=package_manifests,
    )
    markdown = render_markdown(report)
    print(markdown)

    if args.summary_file is not None:
        with args.summary_file.open("a", encoding="utf-8") as handle:
            handle.write(markdown + "\n")

    if args.json_file is not None:
        args.json_file.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    if report["drift_detected"]:
        for item in report["drift_items"]:
            print(f"::warning::{item}")
        if args.fail_on_drift:
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
