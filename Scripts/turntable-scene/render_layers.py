"""Renders the layers the app composites into the immersive turntable view.

    /Applications/Blender.app/Contents/MacOS/Blender -b <scene.blend> \
        --python Scripts/turntable-scene/render_layers.py -- <out dir> [preview] [day|night]

Renders the room once lit by day and once by night, into <out dir>/day and
<out dir>/night (or only the variant named), each holding:

- background.jpg   the room and deck without the moving arm. The sleeve is
                   blank card and the record label a dark disc; the app lays
                   the cover over both.
- sleeve-light.png the sleeve alone, white, lit exactly as in the room, on
                   transparency. The app multiplies the cover by it.
- label-light.png  the same for the record label.
- arm-NN.png       the moving part of the tonearm at each angle in
                   `layout.json`, with its shadow, cropped to one shared
                   rectangle.
- poster-light.png the framed print on the wall, for the artist's photo.
- bin-NN.png       each record in the bin, for albums by similar artists.
- spindle.png      the spindle, which goes back over the label.

and <out dir>/layout.json, the pixel positions both variants share: the
sleeve's, label's, poster's and bin records' corners, each layer's
rectangle, the arm crop, and the angles.

`preview` renders at half size with fewer samples.
"""

import json
import math
import os
import sys

import bpy
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Euler, Vector

args = sys.argv[sys.argv.index("--") + 1:]
ROOT = args[0]
PREVIEW = "preview" in args
VARIANTS = [v for v in ("day", "night") if v in args] or ["day", "night"]
os.makedirs(ROOT, exist_ok=True)
OUT = ROOT

scene = bpy.context.scene
render = scene.render
if PREVIEW:
    render.resolution_percentage = 50
W = render.resolution_x * render.resolution_percentage // 100
H = render.resolution_y * render.resolution_percentage // 100

objects = bpy.data.objects
rig = objects["ArmRig"]
arm_parts = [o for o in objects if o.parent == rig]
sleeve = objects["Sleeve"]
label = objects["Label"]
record = objects["Record"]
holdouts = [objects["Pillar"], objects["Collar"]]
poster = objects["Poster"]


def pixel(world):
    p = world_to_camera_view(scene, scene.camera, world)
    return [round(p.x * W, 2), round((1 - p.y) * H, 2)]


# MARK: - Arm angles

def set_arm(angle, lift=0.0):
    """`angle` in degrees towards the platter; `lift` raises the tip (cue)."""
    rig.rotation_mode = "XYZ"
    rig.rotation_euler = Euler((-math.radians(lift), 0, -math.radians(angle)), "XYZ")
    bpy.context.view_layer.update()


def stylus_world():
    cart = objects["Cartridge"]
    lowest = min((cart.matrix_world @ v.co for v in cart.data.vertices), key=lambda p: p.z)
    # The bottom face's centre, not just one corner.
    bottom = [cart.matrix_world @ v.co for v in cart.data.vertices
              if abs((cart.matrix_world @ v.co).z - lowest.z) < 1e-4]
    return sum(bottom, Vector()) / len(bottom)


def stylus_radius(angle):
    set_arm(angle)
    tip = stylus_world()
    centre = record.matrix_world.translation
    return math.hypot(tip.x - centre.x, tip.y - centre.y)


def solve(radius):
    lo, hi = 0.0, 60.0
    for _ in range(50):
        mid = (lo + hi) / 2
        # Radius shrinks as the arm swings in.
        if stylus_radius(mid) > radius:
            lo = mid
        else:
            hi = mid
    return (lo + hi) / 2


REST = 2.0
START = round(solve(0.1465), 2)   # lead-in groove
END = round(solve(0.0610), 2)     # run-out
CUE_LIFT = 2.2                    # degrees of lift while parked or swinging

transit = [REST + (START - REST) * i / 8 for i in range(8)]
play_steps = max(int(round((END - START) / 1.0)), 1)
playing = [START + (END - START) * i / play_steps for i in range(play_steps + 1)]
angles = [round(a, 3) for a in transit + playing]


def lift_for(angle):
    if angle >= START - 1e-6:
        return 0.0
    return CUE_LIFT


# MARK: - Render helpers

def configure(samples, transparent):
    scene.cycles.samples = max(samples // (4 if PREVIEW else 1), 16)
    render.film_transparent = transparent
    render.use_border = False
    render.use_crop_to_border = False


def reset_visibility():
    for o in objects:
        if o.type != "LIGHT":
            o.hide_render = False
        o.is_holdout = False
        o.is_shadow_catcher = False


def write(path, fmt="PNG", quality=90):
    render.image_settings.file_format = fmt
    if fmt == "PNG":
        render.image_settings.color_mode = "RGBA"
        render.image_settings.color_depth = "8"
        render.image_settings.compression = 90
    else:
        render.image_settings.color_mode = "RGB"
        render.image_settings.quality = quality
    render.filepath = path
    bpy.ops.render.render(write_still=True)


def fit(rect, path):
    """Blender can round a border a pixel wider than asked; record the size
    it actually wrote so the app never stretches a layer."""
    image = bpy.data.images.load(path)
    w, h = image.size
    bpy.data.images.remove(image)
    return [rect[0], rect[1], rect[0] + w, rect[1] + h]


def set_border(rect):
    """`rect` in pixels, top-left origin: (x0, y0, x1, y1)."""
    x0, y0, x1, y1 = rect
    render.use_border = True
    render.use_crop_to_border = True
    render.border_min_x = max(x0 / W, 0)
    render.border_max_x = min(x1 / W, 1)
    render.border_min_y = max(1 - y1 / H, 0)
    render.border_max_y = min(1 - y0 / H, 1)


def snap(rect):
    """Rounds a border to whole pixels, as Blender does, and returns it."""
    x0, y0, x1, y1 = rect
    x0, x1 = math.floor(max(x0, 0)), math.ceil(min(x1, W))
    y0, y1 = math.floor(max(y0, 0)), math.ceil(min(y1, H))
    return [x0, y0, x1, y1]


def bounds(objs, pad):
    xs, ys = [], []
    for o in objs:
        for v in o.data.vertices:
            x, y = pixel(o.matrix_world @ v.co)
            xs.append(x)
            ys.append(y)
    return [min(xs) - pad, min(ys) - pad, max(xs) + pad, max(ys) + pad]


def paint(obj, colour):
    mat = obj.data.materials[0]
    bsdf = mat.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (*colour, 1)


# MARK: - Day and night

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


# MARK: - Layout

layout = {"size": [W, H], "angles": {"rest": REST, "start": START, "end": END}}

# Front face of the sleeve: local y = 0, x across, z up from the shelf.
s = 0.314
corners = [Vector((-s / 2, 0, s)), Vector((s / 2, 0, s)), Vector((s / 2, 0, 0)), Vector((-s / 2, 0, 0))]
layout["sleeve"] = [pixel(sleeve.matrix_world @ c) for c in corners]

# The label as a square in the record's plane, top edge away from the viewer
# so the cover reads upright.
c = label.matrix_world.translation
r = 0.050
z = c.z + 0.0001
layout["label"] = [pixel(Vector((c.x + dx, c.y + dy, z)))
                   for dx, dy in ((-r, r), (r, r), (r, -r), (-r, -r))]
layout["labelCentre"] = pixel(Vector((c.x, c.y, z)))

# The print: a plane whose local y is up the wall. Its vertices are its
# corners; sort them into top-left, top-right, bottom-right, bottom-left.
ps = [pixel(poster.matrix_world @ v.co) for v in poster.data.vertices]
top = sorted(sorted(ps, key=lambda p: p[1])[:2], key=lambda p: p[0])
bottom = sorted(sorted(ps, key=lambda p: p[1])[2:], key=lambda p: p[0])
layout["poster"] = [top[0], top[1], bottom[1], bottom[0]]

def render_variant(name):
    global OUT
    OUT = os.path.join(ROOT, name)
    os.makedirs(OUT, exist_ok=True)
    set_variant(name)

    # MARK: - Background

    reset_visibility()
    for o in arm_parts:
        o.hide_render = True
    paint(sleeve, (0.8, 0.8, 0.8))
    paint(label, (0.03, 0.03, 0.032))
    configure(512, transparent=False)
    write(os.path.join(OUT, "background.jpg"), fmt="JPEG", quality=88)

    # MARK: - Light maps

    def light_map(target, name, colour=(1.0, 1.0, 1.0)):
        reset_visibility()
        for o in arm_parts:
            o.hide_render = True
        for o in objects:
            if o.type == "MESH" and o is not target:
                o.is_holdout = True
        paint(target, colour)
        configure(256, transparent=True)
        rect = snap(bounds([target], 6))
        set_border(rect)
        path = os.path.join(OUT, f"{name}.png")
        write(path)
        return fit(rect, path)


    layout["sleeveLight"] = light_map(sleeve, "sleeve-light")
    layout["posterLight"] = light_map(poster, "poster-light")
    layout["labelLight"] = light_map(label, "label-light")

    # The records in the bin: each one's visible face and light map, so the app
    # can stand albums from the library in it. Front sleeve first. Only what
    # shows past the sleeves in front of it is in each map.
    layout["bin"] = []
    for o in sorted((o for o in objects if o.name.startswith("BinSleeve")), key=lambda o: o.name):
        colour = tuple(o.data.materials[0].node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value)[:3]
        name = o.name.replace("BinSleeve", "bin-")
        rect = light_map(o, name)
        paint(o, colour)
        layout["bin"].append({
            "image": name,
            "rect": rect,
            "quad": [pixel(o.matrix_world @ c) for c in corners],
        })

    # MARK: - Spindle

    # The spindle stands up through the label, so it goes back on top of the
    # cover the app lays there.
    reset_visibility()
    for o in arm_parts:
        o.hide_render = True
    spindle = objects["Spindle"]
    for o in objects:
        if o.type == "MESH" and o is not spindle:
            o.is_holdout = True
    configure(256, transparent=True)
    rect = snap(bounds([spindle], 4))
    set_border(rect)
    write(os.path.join(OUT, "spindle.png"))
    layout["spindle"] = fit(rect, os.path.join(OUT, "spindle.png"))

    # MARK: - Arm frames

    reset_visibility()
    paint(label, (0.03, 0.03, 0.032))
    for o in objects:
        if o.type != "MESH" or o in arm_parts:
            continue
        if o in holdouts:
            o.is_holdout = True
        else:
            o.is_shadow_catcher = True

    union = None
    for a in angles:
        set_arm(a, lift_for(a))
        b = bounds(arm_parts, 0)
        union = b if union is None else [min(union[0], b[0]), min(union[1], b[1]),
                                         max(union[2], b[2]), max(union[3], b[3])]
    # Room for the shadow: the night lamp throws it left, the day window right.
    pad = 0.035 * W
    arm_rect = snap([union[0] - pad, union[1] - pad * 0.4, union[2] + pad, union[3] + pad])
    layout["arm"] = {"rect": arm_rect, "frames": []}

    configure(256, transparent=True)
    set_border(arm_rect)
    for i, a in enumerate(angles):
        set_arm(a, lift_for(a))
        name = f"arm-{i:02d}"
        write(os.path.join(OUT, f"{name}.png"))
        layout["arm"]["frames"].append({"angle": a, "image": name})
    layout["arm"]["rect"] = fit(arm_rect, os.path.join(OUT, "arm-00.png"))



for variant in VARIANTS:
    render_variant(variant)

with open(os.path.join(ROOT, "layout.json"), "w") as f:
    json.dump(layout, f, indent=2)
print("LAYOUT", json.dumps(layout["angles"]), len(angles), "frames")
