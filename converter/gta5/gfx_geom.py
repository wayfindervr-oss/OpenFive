"""Tessellation of Scaleform/SWF vector shapes into triangles.

Our own implementation (no third-party code):

* Curves (quadratic Beziers) are flattened to a chord tolerance.
* A fill style's region is everything with non-zero winding (or odd crossing
  count for glyphs) of the edges that carry it: an edge with the style as
  ``fill1`` (right-hand side in y-down space, SWF spec) is used as stored, an
  edge with it as ``fill0`` reversed.
* The region is cut into trapezoids by a y sweep (one band per distinct vertex
  y; crossing edges split bands at their intersection), which needs no loop
  linking and is exact for any SWF edge soup. Trapezoids bounded by the same
  two edges in consecutive bands are merged.
* Strokes become quads per segment plus round joins/caps as small fans.

Coordinates stay in the caller's units (twips for shapes, font units for
glyphs); triangles come back as flat float lists ``[x0, y0, x1, y1, x2, y2, ...]``.
"""

from __future__ import annotations

import math
from bisect import insort
from typing import Iterable, Sequence

from .gfx import Edge, Shape

Seg = tuple[float, float, float, float]


def flatten_edge(e: Edge, tol: float) -> list[tuple[float, float]]:
    """Points after the start point (the end point included)."""
    if e.cx is None:
        return [(e.x1, e.y1)]
    # distance of control point from chord midpoint bounds the curve deviation (/2)
    mx = (e.x0 + e.x1) * 0.5
    my = (e.y0 + e.y1) * 0.5
    dev = math.hypot(e.cx - mx, e.cy - my) * 0.5
    n = max(1, min(64, int(math.ceil(math.sqrt(dev / max(tol, 1e-9))))))
    out = []
    for i in range(1, n + 1):
        t = i / n
        u = 1 - t
        out.append((u * u * e.x0 + 2 * u * t * e.cx + t * t * e.x1,
                    u * u * e.y0 + 2 * u * t * e.cy + t * t * e.y1))
    return out


def edges_to_segments(edges: Iterable[Edge], tol: float, reverse: bool = False) -> list[Seg]:
    out: list[Seg] = []
    for e in edges:
        px, py = e.x0, e.y0
        for qx, qy in flatten_edge(e, tol):
            out.append((qx, qy, px, py) if reverse else (px, py, qx, qy))
            px, py = qx, qy
    return out


def shape_fill_segments(shape: Shape, fill: int, tol: float) -> list[Seg]:
    segs: list[Seg] = []
    for p in shape.paths:
        if p.fill1 == fill and p.fill0 == fill:
            continue  # interior edge between two runs of the same fill
        if p.fill1 == fill:
            segs.extend(edges_to_segments(p.edges, tol))
        elif p.fill0 == fill:
            segs.extend(edges_to_segments(p.edges, tol, reverse=True))
    return segs


def _x_at(s: tuple, y: float) -> float:
    x0, y0, x1, y1 = s[0], s[1], s[2], s[3]
    if y1 == y0:
        return x0
    return x0 + (x1 - x0) * (y - y0) / (y1 - y0)


def triangulate(segs: Sequence[Seg], even_odd: bool = False, eps: float = 1e-6) -> list[float]:
    """Trapezoidal tessellation of the region enclosed by directed segments."""
    # normalise: (xa, ya, xb, yb, winding) with ya < yb
    S: list[tuple[float, float, float, float, int]] = []
    for x0, y0, x1, y1 in segs:
        if abs(y1 - y0) <= eps:
            continue
        if y0 < y1:
            S.append((x0, y0, x1, y1, 1))
        else:
            S.append((x1, y1, x0, y0, -1))
    if not S:
        return []
    order = sorted(range(len(S)), key=lambda i: S[i][1])
    ys = sorted({s[1] for s in S} | {s[3] for s in S})
    out: list[float] = []
    open_traps: dict[tuple[int, int], list[float]] = {}   # (L, R) -> [ytop, xlt, xrt]
    active: list[int] = []
    oi = 0
    yi = 0
    pending_ys: list[float] = []

    def close(key: tuple[int, int], tr: list[float], ybot: float) -> None:
        L, R = key
        yt, xlt, xrt = tr
        xlb = _x_at(S[L], ybot)
        xrb = _x_at(S[R], ybot)
        if ybot - yt <= eps:
            return
        if xrt - xlt > eps:
            out.extend((xlt, yt, xrt, yt, xlb, ybot))
        if xrb - xlb > eps:
            out.extend((xrt, yt, xrb, ybot, xlb, ybot))
        elif xrt - xlt <= eps:
            # both ends degenerate: nothing
            pass

    y_list = ys
    k = 0
    while k < len(y_list) - 1:
        y0 = y_list[k]
        y1 = y_list[k + 1]
        if y1 - y0 <= eps:
            k += 1
            continue
        while oi < len(order) and S[order[oi]][1] <= y0 + eps:
            active.append(order[oi])
            oi += 1
        active = [i for i in active if S[i][3] > y0 + eps]
        # x at top/bottom of the band
        band = [(i, _x_at(S[i], y0), _x_at(S[i], y1)) for i in active if S[i][1] <= y0 + eps]
        band.sort(key=lambda t: (t[1] + t[2]))
        # crossing check: bottom order must match top order
        split = None
        for a in range(len(band) - 1):
            ia, ta, ba = band[a]
            ib, tb, bb = band[a + 1]
            if ba > bb + eps and ta < tb - eps:
                # intersection y
                da = ba - ta
                db = bb - tb
                denom = (da - db)
                if abs(denom) > 1e-12:
                    t = (tb - ta) / denom
                    yc = y0 + t * (y1 - y0)
                    if y0 + eps < yc < y1 - eps:
                        split = yc if split is None else min(split, yc)
        if split is not None:
            y_list.insert(k + 1, split)
            continue
        # spans with winding
        w = 0
        cur_traps: dict[tuple[int, int], list[float]] = {}
        left = None
        for i, xt, xb in band:
            before = w
            w += S[i][4]
            inside_before = (before & 1) if even_odd else (before != 0)
            inside_after = (w & 1) if even_odd else (w != 0)
            if not inside_before and inside_after:
                left = (i, xt)
            elif inside_before and not inside_after and left is not None:
                key = (left[0], i)
                tr = open_traps.pop(key, None)
                if tr is None:
                    tr = [y0, left[1], xt]
                cur_traps[key] = tr
                left = None
        for key, tr in open_traps.items():
            close(key, tr, y0)
        open_traps = cur_traps
        k += 1
    if y_list:
        for key, tr in open_traps.items():
            close(key, tr, y_list[-1])
    return out


def stroke_polyline(pts: Sequence[tuple[float, float]], width: float, closed: bool,
                    round_joins: bool = True, round_caps: bool = True) -> list[float]:
    """Quads per segment + round joins/caps (fans) for a polyline."""
    hw = width * 0.5
    out: list[float] = []
    n = len(pts)
    if n < 2:
        return out
    for i in range(n - 1):
        x0, y0 = pts[i]
        x1, y1 = pts[i + 1]
        dx, dy = x1 - x0, y1 - y0
        ln = math.hypot(dx, dy)
        if ln <= 1e-9:
            continue
        nx, ny = -dy / ln * hw, dx / ln * hw
        a = (x0 + nx, y0 + ny)
        b = (x1 + nx, y1 + ny)
        c = (x1 - nx, y1 - ny)
        d = (x0 - nx, y0 - ny)
        out.extend((a[0], a[1], b[0], b[1], c[0], c[1], a[0], a[1], c[0], c[1], d[0], d[1]))
    if hw >= 15.0:  # joins/caps only matter above ~1.5 px wide lines
        segs = 8 if hw > 40 else 6
        cap_pts: list[tuple[float, float]] = []
        if round_joins:
            cap_pts.extend(pts[1:-1])
            if closed:
                cap_pts.append(pts[0])
        if round_caps and not closed:
            cap_pts.extend((pts[0], pts[-1]))
        for (cx, cy) in cap_pts:
            for j in range(segs):
                a0 = 2 * math.pi * j / segs
                a1 = 2 * math.pi * (j + 1) / segs
                out.extend((cx, cy, cx + math.cos(a0) * hw, cy + math.sin(a0) * hw,
                            cx + math.cos(a1) * hw, cy + math.sin(a1) * hw))
    return out


def shape_line_polylines(shape: Shape, line: int, tol: float) -> list[tuple[list[tuple[float, float]], bool]]:
    """Connected polylines for one line style (closed flag when they loop)."""
    polys: list[list[tuple[float, float]]] = []
    for p in shape.paths:
        if p.line != line:
            continue
        cur: list[tuple[float, float]] = []
        for e in p.edges:
            if not cur or abs(cur[-1][0] - e.x0) > 1e-6 or abs(cur[-1][1] - e.y0) > 1e-6:
                if len(cur) > 1:
                    polys.append(cur)
                cur = [(e.x0, e.y0)]
            cur.extend(flatten_edge(e, tol))
        if len(cur) > 1:
            polys.append(cur)
    out = []
    for pl in polys:
        closed = abs(pl[0][0] - pl[-1][0]) < 1e-6 and abs(pl[0][1] - pl[-1][1]) < 1e-6
        out.append((pl, closed))
    return out


def glyph_triangles(contours: list[list[Edge]], tol: float) -> list[float]:
    segs: list[Seg] = []
    for c in contours:
        if not c:
            continue
        segs.extend(edges_to_segments(c, tol))
        # close the contour
        last = c[-1]
        first = c[0]
        if abs(last.x1 - first.x0) > 1e-9 or abs(last.y1 - first.y0) > 1e-9:
            segs.append((last.x1, last.y1, first.x0, first.y0))
    return triangulate(segs, even_odd=False)


def triangles_area(tris: Sequence[float]) -> float:
    a = 0.0
    for i in range(0, len(tris), 6):
        x0, y0, x1, y1, x2, y2 = tris[i:i + 6]
        a += abs((x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)) * 0.5
    return a


def invert_matrix(m: tuple) -> tuple:
    a, b, c, d, tx, ty = m
    det = a * d - b * c
    if abs(det) < 1e-12:
        return (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
    ia = d / det
    ib = -b / det
    ic = -c / det
    id_ = a / det
    return (ia, ib, ic, id_, -(ia * tx + ic * ty), -(ib * tx + id_ * ty))


def apply_matrix(m: tuple, x: float, y: float) -> tuple[float, float]:
    a, b, c, d, tx, ty = m
    return (a * x + c * y + tx, b * x + d * y + ty)
