"""Compact perch for the shared bird and launch art. Coordinates are in the camera's world frame."""

from pathlib import Path

import numpy as np
from PIL import Image
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdUtils, Vt
from scipy.interpolate import PchipInterpolator


def unit(vector):
    return vector / np.linalg.norm(vector, axis=-1, keepdims=True)


# Frozen rest transform from BirdSpinnerAssets and BirdSpinnerMotion.
geo = np.load("bird.npz")
c, s = np.cos(np.radians(52)), np.sin(np.radians(52))
a, b = np.cos(0.1), np.sin(0.1)
view = np.array([[c, -s, 0], [b * s, b * c, a], [-a * s, -a * c, b]])
lens = 375 / np.tan(np.radians(7.05 / 2))


def project(q):
    return q[..., :2] * [lens, -lens] / (11 - q[..., 2:]) + 375


def lift(x, y, z):
    return np.stack([(x - 375) * (11 - z) / lens, (375 - y) * (11 - z) / lens, z], -1)


pads = np.array([geo["FootR"][663:845].mean(0), geo["FootL"][668:850].mean(0)])
axis = unit(pads[1] - pads[0])
up = unit(np.cross(-np.cross([0, 0, 1], axis), axis))


def world(p):
    return (p - [0, -0.039895102, 0.0673754]) @ view.T / 0.6228543


bases = world(pads - up * np.array([0.0287, 0.02358])[:, None])


stage = Usd.Stage.CreateNew("Twig.usdc")
UsdGeom.SetStageMetersPerUnit(stage, 1)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
root = UsdGeom.Xform.Define(stage, "/Perch")
stage.SetDefaultPrim(root.GetPrim())


def group(name, offset):
    tr = UsdGeom.Xform.Define(stage, "/Perch/" + name)
    tr.AddTranslateOp().Set(Gf.Vec3d(*offset.tolist()))
    return tr.GetPath().pathString


def surface(name, color=None):
    path = "/Perch/Looks/" + name
    mat = UsdShade.Material.Define(stage, path)

    def shader(n, kind):
        sh = UsdShade.Shader.Define(stage, path + "/" + n)
        sh.CreateIdAttr(kind)
        return sh

    sh = shader("Matte", "UsdPreviewSurface")
    t = Sdf.ValueTypeNames
    base = sh.CreateInput("diffuseColor", t.Color3f)
    sh.CreateInput("roughness", t.Float).Set(0.87)
    if color:
        base.Set(Gf.Vec3f(*color))
    else:
        r = shader("UV", "UsdPrimvarReader_float2")
        r.CreateInput("varname", t.String).Set("st")
        tex = shader("Texture", "UsdUVTexture")
        tex.CreateInput("file", t.Asset).Set(Sdf.AssetPath("./" + name + ".png"))
        tex.CreateInput("sourceColorSpace", t.Token).Set("sRGB")
        tex.CreateInput("st", t.Float2).ConnectToSource(r.ConnectableAPI(), "result")
        for w in ["wrapS", "wrapT"]:
            tex.CreateInput(w, t.Token).Set("clamp")
        base.ConnectToSource(tex.CreateOutput("rgb", t.Float3))
    mat.CreateSurfaceOutput().ConnectToSource(sh.ConnectableAPI(), "surface")
    return mat


def mesh(path, points, mat, uv=None, flip=False):
    count, sides, _ = points.shape
    obj = UsdGeom.Mesh.Define(stage, path)
    p = points.reshape(-1, 3)
    idx = np.arange(len(p)).reshape(count, sides)[:-1, :-1].ravel()
    faces = (
        idx[:, None] + np.array([[0, sides, 1], [1, sides, sides + 1]])[:, None]
    ).reshape(-1, 3)
    if flip:
        faces = faces[:, ::-1].copy()
    n = unit(np.cross(np.gradient(points, axis=0), np.gradient(points, axis=1)))
    if flip:
        n *= -1
    if np.allclose(points[:, 0], points[:, -1]):
        n[:, 0] = n[:, -1] = unit(n[:, 0] + n[:, -1])
    assert np.all(np.isfinite(n))
    obj.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(p.astype("f")))
    obj.CreateExtentAttr(Vt.Vec3fArray.FromNumpy(np.array([p.min(0), p.max(0)], "f")))
    obj.CreateFaceVertexCountsAttr(Vt.IntArray.FromNumpy(np.full(len(faces), 3, "i")))
    obj.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(faces.astype("i").flatten()))
    obj.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(n.reshape(-1, 3).astype("f")))
    obj.SetNormalsInterpolation("vertex")
    obj.CreateSubdivisionSchemeAttr("none")
    if uv is not None:
        attr = UsdGeom.PrimvarsAPI(obj).CreatePrimvar(
            "st", Sdf.ValueTypeNames.TexCoord2fArray, "vertex"
        )
        attr.Set(Vt.Vec2fArray.FromNumpy(uv.reshape(-1, 2).astype("f")))
    UsdShade.MaterialBindingAPI.Apply(obj.GetPrim()).Bind(mat)


def cylinder(path, points, radii, mat, steps, uvx=None, wood=False):
    tangent = unit(np.gradient(points, axis=0))
    top = unit(np.cross([0, 0, 1], tangent))
    front = np.cross(tangent, top)
    phi = np.linspace(-np.pi, np.pi, steps + 1)[None, :, None]
    offset = top[:, None, :] * np.cos(phi) + front[:, None, :] * np.sin(phi)
    h = radii[:, None, None]
    uv = None
    if wood:
        u = uvx[:, None, None]
        h = h * (
            1
            + 0.024 * np.sin(phi * 3 + u * 13)
            + 0.012 * np.sin(phi * 5 - u * 17)
            + 0.008 * np.cos(phi * 6 + u * 5)
        )
        uv = np.stack(np.meshgrid(uvx, np.linspace(0, 1, steps + 1), indexing="ij"), -1)
    # parameter order is along the limb then around it
    mesh(path, points[:, None, :] + h * offset, mat, uv, flip=True)


# Preserve the two foot pads and the same radius under each toe.
sections = np.array(
    [
        [75, 611, -0.022, 0.10],
        [77, 610, -0.022, 10],
        [82, 608, -0.022, 18],
        [91, 605, -0.024, 22],
        [121, 597, -0.036, 23.0],
        [182, 588, -0.061, 24.5],
        [234, 591, -0.073, 22.6],
        [274, 602, -0.071, 21.4],
        [314, 612, -0.067, 20.5],
        [365, 626, -0.061, 17.9],
        [403, 637, -0.057, 16.6],
        [438, 646, -0.053, 16.2],
        [499, 655, -0.051, 13.1],
        [544, 653, -0.048, 11.2],
        [590, 645, -0.060, 9.1],
        [630, 629, -0.074, 6.6],
        [658, 621, -0.065, 4.5],
        [661, 620, -0.064, 3.5],
        [664, 619, -0.06, 0.15],
    ],
    float,
)
sections[[7, 10], :2] = project(bases)
sections[[7, 10], 2] = bases[:, 2]
x, y, z, r = sections.T
sample = PchipInterpolator(x, np.array([y, z, r]).T)
xx = np.unique(np.r_[x, np.linspace(75, 664, 84)])
yy, zz, rr = sample(xx).T
p = lift(xx, yy, zz)
u = (xx - 75) / (664 - 75)
cylinder("/Perch/Driftwood", p, rr * (11 - zz) / lens, surface("Satin"), 20, u, True)

# Quiet longitudinal variations in value, with soft local occlusion.
X = np.linspace(75, 664, 384)[None, :]
P = np.linspace(np.pi, -np.pi, 96)[:, None]
wave = 0.35 * np.cos(0.015 * X + P * 3) + 0.28 * np.sin(0.011 * X - P * 5)
grain = (
    1
    + 0.044 * wave
    + 0.021 * np.cos(11 * P + wave + 0.006 * X)
    + 0.01 * np.sin(20 * P + wave * 2 - 0.012 * X)
)
for pad in [274, 403]:
    grain *= 1 - 0.58 * np.exp(-(((X - pad - 4) / 30) ** 2) - ((P - 0.65) / 1.03) ** 2)
tone = np.clip(grain[:, :, None] ** 0.52 * [154, 133, 118], 0, 255)
Image.fromarray(tone.astype("uint8")).save("Satin.png")

# Asymmetric new growth, on the right. The pivot of each individual
# closed leaf is at the petiole, which remains attached throughout its arc.
wood = surface("Stem", (0.242, 0.197, 0.153))
shootOrigin = lift(536, 653, -0.048)
shoot = group("Sprig", shootOrigin)
t = np.linspace(0, 1, 26)
spine = lift(536 + 34 * t + 12 * t**2, 653 - 100 * t + 26 * t**2, -0.048 + 0.062 * t)
cylinder(shoot + "/Stem", spine - shootOrigin, 0.009 * (1 - t) ** 2 + 0.0020, wood, 12)


def leaf(name, start, tip, bow, width, roll, col):
    pos = spine[start]
    leafpath = group("Sprig/" + name, pos - shootOrigin)
    target = lift(*tip)
    direction = unit(target - pos)
    edge = unit(np.cross([0, 0, 1], direction))
    normal = np.cross(direction, edge)
    u = np.linspace(0, 1, 34)
    # Camber and a slow twist give each blade a different response to the sky.
    arch = np.sin(np.pi * u)
    center = (
        pos
        + (target - pos) * u[:, None]
        + arch[:, None] * (edge * bow + normal * 0.043)
    )
    w = width * (0.003 + arch**0.69) * (1.10 - 0.21 * u)
    rot = (roll + 0.87 * (u - 0.5))[:, None]
    side = edge * np.cos(rot) + normal * np.sin(rot)
    n = normal * np.cos(rot) - edge * np.sin(rot)
    phi = np.linspace(0, 2 * np.pi, 17)[None, :, None]
    pts = center[:, None] + w[:, None, None] * (
        side[:, None] * np.cos(phi)
        + n[:, None] * (0.091 * np.sin(phi) - 0.38 * np.cos(phi) ** 2)
    )
    mesh(leafpath + "/Blade", pts - pos, surface(name, col), flip=True)


leaf("Laurel", 24, (567, 487, 0.052), 0.016, 0.038, 0.18, (0.151, 0.309, 0.237))
leaf("Reed", 13, (654, 555, 0.078), 0.020, 0.036, -0.19, (0.096, 0.221, 0.181))
stage.GetRootLayer().Save()
if not UsdUtils.CreateNewUsdzPackage("Twig.usdc", str(Path("Twig.usdz").resolve())):
    raise RuntimeError("Could not package the compact perch")
