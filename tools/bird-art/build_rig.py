"""
Catbird 3D Mascot v5 Rig Generator & Clean USDZ Exporter (Blender 5.x).

Builds the production articulated 3D Catbird rig from the read-only reference
`Catbird-realtime.blend` and exports a lean, RealityKit-ready USDZ (~934 KB):
  - Exact 21-prim hierarchy under `/Root/Catbird` (pure pivoted Xforms; no UsdSkel)
  - 8 materials: CatbirdHead, CatbirdEye, CatbirdGlint, CatbirdBeak,
    CatbirdMouth, CatbirdTongue, CatbirdLid, CatbirdLidRim
  - Concentric eye stack (z-fight-free on 32-bit/24-bit depth):
      Eye (40.82mm) -> Glints (+0.28mm) -> LidLower (+0.54mm)
      -> LidUpper (+0.78mm) -> SquintArc (+0.98mm)
  - Latitude-ramped Head-BVH custom split normals baked into LidUpper/LidLower
    so sleepy half-lids and closed/happy cheeks melt seamlessly into matte Head
  - Sculpted beveled split beak (BeakUpper, BeakLower, BeakThroat) preserving
    exact rest-pose silhouette and dark glossy shading

Usage:
  /opt/homebrew/bin/blender --background --python tools/bird-art/build_rig.py -- \\
      --output Catbird/Resources/Models/Catbird.usdz
"""

from __future__ import annotations

import argparse
import math
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib
from collections import defaultdict

import bmesh
import bpy
import numpy as np
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

DEFAULT_SOURCE_BLEND = (
    "/Users/joshlacalamito/Documents/Codex/2026-09-08/"
    "i-think-i-have-the-blender/outputs/Catbird-3D-model/Catbird-realtime.blend"
)

# Linear-space material constants locked with BirdSpinnerLighting.swift & v5 look-dev.
HEAD_GREY_LIN = (0.5972, 0.5972, 0.5972, 1.0)
LID_RIM_LIN = (0.052, 0.056, 0.064, 1.0)
MOUTH_DARK_LIN = (0.046, 0.023, 0.032, 1.0)
TONGUE_DARK_LIN = (0.072, 0.036, 0.048, 1.0)

EXPECTED_PRIMS = {
    "Root",
    "Catbird",
    "Head",
    "EyeL",
    "EyeR",
    "EyeSocketL",
    "LidUpperL",
    "LidLowerL",
    "SquintArcL",
    "EyeLGaze",
    "EyeLGlint",
    "EyeLGlint2",
    "EyeSocketR",
    "LidUpperR",
    "LidLowerR",
    "SquintArcR",
    "EyeRGaze",
    "EyeRGlint",
    "EyeRGlint2",
    "Beak",
    "BeakUpper",
    "BeakLower",
    "BeakThroat",
}

EXPECTED_MATERIALS = {
    "CatbirdHead",
    "CatbirdEye",
    "CatbirdGlint",
    "CatbirdBeak",
    "CatbirdMouth",
    "CatbirdTongue",
    "CatbirdLid",
    "CatbirdLidRim",
}


def make_mat(name: str, rgba: tuple[float, float, float, float], rough: float = 1.0, spec: float = 0.0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = rgba
    bsdf.inputs["Roughness"].default_value = rough
    bsdf.inputs["Specular IOR Level"].default_value = spec
    return mat


def compute_eye_frame(eye_obj, head_bvh: BVHTree, side_sign: float, cant_deg: float = 12.5):
    """Right-handed local frame at eye sphere center:
      +Z = e_out   (outward center of exposed eye dome)
      +Y = e_up    (upward tangent to head)
      +X = e_hinge = e_up x e_out (+angle around +X sweeps upper lid DOWN)
    """
    verts = np.array([v.co[:] for v in eye_obj.data.vertices])
    center = Vector((verts.min(axis=0) + verts.max(axis=0)) / 2.0)
    radius = float(np.linalg.norm(verts - np.array(center), axis=1).mean())
    out_dirs = []
    for v in verts:
        p = Vector(v)
        loc, norm, _, _ = head_bvh.find_nearest(p)
        if (p - loc).dot(norm) > 0:
            out_dirs.append((p - center).normalized())
    e_out = sum(out_dirs, Vector((0, 0, 0))).normalized()
    world_up = Vector((0, 0, 1))
    e_up = (world_up - e_out * world_up.dot(e_out)).normalized()
    e_hinge = e_up.cross(e_out).normalized()

    toward_beak = Vector((-side_sign, -0.5, 0.0)).normalized()
    cant = math.radians(cant_deg) * (1.0 if e_hinge.dot(toward_beak) > 0 else -1.0)
    rot_cant = Matrix.Rotation(cant, 3, e_out)
    e_hinge = (rot_cant @ e_hinge).normalized()
    e_up = e_out.cross(e_hinge).normalized()
    if e_hinge.cross(e_up).dot(e_out) < 0:
        e_up = -e_up

    rot_mat = Matrix(
        (
            (e_hinge.x, e_up.x, e_out.x),
            (e_hinge.y, e_up.y, e_out.y),
            (e_hinge.z, e_up.z, e_out.z),
        )
    )
    return center, radius, rot_mat


def lune_pt(r: float, alpha: float, beta: float) -> Vector:
    cb = math.cos(beta)
    return Vector((r * math.sin(beta), r * cb * math.sin(alpha), r * cb * math.cos(alpha)))


def pull_glints_inward(glint_ob, r_target: float) -> None:
    """Pull glint vertices concentrically closer to Eye surface (+0.28mm lift)."""
    for v in glint_ob.data.vertices:
        if v.co.length > 1e-6:
            v.co = v.co.normalized() * r_target
    glint_ob.data.update()


def rebuild_glint_lowpoly(ob, r_eye: float = 0.040818, lift: float = 0.000280, seg: int = 28, rings: int = 2) -> None:
    """Replace a 769-vert glint disc with a 57-vert exact concentric spherical patch."""
    verts = np.array([v.co[:] for v in ob.data.vertices])
    r_target = r_eye + lift
    center_dir = Vector(verts.mean(axis=0)).normalized()
    pts = [Vector(v) for v in verts]

    e1 = Vector((1, 0, 0))
    if abs(e1.dot(center_dir)) > 0.9:
        e1 = Vector((0, 1, 0))
    e_u = (e1 - center_dir * e1.dot(center_dir)).normalized()
    e_v = center_dir.cross(e_u).normalized()

    uvs = np.array(
        [
            [
                (p - center_dir * p.dot(center_dir)).dot(e_u),
                (p - center_dir * p.dot(center_dir)).dot(e_v),
            ]
            for p in pts
        ]
    )
    cov = np.cov(uvs.T)
    _, eigvecs = np.linalg.eigh(cov)
    ax1 = (e_u * eigvecs[0, 1] + e_v * eigvecs[1, 1]).normalized()
    ax2 = (e_u * eigvecs[0, 0] + e_v * eigvecs[1, 0]).normalized()
    proj1 = np.array([(p - center_dir * p.dot(center_dir)).dot(ax1) for p in pts])
    proj2 = np.array([(p - center_dir * p.dot(center_dir)).dot(ax2) for p in pts])
    r1 = float(np.abs(proj1).max())
    r2 = float(np.abs(proj2).max())

    bm = bmesh.new()
    v_c = bm.verts.new(center_dir * r_target)
    prev = [v_c]
    for kk in range(1, rings + 1):
        f = kk / rings
        cur = []
        for i in range(seg):
            a = 2.0 * math.pi * i / seg
            p = (
                center_dir * r_eye
                + ax1 * (r1 * f * math.cos(a))
                + ax2 * (r2 * f * math.sin(a))
            ).normalized() * r_target
            cur.append(bm.verts.new(p))
        for i in range(seg):
            j = (i + 1) % seg
            face = bm.faces.new(
                (prev[0], cur[i], cur[j]) if kk == 1 else (prev[i], cur[i], cur[j], prev[j])
            )
            face.smooth = True
        prev = cur

    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bm.faces.ensure_lookup_table()
    if bm.faces[0].normal.dot(center_dir) < 0:
        bmesh.ops.reverse_faces(bm, faces=bm.faces[:])

    mat = ob.data.materials[0]
    new_me = bpy.data.meshes.new(ob.name + "_opt")
    bm.to_mesh(new_me)
    bm.free()
    new_me.materials.append(mat)
    ob.data = new_me


def apply_head_matched_lid_normals(
    me, is_upper: bool, ref_pose_deg: float, m_sock: Matrix, head_bvh: BVHTree, head_blend: float = 0.88
) -> None:
    """Bake Head-surface-matched custom loop normals directly onto the lid mesh.

    For LidUpper, ramps the per-vertex reference pose angle smoothly along rest
    latitude alpha_rest:
      - Front sleepy-visible band (63..78 deg) -> 56 deg (forehead match)
      - Smooth cubic ramp across 78..114 deg -> 124 deg (blink/happy cheek match)
    """
    m_sock_3 = m_sock.to_3x3()

    def smoothstep(lo: float, hi: float, x: float) -> float:
        t = max(0.0, min(1.0, (x - lo) / (hi - lo)))
        return t * t * (3.0 - 2.0 * t)

    custom_normals = []
    for poly in me.polygons:
        is_rim_or_inner = poly.material_index == 1
        for li in poly.loop_indices:
            vi = me.loops[li].vertex_index
            v_local = me.vertices[vi].co
            radial = v_local.normalized()
            if is_rim_or_inner:
                custom_normals.append(radial)
            else:
                if is_upper:
                    a_deg = math.degrees(math.atan2(radial.y, radial.z))
                    if a_deg < 0.0:
                        a_deg += 360.0
                    w_hi = smoothstep(78.0, 114.0, a_deg)
                    rot_deg = 56.0 + (124.0 - 56.0) * w_hi
                else:
                    rot_deg = -ref_pose_deg

                rot_pose = Matrix.Rotation(math.radians(rot_deg), 3, "X")
                m_to_world_n = m_sock_3 @ rot_pose
                m_to_local_n = m_to_world_n.inverted()

                p_world = m_sock @ (rot_pose @ v_local)
                _, n_head_w, _, _ = head_bvh.find_nearest(p_world)
                n_sph_w = (m_to_world_n @ radial).normalized()
                n_blend_w = (
                    n_head_w.normalized() * head_blend + n_sph_w * (1.0 - head_blend)
                ).normalized()
                n_rest = (m_to_local_n @ n_blend_w).normalized()
                custom_normals.append(n_rest)

    me.normals_split_custom_set(custom_normals)
    me.update()


def build_lune_eyelid(
    name: str,
    r_outer: float,
    r_inner: float,
    is_upper: bool,
    mat_grey,
    mat_rim,
    alpha_start_deg: float = 63.0,
    alpha_span_deg: float = 134.0,
    beta_half_deg: float = 68.0,
    arch_deg: float = 6.0,
    rim_lip_deg: float = 1.65,
    rim_taper_beta_deg: float = 44.0,
    ref_pose_deg: float = 116.0,
    m_sock: Matrix | None = None,
    head_bvh: BVHTree | None = None,
    head_blend: float = 0.88,
    u_seg: int = 36,
    v_seg: int = 16,
):
    """Pole-free spherical lune eyelid with tapered painterly blink lip and Head-matched normals."""
    bm = bmesh.new()

    def edge_alpha(beta: float) -> float:
        t = beta / math.radians(beta_half_deg)
        bell = math.cos(min(abs(t), 1.0) * math.pi * 0.5) ** 1.4
        if is_upper:
            return math.radians(alpha_start_deg + arch_deg * (1.0 - bell))
        return math.radians(-alpha_start_deg - arch_deg * (1.0 - bell))

    def local_rim_width_rad(beta: float) -> float:
        if not is_upper or rim_lip_deg <= 0.0:
            return 0.0
        u = abs(beta) / math.radians(rim_taper_beta_deg)
        if u >= 1.0:
            return 0.0
        taper = math.cos(u * math.pi * 0.5) ** 1.15
        return math.radians(rim_lip_deg * taper)

    betas = np.linspace(-math.radians(beta_half_deg), math.radians(beta_half_deg), u_seg + 1)
    span_rad = math.radians(alpha_span_deg)
    tail_fracs = np.linspace(0.03, 1.0, v_seg - 1).tolist()

    outer_grid = []
    inner_grid = []
    lip_mid = []

    row0_o, row0_i = [], []
    row1_o, row1_i = [], []
    for beta in betas:
        a0 = edge_alpha(beta)
        rw = local_rim_width_rad(beta)
        step_r = max(rw, math.radians(0.18))
        a1 = a0 + step_r if is_upper else a0 - step_r
        row0_o.append(bm.verts.new(lune_pt(r_outer, a0, beta)))
        row0_i.append(bm.verts.new(lune_pt(r_inner, a0, beta)))
        row1_o.append(bm.verts.new(lune_pt(r_outer, a1, beta)))
        row1_i.append(bm.verts.new(lune_pt(r_inner, a1, beta)))
    outer_grid.extend([row0_o, row1_o])
    inner_grid.extend([row0_i, row1_i])

    for f in tail_fracs[1:]:
        ro_row, ri_row = [], []
        for beta in betas:
            a0 = edge_alpha(beta)
            a = a0 + f * span_rad if is_upper else a0 - f * span_rad
            ro_row.append(bm.verts.new(lune_pt(r_outer, a, beta)))
            ri_row.append(bm.verts.new(lune_pt(r_inner, a, beta)))
        outer_grid.append(ro_row)
        inner_grid.append(ri_row)

    nv = len(outer_grid)
    lip_protrude = math.radians(0.32)
    r_mid = 0.5 * (r_outer + r_inner)
    for beta in betas:
        a0 = edge_alpha(beta)
        a_lip = a0 - lip_protrude if is_upper else a0 + lip_protrude
        lip_mid.append(bm.verts.new(lune_pt(r_mid, a_lip, beta)))

    for j in range(nv - 1):
        for i in range(u_seg):
            beta_mid = 0.5 * (betas[i] + betas[i + 1])
            in_rim = is_upper and j == 0 and abs(beta_mid) < math.radians(rim_taper_beta_deg)
            a, b = outer_grid[j][i], outer_grid[j][i + 1]
            c, d = outer_grid[j + 1][i + 1], outer_grid[j + 1][i]
            face = bm.faces.new((a, d, c, b) if is_upper else (a, b, c, d))
            face.material_index = 1 if in_rim else 0
            face.smooth = True

    for j in range(nv - 1):
        for i in range(u_seg):
            a, b = inner_grid[j][i], inner_grid[j][i + 1]
            c, d = inner_grid[j + 1][i + 1], inner_grid[j + 1][i]
            face = bm.faces.new((a, b, c, d) if is_upper else (a, d, c, b))
            face.material_index = 0
            face.smooth = True

    for i in range(u_seg):
        beta_mid = 0.5 * (betas[i] + betas[i + 1])
        lip_mat = 1 if (is_upper and abs(beta_mid) < math.radians(rim_taper_beta_deg)) else 0
        o0, o1 = outer_grid[0][i], outer_grid[0][i + 1]
        m0, m1 = lip_mid[i], lip_mid[i + 1]
        n0, n1 = inner_grid[0][i], inner_grid[0][i + 1]
        f1 = bm.faces.new((o0, o1, m1, m0) if is_upper else (o0, m0, m1, o1))
        f2 = bm.faces.new((m0, m1, n1, n0) if is_upper else (m0, n0, n1, m1))
        f1.material_index = lip_mat
        f2.material_index = lip_mat
        f1.smooth = True
        f2.smooth = True

    for i in range(u_seg):
        o0, o1 = outer_grid[-1][i], outer_grid[-1][i + 1]
        n0, n1 = inner_grid[-1][i], inner_grid[-1][i + 1]
        face = bm.faces.new((o0, n0, n1, o1) if is_upper else (o0, o1, n1, n0))
        face.material_index = 0
        face.smooth = True

    for side_i in (0, u_seg):
        for j in range(nv - 1):
            o0, o1 = outer_grid[j][side_i], outer_grid[j + 1][side_i]
            n0, n1 = inner_grid[j][side_i], inner_grid[j + 1][side_i]
            flip = (side_i == 0) ^ is_upper
            face = bm.faces.new((o0, o1, n1, n0) if flip else (o0, n0, n1, o1))
            face.material_index = 0
            face.smooth = True

    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    # Pre-triangulate BEFORE baking custom split normals so Blender 5.2.3's USD exporter
    # never re-indexes/scrambles custom loop normals during export!
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    me.materials.append(mat_grey)
    me.materials.append(mat_rim)

    if m_sock is not None and head_bvh is not None:
        apply_head_matched_lid_normals(
            me,
            is_upper=is_upper,
            ref_pose_deg=ref_pose_deg,
            m_sock=m_sock,
            head_bvh=head_bvh,
            head_blend=head_blend,
        )
    return bpy.data.objects.new(name, me)


def build_squint_arc(
    name: str,
    r_arc: float,
    mat_rim,
    side_sign: float = 1.0,
    rest_alpha_offset_deg: float = -86.0,
    beta_half_deg: float = 37.0,
    peak_alpha_deg: float = 3.5,
    corner_alpha_deg: float = -14.0,
    half_thick_center_deg: float = 3.8,
    half_thick_tip_deg: float = 0.85,
    counter_cant_deg: float = 7.5,
    n_seg: int = 30,
    n_cap: int = 6,
):
    """Painterly sculpted smiling crescent (◠ ◠) with calligraphic taper and rounded caps."""
    bm = bmesh.new()

    def center_curve(u: float) -> tuple[float, float]:
        beta = u * math.radians(beta_half_deg)
        arch = math.cos(u * math.pi * 0.5) ** 1.30
        tilt = math.radians(counter_cant_deg) * u * (1.0 if side_sign > 0 else -1.0) * 0.65
        alpha_posed = corner_alpha_deg + (peak_alpha_deg - corner_alpha_deg) * arch + math.degrees(tilt)
        alpha = math.radians(alpha_posed + rest_alpha_offset_deg)
        return alpha, beta

    def half_width(u: float) -> float:
        w = half_thick_tip_deg + (half_thick_center_deg - half_thick_tip_deg) * (
            math.cos(u * math.pi * 0.5) ** 1.15
        )
        return math.radians(w)

    us = np.linspace(-1.0, 1.0, n_seg + 1)
    top_pts, mid_pts, bot_pts = [], [], []
    r_edge = r_arc
    r_center = r_arc + 0.00014

    for u in us:
        a, b = center_curve(u)
        du = 1e-4
        a1, b1 = center_curve(max(-1.0, u - du))
        a2, b2 = center_curve(min(1.0, u + du))
        tb, ta = (b2 - b1), (a2 - a1)
        tl = math.hypot(tb, ta)
        nb, na = -ta / tl, tb / tl
        if na < 0:
            nb, na = -nb, -na
        hw = half_width(u)
        top_pts.append((a + na * hw, b + nb * hw))
        bot_pts.append((a - na * hw, b - nb * hw))
        mid_pts.append((a, b))

    v_top = [bm.verts.new(lune_pt(r_edge, a, b)) for a, b in top_pts]
    v_mid = [bm.verts.new(lune_pt(r_center, a, b)) for a, b in mid_pts]
    v_bot = [bm.verts.new(lune_pt(r_edge, a, b)) for a, b in bot_pts]

    for i in range(n_seg):
        f1 = bm.faces.new((v_bot[i], v_bot[i + 1], v_mid[i + 1], v_mid[i]))
        f2 = bm.faces.new((v_mid[i], v_mid[i + 1], v_top[i + 1], v_top[i]))
        f1.smooth = True
        f2.smooth = True

    for is_right in (False, True):
        idx = n_seg if is_right else 0
        a0, b0 = mid_pts[idx]
        at, bt = top_pts[idx]
        na, nb = at - a0, bt - b0
        ta_o = (mid_pts[-1][0] - mid_pts[-2][0]) if is_right else (mid_pts[0][0] - mid_pts[1][0])
        tb_o = (mid_pts[-1][1] - mid_pts[-2][1]) if is_right else (mid_pts[0][1] - mid_pts[1][1])
        tl = math.hypot(ta_o, tb_o)
        hw = math.hypot(na, nb)
        ta_o, tb_o = ta_o / tl * hw, tb_o / tl * hw

        cap_ring = [v_top[idx]]
        for k in range(1, n_cap):
            ang = math.pi * k / n_cap
            ca = a0 + na * math.cos(ang) + ta_o * math.sin(ang)
            cb = b0 + nb * math.cos(ang) + tb_o * math.sin(ang)
            cap_ring.append(bm.verts.new(lune_pt(r_edge, ca, cb)))
        cap_ring.append(v_bot[idx])
        for p, q in zip(cap_ring, cap_ring[1:]):
            face = bm.faces.new((v_mid[idx], p, q) if is_right else (v_mid[idx], q, p))
            face.smooth = True

    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bm.faces.ensure_lookup_table()
    if bm.faces[0].normal.dot(bm.faces[0].calc_center_median()) < 0:
        bmesh.ops.reverse_faces(bm, faces=bm.faces[:])

    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    me.materials.append(mat_rim)
    return bpy.data.objects.new(name, me)


def build_split_beak(beak_orig, head_bvh: BVHTree, mat_beak, mat_mouth, mat_tongue, hinge_pos: Vector):
    """Split shipped Beak into BeakUpper, BeakLower (sculpted tomium lip bevel + dark
    tongue cushion), and full-width dark BeakThroat shield hidden strictly inside closed beak.
    """
    verts = np.array([v.co[:] for v in beak_orig.data.vertices])
    y_min, y_max = float(verts[:, 1].min()), float(verts[:, 1].max())
    z_tip = float(verts[np.argmin(verts[:, 1]), 2])

    bm_beak_ref = bmesh.new()
    bm_beak_ref.from_mesh(beak_orig.data)
    bvh_beak = BVHTree.FromBMesh(bm_beak_ref)

    by_y = defaultdict(list)
    for v in bm_beak_ref.verts:
        by_y[round(v.co.y, 5)].append(v.co.copy())
    sorted_ys = sorted(by_y.keys(), reverse=True)

    ring_data = []
    for yk in sorted_ys:
        pts = by_y[yk]
        if len(pts) >= 32:
            pts_sorted = sorted(pts, key=lambda p: math.atan2(p.z - z_tip, p.x))
            ring_data.append((yk, pts_sorted))
    tip_pt = Vector((0.0, y_min, z_tip))

    def seam_z(y_val: float) -> float:
        t = max(0.0, min(1.0, (y_val - y_min) / (y_max - y_min)))
        return z_tip - 0.0014 * (t**0.85)

    def resample_half_ring(pts, z_cut: float, is_upper: bool, n_arc: int = 32, inset_scale: float = 1.0, y_pull: float = 0.0):
        arr = pts + [pts[0]]
        intersections = []
        for a, b in zip(arr, arr[1:]):
            za, zb = a.z - z_cut, b.z - z_cut
            if (za <= 0 and zb >= 0) or (za >= 0 and zb <= 0):
                if abs(zb - za) > 1e-9:
                    u = -za / (zb - za)
                    if 0.0 <= u <= 1.0:
                        intersections.append(a.lerp(b, u))
        if len(intersections) < 2:
            return None
        p_left = min(intersections, key=lambda p: p.x)
        p_right = max(intersections, key=lambda p: p.x)

        if is_upper:
            side_pts = [p for p in pts if p.z > z_cut + 1e-6]
            side_pts.sort(key=lambda p: math.atan2(p.z - z_cut, p.x), reverse=True)
            poly = [p_left] + side_pts + [p_right]
        else:
            side_pts = [p for p in pts if p.z < z_cut - 1e-6]
            side_pts.sort(key=lambda p: math.atan2(p.z - z_cut, p.x))
            poly = [p_left] + side_pts + [p_right]

        dists = [0.0]
        for a, b in zip(poly, poly[1:]):
            dists.append(dists[-1] + (b - a).length)
        total = dists[-1]
        if total < 1e-7:
            return None
        out = []
        for k in range(n_arc + 1):
            target = total * k / n_arc
            idx = 0
            while idx < len(dists) - 2 and dists[idx + 1] < target:
                idx += 1
            seg_len = max(dists[idx + 1] - dists[idx], 1e-9)
            u = max(0.0, min(1.0, (target - dists[idx]) / seg_len))
            pt = poly[idx].lerp(poly[idx + 1], u)
            if inset_scale != 1.0:
                center_ring = Vector((0.0, pt.y, z_cut))
                edge_weight = 1.0 - abs(2.0 * k / n_arc - 1.0)
                lip_factor = 1.0 - 0.65 * edge_weight
                sc = 1.0 - (1.0 - inset_scale) * lip_factor
                pt = center_ring + (pt - center_ring) * sc
                pt.y += y_pull
            out.append(pt)
        return out

    def make_half(name: str, is_upper: bool, n_arc: int = 32):
        bm = bmesh.new()
        outer_loops = []
        lip_bevel_l = []
        lip_bevel_r = []
        inner_loops = []

        selected_rings = []
        for idx_r, item in enumerate(ring_data):
            yk = item[0]
            if (not is_upper) and (yk < y_min + 0.0012):
                continue
            if yk > y_min + 0.015 and idx_r % 2 == 1 and idx_r < len(ring_data) - 1:
                continue
            selected_rings.append(item)

        for yk, pts in selected_rings:
            zc = seam_z(yk)
            inset = 0.985 if not is_upper else 1.0
            y_pull = 0.0005 if not is_upper else 0.0
            arc = resample_half_ring(pts, zc, is_upper, n_arc=n_arc, inset_scale=inset, y_pull=y_pull)
            if arc is None:
                continue
            o_row = [bm.verts.new(p - hinge_pos) for p in arc]
            outer_loops.append((yk, zc, o_row))

            lip_l, lip_r = arc[0], arc[-1]
            half_w = max(0.5 * (lip_r.x - lip_l.x), 1e-5)
            lip_thick = min(0.0011, half_w * 0.085)
            lip_rise = lip_thick * 0.45 * (1.0 if is_upper else -1.0)
            bl = bm.verts.new(Vector((lip_l.x + lip_thick, lip_l.y, zc + lip_rise)) - hinge_pos)
            br = bm.verts.new(Vector((lip_r.x - lip_thick, lip_r.y, zc + lip_rise)) - hinge_pos)
            lip_bevel_l.append(bl)
            lip_bevel_r.append(br)

            span_in = max((lip_r.x - lip_thick) - (lip_l.x + lip_thick), 1e-5)
            x_in_l = lip_l.x + lip_thick
            t_len = max(0.0, min(1.0, (yk - y_min) / (y_max - y_min)))
            i_row = []
            for k_in in range(1, 6):
                u = k_in / 6.0
                arch_in = 4.0 * u * (1.0 - u)
                px = x_in_l + span_in * u
                py = lip_l.y
                if is_upper:
                    depth = min(0.0052, half_w * 0.30)
                    pz = zc + lip_rise + depth * arch_in
                else:
                    floor_depth = min(0.0046, half_w * 0.26)
                    tongue_bell = math.sin(min(1.0, max(0.0, (t_len - 0.20) / 0.65)) * math.pi) ** 1.3
                    tongue_lift = min(0.0024, half_w * 0.14) * tongue_bell * (arch_in**1.5)
                    pz = zc + lip_rise - floor_depth * arch_in + tongue_lift
                i_row.append(bm.verts.new(Vector((px, py, pz)) - hinge_pos))
            inner_loops.append(i_row)

        for (_, _, a_row), (_, _, b_row) in zip(outer_loops, outer_loops[1:]):
            for i in range(n_arc):
                face = bm.faces.new(
                    (a_row[i], b_row[i], b_row[i + 1], a_row[i + 1])
                    if is_upper
                    else (a_row[i], a_row[i + 1], b_row[i + 1], b_row[i])
                )
                face.material_index = 0
                face.smooth = True

        last_y, last_zc, last_row = outer_loops[-1]
        if is_upper:
            tip_local = tip_pt - hinge_pos
        else:
            tip_local = Vector((0.0, last_y - 0.0006, last_zc - 0.0003)) - hinge_pos
        v_tip = bm.verts.new(tip_local)
        for i in range(n_arc):
            face = bm.faces.new(
                (last_row[i], v_tip, last_row[i + 1])
                if is_upper
                else (last_row[i], last_row[i + 1], v_tip)
            )
            face.material_index = 0
            face.smooth = True

        for idx in range(len(outer_loops) - 1):
            oa, ob = outer_loops[idx][2], outer_loops[idx + 1][2]
            bla, blb = lip_bevel_l[idx], lip_bevel_l[idx + 1]
            bra, brb = lip_bevel_r[idx], lip_bevel_r[idx + 1]
            fl = bm.faces.new((oa[0], bla, blb, ob[0]) if is_upper else (oa[0], ob[0], blb, bla))
            fr = bm.faces.new((bra, oa[-1], ob[-1], brb) if is_upper else (bra, brb, ob[-1], oa[-1]))
            fl.material_index = 0
            fr.material_index = 0
            fl.smooth = True
            fr.smooth = True

            yk_mid = 0.5 * (outer_loops[idx][0] + outer_loops[idx + 1][0])
            t_len = max(0.0, min(1.0, (yk_mid - y_min) / (y_max - y_min)))
            row_a = [bla] + inner_loops[idx] + [bra]
            row_b = [blb] + inner_loops[idx + 1] + [brb]
            for i in range(len(row_a) - 1):
                face = bm.faces.new(
                    (row_a[i], row_a[i + 1], row_b[i + 1], row_b[i])
                    if is_upper
                    else (row_a[i], row_b[i], row_b[i + 1], row_a[i + 1])
                )
                is_tongue = (not is_upper) and (1 <= i <= 4) and (0.28 <= t_len <= 0.78)
                face.material_index = 2 if is_tongue else 1
                face.smooth = True

        last_in = [last_row[0], lip_bevel_l[-1]] + inner_loops[-1] + [lip_bevel_r[-1], last_row[-1]]
        for i in range(len(last_in) - 1):
            face = bm.faces.new(
                (last_in[i], last_in[i + 1], v_tip)
                if is_upper
                else (last_in[i], v_tip, last_in[i + 1])
            )
            face.material_index = 0 if (i == 0 or i == len(last_in) - 2) else 1
            face.smooth = True

        first_row = outer_loops[0][2]
        first_in = [first_row[0], lip_bevel_l[0]] + inner_loops[0] + [lip_bevel_r[0], first_row[-1]]
        v_back = bm.verts.new(Vector((0.0, outer_loops[0][0], outer_loops[0][1])) - hinge_pos)
        for i in range(n_arc):
            face = bm.faces.new(
                (v_back, first_row[i], first_row[i + 1])
                if is_upper
                else (v_back, first_row[i + 1], first_row[i])
            )
            face.material_index = 1
            face.smooth = False
        for i in range(len(first_in) - 1):
            face = bm.faces.new(
                (v_back, first_in[i + 1], first_in[i])
                if is_upper
                else (v_back, first_in[i], first_in[i + 1])
            )
            face.material_index = 1
            face.smooth = False

        bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
        outer_lip_edges = []
        for idx in range(len(outer_loops) - 1):
            for end_idx in (0, -1):
                e = bm.edges.get((outer_loops[idx][2][end_idx], outer_loops[idx + 1][2][end_idx]))
                if e is not None:
                    outer_lip_edges.append(e)
        if outer_lip_edges:
            bmesh.ops.split_edges(bm, edges=outer_lip_edges)

        me = bpy.data.meshes.new(name)
        bm.to_mesh(me)
        bm.free()
        me.materials.append(mat_beak)
        me.materials.append(mat_mouth)
        if not is_upper:
            me.materials.append(mat_tongue)
        return bpy.data.objects.new(name, me)

    upper = make_half("BeakUpper", True)
    lower = make_half("BeakLower", False)

    bm_t = bmesh.new()
    zc_t = seam_z(-0.088)
    n_t = 36
    perim = []
    for i in range(n_t):
        ang = 2.0 * math.pi * i / n_t
        dx, dz = math.cos(ang), math.sin(ang)
        r_lo, r_hi = 0.0, 0.045
        for _ in range(18):
            rm = 0.5 * (r_lo + r_hi)
            px, pz = dx * rm, zc_t + dz * rm
            hit, norm, _, _ = head_bvh.ray_cast(Vector((px, -0.20, pz)), Vector((0.0, 1.0, 0.0)))
            if hit is None:
                r_hi = rm
                continue
            wp = hit + norm * 0.0012
            bloc, bnorm, _, _ = bvh_beak.find_nearest(wp)
            if (wp - bloc).dot(bnorm) < -0.0005:
                r_lo = rm
            else:
                r_hi = rm
        perim.append((dx * r_lo, zc_t + dz * r_lo))

    rings_t = 8
    grid_t = []
    c_hit, c_norm, _, _ = head_bvh.ray_cast(Vector((0.0, -0.20, zc_t)), Vector((0.0, 1.0, 0.0)))
    v_center = bm_t.verts.new(c_hit + c_norm * 0.0018 - hinge_pos)

    for r_idx in range(1, rings_t + 1):
        frac = r_idx / rings_t
        row = []
        for px0, pz0 in perim:
            px = px0 * frac
            pz = zc_t + (pz0 - zc_t) * frac
            hit, norm, _, _ = head_bvh.ray_cast(Vector((px, -0.20, pz)), Vector((0.0, 1.0, 0.0)))
            if hit is None:
                wp = Vector((px, -0.085, pz))
            else:
                offset = 0.0018 * (1.0 - 0.35 * frac) if r_idx < rings_t else -0.0004
                wp = hit + norm * offset
            bloc, bnorm, _, _ = bvh_beak.find_nearest(wp)
            bsd = (wp - bloc).dot(bnorm)
            if bsd > -0.0004:
                wp -= bnorm * (bsd + 0.0005)
            row.append(bm_t.verts.new(wp - hinge_pos))
        grid_t.append(row)

    for i in range(n_t):
        i2 = (i + 1) % n_t
        face = bm_t.faces.new((v_center, grid_t[0][i], grid_t[0][i2]))
        face.smooth = True
    for r_idx in range(rings_t - 1):
        a_row, b_row = grid_t[r_idx], grid_t[r_idx + 1]
        for i in range(n_t):
            i2 = (i + 1) % n_t
            face = bm_t.faces.new((a_row[i], b_row[i], b_row[i2], a_row[i2]))
            face.smooth = True

    bmesh.ops.recalc_face_normals(bm_t, faces=bm_t.faces[:])
    bm_t.faces.ensure_lookup_table()
    if bm_t.faces[0].normal.y > 0:
        bmesh.ops.reverse_faces(bm_t, faces=bm_t.faces[:])

    throat_max_out = max(
        ((v.co + hinge_pos) - bvh_beak.find_nearest(v.co + hinge_pos)[0]).dot(
            bvh_beak.find_nearest(v.co + hinge_pos)[1]
        )
        for v in bm_t.verts
    )
    print(f"  REST CHECK BeakThroat: max_sd_outside_ClosedBeak = {throat_max_out:+.6f} (must be < 0)")
    if throat_max_out >= 0.0:
        raise RuntimeError(f"BeakThroat protrudes outside closed Beak: {throat_max_out:+.6f}")

    me_t = bpy.data.meshes.new("BeakThroat")
    bm_t.to_mesh(me_t)
    bm_t.free()
    me_t.materials.append(mat_mouth)
    throat = bpy.data.objects.new("BeakThroat", me_t)
    bm_beak_ref.free()
    return upper, lower, throat


def _write_png_rgb_u8(path: str, arr_u8: np.ndarray) -> None:
    """Write a top-down (H, W, 3) uint8 array as a true 24-bit sRGB PNG (no alpha)."""
    h, w, c = arr_u8.shape
    if c != 3:
        raise ValueError(f"Expected 3 channels, got {c}")

    def _chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    raw = b"".join(b"\x00" + arr_u8[y].tobytes() for y in range(h))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    data = (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", ihdr)
        + _chunk(b"sRGB", b"\x00")
        + _chunk(b"IDAT", zlib.compress(raw, level=9))
        + _chunk(b"IEND", b"")
    )
    with open(path, "wb") as f:
        f.write(data)


def rebuild_head_quadsphere_and_bake(head_ob, n_subdiv: int = 32, tex_w: int = 2048, tex_h: int = 1024) -> str:
    """Replace UV-sphere Head (which has 192-valence poles that tear under UNSUBDIV) with a
    completely pole-free equal-angle spherified quad-sphere projected onto the original Head
    BVH, unwrapped as 2 seamless Lambert-azimuthal hemisphere discs (equator seam strictly
    inside the solid uniform matte-grey region), and rebake a crisp 2x2 supersampled
    `catbird_head_color.png` directly from the original mesh & texture.

    Returns the temporary directory holding the baked `catbird_head_color.png` (caller
    cleans up after USDZ export).
    """
    if n_subdiv % 2 != 0:
        raise ValueError("n_subdiv must be even so cube equator splits hemispheres cleanly")

    orig_me = head_ob.data
    hv = np.array([v.co[:] for v in orig_me.vertices])
    center = Vector((hv.min(axis=0) + hv.max(axis=0)) / 2.0)

    # Triangulate a temporary BMesh copy of original Head so every BVH face hit has exact triangle UVs
    bm_orig = bmesh.new()
    bm_orig.from_mesh(orig_me)
    bmesh.ops.triangulate(bm_orig, faces=bm_orig.faces[:])
    bm_orig.faces.ensure_lookup_table()
    orig_uv_layer = bm_orig.loops.layers.uv.active
    bvh_orig = BVHTree.FromBMesh(bm_orig)

    # Read original catbird_head_color.png raw sRGB pixels (Blender bottom-up: row 0 = v=0, row H-1 = v=1)
    mat_head = bpy.data.materials["CatbirdHead"]
    tex_node = next(n for n in mat_head.node_tree.nodes if n.type == "TEX_IMAGE")
    orig_img = tex_node.image
    orig_img.colorspace_settings.name = "Non-Color"
    ow, oh = orig_img.size
    och = orig_img.channels
    src_arr = np.array(orig_img.pixels[:], dtype=np.float32).reshape((oh, ow, och))[:, :, :3] * 255.0
    orig_img.colorspace_settings.name = "sRGB"

    grey_rgb = np.round(src_arr[0, :, :].mean(axis=0)).astype(np.float32)  # ~[203, 203, 203]
    cap_rgb = np.round(src_arr[-1, :, :].mean(axis=0)).astype(np.float32)  # ~[56, 56, 56]

    # 1. Build equal-angle spherified cube-sphere (ZERO poles: only valence-3 corners & valence-4 grid)
    faces_spec = [
        ("+Z", Vector((0, 0, 1)), Vector((1, 0, 0)), Vector((0, 1, 0))),
        ("-Z", Vector((0, 0, -1)), Vector((1, 0, 0)), Vector((0, -1, 0))),
        ("+X", Vector((1, 0, 0)), Vector((0, 1, 0)), Vector((0, 0, 1))),
        ("-X", Vector((-1, 0, 0)), Vector((0, -1, 0)), Vector((0, 0, 1))),
        ("+Y", Vector((0, 1, 0)), Vector((-1, 0, 0)), Vector((0, 0, 1))),
        ("-Y", Vector((0, -1, 0)), Vector((1, 0, 0)), Vector((0, 0, 1))),
    ]
    angles = [math.tan(math.pi * 0.25 * (2.0 * i / n_subdiv - 1.0)) for i in range(n_subdiv + 1)]

    # 2-island Lambert azimuthal equal-area atlas inside 2048x1024:
    #   Island 1 (Upper hemisphere, entire cap + forehead): center (0.25, 0.50), r_u=0.22, r_v=0.44
    #   Island 2 (Lower hemisphere, solid matte grey chin): center (0.75, 0.50), r_u=0.22, r_v=0.44
    r_u, r_v = 0.22, 0.44

    def hemi_uv(d: Vector, is_upper: bool) -> tuple[float, float]:
        dz = max(0.0, d.z) if is_upper else max(0.0, -d.z)
        rho = math.sqrt(max(0.0, 1.0 - dz))
        r_xy = math.hypot(d.x, d.y)
        cx, cy = (d.x / r_xy, d.y / r_xy) if r_xy > 1e-12 else (0.0, 0.0)
        u_c = 0.25 if is_upper else 0.75
        return (u_c + r_u * rho * cx, 0.50 + r_v * rho * cy)

    bm = bmesh.new()
    vert_map: dict[tuple[float, float, float], bmesh.types.BMVert] = {}
    dir_map: dict[bmesh.types.BMVert, Vector] = {}
    uv_layer = bm.loops.layers.uv.new("UVMap")

    def get_vert(cube_p: Vector):
        d = cube_p.normalized()
        key = (round(d.x, 6), round(d.y, 6), round(d.z, 6))
        existing = vert_map.get(key)
        if existing is not None:
            return existing
        hit, _, _, _ = bvh_orig.ray_cast(center, d)
        if hit is None:
            hit, _, _, _ = bvh_orig.find_nearest(center + d * 0.1)
        v = bm.verts.new(hit)
        vert_map[key] = v
        dir_map[v] = d
        return v

    for fname, nrm, u_ax, v_ax in faces_spec:
        grid = []
        for j in range(n_subdiv + 1):
            sv = angles[j]
            row = [get_vert(nrm + u_ax * angles[i] + v_ax * sv) for i in range(n_subdiv + 1)]
            grid.append(row)
        for j in range(n_subdiv):
            is_upper = True if fname == "+Z" else (False if fname == "-Z" else (j >= n_subdiv // 2))
            for i in range(n_subdiv):
                face = bm.faces.new((grid[j][i], grid[j][i + 1], grid[j + 1][i + 1], grid[j + 1][i]))
                face.smooth = True
                for loop in face.loops:
                    loop[uv_layer].uv = hemi_uv(dir_map[loop.vert], is_upper)

    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bm.verts.ensure_lookup_table()
    bm.edges.ensure_lookup_table()
    bm.faces.ensure_lookup_table()

    # Topology & accuracy self-checks
    non_man = sum(1 for e in bm.edges if len(e.link_faces) != 2)
    max_val = max(len(v.link_faces) for v in bm.verts)
    max_v_dev = max(bvh_orig.find_nearest(v.co)[3] for v in bm.verts)
    max_f_dev = max(bvh_orig.find_nearest(f.calc_center_median())[3] for f in bm.faces)
    torn_uv = sum(
        1
        for f in bm.faces
        if (max(l[uv_layer].uv.x for l in f.loops) - min(l[uv_layer].uv.x for l in f.loops)) > 0.15
    )
    print(
        f"  QUAD-SPHERE Head (N={n_subdiv}): verts={len(bm.verts)} quads={len(bm.faces)} "
        f"max_val={max_val} non_manifold={non_man} torn_uv={torn_uv} "
        f"max_vert_dev={max_v_dev:.6f}m max_chord_dev={max_f_dev:.6f}m"
    )
    if non_man != 0 or max_val > 4 or torn_uv != 0:
        raise RuntimeError(f"Quad-sphere Head invariant failed: non_man={non_man} max_val={max_val} torn_uv={torn_uv}")

    new_me = bpy.data.meshes.new("Head_quadsphere")
    bm.to_mesh(new_me)
    bm.free()
    new_me.materials.append(mat_head)

    # 2. Bake 2048x1024 crisp cap texture directly from original Head BVH + original catbird_head_color.png
    #    Bottom-up array (py=0 -> v=0, py=tex_h-1 -> v=1), initialized everywhere to exact solid grey!
    out_img = np.empty((tex_h, tex_w, 3), dtype=np.float32)
    out_img[:, :] = grey_rgb

    def sample_orig_uv(u_o: float, v_o: float) -> np.ndarray:
        x = (u_o % 1.0) * (ow - 1)
        y = max(0.0, min(1.0, v_o)) * (oh - 1)
        x0 = int(math.floor(x))
        y0 = int(math.floor(y))
        x1 = (x0 + 1) % ow
        y1 = min(oh - 1, y0 + 1)
        fx, fy = x - x0, y - y0
        c00 = src_arr[y0, x0]
        c10 = src_arr[y0, x1]
        c01 = src_arr[y1, x0]
        c11 = src_arr[y1, x1]
        return (c00 * (1.0 - fx) + c10 * fx) * (1.0 - fy) + (c01 * (1.0 - fx) + c11 * fx) * fy

    def sample_upper_uv(u: float, v: float) -> np.ndarray:
        nx = (u - 0.25) / r_u
        ny = (v - 0.50) / r_v
        rho2 = nx * nx + ny * ny
        if rho2 >= 0.96:
            return grey_rgb
        dz = 1.0 - rho2
        sc = math.sqrt(max(0.0, 2.0 - rho2))
        d = Vector((nx * sc, ny * sc, dz))
        hit, _, fidx, _ = bvh_orig.ray_cast(center, d)
        if hit is None:
            return grey_rgb
        f = bm_orig.faces[fidx]
        l0, l1, l2 = f.loops[0], f.loops[1], f.loops[2]
        p0, p1, p2 = l0.vert.co, l1.vert.co, l2.vert.co
        v0, v1, v2 = p1 - p0, p2 - p0, hit - p0
        d00 = v0.dot(v0)
        d01 = v0.dot(v1)
        d11 = v1.dot(v1)
        d20 = v2.dot(v0)
        d21 = v2.dot(v1)
        denom = d00 * d11 - d01 * d01
        if abs(denom) < 1e-14:
            uv = l0[orig_uv_layer].uv
        else:
            wb = (d11 * d20 - d01 * d21) / denom
            wc = (d00 * d21 - d01 * d20) / denom
            wa = 1.0 - wb - wc
            uv0, uv1, uv2 = l0[orig_uv_layer].uv, l1[orig_uv_layer].uv, l2[orig_uv_layer].uv
            uv = uv0 * wa + uv1 * wb + uv2 * wc
        return sample_orig_uv(uv.x, uv.y)

    # Fast 2-pass 8x8 adaptive block bake with 2x2 supersampling along the cap boundary!
    blk = 8
    x_min = max(0, int(math.floor((0.25 - r_u - 0.01) * tex_w)) // blk * blk)
    x_max = min(tex_w, int(math.ceil((0.25 + r_u + 0.01) * tex_w)))
    y_min = max(0, int(math.floor((0.50 - r_v - 0.01) * tex_h)) // blk * blk)
    y_max = min(tex_h, int(math.ceil((0.50 + r_v + 0.01) * tex_h)))

    ss_blocks = 0
    for by in range(y_min, y_max, blk):
        by1 = min(tex_h, by + blk)
        for bx in range(x_min, x_max, blk):
            bx1 = min(tex_w, bx + blk)
            probes = [
                sample_upper_uv((bx + 0.5) / tex_w, (by + 0.5) / tex_h),
                sample_upper_uv((bx1 - 0.5) / tex_w, (by + 0.5) / tex_h),
                sample_upper_uv((bx + 0.5) / tex_w, (by1 - 0.5) / tex_h),
                sample_upper_uv((bx1 - 0.5) / tex_w, (by1 - 0.5) / tex_h),
                sample_upper_uv((0.5 * (bx + bx1)) / tex_w, (0.5 * (by + by1)) / tex_h),
            ]
            lums = [float(p.mean()) for p in probes]
            if max(lums) <= cap_rgb.mean() + 0.6:
                out_img[by:by1, bx:bx1] = cap_rgb
            elif min(lums) >= grey_rgb.mean() - 0.6:
                out_img[by:by1, bx:bx1] = grey_rgb
            else:
                ss_blocks += 1
                for py in range(by, by1):
                    v_a = (py + 0.25) / tex_h
                    v_b = (py + 0.75) / tex_h
                    for px in range(bx, bx1):
                        u_a = (px + 0.25) / tex_w
                        u_b = (px + 0.75) / tex_w
                        c = 0.25 * (
                            sample_upper_uv(u_a, v_a)
                            + sample_upper_uv(u_b, v_a)
                            + sample_upper_uv(u_a, v_b)
                            + sample_upper_uv(u_b, v_b)
                        )
                        out_img[py, px] = c

    bm_orig.free()

    # Verify crown center is 100% solid uniform cap charcoal (ZERO white dot!)
    # and entire Island 2 (under-chin) is 100% solid uniform grey (ZERO pinch/seam!)
    crown_patch = out_img[tex_h // 2 - 40 : tex_h // 2 + 40, tex_w // 4 - 40 : tex_w // 4 + 40]
    chin_half = out_img[:, tex_w // 2 :]
    crown_err = float(np.abs(crown_patch - cap_rgb).max())
    chin_err = float(np.abs(chin_half - grey_rgb).max())
    print(f"  BAKED HEAD TEX ({tex_w}x{tex_h}, {ss_blocks} SS boundary blocks): crown_max_err={crown_err:.3f} chin_max_err={chin_err:.3f}")
    if crown_err > 1.0 or chin_err > 0.5:
        raise RuntimeError(f"Baked head texture uniformity check failed: crown={crown_err}, chin={chin_err}")

    # Flip to top-down for PNG write
    out_u8_top = np.clip(np.round(out_img[::-1]), 0, 255).astype(np.uint8)
    tmp_dir = tempfile.mkdtemp(prefix="catbird_head_tex_")
    baked_path = os.path.join(tmp_dir, "catbird_head_color.png")
    _write_png_rgb_u8(baked_path, out_u8_top)
    print(f"  BAKED HEAD PNG: {baked_path} ({os.path.getsize(baked_path):,} bytes)")

    # Bind new image into CatbirdHead material and swap Head mesh datablock cleanly
    new_img = bpy.data.images.load(baked_path, check_existing=False)
    new_img.name = "catbird_head_color_baked"
    new_img.colorspace_settings.name = "sRGB"
    tex_node.image = new_img

    head_ob.data = new_me
    bpy.data.meshes.remove(orig_me)
    head_ob.data.name = "Head"
    return tmp_dir


def build_rig_scene(source_blend: str = DEFAULT_SOURCE_BLEND, optimize: bool = True) -> dict:
    """Open the read-only source blend, construct the full v5 articulated rig at origin,
    optionally apply runtime mesh optimization (Head UNSUBDIV x2 + 57-vert glints),
    and return a dictionary of rig objects.
    """
    source_blend = os.path.abspath(source_blend)
    source_dir = os.path.dirname(source_blend)
    if not os.path.exists(source_blend):
        raise FileNotFoundError(f"Source blend not found: {source_blend}")

    bpy.ops.wm.open_mainfile(filepath=source_blend)
    sc = bpy.context.scene
    coll = sc.collection

    # Resolve bundled textures beside the read-only source blend
    for img in bpy.data.images:
        if "catbird_head_color" in img.name:
            img.filepath = os.path.join(source_dir, "catbird_head_color.png")
            img.reload()
        elif "catbird_eye_glow" in img.name:
            img.filepath = os.path.join(source_dir, "catbird_eye_glow.png")
            img.reload()

    catbird = bpy.data.objects["Catbird"]
    head = bpy.data.objects["Head"]
    beak_orig = bpy.data.objects["Beak"]
    eye_l = bpy.data.objects["EyeL"]
    eye_r = bpy.data.objects["EyeR"]
    glints = {
        "L": [bpy.data.objects["EyeLGlint"], bpy.data.objects["EyeLGlint2"]],
        "R": [bpy.data.objects["EyeRGlint"], bpy.data.objects["EyeRGlint2"]],
    }

    bm_h = bmesh.new()
    bm_h.from_mesh(head.data)
    bvh_h = BVHTree.FromBMesh(bm_h)

    mat_lid_grey = make_mat("CatbirdLid", HEAD_GREY_LIN, rough=1.0, spec=0.0)
    mat_lid_rim = make_mat("CatbirdLidRim", LID_RIM_LIN, rough=0.95, spec=0.0)
    mat_beak = bpy.data.materials["CatbirdBeak"]
    mat_mouth = make_mat("CatbirdMouth", MOUTH_DARK_LIN, rough=0.92, spec=0.0)
    mat_tongue = make_mat("CatbirdTongue", TONGUE_DARK_LIN, rough=0.88, spec=0.0)

    rig_parts: dict = {"catbird": catbird, "head": head, "eye_l": eye_l, "eye_r": eye_r}

    for side, side_sign, eye_ob in (("L", +1.0, eye_l), ("R", -1.0, eye_r)):
        ec, er, rot_mat = compute_eye_frame(eye_ob, bvh_h, side_sign, cant_deg=12.5)
        socket = bpy.data.objects.new(f"EyeSocket{side}", None)
        coll.objects.link(socket)
        socket.parent = catbird
        socket.location = ec
        socket.rotation_mode = "QUATERNION"
        socket.rotation_quaternion = rot_mat.to_quaternion()

        gaze_pivot = bpy.data.objects.new(f"Eye{side}Gaze", None)
        coll.objects.link(gaze_pivot)
        gaze_pivot.parent = socket
        gaze_pivot.location = (0, 0, 0)
        gaze_pivot.rotation_mode = "XYZ"
        gaze_pivot.matrix_parent_inverse = Matrix.Identity(4)

        inv_socket = (Matrix.Translation(ec) @ rot_mat.to_4x4()).inverted()
        for gob in glints[side]:
            gob.data.transform(inv_socket)
            pull_glints_inward(gob, er + 0.00028)
            gob.parent = gaze_pivot
            gob.location = (0, 0, 0)
            gob.rotation_mode = "XYZ"
            gob.rotation_euler = (0, 0, 0)
            gob.matrix_parent_inverse = Matrix.Identity(4)

        m_sock = Matrix.Translation(ec) @ rot_mat.to_4x4()
        lid_u = build_lune_eyelid(
            f"LidUpper{side}",
            r_outer=er + 0.00078,
            r_inner=er + 0.00058,
            is_upper=True,
            mat_grey=mat_lid_grey,
            mat_rim=mat_lid_rim,
            alpha_start_deg=63.0,
            alpha_span_deg=134.0,
            beta_half_deg=68.0,
            arch_deg=6.0,
            rim_lip_deg=1.65,
            rim_taper_beta_deg=44.0,
            ref_pose_deg=116.0,
            m_sock=m_sock,
            head_bvh=bvh_h,
            head_blend=0.88,
            u_seg=36,
            v_seg=16,
        )
        lid_l = build_lune_eyelid(
            f"LidLower{side}",
            r_outer=er + 0.00054,
            r_inner=er + 0.00038,
            is_upper=False,
            mat_grey=mat_lid_grey,
            mat_rim=mat_lid_rim,
            alpha_start_deg=63.0,
            alpha_span_deg=92.0,
            beta_half_deg=68.0,
            arch_deg=5.0,
            rim_lip_deg=0.0,
            ref_pose_deg=64.0,
            m_sock=m_sock,
            head_bvh=bvh_h,
            head_blend=0.88,
            u_seg=28,
            v_seg=10,
        )
        squint_arc = build_squint_arc(
            f"SquintArc{side}",
            r_arc=er + 0.00098,
            mat_rim=mat_lid_rim,
            side_sign=side_sign,
            rest_alpha_offset_deg=-86.0,
            beta_half_deg=37.0,
            peak_alpha_deg=3.5,
            corner_alpha_deg=-14.0,
            half_thick_center_deg=3.8,
            half_thick_tip_deg=0.85,
            counter_cant_deg=7.5,
            n_seg=30,
            n_cap=6,
        )

        for part in (lid_u, lid_l, squint_arc):
            coll.objects.link(part)
            part.parent = socket
            part.location = (0, 0, 0)
            part.rotation_mode = "XYZ"
            part.matrix_parent_inverse = Matrix.Identity(4)

            sds = [
                (m_sock @ v.co - bvh_h.find_nearest(m_sock @ v.co)[0]).dot(
                    bvh_h.find_nearest(m_sock @ v.co)[1]
                )
                for v in part.data.vertices
            ]
            max_sd = max(sds)
            print(f"  REST CHECK {part.name:11}: max_sd_outside_Head = {max_sd:+.6f} (must be < 0)")
            if max_sd >= 0.0:
                raise RuntimeError(f"{part.name} protrudes outside Head at rest: {max_sd:+.6f}")

        rig_parts[f"socket_{side}"] = socket
        rig_parts[f"lid_u_{side}"] = lid_u
        rig_parts[f"lid_l_{side}"] = lid_l
        rig_parts[f"squint_{side}"] = squint_arc
        rig_parts[f"gaze_{side}"] = gaze_pivot

    hinge_pos = Vector((0.0, -0.078, 0.0045))
    beak_upper, beak_lower, beak_throat = build_split_beak(
        beak_orig, bvh_h, mat_beak, mat_mouth, mat_tongue, hinge_pos
    )
    bm_h.free()

    old_beak_me = beak_orig.data
    bpy.data.objects.remove(beak_orig, do_unlink=True)
    if old_beak_me.users == 0:
        bpy.data.meshes.remove(old_beak_me)

    beak_pivot = bpy.data.objects.new("Beak", None)
    coll.objects.link(beak_pivot)
    beak_pivot.parent = catbird
    beak_pivot.location = hinge_pos
    beak_pivot.rotation_mode = "XYZ"
    beak_pivot.matrix_parent_inverse = Matrix.Identity(4)

    for part in (beak_upper, beak_lower, beak_throat):
        coll.objects.link(part)
        part.parent = beak_pivot
        part.location = (0, 0, 0)
        part.rotation_mode = "XYZ"
        part.matrix_parent_inverse = Matrix.Identity(4)

    rig_parts["beak_pivot"] = beak_pivot
    rig_parts["beak_u"] = beak_upper
    rig_parts["beak_l"] = beak_lower
    rig_parts["beak_throat"] = beak_throat

    # Reset root transform to exact rest pose at origin
    catbird.location = (0, 0, 0)
    catbird.scale = (1, 1, 1)
    catbird.rotation_mode = "QUATERNION"
    catbird.rotation_quaternion = (1, 0, 0, 0)

    temp_dirs: list[str] = []

    if optimize:
        # Replace UV-sphere Head with pole-free equal-angle quad-sphere (N=28 -> 4,706 verts,
        # 9,408 tris, ZERO poles, ZERO torn UVs) + crisp 2x2 supersampled cap texture bake!
        tmp_tex_dir = rebuild_head_quadsphere_and_bake(head, n_subdiv=28, tex_w=2048, tex_h=1024)
        temp_dirs.append(tmp_tex_dir)

        # Re-verify all eyelid/squint rest-pose clearance against the new quad-sphere Head BVH
        bm_q = bmesh.new()
        bm_q.from_mesh(head.data)
        bvh_q = BVHTree.FromBMesh(bm_q)
        for side in ("L", "R"):
            sock = rig_parts[f"socket_{side}"]
            m_sock = Matrix.Translation(sock.location) @ sock.rotation_quaternion.to_matrix().to_4x4()
            for key in (f"lid_u_{side}", f"lid_l_{side}", f"squint_{side}"):
                part = rig_parts[key]
                max_sd = max(
                    (m_sock @ v.co - bvh_q.find_nearest(m_sock @ v.co)[0]).dot(
                        bvh_q.find_nearest(m_sock @ v.co)[1]
                    )
                    for v in part.data.vertices
                )
                print(f"  QUAD-HEAD REST CHECK {part.name:11}: max_sd = {max_sd:+.6f} (must be < 0)")
                if max_sd >= 0.0:
                    raise RuntimeError(f"{part.name} protrudes outside quad-sphere Head: {max_sd:+.6f}")
        bm_q.free()

        # Optimize Glints (769 -> 57 verts each, preserving +0.28mm concentric lift)
        for gname in ("EyeLGlint", "EyeLGlint2", "EyeRGlint", "EyeRGlint2"):
            gob = bpy.data.objects[gname]
            old_me = gob.data
            rebuild_glint_lowpoly(gob, r_eye=0.040818, lift=0.000280, seg=28, rings=2)
            bpy.data.meshes.remove(old_me)
            gob.data.name = gname

        # Pre-triangulate every mesh cleanly in BMesh (preserving UVs, materials, and smooth
        # shading; LidUpper/LidLower are already pre-triangulated before custom normal bake).
        # This guarantees pure native triangles for iOS Metal GPU WITHOUT invoking Blender 5.2.3's
        # `triangulate_meshes=True` USD export path (which scrambles custom split normals).
        def _triangulate_tree(ob):
            if ob.type == "MESH" and not getattr(ob.data, "has_custom_normals", False):
                if any(len(p.vertices) != 3 for p in ob.data.polygons):
                    bm_t = bmesh.new()
                    bm_t.from_mesh(ob.data)
                    bmesh.ops.triangulate(bm_t, faces=bm_t.faces[:])
                    bm_t.to_mesh(ob.data)
                    bm_t.free()
                    ob.data.update()
            for ch in ob.children:
                _triangulate_tree(ch)

        _triangulate_tree(catbird)

    rig_parts["_temp_dirs"] = temp_dirs

    # Guarantee 1:1 Xform/Mesh datablock naming and clean parent inverses
    for ob in bpy.data.objects:
        if ob.type == "MESH":
            ob.data.name = ob.name
        if ob.parent and ob.parent.name in ("EyeSocketL", "EyeSocketR", "EyeLGaze", "EyeRGaze", "Beak"):
            ob.matrix_parent_inverse = Matrix.Identity(4)
            ob.location = (0, 0, 0)
            ob.rotation_mode = "XYZ"
            ob.rotation_euler = (0, 0, 0)
            ob.scale = (1, 1, 1)

    return rig_parts


def export_usdz(output_path: str, catbird) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    bpy.ops.object.select_all(action="DESELECT")

    def select_tree(ob):
        ob.select_set(True)
        for ch in ob.children:
            select_tree(ch)

    select_tree(catbird)
    bpy.context.view_layer.objects.active = catbird

    bpy.ops.wm.usd_export(
        filepath=output_path,
        selected_objects_only=True,
        export_animation=False,
        export_uvmaps=True,
        rename_uvmaps=True,
        export_mesh_colors=False,
        export_normals=True,
        export_materials=True,
        export_armatures=False,
        export_shapekeys=False,
        export_lights=False,
        export_cameras=False,
        convert_world_material=False,
        generate_preview_surface=True,
        convert_orientation=True,
        export_global_forward_selection="NEGATIVE_Z",
        export_global_up_selection="Y",
        xform_op_mode="TRS",
        root_prim_path="/Root",
        merge_parent_xform=False,
        triangulate_meshes=False,
        export_textures_mode="NEW",
        relative_paths=True,
    )


def verify_usdz(usdz_path: str) -> None:
    sz = os.path.getsize(usdz_path)
    with zipfile.ZipFile(usdz_path) as zf:
        entries = [(i.filename, i.file_size) for i in zf.infolist()]
    print(f"EXPORTED USDZ: {usdz_path}")
    print(f"  Size: {sz:,} bytes ({sz / 1024:.1f} KB / {sz / 1024 / 1024:.2f} MiB)")
    print(f"  Archive entries: {entries}")

    if not os.path.exists("/usr/bin/usdcat"):
        print("  (Skipping usdcat check: /usr/bin/usdcat not found)")
        return

    out = subprocess.check_output(["/usr/bin/usdcat", usdz_path], text=True)
    if "DomeLight" in out:
        raise RuntimeError("USDZ verification failed: unwanted DomeLight detected!")

    xforms = set(re.findall(r'def Xform "([^"]+)"', out))
    meshes = set(re.findall(r'def Mesh "([^"]+)"', out))
    materials = set(re.findall(r'def Material "([^"]+)"', out))

    missing_prims = EXPECTED_PRIMS - xforms
    extra_prims = xforms - EXPECTED_PRIMS
    missing_mats = EXPECTED_MATERIALS - materials
    extra_mats = materials - EXPECTED_MATERIALS

    print(f"  Xforms ({len(xforms)}): {sorted(xforms)}")
    print(f"  Meshes ({len(meshes)}): {sorted(meshes)}")
    print(f"  Materials ({len(materials)}): {sorted(materials)}")

    if missing_prims or extra_prims:
        raise RuntimeError(f"Xform contract mismatch! missing={missing_prims} extra={extra_prims}")
    if missing_mats or extra_mats:
        raise RuntimeError(f"Material contract mismatch! missing={missing_mats} extra={extra_mats}")

    # Verify 1:1 Mesh naming (no _001 suffixes)
    bad_meshes = [m for m in meshes if m.endswith("_001") or m not in xforms]
    if bad_meshes:
        raise RuntimeError(f"Mesh/Xform naming mismatch: {bad_meshes}")

    # Verify custom normals survived on LidUpperL
    if not re.search(r'def Mesh "LidUpperL".*?normal3f\[\] normals = \[', out, re.S):
        raise RuntimeError("LidUpperL custom normals missing from USDZ!")

    # Verify pure triangle topology across ALL 16 meshes (zero quads/n-gons for iOS Metal GPU)
    for mname in sorted(meshes):
        m_counts = re.search(rf'def Mesh "{re.escape(mname)}".*?int\[\] faceVertexCounts = \[(.*?)\]', out, re.S)
        if not m_counts:
            raise RuntimeError(f"{mname} faceVertexCounts missing from USDZ!")
        unique_counts = {c.strip() for c in m_counts.group(1).split(",") if c.strip()}
        if unique_counts != {"3"}:
            raise RuntimeError(f"Expected pure triangle mesh {mname}, found faceVertexCounts={unique_counts}")

    print(
        "  USDZ contract check PASSED: 23 Xforms (Root + Catbird + 21 child/mesh prims), "
        "8 materials, 0 DomeLights, all 16 meshes pure-triangle, custom lid normals verified."
    )

    if os.path.exists("/usr/bin/usdchecker"):
        res = subprocess.run(["/usr/bin/usdchecker", "-v", usdz_path], capture_output=True, text=True)
        print("  usdchecker -v output:")
        for line in (res.stdout + res.stderr).splitlines():
            print("    " + line)
        if res.returncode != 0:
            raise RuntimeError(f"usdchecker -v failed with exit code {res.returncode}")


def parse_args() -> argparse.Namespace:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    script_dir = os.path.dirname(os.path.abspath(__file__))
    default_out = os.path.normpath(
        os.path.join(script_dir, "..", "..", "Catbird", "Resources", "Models", "Catbird.usdz")
    )
    parser = argparse.ArgumentParser(description="Build v5 rigged Catbird USDZ.")
    parser.add_argument("--source", default=DEFAULT_SOURCE_BLEND, help="Path to read-only Catbird-realtime.blend")
    parser.add_argument("--output", default=default_out, help="Destination Catbird.usdz path")
    parser.add_argument("--save-blend", default=None, help="Optional path to save rigged .blend")
    parser.add_argument("--no-optimize", action="store_true", help="Keep unoptimized high-poly Head & Glints")
    return parser.parse_args(argv)


def main() -> None:
    args = parse_args()
    rig = build_rig_scene(source_blend=args.source, optimize=not args.no_optimize)

    tot_v = tot_p = tot_t = 0
    print("=== RIG MESH STATS ===")
    catbird = rig["catbird"]

    def iter_tree_meshes(ob):
        if ob.type == "MESH":
            yield ob
        for ch in ob.children:
            yield from iter_tree_meshes(ch)

    for ob in sorted(iter_tree_meshes(catbird), key=lambda o: o.name):
        me = ob.data
        me.calc_loop_triangles()
        v, p, t = len(me.vertices), len(me.polygons), len(me.loop_triangles)
        tot_v += v
        tot_p += p
        tot_t += t
        has_custom = getattr(me, "has_custom_normals", False)
        print(f"  {ob.name:14} verts={v:5d} polys={p:5d} tris={t:5d} custom_normals={has_custom}")
    print(f"  TOTAL          verts={tot_v:5d} polys={tot_p:5d} tris={tot_t:5d}")

    for gname in ("EyeLGlint", "EyeLGlint2", "EyeRGlint", "EyeRGlint2"):
        gv = np.array([v.co[:] for v in bpy.data.objects[gname].data.vertices])
        gr = np.linalg.norm(gv, axis=1)
        print(f"  RADIUS CHECK {gname:11}: r={gr.min():.6f}..{gr.max():.6f} (lift={gr.mean() - 0.040818:+.6f}m)")

    try:
        if args.save_blend:
            for img in bpy.data.images:
                if img.name == "catbird_head_color_baked":
                    img.pack()
            os.makedirs(os.path.dirname(os.path.abspath(args.save_blend)), exist_ok=True)
            bpy.ops.wm.save_as_mainfile(filepath=args.save_blend)
            print(f"SAVED BLEND: {args.save_blend}")

        export_usdz(args.output, rig["catbird"])
        verify_usdz(args.output)
    finally:
        for td in rig.get("_temp_dirs", []):
            if os.path.isdir(td):
                shutil.rmtree(td, ignore_errors=True)


if __name__ == "__main__":
    main()
