#!/usr/bin/env bash
# Shared SwiftLint baseline zero-growth ratchet for both lefthook and CI.
#
# Invokes `scripts/check_swiftlint_baseline.py` against `HEAD:.swiftlint-baseline.json`
# locally (`--staged`) and against `BASE_REF:.swiftlint-baseline.json` in CI (`--base-ref`).
#
# Usage:
#   scripts/check_swiftlint_baseline_hook.sh --staged [--baseline .swiftlint-baseline.json]
#   scripts/check_swiftlint_baseline_hook.sh --base-ref <REF> [--baseline .swiftlint-baseline.json]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_SCRIPT="${SCRIPT_DIR}/check_swiftlint_baseline.py"
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

MODE=""
BASE_REF=""
BASELINE_FILE=".swiftlint-baseline.json"

usage() {
  echo "Usage: $0 (--staged | --base-ref <REF>) [--baseline <PATH>]" >&2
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
    --baseline)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --baseline requires a path." >&2
        usage
        exit 2
      fi
      BASELINE_FILE="$2"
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

BASE_BASELINE="$(mktemp)"
HEAD_BASELINE="$(mktemp)"
trap 'rm -f "$BASE_BASELINE" "$HEAD_BASELINE"' EXIT

if [[ "$MODE" == "staged" ]]; then
  if git cat-file -e ":${BASELINE_FILE}" 2>/dev/null; then
    git show ":${BASELINE_FILE}" > "$HEAD_BASELINE"
  elif [[ -f "$BASELINE_FILE" ]]; then
    cp "$BASELINE_FILE" "$HEAD_BASELINE"
  else
    echo "[]" > "$HEAD_BASELINE"
  fi

  if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
    # Repository has no HEAD commit yet; validate JSON syntax against itself.
    python3 "$CHECK_SCRIPT" \
      --base "$HEAD_BASELINE" \
      --head "$HEAD_BASELINE"
    exit $?
  fi

  if git cat-file -e "HEAD:${BASELINE_FILE}" 2>/dev/null; then
    git show "HEAD:${BASELINE_FILE}" > "$BASE_BASELINE"
  else
    echo "[]" > "$BASE_BASELINE"
  fi

  python3 "$CHECK_SCRIPT" \
    --base "$BASE_BASELINE" \
    --head "$HEAD_BASELINE"
else
  if [[ -n "$BASE_REF" ]] && git cat-file -e "${BASE_REF}^{commit}" 2>/dev/null; then
    if git cat-file -e "${BASE_REF}:${BASELINE_FILE}" 2>/dev/null; then
      git show "${BASE_REF}:${BASELINE_FILE}" > "$BASE_BASELINE"
    else
      echo "[]" > "$BASE_BASELINE"
    fi
    python3 "$CHECK_SCRIPT" \
      --base "$BASE_BASELINE" \
      --head "$BASELINE_FILE"
  else
    python3 "$CHECK_SCRIPT" \
      --base "$BASELINE_FILE" \
      --head "$BASELINE_FILE"
  fi
fi
