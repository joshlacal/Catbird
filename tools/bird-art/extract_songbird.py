"""Sample the approved Blender shape at frame one, before render subdivision."""

import sys

import bpy
import numpy as np

if "--" not in sys.argv or not sys.argv[-1].endswith(".npz"):
    raise SystemExit("Use -- body.npz after the Blender script name.")
scene = bpy.context.scene
scene.frame_set(1)
data = {"Face": np.array(bpy.data.objects["Look"].matrix_world)}
print("Face", data["Face"])
for obj in bpy.data.collections["01   /   Catbird"].objects:
    if obj.type != "MESH":
        continue
    for mod in obj.modifiers:
        if mod.type == "SUBSURF":
            mod.show_viewport = False
    if obj.name.startswith("Foot"):
        dec = obj.modifiers.new("Toes", "DECIMATE")
        dec.ratio = 0.16
    bpy.context.view_layer.update()
    mesh = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
    mesh.calc_loop_triangles()
    points = np.array([v.co[:] for v in mesh.vertices], dtype="f")
    normals = np.array([v.normal[:] for v in mesh.vertices], dtype="f")
    tris = np.array([f.vertices[:] for f in mesh.loop_triangles], dtype="i")
    part = np.array([t.material_index for t in mesh.loop_triangles])
    key = obj.name.replace(".", "").replace("Crown to rump", "Body")
    print(key, len(points), len(tris), points.min(0).round(4), points.max(0).round(4))
    data[key] = points
    data[key + "_n"] = normals
    data[key + "_t"] = tris
    data[key + "_m"] = part
np.savez(sys.argv[-1], **data)
