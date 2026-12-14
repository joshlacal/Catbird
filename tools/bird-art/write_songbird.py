"""Author a Y-up RealityKit asset using the existing Catbird facial rig."""

import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import numpy as np
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils, Vt

if len(sys.argv) != 4:
    raise SystemExit("Usage: write_songbird.py body.npz Face.usdz Catbird.usdz")
geo = np.load(sys.argv[1], allow_pickle=False)
face_file, out_file = [Path(x).resolve() for x in sys.argv[2:]]
if face_file == out_file:
    raise SystemExit("Provide a separate file for the generated songbird.")
base = "/Root/Catbird"
chest = np.array([0.0, 0.094, -0.140])
neck = np.array([0.0, -0.016, 0.017])
paint = "/Root/_materials/"
colors = {
    "Pearl": (0.544, 0.563, 0.583),
    "Charcoal": (0.042, 0.046, 0.053),
    "Mantle": (0.268, 0.314, 0.388),
    "Primaries": (0.077, 0.094, 0.132),
    "Rectrices": (0.043, 0.052, 0.076),
    "Cinnamon": (0.94, 0.223, 0.046),
    "Graphite": (0.049, 0.053, 0.064),
}


def group(path, position):
    obj = UsdGeom.Xform.Define(stage, path)
    obj.AddTranslateOp().Set(Gf.Vec3d(*map(float, position)))
    return obj


def mesh(path, label, origin, palette):
    obj = UsdGeom.Mesh.Define(stage, path)
    points = geo[label] - origin
    norm = geo[label + "_n"]
    faces = geo[label + "_t"]
    ids = geo[label + "_m"]
    obj.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(points.astype("f")))
    obj.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(norm))
    obj.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
    obj.CreateExtentAttr(
        Vt.Vec3fArray.FromNumpy(np.array([points.min(0), points.max(0)], "f"))
    )
    obj.CreateFaceVertexCountsAttr(Vt.IntArray.FromNumpy(np.full(len(faces), 3, "i")))
    obj.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(faces.flatten()))
    obj.CreateSubdivisionSchemeAttr("none")
    binder = UsdShade.MaterialBindingAPI.Apply(obj.GetPrim())
    if len(palette) == 1:
        binder.Bind(materials[palette[0]])
    else:
        for name in dict.fromkeys(palette):
            indices = np.flatnonzero(
                np.isin(ids, [i for i, n in enumerate(palette) if n == name])
            )
            sub = binder.CreateMaterialBindSubset(
                name, Vt.IntArray.FromNumpy(indices.astype("i"))
            )
            UsdShade.MaterialBindingAPI.Apply(sub.GetPrim()).Bind(materials[name])
        binder.SetMaterialBindSubsetsFamilyType(UsdGeom.Tokens.partition)
    return obj


def ease(x):
    t = np.clip(x, 0, 1)
    return t * t * (3 - 2 * t)


def mantle(path):
    # The face and the most forward rings of the continuous body share the
    # same pivot. The dovetail of the two weights ends before the wing tips.
    UsdSkel.Root.Define(stage, path)
    skel = UsdSkel.Skeleton.Define(stage, path + "/Skeleton")
    skel.CreateJointsAttr(["Spine", "Spine/Neck"])
    skel.CreateRestTransformsAttr([Gf.Matrix4d(1), Gf.Matrix4d(1)])
    skel.CreateBindTransformsAttr([Gf.Matrix4d(1), Gf.Matrix4d(1)])
    body = mesh(path + "/Plumage", "Body", neck, ["Pearl", "Charcoal"])
    _, y, z = geo["Body"].T
    w = ease((0.189 - y) / 0.151) * ease((z + 0.112) / 0.105)
    # Keep the cap and eye rims rigid throughout the entire look range.
    w = np.maximum(w, ease((z - 0.018) / 0.046) * ease((0.14 - y) / 0.060))
    indices = np.tile(np.array([0, 1], dtype="i"), len(w))
    weights = np.stack((1 - w, w), 1).flatten().astype("f")
    binding = UsdSkel.BindingAPI.Apply(body.GetPrim())
    binding.CreateSkeletonRel().SetTargets([skel.GetPath()])
    binding.CreateGeomBindTransformAttr().Set(Gf.Matrix4d(1))
    binding.CreateJointIndicesPrimvar(False, 2).Set(Vt.IntArray.FromNumpy(indices))
    binding.CreateJointWeightsPrimvar(False, 2).Set(Vt.FloatArray.FromNumpy(weights))


with TemporaryDirectory() as temp:
    folder = Path(temp)
    with ZipFile(face_file) as z:
        src = Path(z.extract(z.namelist()[0], folder))
        for name in z.namelist():
            if name.endswith("catbird_eye_glow.png"):
                z.extract(name, folder)
    stage = Usd.Stage.Open(str(src))
    if not stage.GetPrimAtPath(base + "/Head"):
        raise ValueError("The source must be the original face rig with a Head mesh.")
    layer = stage.GetRootLayer()
    stage.RemovePrim(base + "/Head")
    stage.RemovePrim(paint + "CatbirdHead")
    materials = {}
    for name, color in colors.items():
        material = UsdShade.Material.Define(stage, paint + name)
        shader = UsdShade.Shader.Define(stage, paint + name + "/Surface")
        shader.CreateIdAttr("UsdPreviewSurface")
        shader.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).Set(
            Gf.Vec3f(*color)
        )
        shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(1.0)
        if name == "Cinnamon":
            shader.CreateInput("emissiveColor", Sdf.ValueTypeNames.Color3f).Set(
                Gf.Vec3f(0.15, 0.021, 0.003)
            )
        material.CreateSurfaceOutput().ConnectToSource(
            shader.ConnectableAPI(), "surface"
        )
        materials[name] = material
    for prim in stage.Traverse():
        if "CatbirdLid/" in str(prim.GetPath()) and prim.HasAttribute(
            "inputs:diffuseColor"
        ):
            prim.GetAttribute("inputs:diffuseColor").Set(Gf.Vec3f(*colors["Pearl"]))

    sternum = base + "/Breast"
    group(sternum, chest)
    group(sternum + "/Collar", neck - chest)
    mantle(sternum + "/Collar/Skin")
    turn = sternum + "/Collar/HeadTurn"
    group(turn, [0, 0, 0])
    face = UsdGeom.Xform.Define(stage, turn + "/Face")
    M = geo["Face"].astype("d")
    M[:3, 3] -= neck
    face.AddTransformOp().Set(Gf.Matrix4d(*M.T.flatten().tolist()))
    for name in ("EyeL", "EyeR", "EyeSocketL", "EyeSocketR", "Beak"):
        old = base + "/" + name
        new = turn + "/Face/" + name
        Sdf.CopySpec(layer, old, layer, new)
        stage.RemovePrim(old)
        if name != "Beak":
            xf = UsdGeom.Xformable(stage.GetPrimAtPath(new))
            loc = next(
                (
                    op
                    for op in xf.GetOrderedXformOps()
                    if op.GetOpType() == UsdGeom.XformOp.TypeTranslate
                ),
                None,
            )
            offset = Gf.Vec3d(0, 0, -0.0018)
            if loc:
                loc.Set(loc.Get() + offset)
            else:
                xf.AddTranslateOp().Set(offset)
    for sign, suffix in [(-1, "R"), (1, "L")]:
        pivot = np.array([sign * 0.073, 0.026, -0.036])
        path = sternum + "/Wing" + suffix
        group(path, pivot - chest)
        mesh(
            path + "/Feathers",
            "Wing" + suffix,
            pivot,
            ["Mantle", "Primaries", "Primaries"],
        )
        leg = np.array([sign * 0.033, 0.094, -0.14])
        path = base + "/Foot" + suffix
        group(path, leg)
        mesh(path + "/Toes", "Foot" + suffix, leg, ["Graphite"])
    pivot = np.array([0, 0.22, -0.084])
    tail = sternum + "/Tail"
    group(tail, pivot - chest)
    for i in range(1, 6):
        mesh(
            tail + "/Tail" + str(i),
            "Tail" + str(i),
            pivot,
            ["Rectrices" if i % 2 else "Primaries"],
        )
    mesh(tail + "/Undertail", "Undertail", pivot, ["Cinnamon"])
    layer.Save()
    if not UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(str(src)), str(out_file)):
        raise RuntimeError("Unable to create the songbird USDZ.")
    print("Packaged", out_file, out_file.stat().st_size)
