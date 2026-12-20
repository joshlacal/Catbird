"""Render the sign-in rig for Icon Composer, alternate icons and Settings."""

import math
import shutil
import sys
import tempfile
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix, Vector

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
    aim()


def render(tag, res, samples):
    sc.render.resolution_x = res
    sc.render.resolution_y = res
    sc.cycles.samples = samples
    sc.render.filepath = str(d / (tag + ".png"))
    bpy.ops.render.render(write_still=True)


# The viewpoint of the portrait study, frame 69: a 21° orbit, 6° up. The camera
# aims at the midpoint between his eyes, so his head stays centred when the
# pose turns or nods. Cropping changes the sensor window, never the viewpoint.
ORBIT = math.radians(-20.5095)
RISE = math.radians(6)
LENS = 135
DISTANCE = 9.75
# His head measured at that distance, in scene units: the diameter of the
# circle round it, and where its centre sits relative to the aim point.
HEAD_WIDTH = 1.1107
HEAD_RIGHT = 0.0112
HEAD_BELOW = 0.0699
# The outer circle of Apple's icon grid is 0.802 of the icon's width. His head
# fills it, which is the largest the grid allows.
HEAD_SHARE = 0.802


def aim():
    eyes = []
    for name in ("EyeL", "EyeR"):
        corners = [ob[name].matrix_world @ Vector(c) for c in ob[name].bound_box]
        eyes.append(sum(corners, Vector()) / 8)
    back = Vector((
        math.cos(RISE) * math.cos(ORBIT),
        math.cos(RISE) * math.sin(ORBIT),
        math.sin(RISE),
    ))
    turn = (-back).to_track_quat("-Z", "Y").to_matrix().to_4x4()
    cam.matrix_world = Matrix.Translation((eyes[0] + eyes[1]) / 2 + back * DISTANCE) @ turn


cam.data.type = "PERSP"
cam.data.sensor_fit = "HORIZONTAL"
cam.data.lens = LENS
cam.data.dof.use_dof = False
sc.cycles.use_denoising = True
root["Tail flick"] = -47.0


def frame(master=False):
    # Shifts are in frame widths, with positive Y pointing up.
    width = HEAD_WIDTH / HEAD_SHARE
    x = HEAD_RIGHT / width
    y = -HEAD_BELOW / width
    scale = 1.0
    if master:
        # Invert the nested layer transforms in AppIcon.icon on its 1024pt canvas.
        scale = 1.408
        x -= 5.645257 / 1024
        y -= 120.0572 / 1024
    cam.data.sensor_width = width * LENS / DISTANCE * scale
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
