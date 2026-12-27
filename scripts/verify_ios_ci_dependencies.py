"""Verify the pinned sibling package layout used by iOS CI, without changing it.

Xcode Cloud and GitHub Actions check out the manifest revisions. This helper
rejects drift before resolution, records the effective public native artifact,
and verifies the resolved graph against the app's committed Package.resolved.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / ".github/ci/ios-dependencies.json"
RESOLVED = ROOT / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
# Remote Swift macros that Xcode Cloud may run, each trusted at one exact commit.
# ci_scripts/ci_post_clone.sh installs this list as SwiftPM's macro trust file.
MACRO_TRUST = ROOT / "ci_scripts/macros.json"
MACRO_TRUST_FIELDS = {"fingerprint", "packageIdentity", "targetName"}
NAMES = {"Petrel", "PetrelCatbird", "CatbirdMLSCore"}
ARTIFACT_URL = re.compile(
    r"https://github\.com/joshlacal/CatbirdMLSCore/releases/download/"
    r"(v[0-9]+\.[0-9]+\.[0-9]+)/CatbirdMLSFFI\.xcframework\.zip"
)
LOCAL_PACKAGES = {
    "catbirddependencies": Path("Packages/CatbirdDependencies"),
    "catbirdmacros": Path("Packages/CatbirdMacros"),
    "catbirdshared": Path("Packages/CatbirdShared"),
    "catbirdstorycanvas": Path("Packages/CatbirdStoryCanvas"),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def write(reports, name, value):
    reports.mkdir(parents=True, exist_ok=True)
    (reports / name).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def manifest():
    value = json.loads(MANIFEST.read_text())
    require(value["schemaVersion"] == 1, "Unsupported iOS dependency manifest")
    require(set(value["packages"]) == NAMES, "Expected exactly the three sibling packages")
    for name, package in value["packages"].items():
        require(package["repository"] == f"joshlacal/{name}", f"Unexpected repository for {name}")
        require(re.fullmatch(r"[0-9a-f]{40}", package["revision"]), f"A full immutable revision is required for {name}")
    # The app, both wrappers and the public binary must agree on one Petrel revision.
    published = value["packages"]["Petrel"].get("publishedRevision")
    require(published == value["packages"]["Petrel"]["revision"],
            "Petrel checkout and published revision must match")
    artifact = value["nativeArtifact"]
    require(ARTIFACT_URL.fullmatch(artifact["url"]), "Expected a versioned CatbirdMLSFFI release URL")
    require(re.fullmatch(r"[0-9a-f]{64}", artifact["checksum"]), "Invalid native artifact checksum")
    return value


def macro_trust():
    entries = json.loads(MACRO_TRUST.read_text())
    require(isinstance(entries, list) and entries, "ci_scripts/macros.json must list at least one trusted macro")
    pins = {pin["identity"]: pin for pin in json.loads(RESOLVED.read_text())["pins"]}
    seen = set()
    for entry in entries:
        require(isinstance(entry, dict) and set(entry) == MACRO_TRUST_FIELDS, f"Trusted macro entries need exactly {sorted(MACRO_TRUST_FIELDS)}: {entry}")
        identity, target, fingerprint = entry["packageIdentity"], entry["targetName"], entry["fingerprint"]
        require(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", target), f"Invalid macro target name: {target}")
        require((identity, target) not in seen, f"Duplicate trusted macro: {identity} {target}")
        seen.add((identity, target))
        pin = pins.get(identity)
        require(pin is not None and pin.get("kind") == "remoteSourceControl", f"Trusted macro package {identity} is not a pinned remote package in Package.resolved")
        revision = pin["state"]["revision"]
        require(
            fingerprint == revision,
            f"ci_scripts/macros.json trusts {identity} {target} at {fingerprint}, but Package.resolved pins {revision}. "
            "Review the macro at the new revision, then set its fingerprint to that revision.",
        )
    return entries


def wrapper_manifests(expected):
    """Check both the published dependency declarations and SwiftPM's active local graph."""
    wrappers = {}
    for owner, dependencies in (("PetrelCatbird", ("Petrel",)), ("CatbirdMLSCore", ("Petrel", "PetrelCatbird"))):
        owner_dir = ROOT.parent / owner
        wrappers[owner] = json.loads(command(
            "swift", "package", "--manifest-cache", "none", "--package-path", str(owner_dir), "dump-package"
        ))
        source = (owner_dir / "Package.swift").read_text()
        for dependency in dependencies:
            selected = [
                (kind, entry.get("path") or entry.get("location"))
                for declaration in wrappers[owner]["dependencies"]
                for kind, entries in declaration.items()
                for entry in entries if entry.get("identity") == dependency.lower()
            ]
            # SwiftPM may shorten /private/tmp to /tmp on macOS. Compare canonical
            # absolute paths against the unsymlinked checkouts verified below.
            kind, location = selected[0] if len(selected) == 1 else (None, None)
            require(kind == "fileSystem" and isinstance(location, str) and Path(location).is_absolute()
                    and Path(location).resolve() == ROOT.parent / dependency,
                    f"{owner} must resolve {dependency} to its exact sibling checkout")
            package = expected["packages"][dependency]
            revision = package["revision"]
            rev_pattern = r'url:\s*"https://github.com/' + re.escape(package["repository"]) + r'(?:\.git)?",\s*revision:\s*"' + revision + '"'
            if re.search(rev_pattern, source):
                continue
            # Tagged SwiftPM wrappers (e.g., PetrelCatbird 2.0.0) declare a semantic version
            # requirement in Package.swift; verify the URL/version requirement and that
            # Package.resolved pins the exact expected commit revision.
            ver_pattern = r'url:\s*"https://github.com/' + re.escape(package["repository"]) + r'(?:\.git)?",\s*(?:\.upToNextMinor\(from:|from:|exact:)\s*"[^"]+"'
            require(re.search(ver_pattern, source), f"{owner}'s published {dependency} pin disagrees with CI")
            owner_resolved = owner_dir / "Package.resolved"
            require(owner_resolved.is_file(), f"{owner} is missing Package.resolved for versioned {dependency} dependency")
            owner_pins = json.loads(owner_resolved.read_text()).get("pins", [])
            expected_url = f'https://github.com/{package["repository"]}'
            matched = [
                p.get("state", {}).get("revision")
                for p in owner_pins
                if p.get("identity") == dependency.lower()
                and p.get("location", "").removesuffix(".git") == expected_url
            ]
            require(matched == [revision], f"{owner}'s Package.resolved {dependency} pin disagrees with CI: {matched}")

    return wrappers


def provenance(expected):
    """Validate pinned CatbirdMLSCore FFI provenance without requiring Swift."""
    artifact = expected["nativeArtifact"]
    tag = ARTIFACT_URL.fullmatch(artifact["url"]).group(1)
    root = ROOT.parent / "CatbirdMLSCore"
    require(root.is_dir(), f"Missing sibling CatbirdMLSCore checkout: {root}")
    release = json.loads((root / "Scripts/ffi-release-inputs.json").read_text())
    require(release["release_tag"] == tag and release["archive_sha256"] == artifact["checksum"],
            "Core release tag or archive checksum differs from the app pin")
    # sources.CatbirdMLSCore records the earlier compiler input, not the final tagged package.
    for name in ("Petrel", "PetrelCatbird"):
        require(release["sources"][name] == expected["packages"][name]["revision"],
                f"Core release inputs disagree with the app's {name} revision")

    integration = root / "DevelopmentIntegration"
    receipt = json.loads((integration / "spaces-apple-artifact-manifest.json").read_text())
    identity = receipt.pop("identity")
    payload = json.dumps(receipt, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()
    require(identity["algorithm"] == "sha256" and identity["canonical_sha256"] == hashlib.sha256(payload).hexdigest(),
            "Invalid Apple artifact manifest digest")
    require(receipt["selected_inputs"]["sha256"] == sha256(integration / "spaces-selected-inputs.json"),
            "Apple artifact source selection changed")
    binding = sha256(root / "Sources/CatbirdMLS/CatbirdMLS.swift")
    require(binding == release["generated_swift_sha256"] == receipt["interface"]["generated_swift"]["sha256"],
            "Generated Swift bindings differ from the published artifact")
    build = receipt["build"]
    require(receipt["scope"] == "apple-native-uniffi" and receipt["qualification"] == "reviewed-source"
            and build["apple_artifact_scope"] == "apple-all-targets" and build["cargo_profile"] == "release",
            "Expected a reviewed all-targets Apple release")
    features = build["explicit_features"]
    require(isinstance(features, list) and "labyrinth" in features, "Missing encrypted backup support")
    if "features" in release:
        require(release["features"] == features, "Core and Apple release features differ")
    # Rust is compiled into the framework. A matching Swift package alone
    # cannot establish which SDK was used to build the native client.
    for sdk in ("Petrel", "PetrelCatbird"):
        require(release["sources"].get(sdk + "-rust") == release["sources"][sdk],
                f"Native and Swift {sdk} revisions must match")
    for name in ("catbird-mls", "catbird-atproto", "labyrinth", "Petrel", "PetrelCatbird",
                 "Petrel-rust", "PetrelCatbird-rust"):
        require(receipt["source"]["repositories"][name]["commit"] == release["sources"][name],
                f"Core and Apple release records disagree on {name}")

    # Core publication requires a lightweight tag pointing directly at the final
    # wrapper commit. --refs deliberately excludes peeled annotated tags.
    pin = expected["packages"]["CatbirdMLSCore"]
    ref = f"refs/tags/{tag}"
    advertised = command("git", "ls-remote", "--refs", f"https://github.com/{pin['repository']}.git", ref)
    require(advertised.splitlines() == [f"{pin['revision']}\t{ref}"],
            f"Release tag {tag} must point directly at the pinned CatbirdMLSCore commit")
    print(f"Verified CatbirdMLSFFI {tag} SHA-256 {artifact['checksum']} with features {', '.join(features)}")


def public_native_artifact(expected, core):
    """Validate the active SwiftPM binary against the pinned wrapper and its release records."""
    artifact = expected["nativeArtifact"]
    targets = {target["name"]: target for target in core["targets"]}
    ffi = targets["CatbirdMLSFFI"]
    require(ffi.get("type") == "binary" and not ffi.get("path")
            and all(ffi.get(key) == value for key, value in artifact.items()),
            "Core did not select the pinned public native artifact")
    require(targets["CatbirdMLS"].get("path") == "Sources/CatbirdMLS", "Core selected incompatible Spaces bindings")
    require("CATBIRD_MLS_VERIFIED_SPACE_FFI" not in json.dumps(core), "Public native CI must not enable Spaces capability")
    provenance(expected)


def configured_origin(path):
    """Read the repo's configured origin URL without host-level insteadOf rewrites.

    Xcode Cloud injects a global url.http://github.com/.insteadOf=https://github.com/
    rule to route fetches through its local proxy, which causes `git remote get-url`
    to report http:// even when ci_post_clone.sh configured https://.
    """
    return command("git", "-C", str(path), "config", "--local", "--get", "remote.origin.url")


def checkouts(expected, reports):
    require(os.environ.get("CATBIRD_MLS_LOCAL_INTEGRATION") == "1", "CI must use the pinned sibling SDKs")
    require(os.environ.get("PETREL_LOCAL_INTEGRATION", "1") == "1", "CI must use the pinned Petrel sibling")
    require("CATBIRD_MLS_FFI_PATH" not in os.environ, "CI must use the published native artifact")
    project = (ROOT / "Catbird.xcodeproj/project.pbxproj").read_text()
    paths = set(re.findall(r"relativePath = \.\./([^;]+);", project))
    require(paths == NAMES, f"Project sibling paths differ from the manifest: {paths}")
    local_refs = set(re.findall(r'isa = XCLocalSwiftPackageReference;\s*relativePath = "?([^";]+)"?;', project))
    expected_local_refs = {f"../{name}" for name in NAMES} | {str(rel) for rel in LOCAL_PACKAGES.values()}
    require(local_refs == expected_local_refs, f"Project local package paths differ from expected set: {local_refs}")
    for identity, rel in LOCAL_PACKAGES.items():
        path = ROOT / rel
        require(path.is_dir() and path.resolve() == path and (path / "Package.swift").is_file(), f"Missing or invalid in-repo package {identity}: {path}")
    checked = {}
    for name, package in expected["packages"].items():
        path = ROOT.parent / name
        require(path.is_dir() and path.resolve() == path, f"Missing or symlinked sibling: {path}")
        revision = command("git", "-C", str(path), "rev-parse", "HEAD")
        require(revision == package["revision"], f"Wrong {name} revision: {revision}")
        origin = configured_origin(path)
        require(origin.removesuffix(".git") == f'https://github.com/{package["repository"]}', f"Wrong {name} origin: {origin}")
        require(not command("git", "-C", str(path), "status", "--porcelain"), f"Modified sibling checkout: {name}")
        checked[name] = {**package, "packageManifestSHA256": sha256(path / "Package.swift")}

    core = wrapper_manifests(expected)["CatbirdMLSCore"]
    public_native_artifact(expected, core)
    write(reports, "dependencies-before-resolution.json", {
        "appRevision": command("git", "-C", str(ROOT), "rev-parse", "HEAD"),
        "dependencyManifestSHA256": sha256(MANIFEST),
        "packages": checked,
        "nativeArtifact": expected["nativeArtifact"],
        "resolvedPins": json.loads(RESOLVED.read_text())["pins"],
    })


def resolved(expected, reports, packages):
    before = json.loads((reports / "dependencies-before-resolution.json").read_text())
    pins = {pin["identity"]: pin for pin in before["resolvedPins"]}
    require(json.loads(RESOLVED.read_text())["pins"] == before["resolvedPins"], "Resolution changed the committed package pins")
    state = json.loads((packages / "workspace-state.json").read_text())["object"]
    seen = set()
    siblings = {name.lower(): name for name in NAMES}
    for dependency in state["dependencies"]:
        package = dependency["packageRef"]
        identity = package["identity"]
        require(identity not in seen, f"Duplicate resolved dependency: {identity}")
        seen.add(identity)
        if identity in siblings:
            path = ROOT.parent / siblings[identity]
            require(package["kind"] == "fileSystem" and Path(package["location"]) == path, f"Wrong sibling resolution: {identity}")
            require(command("git", "-C", str(path), "rev-parse", "HEAD") == expected["packages"][siblings[identity]]["revision"], f"Sibling moved during resolution: {identity}")
        elif identity in LOCAL_PACKAGES:
            path = ROOT / LOCAL_PACKAGES[identity]
            require(package["kind"] == "fileSystem" and Path(package["location"]) == path, f"Wrong in-repo package resolution: {identity}")
        else:
            require(identity in pins and package["kind"] == "remoteSourceControl", f"Unpinned dependency: {identity}")
            require(package["location"].removesuffix(".git") == pins[identity]["location"].removesuffix(".git"), f"Unexpected repository: {identity}")
            checkout = packages / "checkouts" / dependency["subpath"]
            require(command("git", "-C", str(checkout), "rev-parse", "HEAD") == pins[identity]["state"]["revision"], f"Wrong resolved revision: {identity}")
    require(seen == set(pins) | set(siblings) | set(LOCAL_PACKAGES), "Resolved graph is incomplete")
    ffi = [artifact for artifact in state["artifacts"] if artifact["packageRef"]["identity"] == "catbirdmlscore" and artifact["targetName"] == "CatbirdMLSFFI"]
    require(len(ffi) == 1, "Expected exactly one resolved MLS native artifact")
    require(ffi[0]["source"] == {"type": "remote", **expected["nativeArtifact"]}, "Resolved native artifact drifted")
    write(reports, "dependencies-after-resolution.json", state)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("manifest", "macro-trust", "provenance", "checkouts", "resolved"))
    parser.add_argument("--reports", type=Path)
    parser.add_argument("--source-packages", type=Path)
    args = parser.parse_args()
    expected = manifest()
    trusted_macros = macro_trust()
    if args.stage == "macro-trust":
        print(json.dumps(trusted_macros, indent=2))
    elif args.stage == "manifest":
        for name, package in expected["packages"].items():
            print(f"{name.lower()}_revision={package['revision']}")
    elif args.stage == "provenance":
        provenance(expected)
    else:
        require(args.reports is not None, "--reports is required")
        if args.stage == "checkouts":
            checkouts(expected, args.reports)
        else:
            require(args.source_packages is not None, "--source-packages is required")
            resolved(expected, args.reports, args.source_packages)


if __name__ == "__main__":
    main()
