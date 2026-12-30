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

QUIET_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --quiet)
      QUIET_ARGS=(--quiet)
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

if [[ $# -eq 0 ]]; then
  exec "$SWIFTLINT_BIN" lint --strict "${QUIET_ARGS[@]}" --baseline .swiftlint-baseline.json
else
  exec "$SWIFTLINT_BIN" lint --strict "${QUIET_ARGS[@]}" --force-exclude --baseline .swiftlint-baseline.json -- "$@"
fi
