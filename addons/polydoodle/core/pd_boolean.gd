@tool
class_name PdBoolean
## APPLY-BAKED BOOLEAN SYSTEM for Polydoodle, powered by the plugin's own
## BSP engine (core/pd_bsp.gd - the classic csg.js scheme, verified against
## exact-volume probes).
##
## A shape can be SET AS BOOLEAN (right-click > Set as Boolean, or the
## panel row): it becomes a TOOL of one operation - Subtract, Union or
## Intersect. NOTHING is computed while the tool moves - real-time cutting
## proved too heavy for a comfortable editor (a full BSP rebuild per drag
## step). The cut exists only when "Apply Boolean" runs: it bakes the
## operation into every shape the tool currently overlaps (ONE undoable
## step) and the tool STAYS - move it somewhere else and Apply again, or
## right-click > Remove Boolean when done.
##
## WHY APPLY-ONLY: real-time re-evaluation rebuilt a whole BSP tree every
## drag step (60+ ms on an 82-face bench, seconds on denser models), which
## read as editor lag; the 2D raster and 3D mesh pools churned after every
## preview rebuild. Apply costs that once, deliberately, when the user
## asks - moving a boolean object is now exactly as cheap as moving any
## other shape.
##
## TEXTURES: every BSP polygon carries its source operand + the exact
## ATLAS TEXELS it sampled, so the result keeps the paint pixel-perfect:
##  - base-sourced faces keep the base's own page and texel mapping
##    (untouched faces are literally untouched - same page, same rects,
##    just maybe nearest-upscaled when the page grows for tool islands);
##  - tool-sourced faces get the tool's painted region COPIED 1:1 into
##    free page space, with a scale+translate UV remap (no resampling of
##    the paint itself);
##  - an unpainted operand stays unpainted: the result keeps the empty
##    texture slot (the checkerboard placeholder) whenever nothing real
##    was painted - a fresh primitive survives a boolean as a primitive.
## No combined texture page, no CSG UV interpolation, nothing that can
## shove one operand's paint into another's slot.
##
## WHY NOT GODOT'S CSG ANYMORE: CSGMesh3D silently returns an EMPTY mesh
## for inputs it dislikes (degenerate slivers, T-junctions, fused shells,
## dense palette models) - which made booleans REFUSE slightly complex
## models outright. The BSP tree accepts ANY triangle soup and always
## produces the best classification it can, so a boolean that overlaps
## never refuses.
##
## AABB PASS-THROUGH (the big robustness + speed win): a polygon whose
## world AABB does not INTERSECT the other operand's world AABB can
## neither gain nor lose anything from the operation - subtract/union
## keep it, intersect drops it - so it BYPASSES the BSP entirely. Far
## faces keep their exact vertices, winding and texels (they never touch
## the engine), the tree only holds polys near the cut, and the split
## cascade (each split piece re-split by later planes) is confined to
## the intersection region. This is why booleans stay fast and why
## faces/textures far from the cut cannot break.
##
## SHELL PASS-THROUGH (subtract): a base polygon that already lies ON the
## tool's boundary surface with its material OUTSIDE the tool is the
## exposed wall of a PREVIOUS cut (re-applying the same tool). The
## clipper classifies boundary-coincident faces by descent luck and a
## curved cutter's wall fans get eaten on the way down - such polys
## bypass the engine verbatim, which makes an exact re-apply idempotent.
##
## Convention: polygons are wound CCW-FROM-OUTSIDE (right-hand normals
## away from the solid) - the same convention as Polydoodle face loops -
## so result pieces need NO winding reversal.

enum { OP_UNION, OP_DIFFERENCE, OP_INTERSECTION }

const RESULT_FACES_MAX := 12000  # sanity cap for baked results
## The old exact-coincidence "shell pass-through" kept a re-applied subtract
## tool's previously baked walls OUT of the BSP so the clipper could not eat
## them. With the touch-routed BSP the coincident walls are cancelled
## properly, and the pass-through now leaves TWO overlapping copies of every
## wall (the tool's own wall polys are never cancelled against walls that
## were removed from the tree) -> overlapping / non-manifold faces on the
## second apply. Off by default; kept for A/B testing.
const USE_SHELL_PASSTHROUGH := false
## Test hooks: when `keep_debug` is on, the last result soup / cleanup stats
## are retained for inspection. OFF in production (a static reference would
## keep the whole polygon soup alive between bakes).
static var keep_debug := false
static var last_soup: Array = []
static var last_stats := {}
const OPERAND_FACES_MAX := 60000 # combined operand cap for one build


static func op_name(op: int) -> String:
        match op:
                OP_UNION:
                        return "Union"
                OP_DIFFERENCE:
                        return "Subtract"
        return "Intersect"


## Which object indices would the boolean tool `cutter_i` currently
## affect? Visible, unlocked, editable shapes that are not tools
## themselves and whose world AABB overlaps the tool's.
static func affected_bases(doc: PdDocument, cutter_i: int) -> PackedInt32Array:
        var out := PackedInt32Array()
        var tool := doc.obj(cutter_i)
        if tool == null or tool.nfaces() == 0:
                return out
        var ta: AABB = tool.aabb_w()
        # AABB.intersects() is FALSE for boxes that merely touch, so two
        # shapes stacked flush face-to-face never counted as overlapping and a
        # Union of neighbours refused with "no shape overlaps". Pad slightly.
        ta = ta.grow(maxf(ta.size.length() * 1e-4, 1e-5))
        for oi in doc.objects.size():
                if oi == cutter_i:
                        continue
                var o := doc.obj(oi)
                if o == null or not doc.obj_editable(oi):
                        continue
                if o.is_boolean_tool() or o.nfaces() == 0:
                        continue
                if o.aabb_w().intersects(ta):
                        out.append(oi)
        return out


## World AABB of one result polygon (3 corners).
static func _poly_aabb(poly: Dictionary) -> AABB:
        var p: PackedVector3Array = poly["p"]
        var mn: Vector3 = p[0]
        var mx: Vector3 = p[0]
        for k in range(1, p.size()):
                mn = mn.min(p[k])
                mx = mx.max(p[k])
        return AABB(mn, mx - mn)


## World AABB of a whole soup.
static func _soup_aabb(polys: Array) -> AABB:
        var ab := AABB()
        var first := true
        for poly in polys:
                var pab := _poly_aabb(poly)
                if first:
                        ab = pab
                        first = false
                else:
                        ab = ab.merge(pab)
        return ab


# ------------------------------------------------------------ combine ---

## The SHARED boolean core - used by Apply bakes (and probes), so what
## the tests verify is EXACTLY what gets baked:
## 1. build a sanitized, consistently-oriented triangle soup per operand
##    (world space, per-corner atlas texels, source tags);
## 2. run the BSP engine - one op per tool, in tool order, like Godot's
##    CSG root with per-brush operations - with AABB PASS-THROUGH so only
##    polygons near the cut enter the trees;
## 3. convert the result into a PdPolyObj in the base's local space whose
##    per-face UV mapping reproduces the source texels exactly.
static func _combine_core(base: PdPolyObj, clean_tools: Array) -> Dictionary:
        var out := {"ok": false, "error": "", "obj": null}
        var total := base.nfaces()
        for t in clean_tools:
                total += t.nfaces()
        if total > OPERAND_FACES_MAX:
                out["error"] = ("These shapes are too dense for a boolean "
                                + "(%d faces). Simplify them first.")
                out["error"] = (out["error"] as String) % total
                return out
        var operands: Array = [base]
        operands.append_array(clean_tools)
        # ---- sanitized soups (world space)
        var soups := []
        var ab := base.aabb_w()
        for t in clean_tools:
                ab = ab.merge(t.aabb_w())
        var diag := maxf(ab.size.length(), 0.001)
        for oi in operands.size():
                var s := _soup(operands[oi], oi, diag)
                if s.is_empty():
                        out["error"] = "One of the shapes has no renderable geometry"
                        return out
                soups.append(s)
        # ---- BSP: base soup, then one op per tool (order = tool order);
        # far polys bypass the trees (see the class header). The AABB test
        # is INFLATED by a small pad: Godot's AABB.intersects() is false
        # for exact touching, but a face lying exactly ON the tool's
        # boundary plane (coplanar overhang) must still go through the
        # engine or the subtract leaves it untrimmed
        var acc: Array = soups[0]
        var near_pad := _eps_of(diag) * 16.0
        for k in clean_tools.size():
                var tool: PdPolyObj = clean_tools[k]
                var op: int = tool.boolean_op
                var ta: AABB = tool.aabb_w().grow(near_pad)
                var aa := _soup_aabb(acc).grow(near_pad)
                # base side: polys near the tool go through the BSP;
                # subtract/union keep the far ones verbatim, intersect drops
                # them (they cannot be inside the tool's solid)
                var near_a: Array = []
                var far_a: Array = []
                # EXACT-COINCIDENCE PASS-THROUGH (subtract only): base polys
                # already lying ON the tool's boundary with their material
                # OUTSIDE the tool are the exposed walls a previous apply of
                # this tool baked - the clipper classifies such
                # boundary-coincident faces by descent luck and a curved
                # cutter's wall fans get eaten ("using the same boolean to
                # cut the same object again makes the first cut's faces
                # disappear"). They are the result verbatim - never re-clip
                # them.
                var shell_a: Array = []
                var sgrid := {}
                for poly in acc:
                        if _poly_aabb(poly).intersects(ta):
                                if USE_SHELL_PASSTHROUGH and op == OP_DIFFERENCE:
                                        if sgrid.is_empty():
                                                sgrid = _facet_grid(soups[k + 1],
                                                                diag)
                                        if _on_tool_shell(poly, sgrid):
                                                shell_a.append(poly)
                                                continue
                                near_a.append(poly)
                        elif op != OP_INTERSECTION:
                                far_a.append(poly)
                # tool side: polys near the base go through the BSP; union
                # keeps the far ones verbatim (they are outside the base
                # solid), subtract/intersect drop them (their walls only
                # exist inside the base)
                var near_b: Array = []
                var far_b: Array = []
                for poly in soups[k + 1]:
                        if _poly_aabb(poly).intersects(aa):
                                near_b.append(poly)
                        elif op == OP_UNION:
                                far_b.append(poly)
                if near_a.is_empty():
                        if near_b.is_empty():
                                # poly-disjoint: the operation provably
                                # changes nothing the BSP could express
                                if op == OP_INTERSECTION:
                                        acc = []
                                        break
                                acc = far_a
                                if op == OP_UNION:
                                        acc.append_array(soups[k + 1])
                                continue
                        # tool polys sit inside the base's overall AABB but
                        # NO base poly is near the tool: a fully-enclosed
                        # cutter (interior cavity) or a cutter parked in a
                        # concave void. AABB logic cannot prove anything
                        # here - run the exact full BSP.
                        acc = PdBsp.boolean(op, acc,
                                        soups[k + 1].filter(func(p: Dictionary) -> bool:
                                                return _poly_aabb(p) \
                                                        .intersects(aa)),
                                        _eps_of(diag))
                        if acc.is_empty():
                                break
                        continue
                acc = PdBsp.boolean(op, near_a, near_b, _eps_of(diag))
                acc = far_a + shell_a + acc + far_b
        if acc.is_empty():
                out["error"] = ("The boolean removed everything - the result "
                                + "is an empty shape.")
                return out
        if keep_debug:
                last_soup = acc
        var obj := _result_obj(base, operands, acc, diag)
        if obj == null:
                out["error"] = "The boolean result could not be built"
                return out
        out["ok"] = true
        out["obj"] = obj
        return out


## Classification epsilon for one build (relative to the model size).
static func _eps_of(diag: float) -> float:
        return clampf(diag * 1e-5, 1e-7, 1e-2)


# ------------------------------------------------------- shell detect ---
## EXACT-COINCIDENCE detection for re-applied subtract tools. A base
## polygon that already lies ON the tool's boundary surface with its
## material OUTSIDE the tool is an exposed wall a previous apply baked -
## it must pass through verbatim instead of re-entering the BSP (the
## clipper's back-chain drops eat exactly-coincident curved wall fans).

## Lookup grid over one tool's soup: hash every triangle into the coarse
## cells its AABB covers (one GLOBAL cell size, coarsened 2x until the
## worst facet fits 4096 cells, so huge flat caps cannot blow the table
## up and every key lives in the same space).
static func _facet_grid(polys: Array, diag: float) -> Dictionary:
        var cell := maxf(diag * 1e-2, 1e-12)
        var step := 1
        while step < 64:
                var cs := cell * step
                var worst := 1.0
                for poly in polys:
                        var p: PackedVector3Array = poly["p"]
                        var nx := floori(maxf(p[0].x, maxf(p[1].x, p[2].x)) \
                                        / cs) - floori(minf(p[0].x,
                                        minf(p[1].x, p[2].x)) / cs) + 1
                        var ny := floori(maxf(p[0].y, maxf(p[1].y, p[2].y)) \
                                        / cs) - floori(minf(p[0].y,
                                        minf(p[1].y, p[2].y)) / cs) + 1
                        var nz := floori(maxf(p[0].z, maxf(p[1].z, p[2].z)) \
                                        / cs) - floori(minf(p[0].z,
                                        minf(p[1].z, p[2].z)) / cs) + 1
                        worst = maxf(worst, float(nx * ny * nz))
                if worst <= 4096.0:
                        break
                step *= 2
        var cs := cell * step
        var g := {}
        for pi in polys.size():
                var p: PackedVector3Array = polys[pi]["p"]
                var c0 := Vector3i(
                                floori(minf(p[0].x, minf(p[1].x, p[2].x)) / cs),
                                floori(minf(p[0].y, minf(p[1].y, p[2].y)) / cs),
                                floori(minf(p[0].z, minf(p[1].z, p[2].z)) / cs))
                var c1 := Vector3i(
                                floori(maxf(p[0].x, maxf(p[1].x, p[2].x)) / cs),
                                floori(maxf(p[0].y, maxf(p[1].y, p[2].y)) / cs),
                                floori(maxf(p[0].z, maxf(p[1].z, p[2].z)) / cs))
                for x in range(c0.x, c1.x + 1):
                        for y in range(c0.y, c1.y + 1):
                                for z in range(c0.z, c1.z + 1):
                                        var ck := Vector3i(x, y, z)
                                        if not g.has(ck):
                                                g[ck] = []
                                        (g[ck] as Array).append(pi)
        return {"cell": cs, "g": g, "polys": polys,
                        "eps": clampf(diag * 2e-4, 1e-9, 1e-1)}


## The tool facet under point `q` (plane distance within eps, projection
## inside the triangle with a small margin), as its OUTWARD normal -
## Vector3.ZERO when no facet is there.
static func _shell_facet_normal(grid: Dictionary, q: Vector3) -> Vector3:
        var cell: float = grid["cell"]
        var g: Dictionary = grid["g"]
        var polys: Array = grid["polys"]
        var eps: float = grid["eps"]
        var ck := Vector3i(floori(q.x / cell), floori(q.y / cell),
                        floori(q.z / cell))
        for dx in range(-1, 2):
                for dy in range(-1, 2):
                        for dz in range(-1, 2):
                                for pi in g.get(ck + Vector3i(dx, dy, dz), []):
                                        if _facet_contains(polys[pi], q, eps):
                                                var fp: PackedVector3Array = \
                                                                polys[pi]["p"]
                                                return (fp[1] - fp[0]) \
                                                                .cross(fp[2] - fp[0]) \
                                                                .normalized()
        return Vector3.ZERO


## Is `q` on the tool's boundary surface (within eps of some facet)?
static func _on_shell_surface(grid: Dictionary, q: Vector3) -> bool:
        var cell: float = grid["cell"]
        var g: Dictionary = grid["g"]
        var polys: Array = grid["polys"]
        var eps: float = grid["eps"]
        var ck := Vector3i(floori(q.x / cell), floori(q.y / cell),
                        floori(q.z / cell))
        for dx in range(-1, 2):
                for dy in range(-1, 2):
                        for dz in range(-1, 2):
                                for pi in g.get(ck + Vector3i(dx, dy, dz), []):
                                        if _facet_contains(polys[pi], q, eps):
                                                return true
        return false


## Plane-distance + barycentric containment with a small margin (points
## exactly on an edge or a previous split qualify).
static func _facet_contains(poly: Dictionary, q: Vector3, eps: float) -> bool:
        var p: PackedVector3Array = poly["p"]
        var n := (p[1] - p[0]).cross(p[2] - p[0])
        var l := n.length()
        if l < 1e-14:
                return false
        n /= l
        if absf(n.dot(q) - n.dot(p[0])) > eps:
                return false
        var qp := q - n * (n.dot(q) - n.dot(p[0]))
        var v1 := p[1] - p[0]
        var v2 := p[2] - p[0]
        var d00 := v1.dot(v1)
        var d01 := v1.dot(v2)
        var d11 := v2.dot(v2)
        var d20 := (qp - p[0]).dot(v1)
        var d21 := (qp - p[0]).dot(v2)
        var den := d00 * d11 - d01 * d01
        if absf(den) < 1e-20:
                return false
        var a := (d11 * d20 - d01 * d21) / den
        var b := (d00 * d21 - d01 * d20) / den
        return a >= -0.15 and b >= -0.15 and a + b <= 1.15


## Should this base polygon pass through the subtract verbatim? True when
## ALL of it lies on the tool's boundary AND it faces INTO the tool's
## solid (material outside = an exposed cut wall; faces buried in the
## tool or aligned with it keep the clipper's own handling).
static func _on_tool_shell(poly: Dictionary, grid: Dictionary) -> bool:
        var p: PackedVector3Array = poly["p"]
        var c := (p[0] + p[1] + p[2]) / 3.0
        var fn := _shell_facet_normal(grid, c)
        if fn == Vector3.ZERO:
                return false
        var pn := (p[1] - p[0]).cross(p[2] - p[0])
        if pn.dot(fn) >= 0.0:
                return false
        for k in 3:
                if not _on_shell_surface(grid, p[k]):
                        return false
        return true


# --------------------------------------------------------------- soup ---

## Build one operand's sanitized triangle soup (world space). Every poly
## is {p: PackedVector3Array(3), u: PackedVector2Array(3) atlas texels,
## s: operand index, f: source face index}.
static func _soup(o: PdPolyObj, src: int, diag: float) -> Array:
        if o.nfaces() == 0:
                return []
        o.ensure_uv()
        var ab: AABB = o.aabb_w()
        # Weld at 1e-5 of the model size. Properly indexed meshes (primitives,
        # the plugin's own baked results) share IDENTICAL positions, so this
        # only has to catch float noise. A coarser 2e-4 weld collapsed the
        # legitimately close vertices of an already-clean baked mesh into
        # non-manifold edges, and the winding BFS below then flipped whole
        # groups of triangles (downward-facing faces on a top face).
        var inv := 1.0 / maxf(diag * 1e-5, 1e-9)
        var min_area := 1e-12 * diag * diag
        var obj_c := ab.get_center()
        # ---- phase 1: weld + drop degenerates + drop duplicate rings
        var weld := {}
        var verts := PackedVector3Array()
        var tris := PackedInt32Array()
        var tuv := PackedVector2Array()   # 3 texels per tri
        var tsfi := PackedInt32Array()    # source face per tri (-1 = cap)
        var seen := {}
        for fi in o.nfaces():
                var tr := o.face_triangulation(fi)
                var pts: PackedVector3Array = tr["verts"]
                var tis: PackedInt32Array = tr["tris"]
                if pts.size() < 3 or tis.size() < 3:
                        continue
                var samp: PackedVector2Array = tr["samp2"]
                for t in range(0, tis.size() - 2, 3):
                        var wp := [pts[tis[t]], pts[tis[t + 1]], pts[tis[t + 2]]]
                        var wu := [samp[tis[t]], samp[tis[t + 1]], samp[tis[t + 2]]]
                        var q := PackedInt32Array()
                        var pkeys := PackedInt32Array()
                        var finite := true
                        for p in wp:
                                if not p.is_finite():
                                        finite = false
                                        break
                                var key := Vector3i(roundi(p.x * inv),
                                                roundi(p.y * inv), roundi(p.z * inv))
                                pkeys.append(key.x * 1000003 + key.y * 17 + key.z)
                                var vi: int = weld.get(key, -1)
                                if vi < 0:
                                        vi = verts.size()
                                        weld[key] = vi
                                        verts.append(p)
                                q.append(vi)
                        if not finite or q[0] == q[1] or q[1] == q[2] or q[0] == q[2]:
                                continue
                        var nrm := (verts[q[1]] - verts[q[0]]) \
                                        .cross(verts[q[2]] - verts[q[0]])
                        if nrm.length() * 0.5 < min_area:
                                continue
                        # duplicate ring (position-based, either winding)
                        var first := 0
                        for i in 3:
                                if pkeys[i] < pkeys[first]:
                                        first = i
                        var canon := ""
                        for i in 3:
                                canon += "%d," % pkeys[(first + i) % 3]
                        if seen.has(canon):
                                continue
                        seen[canon] = true
                        tris.append_array(q)
                        tuv.append_array(wu)
                        tsfi.append(fi)
        if tris.is_empty():
                return []
        # ---- phase 2: consistent CCW-from-outside orientation
        _orient(verts, tris, obj_c, diag)
        # ---- phase 3: cap open boundary loops (an open shell cannot enclose
        # a volume - a surface-only cutter would just shave the touched area;
        # the capped cone cuts. Caps are tagged f = -1: flat-colored faces.)
        _cap_loops(verts, tris, tuv, tsfi, diag)
        # ---- phase 4: emit the polygon soup
        var polys := []
        polys.resize(tris.size() / 3)
        for t in range(0, tris.size() - 2, 3):
                var uvs := PackedVector2Array([tuv[t], tuv[t + 1], tuv[t + 2]])
                polys[t / 3] = {"p": PackedVector3Array([verts[tris[t]],
                                verts[tris[t + 1]], verts[tris[t + 2]]]),
                                "u": uvs, "s": src, "f": int(tsfi[t / 3])}
        return polys


## Make the soup's winding consistently CCW-FROM-OUTSIDE:
## 1. edge-connected components;
## 2. propagate the winding across shared edges (each undirected edge
##    used by two faces must run once in each direction) - fixes mixed/
##    inverted imports piece by piece;
## 3. a CLOSED component (every edge used exactly twice) gets its global
##    direction from the signed volume (positive = outward) - exact even
##    for concave parts where an AABB heuristic fails;
## 4. faces of an OPEN component use the per-face AABB-center heuristic.
static func _orient(verts: PackedVector3Array, tris: PackedInt32Array,
                obj_c: Vector3, diag: float) -> void:
        var nt := tris.size() / 3
        # undirected edge -> [tri indices]
        var edges := {}
        for t in nt:
                for e in 3:
                        var u: int = tris[t * 3 + e]
                        var v: int = tris[t * 3 + (e + 1) % 3]
                        var k := Vector2i(mini(u, v), maxi(u, v))
                        if not edges.has(k):
                                edges[k] = []
                        (edges[k] as Array).append(t)
        # components via edge adjacency
        var comp := PackedInt32Array()
        comp.resize(nt)
        comp.fill(-1)
        var ncomp := 0
        for t0 in nt:
                if comp[t0] >= 0:
                        continue
                var stack := [t0]
                comp[t0] = ncomp
                while not stack.is_empty():
                        var t: int = stack.pop_back()
                        for e in 3:
                                var u: int = tris[t * 3 + e]
                                var v: int = tris[t * 3 + (e + 1) % 3]
                                for t2 in edges.get(Vector2i(mini(u, v), maxi(u, v)), []):
                                        if comp[t2] < 0:
                                                comp[t2] = ncomp
                                                stack.append(t2)
                ncomp += 1
        # a component is closed when every one of its edges is used twice
        # (Godot has no PackedBoolArray - bytes 0/1 stand in)
        var closed := PackedByteArray()
        closed.resize(ncomp)
        closed.fill(1)
        for k in edges:
                if (edges[k] as Array).size() != 2:
                        for t in edges[k]:
                                closed[comp[t]] = 0
        # propagate orientation within each component (BFS)
        var flipped := PackedByteArray()
        flipped.resize(nt)
        flipped.fill(0)
        var visited := PackedByteArray()
        visited.resize(nt)
        visited.fill(0)
        for t0 in nt:
                if visited[t0] == 1:
                        continue
                visited[t0] = 1
                var stack := [t0]
                while not stack.is_empty():
                        var t: int = stack.pop_back()
                        var ft := flipped[t] == 1
                        for e in 3:
                                var u: int = tris[t * 3 + e]
                                var v: int = tris[t * 3 + (e + 1) % 3]
                                var k := Vector2i(mini(u, v), maxi(u, v))
                                # the edge's direction as this (possibly flipped) tri
                                # traverses it
                                var fwd := (u < v) != ft
                                var adj: Array = edges.get(k, [])
                                # only a MANIFOLD edge (exactly two tris) can
                                # carry a winding decision; non-manifold junk
                                # must never flip a consistent region
                                if adj.size() != 2:
                                        continue
                                for t2 in adj:
                                        if t2 == t or visited[t2] == 1:
                                                continue
                                        # the shared edge's direction in t2's own winding
                                        var fu := -1
                                        var fv := -1
                                        for e2 in 3:
                                                var a2: int = tris[t2 * 3 + e2]
                                                var b2: int = tris[t2 * 3 + (e2 + 1) % 3]
                                                if Vector2i(mini(a2, b2), maxi(a2, b2)) == k:
                                                        fu = a2
                                                        fv = b2
                                                        break
                                        if fu < 0:
                                                continue
                                        # consistent orientation = opposite traversal; if
                                        # t2 (unflipped) traverses the same way as t does,
                                        # t2 must flip
                                        visited[t2] = 1
                                        flipped[t2] = 1 if ((fu < fv) == fwd) else 0
                                        stack.append(t2)
        # apply the propagation flips
        for t in nt:
                if flipped[t] == 1:
                        var a: int = tris[t * 3 + 1]
                        var b: int = tris[t * 3 + 2]
                        tris[t * 3 + 1] = b
                        tris[t * 3 + 2] = a
        # global direction per component
        var vol := PackedFloat64Array()
        vol.resize(ncomp)
        for t in nt:
                var i0: int = tris[t * 3]
                var i1: int = tris[t * 3 + 1]
                var i2: int = tris[t * 3 + 2]
                vol[comp[t]] += verts[i0].dot(verts[i1].cross(verts[i2])) / 6.0
        var flat_eps := 1e-4 * diag * diag * diag
        for c in ncomp:
                if closed[c] == 1:
                        # A closed shell with NEGATIVE volume is either an
                        # inverted solid (flip it) or a CAVITY - the inner
                        # shell a previous boolean left inside the solid, whose
                        # normals correctly face INTO the void. Flipping a
                        # cavity turned the void into a solid ball on the next
                        # apply (hundreds of interior faces, ~20% volume error).
                        if vol[c] < 0.0 and not _is_cavity(c, comp, vol, closed,
                                        verts, tris):
                                # CW-from-outside shell: flip the whole component
                                for t in nt:
                                        if comp[t] != c:
                                                continue
                                        var a: int = tris[t * 3 + 1]
                                        var b: int = tris[t * 3 + 2]
                                        tris[t * 3 + 1] = b
                                        tris[t * 3 + 2] = a
                elif absf(vol[c]) > flat_eps and not (vol[c] < 0.0 and _is_cavity(
                                c, comp, vol, closed, verts, tris)):
                        # NEARLY-CLOSED shell (only microscopic boundary
                        # holes - boolean sliver drops, weld rounding): the
                        # BFS pass above already made the winding consistent
                        # across shared edges, so the signed volume decides
                        # the global flip exactly like a closed shell. The
                        # per-face heuristic below cannot see concavity (it
                        # flips every face whose normal points at the object
                        # center - a bowl's inner wall) and re-broke concave
                        # results on the second apply.
                        if vol[c] < 0.0:
                                for t in nt:
                                        if comp[t] != c:
                                                continue
                                        var a: int = tris[t * 3 + 1]
                                        var b: int = tris[t * 3 + 2]
                                        tris[t * 3 + 1] = b
                                        tris[t * 3 + 2] = a
                else:
                        # genuinely open shell (flat sheets, big holes):
                        # per-face AABB heuristic for faces whose
                        # right-hand normal points INTO the object
                        for t in nt:
                                if comp[t] != c:
                                        continue
                                var i0: int = tris[t * 3]
                                var i1: int = tris[t * 3 + 1]
                                var i2: int = tris[t * 3 + 2]
                                var fc := (verts[i0] + verts[i1] + verts[i2]) / 3.0
                                var n := (verts[i1] - verts[i0]).cross(
                                                verts[i2] - verts[i0])
                                var outward := fc - obj_c
                                if outward.length() > 1e-6 * diag and n != Vector3.ZERO \
                                                and n.dot(outward) < 0.0:
                                        var a: int = tris[t * 3 + 1]
                                        var b: int = tris[t * 3 + 2]
                                        tris[t * 3 + 1] = b
                                        tris[t * 3 + 2] = a


## Is component `c` (negative signed volume) enclosed by another CLOSED
## positive-volume component? Then it is a cavity wall, not an inverted solid.
## Ray-parity from a point on `c`, three directions, majority vote.
static func _is_cavity(c: int, comp: PackedInt32Array, vol: PackedFloat64Array,
                closed: PackedByteArray, verts: PackedVector3Array,
                tris: PackedInt32Array) -> bool:
        var nt := tris.size() / 3
        var q := Vector3.ZERO
        var found := false
        for t in nt:
                if comp[t] == c:
                        q = (verts[tris[t * 3]] + verts[tris[t * 3 + 1]]
                                        + verts[tris[t * 3 + 2]]) / 3.0
                        found = true
                        break
        if not found:
                return false
        var dirs := [Vector3(0.5773, 0.3011, 0.7573).normalized(),
                        Vector3(-0.2113, 0.9171, 0.3377).normalized(),
                        Vector3(0.1331, -0.4217, 0.8961).normalized()]
        for d in vol.size():
                if d == c or closed[d] == 0 or vol[d] <= 0.0:
                        continue
                var votes := 0
                for dir in dirs:
                        var hits := 0
                        for t in nt:
                                if comp[t] != d:
                                        continue
                                if Geometry3D.ray_intersects_triangle(q, dir,
                                                verts[tris[t * 3]], verts[tris[t * 3 + 1]],
                                                verts[tris[t * 3 + 2]]) != null:
                                        hits += 1
                        if hits % 2 == 1:
                                votes += 1
                if votes >= 2:
                        return true
        return false


## Cap open boundary loops of the welded soup with centroid fans so an
## open shell still encloses a volume (a capped cone cuts, an uncapped
## one only shaves the surface). Caps are tagged f = -1 and become flat
## BASE-colored faces in the result (transparent when no page exists).
static func _cap_loops(verts: PackedVector3Array, tris: PackedInt32Array,
                tuv: PackedVector2Array, tsfi: PackedInt32Array, diag: float) -> void:
        # directed edges (u -> v per winding); an undirected edge used by
        # exactly ONE triangle is a boundary
        var edge_cnt := {}
        var dout := {}
        for t in range(0, tris.size() - 2, 3):
                for e in 3:
                        var u: int = tris[t + e]
                        var v2: int = tris[t + (e + 1) % 3]
                        var ek := Vector2i(mini(u, v2), maxi(u, v2))
                        edge_cnt[ek] = int(edge_cnt.get(ek, 0)) + 1
                        if int(edge_cnt[ek]) == 1:
                                dout[Vector2i(u, v2)] = ek
                        else:
                                dout.erase(Vector2i(u, v2))
                                dout.erase(Vector2i(v2, u))
        var boundary := PackedInt32Array()
        for d in dout:
                if int(edge_cnt[dout[d]]) == 1 and d.x != d.y:
                        boundary.append(d.x)
                        boundary.append(d.y)
        if boundary.size() < 6:
                return
        # ---- SLIT SUPPRESSION: a boolean result keeps T-junction slits
        # (a BSP plane split the neighbor across a shared edge, the piece
        # itself kept the whole edge), so the soup reports hundreds of
        # "boundary" edges whose surface is geometrically CLOSED - the two
        # sides of every slit are collinear, overlapping boundary edges.
        # Capping the loops of that slit network baked large flat fans
        # OVER INTACT faces ("applying the same boolean again makes its
        # front faces disappear"). Suppress every group of collinear,
        # mutually-overlapping boundary edges (the slit) - the walk then
        # only sees REAL holes (dropped-degenerate outlines, open-shell
        # imports), which are exactly what should be capped.
        boundary = _suppress_slits(verts, boundary, diag)
        var nxt := {}
        for k in range(0, boundary.size() - 1, 2):
                var bu: int = boundary[k]
                var bv: int = boundary[k + 1]
                if not nxt.has(bu):
                        nxt[bu] = []
                (nxt[bu] as Array).append(bv)
        var used := {}
        var caps := []   # finished loops: PackedInt32Array of vertex ids
        var min_area := 1e-12 * diag * diag
        # area-weighted vertex normals of the CURRENT soup (before any cap
        # is added): the branch rule projects the turn angles onto each
        # vertex's tangent plane
        var vnrm := PackedVector3Array()
        vnrm.resize(verts.size())
        for t in range(0, tris.size() - 2, 3):
                var cr: Vector3 = (verts[tris[t + 1]] - verts[tris[t]]) \
                                .cross(verts[tris[t + 2]] - verts[tris[t]])
                vnrm[tris[t]] += cr
                vnrm[tris[t + 1]] += cr
                vnrm[tris[t + 2]] += cr
        for k in range(0, boundary.size() - 1, 2):
                var start: int = boundary[k]
                if used.has(start):
                        continue
                var loop_v := PackedInt32Array()
                var cur: int = start
                var prev := -1
                var ok := true
                var guard := 0
                while guard < boundary.size() + 2:
                        guard += 1
                        var cands: Array = []
                        for cand in nxt.get(cur, []):
                                if used.has(Vector2i(mini(cur, cand),
                                                maxi(cur, cand))):
                                        continue
                                cands.append(cand)
                        if cands.is_empty():
                                ok = false
                                break
                        # BRANCH RULE: a boundary vertex shared by several
                        # holes must keep walking the SAME hole, or the loop
                        # closes across holes and the centroid fan becomes a
                        # large garbage face patch across the model (the
                        # "second apply loses front faces" bug - each apply
                        # baked bigger patches). Boundary edges are directed
                        # by their face winding, and the soup is
                        # CCW-from-outside, so the VOID is always on the
                        # RIGHT of the walk direction - the classic
                        # wall-follower rule applies: take the MOST
                        # CLOCKWISE turn (smallest CCW angle around the
                        # vertex normal) to hug the same hole. A sharpest-
                        # u-turn rule measurably made things worse: chained
                        # slivers leave backward-pointing edges that lured
                        # the walk onto the NEXT hole.
                        var picked: int = cands[0]
                        if cands.size() > 1 and prev >= 0:
                                var n: Vector3 = vnrm[cur]
                                if n.length() > 1e-20:
                                        n = n.normalized()
                                        var ind: Vector3 = verts[cur] \
                                                        - verts[prev]
                                        ind -= n * ind.dot(n)
                                        if ind.length() > 1e-18:
                                                var best := INF
                                                for cand in cands:
                                                        var outd: Vector3 = \
                                                                        verts[cand] \
                                                                        - verts[cur]
                                                        outd -= n * outd \
                                                                        .dot(n)
                                                        if outd.length() \
                                                                        < 1e-18:
                                                                        continue
                                                        var ang := atan2(
                                                                        n.dot(ind \
                                                                        .cross(outd)),
                                                                        ind.dot(outd))
                                                        if ang < best:
                                                                best = ang
                                                                picked = cand
                        used[Vector2i(mini(cur, picked), maxi(cur, picked))] \
                                        = true
                        used[cur] = true
                        loop_v.append(picked)
                        prev = cur
                        cur = picked
                        if cur == start:
                                break
                if ok and cur == start and loop_v.size() >= 3:
                        caps.append(loop_v)
        for loop_v in caps:
                var cc := Vector3.ZERO
                for vi in loop_v:
                        cc += verts[vi]
                cc /= float(loop_v.size())
                var ci := verts.size()
                verts.append(cc)
                var m: int = loop_v.size()
                for k2 in m:
                        var a: int = loop_v[k2]
                        var b: int = loop_v[(k2 + 1) % m]
                        # skip degenerate fan triangles (slit loops collapse
                        # to zero-area fans - they render nothing, so the
                        # cap must not add them)
                        if (verts[a] - cc).cross(verts[b] - cc).length() \
                                        * 0.5 < min_area:
                                continue
                        # fan traversing the boundary in REVERSE (b -> a) so the
                        # cap's winding keeps the soup's CCW-from-outside convention
                        tris.append_array([ci, b, a])
                        tuv.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
                        tsfi.append(-1)


## Remove T-junction slit edges from the boundary list (returns the
## filtered list; packed arrays are copy-on-write values, so an in-place
## edit through the parameter would never reach the caller). Two boundary
## edges belong to the same slit when they are collinear (both of the
## shorter edge's endpoints lie within `eps` of the longer edge's LINE)
## and their projections overlap by more than half of the shorter edge.
## Such edges only exist where a plane split the neighbor across an edge
## - a genuinely open rim (a real hole) has no collinear overlap partners,
## so real caps are unaffected. Groups are found with a small grid +
## union-find; the whole group goes.
static func _suppress_slits(verts: PackedVector3Array,
                boundary: PackedInt32Array, diag: float) -> PackedInt32Array:
        var n := boundary.size() / 2
        if n < 2:
                return boundary
        var eps := diag * 2e-4 * 2.0
        var cell := maxf(diag * 1e-2, 1e-9)
        # plain Array: reference semantics keep the union-find shared
        var uf: Array = []
        uf.resize(n)
        for i in n:
                uf[i] = i
        # hash every edge into the grid cells its segment passes through
        var grid := {}
        for i in n:
                var a: Vector3 = verts[boundary[i * 2]]
                var b: Vector3 = verts[boundary[i * 2 + 1]]
                for ck in _cells_on_segment(a, b, cell):
                        var arr: Array = grid.get(ck, [])
                        arr.append(i)
                        grid[ck] = arr
        # union edges that are collinear + overlapping
        for ck in grid:
                var lst: Array = grid[ck]
                if lst.size() < 2:
                        continue
                for ii in lst.size():
                        for jj in range(ii + 1, lst.size()):
                                var i: int = lst[ii]
                                var j: int = lst[jj]
                                var ri: int = i
                                while uf[ri] != ri:
                                        uf[ri] = uf[uf[ri]]
                                        ri = uf[ri]
                                var rj: int = j
                                while uf[rj] != rj:
                                        uf[rj] = uf[uf[rj]]
                                        rj = uf[rj]
                                if ri == rj:
                                        continue
                                var a1: Vector3 = verts[boundary[i * 2]]
                                var b1: Vector3 = verts[boundary[i * 2 + 1]]
                                var a2: Vector3 = verts[boundary[j * 2]]
                                var b2: Vector3 = verts[boundary[j * 2 + 1]]
                                var d1 := b1 - a1
                                var d2 := b2 - a2
                                var l1 := d1.length()
                                var l2 := d2.length()
                                if l1 < eps or l2 < eps:
                                        continue
                                var u1 := d1 / l1
                                var u2 := d2 / l2
                                if absf(u1.dot(u2)) < 0.999:
                                        continue
                                # both shorter-edge endpoints near the
                                # longer edge's LINE
                                var ln := a1
                                var lu := u1
                                var p0 := a2
                                var p1 := b2
                                if l2 > l1:
                                        ln = a2
                                        lu = u2
                                        p0 = a1
                                        p1 = b1
                                if absf((p0 - ln).cross(lu).length()) > eps \
                                                or absf((p1 - ln).cross(lu)
                                                .length()) > eps:
                                        continue
                                # projection overlap along the longer line
                                var t0: float = (p0 - ln).dot(lu)
                                var t1: float = (p1 - ln).dot(lu)
                                var lo := minf(t0, t1)
                                var hi := maxf(t0, t1)
                                var span := maxf(l1, l2)
                                var ov := minf(hi, span) - maxf(lo, 0.0)
                                if ov < 0.5 * minf(l1, l2):
                                        continue
                                uf[ri] = rj
        # group sizes; every member of a group >= 2 is a slit edge
        var size := {}
        for i in n:
                var r: int = i
                while uf[r] != r:
                        r = uf[r]
                size[r] = int(size.get(r, 0)) + 1
        var keep := PackedInt32Array()
        for i in n:
                var r: int = i
                while uf[r] != r:
                        r = uf[r]
                if int(size[r]) < 2:
                        keep.append(boundary[i * 2])
                        keep.append(boundary[i * 2 + 1])
        return keep


## Grid cells a segment passes through (Amanatides-Woo voxel traversal),
## used by the slit-suppression hash.
static func _cells_on_segment(a: Vector3, b: Vector3,
                cell: float) -> Array:
        var keys := {}
        var cur := Vector3i(floori(a.x / cell), floori(a.y / cell),
                        floori(a.z / cell))
        keys[cur] = true
        var endk := Vector3i(floori(b.x / cell), floori(b.y / cell),
                        floori(b.z / cell))
        if endk != cur:
                keys[endk] = true
        var d := b - a
        var tmax := Vector3.ONE * INF
        var tdelta := Vector3.ZERO
        for i in 3:
                var di: float = d[i]
                if absf(di) > 1e-12:
                        var nxt := float(cur[i] + (1 if di > 0.0 else 0.0))
                        tmax[i] = (nxt * cell - a[i]) / di
                        tdelta[i] = cell / absf(di)
        var guard := 0
        while guard < 4096:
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
        return keys.keys()

# ------------------------------------------------------------ convert ---

## Convert the boolean result soup into the preview/bake PdPolyObj (base
## identity, base-local geometry, per-face exact UV mapping). Returns
## null when nothing survives.
static func _result_obj(base: PdPolyObj, operands: Array, polys: Array,
                diag: float) -> PdPolyObj:
        var obj := PdPolyObj.new()
        obj.obj_name = base.obj_name
        obj.position = base.position
        obj.rotation_deg = base.rotation_deg
        obj.scale3 = base.scale3
        obj.shade_smooth = base.shade_smooth
        # ---- CLEANUP: weld, drop internal/duplicate faces, repair
        # T-junctions, merge coplanar same-source fragments back into
        # convex polygons (see core/pd_bool_clean.gd for the pipeline)
        var cl: Dictionary = PdBoolClean.clean(polys, diag)
        if keep_debug:
                last_stats = cl["stats"]
        var verts: PackedVector3Array = cl["verts"]
        var faces: Array = cl["rings"]
        var src_of: PackedInt32Array = cl["src"]
        var sfi_of: PackedInt32Array = cl["sfi"]
        var texel_of: Array = cl["texels"]
        if faces.is_empty():
                return null
        if faces.size() > RESULT_FACES_MAX * 4:
                return null
        # ---- world -> base local
        var nv := PackedVector3Array()
        nv.resize(verts.size())
        for i in verts.size():
                nv[i] = base.local_of(verts[i])
        obj.verts = nv
        obj.faces = faces
        # flat-color metadata follows the source face (caps -> BASE)
        var fcs := PackedColorArray()
        fcs.resize(faces.size())
        for fi in faces.size():
                var s: int = src_of[fi]
                var sfi: int = sfi_of[fi]
                # UNPAINTED stays unpainted (NO_COLOR), exactly like a fresh
                # primitive. Writing an opaque BASE gray here made the 2D views
                # draw every boolean-result face as a flat gray "solid colour"
                # while the 3D view (BASE x checker) still looked checkered.
                if sfi < 0 or s < 0 or s >= operands.size():
                        fcs[fi] = PdPolyObj.NO_COLOR
                else:
                        var c: Color = (operands[s] as PdPolyObj).face_color(sfi)
                        fcs[fi] = c if c.a > 0.01 else PdPolyObj.NO_COLOR
        obj.face_colors = fcs
        # ---- texture mapping (see the class header)
        if not _apply_textures(obj, base, operands, src_of, sfi_of, texel_of):
                return null
        obj.mark_uv_changed()
        obj._touch()
        return obj


## Safe 3-texel fallback for a result face whose BSP texel payload was
## lost or short (must NEVER crash the texture pass): the middle of the
## source face's sampling bbox, so the face samples the middle of its
## own island. Caps (sfi < 0) land on the base-color home.
static func _fallback_texels(operands: Array, s: int, sfi: int,
                n := 3) -> PackedVector2Array:
        var c := Vector2(0.5, 0.5)
        if s >= 0 and s < operands.size():
                var o := operands[s] as PdPolyObj
                if o != null and sfi >= 0 and sfi < o.nfaces():
                        var r: Rect2i = o._samp_bbox(sfi)
                        if r.size.x > 0 and r.size.y > 0:
                                c = Vector2(r.position) + Vector2(r.size) * 0.5
        var fb := PackedVector2Array()
        fb.resize(n)
        fb.fill(c)
        return fb


## Build the result's atlas + per-face island rects and UV offsets.
## Returns false when the page would overflow the max atlas size.
static func _apply_textures(obj: PdPolyObj, base: PdPolyObj,
                operands: Array, src_of: PackedInt32Array, sfi_of: PackedInt32Array,
                texel_of: Array) -> bool:
        var nf := obj.nfaces()
        var base_side := base.atlas_size()
        var page_side := base_side
        # ---- collect the COPY JOBS (one per (operand, source face) pair)
        # job = {key, img (Image or null), r (source region), flat (Color or
        #        null: null+no img = leave transparent), dst: Rect2i}
        var jobs := []
        for fi in nf:
                var s: int = src_of[fi]
                var sfi: int = sfi_of[fi]
                if s <= 0 or sfi < 0 or s >= operands.size():
                        continue
                var tool: PdPolyObj = operands[s]
                var key := "%d/%d" % [s, sfi]
                var known := false
                for j in jobs:
                        if j["key"] == key:
                                known = true
                                break
                if known:
                        continue
                if tool.tex != null:
                        # copy the face's SAMPLING bbox (island + live UV offsets)
                        # so dragged UVs come along
                        var r: Rect2i = tool._samp_bbox(sfi)
                        r = r.intersection(Rect2i(Vector2i.ZERO,
                                        Vector2i(tool.atlas_size(), tool.atlas_size())))
                        if r.size.x > 0 and r.size.y > 0:
                                jobs.append({"key": key, "img": tool.tex, "r": r,
                                                "flat": null})
                                continue
                # tex == null (or region empty): flat color home. A tool
                # that never had paint falls back to the DEFAULT paint
                # (not transparent) whenever a page exists - the cut walls
                # and intersect lenses it contributes must stay visible
                # (a transparent lens read as "faces disappeared")
                # an explicit face colour is carried over; an UNPAINTED tool face
                # stays unpainted (transparent page region -> checker), exactly
                # like the base's own unpainted faces
                var fc := tool.face_color(sfi)
                var flat := Color(fc.r, fc.g, fc.b, 1.0) if fc.a > 0.01 \
                                else Color(0, 0, 0, 0)
                jobs.append({"key": key, "img": null, "r": Rect2i(0, 0, 8, 8),
                                "flat": flat if flat.a > 0.01 else null})
        # cap homes: one shared 8x8 BASE-colored slot per operand (only used
        # when a page exists; with no page the whole result stays unpainted)
        for s in operands.size():
                var have := false
                for fi in nf:
                        if src_of[fi] == s and sfi_of[fi] < 0:
                                have = true
                                break
                if have:
                        jobs.append({"key": "cap/%d" % s, "img": null,
                                        "r": Rect2i(0, 0, 8, 8), "flat": PdPolyObj.BASE})
        # ---- faces WITHOUT a real source texture (every cap, and the cut
        # walls / lens faces of a tool that has no paint) used to be parked
        # on ONE texel mid-slot: all corners identical = a zero-area UV
        # polygon, so the texture editor could not show them and painting on
        # them did nothing ("some UV faces are missing after a boolean").
        # They now get their OWN standard island - sized by the same rule a
        # freshly created face uses (ceil(bbox * texel density) + 2), bbox
        # stretched over it, no per-corner offsets.
        var own := PackedByteArray()
        own.resize(nf)
        var has_img := {}
        var flat_of := {}
        for j in jobs:
                has_img[j["key"]] = j["img"] != null
                flat_of[j["key"]] = j["flat"]
        obj._resize_uv_arrays()
        var own_faces: Array = []
        for fi in nf:
                var s2: int = src_of[fi]
                var sfi2: int = sfi_of[fi]
                var needs := sfi2 < 0
                if not needs and s2 > 0 and s2 < operands.size():
                        needs = not bool(has_img.get("%d/%d" % [s2, sfi2], false))
                if needs:
                        own[fi] = 1
                        obj._param_face(fi)
                        own_faces.append(fi)
        var own_tpu: float = base._uv_tpu if base._uv_tpu > 0.0 else PdPolyObj.TPU_START
        var own_scale := 1.0
        var own_color := {}
        for fi in own_faces:
                var s3: int = src_of[fi]
                var sfi3: int = sfi_of[fi]
                if sfi3 < 0 or s3 <= 0:
                        own_color[fi] = null          # caps: unpainted, like the rest
                else:
                        own_color[fi] = flat_of.get("%d/%d" % [s3, sfi3], null)
        # keep the (now unused) shared slots out of the packer
        var kept := []
        for j in jobs:
                if (j["key"] as String).begins_with("cap/"):
                        continue
                kept.append(j)
        jobs = kept
        var own_jobs: Array = []
        for fi in own_faces:
                var j := {"key": "own/%d" % fi, "img": null, "r": Rect2i(0, 0, 8, 8),
                                "flat": own_color[fi], "own": fi}
                own_jobs.append(j)
                jobs.append(j)
        var need_page := base.tex != null
        for j in jobs:
                if j["img"] != null or j["flat"] != null:
                        need_page = true
        # ---- pack the jobs on the shelf cursor after the base's layout;
        # on overflow grow the page 2x (a nearest upscale keeps base texels
        # pixel-exact) and restart the packing from scratch
        var page: Image = null
        if need_page:
                if base.tex != null:
                        page = base.tex.duplicate()
                else:
                        page = Image.create(page_side, page_side, false,
                                        Image.FORMAT_RGBA8)
                        page.fill(Color(0, 0, 0, 0))
        var pack_ok := false
        while not pack_ok:
                pack_ok = true
                # own-island sizes follow the current density scale
                for j in own_jobs:
                        var ob: Rect2 = obj._uv_bb[j["own"]]
                        j["r"] = Rect2i(0, 0,
                                        clampi(ceili(ob.size.x * own_tpu * own_scale) + 2, 4, 1024),
                                        clampi(ceili(ob.size.y * own_tpu * own_scale) + 2, 4, 1024))
                # When the page has been grown (2x per step) the base's islands
                # were nearest-upscaled by the same factor, so the shelf
                # cursor the new islands start from must scale with them -
                # otherwise the new islands land ON TOP of the base's islands
                # (two faces sharing texels = painting one paints the other).
                var gf := maxi(1, page_side / maxi(1, base_side))
                var cx := base._pack_x * gf
                var cy := base._pack_y * gf
                var crow := base._pack_row * gf
                for j in jobs:
                        var is_sized: bool = j["img"] != null or j.has("own")
                        var w: int = j["r"].size.x if is_sized else 8
                        var h: int = j["r"].size.y if is_sized else 8
                        if cx + w > page_side:
                                cx = 0
                                cy += crow
                                crow = 0
                        if cy + h > page_side:
                                if page_side >= 1024:
                                        if own_scale > 0.2 and not own_jobs.is_empty():
                                                # the page is full: thin the new
                                                # islands out instead of failing
                                                # the whole boolean
                                                own_scale *= 0.6
                                                page_side = base_side
                                                if base.tex != null:
                                                        page = base.tex.duplicate()
                                                elif page != null:
                                                        page = Image.create(page_side, page_side,
                                                                        false, Image.FORMAT_RGBA8)
                                                        page.fill(Color(0, 0, 0, 0))
                                                pack_ok = false
                                                break
                                        return false
                                page_side *= 2
                                if page != null:
                                        var grown := page.duplicate()
                                        grown.resize(page_side, page_side,
                                                        Image.INTERPOLATE_NEAREST)
                                        page = grown
                                pack_ok = false
                                break
                        j["dst"] = Rect2i(cx, cy, w, h)
                        cx += w
                        crow = maxi(crow, h)
        # ---- write the page
        obj._atlas = page_side
        obj._uv_tpu = base._uv_tpu
        if page != null:
                for j in jobs:
                        var d: Rect2i = j["dst"]
                        if j["img"] != null:
                                page.blend_rect(j["img"],
                                                Rect2i((j["r"] as Rect2i).position,
                                                (j["r"] as Rect2i).size), d.position)
                        elif j["flat"] != null:
                                page.fill_rect(d, j["flat"])
                obj.tex = page
                obj._invalidate_gpu()
        obj._tex_restored = true
        # ---- pass A: per-face island rects from the (final) texel coords
        var f_grow := float(page_side) / float(base_side)
        var rects: Array = []
        rects.resize(nf)
        var final_texels: Array = []
        final_texels.resize(nf)
        var own_dst := {}
        for j in own_jobs:
                if j.has("dst"):
                        own_dst[j["own"]] = j["dst"]
        for fi in nf:
                var s: int = src_of[fi]
                var sfi: int = sfi_of[fi]
                if own[fi] == 1 and own_dst.has(fi):
                        # a standard island of its own: bbox stretched over
                        # the rect, no per-corner offsets (see pass B)
                        rects[fi] = own_dst[fi]
                        final_texels[fi] = PackedVector2Array()
                        continue
                var texels: PackedVector2Array = texel_of[fi]
                var nloop: int = obj.face_loop(fi).size()
                if texels.size() != nloop:
                        # belt and braces: never index a short payload below
                        texels = _fallback_texels(operands, s, sfi, nloop)
                if sfi < 0:
                        # cap: flat home (its operand's cap slot, or a 1x1 corner)
                        var d: Rect2i = Rect2i(0, 0, 1, 1)
                        for j in jobs:
                                if j["key"] == "cap/%d" % s and j.has("dst"):
                                        d = j["dst"]
                                        break
                        var cap_mid := Vector2(d.position.x + d.size.x * 0.5,
                                        d.position.y + d.size.y * 0.5)
                        texels = PackedVector2Array()
                        texels.resize(nloop)
                        texels.fill(cap_mid)
                elif s > 0:
                        # tool-sourced: rescale the source texels into the copy
                        var key := "%d/%d" % [s, sfi]
                        var job := {}
                        for jj in jobs:
                                if jj["key"] == key:
                                        job = jj
                                        break
                        if not job.is_empty() and job.has("dst"):
                                var r: Rect2i = job["r"]
                                var d: Rect2i = job["dst"]
                                if job["img"] != null:
                                        var mapped := PackedVector2Array()
                                        mapped.resize(nloop)
                                        for k in nloop:
                                                var u := (texels[k].x - float(r.position.x)) \
                                                                / float(maxi(1, r.size.x))
                                                var v := (texels[k].y - float(r.position.y)) \
                                                                / float(maxi(1, r.size.y))
                                                mapped[k] = Vector2(
                                                                d.position.x + u * d.size.x,
                                                                d.position.y + v * d.size.y)
                                        texels = mapped
                                else:
                                        # flat/transparent slot: park the samples mid-slot
                                        var mid := Vector2(d.position.x + d.size.x * 0.5,
                                                        d.position.y + d.size.y * 0.5)
                                        texels = PackedVector2Array()
                                        texels.resize(nloop)
                                        texels.fill(mid)
                elif not is_equal_approx(f_grow, 1.0):
                        # base-sourced with a grown page: same texels, denser page
                        var scaled := PackedVector2Array()
                        scaled.resize(nloop)
                        for k in nloop:
                                scaled[k] = texels[k] * f_grow
                        texels = scaled
                final_texels[fi] = texels
                var mn := texels[0]
                var mx := texels[0]
                for t in texels:
                        mn = mn.min(t)
                        mx = mx.max(t)
                var rpos := Vector2i(int(floorf(mn.x)) - 1, int(floorf(mn.y)) - 1)
                var rsize := Vector2i(
                                maxi(1, int(ceilf(mx.x)) + 1 - rpos.x),
                                maxi(1, int(ceilf(mx.y)) + 1 - rpos.y))
                rects[fi] = Rect2i(rpos, rsize)
        # install the rects WITHOUT running the shelf packer
        obj.adopt_uv(rects)
        # ---- pass B: per-corner offsets against the FINAL rects (samp2 is
        # the pure bbox stretch here - uv_ofs is still empty - so after the
        # offsets land, samp2 == texels exactly at every corner)
        for fi in nf:
                if own[fi] == 1 and own_dst.has(fi):
                        var zero := PackedVector2Array()
                        zero.resize(obj.face_loop(fi).size())
                        obj.uv_ofs[fi] = zero
                        continue
                var tr := obj.face_triangulation(fi)
                var samp: PackedVector2Array = tr["samp2"]
                var texels: PackedVector2Array = final_texels[fi]
                var nl: int = texels.size()
                var ofs := PackedVector2Array()
                ofs.resize(nl)
                if samp.size() >= nl and nl >= 3:
                        for k in nl:
                                ofs[k] = texels[k] - samp[k]
                # else: a face whose triangulation failed renders nothing,
                # so neutral offsets are the correct no-op (this guard is
                # what used to throw "Out of bounds get index '0'" and abort
                # the whole build)
                obj.uv_ofs[fi] = ofs
        return true


# -------------------------------------------------------------- apply ---

## Bake the boolean tool `cutter_i` into every base it currently
## affects. Returns {ok, error, bases: [names], faces: total} - the caller
## wraps it in one undoable commit; the tool itself STAYS in the doc so it
## can be moved and applied again elsewhere. Uses _combine_core, so Apply
## bakes exactly what the verification probes check.
## A base that was ALREADY baked with this same operation at this same
## tool transform is SKIPPED (a mathematical no-op - re-running it through
## the engine shreds the exact-coincident cut walls of the previous bake);
## out["skipped"] counts them.
static func bake(doc: PdDocument, cutter_i: int) -> Dictionary:
        var out := {"ok": false, "error": "", "bases": [], "faces": 0,
                        "skipped": 0}
        var cutter := doc.obj(cutter_i)
        if cutter == null or not cutter.is_boolean_tool():
                out["error"] = "That shape is not a boolean tool"
                return out
        var base_is := affected_bases(doc, cutter_i)
        if base_is.is_empty():
                out["error"] = ("No shape overlaps the boolean tool right "
                                + "now - move it over a shape and Apply there.")
                return out
        var results := {}
        var total := 0
        var skipped := 0
        for bi in base_is:
                var base := doc.obj(bi)
                if base == null:
                        continue
                if _already_baked(base, cutter):
                        skipped += 1
                        continue
                var conv: Dictionary = _combine_core(base, [cutter])
                if not conv.get("ok", false):
                        out["error"] = String(conv.get("error", ""))
                        return out
                results[bi] = conv["obj"]
                total += (conv["obj"] as PdPolyObj).nfaces()
        out["ok"] = true
        out["results"] = results
        out["bases"] = results.keys()
        out["faces"] = total
        out["skipped"] = skipped
        return out


## Has this base already been baked with this exact operation + tool
## transform (bit-exact position/rotation/scale - nothing moved between
## the two Applies)? Then the operation is a no-op for it.
static func _already_baked(base: PdPolyObj, cutter: PdPolyObj) -> bool:
        for rec in base.bake_hist:
                if int(rec.get("op", -99)) != cutter.boolean_op:
                        continue
                if rec.get("p", Vector3.INF) != cutter.position:
                        continue
                if rec.get("r", Vector3.INF) != cutter.rotation_deg:
                        continue
                if rec.get("s", Vector3.INF) != cutter.scale3:
                        continue
                return true
        return false


## The bake record a successful Apply leaves on every base it changed.
static func bake_record(cutter: PdPolyObj) -> Dictionary:
        return {"op": cutter.boolean_op, "p": cutter.position,
                        "r": cutter.rotation_deg, "s": cutter.scale3}
