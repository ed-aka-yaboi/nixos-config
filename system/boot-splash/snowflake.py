# The NixOS snowflake as a 3D line drawing: each lambda (traced by potrace
# into GeoJSON) is extruded into a slab, and the whole thing tumbles about a
# diagonal axis like one of Asuka's spell cubes. Writes one full turn as
# logo-0.png .. logo-<frames-1>.png: front edges solid, hidden edges faint.
#
# usage: snowflake.py LAMBDAS.json OUTDIR SIZE FRAMES RRGGBB
import json
import math
import sys

import cairo

geojson, outdir = sys.argv[1], sys.argv[2]
size, frames = int(sys.argv[3]), int(sys.argv[4])
colour = [int(sys.argv[5][i : i + 2], 16) / 255 for i in (0, 2, 4)]

THICKNESS = 0.3  # of the snowflake's radius
CAMERA = 6.0  # distance from the centre, in radii (mild perspective)
AXIS = (1, 1, 1)  # tumble axis; the snowflake starts face-on
HIDDEN = 0.25  # opacity of the hidden edges
LINE = size / 140  # line width in pixels


def corners(ring, tolerance):
    """Ramer-Douglas-Peucker on a closed ring: drop potrace's in-line points."""

    def rdp(points):
        (ax, ay), (bx, by) = points[0], points[-1]
        length = math.hypot(bx - ax, by - ay) or 1
        far, index = 0, 0
        for i, (px, py) in enumerate(points[1:-1], 1):
            distance = abs((bx - ax) * (ay - py) - (ax - px) * (by - ay)) / length
            if distance > far:
                far, index = distance, i
        if far <= tolerance:
            return [points[0]]
        return rdp(points[: index + 1]) + rdp(points[index:])

    ring = ring[:-1]  # GeoJSON repeats the first point at the end
    # split at the point farthest from the first, so both halves are open paths
    split = max(range(len(ring)), key=lambda i: math.dist(ring[0], ring[i]))
    return rdp(ring[: split + 1]) + rdp(ring[split:] + ring[:1])


with open(geojson) as file:
    rings = [f["geometry"]["coordinates"][0] for f in json.load(file)["features"]]
points = [p for ring in rings for p in ring]
cx = (min(x for x, _ in points) + max(x for x, _ in points)) / 2
cy = (min(y for _, y in points) + max(y for _, y in points)) / 2
radius = max(math.hypot(x - cx, y - cy) for x, y in points)
lambdas = [
    [((x - cx) / radius, (y - cy) / radius) for x, y in corners(ring, radius / 150)]
    for ring in rings
]


def prism(outline):
    """A lambda extruded to THICKNESS: faces as (normal, vertices, is_cap)."""
    half = THICKNESS / 2
    area = sum(
        x0 * y1 - x1 * y0
        for (x0, y0), (x1, y1) in zip(outline, outline[1:] + outline[:1])
    )
    turn = 1 if area > 0 else -1  # which side of each edge is outside
    faces = [
        ((0, 0, 1), [(x, y, half) for x, y in outline], True),
        ((0, 0, -1), [(x, y, -half) for x, y in outline], True),
    ]
    for (x0, y0), (x1, y1) in zip(outline, outline[1:] + outline[:1]):
        length = math.hypot(x1 - x0, y1 - y0)
        normal = (turn * (y1 - y0) / length, -turn * (x1 - x0) / length, 0)
        side = [(x0, y0, half), (x1, y1, half), (x1, y1, -half), (x0, y0, -half)]
        faces.append((normal, side, False))
    return faces


solids = [prism(outline) for outline in lambdas]


def rotation(angle):
    """Rodrigues: rotation by `angle` about AXIS, as a function on vectors."""
    n = math.hypot(*AXIS)
    kx, ky, kz = (a / n for a in AXIS)
    c, s = math.cos(angle), math.sin(angle)

    def rotate(v):
        x, y, z = v
        dot = (kx * x + ky * y + kz * z) * (1 - c)
        return (
            x * c + (ky * z - kz * y) * s + kx * dot,
            y * c + (kz * x - kx * z) * s + ky * dot,
            z * c + (kx * y - ky * x) * s + kz * dot,
        )

    return rotate


# Every vertex lies within this sphere; its perspective outline must fit
sphere = math.hypot(1, THICKNESS / 2)
reach = sphere * CAMERA / math.sqrt(CAMERA**2 - sphere**2)
scale = (size / 2 - LINE) / reach


def project(p):
    x, y, z = p
    k = scale * CAMERA / (CAMERA - z)
    return size / 2 + x * k, size / 2 - y * k  # image y points down


def outline(context, vertices):
    context.move_to(*project(vertices[0]))
    for v in vertices[1:]:
        context.line_to(*project(v))
    context.close_path()


for frame in range(frames):
    rotate = rotation(2 * math.pi * frame / frames)
    placed = [
        [
            (rotate(normal), [rotate(v) for v in vertices], cap)
            for normal, vertices, cap in solid
        ]
        for solid in solids
    ]

    image = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    context = cairo.Context(image)
    context.set_line_width(LINE)
    context.set_line_join(cairo.LINE_JOIN_ROUND)

    # every edge, faintly: the "glass" you see through
    context.set_source_rgba(*colour, HIDDEN)
    for solid in placed:
        for _, vertices, _ in solid:
            outline(context, vertices)
    context.stroke()

    # front faces, far to near, each hiding what's behind it (painter's
    # algorithm); a lambda's sides come before its cap, which is in front
    front = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    pen = cairo.Context(front)
    pen.set_line_width(LINE)
    pen.set_line_join(cairo.LINE_JOIN_ROUND)

    def depth(vertices):
        return sum(z for _, _, z in vertices) / len(vertices)

    for solid in sorted(placed, key=lambda s: depth([v for _, vs, _ in s for v in vs])):
        # faces whose outside looks towards the camera
        visible = [
            (cap, vertices)
            for normal, vertices, cap in solid
            if sum(n * (c - p) for n, c, p in zip(normal, (0, 0, CAMERA), vertices[0]))
            > 0
        ]
        sides = sorted((vs for cap, vs in visible if not cap), key=depth)
        for vertices in sides + [vs for cap, vs in visible if cap]:
            outline(pen, vertices)
            pen.set_operator(cairo.OPERATOR_CLEAR)
            pen.fill_preserve()
            pen.set_operator(cairo.OPERATOR_OVER)
            pen.set_source_rgb(*colour)
            pen.stroke()

    context.set_source_surface(front)
    context.paint()
    image.write_to_png(f"{outdir}/logo-{frame}.png")
