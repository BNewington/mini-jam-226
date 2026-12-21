@tool
class_name PdBsp
## SELF-CONTAINED BSP BOOLEAN ENGINE for Polydoodle (the classic csg.js
## scheme by Evan Wallace, adapted).
##
## WHY: Godot's CSGMesh3D silently returns an EMPTY mesh whenever an input
## carries topology it dislikes (degenerate slivers it still trips over,
## T-junctions, fused shells, dense palette models) - which made booleans
## REFUSE slightly complex models outright. A BSP tree has no such input
## requirements: it takes ANY triangle soup and always produces the best
## classification it can, so a boolean that overlaps never refuses.
##
## Polygons are TRIANGLES carrying per-corner ATLAS TEXEL UVs plus a source
## tag (operand index + source face index), so every piece of the result
## knows exactly which operand face its paint came from - untouched faces
## keep pixel-perfect textures and split faces interpolate the same texels
## the operand rendered with.
##
## Convention: polygons are wound CCW-FROM-OUTSIDE (right-hand normals
## pointing away from the solid) - the same convention as Polydoodle face
## loops, so result pieces need NO winding reversal.
##
## Node/polygon representation is plain Dictionaries/arrays (cheap in
## GDScript, no class allocations):
##   poly = { "p": PackedVector3Array(3), "u": PackedVector2Array(3),
##            "s": int source operand, "f": int source face }
##   node = { "n": Vector3 plane normal, "dd": float plane offset,
##            "fr": node, "bk": node, "ps": Array of polys }
## An empty node is an empty Dictionary (falsy check via is_empty()).

## Absolute classification epsilon for the CURRENT build (scaled by the
## combined model diagonal - set by boolean(), read by the helpers).
static var _eps := 1e-5
## GRAZE width: a triangle whose vertices ALL lie within this distance of
## a plane is not split by it - it is routed whole to the side its
## centroid leans to. Tangent planes grazing a triangle used to shave a
## thin strip on EVERY pass (a bench seat cut by a sphere produced 9567
## pieces, 6432 of them under 0.0001 area - the strip cascade), and each
## strip re-split on later planes. The kept piece is whole; the abandoned
## side is thinner than any visible texel.
static var _graze := 1e-4
## Minimum area of a SPLIT PIECE worth keeping, also scaled by the model
## diagonal (set by boolean()). Planes grazing a triangle edge or vertex
## used to manufacture cascades of near-zero-area fragments - each piece
## re-split by later planes multiplied the count. Dropping sub-microscopic
## pieces at the emit point stops the cascade; the pieces are orders of
## magnitude below any visible texel and their volume error is ~1e-8 of
## the model.
static var _min_area := 1e-10
## Tuning knobs (multipliers of the build epsilon).
## Max BSP tree depth (see _build). 300 leaves a wide margin under the ~1000
## frame GDScript call stack for the recursive clip / invert / collect walkers.
const MAX_DEPTH := 300
static var graze_k := 8.0
static var min_area_k := 0.0   # 0 = never drop a piece at emit time (dropping real area
                               # punches holes no weld can close; the cleanup removes
                               # genuine slivers WITH topology repair instead)


# ------------------------------------------------------------- planes ---

## Plane of one triangle: [normal, d] with dist(p) = n.dot(p) - d.
## Zero normal for degenerate triangles (caller drops them earlier).
static func _plane_of(poly: Dictionary) -> Array:
        var p: PackedVector3Array = poly["p"]
        var n := (p[1] - p[0]).cross(p[2] - p[0])
        var l := n.length()
        if l < 1e-14:
                return [Vector3.ZERO, 0.0]
        n /= l
        return [n, n.dot(p[0])]


static func _dist(node: Dictionary, pt: Vector3) -> float:
        return (node["n"] as Vector3).dot(pt) - float(node["dd"])


# ------------------------------------------------------------ building ---

## Build (insert) polygons into the BSP node recursively. The node is
## MUTATED - pass PdBsp.clone_tree() first for cached trees.
## The splitter plane is chosen by score, not insertion order: insertion
## order chains the tree linearly, and a linear tree puts ALL of the
## other operand's planes on every piece's descent path - a sphere's ~80
## tangent planes then shaved a thin strip off every surface triangle
## they crossed, multiplying the piece count 60x (the strip cascade). A
## balanced splitter bounds the descent path so pieces are only tested
## against the planes that actually surround them; every split is still
## a real crossing (both sides kept), so the shell stays watertight.
static func _build(node: Dictionary, polys: Array, depth := 0) -> void:
        if polys.is_empty():
                return
        if node.is_empty():
                var si := _pick_splitter(polys)
                var splitter: Dictionary = polys[si]
                var pl := _plane_of(splitter)
                node["n"] = pl[0]
                node["dd"] = pl[1]
                node["fr"] = {}
                node["bk"] = {}
                node["ps"] = []
                # a degenerate plane, or a tree that is already MAX_DEPTH deep
                # (GDScript's call stack is ~1000 frames - an unbounded
                # recursion over thousands of near-coplanar curved facets
                # crashed with "Stack overflow"): stop here and keep the rest
                # on this node instead of recursing further
                if node["n"] == Vector3.ZERO or depth >= MAX_DEPTH:
                        (node["ps"] as Array).append_array(polys)
                        return
                # The splitter lies ON its own plane BY DEFINITION - consume it
                # explicitly. Re-testing it numerically fails for a sliver
                # (its normal is rounding noise, so its own vertices miss the
                # plane by more than eps), it then lands in a child, gets
                # picked AGAIN and the recursion never ends. Consuming it
                # guarantees every level removes at least one polygon.
                (node["ps"] as Array).append(splitter)
                polys = polys.duplicate()
                polys.remove_at(si)
        var n: Vector3 = node["n"]
        var dd: float = node["dd"]
        var here: Array = node["ps"]
        var fr: Array = []
        var bk: Array = []
        for poly in polys:
                _split(poly, n, dd, here, here, fr, bk)
        if not fr.is_empty():
                var fc: Dictionary = node["fr"]
                if fc == null:
                        fc = {}
                        node["fr"] = fc
                _build(fc, fr, depth + 1)
        if not bk.is_empty():
                var bc: Dictionary = node["bk"]
                if bc == null:
                        bc = {}
                        node["bk"] = bc
                _build(bc, bk, depth + 1)


## Classify + split ONE triangle against the plane (n, dd).
## Coplanar-front and coplanar-back pieces go to `here_f` / `here_b`
## (the csg.js build passes the node's own polygon list for both);
## front/back pieces go to `fr` / `bk`.
static func _split(poly: Dictionary, n: Vector3, dd: float,
                here_f: Array, here_b: Array, fr: Array, bk: Array) -> void:
        var p: PackedVector3Array = poly["p"]
        var u: PackedVector2Array = poly["u"]
        # per-vertex side: >0 front, <0 back, 0 coincident
        var d0 := n.dot(p[0]) - dd
        var d1 := n.dot(p[1]) - dd
        var d2 := n.dot(p[2]) - dd
        var t0 := _side(d0)
        var t1 := _side(d1)
        var t2 := _side(d2)
        var fc := 0
        var bc := 0
        for t in [t0, t1, t2]:
                if t > 0:
                        fc += 1
                elif t < 0:
                        bc += 1
        if fc == 0 and bc == 0:
                # coplanar: orient the triangle's own normal against the plane
                var pn := (p[1] - p[0]).cross(p[2] - p[0])
                if pn.dot(n) >= 0.0:
                        here_f.append(poly)
                else:
                        here_b.append(poly)
                return
        if bc == 0:
                fr.append(poly)
                return
        if fc == 0:
                bk.append(poly)
                return
        # GRAZING: every vertex within _graze of the plane - the plane only
        # shaves a hair off the triangle. Splitting would manufacture a
        # near-zero-area strip that other planes then fragment again (the
        # strip cascade). Route the piece WHOLE to its centroid's side.
        if maxf(maxf(absf(d0), absf(d1)), absf(d2)) < _graze:
                if d0 + d1 + d2 >= 0.0:
                        here_f.append(poly)
                else:
                        here_b.append(poly)
                return
        # spanning: walk the edges, building front and back vertex rings
        var fp := PackedVector3Array()
        var fu := PackedVector2Array()
        var bp := PackedVector3Array()
        var bu := PackedVector2Array()
        var ds := [d0, d1, d2]
        var ts := [t0, t1, t2]
        for i in 3:
                var j := (i + 1) % 3
                var di: float = ds[i]
                var dj: float = ds[j]
                var ti: int = ts[i]
                var tj: int = ts[j]
                if ti >= 0:
                        fp.append(p[i])
                        fu.append(u[i])
                if ti <= 0:
                        bp.append(p[i])
                        bu.append(u[i])
                if ti == 0 and tj == 0:
                        continue
                if (ti > 0 and tj < 0) or (ti < 0 and tj > 0):
                        # strict sign change past _eps => f is guaranteed in
                        # (0, 1); the old clampf(0.001, 0.999) WARPED the cut
                        # point along grazed edges and micro-cracked the
                        # surface against unsplit neighbors
                        var f := di / (di - dj)
                        fp.append(p[i].lerp(p[j], f))
                        fu.append(u[i].lerp(u[j], f))
                        bp.append(p[i].lerp(p[j], f))
                        bu.append(u[i].lerp(u[j], f))
        _emit_ring(fp, fu, poly, fr)
        _emit_ring(bp, bu, poly, bk)


static func _side(d: float) -> int:
        if d > _eps:
                return 1
        if d < -_eps:
                return -1
        return 0


## Pick the splitter candidate for one _build node: sample up to 12
## polys evenly across the list and score each one's plane by
## |front - back| + 2 * spanned (balance first, fewest splits second).
## O(candidates * polys) with a tiny constant - far cheaper than the
## clipping work it saves.
## A triangle whose area is negligible next to its longest edge squared has
## a noisy normal - never a good splitter plane.
static func _is_sliver(poly: Dictionary) -> bool:
        var p: PackedVector3Array = poly["p"]
        var e0 := p[1] - p[0]
        var e1 := p[2] - p[1]
        var e2 := p[0] - p[2]
        var longest := maxf(e0.length_squared(), maxf(e1.length_squared(), e2.length_squared()))
        if longest <= 0.0:
                return true
        return e0.cross(p[2] - p[0]).length() < longest * 2e-3


static func _pick_splitter(polys: Array) -> int:
        if polys.size() <= 4:
                for i in polys.size():
                        if not _is_sliver(polys[i]):
                                return i
                return 0
        var k := mini(12, polys.size())
        var best_i := 0
        var best_score := INF
        for c in k:
                var i := int(c * polys.size() / float(k))
                var pl := _plane_of(polys[i])
                if (pl[0] as Vector3) == Vector3.ZERO:
                        continue
                if _is_sliver(polys[i]):
                        continue
                var n: Vector3 = pl[0]
                var dd: float = pl[1]
                var fc := 0
                var bc := 0
                var spanned := 0
                for poly in polys:
                        var p: PackedVector3Array = poly["p"]
                        var t0 := _side(n.dot(p[0]) - dd)
                        var t1 := _side(n.dot(p[1]) - dd)
                        var t2 := _side(n.dot(p[2]) - dd)
                        var f := 0
                        var b := 0
                        for t in [t0, t1, t2]:
                                if t > 0:
                                        f += 1
                                elif t < 0:
                                        b += 1
                        if f > 0 and b > 0:
                                spanned += 1
                        elif f > 0:
                                fc += 1
                        elif b > 0:
                                bc += 1
                var score := absi(fc - bc) + 2 * spanned
                if score < best_score:
                        best_score = score
                        best_i = i
        if best_score == INF:
                for i in polys.size():
                        if not _is_sliver(polys[i]):
                                return i
        return best_i


## Fan-triangulate a split ring (3 or 4 corners for triangle inputs) and
## append the pieces to `out`. Drops degenerate rings and sub-microscopic
## slivers (see _min_area - the anti-cascade filter).
static func _emit_ring(ring: PackedVector3Array, ruv: PackedVector2Array,
                src: Dictionary, out: Array) -> void:
        if ring.size() < 3:
                return
        for k in range(1, ring.size() - 1):
                var a := ring[0]
                var b := ring[k]
                var c := ring[k + 1]
                if (b - a).cross(c - a).length() * 0.5 <= _min_area:
                        continue
                var uvs := PackedVector2Array([ruv[0], ruv[k], ruv[k + 1]])
                out.append({"p": PackedVector3Array([a, b, c]), "u": uvs,
                                "s": src["s"], "f": src["f"]})


# ----------------------------------------------------------- clipping ---

## csg.js clipPolygons: keep every polygon on the tree's FRONT chains,
## discard what ends behind a leaf's empty space. Coplanar pieces follow
## their normal alignment (front-aligned survive via the front chain).
static func _clip(polys: Array, node: Dictionary) -> Array:
        if polys.is_empty():
                return []
        if node.is_empty() or not node.has("n"):
                return polys
        var n: Vector3 = node["n"]
        var dd: float = node["dd"]
        var fr: Array = []
        var bk: Array = []
        for poly in polys:
                # coplanar pieces route by normal alignment: front-aligned join the
                # front chain (survive), back-aligned join the back chain
                _split(poly, n, dd, fr, bk, fr, bk)
        if not node["fr"].is_empty():
                fr = _clip(fr, node["fr"])
        # a back piece that reaches a node with NO back child is OUTSIDE the
        # solid the tree describes - discard it (the csg.js contract; keeping
        # it would turn every subtract into a no-op)
        if not node["bk"].is_empty():
                bk = _clip(bk, node["bk"])
        else:
                bk = []
        var out := fr
        out.append_array(bk)
        return out


## Flip every polygon's winding and every plane inside the node.
static func _invert(node: Dictionary) -> void:
        if node.is_empty():
                return
        for poly in node["ps"]:
                var p: PackedVector3Array = poly["p"]
                var u: PackedVector2Array = poly["u"]
                var t: Vector3 = p[0]
                p[0] = p[2]
                p[2] = t
                var tu: Vector2 = u[0]
                u[0] = u[2]
                u[2] = tu
        var fr = node["fr"]
        var bk = node["bk"]
        node["fr"] = bk
        node["bk"] = fr
        if not node.has("n"):
                return
        node["n"] = -(node["n"] as Vector3)
        node["dd"] = -float(node["dd"])
        if not fr.is_empty():
                _invert(fr)
        if not bk.is_empty():
                _invert(bk)


## Collect every polygon stored anywhere in the tree.
static func all_polys(node: Dictionary) -> Array:
        var out: Array = []
        _collect(node, out)
        return out


static func _collect(node: Dictionary, out: Array) -> void:
        if node.is_empty():
                return
        out.append_array(node["ps"])
        if not node["fr"].is_empty():
                _collect(node["fr"], out)
        if not node["bk"].is_empty():
                _collect(node["bk"], out)


## clipTo: clip this tree's polygons against `other` - the ROOT list AND
## every child's stored list (the csg.js contract; clipping only the root
## would leave stale interior polygons in the children and corrupt every
## subsequent all_polys()).
static func _clip_to(node: Dictionary, other: Dictionary) -> void:
        if node.is_empty():
                return
        node["ps"] = _clip(node["ps"], other)
        if not node["fr"].is_empty():
                _clip_to(node["fr"], other)
        if not node["bk"].is_empty():
                _clip_to(node["bk"], other)


# ------------------------------------------------------------ booleans ---

## Run one boolean op between two POLYGON SOUPS (arrays of poly dicts).
## op: 0 union, 1 difference, 2 intersection (PdBoolean.OP_*).
## Returns the result soup; both inputs are CONSUMED (copied first).
static func boolean_classic(op: int, a_polys: Array, b_polys: Array,
                eps: float) -> Array:
        _eps = eps
        _graze = eps * graze_k
        _min_area = eps * eps * min_area_k
        var a := {}
        var b := {}
        _build(a, a_polys)
        _build(b, b_polys)
        match op:
                0:   # union: A^out(B) + B^out(A)
                        _clip_to(a, b)
                        _clip_to(b, a)
                        _invert(b)
                        _clip_to(b, a)
                        _invert(b)
                        _build(a, all_polys(b))
                1:   # difference: A^in(B, flipped B walls)
                        _invert(a)
                        _clip_to(a, b)
                        _clip_to(b, a)
                        _invert(b)
                        _clip_to(b, a)
                        _invert(b)
                        _build(a, all_polys(b))
                        _invert(a)
                _:   # intersection: A^in(B) + B^in(A)
                        _invert(a)
                        _clip_to(b, a)
                        _invert(b)
                        _clip_to(a, b)
                        _clip_to(b, a)
                        _build(a, all_polys(b))
                        _invert(a)
        return all_polys(a)


# ------------------------------------------------- touch-routed boolean ---
## The SAME csg.js algebra as boolean_classic(), but with one decisive
## change: a polygon that does not TOUCH the other operand's surface is
## classified WHOLE by a point descent through the other tree instead of
## being pushed through the clipper.
##
## WHY: BSP planes extend to infinity. In the classic scheme every
## polygon of one operand descends through every splitter plane of the
## other, so a cube face far from a sphere still gets sliced by ~100
## facet planes into long thin slivers that all end up classified the
## same way. Those slivers were the "faces inside faces", the stacked
## overlapping triangles, the near-degenerate cracks and a big share of
## the bake time. Polygons that really cross the other surface still go
## through the exact clipper, so the result is identical - minus the
## fragmentation.
##
## The csg.js sequences, written as sets (clip(X, T) keeps X's parts
## OUTSIDE the solid of tree T; flip() reverses winding):
##   union       : A1 = clip(A, TB);  B1 = clip(B, TA);
##                 B2 = flip(clip(flip(B1), TA));      A1 + B2
##   difference  : A1 = clip(flip(A), TB);  B1 = clip(B, TAi);
##                 B2 = flip(clip(flip(B1), TAi));     flip(A1 + B2)
##   intersection: B1 = clip(B, TAi);  A1 = clip(flip(A), TBi);
##                 B2 = clip(flip(B1), TAi);           flip(A1 + B2)
## (TAi / TBi = the tree with every plane and its children inverted.)
static func boolean(op: int, a_polys: Array, b_polys: Array,
                eps: float) -> Array:
        _eps = eps
        _graze = eps * graze_k
        _min_area = eps * eps * min_area_k
        if a_polys.is_empty() and b_polys.is_empty():
                return []
        var ta := {}
        var tb := {}
        _build(ta, a_polys.duplicate())
        _build(tb, b_polys.duplicate())
        var tai := _inv_struct(ta)
        var tbi := _inv_struct(tb)
        var pad := eps * 6.0
        var ga := _tri_grid(a_polys, pad)
        var gb := _tri_grid(b_polys, pad)
        match op:
                0:
                        var a1 := _clip_routed(a_polys, tb, gb, pad)
                        var b1 := _clip_routed(b_polys, ta, ga, pad)
                        var b2 := _flip_set(_clip_routed(_flip_set(b1), ta, ga, pad))
                        a1.append_array(b2)
                        return a1
                1:
                        var a1 := _clip_routed(_flip_set(a_polys), tb, gb, pad)
                        var b1 := _clip_routed(b_polys, tai, ga, pad)
                        var b2 := _flip_set(_clip_routed(_flip_set(b1), tai, ga, pad))
                        a1.append_array(b2)
                        return _flip_set(a1)
                _:
                        var b1 := _clip_routed(b_polys, tai, ga, pad)
                        var a1 := _clip_routed(_flip_set(a_polys), tbi, gb, pad)
                        var b2 := _clip_routed(_flip_set(b1), tai, ga, pad)
                        a1.append_array(b2)
                        return _flip_set(a1)


## New polys with reversed winding (inputs are never mutated - packed
## arrays are shared by reference).
static func _flip_set(polys: Array) -> Array:
        var out: Array = []
        out.resize(polys.size())
        for i in polys.size():
                var poly: Dictionary = polys[i]
                var p: PackedVector3Array = poly["p"]
                var u: PackedVector2Array = poly["u"]
                out[i] = {"p": PackedVector3Array([p[2], p[1], p[0]]),
                                "u": PackedVector2Array([u[2], u[1], u[0]]),
                                "s": poly["s"], "f": poly["f"]}
        return out


## Plane structure only (no polygon lists), every plane negated and the
## children swapped - what csg.js' invert() does to a tree.
static func _inv_struct(node: Dictionary) -> Dictionary:
        if node.is_empty():
                return {}
        var out := {"fr": _inv_struct(node["bk"]), "bk": _inv_struct(node["fr"]),
                        "ps": []}
        if node.has("n"):
                out["n"] = -(node["n"] as Vector3)
                out["dd"] = -float(node["dd"])
        return out


## Is `pt` in the empty (outside) region of the tree's solid?
static func _outside(node: Dictionary, pt: Vector3) -> bool:
        while true:
                if node.is_empty() or not node.has("n"):
                        return true
                var d := (node["n"] as Vector3).dot(pt) - float(node["dd"])
                if d >= 0.0:
                        var fr: Dictionary = node["fr"]
                        if fr.is_empty():
                                return true
                        node = fr
                else:
                        var bk: Dictionary = node["bk"]
                        if bk.is_empty():
                                return false
                        node = bk
        return true


## Keep the parts of `polys` outside the solid of `tree`. Polys that touch
## the other operand's surface (grid `g`) go through the exact clipper;
## the rest are classified whole.
static func _clip_routed(polys: Array, tree: Dictionary, g: Dictionary,
                pad: float) -> Array:
        var out: Array = []
        var touching: Array = []
        for poly in polys:
                if _touches(poly["p"], g, pad):
                        touching.append(poly)
                else:
                        var p: PackedVector3Array = poly["p"]
                        if _outside(tree, (p[0] + p[1] + p[2]) / 3.0):
                                out.append(poly)
        if not touching.is_empty():
                out.append_array(_clip(touching, tree))
        return out


## Spatial hash of a soup's triangles (each in every cell its padded AABB
## overlaps) for the touch queries.
static func _tri_grid(polys: Array, pad: float) -> Dictionary:
        var lo := Vector3(INF, INF, INF)
        var hi := Vector3(-INF, -INF, -INF)
        for poly in polys:
                for pt in (poly["p"] as PackedVector3Array):
                        lo = lo.min(pt)
                        hi = hi.max(pt)
        if polys.is_empty():
                return {"cell": 1.0, "g": {}, "tris": polys}
        var ext := hi - lo
        var cs := maxf(maxf(ext.x, maxf(ext.y, ext.z)) / 24.0, pad * 8.0)
        var g := {}
        for i in polys.size():
                var p: PackedVector3Array = polys[i]["p"]
                var mn := p[0].min(p[1]).min(p[2]) - Vector3(pad, pad, pad)
                var mx := p[0].max(p[1]).max(p[2]) + Vector3(pad, pad, pad)
                var c0 := Vector3i(floori(mn.x / cs), floori(mn.y / cs), floori(mn.z / cs))
                var c1 := Vector3i(floori(mx.x / cs), floori(mx.y / cs), floori(mx.z / cs))
                for x in range(c0.x, c1.x + 1):
                        for y in range(c0.y, c1.y + 1):
                                for z in range(c0.z, c1.z + 1):
                                        var k := Vector3i(x, y, z)
                                        var arr: PackedInt32Array = g.get(k, PackedInt32Array())
                                        arr.append(i)
                                        g[k] = arr
        return {"cell": cs, "g": g, "tris": polys}


static func _touches(p: PackedVector3Array, grid: Dictionary, pad: float) -> bool:
        var g: Dictionary = grid["g"]
        if g.is_empty():
                return false
        var cs: float = grid["cell"]
        var tris: Array = grid["tris"]
        var mn := p[0].min(p[1]).min(p[2]) - Vector3(pad, pad, pad)
        var mx := p[0].max(p[1]).max(p[2]) + Vector3(pad, pad, pad)
        var c0 := Vector3i(floori(mn.x / cs), floori(mn.y / cs), floori(mn.z / cs))
        var c1 := Vector3i(floori(mx.x / cs), floori(mx.y / cs), floori(mx.z / cs))
        var seen := {}
        for x in range(c0.x, c1.x + 1):
                for y in range(c0.y, c1.y + 1):
                        for z in range(c0.z, c1.z + 1):
                                var lst = g.get(Vector3i(x, y, z))
                                if lst == null:
                                        continue
                                for ti in (lst as PackedInt32Array):
                                        if seen.has(ti):
                                                continue
                                        seen[ti] = true
                                        if _tri_near(p, tris[ti]["p"], pad):
                                                return true
        return false


## Conservative "do these two triangles come within `pad` of each other?"
static func _tri_near(p: PackedVector3Array, q: PackedVector3Array,
                pad: float) -> bool:
        # separating-plane tests with each triangle's own plane
        var nq := (q[1] - q[0]).cross(q[2] - q[0])
        var lq := nq.length()
        if lq < 1e-18:
                return true
        nq /= lq
        var d0 := nq.dot(p[0] - q[0])
        var d1 := nq.dot(p[1] - q[0])
        var d2 := nq.dot(p[2] - q[0])
        if (d0 > pad and d1 > pad and d2 > pad) \
                        or (d0 < -pad and d1 < -pad and d2 < -pad):
                return false
        var np_ := (p[1] - p[0]).cross(p[2] - p[0])
        var lp := np_.length()
        if lp < 1e-18:
                return true
        np_ /= lp
        var e0 := np_.dot(q[0] - p[0])
        var e1 := np_.dot(q[1] - p[0])
        var e2 := np_.dot(q[2] - p[0])
        if (e0 > pad and e1 > pad and e2 > pad) \
                        or (e0 < -pad and e1 < -pad and e2 < -pad):
                return false
        # an edge of one piercing the other
        for i in 3:
                var a := p[i]
                var b := p[(i + 1) % 3]
                if Geometry3D.segment_intersects_triangle(a, b, q[0], q[1], q[2]) != null:
                        return true
                var c := q[i]
                var d := q[(i + 1) % 3]
                if Geometry3D.segment_intersects_triangle(c, d, p[0], p[1], p[2]) != null:
                        return true
        # proximity: vertex-to-triangle and edge-to-edge
        var pad2 := pad * pad
        for i in 3:
                if _pt_tri_d2(p[i], q) <= pad2 or _pt_tri_d2(q[i], p) <= pad2:
                        return true
        for i in 3:
                for j in 3:
                        var cp := Geometry3D.get_closest_points_between_segments(
                                        p[i], p[(i + 1) % 3], q[j], q[(j + 1) % 3])
                        if cp[0].distance_squared_to(cp[1]) <= pad2:
                                return true
        return false


static func _pt_tri_d2(pt: Vector3, t: PackedVector3Array) -> float:
        var n := (t[1] - t[0]).cross(t[2] - t[0])
        var l2 := n.length_squared()
        if l2 > 1e-36:
                var d := n.dot(pt - t[0]) / sqrt(l2)
                var proj := pt - n * (n.dot(pt - t[0]) / l2)
                # inside test (barycentric via sub-triangle normals)
                var s0 := (t[1] - t[0]).cross(proj - t[0]).dot(n)
                var s1 := (t[2] - t[1]).cross(proj - t[1]).dot(n)
                var s2 := (t[0] - t[2]).cross(proj - t[2]).dot(n)
                if s0 >= 0.0 and s1 >= 0.0 and s2 >= 0.0:
                        return d * d
        var best := INF
        for i in 3:
                var cpt := Geometry3D.get_closest_point_to_segment(pt, t[i], t[(i + 1) % 3])
                best = minf(best, cpt.distance_squared_to(pt))
        return best


# ----------------------------------------------------------- geometry ---

## Signed volume of a closed CCW-from-outside soup (positive = outward).
static func signed_volume(polys: Array) -> float:
        var v := 0.0
        for poly in polys:
                var p: PackedVector3Array = poly["p"]
                v += p[0].dot(p[1].cross(p[2])) / 6.0
        return v


## Deep-copy a tree (or soup-carrying node) so a CACHED tree can be used
## by a mutating boolean op without corrupting the cache.
static func clone_tree(node: Dictionary) -> Dictionary:
        if node.is_empty():
                return {}
        var out := {
                "n": node["n"], "dd": node["dd"],
                "fr": clone_tree(node["fr"]), "bk": clone_tree(node["bk"]),
                "ps": [],
        }
        for poly in node["ps"]:
                (out["ps"] as Array).append({
                        "p": (poly["p"] as PackedVector3Array).duplicate(),
                        "u": (poly["u"] as PackedVector2Array).duplicate(),
                        "s": poly["s"], "f": poly["f"],
                })
        return out
