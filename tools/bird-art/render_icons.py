"""
Catbird 3D App Icon & Preview Generator (Blender 5.x Cycles).

Uses the exact v5 rigged Catbird geometry from `build_rig.py` to generate:
  1. Refreshed `Catbird/Resources/AppIcon.icon/Assets/Catbird-3D-icon-transparent-2048.png`
     (2048x2048 RGBA, exact pixel-locked pose/scale/lighting matching AppIcon.icon/icon.json,
      upgraded with the v5 beveled split beak).
  2. Refreshed `AppIconPreviewDefault.imageset/` (360x360 opaque full-bleed RGB Light & Dark).
  3. 5 alternate 3D App Icon sets (`1024x1024` opaque full-bleed RGB, NO alpha channel,
     NO pre-rounded corners) + matching `360x360` preview imagesets:
       - CatbirdMidnight  (moody cool indigo-moonlight on deep obsidian)
       - CatbirdSunrise   (warm golden-hour rim light on Catbird Sunrise coral-amber)
       - CatbirdLavender  (soft violet-blue sky bounce on Catbird Lavender/Twilight)
       - CatbirdChirp     (v5 happy squint + open beveled charcoal-plum beak on Catbird Blue)
       - CatbirdSleepy    (velvety v5 cozy sleepy half-lid on calm Dusk deep-slate)
  4. Optional labeled contact sheet PNG (`--contact-sheet <abs-path>`) for visual QA.

Usage:
  /opt/homebrew/bin/blender --background --python tools/bird-art/render_icons.py -- \\
      --samples 192 --hero-samples 256
"""

from __future__ import annotations

import argparse
import json
import math
import os
import struct
import sys
import tempfile
import zlib

sys.dont_write_bytecode = True

import bpy
import numpy as np
from mathutils import Matrix, Quaternion, Vector

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import build_rig  # noqa: E402

# Exact analytic transform mapping `Catbird-realtime.blend` (-Y forward, +Z up, H=0.200m)
# into `Catbird-3D-icon.blend` world space (residual < 0.001 units = < 0.1px on 2048px canvas).
ICON_SCALE_FROM_RT = 41.654444
ICON_Z_SHIFT_LOCAL = -0.665445
ICON_RIG_LOC = Vector((-0.55, 1.0, 0.0))
ICON_RIG_QUAT = Quaternion((0.66433, -0.58775, -0.30596, -0.34583)).normalized()
ICON_RIG_SCALE = 0.88

# Exact 1024x1024 full-bleed camera derived analytically from `AppIcon.icon/icon.json`:
#   group scale=0.44, layer scale=1.6 -> effective scale 0.704 on 2048px -> ortho_scale = 10.8 / (2*0.704) = 7.670455
#   layer translation=(-12.830129, 250.13) * 0.44 + (0, 10) = (-5.645257, +120.0572) pt
HERO_CAM_LOC = Vector((0.042287, 0.899308, 20.0))
HERO_CAM_ORTHO_SCALE = 7.670455

# Default studio sun quaternion from `Catbird-3D-icon.blend`
ICON_SUN_QUAT = Quaternion((0.92243, -0.29887, 0.24453, 0.0)).normalized()


# ---------------------------------------------------------------------------
# Pure-stdlib PNG I/O & high-quality linear-light image compositing
# (Zero external PIL/Pillow dependency — works out of the box in Blender 5.x)
# ---------------------------------------------------------------------------

def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def write_png_u8(path: str, arr_u8: np.ndarray) -> None:
    """Write an sRGB 8-bit PNG (H, W, 3 -> true opaque RGB color_type=2; H, W, 4 -> RGBA color_type=6)."""
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    h, w, c = arr_u8.shape
    if c == 3:
        color_type = 2
    elif c == 4:
        color_type = 6
    else:
        raise ValueError(f"Unsupported channel count {c}")
    raw = b"".join(b"\x00" + arr_u8[y].tobytes() for y in range(h))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, color_type, 0, 0, 0)
    # Include sRGB chunk (perceptual rendering intent = 0) so macOS/iOS never misinterprets color space
    srgb_chunk = _png_chunk(b"sRGB", b"\x00")
    idat = _png_chunk(b"IDAT", zlib.compress(raw, level=6))
    data = b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + srgb_chunk + idat + _png_chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)


def load_png_float_srgb(path: str) -> np.ndarray:
    """Load a PNG via Blender and return top-down (H, W, 4) float32 sRGB in [0, 1]."""
    img = bpy.data.images.load(path, check_existing=False)
    img.colorspace_settings.name = "Non-Color"  # read raw encoded sRGB bytes without double-converting
    w, h = img.size
    ch = img.channels
    arr = np.array(img.pixels[:], dtype=np.float32).reshape((h, w, ch))[::-1].copy()
    bpy.data.images.remove(img)
    if ch == 3:
        arr = np.concatenate([arr, np.ones((h, w, 1), dtype=np.float32)], axis=2)
    return np.clip(arr, 0.0, 1.0)


def srgb_to_linear(x: np.ndarray) -> np.ndarray:
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(x: np.ndarray) -> np.ndarray:
    x = np.clip(x, 0.0, 1.0)
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * (x ** (1.0 / 2.4)) - 0.055)


def hex_to_srgb(hex_str: str) -> np.ndarray:
    h = hex_str.lstrip("#")
    return np.array([int(h[i : i + 2], 16) / 255.0 for i in (0, 2, 4)], dtype=np.float32)


def gaussian_blur_2d(img: np.ndarray, sigma: float) -> np.ndarray:
    """Separable 2D Gaussian blur for soft drop shadows."""
    if sigma <= 0.0:
        return img
    radius = max(1, int(math.ceil(sigma * 3.0)))
    xs = np.arange(-radius, radius + 1, dtype=np.float32)
    k = np.exp(-0.5 * (xs / sigma) ** 2)
    k /= k.sum()

    # Horizontal pass
    pad_x = np.pad(img, ((0, 0), (radius, radius)), mode="edge")
    tmp = np.zeros_like(img, dtype=np.float32)
    for i, w in enumerate(k):
        tmp += w * pad_x[:, i : i + img.shape[1]]

    # Vertical pass
    pad_y = np.pad(tmp, ((radius, radius), (0, 0)), mode="edge")
    out = np.zeros_like(img, dtype=np.float32)
    for i, w in enumerate(k):
        out += w * pad_y[i : i + img.shape[0], :]
    return out


def resample_lanczos_srgb(arr_srgb: np.ndarray, out_h: int, out_w: int, a: int = 3) -> np.ndarray:
    """High-quality separable Lanczos-3 downsampler in linear light."""
    in_h, in_w, ch = arr_srgb.shape
    work = arr_srgb.astype(np.float32)
    rgb_lin = srgb_to_linear(work[:, :, :3])
    if ch == 4:
        alpha = work[:, :, 3:4]
        data = np.concatenate([rgb_lin * alpha, alpha], axis=2)
    else:
        data = rgb_lin

    def _weights(in_n: int, out_n: int):
        scale = in_n / float(out_n)
        support = a * max(1.0, scale)
        centers = (np.arange(out_n, dtype=np.float32) + 0.5) * scale - 0.5
        left = np.floor(centers - support).astype(np.int32)
        max_k = int(math.ceil(2.0 * support)) + 2
        idx = left[:, None] + np.arange(max_k, dtype=np.int32)[None, :]
        d = (idx - centers[:, None]) / max(1.0, scale)
        w = np.where(np.abs(d) < a, np.sinc(d) * np.sinc(d / a), 0.0).astype(np.float32)
        valid = (idx >= 0) & (idx < in_n)
        w = np.where(valid, w, 0.0)
        w_sum = np.maximum(w.sum(axis=1, keepdims=True), 1e-8)
        w /= w_sum
        idx_clamped = np.clip(idx, 0, in_n - 1)
        return idx_clamped, w

    ix, wx = _weights(in_w, out_w)
    tmp = np.einsum("hwkc,wk->hwc", data[:, ix, :], wx)
    iy, wy = _weights(in_h, out_h)
    res = np.einsum("hwkc,hk->hwc", np.transpose(tmp[iy, :, :], (0, 2, 1, 3)), wy)

    if ch == 4:
        a_out = np.clip(res[:, :, 3:4], 0.0, 1.0)
        rgb_out = np.where(a_out > 1e-5, res[:, :, :3] / np.maximum(a_out, 1e-5), 0.0)
        return np.concatenate([linear_to_srgb(rgb_out), a_out], axis=2)
    return linear_to_srgb(res)


def make_gradient_bg(
    h: int,
    w: int,
    stops: list[tuple[float, str]],
    radial_glow: tuple[float, float, float, str, float] | None = None,
    vignette_strength: float = 0.0,
) -> np.ndarray:
    """Create a smooth vertical multi-stop linear-light gradient (H, W, 3) in sRGB float32,
    with optional soft radial glow and subtle corner vignette.
    """
    yy = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None]
    stops_lin = [(pos, srgb_to_linear(hex_to_srgb(col))) for pos, col in stops]
    bg_lin = np.zeros((h, 3), dtype=np.float32)
    bg_lin[:] = stops_lin[0][1]
    for (p0, c0), (p1, c1) in zip(stops_lin, stops_lin[1:]):
        t = np.clip((yy[:, 0] - p0) / max(p1 - p0, 1e-6), 0.0, 1.0)
        # Smooth cubic ease between stops for silky gradient transitions
        t_s = t * t * (3.0 - 2.0 * t)
        mask = yy[:, 0] >= p0
        bg_lin[mask] = c0[None, :] * (1.0 - t_s[mask, None]) + c1[None, :] * t_s[mask, None]
    bg_lin = np.broadcast_to(bg_lin[:, None, :], (h, w, 3)).copy()

    if radial_glow is not None:
        gx, gy, radius, glow_hex, strength = radial_glow
        xs = np.linspace(0.0, 1.0, w, dtype=np.float32)[None, :]
        ys = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None]
        dist = np.sqrt(((xs - gx) / radius) ** 2 + ((ys - gy) / radius) ** 2)
        falloff = np.clip(1.0 - dist, 0.0, 1.0) ** 2.2
        glow_lin = srgb_to_linear(hex_to_srgb(glow_hex))
        bg_lin = bg_lin + glow_lin[None, None, :] * (falloff[:, :, None] * strength)

    if vignette_strength > 0.0:
        xs = np.linspace(-1.0, 1.0, w, dtype=np.float32)[None, :]
        ys = np.linspace(-1.0, 1.0, h, dtype=np.float32)[:, None]
        r2 = np.clip((xs * xs + ys * ys) * 0.5, 0.0, 1.0)
        bg_lin *= 1.0 - vignette_strength * (r2[:, :, None] ** 1.6)

    return linear_to_srgb(bg_lin)


def composite_bird_on_bg(
    fg_rgba_srgb: np.ndarray,
    bg_rgb_srgb: np.ndarray,
    shadow_hex: str = "#001030",
    shadow_opacity: float = 0.34,
    shadow_sigma: float = 28.0,
    shadow_offset: tuple[int, int] = (0, 14),
) -> np.ndarray:
    """Composite a transparent Cycles bird render onto an opaque gradient background in linear light
    with a soft Apple-style tinted drop shadow. Returns opaque (H, W, 3) float32 sRGB.
    """
    h, w, _ = fg_rgba_srgb.shape
    bg_lin = srgb_to_linear(bg_rgb_srgb)
    fg_rgb_lin = srgb_to_linear(fg_rgba_srgb[:, :, :3])
    alpha = fg_rgba_srgb[:, :, 3]

    # Soft offset drop shadow behind bird
    if shadow_opacity > 0.0 and shadow_sigma > 0.0:
        dx, dy = shadow_offset
        shifted = np.zeros_like(alpha)
        x_src0 = max(0, -dx)
        x_src1 = min(w, w - dx)
        y_src0 = max(0, -dy)
        y_src1 = min(h, h - dy)
        shifted[y_src0 + dy : y_src1 + dy, x_src0 + dx : x_src1 + dx] = alpha[y_src0:y_src1, x_src0:x_src1]
        sh_mask = np.clip(gaussian_blur_2d(shifted, shadow_sigma) * shadow_opacity, 0.0, 1.0)
        sh_lin = srgb_to_linear(hex_to_srgb(shadow_hex))
        bg_lin = bg_lin * (1.0 - sh_mask[:, :, None]) + sh_lin[None, None, :] * sh_mask[:, :, None]

    # Straight-alpha Over composite in linear light
    a3 = alpha[:, :, None]
    out_lin = fg_rgb_lin * a3 + bg_lin * (1.0 - a3)
    return linear_to_srgb(out_lin)


# ---------------------------------------------------------------------------
# Blender Cycles Studio Scene Setup & Material Polish (Render-Only)
# ---------------------------------------------------------------------------

def polish_icon_materials(rig: dict) -> dict:
    """Add icon-grade Catmull-Clark smoothness on Head, micro-velvet bump matching
    Catbird-3D-icon.blend, and expose parametric Eye glow & Lid micro-grain handles.
    """
    # 1. Smooth subdivision on Head for silky 2048px close-up silhouettes
    head = rig["head"]
    sub = head.modifiers.new("IconSmooth", "SUBSURF")
    sub.levels = 1
    sub.render_levels = 1

    # 2. CatbirdHead: match Catbird-3D-icon.blend's subtle cap roughness/specular + micro-velvet bump
    mat_head = bpy.data.materials["CatbirdHead"]
    nt = mat_head.node_tree
    N, L = nt.nodes.new, nt.links.new
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    tex = next(n for n in nt.nodes if n.type == "TEX_IMAGE")

    rgb2bw = N("ShaderNodeRGBToBW")
    L(tex.outputs["Color"], rgb2bw.inputs["Color"])

    # Black cap mask: 1 on cap (lum < 0.12), 0 on grey head (lum > 0.40)
    cap_mask = N("ShaderNodeMapRange")
    cap_mask.inputs["From Min"].default_value = 0.12
    cap_mask.inputs["From Max"].default_value = 0.40
    cap_mask.inputs["To Min"].default_value = 1.0
    cap_mask.inputs["To Max"].default_value = 0.0
    L(rgb2bw.outputs["Val"], cap_mask.inputs["Value"])

    cap_rough = N("ShaderNodeMapRange")
    cap_rough.inputs["From Min"].default_value = 0.0
    cap_rough.inputs["From Max"].default_value = 1.0
    cap_rough.inputs["To Min"].default_value = 1.0
    cap_rough.inputs["To Max"].default_value = 0.90
    L(cap_mask.outputs["Result"], cap_rough.inputs["Value"])
    L(cap_rough.outputs["Result"], bsdf.inputs["Roughness"])

    cap_spec = N("ShaderNodeMapRange")
    cap_spec.inputs["From Min"].default_value = 0.0
    cap_spec.inputs["From Max"].default_value = 1.0
    cap_spec.inputs["To Min"].default_value = 0.0
    cap_spec.inputs["To Max"].default_value = 0.08
    L(cap_mask.outputs["Result"], cap_spec.inputs["Value"])
    L(cap_spec.outputs["Result"], bsdf.inputs["Specular IOR Level"])

    # Subtle micro-velvet bump (matching Catbird-3D-icon.blend Scale=70 in icon units -> 70*41.65 in RT units)
    tc = N("ShaderNodeTexCoord")
    noise = N("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 70.0 * ICON_SCALE_FROM_RT
    noise.inputs["Detail"].default_value = 6.0
    noise.inputs["Roughness"].default_value = 0.5
    bump = N("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.085
    bump.inputs["Distance"].default_value = 0.03 / ICON_SCALE_FROM_RT
    L(tc.outputs["Object"], noise.inputs["Vector"])
    L(noise.outputs["Fac"], bump.inputs["Height"])
    L(bump.outputs["Normal"], bsdf.inputs["Normal"])

    # 3. CatbirdLid: add matching micro-velvet bump (object coords via Head) so eyelids match Head seamlessly
    mat_lid = bpy.data.materials["CatbirdLid"]
    nt_l = mat_lid.node_tree
    bsdf_l = next(n for n in nt_l.nodes if n.type == "BSDF_PRINCIPLED")
    tc_l = nt_l.nodes.new("ShaderNodeTexCoord")
    tc_l.object = head
    noise_l = nt_l.nodes.new("ShaderNodeTexNoise")
    noise_l.inputs["Scale"].default_value = 70.0 * ICON_SCALE_FROM_RT
    noise_l.inputs["Detail"].default_value = 6.0
    noise_l.inputs["Roughness"].default_value = 0.5
    bump_l = nt_l.nodes.new("ShaderNodeBump")
    bump_l.inputs["Strength"].default_value = 0.085
    bump_l.inputs["Distance"].default_value = 0.03 / ICON_SCALE_FROM_RT
    nt_l.links.new(tc_l.outputs["Object"], noise_l.inputs["Vector"])
    nt_l.links.new(noise_l.outputs["Fac"], bump_l.inputs["Height"])
    nt_l.links.new(bump_l.outputs["Normal"], bsdf_l.inputs["Normal"])

    # 4. CatbirdEye: decouple glow intensity mask from glow tint so each alternate icon gets harmonized eye reflection!
    mat_eye = bpy.data.materials["CatbirdEye"]
    nt_e = mat_eye.node_tree
    bsdf_e = next(n for n in nt_e.nodes if n.type == "BSDF_PRINCIPLED")
    tex_e = next(n for n in nt_e.nodes if n.type == "TEX_IMAGE")

    # Disconnect Emission Color link; drive Emission Strength from blue channel of catbird_eye_glow.png
    for lnk in list(nt_e.links):
        if lnk.to_socket == bsdf_e.inputs["Emission Color"]:
            nt_e.links.remove(lnk)

    sep_c = nt_e.nodes.new("ShaderNodeSeparateColor")
    nt_e.links.new(tex_e.outputs["Color"], sep_c.inputs["Color"])

    glow_scale = nt_e.nodes.new("ShaderNodeMath")
    glow_scale.operation = "MULTIPLY"
    # Default blue channel peaks at ~0.21 (0.5 * 0.42), so dividing by 0.21 yields [0, 1] mask -> * strength
    glow_scale.inputs[1].default_value = 0.50 / 0.21
    nt_e.links.new(sep_c.outputs["Blue"], glow_scale.inputs[0])
    nt_e.links.new(glow_scale.outputs["Value"], bsdf_e.inputs["Emission Strength"])
    bsdf_e.inputs["Emission Color"].default_value = (0.10, 0.20, 0.42, 1.0)

    # 5. Shadow/glossy flags matching Catbird-3D-icon & v5 look-dev (zero hard seam shadow on lids/arcs)
    for ob in bpy.data.objects:
        if ob.type == "MESH":
            ob.visible_glossy = False
            if any(k in ob.name for k in ("Glint", "SquintArc", "Lid")):
                ob.visible_shadow = False

    return {
        "eye_bsdf": bsdf_e,
        "eye_glow_mult": glow_scale,
    }


def setup_base_cycles_scene(sc) -> tuple:
    """Create clean Cycles Metal GPU scene with orthographic icon camera + sun + optional rim light."""
    # Remove every stray camera, light, or non-Catbird object (e.g. Cube, inherited Key light)
    catbird = bpy.data.objects.get("Catbird")
    keep = set()
    if catbird is not None:
        def _collect(ob):
            keep.add(ob)
            for ch in ob.children:
                _collect(ch)
        _collect(catbird)
    for ob in list(bpy.data.objects):
        if ob not in keep:
            bpy.data.objects.remove(ob, do_unlink=True)

    cam_data = bpy.data.cameras.new("IconCam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = 10.8
    cam_data.clip_start = 0.1
    cam_data.clip_end = 1000.0
    cam_ob = bpy.data.objects.new("IconCam", cam_data)
    cam_ob.location = (0.0, 0.0, 20.0)
    cam_ob.rotation_euler = (0.0, 0.0, 0.0)
    sc.collection.objects.link(cam_ob)
    sc.camera = cam_ob

    sun_data = bpy.data.lights.new("KeySun", "SUN")
    sun_data.energy = 1.3
    sun_data.angle = math.radians(42.0)
    sun_data.color = (1.0, 0.95, 0.88)
    sun_ob = bpy.data.objects.new("KeySun", sun_data)
    sun_ob.location = (5.4136, 6.6166, 8.4211)
    sun_ob.rotation_mode = "QUATERNION"
    sun_ob.rotation_quaternion = ICON_SUN_QUAT.copy()
    sc.collection.objects.link(sun_ob)

    rim_data = bpy.data.lights.new("RimSun", "SUN")
    rim_data.energy = 0.0
    rim_data.angle = math.radians(28.0)
    rim_data.color = (0.70, 0.82, 1.0)
    rim_ob = bpy.data.objects.new("RimSun", rim_data)
    rim_ob.location = (-6.0, 5.0, -4.0)
    rim_ob.rotation_mode = "QUATERNION"
    rim_ob.rotation_quaternion = Vector((0, 0, 1)).rotation_difference(Vector((-0.60, 0.55, -0.58)).normalized())
    sc.collection.objects.link(rim_ob)

    r = sc.render
    r.engine = "CYCLES"
    try:
        prefs = bpy.context.preferences.addons["cycles"].preferences
        prefs.compute_device_type = "METAL"
        prefs.get_devices()
        for dev in prefs.devices:
            dev.use = True
        sc.cycles.device = "GPU"
    except Exception:
        sc.cycles.device = "CPU"

    sc.cycles.use_denoising = True
    r.resolution_percentage = 100
    r.film_transparent = True
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA"
    r.image_settings.color_depth = "8"
    sc.view_settings.view_transform = "Standard"
    sc.view_settings.look = "None"
    sc.view_settings.exposure = 0.0
    sc.view_settings.gamma = 1.0

    return cam_ob, sun_ob, rim_ob


def configure_world(
    sc,
    bottom_color=(0.22, 0.52, 1.00),
    top_color=(0.80, 0.90, 1.00),
    bottom_strength=0.72,
    top_strength=0.58,
    glossy_color=(0.92, 0.95, 1.00),
    glossy_gain_main=0.45,
    glossy_gain_rim=0.12,
    glossy_floor=0.06,
) -> None:
    """Configure Catbird-3D-icon.blend's exact dual-ray world shader (diffuse Y-gradient + glossy lobes)."""
    w = sc.world or bpy.data.worlds.new("IconWorld")
    sc.world = w
    w.use_nodes = True
    nt = w.node_tree
    nt.nodes.clear()
    N, L = nt.nodes.new, nt.links.new

    tc = N("ShaderNodeTexCoord")
    sep = N("ShaderNodeSeparateXYZ")
    L(tc.outputs["Generated"], sep.inputs[0])

    # In Catbird-3D-icon.blend, +Y is UP on screen!
    up = N("ShaderNodeMapRange")
    up.interpolation_type = "SMOOTHSTEP"
    up.inputs["From Min"].default_value = -0.8
    up.inputs["From Max"].default_value = 0.8
    up.inputs["To Min"].default_value = 0.0
    up.inputs["To Max"].default_value = 1.0
    L(sep.outputs["Y"], up.inputs["Value"])

    sky_col = N("ShaderNodeMix")
    sky_col.data_type = "RGBA"
    sky_col.inputs[6].default_value = (*bottom_color, 1.0)
    sky_col.inputs[7].default_value = (*top_color, 1.0)
    L(up.outputs["Result"], sky_col.inputs["Factor"])

    sky_str = N("ShaderNodeMapRange")
    sky_str.inputs["From Min"].default_value = 0.0
    sky_str.inputs["From Max"].default_value = 1.0
    sky_str.inputs["To Min"].default_value = bottom_strength
    sky_str.inputs["To Max"].default_value = top_strength
    L(up.outputs["Result"], sky_str.inputs["Value"])

    def lobe(direction, lo, hi, gain):
        dot = N("ShaderNodeVectorMath")
        dot.operation = "DOT_PRODUCT"
        dot.inputs[1].default_value = Vector(direction).normalized()
        mr = N("ShaderNodeMapRange")
        mr.interpolation_type = "SMOOTHSTEP"
        mr.inputs["From Min"].default_value = lo
        mr.inputs["From Max"].default_value = hi
        mr.inputs["To Min"].default_value = 0.0
        mr.inputs["To Max"].default_value = gain
        L(tc.outputs["Generated"], dot.inputs[0])
        L(dot.outputs["Value"], mr.inputs["Value"])
        return mr.outputs["Result"]

    add_g = N("ShaderNodeMath")
    add_g.operation = "ADD"
    L(lobe((0.1506, 0.9034, 0.4015), 0.20, 0.95, glossy_gain_main), add_g.inputs[0])
    L(lobe((-0.7519, 0.1003, -0.6516), 0.55, 0.95, glossy_gain_rim), add_g.inputs[1])

    floor_g = N("ShaderNodeMath")
    floor_g.operation = "ADD"
    floor_g.inputs[1].default_value = glossy_floor
    L(add_g.outputs["Value"], floor_g.inputs[0])

    lp = N("ShaderNodeLightPath")

    bg_diff = N("ShaderNodeBackground")
    L(sky_col.outputs[2], bg_diff.inputs["Color"])
    L(sky_str.outputs["Result"], bg_diff.inputs["Strength"])

    bg_gloss = N("ShaderNodeBackground")
    bg_gloss.inputs["Color"].default_value = (*glossy_color, 1.0)
    L(floor_g.outputs["Value"], bg_gloss.inputs["Strength"])

    mix_dg = N("ShaderNodeMixShader")
    L(lp.outputs["Is Glossy Ray"], mix_dg.inputs["Fac"])
    L(bg_diff.outputs["Background"], mix_dg.inputs[1])
    L(bg_gloss.outputs["Background"], mix_dg.inputs[2])

    out = N("ShaderNodeOutputWorld")
    L(mix_dg.outputs["Shader"], out.inputs["Surface"])


def pose_bird_for_icon(
    rig: dict,
    extra_yaw_deg: float = 0.0,
    extra_pitch_deg: float = 0.0,
    extra_roll_deg: float = 0.0,
    scale_xyz: tuple[float, float, float] = (1.0, 1.0, 1.0),
    upper_lid_deg: float = 0.0,
    lower_lid_deg: float = 0.0,
    squint_deg: float = 0.0,
    beak_u_deg: float = 0.0,
    beak_l_deg: float = 0.0,
    glint_yaw_deg: float = 0.0,
    glint_pitch_deg: float = 0.0,
) -> None:
    """Place the v5 Catbird at the exact Catbird-3D-icon.blend pose, with optional subtle
    local expression/head deltas.
    """
    m_rt_to_icon_local = (
        Matrix.Translation((0.0, 0.0, ICON_Z_SHIFT_LOCAL))
        @ Matrix.Rotation(math.radians(90.0), 4, "Z")
        @ Matrix.Scale(ICON_SCALE_FROM_RT, 4)
    )
    m_rig_icon = (
        Matrix.Translation(ICON_RIG_LOC)
        @ ICON_RIG_QUAT.to_matrix().to_4x4()
        @ Matrix.Scale(ICON_RIG_SCALE, 4)
    )

    # Optional expressive head rotation & gentle squash/puff in bird's native RT coordinates
    m_expr = (
        Matrix.Rotation(math.radians(extra_yaw_deg), 4, "Z")
        @ Matrix.Rotation(math.radians(extra_pitch_deg), 4, "X")
        @ Matrix.Rotation(math.radians(extra_roll_deg), 4, "Y")
        @ Matrix.Diagonal((scale_xyz[0], scale_xyz[1], scale_xyz[2], 1.0))
    )

    catbird = rig["catbird"]
    catbird.matrix_world = m_rig_icon @ m_rt_to_icon_local @ m_expr

    for side in ("L", "R"):
        rig[f"lid_u_{side}"].rotation_euler = (math.radians(upper_lid_deg), 0.0, 0.0)
        rig[f"lid_l_{side}"].rotation_euler = (math.radians(-lower_lid_deg), 0.0, 0.0)
        rig[f"squint_{side}"].rotation_euler = (math.radians(-squint_deg), 0.0, 0.0)
        rig[f"gaze_{side}"].rotation_euler = (math.radians(glint_pitch_deg), math.radians(glint_yaw_deg), 0.0)

    rig["beak_u"].rotation_euler = (math.radians(beak_u_deg), 0.0, 0.0)
    rig["beak_l"].rotation_euler = (math.radians(beak_l_deg), 0.0, 0.0)


def write_appiconset_contents(dir_path: str, filename: str) -> None:
    os.makedirs(dir_path, exist_ok=True)
    contents = {
        "images": [
            {
                "filename": filename,
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            }
        ],
        "info": {
            "author": "xcode",
            "version": 1,
        },
    }
    with open(os.path.join(dir_path, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(contents, f, indent=2)
        f.write("\n")


def write_preview_imageset_contents(dir_path: str, filename: str) -> None:
    os.makedirs(dir_path, exist_ok=True)
    contents = {
        "images": [
            {
                "filename": filename,
                "idiom": "universal",
            }
        ],
        "info": {
            "author": "xcode",
            "version": 1,
        },
    }
    with open(os.path.join(dir_path, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(contents, f, indent=2)
        f.write("\n")


def render_rgba_array(sc, cam_ob, res: int, samples: int, cam_loc: Vector, ortho_scale: float) -> np.ndarray:
    cam_ob.location = cam_loc
    cam_ob.data.ortho_scale = ortho_scale
    sc.render.resolution_x = res
    sc.render.resolution_y = res
    sc.cycles.samples = samples
    with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
        tmp_path = tf.name
    try:
        sc.render.filepath = tmp_path
        bpy.ops.render.render(write_still=True)
        return load_png_float_srgb(tmp_path)
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)


# ---------------------------------------------------------------------------
# Icon Preset Definitions
# ---------------------------------------------------------------------------

ICON_STYLES = [
    {
        "key": "DefaultLight",
        "label": "Default (Light)",
        "appiconset": None,  # Handled by AppIcon.icon
        "preview_dir": "AppIconPreviewDefault.imageset",
        "preview_file": "AppIconPreviewDefault.png",
        "cam_loc": HERO_CAM_LOC,
        "ortho_scale": HERO_CAM_ORTHO_SCALE,
        "pose": {},
        "world": {
            "bottom_color": (0.22, 0.52, 1.00),
            "top_color": (0.80, 0.90, 1.00),
            "bottom_strength": 0.72,
            "top_strength": 0.58,
            "glossy_color": (0.92, 0.95, 1.00),
            "glossy_gain_main": 0.45,
            "glossy_gain_rim": 0.12,
            "glossy_floor": 0.06,
        },
        "sun": {"energy": 1.30, "color": (1.00, 0.95, 0.88), "angle": 42.0, "quat": ICON_SUN_QUAT},
        "rim": {"energy": 0.0},
        "eye_glow": ((0.10, 0.20, 0.42), 0.50),
        "bg_stops": [(0.0, "#00308C"), (0.70, "#5192FF"), (1.0, "#5192FF")],
        "bg_glow": (0.55, 0.88, 0.72, "#7EB4FF", 0.06),
        "bg_vignette": 0.04,
        "shadow": ("#001B54", 0.34, 28.0, (0, 14)),
    },
    {
        "key": "DefaultDark",
        "label": "Default (Dark)",
        "appiconset": None,
        "preview_dir": "AppIconPreviewDefault.imageset",
        "preview_file": "AppIconPreviewDefault-Dark.png",
        "cam_loc": HERO_CAM_LOC,
        "ortho_scale": HERO_CAM_ORTHO_SCALE,
        "pose": {},
        "world": {
            "bottom_color": (0.22, 0.42, 0.78),
            "top_color": (0.68, 0.76, 0.88),
            "bottom_strength": 0.56,
            "top_strength": 0.48,
            "glossy_color": (0.86, 0.90, 0.98),
            "glossy_gain_main": 0.44,
            "glossy_gain_rim": 0.16,
            "glossy_floor": 0.05,
        },
        "sun": {"energy": 1.25, "color": (0.98, 0.96, 0.94), "angle": 40.0, "quat": ICON_SUN_QUAT},
        "rim": {"energy": 0.18, "color": (0.60, 0.76, 1.00), "angle": 32.0},
        "eye_glow": ((0.10, 0.19, 0.38), 0.46),
        # Matches Apple iOS 26 Dark Liquid Glass backdrop (rich obsidian-charcoal with subtle depth)
        "bg_stops": [(0.0, "#23252A"), (0.55, "#191B1F"), (1.0, "#101216")],
        "bg_glow": (0.52, 0.25, 0.65, "#2C3546", 0.12),
        "bg_vignette": 0.12,
        "shadow": ("#000000", 0.50, 30.0, (0, 16)),
    },
    {
        "key": "CatbirdMidnight",
        "label": "Midnight",
        "appiconset": "CatbirdMidnight.appiconset",
        "appicon_file": "CatbirdMidnight-1024.png",
        "preview_dir": "AppIconPreviewMidnight.imageset",
        "preview_file": "AppIconPreviewMidnight.png",
        "cam_loc": HERO_CAM_LOC,
        "ortho_scale": HERO_CAM_ORTHO_SCALE,
        "pose": {},
        "world": {
            # Cool silvery-indigo moonlight sky + deep sapphire bounce so matte grey head glows subtly
            "bottom_color": (0.14, 0.28, 0.76),
            "top_color": (0.48, 0.62, 0.95),
            "bottom_strength": 0.60,
            "top_strength": 0.42,
            "glossy_color": (0.78, 0.88, 1.00),
            "glossy_gain_main": 0.52,
            "glossy_gain_rim": 0.24,
            "glossy_floor": 0.04,
        },
        # Crisp cool moonlit key from upper-right + silver-indigo rim light separating the cap from obsidian sky
        "sun": {
            "energy": 1.45,
            "color": (0.78, 0.88, 1.00),
            "angle": 28.0,
            "quat": Vector((0, 0, 1)).rotation_difference(Vector((0.62, 0.60, 0.50)).normalized()),
        },
        "rim": {
            "energy": 0.65,
            "color": (0.56, 0.74, 1.00),
            "angle": 24.0,
            "dir": (-0.65, 0.68, -0.34),
        },
        "eye_glow": ((0.11, 0.22, 0.62), 0.60),
        "bg_stops": [(0.0, "#050915"), (0.48, "#0E1A3B"), (0.85, "#1E3670"), (1.0, "#2B4A8E")],
        "bg_glow": (0.78, 0.16, 0.68, "#4A72C9", 0.18),
        "bg_vignette": 0.14,
        "shadow": ("#02040D", 0.52, 30.0, (0, 16)),
    },
    {
        "key": "CatbirdSunrise",
        "label": "Sunrise",
        "appiconset": "CatbirdSunrise.appiconset",
        "appicon_file": "CatbirdSunrise-1024.png",
        "preview_dir": "AppIconPreviewSunrise.imageset",
        "preview_file": "AppIconPreviewSunrise.png",
        "cam_loc": HERO_CAM_LOC,
        "ortho_scale": HERO_CAM_ORTHO_SCALE,
        "pose": {},
        "world": {
            # Warm golden-hour peach-amber bounce from below + crisp warm-ivory zenith
            "bottom_color": (1.00, 0.44, 0.22),
            "top_color": (1.00, 0.84, 0.72),
            "bottom_strength": 0.66,
            "top_strength": 0.52,
            "glossy_color": (1.00, 0.90, 0.78),
            "glossy_gain_main": 0.50,
            "glossy_gain_rim": 0.20,
            "glossy_floor": 0.06,
        },
        # Low-angle golden-hour sun + warm honey-coral rim
        "sun": {
            "energy": 1.48,
            "color": (1.00, 0.87, 0.66),
            "angle": 34.0,
            "quat": Vector((0, 0, 1)).rotation_difference(Vector((0.64, 0.44, 0.63)).normalized()),
        },
        "rim": {
            "energy": 0.42,
            "color": (1.00, 0.72, 0.46),
            "angle": 28.0,
            "dir": (-0.68, 0.52, -0.52),
        },
        "eye_glow": ((0.44, 0.18, 0.07), 0.54),
        # Catbird Sunrise brand palette (#C14200 -> #FF955E -> #FFB68C)
        "bg_stops": [(0.0, "#B83D1E"), (0.42, "#EB6E3D"), (0.78, "#FF9B64"), (1.0, "#FFC494")],
        "bg_glow": (0.74, 0.82, 0.72, "#FFE0B2", 0.22),
        "bg_vignette": 0.06,
        "shadow": ("#6E1F09", 0.36, 28.0, (0, 14)),
    },
    {
        "key": "CatbirdLavender",
        "label": "Lavender",
        "appiconset": "CatbirdLavender.appiconset",
        "appicon_file": "CatbirdLavender-1024.png",
        "preview_dir": "AppIconPreviewLavender.imageset",
        "preview_file": "AppIconPreviewLavender.png",
        "cam_loc": HERO_CAM_LOC,
        "ortho_scale": HERO_CAM_ORTHO_SCALE,
        "pose": {},
        "world": {
            # Soft twilight violet-blue sky bounce + airy pearl-lilac zenith
            "bottom_color": (0.48, 0.34, 0.96),
            "top_color": (0.90, 0.86, 1.00),
            "bottom_strength": 0.68,
            "top_strength": 0.58,
            "glossy_color": (0.95, 0.91, 1.00),
            "glossy_gain_main": 0.46,
            "glossy_gain_rim": 0.16,
            "glossy_floor": 0.06,
        },
        "sun": {
            "energy": 1.32,
            "color": (0.98, 0.94, 1.00),
            "angle": 42.0,
            "quat": ICON_SUN_QUAT,
        },
        "rim": {
            "energy": 0.28,
            "color": (0.82, 0.72, 1.00),
            "angle": 30.0,
            "dir": (-0.62, 0.60, -0.50),
        },
        "eye_glow": ((0.22, 0.15, 0.48), 0.52),
        # Catbird Lavender / Twilight brand palette (#5856D6 / #8553C5 -> #9B72CF -> #C5A8E5)
        "bg_stops": [(0.0, "#433199"), (0.45, "#7B5AC8"), (0.82, "#B392E3"), (1.0, "#CEB4F0")],
        "bg_glow": (0.68, 0.86, 0.75, "#E6D4FF", 0.16),
        "bg_vignette": 0.05,
        "shadow": ("#24165E", 0.36, 28.0, (0, 14)),
    },
    {
        "key": "CatbirdChirp",
        "label": "Chirp",
        "appiconset": "CatbirdChirp.appiconset",
        "appicon_file": "CatbirdChirp-1024.png",
        "preview_dir": "AppIconPreviewChirp.imageset",
        "preview_file": "AppIconPreviewChirp.png",
        # Heroic family scale, gently turned toward camera so both ◠ ◠ happy eyes & open beak shine cleanly
        "cam_loc": Vector((-0.02, 0.78, 20.0)),
        "ortho_scale": 7.90,
        "pose": {
            "extra_yaw_deg": -11.5,
            "extra_pitch_deg": -2.0,
            "extra_roll_deg": -3.5,
            "upper_lid_deg": 126.0,
            "lower_lid_deg": 0.0,
            "squint_deg": 86.0,
            "beak_u_deg": -5.5,
            "beak_l_deg": 16.5,
        },
        "chirp_cheek_smooth": True,
        "world": {
            # Signature joyful Catbird Blue lighting (matching Default with bright upbeat airiness)
            "bottom_color": (0.24, 0.56, 1.00),
            "top_color": (0.84, 0.92, 1.00),
            "bottom_strength": 0.74,
            "top_strength": 0.62,
            "glossy_color": (0.94, 0.97, 1.00),
            "glossy_gain_main": 0.48,
            "glossy_gain_rim": 0.14,
            "glossy_floor": 0.06,
        },
        "sun": {"energy": 1.34, "color": (1.00, 0.96, 0.90), "angle": 42.0, "quat": ICON_SUN_QUAT},
        "rim": {"energy": 0.0},
        "eye_glow": ((0.10, 0.20, 0.42), 0.50),
        # Signature Catbird Blue gradient
        "bg_stops": [(0.0, "#00308C"), (0.68, "#4B8EFF"), (1.0, "#62A1FF")],
        "bg_glow": (0.64, 0.85, 0.72, "#92C2FF", 0.10),
        "bg_vignette": 0.04,
        "shadow": ("#001B54", 0.34, 28.0, (0, 14)),
    },
    {
        "key": "CatbirdSleepy",
        "label": "Sleepy",
        "appiconset": "CatbirdSleepy.appiconset",
        "appicon_file": "CatbirdSleepy-1024.png",
        "preview_dir": "AppIconPreviewSleepy.imageset",
        "preview_file": "AppIconPreviewSleepy.png",
        "cam_loc": Vector((0.02, 0.80, 20.0)),
        "ortho_scale": 7.82,
        "pose": {
            "extra_yaw_deg": -2.0,
            "extra_pitch_deg": 5.0,
            "extra_roll_deg": 3.0,
            "scale_xyz": (1.025, 1.025, 0.965),
            "upper_lid_deg": 50.0,
            "lower_lid_deg": 0.0,
            "squint_deg": 0.0,
        },
        "world": {
            # Calm Dusk deep-slate with whisper of dusty-rose twilight bounce
            "bottom_color": (0.42, 0.38, 0.58),
            "top_color": (0.66, 0.72, 0.86),
            "bottom_strength": 0.62,
            "top_strength": 0.50,
            "glossy_color": (0.86, 0.88, 0.96),
            "glossy_gain_main": 0.38,
            "glossy_gain_rim": 0.14,
            "glossy_floor": 0.05,
        },
        "sun": {"energy": 1.12, "color": (0.96, 0.92, 0.90), "angle": 50.0, "quat": ICON_SUN_QUAT},
        "rim": {
            "energy": 0.25,
            "color": (0.72, 0.74, 0.92),
            "angle": 36.0,
            "dir": (-0.60, 0.58, -0.54),
        },
        "eye_glow": ((0.14, 0.17, 0.34), 0.44),
        # Calm Dusk deep-slate gradient with subtle dusty mauve horizon warmth
        "bg_stops": [(0.0, "#191F30"), (0.48, "#313B54"), (0.82, "#555F7B"), (1.0, "#6E6D86")],
        "bg_glow": (0.50, 0.88, 0.72, "#9C84A1", 0.14),
        "bg_vignette": 0.10,
        "shadow": ("#0B0F1A", 0.42, 28.0, (0, 14)),
    },
]


# ---------------------------------------------------------------------------
# Contact Sheet Generator (2x4 labeled iOS squircle showcase grid)
# ---------------------------------------------------------------------------

def squircle_mask(size: int, radius_frac: float = 0.225, power: float = 4.6) -> np.ndarray:
    """Smooth antialiased Apple-like continuous superellipse icon mask in [0, 1]."""
    coords = (np.arange(size, dtype=np.float32) + 0.5) / size * 2.0 - 1.0
    x = np.abs(coords)[None, :]
    y = np.abs(coords)[:, None]
    # Rounded superellipse SDF approximation
    r = radius_frac * 2.0
    qx = np.maximum(x - (1.0 - r), 0.0)
    qy = np.maximum(y - (1.0 - r), 0.0)
    dist = (qx**power + qy**power) ** (1.0 / power) - r
    aa = 2.5 / size
    return np.clip(0.5 - dist / aa, 0.0, 1.0)


# Tiny 5x7 crisp bitmap font for contact-sheet captions (zero PIL/freetype dependency!)
_FONT_5X7 = {
    "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
    "B": ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
    "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
    "D": ["11100", "10010", "10001", "10001", "10001", "10010", "11100"],
    "E": ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
    "F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
    "G": ["01110", "10001", "10000", "10111", "10001", "10001", "01110"],
    "H": ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
    "I": ["01110", "00100", "00100", "00100", "00100", "00100", "01110"],
    "K": ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
    "L": ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    "N": ["10001", "11001", "10101", "10011", "10001", "10001", "10001"],
    "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
    "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
    "R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
    "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
    "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
    "U": ["10001", "10001", "10001", "10001", "10001", "10001", "01110"],
    "V": ["10001", "10001", "10001", "10001", "10001", "01010", "00100"],
    "W": ["10001", "10001", "10001", "10101", "10101", "11011", "10001"],
    "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
    "(": ["00010", "00100", "01000", "01000", "01000", "00100", "00010"],
    ")": ["01000", "00100", "00010", "00010", "00010", "00100", "01000"],
    " ": ["00000", "00000", "00000", "00000", "00000", "00000", "00000"],
}


def draw_label(canvas: np.ndarray, text: str, cx: int, top_y: int, scale: int = 3, color=(0.14, 0.16, 0.20)) -> None:
    s = text.upper()
    char_w = 6 * scale
    total_w = len(s) * char_w - scale
    x0 = cx - total_w // 2
    col = np.array(color, dtype=np.float32)
    for idx, ch in enumerate(s):
        glyph = _FONT_5X7.get(ch, _FONT_5X7[" "])
        gx = x0 + idx * char_w
        for r, row in enumerate(glyph):
            for c, bit in enumerate(row):
                if bit == "1":
                    y1 = top_y + r * scale
                    x1 = gx + c * scale
                    canvas[y1 : y1 + scale, x1 : x1 + scale] = col


def build_contact_sheet(entries: list[tuple[str, np.ndarray]], out_path: str) -> None:
    """Render a clean 2x4 studio contact sheet with iOS squircle previews, soft shadows, and captions."""
    tile = 320
    pad_x = 56
    pad_y = 56
    label_h = 52
    cols = 4
    rows = int(math.ceil(len(entries) / cols))
    w = pad_x + cols * (tile + pad_x)
    h = pad_y + rows * (tile + label_h + pad_y)
    canvas = np.ones((h, w, 3), dtype=np.float32) * np.array([0.955, 0.960, 0.972], dtype=np.float32)

    mask = squircle_mask(tile)
    sh_pad = 24
    sh_base = np.zeros((tile + 2 * sh_pad, tile + 2 * sh_pad), dtype=np.float32)
    sh_base[sh_pad : sh_pad + tile, sh_pad : sh_pad + tile] = mask
    sh_blur = gaussian_blur_2d(sh_base, 11.0) * 0.18

    for idx, (label, img_srgb) in enumerate(entries):
        r = idx // cols
        c = idx % cols
        x0 = pad_x + c * (tile + pad_x)
        y0 = pad_y + r * (tile + label_h + pad_y)

        # Soft elevation shadow
        sx0, sy0 = x0 - sh_pad, y0 - sh_pad + 8
        sy1, sx1 = sy0 + sh_blur.shape[0], sx0 + sh_blur.shape[1]
        canvas[sy0:sy1, sx0:sx1] *= 1.0 - sh_blur[:, :, None]

        # Downsample tile cleanly if needed
        if img_srgb.shape[0] != tile or img_srgb.shape[1] != tile:
            tile_img = resample_lanczos_srgb(img_srgb[:, :, :3], tile, tile)
        else:
            tile_img = img_srgb[:, :, :3]

        m3 = mask[:, :, None]
        canvas[y0 : y0 + tile, x0 : x0 + tile] = (
            tile_img * m3 + canvas[y0 : y0 + tile, x0 : x0 + tile] * (1.0 - m3)
        )
        draw_label(canvas, label, cx=x0 + tile // 2, top_y=y0 + tile + 18, scale=3)

    arr_u8 = np.clip(np.round(canvas * 255.0), 0, 255).astype(np.uint8)
    write_png_u8(out_path, arr_u8)
    print(f"WROTE CONTACT SHEET: {out_path} ({w}x{h})")


# ---------------------------------------------------------------------------
# Main Pipeline
# ---------------------------------------------------------------------------

def parse_args() -> argparse.Namespace:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    repo_root = os.path.normpath(os.path.join(SCRIPT_DIR, "..", ".."))
    parser = argparse.ArgumentParser(description="Render Catbird 3D App Icons & previews.")
    parser.add_argument("--source", default=build_rig.DEFAULT_SOURCE_BLEND, help="Read-only Catbird-realtime.blend")
    parser.add_argument("--repo-root", default=repo_root, help="Catbird repo root")
    parser.add_argument("--samples", type=int, default=192, help="Cycles samples for 1024px icons")
    parser.add_argument("--hero-samples", type=int, default=256, help="Cycles samples for 2048px AppIcon.icon asset")
    parser.add_argument("--contact-sheet", default=None, help="Optional path to save 8-tile icon contact sheet PNG")
    parser.add_argument("--only", nargs="*", default=None, help="Optional subset of keys to render (e.g. Hero2048 CatbirdChirp)")
    return parser.parse_args(argv)


def main() -> None:
    args = parse_args()
    only = set(args.only) if args.only else None

    rig = build_rig.build_rig_scene(source_blend=args.source, optimize=False)
    mat_handles = polish_icon_materials(rig)

    sc = bpy.context.scene
    cam_ob, sun_ob, rim_ob = setup_base_cycles_scene(sc)

    resources_dir = os.path.join(args.repo_root, "Catbird", "Resources")
    xcassets_dir = os.path.join(resources_dir, "Assets.xcassets")

    # 1. Refresh `AppIcon.icon/Assets/Catbird-3D-icon-transparent-2048.png`
    if only is None or "Hero2048" in only:
        hero_path = os.path.join(resources_dir, "AppIcon.icon", "Assets", "Catbird-3D-icon-transparent-2048.png")
        configure_world(sc)
        sun_ob.data.energy = 1.30
        sun_ob.data.color = (1.00, 0.95, 0.88)
        sun_ob.data.angle = math.radians(42.0)
        sun_ob.rotation_quaternion = ICON_SUN_QUAT.copy()
        rim_ob.data.energy = 0.0
        mat_handles["eye_bsdf"].inputs["Emission Color"].default_value = (0.10, 0.20, 0.42, 1.0)
        mat_handles["eye_glow_mult"].inputs[1].default_value = 0.50 / 0.21
        pose_bird_for_icon(rig)
        rgba_2048 = render_rgba_array(
            sc,
            cam_ob,
            res=2048,
            samples=args.hero_samples,
            cam_loc=Vector((0.0, 0.0, 20.0)),
            ortho_scale=10.8,
        )
        arr_u8 = np.clip(np.round(rgba_2048 * 255.0), 0, 255).astype(np.uint8)
        write_png_u8(hero_path, arr_u8)
        nz = np.argwhere(rgba_2048[:, :, 3] > 0.04)
        y0, x0 = nz.min(axis=0)
        y1, x1 = nz.max(axis=0)
        print(f"WROTE HERO 2048 RGBA: {hero_path} alpha_bbox=({x0},{y0})-({x1},{y1}) w={x1-x0+1} h={y1-y0+1}")

    # 2. Render full-bleed 1024x1024 RGB icons & 360x360 RGB previews
    rendered_1024: dict[str, np.ndarray] = {}

    for spec in ICON_STYLES:
        key = spec["key"]
        if only is not None and key not in only:
            continue

        configure_world(sc, **spec["world"])

        sun_cfg = spec["sun"]
        sun_ob.data.energy = sun_cfg["energy"]
        sun_ob.data.color = sun_cfg["color"]
        sun_ob.data.angle = math.radians(sun_cfg["angle"])
        sun_ob.rotation_quaternion = sun_cfg["quat"].copy()

        rim_cfg = spec["rim"]
        rim_ob.data.energy = rim_cfg.get("energy", 0.0)
        if rim_ob.data.energy > 0.0:
            rim_ob.data.color = rim_cfg.get("color", (0.7, 0.85, 1.0))
            rim_ob.data.angle = math.radians(rim_cfg.get("angle", 28.0))
            if "dir" in rim_cfg:
                rim_ob.rotation_quaternion = Vector((0, 0, 1)).rotation_difference(
                    Vector(rim_cfg["dir"]).normalized()
                )

        eye_col, eye_str = spec["eye_glow"]
        mat_handles["eye_bsdf"].inputs["Emission Color"].default_value = (*eye_col, 1.0)
        mat_handles["eye_glow_mult"].inputs[1].default_value = eye_str / 0.21

        pose_bird_for_icon(rig, **spec["pose"])

        # For the close-up open-beak Chirp icon, seal the subdivided Head mouth corner seamlessly
        # and blend LidUpper cheek normals 100% into Head curvature so zero dome shadow shows!
        restore_lids = []
        if spec.get("chirp_cheek_smooth"):
            import bmesh
            from mathutils.bvhtree import BVHTree

            bm_h = bmesh.new()
            bm_h.from_mesh(rig["head"].data)
            bvh_h = BVHTree.FromBMesh(bm_h)
            for side in ("L", "R"):
                lid = rig[f"lid_u_{side}"]
                sock = rig[f"socket_{side}"]
                m_sock = Matrix.Translation(sock.location) @ sock.rotation_quaternion.to_matrix().to_4x4()
                m_sock_3 = m_sock.to_3x3()
                rot_pose = Matrix.Rotation(math.radians(126.0), 3, "X")
                m_to_local_n = (m_sock_3 @ rot_pose).inverted()
                orig_norms = [tuple(l.normal) for l in lid.data.loops]
                restore_lids.append((lid, orig_norms))
                new_norms = []
                for poly in lid.data.polygons:
                    for li in poly.loop_indices:
                        v_local = lid.data.vertices[lid.data.loops[li].vertex_index].co
                        p_world = m_sock @ (rot_pose @ v_local)
                        _, n_head_w, _, _ = bvh_h.find_nearest(p_world)
                        new_norms.append((m_to_local_n @ n_head_w.normalized()).normalized())
                lid.data.normals_split_custom_set(new_norms)
                lid.data.update()
            bm_h.free()
            rig["beak_throat"].scale = (1.06, 1.0, 0.92)
        else:
            rig["beak_throat"].scale = (1.0, 1.0, 1.0)

        fg_rgba = render_rgba_array(
            sc,
            cam_ob,
            res=1024,
            samples=args.samples,
            cam_loc=spec["cam_loc"],
            ortho_scale=spec["ortho_scale"],
        )

        if restore_lids:
            for lid, orig_norms in restore_lids:
                lid.data.normals_split_custom_set(orig_norms)
                lid.data.update()
            rig["beak_throat"].scale = (1.0, 1.0, 1.0)
        bg_rgb = make_gradient_bg(
            1024,
            1024,
            stops=spec["bg_stops"],
            radial_glow=spec["bg_glow"],
            vignette_strength=spec["bg_vignette"],
        )
        sh_hex, sh_op, sh_sig, sh_off = spec["shadow"]
        comp_1024 = composite_bird_on_bg(
            fg_rgba,
            bg_rgb,
            shadow_hex=sh_hex,
            shadow_opacity=sh_op,
            shadow_sigma=sh_sig,
            shadow_offset=sh_off,
        )
        rendered_1024[key] = comp_1024

        # Write 1024x1024 opaque RGB .appiconset if alternate icon
        if spec["appiconset"]:
            appicon_dir = os.path.join(xcassets_dir, spec["appiconset"])
            appicon_path = os.path.join(appicon_dir, spec["appicon_file"])
            arr_1024_u8 = np.clip(np.round(comp_1024 * 255.0), 0, 255).astype(np.uint8)
            write_png_u8(appicon_path, arr_1024_u8)
            write_appiconset_contents(appicon_dir, spec["appicon_file"])
            print(f"WROTE APPICON 1024 RGB: {appicon_path}")

        # Write 360x360 opaque RGB preview .imageset
        preview_dir = os.path.join(xcassets_dir, spec["preview_dir"])
        preview_path = os.path.join(preview_dir, spec["preview_file"])
        comp_360 = resample_lanczos_srgb(comp_1024, 360, 360)
        arr_360_u8 = np.clip(np.round(comp_360 * 255.0), 0, 255).astype(np.uint8)
        write_png_u8(preview_path, arr_360_u8)
        if spec["preview_dir"] != "AppIconPreviewDefault.imageset":
            write_preview_imageset_contents(preview_dir, spec["preview_file"])
        print(f"WROTE PREVIEW 360 RGB : {preview_path}")

    # 3. Optional studio contact sheet (loads any unrendered tiles from disk so `--only` refreshes cleanly!)
    if args.contact_sheet:
        sheet_entries: list[tuple[str, np.ndarray]] = []
        disk_fallbacks = {
            "DefaultLight": os.path.join(xcassets_dir, "AppIconPreviewDefault.imageset", "AppIconPreviewDefault.png"),
            "DefaultDark": os.path.join(xcassets_dir, "AppIconPreviewDefault.imageset", "AppIconPreviewDefault-Dark.png"),
            "CatbirdMidnight": os.path.join(xcassets_dir, "CatbirdMidnight.appiconset", "CatbirdMidnight-1024.png"),
            "CatbirdSunrise": os.path.join(xcassets_dir, "CatbirdSunrise.appiconset", "CatbirdSunrise-1024.png"),
            "CatbirdLavender": os.path.join(xcassets_dir, "CatbirdLavender.appiconset", "CatbirdLavender-1024.png"),
            "CatbirdChirp": os.path.join(xcassets_dir, "CatbirdChirp.appiconset", "CatbirdChirp-1024.png"),
            "CatbirdSleepy": os.path.join(xcassets_dir, "CatbirdSleepy.appiconset", "CatbirdSleepy-1024.png"),
        }
        classic_path = os.path.join(xcassets_dir, "CatbirdClassic.appiconset", "CatbirdClassic-1024.png")
        for key, label in (
            ("DefaultLight", "Default Light"),
            ("DefaultDark", "Default Dark"),
            ("Classic", "Classic"),
            ("CatbirdMidnight", "Midnight"),
            ("CatbirdSunrise", "Sunrise"),
            ("CatbirdLavender", "Lavender"),
            ("CatbirdChirp", "Chirp"),
            ("CatbirdSleepy", "Sleepy"),
        ):
            if key == "Classic" and os.path.exists(classic_path):
                cl = load_png_float_srgb(classic_path)
                white = np.ones((cl.shape[0], cl.shape[1], 3), dtype=np.float32)
                cl_rgb = composite_bird_on_bg(cl, white, shadow_opacity=0.0, shadow_sigma=0.0)
                sheet_entries.append((label, cl_rgb))
            elif key in rendered_1024:
                sheet_entries.append((label, rendered_1024[key]))
            elif key in disk_fallbacks and os.path.exists(disk_fallbacks[key]):
                sheet_entries.append((label, load_png_float_srgb(disk_fallbacks[key])[:, :, :3]))
        if sheet_entries:
            build_contact_sheet(sheet_entries, args.contact_sheet)


if __name__ == "__main__":
    main()
