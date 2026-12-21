@tool
class_name PdBoolClean
## POST-BSP CLEANUP for boolean results.
##
## WHY: a BSP boolean is exact about WHAT is inside / outside, but its raw
## output is a fragment soup: every source face was fan-triangulated, then
## re-split by every cutter plane it crossed (a cube top cut by a 12-sided
## cylinder becomes ~100 coplanar triangles), neighbouring pieces carry
## T-junction cracks, near-coincident points are not welded, and zero-
## thickness back-to-back pairs can survive in the interior. All of that
## showed up in the editor as "faces inside faces", random extra faces,
## slow 2D/3D views and an ever-growing model on every re-apply.
##
## PIPELINE (all in world space, input = BSP triangle soup):
##  1. WELD    - merge points closer than a tolerance (neighbour-aware, so
##               two points a hair apart can never land in different cells);
##  2. DEDUPE  - drop degenerate triangles, duplicate triangles, and
##               opposite-facing coincident pairs (internal walls);
##  3. T-REPAIR- every vertex lying on another polygon's edge is inserted
##               into that polygon, so the result has no cracks;
##  4. MERGE   - coplanar neighbours coming from the SAME source face with
##               the SAME texel mapping are merged into convex polygons
##               (Hertel-Mehlhorn), restoring quads / cap n-gons;
##  5. DISSOLVE- collinear vertices nobody needs (no neighbour hangs off
##               them) are removed.
##
## Input poly:  {p: PackedVector3Array(3), u: PackedVector2Array(3),
##               s: operand index, f: source face index (-1 = cap)}
## Output:      {verts, rings (Array[PackedInt32Array]),
##               texels (Array[PackedVector2Array] aligned with rings),
##               src (PackedInt32Array), sfi (PackedInt32Array), stats}

const TEXEL_TOL := 0.06      # max texel disagreement for two pieces to merge
const PLANE_DOT := 0.99999   # normals must agree this much to merge
const CONVEX_TOL := 2e-4     # sin(turn) below -this = a real reflex corner
static var tol_k := 2.0e-5   # weld tolerance, relative to the model diagonal
static var heal_k := 16.0     # heal-pass vertex clustering = tol * this (grows per pass)
static var heal_iters := 3


static func clean(polys: Array, diag: float, tol_hint := -1.0, stages := 0xFF) -> Dictionary:
        var out := {"verts": PackedVector3Array(), "rings": [], "texels": [],
                        "src": PackedInt32Array(), "sfi": PackedInt32Array(), "stats": {}}
        if polys.is_empty():
                return out
        var tol := tol_hint if tol_hint > 0.0 else clampf(diag * tol_k, 1e-8, 5e-2)
        var st := {"in": polys.size()}
        # ---- 1. weld ------------------------------------------------------
        var verts := PackedVector3Array()
        var rings: Array = []
        var texels: Array = []
        var src := PackedInt32Array()
        var sfi := PackedInt32Array()
        _weld(polys, tol, verts, rings, texels, src, sfi)
        st["welded"] = rings.size()
        # ---- 2. dedupe ----------------------------------------------------
        var alive := PackedByteArray()
        alive.resize(rings.size())
        alive.fill(1)
        _dedupe(verts, rings, alive, tol)
        st["deduped"] = _count(alive)
        # slivers thinner than the weld tolerance are geometrically degenerate:
        # drop them BEFORE the T-repair, which then re-seats their vertices in
        # the neighbours so no crack is left behind
        if stages & 1:
                st["thin"] = _drop_thin(verts, rings, alive, tol)
        # ---- 3. T-junction repair ----------------------------------------
        var tj := 0
        if stages & 2:
                tj = _repair_t_junctions(verts, rings, texels, alive, tol, diag)
        st["t_inserted"] = tj
        # ---- 3b. heal: vertices sitting on defective edges (open / claimed
        # twice - sliver gaps the BSP leaves around curved cuts) are clustered
        # at a wider tolerance, then dedupe + thin-drop + T-repair run again
        if stages & 2:
                var healed := 0
                var prev := 1 << 30
                var trace := []
                for it in heal_iters:
                        var bad := _defect_count(verts, rings, alive)
                        trace.append(bad)
                        if bad == 0 or bad >= prev:
                                break
                        prev = bad
                        var tolc := tol * heal_k * (1.0 + 0.5 * it)
                        var moved := _heal_pass(verts, rings, texels, src, sfi, alive, tolc)
                        var dropped := _drop_defective_slivers(verts, rings, alive, tolc * 0.5)
                        if moved == 0 and dropped == 0:
                                break
                        _dedupe(verts, rings, alive, tol)
                        _drop_thin(verts, rings, alive, tol)
                        _repair_t_junctions(verts, rings, texels, alive, tol, diag)
                        healed += 1
                st["heal_passes"] = healed
        # ---- 4. merge coplanar same-source fragments ---------------------
        var merged := 0
        if stages & 4:
                merged = _merge(verts, rings, texels, src, sfi, alive, tol)
        st["merged"] = merged
        # ---- 5. dissolve unneeded collinear vertices --------------------
        var dis := 0
        if stages & 8:
                dis = _dissolve(verts, rings, texels, alive)
                st["thin_after"] = _drop_thin(verts, rings, alive, tol)
        # a ring that visits the same vertex twice is a PINCH (a hair-thin spike
        # out and back): split it there and drop the zero-width part, otherwise
        # the polygon triangulates with lost area and carries a broken UV island
        st["pinches"] = _split_pinches(verts, rings, texels, src, sfi, alive, tol)
        st["dissolved"] = dis
        # ---- compact -------------------------------------------------------
        var remap := PackedInt32Array()
        remap.resize(verts.size())
        remap.fill(-1)
        var nv := PackedVector3Array()
        var o_rings: Array = []
        var o_tex: Array = []
        var o_src := PackedInt32Array()
        var o_sfi := PackedInt32Array()
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                if r.size() < 3:
                        continue
                var nr := PackedInt32Array()
                nr.resize(r.size())
                for k in r.size():
                        var v: int = r[k]
                        if remap[v] < 0:
                                remap[v] = nv.size()
                                nv.append(verts[v])
                        nr[k] = remap[v]
                o_rings.append(nr)
                o_tex.append(texels[pi])
                o_src.append(src[pi])
                o_sfi.append(sfi[pi])
        out["verts"] = nv
        out["rings"] = o_rings
        out["texels"] = o_tex
        out["src"] = o_src
        out["sfi"] = o_sfi
        st["out"] = o_rings.size()
        out["stats"] = st
        return out


static func _count(alive: PackedByteArray) -> int:
        var n := 0
        for a in alive:
                n += a
        return n


# ------------------------------------------------------------------ weld ---
static func _weld(polys: Array, tol: float, verts: PackedVector3Array,
                rings: Array, texels: Array, src: PackedInt32Array,
                sfi: PackedInt32Array) -> void:
        # every welded vertex is registered in all grid cells its tol-ball
        # overlaps, so a single lookup at the query point's own cell finds any
        # vertex within tol (no 27-cell neighbour scan, no rounding seams)
        var cs := tol * 4.0
        var inv := 1.0 / cs
        var grid := {}
        var tol2 := tol * tol
        var min_area2 := (tol * tol * 0.02) * (tol * tol * 0.02)
        for poly in polys:
                var p: PackedVector3Array = poly["p"]
                var ring := PackedInt32Array()
                var finite := true
                for k in 3:
                        var pt: Vector3 = p[k]
                        if not pt.is_finite():
                                finite = false
                                break
                        var ck := Vector3i(floori(pt.x * inv), floori(pt.y * inv), floori(pt.z * inv))
                        var vi := -1
                        var cell = grid.get(ck)
                        if cell != null:
                                var best := tol2
                                for cand in (cell as PackedInt32Array):
                                        var d2 := verts[cand].distance_squared_to(pt)
                                        if d2 <= best:
                                                best = d2
                                                vi = cand
                        if vi < 0:
                                vi = verts.size()
                                verts.append(pt)
                                var lo := Vector3i(floori((pt.x - tol) * inv), floori((pt.y - tol) * inv),
                                                floori((pt.z - tol) * inv))
                                var hi := Vector3i(floori((pt.x + tol) * inv), floori((pt.y + tol) * inv),
                                                floori((pt.z + tol) * inv))
                                for x in range(lo.x, hi.x + 1):
                                        for y in range(lo.y, hi.y + 1):
                                                for z in range(lo.z, hi.z + 1):
                                                        var key := Vector3i(x, y, z)
                                                        var arr: PackedInt32Array = grid.get(key, PackedInt32Array())
                                                        arr.append(vi)
                                                        grid[key] = arr
                        ring.append(vi)
                if not finite or ring[0] == ring[1] or ring[1] == ring[2] or ring[0] == ring[2]:
                        continue
                var cr := (verts[ring[1]] - verts[ring[0]]).cross(verts[ring[2]] - verts[ring[0]])
                if cr.length_squared() * 0.25 < min_area2:
                        continue
                rings.append(ring)
                texels.append(poly["u"])
                src.append(int(poly["s"]))
                sfi.append(int(poly["f"]))


# ---------------------------------------------------------------- dedupe ---
static func _ring_normal(verts: PackedVector3Array, r: PackedInt32Array) -> Vector3:
        var n := Vector3.ZERO
        var m := r.size()
        var o := verts[r[0]]
        for i in range(1, m - 1):
                n += (verts[r[i]] - o).cross(verts[r[i + 1]] - o)
        return n


static func _dedupe(verts: PackedVector3Array, rings: Array,
                alive: PackedByteArray, _tol: float) -> void:
        var groups := {}
        for pi in rings.size():
                var r: PackedInt32Array = rings[pi]
                var ids := Array(r)
                ids.sort()
                var key := "%d,%d,%d" % [ids[0], ids[1], ids[2]]
                var g: Array = groups.get(key, [])
                g.append(pi)
                groups[key] = g
        for key in groups:
                var g: Array = groups[key]
                if g.size() < 2:
                        continue
                var pos: Array = []
                var neg: Array = []
                var ref := _ring_normal(verts, rings[g[0]])
                for pi in g:
                        if _ring_normal(verts, rings[pi]).dot(ref) >= 0.0:
                                pos.append(pi)
                        else:
                                neg.append(pi)
                for pi in g:
                        alive[pi] = 0
                # opposite-facing coincident pairs cancel (zero-thickness internal
                # wall); same-facing duplicates collapse to one surface
                if pos.size() > neg.size():
                        alive[pos[0]] = 1
                elif neg.size() > pos.size():
                        alive[neg[0]] = 1


# ------------------------------------------------------------------ heal ---
static func _edge_counts(verts: PackedVector3Array, rings: Array,
                alive: PackedByteArray) -> Dictionary:
        var nv := verts.size()
        var dir := {}
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var m := r.size()
                for e in m:
                        var k: int = r[e] * nv + r[(e + 1) % m]
                        dir[k] = int(dir.get(k, 0)) + 1
        return dir


static func _defect_count(verts: PackedVector3Array, rings: Array,
                alive: PackedByteArray) -> int:
        var nv := verts.size()
        var dir := _edge_counts(verts, rings, alive)
        var n := 0
        for k in dir:
                var a: int = k / nv
                var b: int = k % nv
                if int(dir[k]) != 1 or int(dir.get(b * nv + a, 0)) != 1:
                        n += 1
        return n


## Cluster the vertices that touch defective edges (within `tol2`), remap
## every ring onto the cluster representative and strip the repeats.
## Returns how many vertices moved.
static func _heal_pass(verts: PackedVector3Array, rings: Array, texels: Array,
                _src: PackedInt32Array, _sfi: PackedInt32Array, alive: PackedByteArray,
                tol2: float) -> int:
        var nv := verts.size()
        var dir := _edge_counts(verts, rings, alive)
        var bad := {}
        for k in dir:
                var a: int = k / nv
                var b: int = k % nv
                if int(dir[k]) != 1 or int(dir.get(b * nv + a, 0)) != 1:
                        bad[a] = true
                        bad[b] = true
        if bad.size() < 2:
                return 0
        # greedy clustering on a grid (representative = first vertex seen)
        var cs := tol2 * 2.0
        var inv := 1.0 / cs
        var grid := {}
        var rep := {}
        var moved := 0
        var ids: Array = bad.keys()
        ids.sort()
        var t2 := tol2 * tol2
        for v in ids:
                var pt := verts[v]
                var c := Vector3i(floori(pt.x * inv), floori(pt.y * inv), floori(pt.z * inv))
                var found := -1
                for dx in range(-1, 2):
                        for dy in range(-1, 2):
                                for dz in range(-1, 2):
                                        var lst = grid.get(c + Vector3i(dx, dy, dz))
                                        if lst == null:
                                                continue
                                        for cand in (lst as PackedInt32Array):
                                                if verts[cand].distance_squared_to(pt) <= t2:
                                                        found = cand
                                                        break
                                        if found >= 0:
                                                break
                                if found >= 0:
                                        break
                        if found >= 0:
                                break
                if found >= 0:
                        rep[v] = found
                        moved += 1
                else:
                        var arr: PackedInt32Array = grid.get(c, PackedInt32Array())
                        arr.append(v)
                        grid[c] = arr
        if moved == 0:
                return 0
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var tx: PackedVector2Array = texels[pi]
                var touched := false
                for v in r:
                        if rep.has(v):
                                touched = true
                                break
                if not touched:
                        continue
                var nr := PackedInt32Array()
                var nt := PackedVector2Array()
                for i in r.size():
                        var v: int = rep.get(r[i], r[i])
                        # strip consecutive repeats (and the wrap-around repeat)
                        if not nr.is_empty() and nr[nr.size() - 1] == v:
                                continue
                        nr.append(v)
                        nt.append(tx[i])
                while nr.size() > 1 and nr[0] == nr[nr.size() - 1]:
                        nr.remove_at(nr.size() - 1)
                        nt.remove_at(nt.size() - 1)
                if nr.size() < 3:
                        alive[pi] = 0
                else:
                        rings[pi] = nr
                        texels[pi] = nt
        return moved


## Sliver polygons that sit on a defective edge are dropped: a sliver
## narrower than a few epsilons covers no visible area, while keeping it
## leaves overlapping, doubly-claimed edges behind.
static func _drop_defective_slivers(verts: PackedVector3Array, rings: Array,
                alive: PackedByteArray, width: float) -> int:
        var nv := verts.size()
        var dir := _edge_counts(verts, rings, alive)
        var dropped := 0
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var m := r.size()
                var defective := false
                for e in m:
                        var a: int = r[e]
                        var b: int = r[(e + 1) % m]
                        if int(dir.get(a * nv + b, 0)) != 1 or int(dir.get(b * nv + a, 0)) != 1:
                                defective = true
                                break
                if defective and _is_thin(verts, r, width):
                        alive[pi] = 0
                        dropped += 1
        return dropped


## Split every ring that repeats a vertex id at the repeat; pieces with fewer
## than 3 corners (the zero-width spike) or thinner than the tolerance are
## dropped, the remaining pieces become polygons of their own.
static func _split_pinches(verts: PackedVector3Array, rings: Array, texels: Array,
                src: PackedInt32Array, sfi: PackedInt32Array, alive: PackedByteArray,
                tol: float) -> int:
        var fixed := 0
        var n0 := rings.size()
        for pi in n0:
                if alive[pi] == 0:
                        continue
                var work: Array = [[rings[pi], texels[pi]]]
                var done: Array = []
                var guard := 0
                while not work.is_empty() and guard < 64:
                        guard += 1
                        var item: Array = work.pop_back()
                        var r: PackedInt32Array = item[0]
                        var tx: PackedVector2Array = item[1]
                        var cut_i := -1
                        var cut_j := -1
                        var seen := {}
                        for k in r.size():
                                if seen.has(r[k]):
                                        cut_i = seen[r[k]]
                                        cut_j = k
                                        break
                                seen[r[k]] = k
                        if cut_i < 0:
                                done.append(item)
                                continue
                        # ring = [0..i-1] + [i..j-1] + [j..]  with ring[i] == ring[j]
                        var spike_r := PackedInt32Array()
                        var spike_t := PackedVector2Array()
                        for k in range(cut_i, cut_j):
                                spike_r.append(r[k])
                                spike_t.append(tx[k])
                        var rest_r := PackedInt32Array()
                        var rest_t := PackedVector2Array()
                        for k in range(0, cut_i):
                                rest_r.append(r[k])
                                rest_t.append(tx[k])
                        for k in range(cut_j, r.size()):
                                rest_r.append(r[k])
                                rest_t.append(tx[k])
                        work.append([spike_r, spike_t])
                        work.append([rest_r, rest_t])
                        fixed += 1
                var keep: Array = []
                for item in done:
                        var r2: PackedInt32Array = item[0]
                        if r2.size() >= 3 and not _is_thin(verts, r2, tol):
                                keep.append(item)
                if keep.size() == 1 and (keep[0][0] as PackedInt32Array).size() == (rings[pi] as PackedInt32Array).size():
                        continue      # untouched
                alive[pi] = 0
                for item in keep:
                        rings.append(item[0])
                        texels.append(item[1])
                        src.append(src[pi])
                        sfi.append(sfi[pi])
                        alive.append(1)
        return fixed


# ------------------------------------------------------------ thin drop ---
## A polygon whose width (perpendicular to its longest chord) is below the
## tolerance covers no real area - it is a zipper of collinear points.
static func _is_thin(verts: PackedVector3Array, r: PackedInt32Array, tol: float) -> bool:
        var n := r.size()
        var p0 := verts[r[0]]
        var j := 0
        var best := -1.0
        for i in n:
                var d := verts[r[i]].distance_squared_to(p0)
                if d > best:
                        best = d
                        j = i
        var pj := verts[r[j]]
        var k := j
        best = -1.0
        for i in n:
                var d := verts[r[i]].distance_squared_to(pj)
                if d > best:
                        best = d
                        k = i
        var ab := verts[r[k]] - pj
        var l := ab.length()
        if l < tol:
                return true
        var w := 0.0
        for i in n:
                w = maxf(w, ab.cross(verts[r[i]] - pj).length() / l)
        return w < tol


static func _drop_thin(verts: PackedVector3Array, rings: Array,
                alive: PackedByteArray, tol: float) -> int:
        var dropped := 0
        for pi in rings.size():
                if alive[pi] == 1 and _is_thin(verts, rings[pi], tol):
                        alive[pi] = 0
                        dropped += 1
        return dropped


# ------------------------------------------------------------- T-repair ---
static func _repair_t_junctions(verts: PackedVector3Array, rings: Array,
                texels: Array, alive: PackedByteArray, tol: float, diag: float) -> int:
        var tol_t := tol * 2.0
        var cs := maxf(diag * 0.02, tol_t * 16.0)
        var inv := 1.0 / cs
        # vertex grid: each vertex registered in every cell its tol_t-ball
        # touches, so a segment walking the cells it passes through finds it
        var grid := {}
        var used := PackedByteArray()
        used.resize(verts.size())
        for pi in rings.size():
                if alive[pi] == 1:
                        for v in (rings[pi] as PackedInt32Array):
                                used[v] = 1
        for vi in verts.size():
                if used[vi] == 0:
                        continue
                var pt := verts[vi]
                var lo := Vector3i(floori((pt.x - tol_t) * inv), floori((pt.y - tol_t) * inv),
                                floori((pt.z - tol_t) * inv))
                var hi := Vector3i(floori((pt.x + tol_t) * inv), floori((pt.y + tol_t) * inv),
                                floori((pt.z + tol_t) * inv))
                for x in range(lo.x, hi.x + 1):
                        for y in range(lo.y, hi.y + 1):
                                for z in range(lo.z, hi.z + 1):
                                        var key := Vector3i(x, y, z)
                                        var arr: PackedInt32Array = grid.get(key, PackedInt32Array())
                                        arr.append(vi)
                                        grid[key] = arr
        var inserted := 0
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var tx: PackedVector2Array = texels[pi]
                var n := r.size()
                var new_r := PackedInt32Array()
                var new_t := PackedVector2Array()
                var changed := false
                for e in n:
                        var a: int = r[e]
                        var b: int = r[(e + 1) % n]
                        new_r.append(a)
                        new_t.append(tx[e])
                        var pa := verts[a]
                        var d := verts[b] - pa
                        var l2 := d.length_squared()
                        if l2 < tol_t * tol_t * 16.0:
                                continue
                        var found := {}   # vertex id -> t along the edge
                        for ck in _cells_on_segment(pa, verts[b], cs):
                                var lst = grid.get(ck)
                                if lst == null:
                                        continue
                                for v in (lst as PackedInt32Array):
                                        if v == a or v == b or found.has(v):
                                                continue
                                        var t := (verts[v] - pa).dot(d) / l2
                                        if t <= 0.0 or t >= 1.0:
                                                continue
                                        var cp := pa + d * t
                                        if cp.distance_squared_to(verts[v]) > tol_t * tol_t:
                                                continue
                                        # must be clear of the endpoints too (welded distinct
                                        # vertices are >= tol apart, this guards the margin)
                                        if t * sqrt(l2) < tol or (1.0 - t) * sqrt(l2) < tol:
                                                continue
                                        if r.has(v):
                                                continue
                                        found[v] = t
                        if found.is_empty():
                                continue
                        var order: Array = found.keys()
                        order.sort_custom(func(x: int, y: int) -> bool: return found[x] < found[y])
                        var ta := tx[e]
                        var tb := tx[(e + 1) % n]
                        for v in order:
                                new_r.append(v)
                                new_t.append(ta.lerp(tb, found[v]))
                                inserted += 1
                        changed = true
                if changed:
                        rings[pi] = new_r
                        texels[pi] = new_t
        return inserted


## Grid cells a segment passes through (Amanatides-Woo).
static func _cells_on_segment(a: Vector3, b: Vector3, cell: float) -> Array:
        var keys := {}
        var cur := Vector3i(floori(a.x / cell), floori(a.y / cell), floori(a.z / cell))
        keys[cur] = true
        var endk := Vector3i(floori(b.x / cell), floori(b.y / cell), floori(b.z / cell))
        keys[endk] = true
        if endk == cur:
                return keys.keys()
        var d := b - a
        var tmax := Vector3.ONE * INF
        var tdelta := Vector3.ZERO
        for i in 3:
                var di: float = d[i]
                if absf(di) > 1e-18:
                        var nxt := float(cur[i] + (1 if di > 0.0 else 0))
                        tmax[i] = (nxt * cell - a[i]) / di
                        tdelta[i] = cell / absf(di)
        var guard := 0
        while guard < 8192:
                guard += 1
                var axis := 0
                if tmax.y < tmax[axis]:
                        axis = 1
                if tmax.z < tmax[axis]:
                        axis = 2
                if tmax[axis] > 1.0:
                        break
                cur[axis] += 1 if d[axis] > 0.0 else -1
                tmax[axis] += tdelta[axis]
                keys[cur] = true
                # also take the face-neighbours on the other two axes: the vertex
                # grid registers by a tiny ball, but a segment grazing a cell
                # corner may leave the neighbour cell out of the DDA path
        return keys.keys()


# ----------------------------------------------------------------- merge ---
## Per-polygon affine texel map [p0, t0, gu, gv] fitted on the polygon's
## best-conditioned vertex triple (texel = t0 + (gu.(p-p0), gv.(p-p0))).
static func _fit_map(verts: PackedVector3Array, r: PackedInt32Array,
                tx: PackedVector2Array) -> Array:
        var n := r.size()
        var i0 := 0
        var i1 := 1
        var best := -1.0
        # farthest pair from vertex 0, then widest triangle
        for k in range(1, n):
                var l := verts[r[k]].distance_squared_to(verts[r[0]])
                if l > best:
                        best = l
                        i1 = k
        var i2 := 2 if i1 != 2 else 1
        var ba := -1.0
        for k in n:
                if k == i0 or k == i1:
                        continue
                var a2 := (verts[r[i1]] - verts[r[i0]]).cross(verts[r[k]] - verts[r[i0]]).length_squared()
                if a2 > ba:
                        ba = a2
                        i2 = k
        var p0 := verts[r[i0]]
        var e1 := verts[r[i1]] - p0
        var e2 := verts[r[i2]] - p0
        var nn := e1.cross(e2)
        var nl2 := nn.length_squared()
        if nl2 < 1e-30:
                return []
        var d1 := e2.cross(nn) / nl2
        var d2 := nn.cross(e1) / nl2
        var t0 := tx[i0]
        var s1 := tx[i1] - t0
        var s2 := tx[i2] - t0
        var gu := d1 * s1.x + d2 * s2.x
        var gv := d1 * s1.y + d2 * s2.y
        return [p0, t0, gu, gv]


static func _map_at(m: Array, p: Vector3) -> Vector2:
        var dp: Vector3 = p - (m[0] as Vector3)
        return (m[1] as Vector2) + Vector2(dp.dot(m[2] as Vector3), dp.dot(m[3] as Vector3))


static func _merge(verts: PackedVector3Array, rings: Array, texels: Array,
                src: PackedInt32Array, sfi: PackedInt32Array, alive: PackedByteArray,
                tol: float) -> int:
        var np := rings.size()
        var nv := verts.size()
        var maps: Array = []
        maps.resize(np)
        var norms: Array = []
        norms.resize(np)
        for pi in np:
                if alive[pi] == 0:
                        continue
                maps[pi] = _fit_map(verts, rings[pi], texels[pi])
                norms[pi] = _ring_normal(verts, rings[pi]).normalized()
        # directed edge -> owning polygon (-2 = more than one owner: skip)
        var owner := {}
        for pi in np:
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                for e in r.size():
                        var key: int = r[e] * nv + r[(e + 1) % r.size()]
                        owner[key] = -2 if owner.has(key) else pi
        var merged_count := 0
        var progress := true
        var rounds := 0
        while progress and rounds < 64:
                progress = false
                rounds += 1
                for pi in np:
                        if alive[pi] == 0:
                                continue
                        var again := true
                        while again:
                                again = false
                                var r: PackedInt32Array = rings[pi]
                                var m := r.size()
                                for e in m:
                                        var a: int = r[e]
                                        var b: int = r[(e + 1) % m]
                                        var qi: int = owner.get(b * nv + a, -1)
                                        if qi < 0 or qi == pi or alive[qi] == 0:
                                                continue
                                        if src[qi] != src[pi] or sfi[qi] != sfi[pi]:
                                                continue
                                        if not _can_merge(verts, rings, texels, maps, norms, pi, qi, tol):
                                                continue
                                        var res := _merge_pair(verts, rings, texels, owner, nv, pi, qi,
                                                        norms[pi])
                                        if res.is_empty():
                                                continue
                                        # commit
                                        var rq: PackedInt32Array = rings[qi]
                                        for k in rq.size():
                                                owner.erase(rq[k] * nv + rq[(k + 1) % rq.size()])
                                        for k in r.size():
                                                owner.erase(r[k] * nv + r[(k + 1) % r.size()])
                                        rings[pi] = res["ring"]
                                        texels[pi] = res["tex"]
                                        alive[qi] = 0
                                        var nr: PackedInt32Array = res["ring"]
                                        for k in nr.size():
                                                owner[nr[k] * nv + nr[(k + 1) % nr.size()]] = pi
                                        norms[pi] = _ring_normal(verts, nr).normalized()
                                        merged_count += 1
                                        progress = true
                                        again = true
                                        break
        return merged_count


static func _can_merge(verts: PackedVector3Array, rings: Array, texels: Array,
                maps: Array, norms: Array, pi: int, qi: int, tol: float) -> bool:
        var np_: Vector3 = norms[pi]
        var nq: Vector3 = norms[qi]
        if np_.dot(nq) < PLANE_DOT:
                return false
        var mp: Array = maps[pi]
        if mp.is_empty():
                return false
        var rq: PackedInt32Array = rings[qi]
        var tq: PackedVector2Array = texels[qi]
        var p0: Vector3 = mp[0]
        var ptol := tol * 8.0
        for k in rq.size():
                var v := verts[rq[k]]
                if absf(np_.dot(v - p0)) > ptol:
                        return false
                if _map_at(mp, v).distance_to(tq[k]) > TEXEL_TOL:
                        return false
        return true


## Merge two polygons along their single shared chain. Returns {} when the
## shared border is not ONE contiguous chain, the union would pinch, or
## the union is not convex.
static func _merge_pair(verts: PackedVector3Array, rings: Array, texels: Array,
                owner: Dictionary, nv: int, pi: int, qi: int, nrm: Vector3) -> Dictionary:
        var rp: PackedInt32Array = rings[pi]
        var rq: PackedInt32Array = rings[qi]
        var tp: PackedVector2Array = texels[pi]
        var tq: PackedVector2Array = texels[qi]
        var np_ := rp.size()
        var nq := rq.size()
        # shared flags on P's edges
        var shared := PackedByteArray()
        shared.resize(np_)
        var s_count := 0
        for e in np_:
                var a: int = rp[e]
                var b: int = rp[(e + 1) % np_]
                if int(owner.get(b * nv + a, -1)) == qi:
                        shared[e] = 1
                        s_count += 1
        if s_count == 0 or s_count >= np_:
                return {}
        # one contiguous cyclic run
        var i0 := -1
        for e in np_:
                if shared[e] == 1 and shared[(e + np_ - 1) % np_] == 0:
                        if i0 >= 0:
                                return {}     # a second run
                        i0 = e
        if i0 < 0:
                return {}
        for k in s_count:
                if shared[(i0 + k) % np_] == 0:
                        return {}
        var a_v: int = rp[i0]
        var b_v: int = rp[(i0 + s_count) % np_]
        # the chain runs b -> ... -> a in Q
        var jb := -1
        for k in nq:
                if rq[k] == b_v:
                        jb = k
                        break
        if jb < 0:
                return {}
        for k in range(0, s_count + 1):
                if rq[(jb + k) % nq] != rp[(i0 + s_count - k) % np_]:
                        return {}
        # merged ring: P path b..a (forward) + Q interior after a, before b
        var ring := PackedInt32Array()
        var tex := PackedVector2Array()
        var e := (i0 + s_count) % np_
        for k in range(0, np_ - s_count + 1):
                var idx := (e + k) % np_
                ring.append(rp[idx])
                tex.append(tp[idx])
        for k in range(s_count + 1, nq):
                var idx := (jb + k) % nq
                ring.append(rq[idx])
                tex.append(tq[idx])
        if ring.size() < 3:
                return {}
        # pinch guard: a vertex id may appear only once
        var seen := {}
        for v in ring:
                if seen.has(v):
                        return {}
                seen[v] = true
        # convexity (collinear allowed)
        var m := ring.size()
        for i in m:
                var v0 := verts[ring[(i + m - 1) % m]]
                var v1 := verts[ring[i]]
                var v2 := verts[ring[(i + 1) % m]]
                var e1 := v1 - v0
                var e2 := v2 - v1
                var l := e1.length() * e2.length()
                if l < 1e-30:
                        continue
                var sinv := e1.cross(e2).dot(nrm) / l
                if sinv < -CONVEX_TOL:
                        return {}
        return {"ring": ring, "tex": tex}


# -------------------------------------------------------------- dissolve ---
static func _dissolve(verts: PackedVector3Array, rings: Array, texels: Array,
                alive: PackedByteArray) -> int:
        # usage count + whether every user is collinear there
        var users := {}     # vertex -> count
        var bad := {}       # vertex -> true when some user has a real corner
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var m := r.size()
                for i in m:
                        var v: int = r[i]
                        users[v] = int(users.get(v, 0)) + 1
                        if m <= 3 or bad.has(v):
                                bad[v] = true
                                continue
                        var e1 := verts[v] - verts[r[(i + m - 1) % m]]
                        var e2 := verts[r[(i + 1) % m]] - verts[v]
                        var l := e1.length() * e2.length()
                        if l < 1e-30 or e1.cross(e2).length() / l > 1e-4 or e1.dot(e2) < 0.0:
                                bad[v] = true
        var drop := {}
        for v in users:
                if not bad.has(v) and int(users[v]) <= 2:
                        drop[v] = true
        if drop.is_empty():
                return 0
        var removed := 0
        for pi in rings.size():
                if alive[pi] == 0:
                        continue
                var r: PackedInt32Array = rings[pi]
                var keep_idx: Array = []
                for i in r.size():
                        if drop.has(r[i]):
                                removed += 1
                        else:
                                keep_idx.append(i)
                if keep_idx.size() == r.size():
                        continue
                if keep_idx.size() < 3:
                        continue
                var nr := PackedInt32Array()
                var nt := PackedVector2Array()
                var tx: PackedVector2Array = texels[pi]
                for i in keep_idx:
                        nr.append(r[i])
                        nt.append(tx[i])
                rings[pi] = nr
                texels[pi] = nt
        return removed
