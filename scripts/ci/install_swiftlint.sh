#!/usr/bin/env bash
# Install and verify the checksum-pinned SwiftLint binary.
#
# Modeled on Petrel/Scripts/run-swiftlint.sh: verifies the upstream git tag
# commit SHA, verifies the portable_swiftlint.zip SHA-256 digest, extracts the
# binary, and checks `swiftlint version` before returning.
#
# Usage:
#   scripts/ci/install_swiftlint.sh [--print-dir]

set -euo pipefail

PRINT_DIR=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --print-dir)
      PRINT_DIR=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS_ROOT="${SWIFTLINT_TOOLS_ROOT:-${RUNNER_TEMP:-$ROOT/.build/release-tools}}"
DOWNLOAD_ROOT="$TOOLS_ROOT/downloads"
SWIFTLINT_VERSION="0.65.1"
SWIFTLINT_ARCHIVE="$DOWNLOAD_ROOT/swiftlint-${SWIFTLINT_VERSION}.zip"
SWIFTLINT_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip"
SWIFTLINT_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"
SWIFTLINT_REPOSITORY="https://github.com/realm/SwiftLint.git"
SWIFTLINT_TAG="refs/tags/${SWIFTLINT_VERSION}"
SWIFTLINT_COMMIT="488642e6fc30e5ffc2b5eb24707bf1c7801f3f19"
SWIFTLINT_DIR="$TOOLS_ROOT/swiftlint-${SWIFTLINT_VERSION}"
SWIFTLINT_BIN="$SWIFTLINT_DIR/swiftlint"

resolve_tag() {
  local repository="$1"
  local tag="$2"
  local expected="$3"
  local output actual resolved_ref line_count
  output="$(git ls-remote "$repository" "$tag")"
  line_count="$(printf '%s\n' "$output" | awk 'NF { count += 1 } END { print count + 0 }')"
  if [[ "$line_count" != "1" ]]; then
    echo "expected exactly one resolution for $repository $tag" >&2
    return 1
  fi
  read -r actual resolved_ref <<<"$output"
  if [[ "$resolved_ref" != "$tag" || "$actual" != "$expected" ]]; then
    echo "tag provenance mismatch for $repository $tag (got ${actual:-empty}, expected $expected)" >&2
    return 1
  fi
}

if [[ ! -x "$SWIFTLINT_BIN" ]]; then
  resolve_tag "$SWIFTLINT_REPOSITORY" "$SWIFTLINT_TAG" "$SWIFTLINT_COMMIT"
  mkdir -p "$DOWNLOAD_ROOT" "$SWIFTLINT_DIR"
  if [[ -e "$SWIFTLINT_ARCHIVE" ]]; then
    if [[ ! -f "$SWIFTLINT_ARCHIVE" ]]; then
      echo "SwiftLint archive path is not a regular file: $SWIFTLINT_ARCHIVE" >&2
      exit 1
    fi
  else
    download="$SWIFTLINT_ARCHIVE.download.$$.${RANDOM}"
    curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-all-errors \
      --retry-max-time 60 -o "$download" "$SWIFTLINT_URL"
    actual_download_sha="$(shasum -a 256 "$download" | awk '{print $1}')"
    if [[ "$actual_download_sha" != "$SWIFTLINT_SHA256" ]]; then
      rm -f "$download"
      echo "SwiftLint archive SHA-256 mismatch (got $actual_download_sha, expected $SWIFTLINT_SHA256)" >&2
      exit 1
    fi
    mv "$download" "$SWIFTLINT_ARCHIVE"
  fi
  actual_archive_sha="$(shasum -a 256 "$SWIFTLINT_ARCHIVE" | awk '{print $1}')"
  if [[ "$actual_archive_sha" != "$SWIFTLINT_SHA256" ]]; then
    echo "cached SwiftLint archive SHA-256 mismatch (got $actual_archive_sha, expected $SWIFTLINT_SHA256)" >&2
    exit 1
  fi
  extraction="$TOOLS_ROOT/swiftlint-extraction.$$.${RANDOM}"
  trap 'rm -rf "$extraction"' EXIT
  mkdir -p "$extraction"
  unzip -qq "$SWIFTLINT_ARCHIVE" -d "$extraction"
  if [[ ! -f "$extraction/swiftlint" ]]; then
    echo "official SwiftLint archive did not contain the swiftlint binary" >&2
    exit 1
  fi
  chmod 0755 "$extraction/swiftlint"
  mv "$extraction/swiftlint" "$SWIFTLINT_BIN"
  rm -rf "$extraction"
  trap - EXIT
fi

actual_version="$("$SWIFTLINT_BIN" version | tr -d '\r\n')"
if [[ "$actual_version" != "$SWIFTLINT_VERSION" ]]; then
  echo "installed SwiftLint version mismatch (got $actual_version, expected $SWIFTLINT_VERSION)" >&2
  exit 1
fi

if [[ "$PRINT_DIR" -eq 1 ]]; then
  echo "Verified SwiftLint $actual_version at $SWIFTLINT_BIN" >&2
  printf '%s\n' "$SWIFTLINT_DIR"
else
  echo "Verified SwiftLint $actual_version at $SWIFTLINT_BIN"
fi
