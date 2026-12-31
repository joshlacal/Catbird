#!/usr/bin/env bash
# Shared SwiftLint runner for lefthook, local_checks.sh, and CI.
#
# Resolves the checksum-pinned SwiftLint 0.65.1 binary via
# scripts/ci/install_swiftlint.sh --print-dir (cached under .build/release-tools
# locally or $RUNNER_TEMP in CI) and runs either full-repo lint (no file args)
# or file-scoped lint (staged/explicit paths) against .swiftlint-budget.json.
#
# Usage:
#   scripts/run_swiftlint.sh [--quiet]                 # full-repo lint
#   scripts/run_swiftlint.sh [--quiet] <file1> [...]   # file-scoped lint

set -euo pipefail

while [[ $# -gt 0 ]]; do
  case "$1" in
    --quiet)
      # JSON reporter mode always passes --quiet to SwiftLint so stdout is clean JSON;
      # keep accepting --quiet for caller compatibility (e.g. scripts/ci/local_checks.sh).
      shift
      ;;
    --)
      shift
      break
      ;;
    *)
      break
      ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFTLINT_DIR="$("$ROOT/scripts/ci/install_swiftlint.sh" --print-dir)"
SWIFTLINT_BIN="$SWIFTLINT_DIR/swiftlint"

cd "$ROOT"

REPORT_FILE="$(mktemp)"
trap 'rm -f "$REPORT_FILE"' EXIT

SWIFTLINT_ARGS=(lint --reporter json --quiet)
if [[ $# -gt 0 ]]; then
  SWIFTLINT_ARGS+=(--force-exclude -- "$@")
fi

swiftlint_rc=0
"$SWIFTLINT_BIN" "${SWIFTLINT_ARGS[@]}" > "$REPORT_FILE" || swiftlint_rc=$?
if [[ "$swiftlint_rc" -ne 0 && "$swiftlint_rc" -ne 2 ]]; then
  echo "ERROR: swiftlint exited unexpectedly with status ${swiftlint_rc}." >&2
  exit "$swiftlint_rc"
fi

CHECK_ARGS=(--check --budget .swiftlint-budget.json --report "$REPORT_FILE")
if [[ $# -gt 0 ]]; then
  CHECK_ARGS+=(--files "$@")
fi

python3 "$ROOT/scripts/check_swiftlint_baseline.py" "${CHECK_ARGS[@]}"
