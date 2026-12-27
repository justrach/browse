"""Procedural Browse character studio. Run through tools/make-guides.mjs."""

import colorsys
import random
import sys

import bpy
import os
import math as m
import numpy as np
from mathutils import Vector
from pathlib import Path

P = Path(os.environ["FRAME_DIR"])
motion = bool(os.getenv("MOTION"))
S = 288 if motion else 480
C = bpy.context
D = bpy.data
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = C.scene
scene.render.engine = "CYCLES"
scene.cycles.samples = 4 if motion else 12
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 3
scene.cycles.glossy_bounces = 2
scene.cycles.diffuse_bounces = 1
scene.cycles.seed = 24
scene.render.resolution_x = scene.render.resolution_y = S
scene.render.resolution_percentage = 100
scene.render.film_transparent = True
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.render.image_settings.color_depth = "8"
scene.render.image_settings.compression = 15
scene.view_settings.view_transform = "Khronos PBR Neutral"
scene.world = D.worlds.new("Studio")
scene.world.color = (0.44, 0.49, 0.58)
obj = D.cameras.new("Front")
cam = D.objects.new("Camera", obj)
C.collection.objects.link(cam)
scene.camera = cam
obj.type = "ORTHO"
obj.ortho_scale = 2.38
cam.location = (0, -7, 0)
cam.rotation_euler = (m.pi * 0.5, 0, 0)


def softbox(pos, radius, power, color=(1, 1, 1)):
    bpy.ops.object.light_add(type="AREA", location=pos)
    a = C.object
    a.data.energy = power
    a.data.color = color
    a.data.shape = "DISK"
    a.data.size = radius
    a.rotation_euler = (-a.location).to_track_quat("-Z", "Y").to_euler()


softbox((-3.7, -4.3, 5.4), 3.1, 545, (1, 0.93, 0.87))
softbox((4, -3, 2), 4.8, 195, (0.78, 0.90, 1))
softbox((2.6, 2.8, 4.4), 3.4, 750, (0.88, 0.94, 1))
softbox((-3, 1, -2.1), 3.8, 148, (1, 0.87, 0.79))
softbox((0.2, -2.5, -3.7), 5, 45, (1, 0.86, 0.78))


def mat(name, color, rough=0.34, coat=0.14, spec=0.45):
    a = D.materials.new(name)
    a.use_nodes = True
    b = a.node_tree.nodes.get("Principled BSDF")
    for k, v in [
        ("Base Color", (*color, 1)),
        ("Roughness", rough),
        ("Specular IOR Level", spec),
        ("Coat Weight", coat),
        ("Coat Roughness", rough * 0.82),
    ]:
        b.inputs[k].default_value = v
    return a


eye = mat("Espresso", (0.012, 0.012, 0.022), 0.22, 0.05, 0.19)
frame = mat("Navy", (0.014, 0.028, 0.033), 0.32, 0.14, 0.30)


def glue(o, material):
    o.data.materials.append(material)
    o.parent = root
    for f in o.data.polygons:
        f.use_smooth = True
    return o


def ellipsoid(pos, rad, material):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=32, location=pos)
    o = glue(C.object, material)
    o.scale = rad
    return o


def ring(pos, s):
    bpy.ops.mesh.primitive_torus_add(
        location=pos,
        rotation=(m.pi / 2, 0, s * 0.23),
        major_radius=0.263,
        minor_radius=0.031,
        major_segments=80,
        minor_segments=16,
    )
    return glue(C.object, frame)


def curve(points, r):
    c = D.curves.new("Bridge", "CURVE")
    c.dimensions = "3D"
    c.bevel_depth = r
    c.bevel_resolution = 5
    s = c.splines.new("BEZIER")
    s.bezier_points.add(len(points) - 1)
    for p, v in zip(s.bezier_points, points):
        p.co = v
        p.handle_left_type = p.handle_right_type = "AUTO"
    c.resolution_u = 18
    o = D.objects.new("Bridge", c)
    C.collection.objects.link(o)
    o.data.materials.append(frame)
    o.parent = root


def recipe(name):
    """A stable seed controls silhouette, palette, face and gesture."""
    rng = random.Random(os.getenv("GUIDE_SEED", "pacific") + ":" + name)
    u = rng.uniform
    shape, hue = {
        "atlas": ("peak", 265),
        "echo": ("flower", 346),
        "muse": ("sun", 44),
        "sage": ("sprout", 175),
        "patch": ("pixel", 226),
    }.get(name, (rng.choice(["peak", "flower", "sun", "sprout", "pixel"]), u(0, 360)))
    rgb = colorsys.hsv_to_rgb((hue + u(-4, 4)) % 360 / 360, u(0.81, 0.94), 0.99)
    return dict(
        shape=shape, color=tuple(v ** 2.2 for v in rgb), lobes=rng.randint(5, 6),
        depth=u(0.57, 0.71), width=u(0.066, 0.086), height=u(0.109, 0.141),
        spacing=u(0.167, 0.238), gaze=u(-0.06, 0.026), accent=u(0.86, 1.07),
        blink=rng.randint(7, 17), tilt=u(-8, 8), swing=u(16, 29) * rng.choice([-1, 1]),
        roll=u(5, 14), hop=u(0.03, 0.086),
    )


def rounded(x, power):
    return np.sign(x) * np.abs(x) ** power


def generate(x, y, z, angle, spec):
    shape, depth, amount = spec["shape"], spec["depth"], spec["accent"]
    edge = x * x + z * z
    if shape == "pixel":
        return 0.86 * rounded(x, 0.57), depth * rounded(y, 0.66), 0.71 * rounded(z, 0.57)
    if shape == "sprout":
        return 0.825 * x * (1 - 0.21 * z), depth * y, 0.74 * z - 0.12 + 0.12 * x * x
    if shape == "peak":
        r = 0.817 + 0.139 * amount * np.cos(3 * (angle - m.pi / 2)) * edge ** 1.5
        return x * r * 1.04, y * depth, z * r - 0.09
    if shape == "flower":
        petal = np.cos(spec["lobes"] * (angle - m.pi / 2))
        r = 0.853 + amount * (0.142 * petal - 0.023 * (2 * petal * petal - 1)) * edge ** 2.3
    else:
        r = 0.861 + 0.123 * amount * np.cos(8 * angle) * edge ** 3.75
    return r * x, depth * y, r * z


def decorate(spec):
    if spec["shape"] == "sprout":
        leaf = mat("Leaves", (0.20, 0.76, 0.075))
        for side in (-1, 1):
            o = ellipsoid((side * 0.15, 0.028, 0.70), (0.123, 0.11, 0.32 if side == 1 else 0.25), leaf)
            o.rotation_euler.y = side * (0.76 if side == 1 else 1.24)
    if spec["shape"] == "pixel":
        for side in (-1, 1):
            ellipsoid((side * 0.848, 0, -0.04), (0.15, 0.24, 0.29), frame)
        curve([(0, 0, 0.65), (0.055, 0, 0.86)], 0.032)
        ellipsoid((0.055, 0, 0.88), (0.112,) * 3, mat("Beacon", (1, 0.52, 0.03)))


def surface(n, spec):
    # Polar coordinates from front to back, leaving a continuous surface.
    a, b = 168, 98
    u, v = np.meshgrid(np.arange(a) * m.tau / a, np.linspace(0.0001, m.pi - 0.0001, b))
    x = np.cos(u) * np.sin(v)
    y = -np.cos(v)
    z = np.sin(u) * np.sin(v)
    if n == "scout":
        # Smooth union of cloud puffs.
        f = np.zeros_like(x) + 1.65
        l = f * 0.0
        for i in range(19):
            r = (l + f) * 0.5
            sdf = 10.0
            for px, py, pz, w, h, d in [
                (-0.06, -0.07, -0.10, 0.72, 0.71, 0.55),
                (-0.53, 0, -0.15, 0.46, 0.46, 0.47),
                (0.53, 0, -0.155, 0.458, 0.46, 0.45),
                (-0.52, 0.07, 0.245, 0.31, 0.33, 0.345),
                (0.035, 0, 0.38, 0.47, 0.46, 0.485),
                (0.46, 0.04, 0.235, 0.30, 0.32, 0.345),
                (0.03, 0.02, -0.36, 0.51, 0.34, 0.445),
            ]:
                k = 0.125
                part = (
                    np.sqrt(
                        ((x * r - px) / w) ** 2
                        + ((y * r - py) / d) ** 2
                        + ((z * r - pz) / h) ** 2
                    )
                    - 1
                ) * min(w, d, h)
                sdf = np.minimum(part, sdf) - np.maximum(
                    k - np.abs(part - sdf), 0
                ) ** 2 / (4 * k)
            l = np.where(sdf < 0, r, l)
            f = np.where(sdf >= 0, r, f)
        x = x * r
        y = y * r
        z = z * r - 0.044
        color = (0.016, 0.337, 0.955)
    elif n == "tally":
        # Bean with a gentle asymmetric lift.
        x = 0.922 * x * (1.0 - 0.18 * z)
        y = 0.68 * y * (1.0 - 0.16 * z)
        z = 0.83 * z + 0.24 * x * x + 0.094 * x - 0.038
        color = (0.076, 0.73, 0.378)
    elif n == "pip":
        # Raised points with pillowy tips.
        edge = x * x + z * z
        r = 0.811 + 0.207 * np.cos(4 * u) * edge**1.95 - 0.022 * np.cos(8 * u) * edge**4
        x = x * r
        z = z * r
        y = y * 0.58
        color = (1.0, 0.375, 0.022)
    else:
        x, y, z = generate(x, y, z, u, spec)
        color = spec["color"]
    verts = np.stack((x, y, z), -1).reshape((-1, 3))
    faces = []
    for j in range(b - 1):
        for i in range(a):
            p = a * j + i
            q = a * j + (i + 1) % a
            faces.append((p, p + a, q + a, q))
    faces.append(tuple(range(a)))
    faces.append(tuple(range(a * (b - 1), a * b))[::-1])
    geometry = D.meshes.new(n)
    geometry.from_pydata(verts.tolist(), [], faces)
    geometry.update()
    o = D.objects.new(n, geometry)
    C.collection.objects.link(o)
    return glue(o, mat(n, color, 0.34, 0.17, 0.43))


def build(n, spec):
    global root
    root = D.objects.new(n + " motion", None)
    C.collection.objects.link(root)
    body = surface(n, spec)
    if n not in originals:
        decorate(spec)
    eyes = []
    if n == "tally":
        for s in [-1, 1]:
            ring((0.317 * s, -0.669, -0.045), s)
            curve(
                [
                    (0.57 * s, -0.605, -0.04),
                    (0.755 * s, -0.475, -0.055),
                    (0.89 * s, -0.223, -0.057),
                ],
                0.024,
            )
        curve(
            [(-0.077, -0.724, -0.025), (0, -0.731, 0.009), (0.077, -0.724, -0.025)],
            0.027,
        )
    for s in [-1, 1]:
        width, height, x, z = {
            "scout": (0.071, 0.125, 0.171, -0.043),
            "tally": (0.059, 0.105, 0.281, -0.058),
            "pip": (0.062, 0.112, 0.152, -0.058),
        }.get(n, (spec["width"], spec["height"], spec["spacing"], spec["gaze"]))
        hit, pt, normal, idx = body.ray_cast((s * x, -2, z), (0, 1, 0))
        assert hit
        o = ellipsoid((s * x, pt.y - 0.005, z), (width, 0.045, height), eye)
        o.rotation_euler = (
            normal.rotation_difference(Vector((0, -1, 0))).inverted().to_euler()
        )
        eyes.append((o, o.scale.copy(), o.location.copy()))
    return root, eyes


originals = ("scout", "tally", "pip")
for name in sys.argv[sys.argv.index("--") + 1:]:
    spec = recipe(name)
    root, eyes = build(name, spec)
    for k in range(24 if motion else 1):
        t = k / 24
        pulse = lambda pos, width: m.exp(-(((t - pos) / width) ** 2))
        s = m.sin(m.pi * t) ** 2
        swivel = s * m.sin(2 * m.pi * t)
        blink = 1.0 - 0.91 * pulse(
            {"scout": 7, "tally": 12, "pip": 16}.get(name, spec["blink"]) / 24, 0.044
        )
        lift = 0.04 * s
        if name == "scout":
            angles = (-4 + 4 * s, 4 + 9 * swivel, 11 - 33 * swivel)
        elif name == "tally":
            angles = (-2 + 9 * s - 10 * pulse(0.56, 0.12), -5 - 5 * s, -6 + 15 * s)
        elif name == "pip":
            angles = (-4 + 6 * s, 6 + 17 * swivel, -10 + 18 * s)
        else:
            lift = spec["hop"] * s
            tilt, swing, roll = spec["tilt"], spec["swing"], spec["roll"]
            shape = spec["shape"]
            nod = 9 * pulse(0.46, 0.13)
            if shape == "pixel":
                angles = (-3 + nod, 1 - roll * s, -6 + swing * s)
            elif shape == "sprout":
                angles = (2 - nod, tilt + roll * swivel, -9 + 14 * s)
            elif shape == "sun":
                angles = (-6 + nod, tilt + 45 * s, -9 + swing * swivel)
            elif shape == "peak":
                angles = (-6 + nod, tilt + 6 * swivel, -6 + 32 * swivel)
            else:
                angles = (-3 + nod, tilt - roll * s, 9 + swing * swivel)
        root.rotation_euler = [m.radians(i) for i in angles]
        root.location = (0, 0, lift)
        for o, scale, pos in eyes:
            o.scale.z = scale.z * blink
        scene.render.filepath = str(
            P / (name + ("%02d" % k if motion else "") + ".png")
        )
        bpy.ops.render.render(write_still=True)
    for o in list(root.children) + [root]:
        D.objects.remove(o, do_unlink=True)
