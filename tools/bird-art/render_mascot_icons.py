"""Render the sign-in rig for Icon Composer, alternate icons and Settings."""

import shutil
import sys
import tempfile
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_icons as art

sc = bpy.context.scene
ob = bpy.data.objects
root = ob["Gray catbird • move whole bird"]
for n in ("Powder perch", "Perch", "Canopy • camera backdrop"):
    if ob.get(n):
        ob[n].hide_render = True
sc.render.film_transparent = True
sc.render.image_settings.color_mode = "RGBA"
sc.render.resolution_percentage = 100
sc.render.image_settings.file_format = "PNG"
sc.render.use_persistent_data = True
sc.cycles.device = "GPU"
prefs = bpy.context.preferences.addons["cycles"].preferences
if sys.platform == "darwin":
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for dev in prefs.devices:
        dev.use = dev.type == "METAL"
else:
    sc.cycles.device = "CPU"
cam = sc.camera = ob["Expression"]


def pose(turn=0, nod=0, lean=0, joy=0, blink=0, chirp=0, smile=0):
    for n, v in zip(
        ("Turn", "Nod", "Lean", "Joy", "Blink", "Chirp", "Smile"),
        (turn, nod, lean, joy, blink, chirp, smile),
    ):
        root[n] = float(v)
    root.update_tag()
    bpy.context.view_layer.update()


def render(tag, res, samples):
    sc.render.resolution_x = res
    sc.render.resolution_y = res
    sc.cycles.samples = samples
    sc.render.filepath = str(d / (tag + ".png"))
    bpy.ops.render.render(write_still=True)


# Saved camera transform from the portrait study, frame 69 (+21° orbit, 6° up).
# Keep the same viewpoint for every expression. Cropping changes the sensor
# window, never the position of the bird or the camera.
cam.matrix_world = Matrix((
    (0.37609234, -0.14311978,  0.91546226,  8.08192348),
    (0.91862112, -0.07164323, -0.38859040, -3.02324176),
    (0.12120166,  0.98710889,  0.10452837,  1.82856703),
    (0, 0, 0, 1),
))
cam.data.type = "PERSP"
cam.data.sensor_fit = "HORIZONTAL"
cam.data.lens = 135
cam.data.dof.use_dof = False
sc.cycles.use_denoising = True
root["Tail flick"] = -68.0


def frame(master=False):
    # The viewer scales around 58% from the left and 37% from the top.
    # Blender measures shift in frame widths with positive Y pointing up.
    crop = 1.15
    x = -0.039 * crop + (0.58 - 0.5) * (crop - 1)
    y = -0.0690582767 * crop + (0.5 - 0.37) * (crop - 1)
    scale = 1.0
    if master:
        # Invert the nested layer transforms in AppIcon.icon on its 1024pt canvas.
        scale = 1.408
        x -= 5.645257 / 1024
        y -= 120.0572 / 1024
    cam.data.sensor_width = 36 * scale / crop
    cam.data.shift_x = x / scale
    cam.data.shift_y = y / scale


with tempfile.TemporaryDirectory() as folder:
    d = Path(folder)
    resources = Path(__file__).resolve().parents[2] / "Catbird/Resources"
    assets = resources / "Assets.xcassets"
    pose(5, 4, -6)
    frame(master=True)
    render("master", 2048, 40)
    shutil.copyfile(
        d / "master.png",
        resources / "AppIcon.icon/Assets/Catbird-3D-icon-transparent-2048.png",
    )
    frame()
    render("portrait", 1024, 40)
    pose(-2, -1, -7, 1, 0, 0.79, 0.75)
    render("chorus", 1024, 40)
    pose(2, 12, 2, 0, 1, 0, 0.1)
    render("doze", 1024, 40)

    def write(path, pixels):
        art.write_png_u8(
            str(path), np.rint(np.clip(pixels, 0, 1) * 255).astype(np.uint8)
        )

    for spec in art.ICON_STYLES:
        key = spec["key"]
        name = {"CatbirdChirp": "chorus", "CatbirdSleepy": "doze"}.get(key, "portrait")
        bird = art.load_png_float_srgb(str(d / (name + ".png")))
        tint = {
            "CatbirdMidnight": (0.70, 0.80, 0.96),
            "CatbirdSunrise": (1.14, 1.01, 0.94),
            "CatbirdLavender": (1.04, 0.96, 1.03),
            "CatbirdSleepy": (0.84, 0.85, 0.98),
        }.get(key, (1, 1, 1))
        bird[:, :, :3] = np.clip(bird[:, :, :3] * tint, 0, 1)
        bg = art.make_gradient_bg(
            1024,
            1024,
            stops=spec["bg_stops"],
            radial_glow=spec["bg_glow"],
            vignette_strength=spec["bg_vignette"],
        )
        color, opacity, sigma, offset = spec["shadow"]
        rgb = art.composite_bird_on_bg(
            bird,
            bg,
            shadow_hex=color,
            shadow_opacity=opacity,
            shadow_sigma=sigma,
            shadow_offset=offset,
        )
        if spec["appiconset"]:
            write(assets / spec["appiconset"] / spec["appicon_file"], rgb)
        write(
            assets / spec["preview_dir"] / spec["preview_file"],
            art.resample_lanczos_srgb(rgb, 360, 360),
        )
