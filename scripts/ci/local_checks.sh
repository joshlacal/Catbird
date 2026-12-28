#!/bin/bash
# Runs the pull request checks that need a Mac on this machine:
#   lint   Swift formatting, SwiftLint and its baseline, and the design lint
#   dead   clean app build with an index, then the unused-code scan
#   test   unit test and PR screen test plans
#
#   scripts/ci/local_checks.sh [lint] [dead] [test]     (default: all three)
#
# Results are for HEAD compared with BASE (default: origin/main), so commit first.
# Environment:
#   SIM_UDID      an iPhone simulator that nothing else is using (needed for test)
#   DERIVED_DATA  build folder  (default: $TMPDIR/catbird-local-checks)
#   PERIPHERY     path to Periphery 3.8.0  (default: found on PATH)
#   RUN_SLOT      prefix for heavy commands, such as "ctl run --slot xcode --"
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 2

BASE="$(git merge-base "${BASE:-origin/main}" HEAD)" || exit 2
HEAD_SHA="$(git rev-parse HEAD)"
DD="${DERIVED_DATA:-${TMPDIR:-/tmp}/catbird-local-checks}"
LOGS="$DD/logs"
PERIPHERY="${PERIPHERY:-periphery}"
PERIPHERY_VERSION="3.8.0"
read -r -a SLOT <<<"${RUN_SLOT:-}"
export CATBIRD_MLS_LOCAL_INTEGRATION=1
mkdir -p "$LOGS"

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "Commit your changes first: the results have to belong to one commit." >&2
  exit 2
fi

FAILED=()
report() { # name status log
  if [[ "$2" == 0 ]]; then
    echo "PASS  $1"
  else
    echo "FAIL  $1  ($3)"
    grep -aE "error:|✘|FAIL|failed|refus" "$3" | sort -u | head -15 | cut -c1-300
    FAILED+=("$1")
  fi
}
heavy() { if [[ ${#SLOT[@]} -gt 0 ]]; then "${SLOT[@]}" "$@"; else "$@"; fi; }

swift_files() { # diff filter
  git diff -z --name-only --diff-filter="$1" "$BASE...HEAD" -- '*.swift' |
    while IFS= read -r -d '' f; do
      case "$f" in
        _trash/* | */_trash/* | */.build/* | Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift) ;;
        *) printf '%s\0' "$f" ;;
      esac
    done
}

check_format() {
  local status=0
  swift_files A | xargs -0 -r xcrun swift format lint --strict --configuration .swift-format || status=1
  swift_files CMR | xargs -0 -r python3 scripts/filter_swift_format_diff.py \
    --diff-range "$BASE...HEAD" --configuration .swift-format -- || status=1
  return $status
}

check_swiftlint() {
  if git cat-file -e "$BASE:.swiftlint-budget.json" 2>/dev/null; then
    git show "$BASE:.swiftlint-budget.json" >"$LOGS/base-swiftlint.json" || return 1
  elif git cat-file -e "$BASE:.swiftlint-baseline.json" 2>/dev/null; then
    git show "$BASE:.swiftlint-baseline.json" >"$LOGS/base-swiftlint.json" || return 1
  else
    printf '%s\n' '{"errors":{},"files":{},"schemaVersion":2}' >"$LOGS/base-swiftlint.json"
  fi
  python3 scripts/check_swiftlint_baseline.py --diff-budgets "$LOGS/base-swiftlint.json" .swiftlint-budget.json || return 1
  # The whole repository, as main does, so files that didn't change count too.
  local swiftlint_rc=0
  swiftlint lint --reporter json --quiet >"$LOGS/swiftlint-report.json" || swiftlint_rc=$?
  if [[ "$swiftlint_rc" -ne 0 && "$swiftlint_rc" -ne 2 ]]; then
    echo "ERROR: swiftlint exited unexpectedly with status ${swiftlint_rc}." >&2
    return "$swiftlint_rc"
  fi
  python3 scripts/check_swiftlint_baseline.py --check --budget .swiftlint-budget.json --report "$LOGS/swiftlint-report.json"
}

check_design() {
  git show "$BASE:.design-lint-budget.json" >"$LOGS/base-design.json" || return 1
  DESIGN_LINT_FORCE_RELEASE=1 ./scripts/design_lint.sh --check-ratchet || return 1
  ./scripts/design_lint.sh --diff-budgets "$LOGS/base-design.json" .design-lint-budget.json
}

run_lint() {
  local names=(format swiftlint design) pids=() n
  for n in "${names[@]}"; do
    "check_$n" >"$LOGS/$n.log" 2>&1 &
    pids+=($!)
  done
  for i in "${!names[@]}"; do
    wait "${pids[$i]}"
    report "${names[$i]}" $? "$LOGS/${names[$i]}.log"
  done
}

# Without -disableAutomaticPackageResolution, a build folder that another checkout
# used makes Xcode pick newer packages than Package.resolved names.
XCODE=(-project Catbird.xcodeproj -scheme Catbird -derivedDataPath "$DD"
  -skipMacroValidation -skipPackagePluginValidation
  -disableAutomaticPackageResolution -skipPackageUpdates
  DEBUG_INFORMATION_FORMAT=dwarf COMPILER_INDEX_STORE_ENABLE=YES)

run_dead() {
  local log="$LOGS/build.log" json="$LOGS/periphery.json" store="$DD/Index.noindex/DataStore"
  if [[ "$("$PERIPHERY" version 2>/dev/null)" != "$PERIPHERY_VERSION" ]]; then
    echo "FAIL  dead  (needs Periphery $PERIPHERY_VERSION: set PERIPHERY)"
    FAILED+=(dead)
    return
  fi
  # A clean build with a new index. Only compiled files are indexed, so a partial
  # rebuild would make used code look unused, and old records would hide unused code.
  # Test code is built later, so it can't make app code look used.
  rm -rf "$DD/Index.noindex/DataStore"
  heavy xcodebuild clean build "${XCODE[@]}" -destination 'generic/platform=iOS Simulator' \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO >"$log" 2>&1
  local status=$?
  report "app build" $status "$log"
  [[ $status == 0 ]] || return
  {
    "$PERIPHERY" scan --config .periphery.yml --skip-build --index-store-path "$store" \
      --format json --quiet >"$json" &&
      git show "$BASE:.periphery-baseline.json" >"$LOGS/base-periphery.json" &&
      python3 scripts/check_periphery_baseline.py --root "$PWD" --report "$json" \
        --baseline .periphery-baseline.json --check &&
      git show "$BASE:.periphery.yml" >"$LOGS/base-periphery.yml" &&
      python3 scripts/check_periphery_baseline.py \
        --diff-budgets "$LOGS/base-periphery.json" .periphery-baseline.json \
        --base-config "$LOGS/base-periphery.yml" --head-config .periphery.yml
  } >"$LOGS/dead.log" 2>&1
  report "unused code" $? "$LOGS/dead.log"
  # The baseline has over a thousand entries. A report with almost none means
  # that the scan saw no code, not that everything is used.
  python3 - "$json" <<'PY' || FAILED+=("unused code scan")
import json, sys
n = len(json.load(open(sys.argv[1])))
print(f"      {n} unused items reported, old ones included")
sys.exit(n < 500)
PY
}

run_test() {
  if [[ -z "${SIM_UDID:-}" ]]; then
    echo "FAIL  test  (set SIM_UDID to a simulator that you own)"
    FAILED+=(test)
    return
  fi
  local plan status dest="platform=iOS Simulator,id=$SIM_UDID"
  for plan in PRUnitTests PRUITests; do
    heavy xcodebuild build-for-testing "${XCODE[@]}" -testPlan "$plan" -destination "$dest" \
      ENABLE_CODE_COVERAGE=NO >"$LOGS/$plan-build.log" 2>&1
    status=$?
    report "$plan build" $status "$LOGS/$plan-build.log"
    [[ $status == 0 ]] || continue
    heavy xcodebuild test-without-building "${XCODE[@]}" -testPlan "$plan" -destination "$dest" \
      -collect-test-diagnostics never >"$LOGS/$plan.log" 2>&1
    status=$?
    # A run that found no tests is not a pass.
    grep -aqE "Test run with [1-9]|Executed [1-9][0-9]* test" "$LOGS/$plan.log" || status=1
    report "$plan" $status "$LOGS/$plan.log"
    grep -aE "Test run with|Executed [0-9]+ tests" "$LOGS/$plan.log" | sort -u | tail -3 | cut -c1-160
  done
}

[[ $# -gt 0 ]] || set -- lint dead test
echo "Checking $HEAD_SHA against $BASE ($(xcodebuild -version | tr '\n' ' '))"
for part in "$@"; do
  case "$part" in
    lint | dead | test) "run_$part" ;;
    *) echo "unknown part: $part" >&2; exit 2 ;;
  esac
done
if [[ "$(git rev-parse HEAD)" != "$HEAD_SHA" || -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "The files changed during the run: $(git status --porcelain --untracked-files=no | head -5 | tr '\n' ' ')"
  FAILED+=("clean checkout")
fi
if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "NOT PASSED: ${FAILED[*]}"
  exit 1
fi
echo "ALL PASSED for $HEAD_SHA ($*)"
