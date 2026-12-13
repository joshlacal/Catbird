#!/usr/bin/env python3
"""Detect drift in Catbird's sibling pins and CatbirdMLSFFI release version.

Compares:
  * .github/ci/ios-dependencies.json (Petrel, PetrelCatbird, CatbirdMLSCore
    revisions and CatbirdMLSFFI nativeArtifact release tag)
  * CatbirdMLSCore/Package.swift (Petrel and PetrelCatbird revision pins and
    CatbirdMLSFFI binaryTarget release tag)
against the latest upstream default-branch commits and GitHub releases.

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

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_MANIFEST = ROOT / ".github/ci/ios-dependencies.json"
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


def build_report(manifest_path, token=None, mlscore_package_swift_path=None):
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

    return {
        "siblings": siblings,
        "native_artifact": {
            "manifest_tag": manifest_ffi_tag,
            "mlscore_package_tag": mlscore_ffi_tag,
            "upstream_latest_release": mlscore_latest_release,
            "drifted": ffi_drifted,
        },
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

    if report["drift_detected"]:
        lines.append("### Drift Details")
        for item in report["drift_items"]:
            lines.append(f"- {item}")
        lines.append("")
        lines.append(
            "> **Guardrail**: Do not automate `CatbirdMLSFFI` URL/checksum updates without verifying the "
            "paired native receipts (`DevelopmentIntegration/spaces-apple-artifact-manifest.json`, "
            "`DevelopmentIntegration/spaces-selected-inputs.json`, and `Scripts/ffi-release-inputs.json`) "
            "enforced by `CatbirdMLSCore/Package.swift`."
        )
    else:
        lines.append("All sibling repository pins and `CatbirdMLSFFI` release tags are up to date.")

    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=pathlib.Path, default=DEFAULT_MANIFEST,
                        help="Path to .github/ci/ios-dependencies.json")
    parser.add_argument("--mlscore-package-swift", type=pathlib.Path, default=None,
                        help="Optional local CatbirdMLSCore/Package.swift path instead of fetching from GitHub")
    parser.add_argument("--summary-file", type=pathlib.Path, default=None,
                        help="Optional path to append Markdown summary (e.g. $GITHUB_STEP_SUMMARY)")
    parser.add_argument("--json-file", type=pathlib.Path, default=None,
                        help="Optional path to write structured JSON report")
    parser.add_argument("--fail-on-drift", action="store_true",
                        help="Exit with non-zero status when drift is detected")
    args = parser.parse_args()

    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    report = build_report(
        args.manifest,
        token=token,
        mlscore_package_swift_path=args.mlscore_package_swift,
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
