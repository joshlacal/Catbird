#!/usr/bin/env bash
# Shared offline dependency guardrail runner for both lefthook and CI.
#
# Executes the complete offline dependency, lockfile, license-catalog, macro
# trust, and Xcode Cloud post-clone guardrail suite so local pre-commit checks
# stay in parity with `.github/workflows/dependency-guardrails.yml`.
#
# Usage:
#   scripts/run_dependency_guardrails.sh [--github-output <PATH>] [--require-shellcheck]

set -euo pipefail

GITHUB_OUTPUT_PATH=""
REQUIRE_SHELLCHECK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --github-output)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --github-output requires a file path." >&2
        exit 2
      fi
      GITHUB_OUTPUT_PATH="$2"
      shift 2
      ;;
    --require-shellcheck)
      REQUIRE_SHELLCHECK=1
      shift
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

python3 scripts/check_branch_pins.py
python3 scripts/check_package_lockfile.py
python3 scripts/generate_open_source_licenses.py --check-metadata

if [[ -n "$GITHUB_OUTPUT_PATH" ]]; then
  python3 scripts/verify_ios_ci_dependencies.py manifest >> "$GITHUB_OUTPUT_PATH"
else
  python3 scripts/verify_ios_ci_dependencies.py manifest
fi

python3 scripts/verify_ios_ci_dependencies.py macro-trust
bash -n ci_scripts/ci_post_clone.sh

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -s bash ci_scripts/ci_post_clone.sh
elif [[ "$REQUIRE_SHELLCHECK" -eq 1 ]]; then
  echo "ERROR: shellcheck is required in CI but was not found on PATH." >&2
  exit 1
fi
