"""Render the sign-in rig for Icon Composer, alternate icons and Settings."""

import math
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


# Combined vignette calibration (56% monotonic body/shoulder/tail falloff + 30% outer icon vignette)
# to separate the round head focal plane from the chest, left shoulder highlight, and tail at 40-60pt.
BODY_FALLOFF_AMT = 0.56
ICON_VIGNETTE_AMT = 0.30

POSE_HEAD_FRAMES = {
    "portrait": (0.520, 0.432, -10.2, 0.330),
    "chorus": (0.512, 0.440, -8.5, 0.335),
    "doze": (0.505, 0.455, -16.0, 0.345),
}

STYLE_VIGNETTE_TINTS = {
    "DefaultLight": ("#0A225C", "#020D2E"),
    "DefaultDark": ("#0A225C", "#02040A"),
    "CatbirdMidnight": ("#040D29", "#010514"),
    "CatbirdSunrise": ("#4A1718", "#240905"),
    "CatbirdLavender": ("#231454", "#10082B"),
    "CatbirdChirp": ("#0A225C", "#020D2E"),
    "CatbirdSleepy": ("#121933", "#060914"),
}


def icon_coords_grid(res: int, master: bool = False) -> tuple[np.ndarray, np.ndarray]:
    """Return normalized 1024pt-icon-frame coordinates (xn, yn) for an image of size res x res."""
    coords = (np.arange(res, dtype=np.float32) + 0.5) / res
    xn = coords[None, :]
    yn = coords[:, None]
    if master:
        cx_norm = 0.5 + 5.645257 / (1024.0 * 1.408)
        cy_norm = 0.5 - 120.0572 / (1024.0 * 1.408)
        xn = (xn - cx_norm) * 1.408 + 0.5
        yn = (yn - cy_norm) * 1.408 + 0.5
    return xn, yn


def shade_bird_layer(
    bird_srgb: np.ndarray,
    pose_name: str,
    bounce_hex: str = "#0A225C",
    master: bool = False,
    bake_outer_vignette_hex: str | None = None,
) -> np.ndarray:
    """Apply smooth monotonic body, shoulder, and tail falloff in linear light while keeping the head crisp."""
    res = bird_srgb.shape[0]
    xn, yn = icon_coords_grid(res, master=master)
    cx, cy, deg, ry_bot = POSE_HEAD_FRAMES[pose_name]
    theta = math.radians(deg)
    ct, st = math.cos(theta), math.sin(theta)
    dx = xn - cx
    dy = yn - cy
    u = dx * ct + dy * st
    v = -dx * st + dy * ct

    rx = np.where(u < 0.0, 0.382, 0.400)
    ry = np.where(v < 0.0, 0.335, ry_bot)
    r_head = np.hypot(u / rx, v / ry)

    t_out = np.clip((r_head - 0.86) / 0.58, 0.0, 1.0)
    mono_body = t_out ** 1.35
    lbt = np.clip((-u - 0.31) / 0.14, 0.0, 1.0)
    left_back_tail = lbt * lbt * (3.0 - 2.0 * lbt)
    crown_keep = np.clip((v + 0.10) / 0.16, 0.0, 1.0)

    raw_body = np.clip(
        mono_body * np.maximum(crown_keep, left_back_tail)
        + 0.28 * left_back_tail * np.clip((r_head - 0.88) / 0.22, 0.0, 1.0),
        0.0,
        1.0,
    ).astype(np.float32)

    sigma_px = 28.0 * (res / (1024.0 * (1.408 if master else 1.0)))
    body_vig = art.gaussian_blur_2d(raw_body, sigma_px)

    lum = 0.2126 * bird_srgb[:, :, 0] + 0.7152 * bird_srgb[:, :, 1] + 0.0722 * bird_srgb[:, :, 2]
    beak_eye = np.clip((0.30 - lum) / 0.14, 0.0, 1.0)
    face_pop = np.clip(1.0 - (r_head / 0.92) ** 2, 0.0, 1.0) * (1.0 - beak_eye)

    fg_lin = art.srgb_to_linear(bird_srgb[:, :, :3])
    bounce_lin = art.srgb_to_linear(art.hex_to_srgb(bounce_hex))

    body_str = BODY_FALLOFF_AMT * 0.85
    face_lift = min(0.06, BODY_FALLOFF_AMT * 0.09)
    shade = np.clip(body_str * body_vig, 0.0, 0.80)[:, :, None]
    fg_lin = fg_lin * (1.0 - shade) + bounce_lin[None, None, :] * (shade * 0.20) * np.clip(fg_lin * 2.6, 0.0, 1.0)
    fg_lin = fg_lin * (1.0 + face_lift * face_pop[:, :, None])

    if bake_outer_vignette_hex is not None and ICON_VIGNETTE_AMT > 0.0:
        fr = np.hypot((xn - 0.52) / 0.56, (yn - 0.37) / 0.50)
        pv = np.clip((fr - 0.62) / 0.84, 0.0, 1.0) ** 1.55
        k = np.clip(ICON_VIGNETTE_AMT * 0.62 * pv, 0.0, 0.88)[:, :, None]
        vt_lin = art.srgb_to_linear(art.hex_to_srgb(bake_outer_vignette_hex))
        fg_lin = fg_lin * (1.0 - k) + vt_lin[None, None, :] * (k * 0.16)

    out = bird_srgb.copy()
    out[:, :, :3] = art.linear_to_srgb(fg_lin)
    return out


def apply_outer_icon_vignette(rgb_srgb: np.ndarray, vig_tint_hex: str) -> np.ndarray:
    """Apply soft radial outer-edge icon vignette centered on the face focal plane."""
    if ICON_VIGNETTE_AMT <= 0.0:
        return rgb_srgb
    res = rgb_srgb.shape[0]
    xn, yn = icon_coords_grid(res, master=False)
    fr = np.hypot((xn - 0.52) / 0.56, (yn - 0.37) / 0.50)
    pv = np.clip((fr - 0.62) / 0.84, 0.0, 1.0) ** 1.55
    k = np.clip(ICON_VIGNETTE_AMT * 0.62 * pv, 0.0, 0.88)[:, :, None]
    lin = art.srgb_to_linear(rgb_srgb)
    vt_lin = art.srgb_to_linear(art.hex_to_srgb(vig_tint_hex))
    lin = lin * (1.0 - k) + vt_lin[None, None, :] * (k * 0.16)
    return art.linear_to_srgb(lin)


with tempfile.TemporaryDirectory() as folder:
    d = Path(folder)
    resources = Path(__file__).resolve().parents[2] / "Catbird/Resources"
    assets = resources / "Assets.xcassets"
    pose(5, 4, -6)
    frame(master=True)
    render("master", 2048, 40)

    def write(path, pixels):
        art.write_png_u8(
            str(path), np.rint(np.clip(pixels, 0, 1) * 255).astype(np.uint8)
        )

    master_rgba = art.load_png_float_srgb(str(d / "master.png"))
    master_shaded = shade_bird_layer(
        master_rgba,
        pose_name="portrait",
        bounce_hex="#0A225C",
        master=True,
        bake_outer_vignette_hex="#020D2E",
    )
    write(resources / "AppIcon.icon/Assets/Catbird-3D-icon-transparent-2048.png", master_shaded)

    frame()
    render("portrait", 1024, 40)
    pose(-2, -1, -7, 1, 0, 0.79, 0.75)
    render("chorus", 1024, 40)
    pose(2, 12, 2, 0, 1, 0, 0.1)
    render("doze", 1024, 40)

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
        bounce_hex, vig_tint_hex = STYLE_VIGNETTE_TINTS.get(key, ("#0A225C", "#020D2E"))
        bird = shade_bird_layer(bird, pose_name=name, bounce_hex=bounce_hex, master=False)
        bg = art.make_gradient_bg(
            1024,
            1024,
            stops=spec["bg_stops"],
            radial_glow=spec["bg_glow"],
            vignette_strength=spec["bg_vignette"] + ICON_VIGNETTE_AMT * 0.28,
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
        rgb = apply_outer_icon_vignette(rgb, vig_tint_hex=vig_tint_hex)
        if spec["appiconset"]:
            write(assets / spec["appiconset"] / spec["appicon_file"], rgb)
        write(
            assets / spec["preview_dir"] / spec["preview_file"],
            art.resample_lanczos_srgb(rgb, 360, 360),
        )
