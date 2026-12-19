# /// script
# dependencies = ["numpy", "pillow", "usd-core"]
# ///
"""Pack the extracted Catbird sculpt into the articulated RealityKit model.

Reads `bird.npz` and `glow.png`, as written by `extract.py` in the art
folder's `Perch/Export`, and writes `Catbird.usdz`.

    uv run tools/bird-art/pack_rig.py --source "$ART/Perch/Export" \\
        --output Catbird/Resources/Models/Catbird.usdz

The standing pose is vertex-for-vertex the earlier model. What changes is
how it comes apart:

* Each leg is three rigid pieces on real joints (`LegL/Shank/Foot`), so the
  feet can stay on the perch while the breast moves, and fold in the air.
* `FlightL` and `FlightR` are spread wings on the shoulder pivots, with a
  wrist (`Hand`). They rest hidden. `BirdBodyRig` shows them for a wingbeat
  and hides the folded wings.

Sculpt axes, as in every prim under `/Root/Catbird`: +X is the bird's left,
-Y is forward and +Z is up.
"""

from __future__ import annotations

import argparse
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils, Vt

T = Sdf.ValueTypeNames


def unit(v):
    return v / np.linalg.norm(v, axis=-1, keepdims=True)


def pos(x, y, z):
    """A point picked on the 1240-pixel side elevation, in sculpt units."""
    return np.array([y, 620 - x, 720 - z]) * 0.00064


# MARK: Feet


def tube(points, widths, sides=10):
    tangent = unit(np.gradient(points, axis=0))
    normal = unit(np.cross(tangent, [0.52, -0.80, -0.285]))
    second = np.cross(tangent, normal)
    theta = np.arange(sides)[:, None] * (2 * np.pi / sides)
    rings = normal[:, None, :] * np.cos(theta) + second[:, None, :] * np.sin(theta)
    verts = points[:, None, :] + rings * widths[:, None, None]
    faces = []
    for row in range(len(points) - 1):
        for col in range(sides):
            a = row * sides + col
            b = row * sides + (col + 1) % sides
            faces.extend(((a, b, a + sides), (b, b + sides, a + sides)))
    for k in range(1, sides - 1):
        j = (len(points) - 1) * sides
        faces.extend(((0, k + 1, k), (j, j + k, j + k + 1)))
    slope = np.gradient(widths) / np.linalg.norm(np.gradient(points, axis=0), axis=1)
    normals = unit(rings - tangent[:, None, :] * slope[:, None, None])
    return verts.reshape(-1, 3), normals.reshape(-1, 3), np.array(faces)


# First vertex of the tarsus, of the round toe joint, and of the sculpted
# toes that `curl` replaces, in the extracted `FootR` and `FootL`.
LEG_PARTS = {"FootR": (468, 663, 845), "FootL": (474, 668, 850)}


def curl(geo):
    """Wrap the toes around a round limb, keeping the original leg and joint."""
    pads = [geo[k][a:b].mean(0) for k, (_, a, b) in LEG_PARTS.items()]
    axis = unit(pads[1] - pads[0])
    outward = unit(np.cross([0, 0, 1], axis)) * -1
    up = unit(np.cross(outward, axis))
    for (key, (_, _, stop)), pad, radius in zip(LEG_PARTS.items(), pads, (0.024, 0.01888)):
        vertices, normals = geo[key][:stop], geo[key + "_n"][:stop]
        keep = geo[key + "_t"].max(1) < stop
        faces, mat = geo[key + "_t"][keep], geo[key + "_m"][keep]
        # The opposing hallux hooks back. Three front toes spread along the
        # grain before curling over the same cross-section at the tips.
        toes = [(-0.032, -0.66, 0.9), (-0.010, 1.77, 0.94), (0.013, 2.13, 1), (0.034, 1.69, 0.93)]
        for offset, angle, weight in toes:
            t = np.linspace(0, 1, 19)
            bend = (angle * t)[:, None]
            spread = (1 - (1 - t) ** 3)[:, None]
            width = weight * np.interp(
                t,
                [0, 0.19, 0.36, 0.47, 0.64, 0.75, 0.82, 0.94, 1],
                [0.0054, 0.0049, 0.004, 0.0044, 0.0036, 0.0037, 0.0027, 0.0015, 0.00012],
            )
            r = radius + width[:, None]
            points = (
                pad
                - up * (radius + 0.0047)
                + axis * offset * spread
                + r * (up * np.cos(bend) + outward * np.sin(bend))
            )
            v, n, f = tube(points, width)
            faces = np.vstack([faces, f + len(vertices)])
            vertices = np.vstack([vertices, v])
            normals = np.vstack([normals, n])
            mat = np.r_[mat, np.zeros(len(f), dtype=mat.dtype)]
        geo[key] = vertices.astype("f")
        geo[key + "_n"] = normals.astype("f")
        geo[key + "_t"] = faces.astype("i")
        geo[key + "_m"] = mat


def split_leg(geo, side):
    """Cut a curled leg into thigh, shank and foot. Returns the three pivots."""
    key = "Foot" + side
    shank, joint, toes = LEG_PARTS[key]
    points, faces = geo[key], geo[key + "_t"]
    pad = points[joint:toes].mean(0)
    # The ankle is the end of the tarsus farthest from the toes. The knee is
    # the end of the feathered tibia farthest from the ankle, inside the belly.
    tarsus = points[shank:joint]
    reach = np.linalg.norm(tarsus - pad, axis=1)
    ankle = tarsus[reach > np.quantile(reach, 0.85)].mean(0)
    tibia = points[:shank]
    reach = np.linalg.norm(tibia - ankle, axis=1)
    knee = tibia[reach > np.quantile(reach, 0.9)].mean(0)
    for name, lo, hi in (("Thigh", 0, shank), ("Shank", shank, joint), ("Foot", joint, len(points))):
        own = (faces.min(1) >= lo) & (faces.max(1) < hi)
        assert own.sum() == ((faces >= lo) & (faces < hi)).any(1).sum(), "a face spans two leg pieces"
        out = name + side
        geo[out] = points[lo:hi]
        geo[out + "_n"] = geo[key + "_n"][lo:hi]
        geo[out + "_t"] = faces[own] - lo
        geo[out + "_m"] = geo[key + "_m"][own]
    return knee, ankle, pad


# MARK: Flight wings


def feather(root, toward, length, width, lift, rings=9, sides=8):
    """A flat, round-ended vane from `root` along `toward`, cambered upward."""
    toward = unit(np.asarray(toward, float))
    across = unit(np.cross([0, 0, 1], toward))
    u = np.linspace(0, 1, rings)
    half = width * np.sqrt(np.clip(1 - (2 * u - 1.06) ** 4 / 1.26, 0.02, 1)) * (0.55 + 0.45 * np.minimum(1, u / 0.25))
    half[-1] *= 0.35
    thick = 0.0042 * (1 - 0.55 * u)
    theta = np.arange(sides) * (2 * np.pi / sides)
    spine = root + toward * (length * u)[:, None] + np.array([0, 0, 1.0]) * (lift * np.sin(np.pi * u * 0.9))[:, None]
    ring = across[None, None, :] * (half[:, None] * np.cos(theta))[:, :, None]
    ring = ring + np.array([0, 0, 1.0]) * (thick[:, None] * np.sin(theta))[:, :, None]
    # A shallow arch across the vane keeps the edges from reading as paper.
    ring[:, :, 2] -= (0.10 * half[:, None] * np.cos(theta) ** 2)
    verts = (spine[:, None, :] + ring).reshape(-1, 3)
    normals = unit(
        across[None, None, :] * (thick[:, None] * np.cos(theta))[:, :, None]
        + np.array([0, 0, 1.0]) * (half[:, None] * np.sin(theta))[:, :, None]
    ).reshape(-1, 3)
    faces = []
    for row in range(rings - 1):
        for col in range(sides):
            a = row * sides + col
            b = row * sides + (col + 1) % sides
            faces.extend(((a, b, a + sides), (b, b + sides, a + sides)))
    last = (rings - 1) * sides
    for k in range(1, sides - 1):
        faces.extend(((0, k + 1, k), (last, last + k, last + k + 1)))
    return verts, normals, np.array(faces)


def pad_mesh(a, b, chord, height, rings=8, sides=10):
    """The feathered arm: a soft spindle from `a` to `b`, as wide as `chord`."""
    span = unit(b - a)
    aft = unit(np.cross([0, 0, 1], span)) * (1 if span[0] > 0 else -1)
    u = np.linspace(0, 1, rings)
    bulge = np.sqrt(np.clip(1 - (2 * u - 1) ** 4, 0.03, 1))
    theta = np.arange(sides) * (2 * np.pi / sides)
    spine = a + (b - a) * u[:, None]
    ring = aft[None, None, :] * (chord * bulge[:, None] * np.cos(theta))[:, :, None]
    ring = ring + np.array([0, 0, 1.0]) * (height * bulge[:, None] * np.sin(theta))[:, :, None]
    verts = (spine[:, None, :] + ring).reshape(-1, 3)
    normals = unit(
        aft[None, None, :] * (height * np.cos(theta))[None, :, None]
        + np.array([0, 0, 1.0]) * (chord * np.sin(theta))[None, :, None]
        + np.zeros((rings, 1, 1))
    ).reshape(-1, 3)
    faces = []
    for row in range(rings - 1):
        for col in range(sides):
            p = row * sides + col
            q = row * sides + (col + 1) % sides
            faces.extend(((p, q, p + sides), (q, q + sides, p + sides)))
    last = (rings - 1) * sides
    for k in range(1, sides - 1):
        faces.extend(((0, k + 1, k), (last, last + k, last + k + 1)))
    faces = np.array(faces)
    if np.dot(np.cross(span, aft), [0, 0, 1]) < 0:
        faces = faces[:, ::-1]
    return verts, normals, faces


WING_ARM = 0.142
WING_SECONDARIES = [  # distance along the arm, sweep from aft toward the tip, length
    (0.004, 0.02, 0.150),
    (0.036, 0.07, 0.160),
    (0.068, 0.12, 0.170),
    (0.100, 0.19, 0.180),
    (0.130, 0.27, 0.190),
]
WING_PRIMARIES = [  # sweep from aft toward the tip, length
    (0.38, 0.202),
    (0.56, 0.222),
    (0.76, 0.240),
    (0.97, 0.248),
    (1.17, 0.234),
    (1.35, 0.204),
]


def build_wing(geo, side, shoulder):
    """Spread left wing in the sculpt's frame, mirrored for the right."""
    sign = 1.0 if side == "L" else -1.0
    span = np.array([sign, 0.0, 0.0])
    aft = np.array([0.0, 1.0, 0.0])
    wrist = shoulder + span * WING_ARM + aft * -0.012

    def gather(parts):
        verts, normals, faces, ids = [], [], [], []
        count = 0
        for index, (v, n, f, material) in enumerate(parts):
            # Shingle the vanes so the nearer one always sits above.
            v = v + np.array([0, 0, -0.0016]) * index
            if sign < 0:
                f = f[:, ::-1]
            verts.append(v)
            normals.append(n)
            faces.append(f + count)
            ids.append(np.full(len(f), material))
            count += len(v)
        return (
            np.vstack(verts).astype("f"),
            np.vstack(normals).astype("f"),
            np.vstack(faces).astype("i"),
            np.concatenate(ids).astype("i"),
        )

    arm = [pad_mesh(shoulder - span * 0.012 + aft * -0.004, wrist + span * 0.02, 0.050, 0.015) + (0,)]
    for index, (along, sweep, length) in enumerate(WING_SECONDARIES):
        root = shoulder + span * along + aft * 0.006
        toward = aft * np.cos(sweep) + span * np.sin(sweep)
        arm.append(feather(root, toward, length, 0.025, 0.008) + (1 + index % 2,))
    hand = [pad_mesh(wrist - span * 0.018, wrist + span * 0.06 + aft * 0.004, 0.032, 0.011) + (0,)]
    for index, (sweep, length) in enumerate(WING_PRIMARIES):
        root = wrist + span * 0.012 * index / len(WING_PRIMARIES) + aft * 0.004
        toward = aft * np.cos(sweep) + span * np.sin(sweep)
        hand.append(feather(root, toward, length, 0.022, 0.009) + (1 + (index + 1) % 2,))
    for label, parts in (("Arm", arm), ("Hand", hand)):
        v, n, f, m = gather(parts)
        geo[label + side] = v
        geo[label + side + "_n"] = n
        geo[label + side + "_t"] = f
        geo[label + side + "_m"] = m
    return wrist


# MARK: Stage


def build(source: Path, output: Path, work: Path) -> None:
    geo = dict(np.load(source / "bird.npz"))
    curl(geo)
    base = "/Root/Catbird"
    chest = pos(625, 0, 716)
    neck = geo["neckP"]
    stage = Usd.Stage.CreateNew(str(work / "Catbird.usdc"))
    UsdGeom.SetStageMetersPerUnit(stage, 1)
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    root = UsdGeom.Xform.Define(stage, "/Root")
    root.AddRotateXYZOp().Set((-90, 0, 0))
    stage.SetDefaultPrim(root.GetPrim())
    UsdGeom.Xform.Define(stage, base)
    UsdGeom.Scope.Define(stage, "/Root/Looks")
    materials = {}

    def material(name, col, rough=0.86, image=None, emit=None):
        path = "/Root/Looks/" + name
        mat = UsdShade.Material.Define(stage, path)

        def node(n, kind):
            shader = UsdShade.Shader.Define(stage, path + "/" + n)
            shader.CreateIdAttr(kind)
            return shader

        surface = node("Surface", "UsdPreviewSurface")
        diffuse = surface.CreateInput("diffuseColor", T.Color3f)
        surface.CreateInput("roughness", T.Float).Set(rough)
        if image:
            read = node("UV", "UsdPrimvarReader_float2")
            read.CreateInput("varname", T.String).Set("st")
            tex = node("Color", "UsdUVTexture")
            tex.CreateInput("file", T.Asset).Set(Sdf.AssetPath("./" + image))
            tex.CreateInput("sourceColorSpace", T.Token).Set("sRGB")
            for n in ["wrapS", "wrapT"]:
                tex.CreateInput(n, T.Token).Set("clamp")
            tex.CreateInput("st", T.Float2).ConnectToSource(read.ConnectableAPI(), "result")
            rgb = tex.CreateOutput("rgb", T.Float3)
            diffuse.ConnectToSource(rgb)
            if name == "CatbirdEye":
                surface.CreateInput("emissiveColor", T.Color3f).ConnectToSource(rgb)
        else:
            diffuse.Set(Gf.Vec3f(*col))
        if emit:
            surface.CreateInput("emissiveColor", T.Color3f).Set(Gf.Vec3f(*emit))
        mat.CreateSurfaceOutput().ConnectToSource(surface.ConnectableAPI(), "surface")
        materials[name] = mat

    # Interpolate signed distance to the crown edge with a small, antialiased color ramp.
    u = np.linspace(-26, 26, 256)
    f = np.clip((u + 3.7) / 7.4, 0, 1)[:, None]
    f = f * f * (3 - 2 * f)
    linear = np.array([0.405, 0.46, 0.522]) * (1 - f) + np.array([0.077, 0.084, 0.098]) * f
    cap = np.uint8(255 * (1.055 * linear ** (1 / 2.4) - 0.055))
    Image.fromarray(np.tile(cap[None, :, :], (8, 1, 1))).save(work / "cap.png")
    (work / "glow.png").write_bytes((source / "glow.png").read_bytes())
    material("Plumage", None, image="cap.png")
    material("CatbirdEye", None, 0.19, image="glow.png")
    material("CatbirdGlint", (1, 1, 1), 0.33, emit=(1, 1, 1))
    plain = dict(
        Mantle=(0.325, 0.37, 0.447),
        Smoke=(0.183, 0.202, 0.26),
        Graphite=(0.093, 0.104, 0.139),
        Primaries=(0.106, 0.123, 0.165),
        Charcoal=(0.022, 0.026, 0.033),
        Pearl=(0.405, 0.46, 0.522),
        Upper=(0.09, 0.098, 0.122),
        Lower=(0.061, 0.073, 0.105),
        Mouth=(0.067, 0.016, 0.021),
        Slate=(0.177, 0.193, 0.242),
        Shadow=(0.122, 0.137, 0.184),
    )
    for name, col in plain.items():
        material(name, col)
    material("Cinnamon", (0.77, 0.235, 0.07), emit=(0.12, 0.019, 0.002))

    def uv(obj, values, mode):
        pv = UsdGeom.PrimvarsAPI(obj).CreatePrimvar("st", T.TexCoord2fArray, mode)
        pv.Set(Vt.Vec2fArray.FromNumpy(np.ascontiguousarray(values, dtype="f")))

    def group(path, position):
        obj = UsdGeom.Xform.Define(stage, path)
        obj.AddTranslateOp().Set(Gf.Vec3d(*map(float, position)))
        return obj

    def mesh(path, label, origin, palette):
        obj = UsdGeom.Mesh.Define(stage, path)
        points = geo[label] - origin
        faces = geo[label + "_t"]
        ids = geo[label + "_m"]
        obj.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(points.astype("f")))
        obj.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(geo[label + "_n"]))
        obj.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
        obj.CreateExtentAttr(Vt.Vec3fArray.FromNumpy(np.array([points.min(0), points.max(0)], "f")))
        obj.CreateFaceVertexCountsAttr(Vt.IntArray.FromNumpy(np.full(len(faces), 3, "i")))
        obj.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(faces.flatten()))
        obj.CreateSubdivisionSchemeAttr("none")
        binder = UsdShade.MaterialBindingAPI.Apply(obj.GetPrim())
        used = [name for index, name in enumerate(palette) if np.any(ids == index)]
        if len(dict.fromkeys(used)) <= 1:
            binder.Bind(materials[(used or palette)[0]])
        else:
            for name in dict.fromkeys(used):
                indices = np.flatnonzero(np.isin(ids, [i for i, n in enumerate(palette) if n == name]))
                sub = binder.CreateMaterialBindSubset(name, Vt.IntArray.FromNumpy(indices.astype("i")))
                UsdShade.MaterialBindingAPI.Apply(sub.GetPrim()).Bind(materials[name])
            binder.SetMaterialBindSubsetsFamilyType(UsdGeom.Tokens.partition)
        return obj

    def mantle(path):
        # The face and the most forward rings of the continuous body share the
        # same pivot. The dovetail of the two weights ends before the wing tips.
        UsdSkel.Root.Define(stage, path)
        skel = UsdSkel.Skeleton.Define(stage, path + "/Skeleton")
        skel.CreateJointsAttr(["Spine", "Spine/Neck"])
        skel.CreateRestTransformsAttr([Gf.Matrix4d(1), Gf.Matrix4d(1)])
        skel.CreateBindTransformsAttr([Gf.Matrix4d(1), Gf.Matrix4d(1)])
        body = mesh(path + "/Plumage", "Body", neck, ["Plumage"])
        w = geo["weights"]
        uv(body, np.stack((geo["mask"] / 52 + 0.5, np.full(len(w), 0.5)), 1), "vertex")
        indices = np.tile(np.array([0, 1], dtype="i"), len(w))
        weights = np.stack((1 - w, w), 1).flatten().astype("f")
        binding = UsdSkel.BindingAPI.Apply(body.GetPrim())
        binding.CreateSkeletonRel().SetTargets([skel.GetPath()])
        binding.CreateGeomBindTransformAttr().Set(Gf.Matrix4d(1))
        binding.CreateJointIndicesPrimvar(False, 2).Set(Vt.IntArray.FromNumpy(indices))
        binding.CreateJointWeightsPrimvar(False, 2).Set(Vt.FloatArray.FromNumpy(weights))

    def quat(R):
        return Gf.Matrix3d(*R.T.flatten().tolist()).ExtractRotation().GetQuat()

    stern = base + "/Breast"
    group(stern, chest)
    collar = stern + "/Collar"
    group(collar, neck - chest)
    mantle(collar + "/Skin")
    group(collar + "/HeadTurn", [0] * 3)
    face = collar + "/HeadTurn/Face"
    group(face, [0] * 3)

    def oriented(path, key, P, R, mat):
        g = group(path, P - neck)
        g.AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(quat(R))
        geo[key] = ((geo[key] - P) @ R).astype("f")
        geo[key + "_n"] = (geo[key + "_n"] @ R).astype("f")
        mesh(path + "/Surface", key, np.zeros(3), [mat])

    for side, sign in [("L", 1), ("R", -1)]:
        pivot = pos(670, 113 * sign, 620)
        wing = stern + "/Wing" + side
        group(wing, pivot - chest)
        mesh(wing + "/Shoulder", "Cover" + side, pivot, ["Mantle"])
        mesh(wing + "/Tips", "Prim" + side, pivot, ["Primaries"])

        # The spread wing shares the shoulder. It rests too small to see
        # until the rig takes over its visibility.
        wrist = build_wing(geo, side, pivot)
        flight = stern + "/Flight" + side
        group(flight, pivot - chest).AddScaleOp().Set((0.001,) * 3)
        mesh(flight + "/Arm", "Arm" + side, pivot, ["Mantle", "Slate", "Shadow"])
        group(flight + "/Hand", wrist - pivot)
        mesh(flight + "/Hand/Primaries", "Hand" + side, wrist, ["Mantle", "Slate", "Shadow"])

        knee, ankle, pad = split_leg(geo, side)
        leg = base + "/Leg" + side
        group(leg, knee)
        mesh(leg + "/Thigh", "Thigh" + side, knee, ["Graphite", "Smoke"])
        group(leg + "/Shank", ankle - knee)
        mesh(leg + "/Shank/Tarsus", "Shank" + side, ankle, ["Graphite", "Smoke"])
        group(leg + "/Shank/Foot", pad - ankle)
        mesh(leg + "/Shank/Foot/Digits", "Foot" + side, pad, ["Graphite", "Smoke"])

        eye = "Eye" + side
        P = geo["center" + side]
        R = geo["axis" + side]
        sock = face + "/EyeSocket" + side
        group(sock, [0] * 3)
        globe = mesh(sock + "/" + eye, eye, neck, ["CatbirdEye"])
        uv(globe, geo[eye + "_uv"], "faceVarying")
        gaze = sock + "/" + eye + "Gaze"
        group(gaze, P - neck).AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(quat(R))
        for k in (eye + "Glint", eye + "Glint2"):
            geo[k] = ((geo[k] - P) @ R).astype("f")
            geo[k + "_n"] = (geo[k + "_n"] @ R).astype("f")
            mesh(gaze + "/" + k, k, np.zeros(3), ["CatbirdGlint"])
        for k in ("LidUpper" + side, "LidLower" + side):
            oriented(sock + "/" + k, k, geo[k + "_origin"], geo[k + "_R"], "Pearl")
        for k in ("SquintArc" + side, "BlinkArc" + side):
            if k.startswith("Blink"):
                geo[k + "_t"] = geo[k + "_t"][:, ::-1].copy()
                geo[k + "_n"] = -geo[k + "_n"]
            group(sock + "/" + k, P - neck).AddScaleOp().Set((0.001,) * 3)
            mesh(sock + "/" + k + "/Line", k, P, ["Charcoal"])

    pivot = pos(454, 0, 592)
    tail = stern + "/Tail"
    group(tail, pivot - chest)
    for k, c in [("Rump", "Smoke"), ("Chestnut", "Cinnamon")]:
        mesh(tail + "/" + k, k, pivot, [c])
    # Each of the seven tail feathers is one connected shell in the packed fan.
    # Weight the alternating vanes separately to keep their tips clear at icon sizes.
    edges = geo["Fan_t"]
    parent = np.arange(len(geo["Fan"]))

    def root_index(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for a, b, c in edges:
        parent[root_index(a)] = parent[root_index(b)]
        parent[root_index(b)] = parent[root_index(c)]
    component = np.array([root_index(i) for i in edges[:, 0]])
    labels = sorted(np.unique(component), key=lambda i: geo["Fan"][edges[component == i], 0].mean())
    assert len(labels) == 7
    geo["Fan_m"] = np.array([labels.index(i) % 2 for i in component], "i")
    mesh(tail + "/Fan", "Fan", pivot, ["Slate", "Shadow"])

    jaw = face + "/Beak"
    group(jaw, [0] * 3)
    P = geo["jawP"]
    R = geo["jawR"]
    for k, c in [("BeakUpper", "Upper"), ("BeakLower", "Lower")]:
        group(jaw + "/" + k, P - neck).AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(quat(R))
        geo[k] = ((geo[k] - P) @ R).astype("f")
        geo[k + "_n"] = (geo[k + "_n"] @ R).astype("f")
        mesh(jaw + "/" + k + "/Bill", k, np.zeros(3), [c, "Mouth"])
    mesh(jaw + "/Lining", "Throat", neck, ["Mouth"])
    stage.GetRootLayer().Save()
    output.parent.mkdir(parents=True, exist_ok=True)
    assert UsdUtils.CreateNewUsdzPackage(str(work / "Catbird.usdc"), str(output))
    print(output, output.stat().st_size)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--source", type=Path, default=Path.cwd(), help="folder with bird.npz and glow.png")
    parser.add_argument("--output", type=Path, default=Path("Catbird.usdz"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        build(args.source.resolve(), args.output.resolve(), Path(folder))


if __name__ == "__main__":
    main()
