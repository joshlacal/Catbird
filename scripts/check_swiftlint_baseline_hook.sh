#!/usr/bin/env bash
# Shared SwiftLint count-budget zero-growth ratchet for both lefthook and CI.
#
# Invokes `scripts/check_swiftlint_baseline.py --diff-budgets` against
# `HEAD:.swiftlint-budget.json` locally (`--staged`) and against
# `BASE_REF:.swiftlint-budget.json` in CI (`--base-ref`), with fallback to
# legacy `.swiftlint-baseline.json` on base commits prior to budget migration.
#
# Usage:
#   scripts/check_swiftlint_baseline_hook.sh --staged [--budget .swiftlint-budget.json]
#   scripts/check_swiftlint_baseline_hook.sh --base-ref <REF> [--budget .swiftlint-budget.json]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_SCRIPT="${SCRIPT_DIR}/check_swiftlint_baseline.py"
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

MODE=""
BASE_REF=""
BUDGET_FILE=".swiftlint-budget.json"
LEGACY_BASELINE_FILE=".swiftlint-baseline.json"
EMPTY_BUDGET='{"errors":{},"files":{},"schemaVersion":2}'

usage() {
  echo "Usage: $0 (--staged | --base-ref <REF>) [--budget <PATH>]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --staged)
      if [[ -n "$MODE" ]]; then
        echo "ERROR: Specify only one of --staged or --base-ref." >&2
        usage
        exit 2
      fi
      MODE="staged"
      shift
      ;;
    --base-ref)
      if [[ -n "$MODE" ]]; then
        echo "ERROR: Specify only one of --staged or --base-ref." >&2
        usage
        exit 2
      fi
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --base-ref requires an argument (may be empty string for self-check)." >&2
        usage
        exit 2
      fi
      MODE="base-ref"
      BASE_REF="$2"
      shift 2
      ;;
    --budget|--baseline)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: $1 requires a path." >&2
        usage
        exit 2
      fi
      BUDGET_FILE="$2"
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
  MODE="staged"
fi

cd "$REPO_ROOT"

BASE_BUDGET="$(mktemp)"
HEAD_BUDGET="$(mktemp)"
trap 'rm -f "$BASE_BUDGET" "$HEAD_BUDGET"' EXIT

extract_ref_budget() {
  local ref="$1"
  local dest="$2"
  if git cat-file -e "${ref}:${BUDGET_FILE}" 2>/dev/null; then
    git show "${ref}:${BUDGET_FILE}" > "$dest"
  elif [[ "$BUDGET_FILE" == ".swiftlint-budget.json" ]] && git cat-file -e "${ref}:${LEGACY_BASELINE_FILE}" 2>/dev/null; then
    git show "${ref}:${LEGACY_BASELINE_FILE}" > "$dest"
  else
    printf '%s\n' "$EMPTY_BUDGET" > "$dest"
  fi
}

if [[ "$MODE" == "staged" ]]; then
  if git cat-file -e ":${BUDGET_FILE}" 2>/dev/null; then
    git show ":${BUDGET_FILE}" > "$HEAD_BUDGET"
  elif [[ -f "$BUDGET_FILE" ]]; then
    cp "$BUDGET_FILE" "$HEAD_BUDGET"
  else
    printf '%s\n' "$EMPTY_BUDGET" > "$HEAD_BUDGET"
  fi

  if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
    # Repository has no HEAD commit yet; validate JSON syntax against itself.
    python3 "$CHECK_SCRIPT" --diff-budgets "$HEAD_BUDGET" "$HEAD_BUDGET"
    exit $?
  fi

  extract_ref_budget "HEAD" "$BASE_BUDGET"

  python3 "$CHECK_SCRIPT" --diff-budgets "$BASE_BUDGET" "$HEAD_BUDGET"
else
  if [[ -n "$BASE_REF" ]] && git cat-file -e "${BASE_REF}^{commit}" 2>/dev/null; then
    extract_ref_budget "$BASE_REF" "$BASE_BUDGET"
    python3 "$CHECK_SCRIPT" --diff-budgets "$BASE_BUDGET" "$BUDGET_FILE"
  else
    python3 "$CHECK_SCRIPT" --diff-budgets "$BUDGET_FILE" "$BUDGET_FILE"
  fi
fi
