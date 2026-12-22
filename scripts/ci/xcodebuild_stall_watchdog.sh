#!/usr/bin/env bash
# Report on a running xcodebuild test step so a stall shows where it is.
#
# Usage: xcodebuild_stall_watchdog.sh LOG_FILE SIMULATOR_ID OUTPUT_DIR PROCESS_NAME...
#
# Every 10 minutes it prints the resident memory of each named process and
# the system memory pressure. When LOG_FILE did not grow during those 10
# minutes, it also prints the last test lines of the log, host load/disk/CPU
# snapshots (`uptime`, `df -h`, `top`), the test processes, the main thread
# of each named process, the simulator state, and the simulator's recent
# test-manager log.
# Every command is bounded, because a stalled simulator also stalls `simctl`,
# and an unbounded diagnostic hides everything printed after it. Run it in the
# background and kill it when xcodebuild returns.
set -uo pipefail

if [[ $# -lt 4 ]]; then
  echo "usage: $0 LOG_FILE SIMULATOR_ID OUTPUT_DIR PROCESS_NAME..." >&2
  exit 64
fi

log_file="$1"
simulator_id="$2"
output_dir="$3"
shift 3
process_names=("$@")
interval="${WATCHDOG_INTERVAL_SECONDS:-600}"

bounded() { perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$@"; }

process_pids() {
  local name
  for name in "${process_names[@]}"; do
    bounded 30 pgrep -x "$name" 2>/dev/null | sed "s/^/$name /" || true
  done
}

last_size=-1
while sleep "$interval"; do
  size=$(wc -c < "$log_file" 2>/dev/null | tr -d ' ' || echo 0)
  memory_report=""
  while read -r name pid; do
    [[ -n "${pid:-}" ]] || continue
    rss_kb="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    memory_report+=" ${name} pid ${pid} $(( ${rss_kb:-0} / 1024 )) MB;"
  done < <(process_pids)
  echo "Memory at $(date -u +%H:%M:%SZ):${memory_report:- no watched process running;}" \
    "$(bounded 30 memory_pressure 2>/dev/null | tail -n 1 || true)"

  if [[ "$size" == "$last_size" ]]; then
    echo "::group::No xcodebuild output for $(( interval / 60 )) minutes ($(date -u +%H:%M:%SZ))"
    echo "Host uptime / load:"
    bounded 15 uptime 2>/dev/null || echo "uptime unavailable or timed out"
    echo "Disk usage:"
    bounded 15 df -h 2>/dev/null || echo "df unavailable or timed out"
    echo "Top processes (CPU):"
    bounded 30 top -l 2 -s 1 -n 15 -o cpu -stats pid,command,cpu,mem,state 2>/dev/null \
      | awk '/^Processes:/{n++} n==2' || echo "top unavailable or timed out"
    echo "Last test lines in $log_file:"
    grep -E "Test (Case|Suite) |Test .* (started|passed|failed)" "$log_file" 2>/dev/null \
      | tail -n 8 | cut -c1-300 || true
    tail -n 15 "$log_file" 2>/dev/null | cut -c1-300 || true
    bounded 30 pgrep -lf 'xcodebuild|testmanagerd|xctest|Catbird' || true
    while read -r name pid; do
      [[ -n "${pid:-}" ]] || continue
      sample_file="$output_dir/stall-sample-${name}-${pid}-$(date -u +%H%M%S).txt"
      echo "Main thread of $name ($pid):"
      bounded 90 sample "$pid" 3 -mayDie -file "$sample_file" >/dev/null 2>&1 || true
      if [[ -s "$sample_file" ]]; then
        awk '/^Call graph:/ {in_graph = 1; next}
          in_graph && /^[[:space:]]*$/ {exit}
          in_graph && /Thread_/ {threads++}
          in_graph && threads == 1' "$sample_file" | cut -c1-220 | head -n 160
      else
        echo "sample produced no output for $name ($pid)"
      fi
    done < <(process_pids)
    bounded 30 xcrun simctl list devices | grep "$simulator_id" || true
    bounded 60 xcrun simctl spawn "$simulator_id" log show --last 10m --style compact \
      --predicate 'process == "testmanagerd" OR subsystem BEGINSWITH "com.apple.dt"' 2>/dev/null \
      | tail -n 40 || true
    echo "::endgroup::"
  fi
  last_size="$size"
done
