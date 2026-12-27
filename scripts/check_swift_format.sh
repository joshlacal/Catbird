#!/usr/bin/env bash
# Shared Swift formatting check for both local lefthook pre-commit hooks and CI.
#
# - Newly added Swift files (`--diff-filter=A`) are checked in full with
#   `xcrun swift format lint --strict`.
# - Modified/copied/renamed Swift files (`--diff-filter=CMR`) are filtered to
#   only changed lines via `scripts/filter_swift_format_diff.py` so untouched
#   lines in legacy files do not fail commits or PRs.
# - Generated `OpenSourceLicenseCatalog.swift` and build directories are excluded.
#
# Usage:
#   scripts/check_swift_format.sh --staged [--configuration .swift-format]
#   scripts/check_swift_format.sh --diff-range BASE...HEAD [--configuration .swift-format]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FILTER_SCRIPT="${SCRIPT_DIR}/filter_swift_format_diff.py"
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

MODE=""
DIFF_RANGE=""
CONFIG=".swift-format"

usage() {
  echo "Usage: $0 (--staged | --diff-range <RANGE>) [--configuration <PATH>]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --staged)
      if [[ -n "$MODE" ]]; then
        echo "ERROR: Specify only one of --staged or --diff-range." >&2
        usage
        exit 2
      fi
      MODE="staged"
      shift
      ;;
    --diff-range)
      if [[ -n "$MODE" ]]; then
        echo "ERROR: Specify only one of --staged or --diff-range." >&2
        usage
        exit 2
      fi
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --diff-range requires a non-empty git range." >&2
        usage
        exit 2
      fi
      MODE="diff-range"
      DIFF_RANGE="$2"
      shift 2
      ;;
    --configuration)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --configuration requires a path." >&2
        usage
        exit 2
      fi
      CONFIG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done

if [[ -z "$MODE" ]]; then
  echo "ERROR: One of --staged or --diff-range is required." >&2
  usage
  exit 2
fi

cd "$REPO_ROOT"

is_excluded_format_file() {
  case "$1" in
    _trash/*|*/_trash/*|Pods/*|*/Pods/*|DerivedData/*|*/DerivedData/*|build/*|*/build/*|.build/*|*/.build/*|Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift)
      return 0
      ;;
  esac
  return 1
}

ADDED_SWIFT_FILES=()
MODIFIED_SWIFT_FILES=()

if [[ "$MODE" == "staged" ]]; then
  while IFS= read -r -d '' file; do
    if is_excluded_format_file "$file"; then
      continue
    fi
    if [[ -f "$file" ]]; then
      ADDED_SWIFT_FILES+=("$file")
    fi
  done < <(git diff --cached -z --name-only --diff-filter=A -- '*.swift')

  while IFS= read -r -d '' file; do
    if is_excluded_format_file "$file"; then
      continue
    fi
    if [[ -f "$file" ]]; then
      MODIFIED_SWIFT_FILES+=("$file")
    fi
  done < <(git diff --cached -z --name-only --diff-filter=CMR -- '*.swift')
else
  while IFS= read -r -d '' file; do
    if is_excluded_format_file "$file"; then
      continue
    fi
    if [[ -f "$file" ]]; then
      ADDED_SWIFT_FILES+=("$file")
    fi
  done < <(git diff -z --name-only --diff-filter=A "$DIFF_RANGE" -- '*.swift')

  while IFS= read -r -d '' file; do
    if is_excluded_format_file "$file"; then
      continue
    fi
    if [[ -f "$file" ]]; then
      MODIFIED_SWIFT_FILES+=("$file")
    fi
  done < <(git diff -z --name-only --diff-filter=CMR "$DIFF_RANGE" -- '*.swift')
fi

if [[ ${#ADDED_SWIFT_FILES[@]} -eq 0 && ${#MODIFIED_SWIFT_FILES[@]} -eq 0 ]]; then
  echo "No Swift files to format-check."
  exit 0
fi

if ! command -v xcrun >/dev/null 2>&1; then
  echo "ERROR: xcrun not found. Swift formatting checks require Xcode on macOS." >&2
  exit 1
fi

STATUS=0
if [[ ${#ADDED_SWIFT_FILES[@]} -gt 0 ]]; then
  echo "Checking ${#ADDED_SWIFT_FILES[@]} newly added Swift file(s) with full-file swift format lint..."
  xcrun swift format lint --strict --configuration "$CONFIG" "${ADDED_SWIFT_FILES[@]}" || STATUS=1
fi

if [[ ${#MODIFIED_SWIFT_FILES[@]} -gt 0 ]]; then
  echo "Checking changed lines in ${#MODIFIED_SWIFT_FILES[@]} modified Swift file(s) with swift format lint..."
  if [[ "$MODE" == "staged" ]]; then
    python3 "$FILTER_SCRIPT" \
      --staged \
      --configuration "$CONFIG" \
      -- "${MODIFIED_SWIFT_FILES[@]}" || STATUS=1
  else
    python3 "$FILTER_SCRIPT" \
      --diff-range "$DIFF_RANGE" \
      --configuration "$CONFIG" \
      -- "${MODIFIED_SWIFT_FILES[@]}" || STATUS=1
  fi
fi

exit "$STATUS"
