#!/usr/bin/env bash
# Catbird dead-code linter & monotonic baseline ratchet entrypoint.
#
# Runs Periphery against the Catbird scheme (iOS Simulator) and compares
# declarations under `Catbird/Features/` against `.dead-code-baseline.json`.
#
# Ratchet semantics:
#   - Unseeded baseline (`"seeded": false`): exits 0 without enforcing the
#     ratchet (still exports a candidate baseline if `--write-candidate-baseline`
#     is passed).
#   - Seeded baseline (`"seeded": true`): `--check-ratchet` (the default) fails
#     on newly introduced unreferenced declarations AND also fails on any run
#     that *removes* or resolves baselined dead code (stale baseline entries)
#     until `.dead-code-baseline.json` is regenerated via `--write-baseline`.
#     Pass `--no-shrink-check` to allow resolved dead code without regenerating
#     the baseline.
#
# Usage:
#   ./scripts/dead_code_lint.sh                                   # Run Periphery + strict ratchet (--check-ratchet)
#   ./scripts/dead_code_lint.sh --check-ratchet                   # Same as default (fails on new dead code or stale entries)
#   ./scripts/dead_code_lint.sh --no-shrink-check                 # Fail on new dead code only (ignore stale entries)
#   ./scripts/dead_code_lint.sh --index-store-path <path>         # Reuse prebuilt Xcode index store (--skip-build)
#   ./scripts/dead_code_lint.sh --periphery-json <file>           # Evaluate a captured Periphery JSON report
#   ./scripts/dead_code_lint.sh --write-baseline                  # Regenerate sorted .dead-code-baseline.json
#   ./scripts/dead_code_lint.sh --write-candidate-baseline <file> # Also write a candidate seeded baseline JSON
#   ./scripts/dead_code_lint.sh --diff-baselines <base> <head>    # Manual-only (not wired into any CI workflow): fail if <head> adds baselined dead code
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PERIPHERY_CONFIG="$REPO_ROOT/.periphery.yml"
BASELINE_FILE="$REPO_ROOT/.dead-code-baseline.json"

MODE="check"
CHECK_SHRINK=1
INDEX_STORE_PATH=""
PERIPHERY_JSON=""
CANDIDATE_BASELINE=""
SCOPE_PREFIX="Catbird/Features/"
DIFF_BASE=""
DIFF_HEAD=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check-ratchet)
      MODE="check"
      CHECK_SHRINK=1
      shift
      ;;
    --no-shrink-check)
      CHECK_SHRINK=0
      shift
      ;;
    --write-baseline)
      MODE="write-baseline"
      shift
      ;;
    --write-candidate-baseline)
      shift
      [[ $# -gt 0 ]] || { echo "error: --write-candidate-baseline requires a path" >&2; exit 2; }
      CANDIDATE_BASELINE="$1"
      shift
      ;;
    --diff-baselines)
      MODE="diff-baselines"
      shift
      [[ $# -ge 2 ]] || { echo "error: --diff-baselines requires <base> <head>" >&2; exit 2; }
      DIFF_BASE="$1"
      DIFF_HEAD="$2"
      shift 2
      ;;
    --index-store-path)
      shift
      [[ $# -gt 0 ]] || { echo "error: --index-store-path requires a path" >&2; exit 2; }
      INDEX_STORE_PATH="$1"
      shift
      ;;
    --periphery-json)
      shift
      [[ $# -gt 0 ]] || { echo "error: --periphery-json requires a path" >&2; exit 2; }
      PERIPHERY_JSON="$1"
      shift
      ;;
    --baseline)
      shift
      [[ $# -gt 0 ]] || { echo "error: --baseline requires a path" >&2; exit 2; }
      BASELINE_FILE="$1"
      shift
      ;;
    --scope)
      shift
      [[ $# -gt 0 ]] || { echo "error: --scope requires a prefix" >&2; exit 2; }
      SCOPE_PREFIX="$1"
      shift
      ;;
    -h|--help)
      sed -n '2,26p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown option '$1'" >&2
      exit 2
      ;;
  esac
done

if [[ "$MODE" == "diff-baselines" ]]; then
  python3 - "$DIFF_BASE" "$DIFF_HEAD" <<'PY'
import collections, json, sys

base_path, head_path = sys.argv[1], sys.argv[2]

def load_counts(path):
    with open(path, "r", encoding="utf-8") as fh:
        data = json.load(fh)
    counts = collections.Counter()
    for rel_file, entries in data.get("files", {}).items():
        for entry in entries:
            key = (
                rel_file,
                entry.get("kind", ""),
                entry.get("name", ""),
                tuple(sorted(entry.get("hints", []))),
            )
            counts[key] += 1
    return counts

base_counts = load_counts(base_path)
head_counts = load_counts(head_path)

increases = []
for key, head_n in sorted(head_counts.items()):
    base_n = base_counts.get(key, 0)
    if head_n > base_n:
        increases.append((key, base_n, head_n))

if increases:
    print(f"dead-code-lint: FAIL ({len(increases)} baseline ceiling increase(s) detected)", file=sys.stderr)
    for (rel_file, kind, name, hints), base_n, head_n in increases:
        hint_str = ",".join(hints) if hints else "unused"
        print(f"  INCREASE {rel_file} [{kind} {name} ({hint_str})]: {base_n} -> {head_n}", file=sys.stderr)
    sys.exit(1)

print("dead-code-lint: PASS (no baseline ceiling increases)")
PY
  exit 0
fi

TMP_JSON=""
cleanup() {
  if [[ -n "$TMP_JSON" && -f "$TMP_JSON" ]]; then
    rm -f "$TMP_JSON"
  fi
}
trap cleanup EXIT

if [[ -z "$PERIPHERY_JSON" ]]; then
  if ! command -v periphery >/dev/null 2>&1; then
    echo "error: periphery not found on PATH (download the pinned macOS release archive from https://github.com/peripheryapp/periphery/releases)" >&2
    exit 2
  fi
  if [[ ! -f "$PERIPHERY_CONFIG" ]]; then
    echo "error: missing $PERIPHERY_CONFIG" >&2
    exit 2
  fi

  TMP_JSON="$(mktemp "${TMPDIR:-/tmp}/catbird-periphery.XXXXXX.json")"
  PERIPHERY_ARGS=(scan --config "$PERIPHERY_CONFIG" --format json --quiet)
  if [[ -n "$INDEX_STORE_PATH" ]]; then
    PERIPHERY_ARGS+=(--skip-build --index-store-path "$INDEX_STORE_PATH")
  fi

  (cd "$REPO_ROOT" && periphery "${PERIPHERY_ARGS[@]}" > "$TMP_JSON")
  PERIPHERY_JSON="$TMP_JSON"
fi

if [[ ! -f "$PERIPHERY_JSON" ]]; then
  echo "error: periphery JSON report not found at $PERIPHERY_JSON" >&2
  exit 2
fi

python3 - "$REPO_ROOT" "$PERIPHERY_JSON" "$BASELINE_FILE" "$MODE" "$CHECK_SHRINK" "$SCOPE_PREFIX" "$CANDIDATE_BASELINE" <<'PY'
import collections, json, os, sys

repo_root, report_path, baseline_path, mode, check_shrink_str, scope_prefix, candidate_path = sys.argv[1:8]
check_shrink = check_shrink_str == "1"
repo_root_real = os.path.realpath(repo_root)

def normalize_location(loc):
    if not loc:
        return ""
    # Periphery locations are "<path>:<line>:<column>"
    parts = loc.rsplit(":", 2)
    raw_path = parts[0] if len(parts) == 3 and parts[1].isdigit() and parts[2].isdigit() else loc
    if os.path.isabs(raw_path):
        real_path = os.path.realpath(raw_path)
        if real_path.startswith(repo_root_real + os.sep):
            rel = os.path.relpath(real_path, repo_root_real)
        elif raw_path.startswith(repo_root + os.sep):
            rel = os.path.relpath(raw_path, repo_root)
        else:
            rel = raw_path
    else:
        rel = os.path.normpath(raw_path)
    return rel.replace(os.sep, "/")

with open(report_path, "r", encoding="utf-8") as fh:
    raw = fh.read().strip()
    findings = json.loads(raw) if raw else []

by_file = collections.defaultdict(list)
for item in findings:
    rel_file = normalize_location(item.get("location", ""))
    if scope_prefix and not rel_file.startswith(scope_prefix):
        continue
    entry = {
        "hints": sorted(item.get("hints", [])),
        "kind": item.get("kind", ""),
        "name": item.get("name", ""),
    }
    by_file[rel_file].append(entry)

sorted_files = {}
total = 0
for rel_file in sorted(by_file.keys()):
    entries = sorted(
        by_file[rel_file],
        key=lambda e: (e["kind"], e["name"], tuple(e["hints"])),
    )
    sorted_files[rel_file] = entries
    total += len(entries)

def write_baseline_json(dest_path):
    payload = {
        "files": sorted_files,
        "schemaVersion": 1,
        "seeded": True,
        "totalFindings": total,
    }
    os.makedirs(os.path.dirname(os.path.abspath(dest_path)), exist_ok=True)
    with open(dest_path, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(payload, indent=2, sort_keys=True, separators=(",", " : "), ensure_ascii=False) + "\n")

if mode == "write-baseline":
    write_baseline_json(baseline_path)
    print(f"dead-code-lint: wrote {total} finding(s) across {len(sorted_files)} file(s) to {baseline_path}")
    sys.exit(0)

if candidate_path:
    write_baseline_json(candidate_path)
    print(f"dead-code-lint: wrote candidate baseline ({total} finding(s) across {len(sorted_files)} file(s)) to {candidate_path}")

if not os.path.exists(baseline_path):
    print(f"error: missing baseline file {baseline_path} (generate with ./scripts/dead_code_lint.sh --write-baseline)", file=sys.stderr)
    sys.exit(2)

with open(baseline_path, "r", encoding="utf-8") as fh:
    baseline = json.load(fh)

if baseline.get("seeded", True) is False:
    print(
        f"dead-code-lint: SKIP ratchet (.dead-code-baseline.json is unseeded; observed {total} finding(s) "
        f"across {len(sorted_files)} file(s) under {scope_prefix}). "
        "Seed with './scripts/dead_code_lint.sh --write-baseline' on macOS or commit the candidate baseline artifact."
    )
    sys.exit(0)

def to_counter(files_map):
    c = collections.Counter()
    for rel_file, entries in files_map.items():
        for e in entries:
            key = (rel_file, e.get("kind", ""), e.get("name", ""), tuple(sorted(e.get("hints", []))))
            c[key] += 1
    return c

actual_counts = to_counter(sorted_files)
baseline_counts = to_counter(baseline.get("files", {}))

new_issues = []
stale_issues = []

for key in sorted(set(actual_counts.keys()) | set(baseline_counts.keys())):
    a = actual_counts.get(key, 0)
    b = baseline_counts.get(key, 0)
    if a > b:
        new_issues.append((key, b, a))
    elif a < b and check_shrink:
        stale_issues.append((key, b, a))

if not new_issues and not stale_issues:
    print(f"dead-code-lint: PASS ({total} baselined finding(s) under {scope_prefix}; 0 new dead declarations)")
    sys.exit(0)

if new_issues:
    print(f"dead-code-lint: FAIL ({len(new_issues)} new unreferenced declaration(s) detected)", file=sys.stderr)
    for (rel_file, kind, name, hints), b, a in new_issues:
        hint_str = ",".join(hints) if hints else "unused"
        print(f"  NEW DEAD CODE {rel_file} [{kind} {name} ({hint_str})]: baselined {b} -> actual {a}", file=sys.stderr)

if stale_issues:
    print(f"dead-code-lint: FAIL ({len(stale_issues)} stale baseline entr(y/ies) resolved; run ./scripts/dead_code_lint.sh --write-baseline)", file=sys.stderr)
    for (rel_file, kind, name, hints), b, a in stale_issues:
        hint_str = ",".join(hints) if hints else "unused"
        print(f"  STALE BASELINE {rel_file} [{kind} {name} ({hint_str})]: baselined {b} -> actual {a}", file=sys.stderr)

sys.exit(1)
PY
