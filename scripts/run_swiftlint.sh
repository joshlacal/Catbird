#!/usr/bin/env bash
# Shared SwiftLint runner for lefthook, local_checks.sh, and CI.
#
# Resolves the checksum-pinned SwiftLint 0.65.1 binary via
# scripts/ci/install_swiftlint.sh --print-dir (cached under .build/release-tools
# locally or $RUNNER_TEMP in CI) and runs either full-repo lint (no file args)
# or file-scoped lint (staged/explicit paths) against .swiftlint-baseline.json.
#
# Usage:
#   scripts/run_swiftlint.sh [--quiet]                 # full-repo lint
#   scripts/run_swiftlint.sh [--quiet] <file1> [...]   # file-scoped lint

set -euo pipefail

QUIET=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --quiet)
      QUIET=1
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

SWIFTLINT_ARGS=(lint --strict)
if [[ "$QUIET" -eq 1 ]]; then
  SWIFTLINT_ARGS+=(--quiet)
fi

if [[ $# -eq 0 ]]; then
  SWIFTLINT_ARGS+=(--baseline .swiftlint-baseline.json)
else
  SWIFTLINT_ARGS+=(--force-exclude --baseline .swiftlint-baseline.json -- "$@")
fi

exec "$SWIFTLINT_BIN" "${SWIFTLINT_ARGS[@]}"
