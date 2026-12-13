# Y3's Leviathan, authored in Blender. Builds the creature's parts as real assets (one
# vertebra per style, a head with a hinged jaw), lays them along a path with Geometry
# Nodes, composes a scene, renders it, and exports the parts as GLB for the three.js
# runtime, which lays the same parts along the execution trace.
#
#   blender -b --factory-startup -P art/blender/leviathan.py -- --style anatomica --scene pair --out art/studies/anatomica.png
#   ... --export art/assets   (writes vertebra-<style>.glb and head.glb)
#
# Parts are built in a common frame: unit = the body's radius, X along the spine
# (towards the head), Z dorsal, Y to the side. The runtime relies on that frame.

import argparse
import math
import sys

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--style", default="anatomica", choices=["anatomica", "filigree", "arcade"])
ap.add_argument("--scene", default="pair", choices=["pair", "single", "close", "parts", "site"])
ap.add_argument("--out", default="")
ap.add_argument("--export", default="")
ap.add_argument("--size", default="1600x1200")
ap.add_argument("--data", default="")
ap.add_argument("--view", default="axo", choices=["axo", "low", "close"])
args = ap.parse_args(argv)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
collection = scene.collection


# ---------------------------------------------------------------- geometry helpers

def link(obj):
    collection.objects.link(obj)
    return obj


def tube(name, pts, radii, resolution=10, sides=6, caps=True):
    """A tapered tube through points: a Bezier curve with per-point radius, as a mesh."""
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = 1.0
    cu.bevel_resolution = sides
    cu.resolution_u = resolution
    cu.use_fill_caps = caps
    sp = cu.splines.new("BEZIER")
    sp.bezier_points.add(len(pts) - 1)
    for bp, p, r in zip(sp.bezier_points, pts, radii):
        bp.co = Vector(p)
        bp.handle_left_type = bp.handle_right_type = "AUTO"
        bp.radius = r
    return link(bpy.data.objects.new(name, cu))


def blob(name, elements, resolution=0.035):
    """Metaball sculpture: [(type, co, size(x,y,z), rotation_euler, negative)]."""
    mb = bpy.data.metaballs.new(name)
    mb.resolution = mb.render_resolution = resolution
    mb.threshold = 0.6
    for kind, co, size, rot, neg in elements:
        el = mb.elements.new(type=kind)
        el.co = Vector(co)
        el.radius = 1.0
        el.size_x, el.size_y, el.size_z = size
        el.rotation = Euler(rot).to_quaternion()
        el.use_negative = neg
        el.stiffness = 2.0
    return link(bpy.data.objects.new(name, mb))


def ball(name, co, r, seg=24):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=seg, v_segments=seg // 2, radius=r)
    bm.to_mesh(me)
    obj = link(bpy.data.objects.new(name, me))
    obj.location = co
    return obj


def to_mesh(objs, name):
    """Evaluate objects (curves, metaballs, modifiers) and fuse them into one mesh object."""
    bpy.context.view_layer.update()
    dg = bpy.context.evaluated_depsgraph_get()
    bm = bmesh.new()
    for o in objs:
        ev = o.evaluated_get(dg)
        me = ev.to_mesh()
        me.transform(o.matrix_world)
        bm.from_mesh(me)
        ev.to_mesh_clear()
    for o in objs:
        bpy.data.objects.remove(o, do_unlink=True)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    return link(bpy.data.objects.new(name, me))


def modify(obj, kind, **props):
    m = obj.modifiers.new(kind.lower(), kind)
    for k, v in props.items():
        setattr(m, k, v)
    return m


def bake(obj):
    """Apply all modifiers in place."""
    bpy.context.view_layer.update()
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(obj.evaluated_get(dg))
    obj.modifiers.clear()
    obj.data = me
    return obj


def smooth(obj):
    for p in obj.data.polygons:
        p.use_smooth = True
    return obj


def mirror(pts):
    return [(x, -y, z) for x, y, z in pts]


# ---------------------------------------------------------------- the vertebra

def rib_path(sweep, close, n=7):
    """One rib from the vertebra's side round the body to near the belly. `close` is how
    far round it goes (1 = meets the other at the belly); `sweep` rakes it backwards."""
    pts = []
    for i in range(n):
        t = i / (n - 1)
        a = math.radians(70 - t * (70 + 90 * close + 20))  # from high on the side, down and under
        r = 1.0 - 0.08 * math.sin(t * math.pi)
        pts.append((-sweep * t ** 1.3, math.cos(a) * r, math.sin(a) * r * 0.92))
    return pts


def vertebra(style):
    parts = []
    # Centrum, condyle and neural arch: the spine runs along the top of the body ring.
    parts.append(tube("centrum", [(-0.16, 0, 0.78), (0.0, 0, 0.8), (0.16, 0, 0.79)], [0.13, 0.15, 0.12], sides=4))
    parts.append(ball("condyle", (0.19, 0, 0.79), 0.085))
    spine_h = 0.42 if style != "arcade" else 0.75
    parts.append(tube("spine", [(0.08, 0, 0.86), (-0.02, 0, 0.86 + spine_h * 0.6), (-0.12, 0, 0.86 + spine_h)], [0.07, 0.05, 0.025], sides=3))
    for s in (1, -1):
        parts.append(tube("zyg", [(0.12, 0.0, 0.86), (0.1, 0.2 * s, 0.9), (0.02, 0.3 * s, 0.86)], [0.05, 0.045, 0.03], sides=3))
    if style == "arcade":
        # Ribs as arches: they come down the sides and stand on the floor, square in section.
        for s in (1, -1):
            pts = [(0.0, 0.14 * s, 0.76), (-0.02, 0.62 * s, 0.62), (-0.04, 0.92 * s, 0.15), (-0.04, 0.95 * s, -0.55), (-0.04, 0.95 * s, -0.86)]
            parts.append(tube("rib", pts, [0.07, 0.06, 0.05, 0.05, 0.06], sides=0))
            plinth = bpy.data.meshes.new("plinth")
            bm = bmesh.new()
            bmesh.ops.create_cube(bm, size=1.0)
            bmesh.ops.scale(bm, vec=(0.16, 0.16, 0.06), verts=bm.verts)
            bm.to_mesh(plinth)
            o = link(bpy.data.objects.new("plinth", plinth))
            o.location = (-0.04, 0.95 * s, -0.9)
            parts.append(o)
        floor = bpy.data.meshes.new("floor")
        bm = bmesh.new()
        bmesh.ops.create_cube(bm, size=1.0)
        bmesh.ops.scale(bm, vec=(0.16, 1.7, 0.035), verts=bm.verts)
        bm.to_mesh(floor)
        o = link(bpy.data.objects.new("floor", floor))
        o.location = (0, 0, -0.93)
        parts.append(o)
        obj = to_mesh(parts, "vertebra")
        return obj
    for s in (1, -1):
        pts = rib_path(0.55, 0.72)
        pts = [(x, y * s, z) for x, y, z in pts]
        pts[0] = (0.0, 0.13 * s, 0.76)
        parts.append(tube("rib", pts, [0.1, 0.105, 0.1, 0.09, 0.075, 0.06, 0.04], sides=4))
    obj = to_mesh(parts, "vertebra")
    # Fuse the joints, as a sculptor would: voxel remesh, then relax.
    modify(obj, "REMESH", mode="VOXEL", voxel_size=0.018, adaptivity=0.0)
    modify(obj, "SMOOTH", factor=0.7, iterations=6)
    bake(obj)
    if style == "filigree":
        # Bone as lace: a coarse triangulation of the surface, kept only as its struts.
        modify(obj, "DECIMATE", ratio=0.012)
        modify(obj, "WIREFRAME", thickness=0.04, use_even_offset=True, use_relative_offset=False)
        modify(obj, "SUBSURF", levels=1)
        bake(obj)
    else:
        modify(obj, "DECIMATE", ratio=0.18)
        bake(obj)
    return smooth(obj)


# ---------------------------------------------------------------- the head

HINGE = Vector((-0.15, 0.0, 0.22))


def ellipsoid(name, co, axes, rot=(0, 0, 0), seg=32):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=seg, v_segments=seg // 2, radius=1.0)
    m = Matrix.Translation(co) @ Euler(rot).to_matrix().to_4x4() @ Matrix.Diagonal((*axes, 1))
    bmesh.ops.transform(bm, matrix=m, verts=bm.verts)
    bm.to_mesh(me)
    return link(bpy.data.objects.new(name, me))


def sculpt(name, solids, carves=(), voxel=0.022, relax=14, keep=0.3):
    """Fuse solids by voxel remesh (as DynaMesh would), carve, relax, thin out."""
    obj = to_mesh(solids, name)
    modify(obj, "REMESH", mode="VOXEL", voxel_size=voxel)
    modify(obj, "SMOOTH", factor=0.6, iterations=relax)
    bake(obj)
    if carves:
        cutter = to_mesh(list(carves), name + "-cut")
        modify(obj, "BOOLEAN", operation="DIFFERENCE", object=cutter, solver="EXACT")
        bake(obj)
        bpy.data.objects.remove(cutter, do_unlink=True)
        modify(obj, "REMESH", mode="VOXEL", voxel_size=voxel)
        modify(obj, "SMOOTH", factor=0.5, iterations=2)
        bake(obj)
    modify(obj, "DECIMATE", ratio=keep)
    bake(obj)
    return smooth(obj)


def head():
    """A viper's head as sculpture: smooth, fleshed, wider than the neck, the triangular
    jowls of the venom glands, heavy brows, mouth open on two fangs. Sizes are real
    semi-axes in body radii. Returns (upper, jaw); the jaw's origin is the hinge."""
    solids = [
        ellipsoid("cranium", (0.25, 0, 0.42), (0.62, 0.5, 0.3), (0, 0.06, 0)),
        ellipsoid("snout", (1.0, 0, 0.42), (0.6, 0.34, 0.2), (0, 0.1, 0)),
        ellipsoid("tip", (1.5, 0, 0.38), (0.22, 0.22, 0.14), (0, 0.15, 0)),
        ellipsoid("nape", (-0.35, 0, 0.4), (0.4, 0.36, 0.27)),
    ]
    for s in (1, -1):
        solids += [
            ellipsoid("jowl", (0.15, 0.42 * s, 0.26), (0.45, 0.24, 0.24), (0, 0, 0.35 * s)),
            ellipsoid("brow", (0.8, 0.3 * s, 0.55), (0.3, 0.11, 0.06), (0, 0.05, 0.12 * s)),
            ellipsoid("lip", (0.85, 0.33 * s, 0.24), (0.75, 0.07, 0.07), (0, 0, -0.12 * s)),
        ]
        solids.append(tube("fang", [(1.36, 0.22 * s, 0.26), (1.44, 0.21 * s, 0.02), (1.38, 0.19 * s, -0.24)], [0.05, 0.032, 0.006], sides=3))
        for i in range(7):  # palatine teeth
            x = 0.25 + i * 0.12
            solids.append(tube("tooth", [(x, 0.16 * s, 0.18), (x - 0.03, 0.15 * s, 0.06)], [0.02, 0.004], sides=2))
    carves = [ellipsoid("roof", (0.7, 0, 0.12), (0.82, 0.24, 0.1))]
    for s in (1, -1):
        carves += [ellipsoid("orbit", (0.78, 0.42 * s, 0.5), (0.1, 0.09, 0.09)), ellipsoid("nostril", (1.62, 0.12 * s, 0.44), (0.04, 0.03, 0.03))]
    up = sculpt("upper", solids, carves)
    jaw_solids = []
    for s in (1, -1):
        jaw_solids += [
            tube("ramus", [(-0.15, 0.4 * s, 0.08), (0.5, 0.33 * s, 0.02), (1.3, 0.14 * s, 0.02)], [0.075, 0.07, 0.05], sides=4),
            ellipsoid("quadrate", (-0.15, 0.4 * s, 0.1), (0.14, 0.09, 0.12)),
        ]
        for i in range(8):
            x = 0.25 + i * 0.13
            y = (0.37 - i * 0.028) * s
            jaw_solids.append(tube("tooth", [(x, y, 0.06), (x - 0.03, y, 0.17)], [0.02, 0.004], sides=2))
    jaw = sculpt("jaw", jaw_solids)
    # The jaw's origin at the hinge, so opening it is one rotation about Y.
    jaw.data.transform(Matrix.Translation(-HINGE))
    jaw.location = HINGE
    return up, jaw

# ---------------------------------------------------------------- materials, light, camera

def material(name, color, rough, coat=0.0, emission=None, metallic=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes["Principled BSDF"]
    p.inputs["Base Color"].default_value = (*color, 1)
    p.inputs["Roughness"].default_value = rough
    p.inputs["Metallic"].default_value = metallic
    p.inputs["Coat Weight"].default_value = coat
    if emission:
        p.inputs["Emission Color"].default_value = (*emission[0], 1)
        p.inputs["Emission Strength"].default_value = emission[1]
    return m


PORCELAIN = lambda: material("porcelain", (0.82, 0.8, 0.76), 0.38, coat=0.15)
LACQUER = lambda: material("lacquer", (0.012, 0.012, 0.014), 0.1, coat=1.0)
GLASS_INK = lambda: material("ink", (0.9, 0.9, 0.88), 0.25, emission=((1, 0.98, 0.94), 0.6))
VERMILION = lambda: material("vermilion", (1.0, 0.18, 0.08), 0.4, emission=((1.0, 0.2, 0.08), 3.0))


def assign(obj, mat):
    obj.data.materials.clear()
    obj.data.materials.append(mat)


def studio(dark=False):
    """A cyclorama under soft light, as sculpture is photographed; or night."""
    world = bpy.data.worlds.new("world")
    scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes["Background"]
    bg.inputs["Color"].default_value = (0.012, 0.012, 0.014, 1) if dark else (0.42, 0.42, 0.43, 1)
    bg.inputs["Strength"].default_value = 1.0
    if not dark:
        me = bpy.data.meshes.new("cyc")
        bm = bmesh.new()
        prof = [(y, 0.0) for y in (-40, -10, 0)] + [(math.sin(a) * 6, 6 - math.cos(a) * 6) for a in [i * math.pi / 16 for i in range(1, 9)]] + [(6, 30)]
        for i, (y, z) in enumerate(prof):
            for x in (-60, 60):
                bm.verts.new((x, y + 10, z))
        bm.verts.ensure_lookup_table()
        for i in range(len(prof) - 1):
            a, b, c, d = bm.verts[i * 2], bm.verts[i * 2 + 1], bm.verts[i * 2 + 3], bm.verts[i * 2 + 2]
            bm.faces.new((a, b, c, d))
        bm.to_mesh(me)
        cyc = link(bpy.data.objects.new("cyc", me))
        assign(cyc, material("cyc", (0.5, 0.5, 0.51), 0.9))
        smooth(cyc)
    key = bpy.data.lights.new("key", "AREA")
    key.energy, key.size = (2600 if not dark else 900), 8
    k = link(bpy.data.objects.new("key", key))
    k.location = (-7, -8, 12)
    k.rotation_euler = (math.radians(45), 0, math.radians(-40))
    fill = bpy.data.lights.new("fill", "AREA")
    fill.energy, fill.size = (900 if not dark else 250), 12
    f = link(bpy.data.objects.new("fill", fill))
    f.location = (10, -4, 5)
    f.rotation_euler = (math.radians(70), 0, math.radians(60))
    rim = bpy.data.lights.new("rim", "AREA")
    rim.energy, rim.size = 1400, 6
    rim.color = (0.85, 0.9, 1.0)
    r = link(bpy.data.objects.new("rim", rim))
    r.location = (2, 10, 9)
    r.rotation_euler = (math.radians(-50), 0, math.radians(180))


def camera(target, distance, elevation=22, azimuth=-35, lens=70):
    cam = bpy.data.cameras.new("cam")
    cam.lens = lens
    c = link(bpy.data.objects.new("cam", cam))
    el, az = math.radians(elevation), math.radians(azimuth)
    c.location = Vector(target) + Vector((math.cos(el) * math.sin(az), -math.cos(el) * math.cos(az), math.sin(el))) * distance
    c.rotation_euler = (Vector(target) - c.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = c
    return c


# ---------------------------------------------------------------- laying parts along a path

def path_curve(name, pts, radii):
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    sp = cu.splines.new("POLY")
    sp.points.add(len(pts) - 1)
    for p, c, r in zip(sp.points, pts, radii):
        p.co = (*c, 1)
        p.radius = r
    return link(bpy.data.objects.new(name, cu))


def lay(curve, part, spacing, mat=None):
    """Geometry Nodes: points every `spacing` along the curve, each carrying the part,
    turned to the curve (X along the tangent, Z to the normal) and scaled by radius."""
    ng = bpy.data.node_groups.new("lay", "GeometryNodeTree")
    ng.interface.new_socket("Geometry", in_out="INPUT", socket_type="NodeSocketGeometry")
    ng.interface.new_socket("Geometry", in_out="OUTPUT", socket_type="NodeSocketGeometry")
    N = ng.nodes
    L = ng.links
    gi, go = N.new("NodeGroupInput"), N.new("NodeGroupOutput")
    normal = N.new("GeometryNodeSetCurveNormal")
    normal.inputs["Mode"].default_value = "Z Up"
    pts = N.new("GeometryNodeCurveToPoints")
    pts.mode = "LENGTH"
    pts.inputs["Length"].default_value = spacing
    info = N.new("GeometryNodeObjectInfo")
    info.inputs["Object"].default_value = part
    a1 = N.new("FunctionNodeAlignRotationToVector")
    a1.axis = "X"
    a2 = N.new("FunctionNodeAlignRotationToVector")
    a2.axis = "Z"
    a2.pivot_axis = "X"
    inst = N.new("GeometryNodeInstanceOnPoints")
    radius = N.new("GeometryNodeInputRadius")
    L.new(gi.outputs[0], normal.inputs["Curve"])
    L.new(normal.outputs[0], pts.inputs["Curve"])
    L.new(pts.outputs["Tangent"], a1.inputs["Vector"])
    L.new(a1.outputs[0], a2.inputs["Rotation"])
    L.new(pts.outputs["Normal"], a2.inputs["Vector"])
    L.new(pts.outputs["Points"], inst.inputs["Points"])
    L.new(info.outputs["Geometry"], inst.inputs["Instance"])
    L.new(a2.outputs[0], inst.inputs["Rotation"])
    L.new(radius.outputs[0], inst.inputs["Scale"])
    real = N.new("GeometryNodeRealizeInstances")
    setm = N.new("GeometryNodeSetMaterial")
    setm.inputs["Material"].default_value = mat
    L.new(inst.outputs[0], real.inputs[0])
    L.new(real.outputs[0], setm.inputs["Geometry"])
    L.new(setm.outputs[0], go.inputs[0])
    mod = curve.modifiers.new("lay", "NODES")
    mod.node_group = ng
    return curve


def spiral(turns, r0, r1, z0, z1, n=400, phase=0.0, wobble=0.0):
    out = []
    for i in range(n):
        t = i / (n - 1)
        a = phase + t * turns * math.tau
        r = r0 + (r1 - r0) * t
        out.append((math.cos(a) * r, math.sin(a) * r, z0 + (z1 - z0) * t + math.sin(t * 9 + phase) * wobble))
    return out


def trefoil(turn, scale, lift=0.0, n=420, span=0.93):
    """A trefoil knot, left open: the serpent's own crossings, over and under."""
    out = []
    for i in range(n):
        t = i / (n - 1) * span * math.tau
        x, y, z = math.sin(t) + 2 * math.sin(2 * t), math.cos(t) - 2 * math.cos(2 * t), -math.sin(3 * t)
        c, s_ = math.cos(turn), math.sin(turn)
        out.append(((x * c - y * s_) * 1.25 * scale, (x * s_ + y * c) * 1.25 * scale, 2.2 + z * 1.1 + lift))
    return out


def rise(pts, length, height, n=40):
    """The neck lifts out of the coil, towards the head."""
    p, q = Vector(pts[-1]), Vector(pts[-2])
    t = (p - q).normalized()
    out = []
    for i in range(1, n + 1):
        u = i / n
        out.append(tuple(p + t * length * u + Vector((0, 0, height * math.sin(u * math.pi / 2)))))
    return out


def serpent(name, pts, size, part, upper, jaw, mat, jaw_open=0.55, trunk=None):
    """Tail to head: radius tapers to a point at the tail and narrows at the neck."""
    n = len(pts)
    radii = []
    for i in range(n):
        t = i / (n - 1)
        r = min(1.0, (t / 0.35) ** 0.7) * (1 - 0.15 * max(0, (t - 0.94) / 0.06))
        radii.append(max(0.08, r) * size)
    if trunk:
        # The recent run is the trunk; older history dwindles into tail, as in the runtime.
        dist = 0.0
        for i in range(n - 1, -1, -1):
            if i < n - 1:
                dist += (Vector(pts[i + 1]) - Vector(pts[i])).length
            k = min(1.0, max(0.0, (dist - trunk) / 4.0))
            radii[i] = size * (1 - 0.62 * k) * min(1.0, (i / (n - 1) / 0.04) ** 0.7 + 0.2)
    c = lay(path_curve(name, pts, radii), part, 0.3 * size, mat)
    p, q = Vector(pts[-1]), Vector(pts[-3])
    t = (p - q).normalized()
    side = t.cross(Vector((0, 0, 1))).normalized()
    up = side.cross(t).normalized()
    basis = Matrix((t, -side, up)).transposed().to_4x4()
    h = bpy.data.objects.new(name + "-head", None)
    link(h)
    h.matrix_world = Matrix.Translation(p + t * 0.5 * size) @ basis @ Matrix.Scale(size * 1.9, 4)
    for part_obj in (upper, jaw):
        inst = part_obj.copy()
        inst.data = part_obj.data
        link(inst)
        inst.parent = h
        inst.hide_render = False
        inst.location = (0, 0, 0)
        inst.data = part_obj.data.copy()
        if part_obj is jaw:
            inst.location = HINGE
            inst.rotation_euler = (0, jaw_open, 0)
    for o in [c] + list(h.children):
        if o.type == "MESH" or o.type == "CURVE":
            o.data.materials.clear()
            o.data.materials.append(mat)
    return c, h




# ---------------------------------------------------------------- the site: a run as architecture

def glow_material(name, alpha, strength, color=(0.95, 0.94, 0.9)):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    em = nt.nodes.new("ShaderNodeEmission")
    em.inputs["Color"].default_value = (*color, 1)
    em.inputs["Strength"].default_value = strength
    tr = nt.nodes.new("ShaderNodeBsdfTransparent")
    mix = nt.nodes.new("ShaderNodeMixShader")
    mix.inputs[0].default_value = alpha
    nt.links.new(tr.outputs[0], mix.inputs[1])
    nt.links.new(em.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs[0])
    if hasattr(m, "surface_render_method"):
        m.surface_render_method = "BLENDED"
    m.use_backface_culling = False
    return m


def slab_mesh(name, filled, cw, cd, thick):
    """Top, bottom and the walls on the footprint's boundary; blank cells are voids."""
    H, W = len(filled), max((len(r) for r in filled), default=0)
    f = lambda x, y: 0 <= y < H and 0 <= x < len(filled[y]) and filled[y][x]
    bm = bmesh.new()
    def quad(a, b, c, d):
        bm.faces.new([bm.verts.new(v) for v in (a, b, c, d)])
    edges = []
    for y in range(H):
        for x in range(len(filled[y])):
            if not f(x, y):
                continue
            x0, x1, y0, y1 = x * cw, (x + 1) * cw, -y * cd, -(y + 1) * cd
            quad((x0, y0, 0), (x1, y0, 0), (x1, y1, 0), (x0, y1, 0))
            quad((x0, y0, -thick), (x0, y1, -thick), (x1, y1, -thick), (x1, y0, -thick))
            for open_, a, b in ((not f(x, y - 1), (x0, y0), (x1, y0)), (not f(x, y + 1), (x0, y1), (x1, y1)), (not f(x - 1, y), (x0, y0), (x0, y1)), (not f(x + 1, y), (x1, y0), (x1, y1))):
                if open_:
                    quad((*a, 0), (*b, 0), (*b, -thick), (*a, -thick))
                    edges.append((a, b))
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-4)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    return link(bpy.data.objects.new(name, me)), edges


def bar(name, a, b, r):
    return tube(name, [a, ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2), b], [r, r, r], sides=0, resolution=1)


def site(data_path):
    import json, random
    data = json.load(open(data_path, encoding="utf8"))
    cw, cd = data["cell"]
    world = bpy.data.worlds.new("night")
    scene.world = world
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.004, 0.004, 0.005, 1)
    face = glow_material("face", 0.13, 1.0)
    wall = glow_material("wall", 0.42, 1.6)
    line = glow_material("line", 1.0, 6.0)
    faint = glow_material("faint", 1.0, 0.12, (0.6, 0.62, 0.66))
    grid_mat = glow_material("gridline", 1.0, 0.06, (0.6, 0.62, 0.66))
    disc = glow_material("disc", 0.3, 1.8)
    lo = Vector((1e9, 1e9, 1e9)); hi = -lo
    for p in data["planes"]:
        o = Vector(p["origin"])
        slab, edges = slab_mesh(p["key"], p["filled"], cw, cd, 0.14)
        slab.location = o
        assign(slab, face)
        wire = slab.copy(); wire.data = slab.data.copy(); link(wire)
        modify(wire, "WIREFRAME", thickness=0.018, use_even_offset=True)
        assign(wire, line)
        # Walls stand on the outer boundary: the building's skin, faint, a storey tall.
        h = 0.55 if p["kind"] == "floor" else 0.32
        skin = glow_material("skin", 0.05, 1.0)
        for (a, b) in edges:
            if p["kind"] == "floor":
                me = bpy.data.meshes.new("wall"); bm = bmesh.new()
                bm.faces.new([bm.verts.new((v[0] + o.x, v[1] + o.y, o.z + hz)) for v, hz in ((a, 0), (b, 0), (b, h), (a, h))])
                bm.to_mesh(me); wo = link(bpy.data.objects.new("wall", me)); assign(wo, skin)
                top = bar("top", (a[0] + o.x, a[1] + o.y, o.z + h), (b[0] + o.x, b[1] + o.y, o.z + h), 0.006); assign(top, faint)
            if p["kind"] == "callable":
                n = max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / 0.18))
                for i in range(n + 1):
                    x = a[0] + (b[0] - a[0]) * i / n; y = a[1] + (b[1] - a[1]) * i / n
                    post = bar("post", (x + o.x, y + o.y, o.z), (x + o.x, y + o.y, o.z + h), 0.012)
                    assign(post, line)
                rail = bar("rail", (a[0] + o.x, a[1] + o.y, o.z + h), (b[0] + o.x, b[1] + o.y, o.z + h), 0.014)
                assign(rail, line)
        # A room on every sentence, as tall as the times it ran: where the program dwelt.
        room = glow_material("room", 0.16, 1.4)
        for y, row in enumerate(p.get("visits", [])):
            for x, v in enumerate(row):
                if not v or not p["filled"][y][x]:
                    continue
                hgt = min(1.6, 0.1 + 0.28 * math.log2(1 + v))
                me = bpy.data.meshes.new("room"); bm = bmesh.new(); bmesh.ops.create_cube(bm, size=1.0)
                bmesh.ops.scale(bm, vec=(cw * 0.86, cd * 0.8, hgt), verts=bm.verts)
                bmesh.ops.translate(bm, vec=(o.x + (x + 0.5) * cw, o.y - (y + 0.5) * cd, o.z + hgt / 2), verts=bm.verts)
                bm.to_mesh(me); ro = link(bpy.data.objects.new("room", me)); assign(ro, room)
                ed = ro.copy(); ed.data = me.copy(); link(ed)
                modify(ed, "WIREFRAME", thickness=0.008); assign(ed, wall)
        for an in p["anchors"]:
            for i in range(an["iterations"]):
                me = bpy.data.meshes.new("disc"); bm = bmesh.new()
                bmesh.ops.create_cone(bm, cap_ends=True, segments=48, radius1=0.34, radius2=0.34, depth=0.06)
                bm.to_mesh(me)
                d = link(bpy.data.objects.new("disc", me))
                d.location = (o.x + (an["x"] + 0.5) * cw, o.y - (an["y"] + 0.5) * cd, o.z - 0.3 - i * 0.16)
                assign(d, disc)
                rim = d.copy(); rim.data = me.copy(); link(rim)
                modify(rim, "WIREFRAME", thickness=0.01); assign(rim, line)
        W = max(len(r) for r in p["filled"]) * cw; D = len(p["filled"]) * cd
        for cx, cy in ((0, 0), (W, 0), (0, -D), (W, -D)):
            pl = bar("plumb", (o.x + cx, o.y + cy, 0), (o.x + cx, o.y + cy, o.z - 0.14), 0.006)
            assign(pl, faint)
        lo = Vector(map(min, lo, o + Vector((0, -D, 0)))); hi = Vector(map(max, hi, o + Vector((W, 0, 0))))
    for q in data["path"]:
        lo = Vector(map(min, lo, q)); hi = Vector(map(max, hi, q))
    centre = (lo + hi) / 2
    # The ground: a drafting grid under the buildings, a city of faint boxes beyond.
    me = bpy.data.meshes.new("grid"); bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=90, y_segments=90, size=45)
    bm.to_mesh(me)
    grid = link(bpy.data.objects.new("grid", me)); grid.location = (centre.x, centre.y, 0)
    modify(grid, "WIREFRAME", thickness=0.012); assign(grid, grid_mat)
    ground = link(bpy.data.objects.new("ground", bpy.data.meshes.new("ground")))
    bm = bmesh.new(); bmesh.ops.create_grid(bm, x_segments=1, y_segments=1, size=200); bm.to_mesh(ground.data)
    ground.location = (centre.x, centre.y, -0.01)
    assign(ground, material("ground", (0.0015, 0.0015, 0.0018), 0.9))
    rnd = random.Random(3)
    city = []
    for i in range(700):
        x, y = centre.x + rnd.uniform(-60, 60), centre.y + rnd.uniform(-60, 60)
        if abs(x - centre.x) < (hi.x - lo.x) / 2 + 12 and abs(y - centre.y) < (hi.y - lo.y) / 2 + 12:
            continue
        w, d_, h = rnd.uniform(0.6, 2.4), rnd.uniform(0.6, 2.4), rnd.uniform(0.3, 1) ** 3 * 3.5
        me = bpy.data.meshes.new("b"); bm = bmesh.new(); bmesh.ops.create_cube(bm, size=1.0)
        bmesh.ops.scale(bm, vec=(w, d_, h), verts=bm.verts); bmesh.ops.translate(bm, vec=(x, y, h / 2), verts=bm.verts)
        bm.to_mesh(me); city.append(link(bpy.data.objects.new("b", me)))
    blocks = to_mesh(city, "city")
    assign(blocks, glow_material("city", 1.0, 0.0))
    edges = blocks.copy(); edges.data = blocks.data.copy(); link(edges)
    modify(edges, "WIREFRAME", thickness=0.02); assign(edges, glow_material("cityline", 1.0, 0.09, (0.7, 0.72, 0.78)))
    # The Leviathan along the actual trace.
    path = [tuple(q) for q in data["path"]]
    serpent("leviathan", path, 0.34, part, upper, jaw, PORCELAIN(), 0.6, trunk=13)
    red = VERMILION()
    for t in data["threads"]:
        if t["kind"] == "self":
            continue
        a, b = Vector(data["steps"][t["from"] - 1]["at"]), Vector(data["steps"][t["to"] - 1]["at"])
        mid = (a + b) / 2 + Vector((0, 0, 0.8 + (a - b).length * 0.15))
        th = tube("thread", [tuple(a + Vector((0, 0, 0.2))), tuple(mid), tuple(b + Vector((0, 0, 0.2)))], [0.025, 0.02, 0.025], sides=2)
        th.data.materials.append(red)
    key = bpy.data.lights.new("key", "SUN"); key.energy = 7.0; key.angle = 0.2
    k = link(bpy.data.objects.new("key", key)); k.rotation_euler = (math.radians(50), 0, math.radians(-30))
    fill = bpy.data.lights.new("fill", "SUN"); fill.energy = 0.6; fill.color = (0.7, 0.75, 1.0)
    f = link(bpy.data.objects.new("fill", fill)); f.rotation_euler = (math.radians(60), 0, math.radians(150))
    cam = bpy.data.cameras.new("cam")
    c = link(bpy.data.objects.new("cam", cam))
    size = (hi - lo).length
    if args.view == "axo":
        cam.type = "ORTHO"
        d = Vector((1, -1.15, 0.95)).normalized()
        c.location = centre + d * 200
        cam.clip_end = 1000
        rot = (-d).to_track_quat("-Z", "Y").to_matrix()
        right, upv = rot.col[0], rot.col[1]
        pts_ = [Vector(q) for q in data["path"]] + [Vector((x, y, z)) for x in (lo.x, hi.x) for y in (lo.y, hi.y) for z in (0, hi.z)]
        us = [(q - centre).dot(right) for q in pts_]; vs = [(q - centre).dot(upv) for q in pts_]
        w_, h_ = max(us) - min(us), max(vs) - min(vs)
        centre = centre + right * (max(us) + min(us)) / 2 + upv * (max(vs) + min(vs)) / 2
        c.location = centre + d * 200
        rx, ry = (int(v) for v in args.size.split("x"))
        cam.ortho_scale = max(w_, h_ * rx / ry) * 1.12 if rx >= ry else max(w_ * ry / rx, h_) * 1.12
        cam.sensor_fit = "AUTO"
    elif args.view == "low":
        cam.lens = 30
        d = Vector((0.6, -1.0, 0.28)).normalized()
        c.location = centre + d * size * 0.75 + Vector((0, 0, -centre.z * 0.4))
    else:
        cam.lens = 50
        head_at = Vector(data["path"][-1])
        d = Vector((0.4, -1.0, 0.35)).normalized()
        centre = head_at
        c.location = head_at + d * 6
    c.rotation_euler = (centre - c.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = c


# ---------------------------------------------------------------- scenes

def render(out, size, samples=48):
    w, hgt = (int(v) for v in size.split("x"))
    scene.render.engine = "BLENDER_EEVEE"
    scene.render.resolution_x, scene.render.resolution_y = w, hgt
    scene.eevee.taa_render_samples = samples
    if hasattr(scene.eevee, "use_raytracing"):
        scene.eevee.use_raytracing = True
    if hasattr(scene.eevee, "use_shadows"):
        scene.eevee.use_shadows = True
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.render.filepath = out
    bpy.ops.render.render(write_still=True)


import time
T0 = time.time()
part = vertebra(args.style)
print("TIME vertebra", round(time.time() - T0, 1))
part.hide_render = True
part.hide_viewport = True
part.location = (0, 0, -100)
upper, jaw = head()
if args.style == "filigree":
    for o in (upper, jaw):
        modify(o, "DECIMATE", ratio=0.06)
        modify(o, "WIREFRAME", thickness=0.03, use_even_offset=True, use_relative_offset=False)
        modify(o, "SUBSURF", levels=1)
        bake(o)
        smooth(o)
print("TIME head", round(time.time() - T0, 1))
for o in (upper, jaw):
    o.hide_render = True
    o.location.z -= 100

if args.export:
    import os
    os.makedirs(args.export, exist_ok=True)
    for o in bpy.data.objects:
        o.select_set(False)
    part.location = (0, 0, 0)
    part.hide_viewport = False
    # Instanced hundreds of times at runtime: keep each vertebra light.
    tris = sum(len(p_.vertices) - 2 for p_ in part.data.polygons)
    if tris > 2400:
        modify(part, "DECIMATE", ratio=2400 / tris)
        bake(part)
    for o in (upper, jaw):
        t_ = sum(len(p_.vertices) - 2 for p_ in o.data.polygons)
        if t_ > 16000:
            modify(o, "DECIMATE", ratio=16000 / t_)
            bake(o)
    print("TRIS", sum(len(p_.vertices) - 2 for p_ in part.data.polygons), [sum(len(p_.vertices) - 2 for p_ in o.data.polygons) for o in (upper, jaw)])
    part.select_set(True)
    bpy.context.view_layer.objects.active = part
    bpy.ops.export_scene.gltf(filepath=os.path.join(args.export, f"vertebra-{args.style}.glb"), use_selection=True, export_apply=True, export_yup=True)
    part.select_set(False)
    upper.location.z += 100
    jaw.location = HINGE
    for o in (upper, jaw):
        o.select_set(True)
    bpy.ops.export_scene.gltf(filepath=os.path.join(args.export, "head.glb"), use_selection=True, export_apply=True, export_yup=True)
    print("EXPORTED", args.export)
    sys.exit(0)

if args.scene == "parts":
    studio()
    for o in (part, upper, jaw):
        o.hide_render = False
    part.location = (-1.4, 0, 1.0)
    part.rotation_euler = (0, 0, math.radians(-60))
    upper.location = (0.6, 0, 0.6)
    jaw.location = Vector((0.6, 0, 0.6)) + HINGE
    jaw.rotation_euler = (0, 0.5, 0)
    m = PORCELAIN()
    for o in (part, upper, jaw):
        assign(o, m)
    camera((0.2, 0, 1.0), 9, elevation=14, azimuth=-28, lens=60)
elif args.scene == "pair":
    # Two serpents, each wound round the other: the image of a mutual dependency.
    studio()
    a = trefoil(0.0, 1.0)
    b = trefoil(math.pi / 3, 0.9, lift=0.5)
    a += rise(a, 2.6, 2.4)
    b += rise(b, 2.4, 1.6)
    serpent("white", a, 0.42, part, upper, jaw, PORCELAIN(), 0.7)
    serpent("black", b, 0.42, part, upper, jaw, LACQUER(), 0.45)
    camera((0, 0, 2.6), 21, elevation=16, azimuth=-20, lens=58)
elif args.scene == "single":
    studio(dark=True)
    a = spiral(3.2, 3.6, 1.2, 0.3, 2.6, phase=0.4, wobble=0.2)
    a += rise(a, 2.4, 2.0)
    serpent("one", a, 0.42, part, upper, jaw, GLASS_INK() if args.style == "filigree" else PORCELAIN(), 0.6)
    floor = bpy.data.meshes.new("floor")
    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=60, y_segments=60, size=30)
    bm.to_mesh(floor)
    fo = link(bpy.data.objects.new("floor", floor))
    assign(fo, material("floor", (0.02, 0.02, 0.022), 0.6))
    camera((0, 0, 2.2), 21, elevation=24, azimuth=-30, lens=58)
elif args.scene == "site":
    site(args.data)
elif args.scene == "close":
    studio(dark=args.style == "filigree")
    a = spiral(1.2, 3.2, 2.0, 0.3, 1.2, phase=0.0, wobble=0.1)
    a += rise(a, 2.0, 1.6)
    serpent("one", a, 0.5, part, upper, jaw, GLASS_INK() if args.style == "filigree" else PORCELAIN(), 0.75)
    end = Vector(a[-1])
    camera(tuple(end + Vector((-0.6, 0, -0.3))), 7.5, elevation=12, azimuth=-70, lens=70)

if args.out:
    render(bpy.path.abspath(args.out) if args.out.startswith("//") else __import__("os").path.abspath(args.out), args.size)
    print("TIME render", round(time.time() - T0, 1))
    print("RENDERED", args.out)
