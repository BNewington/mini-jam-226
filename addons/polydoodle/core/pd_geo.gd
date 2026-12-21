@tool
class_name PdGeo
## Static geometry helpers for Polydoodle.


# ---------------------------------------------------------------- edges ---
static func loop_edges(loop: PackedInt32Array) -> Array:
        var out: Array = []
        var n := loop.size()
        if n < 2:
                return out
        for i in n:
                var a := loop[i]
                var b := loop[(i + 1) % n]
                if a == b:
                        continue
                out.append(Vector2i(mini(a, b), maxi(a, b)))
        return out


static func unique_edges(faces: Array) -> Array:
        var seen := {}
        var out: Array = []
        for f in faces:
                for e in loop_edges(f):
                        if not seen.has(e):
                                seen[e] = true
                                out.append(e)
        return out


# -------------------------------------------------------------- normals ---
## Drop consecutive duplicate points and a closing repeat of the first point
## from a polygon loop. A doodle that is "closed" by repeating its first
## point used to produce a zero-length edge (a degenerate face).
static func clean_loop(pts: PackedVector3Array, eps: float = 1e-5) -> PackedVector3Array:
        var out := PackedVector3Array()
        for p in pts:
                if out.is_empty() or out[out.size() - 1].distance_to(p) > eps:
                        out.append(p)
        while out.size() > 1 and out[0].distance_to(out[out.size() - 1]) <= eps:
                out.resize(out.size() - 1)
        return out


## A flat RING (a circle with a hole) in NORMALIZED 0..1 space: `segs` points
## on the outer ellipse inscribed in the unit square, `segs` on the inner one
## (`hole` = inner radius / outer radius), and one quad per segment between
## them. Returns {"pts": PackedVector2Array, "faces": Array[PackedInt32Array]};
## outer points are 0..segs-1, inner points segs..2*segs-1.
static func ring_norm(segs: int, hole: float) -> Dictionary:
        segs = maxi(segs, 6)
        hole = clampf(hole, 0.05, 0.95)
        var pts := PackedVector2Array()
        for i in segs:
                var a := TAU * float(i) / float(segs)
                pts.append(Vector2(0.5, 0.5) + Vector2(cos(a), sin(a)) * 0.5)
        for i in segs:
                var a := TAU * float(i) / float(segs)
                pts.append(Vector2(0.5, 0.5) + Vector2(cos(a), sin(a)) * 0.5 * hole)
        var faces: Array = []
        for i in segs:
                var j := (i + 1) % segs
                faces.append(PackedInt32Array([i, j, segs + j, segs + i]))
        return {"pts": pts, "faces": faces}


## Make every face of a set agree with `n`: if the first face's normal points
## away from it, the whole set is reversed (all faces share one winding).
static func orient_faces(pts: PackedVector3Array, faces: Array, n: Vector3) -> Array:
        if faces.is_empty():
                return faces
        var first: PackedInt32Array = faces[0]
        var loop := PackedVector3Array()
        for idx in first:
                loop.append(pts[idx])
        if face_normal(loop).dot(n) >= 0.0:
                return faces
        var out: Array = []
        for f in faces:
                var r := PackedInt32Array(f)
                r.reverse()
                out.append(r)
        return out


static func face_normal(pts: PackedVector3Array) -> Vector3:
        # Newell's method; robust for concave loops.
        var n := Vector3.ZERO
        var c := pts.size()
        if c < 3:
                return Vector3.ZERO
        for i in c:
                var a := pts[i]
                var b := pts[(i + 1) % c]
                n.x += (a.y - b.y) * (a.z + b.z)
                n.y += (a.z - b.z) * (a.x + b.x)
                n.z += (a.x - b.x) * (a.y + b.y)
        if n.length() < 1e-9:
                return Vector3.ZERO
        return n.normalized()


static func face_center(pts: PackedVector3Array) -> Vector3:
        var c := Vector3.ZERO
        for p in pts:
                c += p
        return c / float(maxi(1, pts.size()))


# ------------------------------------------------------- triangulation ---
## True when a triangle is safe to hand to CanvasItem.draw_polygon /
## draw_colored_polygon. Godot triangulates those polygons internally and
## prints "ERROR: Invalid polygon data, triangulation failed." for every
## zero-area or NaN input - degenerate face triangles (a vertex dragged
## through the mesh, bowtie quads) must be filtered out BEFORE drawing,
## or the editor spams that error on every redraw.
static func tri_drawable(a: Vector2, b: Vector2, c: Vector2) -> bool:
    if is_nan(a.x) or is_nan(a.y) or is_nan(b.x) or is_nan(b.y) \
                    or is_nan(c.x) or is_nan(c.y):
        return false
    if a.distance_squared_to(b) < 1e-14 \
                    or b.distance_squared_to(c) < 1e-14 \
                    or a.distance_squared_to(c) < 1e-14:
        return false
    return absf((b - a).cross(c - a)) > 1e-4


static func _signed_area2(p2: PackedVector2Array) -> float:
        var a := 0.0
        var n := p2.size()
        for i in n:
                var p := p2[i]
                var q := p2[(i + 1) % n]
                a += p.x * q.y - q.x * p.y
        return a * 0.5


static func _point_in_tri(a: Vector2, b: Vector2, c: Vector2, p: Vector2) -> bool:
        var d1 := (b - a).cross(p - a)
        var d2 := (c - b).cross(p - b)
        var d3 := (a - c).cross(p - c)
        var has_neg := d1 < -1e-9 or d2 < -1e-9 or d3 < -1e-9
        var has_pos := d1 > 1e-9 or d2 > 1e-9 or d3 > 1e-9
        return not (has_neg and has_pos)


static func triangulate(pts3: PackedVector3Array) -> PackedInt32Array:
    # Ear clipping projected onto the face plane; output winding follows
    # the polygon's own winding. Falls back to a fan for degenerate loops.
    var out := PackedInt32Array()
    var n := pts3.size()
    if n < 3:
        return out
    if n == 3:
        return PackedInt32Array([0, 1, 2])
    var nrm := face_normal(pts3)
    if nrm == Vector3.ZERO:
        for i in range(1, n - 1):
            out.append_array(PackedInt32Array([0, i, i + 1]))
        return out
    var u := Vector3.RIGHT
    for i in range(1, n):
        var t := pts3[i] - pts3[0]
        if t.length() > 1e-7:
            u = t.normalized()
            break
    var v := nrm.cross(u).normalized()
    var p2 := PackedVector2Array()
    p2.resize(n)
    for i in n:
        var d := pts3[i] - pts3[0]
        p2[i] = Vector2(d.dot(u), d.dot(v))
    # normalize winding to CCW and remember the remap
    var remap := PackedInt32Array()
    remap.resize(n)
    for i in n:
        remap[i] = i
    if _signed_area2(p2) < 0.0:
        p2.reverse()
        for i in n:
            remap[i] = n - 1 - i
    var tris: PackedInt32Array = _ear_clip(p2)["tris"]
    for t in tris:
        out.append(remap[t])
    return out


static func _ear_clip(p2: PackedVector2Array) -> Dictionary:
    # Returns {"tris": PackedInt32Array, "complete": bool}. `complete` is
    # false when the clipper had to fall back to a fan (or finish a
    # leftover loop with one) - the caller uses that to decide whether to
    # attempt a self-intersection split.
    var n := p2.size()
    var idx := PackedInt32Array()
    idx.resize(n)
    for i in n:
            idx[i] = i
    var out := PackedInt32Array()
    var complete := true
    var guard := 0
    while idx.size() > 3 and guard < 4096:
            guard += 1
            var clipped := false
            var m := idx.size()
            for k in m:
                    var i0 := idx[(k + m - 1) % m]
                    var i1 := idx[k]
                    var i2 := idx[(k + 1) % m]
                    var a := p2[i0]
                    var b := p2[i1]
                    var c := p2[i2]
                    if (b - a).cross(c - a) <= 1e-9:
                            continue
                    var ear := true
                    for j in idx:
                            var p := p2[j]
                            if p == a or p == b or p == c:
                                    continue
                            if _point_in_tri(a, b, c, p):
                                    ear = false
                                    break
                    if ear:
                            out.append_array(PackedInt32Array([i0, i1, i2]))
                            idx.remove_at(k)
                            clipped = true
                            break
            if not clipped:
                    complete = false
                    break
    if idx.size() == 3:
            out.append_array(PackedInt32Array([idx[0], idx[1], idx[2]]))
    elif idx.size() > 3:
            # could not finish clipping (self-intersection or numerical
            # trouble): fan whatever loop is left so no vertex is lost
            complete = false
            var m := idx.size()
            for i in range(1, m - 1):
                    out.append_array(PackedInt32Array([idx[0], idx[i], idx[i + 1]]))
    elif out.is_empty():
            # Degenerate loop: fan fallback.
            complete = false
            var m := p2.size()
            for i in range(1, m - 1):
                    out.append_array(PackedInt32Array([0, i, i + 1]))
    return {"tris": out, "complete": complete}


# ---------------------------------------------------- robust triangulation ---
## Segment-segment intersection. Returns {"t","u"} with the crossing at
## a + (b-a)*t == c + (d-c)*u, or {} when the segments do not cross.
static func _seg_hit(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> Dictionary:
    var r := b - a
    var s := d - c
    var denom := r.cross(s)
    if absf(denom) < 1e-12:
            return {}
    var ac := c - a
    var t := ac.cross(s) / denom
    var u := ac.cross(r) / denom
    if t < -1e-9 or t > 1.0 + 1e-9 or u < -1e-9 or u > 1.0 + 1e-9:
            return {}
    return {"t": t, "u": u}


## First self-crossing between two non-adjacent edges of a closed 2D loop.
## Returns {"i","j","t"} (crossing on edge i at parameter t) or {}.
static func _first_crossing(p2: PackedVector2Array) -> Dictionary:
    var n := p2.size()
    if n < 4 or n > 900:
            return {}
    for i in n:
            var a := p2[i]
            var b := p2[(i + 1) % n]
            for j in range(i + 2, n):
                    if i == 0 and j == n - 1:
                            continue       # adjacent through the wraparound
                    var c := p2[j]
                    var d := p2[(j + 1) % n]
                    var hit := _seg_hit(a, b, c, d)
                    if not hit.is_empty():
                            hit["i"] = i
                            hit["j"] = j
                            return hit
    return {}


## Projection basis (u, v) for a vertex index loop - the loop's own plane.
static func _loop_basis(verts: PackedVector3Array, ids: Array) -> Array:
    var pts := PackedVector3Array()
    pts.resize(ids.size())
    for k in ids.size():
            pts[k] = verts[ids[k]]
    var nrm := face_normal(pts)
    if nrm == Vector3.ZERO:
            nrm = Vector3.UP
    var u := Vector3.RIGHT
    for k in ids.size():
            var t: Vector3 = verts[ids[k]] - verts[ids[0]]
            if t.length() > 1e-7:
                    u = t.normalized()
                    break
    var v := nrm.cross(u).normalized()
    return [u, v]


static func _dedupe_loop(verts: PackedVector3Array, idxs: Array) -> Array:
    # Drop consecutive duplicates (freehand strokes often re-touch their
    # start point) - zero-area ears would stall the clipper.
    var ids: Array = []
    for k in idxs.size():
            var vi: int = idxs[k]
            if vi < 0 or vi >= verts.size():
                    continue
            if not ids.is_empty() and verts[ids[ids.size() - 1]] \
                            .distance_squared_to(verts[vi]) < 1e-12:
                    continue
            if k == idxs.size() - 1 and not ids.is_empty() \
                            and verts[ids[0]].distance_squared_to(verts[vi]) < 1e-12:
                    continue
            ids.append(vi)
    return ids


static func _concat_i(a: PackedInt32Array, b: PackedInt32Array) -> PackedInt32Array:
    a.append_array(b)
    return a


## Robust triangulation of a POSSIBLY SELF-INTERSECTING polygon loop
## (freehand doodles cross themselves all the time). The loop is split at
## crossing points into simple sub-loops and each is ear-clipped, so the
## fill covers the union of the drawn loops - a figure-eight fills both
## lobes, a scribble fills every enclosed pocket. No engine triangulator
## is ever invoked, so "Invalid polygon data" errors cannot happen.
##
## Returns {"verts": PackedVector3Array, "tris": PackedInt32Array}.
## verts may be LONGER than the input (crossing points are appended);
## tris index into verts. Winding follows the polygon's own normal side.
static func triangulate_robust(pts3: PackedVector3Array) -> Dictionary:
    if pts3.size() < 3:
            return {"verts": PackedVector3Array(pts3), "tris": PackedInt32Array()}
    return _tri_recurse(pts3, _seq(pts3.size()), 0, [])


static func _seq(n: int) -> Array:
    var a: Array = []
    a.resize(n)
    for i in n:
            a[i] = i
    return a


static func _tri_recurse(verts: PackedVector3Array, idxs: Array,
                depth: int, basis: Array) -> Dictionary:
    var ids := _dedupe_loop(verts, idxs)
    if ids.size() < 3:
            return {"verts": verts, "tris": PackedInt32Array()}
    if basis.is_empty():
            basis = _loop_basis(verts, ids)
    var u: Vector3 = basis[0]
    var v: Vector3 = basis[1]
    var p0: Vector3 = verts[ids[0]]
    var p2 := PackedVector2Array()
    p2.resize(ids.size())
    for k in ids.size():
            var d: Vector3 = verts[ids[k]] - p0
            p2[k] = Vector2(d.dot(u), d.dot(v))
    if _signed_area2(p2) < 0.0:
            ids.reverse()
            for k in ids.size():
                    var d: Vector3 = verts[ids[k]] - p0
                    p2[k] = Vector2(d.dot(u), d.dot(v))
    var clipped: Dictionary = _ear_clip(p2)
    var tris: PackedInt32Array = clipped["tris"]
    if not clipped["complete"] and depth < 24:
            var cross := _first_crossing(p2)
            if not cross.is_empty():
                    var i: int = cross["i"]
                    var j: int = cross["j"]
                    var t: float = cross["t"]
                    # 3D crossing point: both edges lie in the loop plane,
                    # so interpolating along edge i lands exactly on it.
                    var p3: Vector3 = verts[ids[i]] \
                            .lerp(verts[ids[(i + 1) % ids.size()]], t)
                    var verts2 := PackedVector3Array(verts)
                    var new_i := verts2.size()
                    verts2.append(p3)
                    var loop_a: Array = []
                    for k in range(0, i + 1):
                            loop_a.append(ids[k])
                    loop_a.append(new_i)
                    for k in range(j + 1, ids.size()):
                            loop_a.append(ids[k])
                    var loop_b: Array = [new_i]
                    for k in range(i + 1, j + 1):
                            loop_b.append(ids[k])
                    var ra := _tri_recurse(verts2, loop_a, depth + 1, basis)
                    var rb := _tri_recurse(ra["verts"], loop_b, depth + 1, basis)
                    return {"verts": rb["verts"],
                            "tris": _concat_i(ra["tris"], rb["tris"])}
    var out := PackedInt32Array()
    for t in tris:
            out.append(ids[t])
    return {"verts": verts, "tris": out}


# ------------------------------------------------------------ polygon ---
static func point_in_poly2(poly: PackedVector2Array, p: Vector2) -> bool:
        var inside := false
        var n := poly.size()
        if n < 3:
                return false
        var j := n - 1
        for i in n:
                var a := poly[i]
                var b := poly[j]
                if (a.y > p.y) != (b.y > p.y):
                        var t := (p.y - a.y) / (b.y - a.y)
                        if p.x < a.x + t * (b.x - a.x):
                                inside = not inside
                j = i
        return inside


static func dist_to_seg(p: Vector2, a: Vector2, b: Vector2) -> float:
        var ab := b - a
        var l2 := ab.length_squared()
        if l2 < 1e-9:
                return p.distance_to(a)
        var t := clampf((p - a).dot(ab) / l2, 0.0, 1.0)
        return p.distance_to(a + ab * t)


# ---------------------------------------------------- barycentric UV ---
## Barycentric coordinates of `p` inside triangle (a, b, c), computed in
## 2D. Barycentric coords are affine-invariant, so they can be computed in
## ANY projection of the triangle (e.g. the dominant-axis projection of a
## 3D face) and applied to a differently-warped image of the same triangle
## - which is exactly how the texture mapping stays consistent with the
## GPU's per-vertex interpolation. Returns (-1,-1,-1) for degenerate tris.
static func bary2(a: Vector2, b: Vector2, c: Vector2, p: Vector2) -> Vector3:
        var d := (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
        if absf(d) < 1e-12:
                return Vector3(-1, -1, -1)
        var l1 := ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / d
        var l2 := ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / d
        return Vector3(l1, l2, 1.0 - l1 - l2)


## True when `lam` (from bary2) places the point inside (or on the edge
## of) the triangle, with a small negative tolerance for edge texels.
static func bary_inside(lam: Vector3, eps := 1.0 / 4096.0) -> bool:
        return lam.x >= -eps and lam.y >= -eps and lam.z >= -eps


static func rdp(points: PackedVector2Array, eps: float) -> PackedVector2Array:
        # Ramer-Douglas-Peucker simplification (iterative).
        var n := points.size()
        if n < 3:
                return PackedVector2Array(points)
        var keep := PackedByteArray()
        keep.resize(n)
        for i in n:
                keep[i] = 0
        keep[0] = 1
        keep[n - 1] = 1
        var stack: Array = [[0, n - 1]]
        while not stack.is_empty():
                var job: Array = stack.pop_back()
                var s := int(job[0])
                var e := int(job[1])
                if e <= s + 1:
                        continue
                var best := -1.0
                var best_i := -1
                for i in range(s + 1, e):
                        var d := dist_to_seg(points[i], points[s], points[e])
                        if d > best:
                                best = d
                                best_i = i
                if best > eps and best_i > 0:
                        keep[best_i] = 1
                        stack.append([s, best_i])
                        stack.append([best_i, e])
        var out := PackedVector2Array()
        for i in n:
                if keep[i] == 1:
                        out.append(points[i])
        return out


# ---------------------------------------------------------------- ray ---
static func ray_tri(o: Vector3, d: Vector3, a: Vector3, b: Vector3, c: Vector3) -> float:
        # Moller-Trumbore; returns distance along d, or -1.0.
        var e1 := b - a
        var e2 := c - a
        var p := d.cross(e2)
        var det := e1.dot(p)
        if absf(det) < 1e-9:
                return -1.0
        var inv := 1.0 / det
        var t := o - a
        var u := t.dot(p) * inv
        if u < -1e-6 or u > 1.0 + 1e-6:
                return -1.0
        var q := t.cross(e1)
        var vv := d.dot(q) * inv
        if vv < -1e-6 or u + vv > 1.0 + 1e-6:
                return -1.0
        var dist := e2.dot(q) * inv
        if dist < 1e-6:
                return -1.0
        return dist


static func closest_ray_line(o: Vector3, d: Vector3, p0: Vector3, dir: Vector3) -> Dictionary:
        # Closest points between a ray (o,d) and an infinite line (p0,dir).
        var dir2 := dir.normalized()
        var w0 := o - p0
        var a := d.dot(d)
        var b := d.dot(dir2)
        var cc := dir2.dot(dir2)
        var dd := d.dot(w0)
        var e := dir2.dot(w0)
        var denom := a * cc - b * b
        var t_ray := 0.0
        var t_line := 0.0
        if absf(denom) < 1e-9:
                t_ray = 0.0
                t_line = e / maxf(cc, 1e-9)
        else:
                t_ray = (b * e - cc * dd) / denom
                t_line = (a * e - b * dd) / denom
        t_ray = maxf(t_ray, 0.0)
        return {
                "ray": o + d * t_ray,
                "line": p0 + dir2 * t_line,
                "t_line": t_line,
        }


# ------------------------------------------------------- shape makers ---

static func _orient_out(verts: PackedVector3Array, faces: Array, want := Vector3.ZERO) -> void:
    # Flip any face loop whose Newell normal disagrees with the outward
    # direction (radial from `want` origin).
    for fi in faces.size():
        var loop: PackedInt32Array = faces[fi]
        var pts := PackedVector3Array()
        for vi in loop:
            pts.append(verts[vi])
        var n := face_normal(pts)
        if n == Vector3.ZERO:
            continue
        var c := face_center(pts)
        var dir := c - want
        if dir.length() < 1e-9:
            dir = want
        if n.dot(dir.normalized()) < 0.0:
            loop.reverse()
            faces[fi] = loop



static func make_cube(s: float = 1.0) -> Dictionary:
        var h := s * 0.5
        var v := PackedVector3Array([
                Vector3(-h, -h, -h), Vector3(h, -h, -h), Vector3(h, h, -h), Vector3(-h, h, -h),
                Vector3(-h, -h, h), Vector3(h, -h, h), Vector3(h, h, h), Vector3(-h, h, h),
        ])
        var faces: Array = [
                PackedInt32Array([3, 2, 6, 7]),   # +Y
                PackedInt32Array([0, 1, 5, 4]),   # -Y
                PackedInt32Array([1, 2, 6, 5]),   # +X
                PackedInt32Array([0, 4, 7, 3]),   # -X
                PackedInt32Array([4, 5, 6, 7]),   # +Z
                PackedInt32Array([1, 0, 3, 2]),   # -Z
        ]
        _orient_out(v, faces, Vector3.ZERO)
        return {"verts": v, "faces": faces}


static func make_plane(w: float = 1.0, d: float = 1.0, seg: int = 1) -> Dictionary:
        seg = maxi(1, seg)
        var v := PackedVector3Array()
        var faces: Array = []
        var n := seg + 1
        for j in n:
                for i in n:
                        v.append(Vector3(
                                (i / float(seg) - 0.5) * w, 0.0,
                                (j / float(seg) - 0.5) * d))
        for j in seg:
                for i in seg:
                        var a := j * n + i
                        faces.append(PackedInt32Array([a, a + 1, a + n + 1, a + n]))
        _orient_out(v, faces, Vector3.UP)
        return {"verts": v, "faces": faces}


static func make_prism(s: float = 1.0) -> Dictionary:
        var h := s * 0.5
        var v := PackedVector3Array([
                Vector3(-h, -h, -h * 0.866), Vector3(h, -h, -h * 0.866), Vector3(0, -h, h * 0.866),
                Vector3(-h, h, -h * 0.866), Vector3(h, h, -h * 0.866), Vector3(0, h, h * 0.866),
        ])
        var faces: Array = [
                PackedInt32Array([3, 4, 5]),      # +Y
                PackedInt32Array([0, 2, 1]),      # -Y
                PackedInt32Array([0, 1, 4, 3]),   # -Z
                PackedInt32Array([1, 2, 5, 4]),   # +X-ish
                PackedInt32Array([2, 0, 3, 5]),   # -X-ish
        ]
        _orient_out(v, faces, Vector3.ZERO)
        return {"verts": v, "faces": faces}


static func make_cylinder(r: float = 0.5, h: float = 1.0, seg: int = 12) -> Dictionary:
        seg = clampi(seg, 3, 64)
        var v := PackedVector3Array()
        var faces: Array = []
        for i in seg:
                var a := TAU * i / seg
                v.append(Vector3(cos(a) * r, -h * 0.5, sin(a) * r))
        for i in seg:
                var a := TAU * i / seg
                v.append(Vector3(cos(a) * r, h * 0.5, sin(a) * r))
        for i in seg:
                var j := (i + 1) % seg
                faces.append(PackedInt32Array([i, j, seg + j, seg + i]))
        var cap_bottom := PackedInt32Array()
        for i in seg:
                cap_bottom.append(seg - 1 - i)
        faces.append(cap_bottom)
        var cap_top := PackedInt32Array()
        for i in seg:
                cap_top.append(seg + i)
        faces.append(cap_top)
        _orient_out(v, faces, Vector3.ZERO)
        return {"verts": v, "faces": faces}


static func make_sphere(r: float = 0.5, seg: int = 10) -> Dictionary:
        seg = clampi(seg, 4, 32)
        var rings := maxi(3, seg / 2)
        var v := PackedVector3Array()
        var faces: Array = []
        v.append(Vector3(0, -r, 0))  # south pole, index 0
        for j in range(1, rings):
                var phi := -PI * 0.5 + PI * j / rings
                for i in seg:
                        var a := TAU * i / seg
                        v.append(Vector3(cos(a) * cos(phi) * r, sin(phi) * r, sin(a) * cos(phi) * r))
        v.append(Vector3(0, r, 0))  # north pole
        var top := v.size() - 1
        var ring_start := func(j: int) -> int: return 1 + (j - 1) * seg
        # Bottom cap (ring 1 = indices 1..seg).
        var r1 := ring_start.call(1)
        for i in seg:
                faces.append(PackedInt32Array([0, r1 + (i + 1) % seg, r1 + i]))
        # Middle quads between consecutive rings.
        for j in range(1, rings - 1):
                var ra := ring_start.call(j)
                var rb := ring_start.call(j + 1)
                for i in seg:
                        var i2 := (i + 1) % seg
                        faces.append(PackedInt32Array([ra + i, ra + i2, rb + i2, rb + i]))
        # Top cap.
        var rl := ring_start.call(rings - 1)
        for i in seg:
                faces.append(PackedInt32Array([top, rl + i, rl + (i + 1) % seg]))
        _orient_out(v, faces, Vector3.ZERO)
        return {"verts": v, "faces": faces}


static func make_torus(R: float = 0.5, r: float = 0.18,
                seg_main: int = 16, seg_minor: int = 8) -> Dictionary:
    # Torus lying in the XZ plane, tube around the Y axis, centered at origin.
    seg_main = clampi(seg_main, 3, 48)
    seg_minor = clampi(seg_minor, 3, 24)
    var v := PackedVector3Array()
    var faces: Array = []
    for i in seg_main:
        var a := TAU * i / seg_main
        var ca := cos(a)
        var sa := sin(a)
        for j in seg_minor:
            var b := TAU * j / seg_minor
            var rr := R + r * cos(b)
            v.append(Vector3(ca * rr, r * sin(b), sa * rr))
    for i in seg_main:
        var i2 := (i + 1) % seg_main
        for j in seg_minor:
            var j2 := (j + 1) % seg_minor
            faces.append(PackedInt32Array([
                i * seg_minor + j, i2 * seg_minor + j,
                i2 * seg_minor + j2, i * seg_minor + j2]))
    _orient_out(v, faces, Vector3.ZERO)
    return {"verts": v, "faces": faces}


# ------------------------------------------------- doodle generators ---
## Regular n-gon inscribed in the rect (0,0)-(w,h), point up.
static func ngon_pts(n: int, w: float, h: float) -> PackedVector2Array:
    var out := PackedVector2Array()
    var cx := w * 0.5
    var cy := h * 0.5
    for i in maxi(3, n):
        var a := -PI * 0.5 + TAU * i / maxi(3, n)
        out.append(Vector2(cx + cos(a) * w * 0.5, cy + sin(a) * h * 0.5))
    return out


## 5-point star inscribed in the rect, point up.
static func star_pts(w: float, h: float) -> PackedVector2Array:
    var out := PackedVector2Array()
    var cx := w * 0.5
    var cy := h * 0.5
    for i in 10:
        var a := -PI * 0.5 + PI * i / 5.0
        var k := 1.0 if i % 2 == 0 else 0.42
        out.append(Vector2(cx + cos(a) * w * 0.5 * k, cy + sin(a) * h * 0.5 * k))
    return out


# -------------------------------------------------- fill-face helpers ---
## Order vertex ids into a simple polygon loop around their centroid,
## projected onto the plane through the centroid with normal `ref_n`
## (normalized inside). The angular sort is deterministic and cannot
## self-cross for star-convex selections. `pts` are LOCAL positions:
## ordering must not be skewed by the object's non-uniform scale.
## When `ref_n` is unusable (zero - e.g. cancelling neighbour normals)
## a best-fit normal is derived from the point cloud itself: the axis of
## LEAST spread of the selection (a near-planar set's thin axis).
static func order_ngon(ids: PackedInt32Array, pts: PackedVector3Array,
        ref_n: Vector3) -> PackedInt32Array:
    if ids.size() < 3:
        return PackedInt32Array()
    var c := Vector3.ZERO
    for vi in ids:
        c += pts[vi]
    c = c / float(ids.size())
    var n := ref_n.normalized() if ref_n.length() > 0.001 \
        else Vector3.ZERO
    if n == Vector3.ZERO:
        # least-spread axis of the selection = the plane's thin axis
        var lo := Vector3(INF, INF, INF)
        var hi := -Vector3.INF
        for vi in ids:
            var d := pts[vi] - c
            lo = lo.min(d)
            hi = hi.max(d)
        var ext := hi - lo
        var axis := 0
        if ext.y < ext[axis]:
            axis = 1
        if ext.z < ext[axis]:
            axis = 2
        n = Vector3.ZERO
        n[axis] = 1.0
    # any two directions perpendicular to n span the projection plane
    var u := Vector3.ZERO
    for a in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
        if absf(n.dot(a)) < 0.9:
            u = a - n * n.dot(a)
            break
    u = u.normalized()
    var v := n.cross(u).normalized()
    var order := []
    for vi in ids:
        var d := pts[vi] - c
        order.append([atan2(d.dot(v), d.dot(u)), vi])
    order.sort_custom(func(a, b): return a[0] < b[0])
    var out := PackedInt32Array()
    for e in order:
        out.append(e[1])
    return out


## Split a set of edges (Vector2i pairs, any order) into connected
## traversal chains. Returns an array of
##   {verts: PackedInt32Array in walk order, closed: bool}
## one entry per connected component; a closed chain's first vert also
## ends its list.
static func edge_chains(edges: Array) -> Array:
    var adj := {}               # vert -> [{other: int, ei: int}]
    for ei in edges.size():
        var e: Vector2i = edges[ei]
        if e.x == e.y:
            continue
        if not adj.has(e.x):
            adj[e.x] = []
        if not adj.has(e.y):
            adj[e.y] = []
        adj[e.x].append({"other": e.y, "ei": ei})
        adj[e.y].append({"other": e.x, "ei": ei})
    var used := PackedByteArray()
    used.resize(edges.size())
    var chains := []
    for start in adj:
        var deg: int = (adj[start] as Array).size()
        if deg == 0 or deg == 2:
            continue            # loop members / middles: entered earlier
        # chain END (degree 1). A chain already walked from its far end
        # arrives here too - skip when every edge of this vert is used.
        var any_free := false
        for link in adj[start]:
            if not used[(link as Dictionary)["ei"]]:
                any_free = true
                break
        if not any_free:
            continue
        # chain end: walk from here
        var verts := PackedInt32Array([start])
        var cur: int = start
        while true:
            var moved := false
            for link in adj[cur]:
                if used[(link as Dictionary)["ei"]]:
                    continue
                used[(link as Dictionary)["ei"]] = 1
                verts.append((link as Dictionary)["other"])
                cur = (link as Dictionary)["other"]
                moved = true
                break
            if not moved:
                break
        chains.append({"verts": verts, "closed": false})
    for start in adj:
        # remaining unused edges belong to closed loops
        var link0: Dictionary = (adj[start] as Array)[0]
        if used[link0["ei"]]:
            continue
        var verts := PackedInt32Array([start])
        var cur: int = start
        while true:
            var moved := false
            for link in adj[cur]:
                if used[(link as Dictionary)["ei"]]:
                    continue
                used[(link as Dictionary)["ei"]] = 1
                verts.append((link as Dictionary)["other"])
                cur = (link as Dictionary)["other"]
                moved = true
                break
            if not moved:
                break
        if verts.size() > 1 and verts[0] == verts[verts.size() - 1]:
            verts.remove_at(verts.size() - 1)   # report the loop WITHOUT
            chains.append({"verts": verts, "closed": true})   # the repeat
        else:
            chains.append({"verts": verts, "closed": false})
    return chains


## Quads that bridge loop A to loop B (vertex ids in traversal order,
## positions parallel in `pts`). Picks the rotation and direction of B
## that minimizes the total matched-corner distance. Returns [] when the
## loops are too short or differ in length.
static func bridge_loops(la: PackedInt32Array, lb: PackedInt32Array,
        pts: PackedVector3Array) -> Array:
    var n := la.size()
    if n < 3 or lb.size() != n:
        return []
    var best: Array = []
    var best_cost := INF
    for dir in [1, -1]:
        for r in n:
            var cost := 0.0
            for i in n:
                var j: int = posmod(dir * i + r, n)
                cost += pts[la[i]].distance_squared_to(pts[lb[j]])
            if cost < best_cost:
                best_cost = cost
                var quads: Array = []
                for i in n:
                    var j: int = posmod(dir * i + r, n)
                    var jn: int = posmod(dir * (i + 1) + r, n)
                    quads.append(PackedInt32Array([
                        la[i], la[(i + 1) % n], lb[jn], lb[j]]))
                best = quads
    return best
