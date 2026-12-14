"""Builds the immersive turntable scene: a bedroom wall with a shelf holding
the album sleeve, above a sideboard with a turntable on it.

Run headless:

    /Applications/Blender.app/Contents/MacOS/Blender -b \
        --python Scripts/turntable-scene/build_scene.py -- <out.blend>

The scene is original. The turntable is a generic belt-drive deck in the
spirit of a minimalist audiophile player: plain plinth, three feet, a
platter, and a straight arm. No branding.

Units are metres. x runs right, y away from the camera, z up.
"""

import math
import sys

import bpy
from mathutils import Vector

# MARK: - Dimensions shared with render_layers.py

WALL_Y = 0.32

# A mid-century record console against the wall: a bin for records on the
# left, the turntable on the right, cubbies underneath.
CONSOLE_W, CONSOLE_D = 1.10, 0.40
CONSOLE_FRONT = WALL_Y - 0.02 - CONSOLE_D
CONSOLE_TOP = 0.66
PANEL = 0.022
BIN_X0, BIN_X1 = -CONSOLE_W / 2 + PANEL, -0.10
BIN_FLOOR = 0.50
BIN_SLEEVES = 14

PLINTH_W, PLINTH_D, PLINTH_H = 0.415, 0.320, 0.040
FOOT_H = 0.018
PLINTH_CENTER = Vector((0.19, CONSOLE_FRONT + CONSOLE_D / 2 + 0.01))
PLINTH_BOTTOM = CONSOLE_TOP + FOOT_H
PLINTH_TOP = PLINTH_BOTTOM + PLINTH_H

PLATTER_CENTER = Vector((PLINTH_CENTER.x - 0.045, PLINTH_CENTER.y - 0.005))
PLATTER_R = 0.150
PLATTER_GAP = 0.004
PLATTER_H = 0.016
PLATTER_TOP = PLINTH_TOP + PLATTER_GAP + PLATTER_H
RECORD_R = 0.1505
RECORD_H = 0.0018
RECORD_TOP = PLATTER_TOP + RECORD_H
LABEL_R = 0.050

PIVOT = Vector((PLATTER_CENTER.x + 0.186, PLATTER_CENTER.y + 0.088))
PILLAR_R = 0.0125
# Pillar height set so the stylus sits on the record with the arm level:
# record top is 21.8 mm above the plinth, and the stylus tip hangs 15.5 mm
# below the tube's centre line.
PIVOT_Z = PLINTH_TOP + 0.0218 + 0.0155
ARM_LENGTH = 0.232
HEADSHELL_OFFSET = math.radians(22)

# A picture ledge just above the deck, for the record that is playing.
SHELF_X = PLINTH_CENTER.x
SHELF_W, SHELF_D, SHELF_H = 0.44, 0.07, 0.012
SHELF_TOP = CONSOLE_TOP + 0.11
SLEEVE = 0.314
SLEEVE_T = 0.003

# A framed print on the wall above the bin, for the artist's photo: an oak
# frame, a white mat, and the print in the window of the mat.
POSTER_X = (BIN_X0 + BIN_X1) / 2 + 0.08
POSTER_FRAME_W, POSTER_FRAME_H = 0.30, 0.40
POSTER_W, POSTER_H = 0.21, 0.28
POSTER_Z = CONSOLE_TOP + 0.11 + POSTER_FRAME_H / 2
POSTER_DEPTH = 0.016


def clear():
    bpy.ops.wm.read_factory_settings(use_empty=True)


# MARK: - Materials

def principled(name, color, roughness=0.5, metallic=0.0, **extra):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (*color, 1)
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = metallic
    for key, value in extra.items():
        bsdf.inputs[key].default_value = value
    return mat


def wood(name, light, dark, scale=6.0, roughness=0.42):
    """Plain-sawn grain: noise stretched hard along the board for long,
    uneven streaks, with a softer wave for the figure."""
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = roughness

    coord = nodes.new("ShaderNodeTexCoord")
    mapping = nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (3.0, 28.0, 28.0)
    links.new(coord.outputs["Object"], mapping.inputs["Vector"])

    streak = nodes.new("ShaderNodeTexNoise")
    streak.inputs["Scale"].default_value = scale * 0.5
    streak.inputs["Detail"].default_value = 10.0
    streak.inputs["Roughness"].default_value = 0.62
    streak.inputs["Distortion"].default_value = 0.4
    links.new(mapping.outputs["Vector"], streak.inputs["Vector"])

    figure = nodes.new("ShaderNodeTexWave")
    figure.wave_type = "BANDS"
    figure.bands_direction = "Y"
    figure.inputs["Scale"].default_value = scale * 0.08
    figure.inputs["Distortion"].default_value = 14.0
    figure.inputs["Detail"].default_value = 4.0
    links.new(mapping.outputs["Vector"], figure.inputs["Vector"])

    mix = nodes.new("ShaderNodeMix")
    mix.data_type = "FLOAT"
    mix.inputs["Factor"].default_value = 0.3
    links.new(streak.outputs["Fac"], mix.inputs["A"])
    links.new(figure.outputs["Fac"], mix.inputs["B"])

    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (*dark, 1)
    ramp.color_ramp.elements[1].color = (*light, 1)
    ramp.color_ramp.elements[0].position = 0.22
    ramp.color_ramp.elements[1].position = 0.80
    links.new(mix.outputs["Result"], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])

    bump = nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.04
    links.new(streak.outputs["Fac"], bump.inputs["Height"])
    links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


def wallpaper():
    """Muted, warm sage paper with a faint printed stripe and paper tooth."""
    mat = bpy.data.materials.new("Wallpaper")
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = 0.85

    coord = nodes.new("ShaderNodeTexCoord")

    # Stripes: alternating wide and narrow bands, 4.5 cm repeat.
    stripe = nodes.new("ShaderNodeTexWave")
    stripe.wave_type = "BANDS"
    stripe.bands_direction = "X"
    stripe.wave_profile = "SIN"
    stripe.inputs["Scale"].default_value = 1 / 0.045 / math.pi * 1.5
    links.new(coord.outputs["Object"], stripe.inputs["Vector"])

    base = nodes.new("ShaderNodeMix")
    base.data_type = "RGBA"
    base.inputs["A"].default_value = (0.112, 0.130, 0.105, 1)
    base.inputs["B"].default_value = (0.121, 0.138, 0.112, 1)
    stripe_ramp = nodes.new("ShaderNodeValToRGB")
    stripe_ramp.color_ramp.elements[0].position = 0.42
    stripe_ramp.color_ramp.elements[1].position = 0.58
    links.new(stripe.outputs["Fac"], stripe_ramp.inputs["Fac"])
    links.new(stripe_ramp.outputs["Color"], base.inputs["Factor"])

    # A hairline at the edge of each wide stripe, as printed paper has.
    hair = nodes.new("ShaderNodeValToRGB")
    hair.color_ramp.elements[0].position = 0.0
    hair.color_ramp.elements[1].position = 0.02
    edge = nodes.new("ShaderNodeMath")
    edge.operation = "ABSOLUTE"
    centred = nodes.new("ShaderNodeMath")
    centred.operation = "SUBTRACT"
    centred.inputs[1].default_value = 0.5
    links.new(stripe.outputs["Fac"], centred.inputs[0])
    links.new(centred.outputs[0], edge.inputs[0])
    links.new(edge.outputs[0], hair.inputs["Fac"])

    detail = nodes.new("ShaderNodeMix")
    detail.data_type = "RGBA"
    detail.inputs["A"].default_value = (0.134, 0.146, 0.118, 1)
    links.new(hair.outputs["Color"], detail.inputs["Factor"])
    links.new(base.outputs["Result"], detail.inputs["B"])
    links.new(detail.outputs["Result"], bsdf.inputs["Base Color"])

    tooth = nodes.new("ShaderNodeTexNoise")
    tooth.inputs["Scale"].default_value = 900.0
    tooth.inputs["Detail"].default_value = 6.0
    links.new(coord.outputs["Object"], tooth.inputs["Vector"])
    bump = nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.08
    links.new(tooth.outputs["Fac"], bump.inputs["Height"])
    links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


def vinyl():
    """Gloss black with circular micro-grooves: anisotropic highlights that
    run round the record, plus a slightly rougher groove band."""
    mat = bpy.data.materials.new("Vinyl")
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (0.008, 0.008, 0.009, 1)
    bsdf.inputs["Roughness"].default_value = 0.22
    bsdf.inputs["Anisotropic"].default_value = 0.85
    bsdf.inputs["Specular IOR Level"].default_value = 0.35

    tangent = nodes.new("ShaderNodeTangent")
    tangent.direction_type = "RADIAL"
    tangent.axis = "Z"
    links.new(tangent.outputs["Tangent"], bsdf.inputs["Tangent"])

    coord = nodes.new("ShaderNodeTexCoord")
    rings = nodes.new("ShaderNodeTexWave")
    rings.wave_type = "RINGS"
    rings.rings_direction = "Z"
    rings.inputs["Scale"].default_value = 420.0
    rings.inputs["Distortion"].default_value = 0.0
    links.new(coord.outputs["Object"], rings.inputs["Vector"])

    # Track gaps: a few wider, smoother rings across the playing surface.
    gaps = nodes.new("ShaderNodeTexWave")
    gaps.wave_type = "RINGS"
    gaps.rings_direction = "Z"
    gaps.wave_profile = "SAW"
    gaps.inputs["Scale"].default_value = 9.0
    links.new(coord.outputs["Object"], gaps.inputs["Vector"])
    gap_ramp = nodes.new("ShaderNodeValToRGB")
    gap_ramp.color_ramp.elements[0].position = 0.0
    gap_ramp.color_ramp.elements[1].position = 0.04
    links.new(gaps.outputs["Fac"], gap_ramp.inputs["Fac"])

    rough = nodes.new("ShaderNodeMapRange")
    rough.inputs["To Min"].default_value = 0.12
    rough.inputs["To Max"].default_value = 0.26
    links.new(gap_ramp.outputs["Color"], rough.inputs["Value"])
    links.new(rough.outputs["Result"], bsdf.inputs["Roughness"])

    bump = nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.03
    links.new(rings.outputs["Fac"], bump.inputs["Height"])
    links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


# MARK: - Geometry helpers

def box(name, size, location, material, bevel=0.0, segments=3):
    bpy.ops.mesh.primitive_cube_add(size=1, location=location)
    obj = bpy.context.object
    obj.name = name
    obj.scale = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if bevel:
        mod = obj.modifiers.new("Bevel", "BEVEL")
        mod.width = bevel
        mod.segments = segments
        mod.limit_method = "ANGLE"
    obj.data.materials.append(material)
    bpy.ops.object.shade_smooth_by_angle()
    return obj


def cylinder(name, radius, depth, location, material, vertices=96, bevel=0.0, rotation=(0, 0, 0)):
    bpy.ops.mesh.primitive_cylinder_add(
        vertices=vertices, radius=radius, depth=depth, location=location, rotation=rotation)
    obj = bpy.context.object
    obj.name = name
    if bevel:
        mod = obj.modifiers.new("Bevel", "BEVEL")
        mod.width = bevel
        mod.segments = 3
        mod.limit_method = "ANGLE"
    obj.data.materials.append(material)
    bpy.ops.object.shade_smooth_by_angle()
    return obj


def collection(name):
    col = bpy.data.collections.new(name)
    bpy.context.scene.collection.children.link(col)
    return col


def move_to(obj, col):
    for c in obj.users_collection:
        c.objects.unlink(obj)
    col.objects.link(obj)


# MARK: - Scene

def build():
    clear()
    scene = bpy.context.scene

    room = collection("Room")
    deck = collection("Deck")
    arm = collection("Arm")
    placeholders = collection("Placeholders")
    bins = collection("Bin")

    m_wall = wallpaper()
    m_oak = wood("Oak", (0.36, 0.21, 0.10), (0.20, 0.11, 0.05), scale=7)
    m_walnut = wood("Walnut", (0.095, 0.05, 0.028), (0.035, 0.018, 0.01), scale=5, roughness=0.36)
    m_skirting = principled("Skirting", (0.45, 0.43, 0.39), 0.4)
    m_lacquer = principled("Lacquer", (0.009, 0.0095, 0.011), 0.26,
                           **{"Coat Weight": 0.6, "Coat Roughness": 0.08})
    m_platter = principled("Platter", (0.02, 0.02, 0.022), 0.45, 0.3)
    m_vinyl = vinyl()
    m_paper = principled("Placeholder", (0.8, 0.8, 0.8), 0.55)
    m_anodised = principled("Anodised", (0.018, 0.018, 0.02), 0.32, 0.8)
    m_steel = principled("Steel", (0.75, 0.75, 0.76), 0.18, 1.0)
    m_rubber = principled("Rubber", (0.015, 0.015, 0.015), 0.7)

    # Room: wall and skirting.
    bpy.ops.mesh.primitive_plane_add(size=1, location=(0, WALL_Y, 1.4), rotation=(math.radians(90), 0, 0))
    wall = bpy.context.object
    wall.name = "Wall"
    wall.scale = (4, 2.8, 1)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    wall.data.materials.append(m_wall)
    move_to(wall, room)

    skirting = box("Skirting", (4, 0.015, 0.11), (0, WALL_Y - 0.0075, 0.055), m_skirting, bevel=0.002)
    move_to(skirting, room)

    bpy.ops.mesh.primitive_plane_add(size=6, location=(0, -1, 0))
    floor = bpy.context.object
    floor.name = "Floor"
    floor.data.materials.append(wood("Floor", (0.25, 0.16, 0.09), (0.14, 0.08, 0.04), scale=3))
    move_to(floor, room)

    # The console, panel by panel.
    front, back = CONSOLE_FRONT, CONSOLE_FRONT + CONSOLE_D
    mid_y = (front + back) / 2
    half = CONSOLE_W / 2
    base_z = 0.14
    def panel(name, x0, x1, y0, y1, z0, z1):
        p = box(name, (x1 - x0, y1 - y0, z1 - z0), ((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2),
                m_walnut, bevel=0.0015)
        move_to(p, room)
        return p

    panel("ConsoleTop", BIN_X1, half, front, back, CONSOLE_TOP - PANEL, CONSOLE_TOP)
    panel("BinFront", -half, BIN_X1, front, front + PANEL, BIN_FLOOR - PANEL, CONSOLE_TOP)
    panel("BinBack", -half, BIN_X1, back - PANEL, back, BIN_FLOOR - PANEL, CONSOLE_TOP)
    panel("BinFloor", -half, BIN_X1, front, back, BIN_FLOOR - PANEL, BIN_FLOOR)
    panel("SideLeft", -half, -half + PANEL, front, back, base_z, CONSOLE_TOP)
    panel("SideRight", half - PANEL, half, front, back, base_z, CONSOLE_TOP)
    panel("Divider", BIN_X1 - PANEL, BIN_X1, front, back, base_z, CONSOLE_TOP)
    panel("Bottom", -half, half, front, back, base_z, base_z + PANEL)
    panel("Back", -half, half, back - 0.006, back, base_z, CONSOLE_TOP)
    for (lx, ly) in ((-half + 0.07, front + 0.06), (half - 0.07, front + 0.06),
                     (-half + 0.07, back - 0.06), (half - 0.07, back - 0.06)):
        bpy.ops.mesh.primitive_cone_add(vertices=32, radius1=0.014, radius2=0.022, depth=base_z,
                                        location=(lx, ly, base_z / 2))
        leg = bpy.context.object
        leg.name = "Leg"
        leg.data.materials.append(m_walnut)
        bpy.ops.object.shade_smooth()
        move_to(leg, room)

    # Spines in the cubby under the turntable, a little uneven.
    import random
    rng = random.Random(7)
    spine_colours = [(0.32, 0.05, 0.03), (0.55, 0.45, 0.30), (0.05, 0.09, 0.14), (0.40, 0.30, 0.08),
                     (0.08, 0.08, 0.08), (0.22, 0.26, 0.20), (0.60, 0.56, 0.48), (0.12, 0.05, 0.10)]
    x = BIN_X1 + 0.012
    while x < half - PANEL - 0.02:
        t = rng.uniform(0.003, 0.006)
        m = principled("Spine", rng.choice(spine_colours), rng.uniform(0.35, 0.6))
        spine = box("Spine", (t, 0.31, 0.314), (x + t / 2, front + 0.03 + 0.155, base_z + PANEL + 0.157), m)
        spine.rotation_euler = (0, rng.uniform(-0.01, 0.01), 0)
        move_to(spine, room)
        x += t + rng.uniform(0.0, 0.0012)

    # The record bin: sleeves standing on the bin floor, leaning back and
    # fanning a little more towards the front, as a browsed crate does.
    bin_inner = (BIN_X0 + PANEL, BIN_X1 - PANEL)
    bin_colours = [(0.50, 0.12, 0.05), (0.06, 0.06, 0.07), (0.62, 0.55, 0.40), (0.10, 0.20, 0.30),
                   (0.45, 0.35, 0.10), (0.20, 0.06, 0.12), (0.70, 0.66, 0.58), (0.05, 0.16, 0.12),
                   (0.30, 0.30, 0.32), (0.55, 0.25, 0.10), (0.12, 0.10, 0.25), (0.65, 0.48, 0.20),
                   (0.08, 0.08, 0.09), (0.40, 0.10, 0.08)]
    for i in range(BIN_SLEEVES):
        # i = 0 is the front sleeve.
        depth = front + PANEL + 0.045 + i * 0.019
        lean = math.radians(16 - i * 0.55 + rng.uniform(-1.2, 1.2))
        m = principled(f"BinSleeve{i:02d}", bin_colours[i % len(bin_colours)], 0.5)
        sl = box(f"BinSleeve{i:02d}", (SLEEVE, 0.0035, SLEEVE), (0, 0, 0), m, bevel=0.0008, segments=2)
        for v in sl.data.vertices:
            v.co.y += 0.00175
            v.co.z += SLEEVE / 2
        sl.location = ((bin_inner[0] + bin_inner[1]) / 2 + rng.uniform(-0.006, 0.006), depth, BIN_FLOOR)
        sl.rotation_euler = (-lean, 0, rng.uniform(-0.012, 0.012))
        move_to(sl, bins)

    # Picture ledge above the deck, with a lip, and the playing record's
    # sleeve leaning on it.
    shelf = box("Shelf", (SHELF_W, SHELF_D, SHELF_H),
                (SHELF_X, WALL_Y - SHELF_D / 2, SHELF_TOP - SHELF_H / 2), m_walnut, bevel=0.002)
    move_to(shelf, room)
    lip = box("ShelfLip", (SHELF_W, 0.01, 0.01),
              (SHELF_X, WALL_Y - SHELF_D + 0.005, SHELF_TOP + 0.005), m_walnut, bevel=0.002)
    move_to(lip, room)

    lean = math.asin(0.04 / SLEEVE)
    sleeve = box("Sleeve", (SLEEVE, SLEEVE_T, SLEEVE), (0, 0, 0), m_paper, bevel=0.0008, segments=2)
    # Origin at the bottom front edge, so the lean pivots on the shelf.
    for v in sleeve.data.vertices:
        v.co.y += SLEEVE_T / 2
        v.co.z += SLEEVE / 2
    sleeve.location = (SHELF_X, WALL_Y - 0.04 - SLEEVE_T - 0.004, SHELF_TOP)
    sleeve.rotation_euler = (-lean, 0, 0)
    move_to(sleeve, placeholders)

    # The framed print. A slim moulding cut from one block, so the corners
    # show no joins, with the mat a thin board inside it and the print a
    # plane on the mat.
    m_frame = principled("Frame", (0.025, 0.022, 0.02), 0.4)
    m_mat = principled("Mat", (0.82, 0.80, 0.76), 0.75)
    fy = WALL_Y - POSTER_DEPTH / 2
    bar = 0.012
    fw, fh = POSTER_FRAME_W, POSTER_FRAME_H
    frame = box("Frame", (fw, POSTER_DEPTH, fh), (POSTER_X, fy, POSTER_Z), m_frame)
    opening = box("FrameOpening", (fw - 2 * bar, POSTER_DEPTH * 3, fh - 2 * bar),
                  (POSTER_X, fy, POSTER_Z), m_frame)
    cut = frame.modifiers.new("Opening", "BOOLEAN")
    cut.operation = "DIFFERENCE"
    cut.object = opening
    bpy.context.view_layer.objects.active = frame
    bpy.ops.object.modifier_apply(modifier=cut.name)
    bpy.data.objects.remove(opening, do_unlink=True)
    rounded = frame.modifiers.new("Bevel", "BEVEL")
    rounded.width = 0.0015
    rounded.segments = 3
    rounded.limit_method = "ANGLE"
    bpy.ops.object.shade_smooth_by_angle()
    move_to(frame, room)
    mat_y = WALL_Y - POSTER_DEPTH + 0.006
    move_to(box("FrameMat", (fw - 2 * bar, 0.004, fh - 2 * bar), (POSTER_X, mat_y + 0.002, POSTER_Z), m_mat), room)
    bpy.ops.mesh.primitive_plane_add(size=1, location=(POSTER_X, mat_y - 0.0004, POSTER_Z),
                                     rotation=(math.radians(90), 0, 0))
    poster = bpy.context.object
    poster.name = "Poster"
    poster.scale = (POSTER_W, POSTER_H, 1)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    poster.data.materials.append(principled("PosterPlaceholder", (0.8, 0.8, 0.8), 0.6))
    move_to(poster, placeholders)

    # Turntable: plinth on three feet.
    plinth = box("Plinth", (PLINTH_W, PLINTH_D, PLINTH_H),
                 (PLINTH_CENTER.x, PLINTH_CENTER.y, PLINTH_BOTTOM + PLINTH_H / 2), m_lacquer, bevel=0.0018)
    move_to(plinth, deck)
    for (fx, fy) in ((-0.17, -0.12), (0.17, -0.12), (0.0, 0.125)):
        foot = cylinder("Foot", 0.021, FOOT_H, (PLINTH_CENTER.x + fx, PLINTH_CENTER.y + fy,
                                              CONSOLE_TOP + FOOT_H / 2), m_anodised, bevel=0.002)
        move_to(foot, deck)

    platter = cylinder("Platter", PLATTER_R, PLATTER_H,
                       (PLATTER_CENTER.x, PLATTER_CENTER.y, PLATTER_TOP - PLATTER_H / 2),
                       m_platter, vertices=256, bevel=0.0012)
    move_to(platter, deck)
    hub = cylinder("Hub", 0.035, PLATTER_GAP, (PLATTER_CENTER.x, PLATTER_CENTER.y,
                                                PLINTH_TOP + PLATTER_GAP / 2), m_rubber)
    move_to(hub, deck)

    record = cylinder("Record", RECORD_R, RECORD_H,
                      (PLATTER_CENTER.x, PLATTER_CENTER.y, RECORD_TOP - RECORD_H / 2),
                      m_vinyl, vertices=256, bevel=0.0006)
    move_to(record, deck)
    label = cylinder("Label", LABEL_R, 0.0002,
                     (PLATTER_CENTER.x, PLATTER_CENTER.y, RECORD_TOP + 0.0001),
                     principled("LabelPlaceholder", (0.8, 0.8, 0.8), 0.55), vertices=192)
    move_to(label, placeholders)
    spindle = cylinder("Spindle", 0.0036, 0.014,
                       (PLATTER_CENTER.x, PLATTER_CENTER.y, RECORD_TOP + 0.007), m_steel, bevel=0.0012)
    move_to(spindle, deck)

    # Motor pulley at the back left, where a belt deck has it.
    pulley = cylinder("Pulley", 0.011, 0.014,
                      (PLATTER_CENTER.x - 0.16, PLATTER_CENTER.y + 0.115, PLINTH_TOP + 0.007), m_steel, bevel=0.001)
    move_to(pulley, deck)

    # Arm base: the pillar stays put.
    pillar = cylinder("Pillar", PILLAR_R, PIVOT_Z - PLINTH_TOP + 0.004,
                      (PIVOT.x, PIVOT.y, (PIVOT_Z + PLINTH_TOP) / 2), m_anodised, bevel=0.0015)
    move_to(pillar, deck)
    collar = cylinder("Collar", PILLAR_R * 1.45, 0.006, (PIVOT.x, PIVOT.y, PLINTH_TOP + 0.003), m_anodised, bevel=0.0015)
    move_to(collar, deck)

    # The moving arm, built pointing along -y (towards the viewer) from an
    # empty at the pivot, which render_layers.py rotates.
    rig = bpy.data.objects.new("ArmRig", None)
    rig.location = (PIVOT.x, PIVOT.y, PIVOT_Z)
    arm.objects.link(rig)

    def part(obj):
        move_to(obj, arm)
        obj.parent = rig
        obj.location -= rig.location
        return obj

    neck = ARM_LENGTH - 0.03
    tube = cylinder("Tube", 0.0036, neck + 0.04, (PIVOT.x, PIVOT.y - (neck - 0.04) / 2, PIVOT_Z),
                    m_anodised, vertices=32, rotation=(math.radians(90), 0, 0))
    part(tube)
    bearing = cylinder("Bearing", 0.0075, 0.016, (PIVOT.x, PIVOT.y, PIVOT_Z),
                       m_anodised, vertices=48, bevel=0.002, rotation=(0, math.radians(90), 0))
    part(bearing)
    weight = cylinder("Counterweight", 0.0165, 0.032, (PIVOT.x, PIVOT.y + 0.05, PIVOT_Z),
                      m_anodised, vertices=64, bevel=0.0025, rotation=(math.radians(90), 0, 0))
    part(weight)

    # Headshell and cartridge, turned in towards the spindle.
    heading = Vector((-math.sin(HEADSHELL_OFFSET), -math.cos(HEADSHELL_OFFSET), 0))
    neck_point = Vector((PIVOT.x, PIVOT.y - neck, PIVOT_Z))
    shell_center = neck_point + heading * 0.02
    shell = box("Headshell", (0.017, 0.042, 0.0025), shell_center, m_anodised, bevel=0.0008)
    shell.rotation_euler = (0, 0, HEADSHELL_OFFSET)
    part(shell)
    cart_center = neck_point + heading * 0.026 + Vector((0, 0, -0.0085))
    cartridge = box("Cartridge", (0.016, 0.022, 0.014), cart_center, m_anodised, bevel=0.0012)
    cartridge.rotation_euler = (0, 0, HEADSHELL_OFFSET)
    part(cartridge)

    # Night. A small mushroom lamp at the end of the console is the main
    # light, a picture light picks out the sleeve on the ledge, and cold
    # city light comes in faintly from a window off to the left.
    lamp_x, lamp_y = CONSOLE_W / 2 - 0.065, CONSOLE_FRONT + CONSOLE_D * 0.62
    m_opal = bpy.data.materials.new("Opal")
    m_opal.use_nodes = True
    opal = m_opal.node_tree.nodes["Principled BSDF"]
    opal.inputs["Base Color"].default_value = (0.9, 0.85, 0.78, 1)
    opal.inputs["Roughness"].default_value = 0.35
    opal.inputs["Transmission Weight"].default_value = 0.6
    opal.inputs["Emission Color"].default_value = (1.0, 0.62, 0.32, 1)
    opal.inputs["Emission Strength"].default_value = 2.2
    bpy.ops.mesh.primitive_uv_sphere_add(segments=64, ring_count=32, radius=0.07,
                                         location=(lamp_x, lamp_y, CONSOLE_TOP + 0.20))
    shade = bpy.context.object
    shade.name = "LampShade"
    shade.scale = (1, 1, 0.62)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    bpy.ops.object.mode_set(mode="EDIT")
    import bmesh
    bm = bmesh.from_edit_mesh(shade.data)
    for v in [v for v in bm.verts if v.co.z < -0.004]:
        bm.verts.remove(v)
    bmesh.update_edit_mesh(shade.data)
    bpy.ops.object.mode_set(mode="OBJECT")
    shade.modifiers.new("Solid", "SOLIDIFY").thickness = 0.003
    shade.data.materials.append(m_opal)
    bpy.ops.object.shade_smooth()
    move_to(shade, room)
    m_brass = principled("Brass", (0.75, 0.52, 0.28), 0.3, 1.0)
    stem = cylinder("LampStem", 0.006, 0.20, (lamp_x, lamp_y, CONSOLE_TOP + 0.10), m_brass, vertices=32)
    move_to(stem, room)
    foot = cylinder("LampFoot", 0.04, 0.01, (lamp_x, lamp_y, CONSOLE_TOP + 0.005), m_brass, vertices=64, bevel=0.003)
    move_to(foot, room)

    night = collection("Night")
    day = collection("Day")

    bpy.ops.object.light_add(type="POINT", location=(lamp_x, lamp_y, CONSOLE_TOP + 0.19))
    bulb = bpy.context.object
    move_to(bulb, night)
    bulb.name = "Bulb"
    bulb.data.energy = 14
    bulb.data.shadow_soft_size = 0.03
    bulb.data.color = (1.0, 0.62, 0.32)

    bpy.ops.object.light_add(type="SPOT", location=(SHELF_X, WALL_Y - 0.33, SHELF_TOP + 0.62))
    picture = bpy.context.object
    picture.name = "PictureLight"
    move_to(picture, night)
    picture.data.energy = 9
    picture.data.spot_size = math.radians(48)
    picture.data.spot_blend = 0.85
    picture.data.shadow_soft_size = 0.05
    picture.data.color = (1.0, 0.74, 0.48)
    picture.rotation_euler = (Vector((SHELF_X, WALL_Y - 0.03, SHELF_TOP + 0.12)) - picture.location).to_track_quat("-Z", "Y").to_euler()

    bpy.ops.object.light_add(type="AREA", location=(-1.7, -0.35, 1.3))
    window = bpy.context.object
    window.name = "Window"
    move_to(window, night)
    window.data.shape = "RECTANGLE"
    window.data.size, window.data.size_y = 0.9, 1.4
    window.data.energy = 22
    window.data.color = (0.55, 0.68, 1.0)
    window.rotation_euler = (Vector((0, 0.1, 0.8)) - window.location).to_track_quat("-Z", "Y").to_euler()

    # Day: overcast-bright light through a big window off to the left, and a
    # low sun through it laying soft shadows across the console to the right.
    # render_layers.py turns one rig or the other on, and the lamp's glow
    # with the night one.
    bpy.ops.object.light_add(type="AREA", location=(-1.6, -0.55, 1.35))
    daylight = bpy.context.object
    daylight.name = "DayWindow"
    daylight.data.shape = "RECTANGLE"
    daylight.data.size, daylight.data.size_y = 1.2, 1.6
    daylight.data.energy = 200
    daylight.data.color = (0.92, 0.96, 1.0)
    daylight.rotation_euler = (Vector((0, 0.1, 0.85)) - daylight.location).to_track_quat("-Z", "Y").to_euler()
    move_to(daylight, day)

    bpy.ops.object.light_add(type="SUN", location=(-1, -1, 2))
    sun = bpy.context.object
    sun.name = "DaySun"
    sun.data.energy = 2.2
    sun.data.angle = math.radians(4)
    sun.data.color = (1.0, 0.9, 0.78)
    sun.rotation_euler = Vector((0.9, 0.35, -0.55)).to_track_quat("-Z", "Y").to_euler()
    move_to(sun, day)

    bpy.ops.object.light_add(type="AREA", location=(0.3, -1.4, 1.6))
    fill = bpy.context.object
    fill.name = "DayFill"
    fill.data.size = 2.0
    fill.data.energy = 25
    fill.data.color = (1.0, 0.97, 0.93)
    fill.rotation_euler = (Vector((0.1, 0.2, 0.9)) - fill.location).to_track_quat("-Z", "Y").to_euler()
    move_to(fill, day)

    world = bpy.data.worlds.new("World")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.02, 0.025, 0.04, 1)
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0.05
    scene.world = world

    # Close in on the console top: the bin, the deck and the ledge above.
    # Pitched only gently and framed with lens shift so the wall stays
    # square.
    bpy.ops.object.camera_add(location=(0.02, -1.06, 1.17))
    camera = bpy.context.object
    camera.name = "Camera"
    target = Vector((0.02, 0.10, 0.84))
    camera.rotation_euler = (target - camera.location).to_track_quat("-Z", "Y").to_euler()
    camera.data.lens = 40
    camera.data.shift_x = 0.035
    camera.data.shift_y = -0.015
    camera.data.dof.use_dof = True
    camera.data.dof.focus_distance = (Vector((PLATTER_CENTER.x, PLATTER_CENTER.y, PLINTH_TOP)) - camera.location).length
    camera.data.dof.aperture_fstop = 2.2
    scene.camera = camera

    render = scene.render
    render.engine = "CYCLES"
    render.resolution_x, render.resolution_y = 2400, 1500
    render.resolution_percentage = 100
    scene.cycles.device = "GPU"
    scene.cycles.samples = 256
    scene.cycles.use_denoising = True
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = 0.7

    prefs = bpy.context.preferences.addons["cycles"].preferences
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for device in prefs.devices:
        device.use = True


if __name__ == "__main__":
    out = sys.argv[sys.argv.index("--") + 1]
    build()
    bpy.ops.wm.save_as_mainfile(filepath=out)
    print("SAVED", out)
