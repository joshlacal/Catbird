# Catbird artwork

The app renders a single 3D model with procedural movement. The standing Blender master uses the shorter body and forward shoulder. The app preserves its cap and continuous neck mesh. It reuses the eyes, glints, eyelids, and split beak from the earlier Catbird.

## Rebuilding the model

Use Blender 5.2, Python with `numpy` and `usd-core`, and the two art inputs in the Catbird source archive. The included `Catbird.blend` is the standing master. The separately delivered animated Blender take has baked keyframes and is intended for playback.

Run these commands from the Catbird project root. Point `ART` at the unpacked source archive.

```sh
tmp="$(mktemp -d)"
blender -b --factory-startup --disable-autoexec "$ART/Catbird.blend" \
  --python-exit-code 1 -P tools/bird-art/extract_songbird.py -- "$tmp/body.npz"
python3 tools/bird-art/write_songbird.py "$tmp/body.npz" "$ART/Face.usdz" "$tmp/Catbird.usdz"
usdchecker --arkit "$tmp/Catbird.usdz"
cp "$tmp/Catbird.usdz" Catbird/Resources/Models/Catbird.usdz
```

The same face input can be recovered with `git show 06582af008c6:Catbird/Resources/Models/Catbird.usdz > "$tmp/Face.usdz"`. The older `build_rig.py` exports just this face from the original head design.

## Checking movement

The body mesh uses two weights, one for the spine and one for the neck. Keep the contact line around the eyes and beak fully weighted to the neck. `BirdBodyRig` applies the same turn to the neck and facial controls. Positive hop height lifts the feet together, while the landing spring only compresses the breast.

Build and install the debug app, then run `tools/bird-art/capture.sh <simulator-udid>` on a booted 3× iPhone simulator. Rebuild to include the updated LaunchIcon images. Verify the transition into sign-in, a tail tap, three quick taps, a drag and Reduce Motion. Run the BirdBodyRigTests and BirdMotionCoreTests suites. The home screen icon is a separate asset.
