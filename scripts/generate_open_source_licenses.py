#!/usr/bin/env python3
"""Regenerate Catbird's Open Source Licenses screen data from resolved Swift packages.

Reads Catbird.xcodeproj's Package.resolved, finds each package's checkout in the
Xcode SourcePackages directory, and writes the license and NOTICE text of every
package linked into the app to
Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift.

Run after changing package dependencies:

    scripts/generate_open_source_licenses.py --source-packages \
        ~/Library/Developer/Xcode/DerivedData/Catbird-<hash>/SourcePackages

Verification modes (neither writes anything):

    --check            Regenerate in memory from the checkouts and fail if the
                       committed catalog differs (needs --source-packages).
    --check-metadata   Offline check, no checkouts needed: every pin in
                       Package.resolved must be either catalogued or listed in
                       NOT_SHIPPED, and each catalogued entry's version and URL
                       must match Package.resolved. Runs on Linux CI.
"""

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
UMBRELLA_RESOLVED = ROOT / "Packages/CatbirdDependencies/Package.resolved"
OUTPUT = ROOT / "Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift"
PETREL = ROOT.parent / "Petrel"

# Display metadata for linked third-party packages, keyed by Package.resolved identity.
PACKAGES = {
    "adaptiveglyphkit": ("AdaptiveGlyphKit", "Josh LaCalamito", "MIT"),
    "emojikit": ("EmojiKit", "Daniel Saidi", "MIT"),
    "grdb.swift": ("GRDB", "Gwendal Roué", "MIT"),
    "lazypager": ("LazyPager", "Brian Floersch", "MIT"),
    "mantis": ("Mantis", "Yingtao Guo", "MIT"),
    "nuke": ("Nuke", "Alexander Grebenyuk", "MIT"),
    "pkl-swift": ("Pkl Swift", "Apple Inc.", "Apache 2.0"),
    "semanticversion": ("SemanticVersion", "Swift Package Index", "Apache 2.0"),
    "sentry-cocoa": ("Sentry", "Sentry", "MIT"),
    "sqlcipher.swift": ("SQLCipher.swift", "Zetetic", "BSD"),
    "swift-asn1": ("Swift ASN.1", "Apple Inc.", "Apache 2.0"),
    "swift-async-dns-resolver": ("Swift Async DNS Resolver", "Apple Inc.", "Apache 2.0"),
    "swift-collections": ("Swift Collections", "Apple Inc.", "Apache 2.0"),
    "swift-crypto": ("Swift Crypto", "Apple Inc.", "Apache 2.0"),
    "swift-log": ("Swift Logging API", "Apple Inc.", "Apache 2.0"),
    "swift-secp256k1": ("swift-secp256k1", "Timechain Software Initiative, Inc.", "MIT"),
    "swift-serialization-simd": (
        "Swift Serialization (SIMD fork)", "Apple Inc. and the Swift project authors", "Apache 2.0"),
    "swift-system": ("Swift System", "Apple Inc.", "Apache 2.0"),
    "swiftcbor": ("SwiftCBOR", "Val Packett", "Unlicense"),
    "zstd": ("Zstandard", "Meta Platforms, Inc.", "BSD"),
}

# Pins in Package.resolved that are deliberately not in the catalog, with the reason.
# A new pin must be added to PACKAGES or here, or --check-metadata fails.
NOT_SHIPPED = {
    "bluemojikit": "Catbird's own package; no third-party license to reproduce",
    "catbirdbrand": "Catbird's own package; no third-party license to reproduce",
    "petrelbluemoji": "Catbird's own package; no third-party license to reproduce",
    "swift-syntax": "build-time macro dependency; not linked into the app",
}

# Extra notices for code vendored inside a package, relative to its checkout.
EXTRA_NOTICES = {
    "swift-secp256k1": ["Sources/libsecp256k1/COPYING", "Sources/P256K/swift-crypto/LICENSE.txt"],
}

LICENSE_NAMES = ["LICENSE", "LICENSE.txt", "LICENSE.md", "UNLICENSE", "COPYING"]
NOTICE_NAMES = ["NOTICE", "NOTICE.txt", "NOTICE.md"]

ENTRY_PATTERN = re.compile(
    r'OpenSourceLicense\(name: "(?P<name>[^"]*)", author: "[^"]*", '
    r'version: (?:"(?P<version>[^"]*)"|nil), url: URL\(string: "(?P<url>[^"]*)"\)!'
)


def first_existing(directory, names):
    for name in names:
        path = directory / name
        if path.is_file():
            return path
    return None


def swift_literal(text):
    hashes = "#"
    while f'"""{hashes}' in text or f'"{hashes}' in text:
        hashes += "#"
    return f'{hashes}"""\n{text.rstrip()}\n"""{hashes}'


def checkout_directory(checkouts, location):
    name = location.rstrip("/").split("/")[-1]
    if name.endswith(".git"):
        name = name[:-4]
    return checkouts / name


def display_url(location):
    return location.removesuffix(".git")


def load_pins(path=RESOLVED):
    return json.loads(path.read_text())["pins"]


def build_entries(pins, checkouts, petrel):
    entries = []
    for pin in pins:
        identity = pin["identity"]
        if identity not in PACKAGES:
            continue
        name, author, license_kind = PACKAGES[identity]
        directory = checkout_directory(checkouts, pin["location"])
        license_file = first_existing(directory, LICENSE_NAMES)
        if license_file is None:
            sys.exit(f"No license file for {identity} in {directory}")
        parts = [license_file.read_text()]
        notice = first_existing(directory, NOTICE_NAMES)
        if notice is not None:
            parts.append(notice.read_text())
        for extra in EXTRA_NOTICES.get(identity, []):
            parts.append((directory / extra).read_text())
        entries.append((name, author, pin["state"].get("version"), display_url(pin["location"]), license_kind,
                        "\n\n".join(p.strip() for p in parts)))

    petrel_license = first_existing(petrel, LICENSE_NAMES)
    if petrel_license is None:
        sys.exit(f"No license file for Petrel in {petrel}")
    entries.append(("Petrel", "Josh LaCalamito", None, "https://github.com/joshlacal/Petrel", "MIT",
                    petrel_license.read_text().strip()))
    entries.sort(key=lambda entry: entry[0].lower())
    return entries


def render(entries):
    texts = []
    lines = [
        "// Generated by scripts/generate_open_source_licenses.py. Do not edit by hand.",
        "",
        "import Foundation",
        "",
        "/// A package linked into Catbird, with the license and notice text it requires to ship.",
        "struct OpenSourceLicense: Identifiable, Hashable, Sendable {",
        "  let name: String",
        "  let author: String",
        "  let version: String?",
        "  let url: URL",
        "  let license: String",
        "  let text: String",
        "  var id: String { name }",
        "}",
        "",
        "enum OpenSourceLicenseCatalog {",
        "  static let all: [OpenSourceLicense] = [",
    ]
    for name, author, version, url, license_kind, text in entries:
        if text not in texts:
            texts.append(text)
        index = texts.index(text)
        version_literal = f'"{version}"' if version else "nil"
        lines.append(
            f'    OpenSourceLicense(name: "{name}", author: "{author}", version: {version_literal}, '
            f'url: URL(string: "{url}")!, license: "{license_kind}", text: text{index}),'
        )
    lines.append("  ]")
    for index, text in enumerate(texts):
        lines.append("")
        lines.append(f"  private static let text{index} = {swift_literal(text)}")
    lines.append("}")
    return "\n".join(lines) + "\n"


def check_metadata(pins, catalog_text):
    """Return a list of problems between Package.resolved and the committed catalog."""
    problems = []
    catalogued = {m["name"]: m for m in ENTRY_PATTERN.finditer(catalog_text)}
    expected_names = {"Petrel"}
    for pin in pins:
        identity = pin["identity"]
        if identity in NOT_SHIPPED:
            continue
        if identity not in PACKAGES:
            problems.append(f"{identity}: new pin in Package.resolved is neither in PACKAGES nor NOT_SHIPPED "
                            "in scripts/generate_open_source_licenses.py")
            continue
        name = PACKAGES[identity][0]
        expected_names.add(name)
        entry = catalogued.get(name)
        if entry is None:
            problems.append(f"{identity}: no catalog entry named {name!r}")
            continue
        version = pin["state"].get("version")
        if entry["version"] != version:
            problems.append(f"{identity}: catalog version {entry['version']} != resolved {version}")
        if entry["url"] != display_url(pin["location"]):
            problems.append(f"{identity}: catalog URL {entry['url']} != resolved {display_url(pin['location'])}")
    for name in sorted(set(catalogued) - expected_names):
        problems.append(f"{name}: catalog entry has no matching pin in Package.resolved")
    for identity in sorted((set(PACKAGES) | set(NOT_SHIPPED)) - {pin["identity"] for pin in pins}):
        problems.append(f"{identity}: listed in the generator but not pinned in Package.resolved")
    return problems


def check_umbrella_lockfile(umbrella_pins, xcode_pins, catalog_text):
    """Return problems when Packages/CatbirdDependencies/Package.resolved drifts from Xcode or the catalog."""
    problems = []
    xcode_by_id = {pin["identity"]: pin for pin in xcode_pins}
    catalogued = {m["name"]: m for m in ENTRY_PATTERN.finditer(catalog_text)}
    for pin in umbrella_pins:
        identity = pin["identity"]
        if identity not in PACKAGES and identity not in NOT_SHIPPED:
            problems.append(
                f"{identity}: pin in Packages/CatbirdDependencies/Package.resolved is neither in "
                "PACKAGES nor NOT_SHIPPED in scripts/generate_open_source_licenses.py"
            )
            continue
        xcode_pin = xcode_by_id.get(identity)
        if xcode_pin is not None and xcode_pin.get("state") != pin.get("state"):
            problems.append(
                f"{identity}: Packages/CatbirdDependencies/Package.resolved state {pin.get('state')} "
                f"!= Catbird.xcodeproj Package.resolved state {xcode_pin.get('state')}"
            )
        if identity in PACKAGES:
            name = PACKAGES[identity][0]
            entry = catalogued.get(name)
            version = pin["state"].get("version")
            if entry is None:
                problems.append(f"{identity}: no catalog entry named {name!r}")
            else:
                if entry["version"] != version:
                    problems.append(
                        f"{identity}: catalog version {entry['version']} != umbrella resolved {version}"
                    )
                if entry["url"] != display_url(pin["location"]):
                    problems.append(
                        f"{identity}: catalog URL {entry['url']} != umbrella resolved {display_url(pin['location'])}"
                    )
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source-packages", type=pathlib.Path,
                        help="Xcode SourcePackages directory that contains checkouts/")
    parser.add_argument("--petrel", type=pathlib.Path, default=PETREL,
                        help="Petrel checkout to read its license from (default: sibling ../Petrel)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true",
                      help="fail if the committed catalog differs from a fresh regeneration")
    mode.add_argument("--check-metadata", action="store_true",
                      help="offline: fail if catalog names, versions or URLs drift from Package.resolved")
    args = parser.parse_args()
    pins = load_pins()

    if args.check_metadata:
        catalog_text = OUTPUT.read_text()
        problems = check_metadata(pins, catalog_text)
        umbrella_count = 0
        if UMBRELLA_RESOLVED.is_file():
            umbrella_pins = load_pins(UMBRELLA_RESOLVED)
            umbrella_count = len(umbrella_pins)
            problems.extend(check_umbrella_lockfile(umbrella_pins, pins, catalog_text))
        for problem in problems:
            print(f"::error file={OUTPUT.relative_to(ROOT)}::{problem}")
        if problems:
            sys.exit(f"{len(problems)} license catalog problem(s); rerun this script with --source-packages")
        if umbrella_count:
            print(
                f"License catalog metadata matches {len(pins)} pins in Package.resolved "
                f"and {umbrella_count} pins in Packages/CatbirdDependencies/Package.resolved"
            )
        else:
            print(f"License catalog metadata matches {len(pins)} pins in Package.resolved")
        return

    if args.source_packages is None:
        parser.error("--source-packages is required unless --check-metadata is given")
    checkouts = args.source_packages.expanduser() / "checkouts"
    rendered = render(build_entries(pins, checkouts, args.petrel.expanduser()))
    if args.check:
        if OUTPUT.read_text() != rendered:
            sys.exit(f"{OUTPUT.relative_to(ROOT)} is stale; rerun scripts/generate_open_source_licenses.py")
        print(f"{OUTPUT.relative_to(ROOT)} matches the resolved package checkouts")
        return
    OUTPUT.write_text(rendered)
    print(f"Wrote {rendered.count('OpenSourceLicense(name:')} packages to {OUTPUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
