#!/bin/bash
# Xcode Cloud post-clone hook.
#
# Catbird.xcodeproj references three sibling Swift packages by relative path
# (../Petrel, ../PetrelCatbird, ../CatbirdMLSCore). Xcode Cloud clones only this
# repository, so this script recreates that sibling layout next to
# $CI_PRIMARY_REPOSITORY_PATH before Swift package resolution runs.
#
# Each sibling is checked out at the exact 40-character revision recorded in
# .github/ci/ios-dependencies.json, the same manifest the GitHub Actions iOS
# workflow uses. All three repositories are public, so no credentials are used.
#
# The CatbirdMLSFFI binary target is a remote, checksummed artifact on the
# public CatbirdMLSCore release (nativeArtifact in the manifest), which Swift
# Package Manager downloads itself. Verify the selected target before Xcode starts.
#
# Xcode refuses to run a Swift macro from a remote package until someone trusts
# it, and Xcode Cloud has no place to do that. ci_scripts/macros.json lists the
# remote macros Catbird trusts, each pinned to the exact commit Package.resolved
# resolves. This script installs that list as SwiftPM's macro trust file, so
# Xcode Cloud runs those macros at those commits and still refuses any other
# macro. Every other macro check stays on; nothing here skips validation.
#
# Release builds are dead-stripped by ReleaseDeadStrip.xcconfig, which has to
# override the settings of the Swift package targets. GitHub Actions passes it
# with -xcconfig. Xcode Cloud runs xcodebuild itself, so its workflow has to set
# the XCODE_XCCONFIG_FILE environment variable instead. This hook cannot set it
# for that later process, so it checks the value and reports when it is missing.
set -euo pipefail

: "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH must be set (Xcode Cloud provides it)}"

REPO_ROOT="$CI_PRIMARY_REPOSITORY_PATH"
SIBLINGS_DIR="$(dirname "$REPO_ROOT")"
MANIFEST="$REPO_ROOT/.github/ci/ios-dependencies.json"
MACRO_TRUST="$REPO_ROOT/ci_scripts/macros.json"
SWIFTPM_SECURITY_DIR="$HOME/Library/org.swift.swiftpm/security"
VERIFIER="$REPO_ROOT/scripts/verify_ios_ci_dependencies.py"
DEAD_STRIP_XCCONFIG="$REPO_ROOT/ReleaseDeadStrip.xcconfig"
PACKAGES=(Petrel PetrelCatbird CatbirdMLSCore)

fail() {
  echo "error: $*" >&2
  exit 1
}

[[ -f "$MANIFEST" ]] || fail "missing dependency manifest: $MANIFEST"
[[ -f "$VERIFIER" ]] || fail "missing manifest verifier: $VERIFIER"
[[ -f "$MACRO_TRUST" ]] || fail "missing macro trust list: $MACRO_TRUST"

# The environment of this hook does not carry over into Xcode's resolver. Reject
# conflicting workflow settings instead of overriding them for this shell only.
[[ "${CATBIRD_MLS_LOCAL_INTEGRATION-1}" == 1 && "${PETREL_LOCAL_INTEGRATION-1}" == 1 ]] ||
  fail "Xcode Cloud must use the pinned sibling packages"
[[ -z "${CATBIRD_MLS_FFI_PATH+x}" ]] || fail "Xcode Cloud must use the published CatbirdMLSFFI release"

# A wrong path would build with other settings, so it fails. An unset variable
# still produces a working app without the size reduction, so it only warns.
[[ -f "$DEAD_STRIP_XCCONFIG" ]] || fail "missing release linker settings: $DEAD_STRIP_XCCONFIG"
if [[ -z "${XCODE_XCCONFIG_FILE+x}" ]]; then
  echo "warning: XCODE_XCCONFIG_FILE is not set in this Xcode Cloud workflow, so this build skips the" \
    "release dead-stripping settings. Set it to $DEAD_STRIP_XCCONFIG" >&2
elif [[ "$XCODE_XCCONFIG_FILE" == "$DEAD_STRIP_XCCONFIG" ]]; then
  echo "Release linker settings: $XCODE_XCCONFIG_FILE"
else
  fail "Xcode Cloud must use $DEAD_STRIP_XCCONFIG as XCODE_XCCONFIG_FILE, not '$XCODE_XCCONFIG_FILE'"
fi

# Reuse the GitHub Actions parser: it validates the schema, the exact package
# set, each repository name and each full revision, then prints
# "<lowercased name>_revision=<sha>" lines.
manifest_output="$(python3 "$VERIFIER" manifest)" || fail "dependency manifest failed validation"

# The verifier checks each trusted macro's fingerprint against Package.resolved
# and prints the validated list.
trusted_macros="$(python3 "$VERIFIER" macro-trust)" || fail "macro trust list failed validation"
mkdir -p "$SWIFTPM_SECURITY_DIR"
# Keep any entries already on the machine and add Catbird's.
TRUSTED_MACROS="$trusted_macros" python3 - "$SWIFTPM_SECURITY_DIR/macros.json" <<'PY' ||
import json, os, sys
from pathlib import Path

path = Path(sys.argv[1])
entries = json.loads(path.read_text()) if path.is_file() else []
if not isinstance(entries, list):
    raise SystemExit(f"{path} is not a JSON list")
for entry in json.loads(os.environ["TRUSTED_MACROS"]):
    if entry not in entries:
        entries.append(entry)
path.write_text(json.dumps(entries, indent=2) + "\n")
PY
  fail "could not install the macro trust list"
echo "Trusted macros installed in $SWIFTPM_SECURITY_DIR/macros.json:"
printf '%s\n' "$trusted_macros" | python3 -c '
import json, sys
for entry in json.load(sys.stdin):
    print("  %(packageIdentity)s %(targetName)s @ %(fingerprint)s" % entry)
'

# Every sibling the project references by relative path must be in the manifest.
project_paths="$(sed -n 's/.*relativePath = \.\.\/\([^;]*\);.*/\1/p' "$REPO_ROOT/Catbird.xcodeproj/project.pbxproj" | sort -u | tr '\n' ' ')"
expected_paths="$(printf '%s\n' "${PACKAGES[@]}" | sort -u | tr '\n' ' ')"
[[ "$project_paths" == "$expected_paths" ]] ||
  fail "project sibling paths ($project_paths) differ from the CI package set ($expected_paths)"

revision_for() {
  local key line
  key="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')_revision"
  line="$(printf '%s\n' "$manifest_output" | grep -E "^${key}=" || true)"
  [[ -n "$line" ]] || fail "no revision for $1 in the manifest"
  printf '%s' "${line#*=}"
}

checkout_sibling() {
  local name="$1" revision="$2" dest url actual
  dest="$SIBLINGS_DIR/$name"
  url="https://github.com/joshlacal/${name}.git"

  [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || fail "$name revision is not a full 40-character SHA: $revision"

  if [[ -e "$dest" ]]; then
    # Accept an existing checkout only if it is already exactly right.
    actual="$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)"
    [[ "$actual" == "$revision" ]] ||
      fail "$dest already exists at '${actual:-not a git checkout}', expected $revision"
    [[ -z "$(git -C "$dest" status --porcelain)" ]] || fail "$dest has local modifications"
    echo "$name already at $revision"
    return
  fi

  echo "Fetching $name @ $revision"
  git init --quiet "$dest"
  git -C "$dest" remote add origin "$url"
  git -C "$dest" fetch --quiet --depth 1 origin "$revision" ||
    fail "could not fetch $name revision $revision from $url"
  git -C "$dest" -c advice.detachedHead=false checkout --quiet --detach FETCH_HEAD

  actual="$(git -C "$dest" rev-parse HEAD)"
  [[ "$actual" == "$revision" ]] || fail "$name checked out $actual, expected $revision"
  [[ -f "$dest/Package.swift" ]] || fail "$name has no Package.swift at $revision"
}

for name in "${PACKAGES[@]}"; do
  checkout_sibling "$name" "$(revision_for "$name")"
done

# Verify the effective package graph and public FFI receipt, including when
# Xcode Cloud retained an existing checkout with ignored local build products.
reports="$(mktemp -d "${TMPDIR:-/tmp}/catbird-dependencies.XXXXXXXX")"
CATBIRD_MLS_LOCAL_INTEGRATION=1 python3 "$VERIFIER" checkouts --reports "$reports" ||
  fail "Catbird sibling or native release verification failed"

echo "Sibling packages ready in $SIBLINGS_DIR:"
for name in "${PACKAGES[@]}"; do
  echo "  $name $(git -C "$SIBLINGS_DIR/$name" rev-parse HEAD)"
done
