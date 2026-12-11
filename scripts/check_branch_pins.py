#!/usr/bin/env python3
"""Fail when a Swift package dependency tracks a mutable branch.

A branch pin lets the code Catbird builds change without any commit to this
repository. This checks:

  * every committed Package.resolved (a pin whose state has a "branch" key),
  * Catbird.xcodeproj/project.pbxproj (an XCRemoteSwiftPackageReference with
    kind = branch),
  * every committed Package.swift (a .package(...) call with branch:).

Pins already on a branch when this check was added are listed in ALLOWLIST so
that they keep building; any other branch pin fails. Remove an entry once the
package moves to a tagged release or an exact revision.

Usage: scripts/check_branch_pins.py [FILE ...]   (default: the repository's files)
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# identity (lowercased repository name, as in Package.resolved) -> reason.
ALLOWLIST = {
    # BluemojiKit@b816b25fdcbed70359979f1ae57ef6e7843334e9 transitively declares
    # PetrelBluemoji on branch agy/petrel-unknown-redesign in the external
    # joshlacal/BluemojiKit repository. Remove once BluemojiKit tags a release
    # or pins PetrelBluemoji by revision.
    "petrelbluemoji": "transitive branch pin from BluemojiKit@b816b25 (agy/petrel-unknown-redesign); update BluemojiKit to a tagged release or revision pin",
}

SKIP_PARTS = {".build", ".git", ".jj", "DerivedData", "SourcePackages", "_trash"}
PBX_REFERENCE = re.compile(
    r'XCRemoteSwiftPackageReference "[^"]*" \*/ = \{(?P<body>.*?)\n\t\t\};', re.DOTALL)
SWIFT_BRANCH = re.compile(r'\.package\(\s*(?:name:\s*"[^"]*",\s*)?url:\s*"(?P<url>[^"]+)"[^)]*?\bbranch:', re.DOTALL)


def identity(url):
    return url.rstrip("/").split("/")[-1].removesuffix(".git").lower()


def default_files():
    files = []
    for pattern in ("**/Package.resolved", "**/Package.swift", "**/project.pbxproj"):
        for path in ROOT.glob(pattern):
            if not SKIP_PARTS.intersection(path.relative_to(ROOT).parts):
                files.append(path)
    return sorted(files)


def branch_pins(path):
    """Yield (identity, detail) for each branch pin in path."""
    text = path.read_text()
    if path.name == "Package.resolved":
        for pin in json.loads(text).get("pins", []):
            branch = pin.get("state", {}).get("branch")
            if branch:
                yield pin["identity"], f"branch {branch}"
    elif path.name == "project.pbxproj":
        for match in PBX_REFERENCE.finditer(text):
            body = match["body"]
            if re.search(r"\bkind = branch;", body):
                url = re.search(r'repositoryURL = "([^"]+)"', body)
                branch = re.search(r'branch = "?([^";]+)"?;', body)
                yield identity(url[1] if url else "unknown"), f"kind = branch ({branch[1] if branch else '?'})"
    elif path.name == "Package.swift":
        for match in SWIFT_BRANCH.finditer(text):
            yield identity(match["url"]), "branch: requirement"


def main(argv):
    files = [pathlib.Path(arg) for arg in argv] if argv else default_files()
    failures = []
    allowed = []
    for path in files:
        for name, detail in branch_pins(path):
            shown = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
            if name in ALLOWLIST:
                allowed.append(f"{shown}: {name} ({detail}) allowed: {ALLOWLIST[name]}")
            else:
                failures.append(f"::error file={shown}::{name} tracks a mutable branch ({detail}). "
                                "Pin a version tag or exact revision instead.")
    for line in allowed:
        print(f"::warning::{line}")
    for line in failures:
        print(line)
    if failures:
        return 1
    print(f"No unapproved branch pins in {len(files)} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
