#!/bin/bash
#
# Regenerates the static launch art (LaunchIcon and PerchedLaunch) from
# the live 3D bird, so the launch screen fades into the BirdSpinner without a
# jump. Run it again whenever the bird's rest pose, lighting, camera or model
# changes.
#
# It launches a Debug build's capture screen (BirdSpinnerArtCapture) on a
# simulator, photographs the bird on white and on black, and recovers the
# transparency from the pair (matte.swift).
#
# usage: tools/bird-art/capture.sh <simulator-udid> [bundle-id]
#
# The simulator must be booted, at 3x, with a current Debug build installed.

set -euo pipefail

udid="${1:?usage: capture.sh <simulator-udid> [bundle-id]}"
bundle="${2:-blue.catbird}"
here="$(cd "$(dirname "$0")" && pwd)"
imageset="$here/../../Catbird/Resources/Assets.xcassets/LaunchIcon.imageset"
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT

# Matches BirdSpinnerArtCapture.size.
points=250

xcrun swiftc -O -o "$work/matte" "$here/matte.swift"

for backdrop in white black; do
  xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
  xcrun simctl launch "$udid" "$bundle" -BirdSpinnerArtCapture "$backdrop" >/dev/null
  # Long enough for the model to load and the placeholder art to fade out.
  sleep 6
  xcrun simctl io "$udid" screenshot "$work/$backdrop.png" >/dev/null 2>&1
done
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true

"$work/matte" "$work/white.png" "$work/black.png" "$points" "$imageset"

# iOS caches the system snapshot separately. SwiftUI uses the catalog.
for scale in "" "@2x" "@3x"; do
  cp "$imageset/LaunchIcon$scale.png" "$here/../../Catbird/Resources/Launch/PerchedLaunch$scale.png"
done
