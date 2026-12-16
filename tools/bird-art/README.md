# Catbird artwork

The sign-in screen uses the standing Catbird rig and a separately anchored perch. The shared spinner and launch art use a shorter twig with the same two foot contacts. Keep the polished Blender master, the curled toes and the perch together when adjusting the pose.

## Regenerating the app icons

From the project root, set `ART` to the source folder containing the standing `Polish/Catbird.blend` master. Use Blender 5.2 with the original names and expression controls intact.

```sh
blender -b --factory-startup --disable-autoexec "$ART/Polish/Catbird.blend" \
  --python-exit-code 1 -P tools/bird-art/render_mascot_icons.py
```

This renders the transparent 2048-pixel Icon Composer layer, five opaque 1024-pixel alternates and seven Settings previews. Classic and Liquid Glass Classic retain their original artwork. The generator uses the saved camera from frame 69 of the portrait study (+21° orbit, 6° elevation, 135 mm lens on a 36 mm sensor). It applies the 115% crop around 58% from the left and 37% from the top. The camera is fixed across expressions. The master framing compensates for the layer and group transforms in AppIcon.icon. Check the compiled icon at Home Screen size if those transforms change.

## Rebuilding the current models

Use the source folders `Perch/Export` and `Driftwood/Export`. They contain the matched geometry extract and export scripts. Run in a temporary copy with NumPy, SciPy, Pillow and usd-core.

```sh
tmp="$(mktemp -d)"
cp -R "$ART/Perch/Export" "$tmp/bird"
cp -R "$ART/Driftwood/Export" "$tmp/branch"
blender -b --factory-startup --disable-autoexec "$ART/Polish/Catbird.blend" \
  --python-exit-code 1 -P "$tmp/bird/extract.py"
(cd "$tmp/bird" && python3 pack.py)
cp "$tmp/bird/bird.npz" "$tmp/branch/"
(cd "$tmp/branch" && python3 build.py)
builder="$PWD/tools/bird-art/build_twig.py"
(cd "$tmp/branch" && python3 "$builder")
usdchecker "$tmp/branch/Twig.usdz"
usdchecker "$tmp/Catbird.usdz"
usdchecker "$tmp/branch/Perch.usdz"
cp "$tmp/Catbird.usdz" "$tmp/branch/Perch.usdz" "$tmp/branch/Twig.usdz" Catbird/Resources/Models/
```

The older `extract_songbird.py`, `write_songbird.py` and `build_rig.py` reproduce earlier models. The older `render_icons.py` supplies the palette and image helpers.

## Checking movement

The body mesh uses two weights, one for the spine and one for the neck. Keep the contact line around the eyes and beak fully weighted to the neck. `BirdBodyRig` applies the same turn to the neck and facial controls. Positive hop height lifts the feet together, while the landing spring only compresses the breast.

Build and install the debug app, then run `tools/bird-art/capture.sh <simulator-udid>` on a booted 3× iPhone simulator. Rebuild to include the updated PerchedLaunch images. Verify the transition into sign-in, a tail tap, three quick taps, a drag and Reduce Motion. Run the BirdBodyRigTests and BirdMotionCoreTests suites. The home screen icon is a separate asset.

Keep the three PerchedLaunch PNGs in `Catbird/Resources/Launch`. The system launch screen uses the standalone images. SwiftUI uses the LaunchIcon asset catalog. The capture script writes identical art to both. Check both a first install and an update because iOS caches launch snapshots.
