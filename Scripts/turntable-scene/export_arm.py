"""Exports what the app needs to draw the tonearm live, in 3D, over the room.

    /Applications/Blender.app/Contents/MacOS/Blender -b <scene.blend> \
        --python Scripts/turntable-scene/export_arm.py -- <out dir> [preview]

Writes into <out dir>:

- arm-model.json   the camera (placement and projection, lens shift and all),
                   the arm's pivot and its parts' triangles in the pivot's
                   own space, the deck's surfaces the arm's shadow falls on,
                   the parts of the pillar that hide the arm's root, and the
                   lights that throw its shadow by day and by night.
                   Everything is in Blender's world space, metres, Z up.
- day/environment.jpg, night/environment.jpg
                   the room seen from where the arm sits, an equirectangular
                   panorama with the arm hidden, which lights the arm and
                   gives it something to reflect.
"""

import json
import math
import os
import sys

import bpy
from mathutils import Euler, Matrix, Vector

args = sys.argv[sys.argv.index("--") + 1:]
OUT = args[0]
PREVIEW = "preview" in args
os.makedirs(OUT, exist_ok=True)

scene = bpy.context.scene
objects = bpy.data.objects
rig = objects["ArmRig"]
arm_parts = [o for o in objects if o.parent == rig]
CATCHERS = ["Record", "Platter", "Plinth", "ConsoleTop", "Hub"]
OCCLUDERS = ["Pillar", "Collar"]

W = scene.render.resolution_x
H = scene.render.resolution_y


def flat(matrix):
    """Column-major, as SceneKit and simd expect."""
    return [round(matrix[r][c], 7) for c in range(4) for r in range(4)]


def triangles(obj, to_space):
    """The evaluated mesh, modifiers and all, as unshared triangle corners
    with their shading normals, in `to_space`."""
    depsgraph = bpy.context.evaluated_depsgraph_get()
    evaluated = obj.evaluated_get(depsgraph)
    mesh = evaluated.to_mesh()
    mesh.calc_loop_triangles()
    matrix = to_space @ obj.matrix_world
    normal_matrix = matrix.to_3x3().inverted().transposed()
    corner_normals = mesh.corner_normals
    positions, normals = [], []
    for tri in mesh.loop_triangles:
        for loop in tri.loops:
            p = matrix @ mesh.vertices[mesh.loops[loop].vertex_index].co
            n = (normal_matrix @ corner_normals[loop].vector).normalized()
            positions += [round(v, 5) for v in p]
            normals += [round(v, 4) for v in n]
    evaluated.to_mesh_clear()
    return {"name": obj.name, "positions": positions, "normals": normals}


# The arm at zero: no swing, no lift.
rig.rotation_mode = "XYZ"
rig.rotation_euler = Euler((0, 0, 0), "XYZ")
bpy.context.view_layer.update()
to_rig = rig.matrix_world.inverted()

camera = scene.camera
depsgraph = bpy.context.evaluated_depsgraph_get()
projection = camera.calc_matrix_camera(depsgraph, x=W, y=H)


def light(name):
    obj = objects[name]
    data = obj.data
    direction = obj.matrix_world.to_3x3() @ Vector((0, 0, -1))
    return {
        "name": name,
        "type": data.type.lower(),
        "position": [round(v, 5) for v in obj.matrix_world.translation],
        "direction": [round(v, 5) for v in direction.normalized()],
        "color": [round(v, 4) for v in data.color],
        "energy": data.energy,
        "size": getattr(data, "size", 0) or getattr(data, "shadow_soft_size", 0),
    }


model = {
    "camera": {
        "size": [W, H],
        "transform": flat(camera.matrix_world.normalized()),
        "projection": flat(projection),
    },
    "pivot": [round(v, 5) for v in rig.matrix_world.translation],
    "parts": [triangles(o, to_rig) for o in arm_parts if o.type == "MESH"],
    "catchers": [triangles(objects[n], Matrix.Identity(4)) for n in CATCHERS if n in objects],
    "occluders": [triangles(objects[n], Matrix.Identity(4)) for n in OCCLUDERS if n in objects],
    "lights": {
        # What throws the arm's shadow: the lamp at night, the window by day.
        "night": [light("Bulb")],
        "day": [light("DayWindow"), light("DaySun")],
    },
}
with open(os.path.join(OUT, "arm-model.json"), "w") as f:
    json.dump(model, f, separators=(",", ":"))


# MARK: - Environment

def set_variant(name):
    night = name == "night"
    for o in bpy.data.collections["Night"].objects:
        o.hide_render = not night
    for o in bpy.data.collections["Day"].objects:
        o.hide_render = night
    bpy.data.materials["Opal"].node_tree.nodes["Principled BSDF"].inputs["Emission Strength"].default_value = 2.2 if night else 0.0
    background = scene.world.node_tree.nodes["Background"]
    background.inputs["Color"].default_value = (0.02, 0.025, 0.04, 1) if night else (0.55, 0.62, 0.72, 1)
    background.inputs["Strength"].default_value = 0.05 if night else 0.2
    scene.view_settings.exposure = 0.7 if night else -0.45


for o in arm_parts:
    o.hide_render = True

probe_data = bpy.data.cameras.new("Probe")
probe_data.type = "PANO"
probe_data.panorama_type = "EQUIRECTANGULAR"
probe = bpy.data.objects.new("Probe", probe_data)
scene.collection.objects.link(probe)
# Halfway along the arm, a little above it. Pointing along +Y with Z up,
# so the panorama's centre looks at the wall behind the deck.
reach = Vector((math.sin(math.radians(-35)), -math.cos(math.radians(-35)), 0)) * 0.11
probe.location = rig.matrix_world.translation + reach + Vector((0, 0, 0.01))
probe.rotation_mode = "XYZ"
probe.rotation_euler = Euler((math.radians(90), 0, 0), "XYZ")
scene.camera = probe

render = scene.render
render.resolution_x, render.resolution_y = (512, 256) if PREVIEW else (1024, 512)
render.resolution_percentage = 100
render.film_transparent = False
render.use_border = False
render.image_settings.file_format = "JPEG"
render.image_settings.quality = 90
scene.cycles.samples = 64 if PREVIEW else 256

for variant in ("day", "night"):
    set_variant(variant)
    os.makedirs(os.path.join(OUT, variant), exist_ok=True)
    render.filepath = os.path.join(OUT, variant, "environment.jpg")
    bpy.ops.render.render(write_still=True)

print("EXPORTED", len(model["parts"]), "parts")
