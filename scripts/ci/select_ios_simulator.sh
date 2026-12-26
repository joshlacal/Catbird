#!/usr/bin/env bash
# Print the identifier of the iPhone simulator the hosted iOS tests use.
#
# Usage: select_ios_simulator.sh SIMULATORS_JSON
#
# SIMULATORS_JSON is the output of `xcrun simctl list devices available -j`.
#
# iOS 27.2 comes first: on the xcode-27-arm64 runner image 20261216.0451.1 a
# booted iOS 27.0 simulator keeps the machine at a load average in the
# hundreds, so test runs stall or lose their runner.
# https://github.com/actions/runner-images/issues/15553
# iOS 27.0 stays as the fallback for images without the 27.2 runtime.
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "usage: $0 SIMULATORS_JSON" >&2
  exit 64
fi

for version in 27.2 27.0; do
  runtime="com.apple.CoreSimulator.SimRuntime.iOS-${version/./-}"
  selected="$(jq -r --arg runtime "$runtime" '
    [.devices[$runtime][]? | select(.isAvailable and (.name | startswith("iPhone")))]
    | (map(select(.name == "iPhone 18 Pro")) + .)
    | first | if . then "\(.udid)\t\(.name)" else empty end' "$1")"
  if [[ -n "$selected" ]]; then
    echo "Selected ${selected#*$'\t'} on iOS $version" >&2
    printf '%s\n' "${selected%%$'\t'*}"
    exit 0
  fi
done

echo "No available iOS 27.2 or 27.0 iPhone simulator found" >&2
exit 1
