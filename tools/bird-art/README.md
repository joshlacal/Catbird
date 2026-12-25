# Catbird artwork

The sign-in screen uses the standing Catbird rig and a separately anchored perch. The shared spinner and launch art use a shorter twig with the same two foot contacts. Keep the polished Blender master, the curled toes and the perch together when adjusting the pose.

## Regenerating the app icons

From the project root, set `ART` to the source folder containing the standing `Polish/Catbird.blend` master. Use Blender 5.2 with the original names and expression controls intact.

```sh
blender -b --factory-startup --disable-autoexec "$ART/Polish/Catbird.blend" \
  --python-exit-code 1 -P tools/bird-art/render_mascot_icons.py
```

This renders the transparent 2048-pixel Icon Composer layer, five opaque 1024-pixel alternates and seven Settings previews. Classic and Liquid Glass Classic retain their original artwork. The generator keeps the viewpoint of frame 69 of the portrait study (+21° orbit, 6° elevation, 135 mm lens) and aims the camera at the midpoint between his eyes for each expression. His head fills the outer circle of Apple's icon grid, 80.2% of the icon's width, and sits at the centre of the icon. That circle is the largest size the grid allows, and no wing shows at that size. The head measurements in the generator were taken from a render at that viewpoint; measure again if the head model changes. The master framing compensates for the layer and group transforms in AppIcon.icon, and the compositor applies the combined vignette pass (56% monotonic body/shoulder/tail falloff plus 30% outer icon vignette) to separate his head from his torso at small launcher sizes. Check the compiled icon at Home Screen size if those transforms change.

## Rebuilding the current models

Use the source folders `Perch/Export` and `Driftwood/Export`. They contain the matched geometry extract and the perch export scripts. `pack_rig.py` in this folder writes the bird from that extract. Run in a temporary copy with NumPy, SciPy, Pillow and usd-core; `uv run` installs what `pack_rig.py` needs.

```sh
tmp="$(mktemp -d)"
cp -R "$ART/Perch/Export" "$tmp/bird"
cp -R "$ART/Driftwood/Export" "$tmp/branch"
blender -b --factory-startup --disable-autoexec "$ART/Polish/Catbird.blend" \
  --python-exit-code 1 -P "$tmp/bird/extract.py"
uv run tools/bird-art/pack_rig.py --source "$tmp/bird" --output "$tmp/Catbird.usdz"
cp "$tmp/bird/bird.npz" "$tmp/branch/"
(cd "$tmp/branch" && python3 build.py)
builder="$PWD/tools/bird-art/build_twig.py"
(cd "$tmp/branch" && python3 "$builder")
usdchecker "$tmp/branch/Twig.usdz"
usdchecker "$tmp/Catbird.usdz"
usdchecker "$tmp/branch/Perch.usdz"
cp "$tmp/Catbird.usdz" "$tmp/branch/Perch.usdz" "$tmp/branch/Twig.usdz" Catbird/Resources/Models/
```

`pack_rig.py` keeps the standing sculpt vertex for vertex and adds what the sculpt has no bones for. Each leg is cut at the ankle and the toe joint into `LegL/Shank/Foot`, and the toes are curled round the perch. `FlightL` and `FlightR` are spread wings built from generated feathers on the shoulder pivots, each with a wrist (`Hand`). They rest at a scale too small to see.

The older `extract_songbird.py`, `write_songbird.py` and `build_rig.py` reproduce earlier models. The older `render_icons.py` supplies the palette and image helpers.

## Checking movement

The body mesh uses two weights, one for the spine and one for the neck. Keep the contact line around the eyes and beak fully weighted to the neck. `BirdBodyRig` applies the same turn to the neck and facial controls. It solves each leg from hip to toes every frame, so the toes stay on the perch while the breast sinks and springs, and leave it only when the bird is carried out of reach. It swaps the folded wings for the spread ones once they open.

A tap is a hop in place: he sinks and cocks his tail, drives off straight legs, tucks them, and lands into a bend with a tail flick. Three quick taps are a flutter on spread wings. On sign-in screens that do not follow the launch art he flies in from the left and lands (`BirdSpinner(arrival: .fliesIn)`). The curves are `evaluateSingleHop`, `evaluateFlutter` and `evaluateArrival` in `BirdMotionCore`.

Build and install the debug app, then run `tools/bird-art/capture.sh <simulator-udid>` on a booted 3× iPhone simulator. Rebuild to include the updated PerchedLaunch images. Verify the transition into sign-in, a tap, a tail tap, three quick taps, a drag and Reduce Motion. Launch with `-BirdSpinnerPlayground YES -BirdSpinnerPlaygroundFlyIn YES` to watch the flight in on the sign-in perch; the playground's Fly In button replays it and its slow-motion switch applies. Run the BirdBodyRigTests and BirdMotionCoreTests suites. The home screen icon is a separate asset.

Keep the three PerchedLaunch PNGs in `Catbird/Resources/Launch`. The system launch screen uses the standalone images. SwiftUI uses the LaunchIcon asset catalog. The capture script writes identical art to both. Check both a first install and an update because iOS caches launch snapshots.
