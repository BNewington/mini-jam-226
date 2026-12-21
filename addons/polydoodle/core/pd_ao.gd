@tool
class_name PdAO
extends RefCounted
## SCENE-WIDE AMBIENT OCCLUSION baker.
##
## Every visible shape is an occluder; every editable shape receives. For each
## texel of each receiver's face islands the baker finds the 3D point the
## texel shows, fires a fan of cosine-weighted rays into the hemisphere above
## the face, and measures how much of that hemisphere another surface (the
## shape itself, or any other shape in the scene) blocks within `radius`. The
## result darkens the texel: it is MULTIPLIED into the paint that is already
## there, so colors keep their hue and only get shaded.
##
## The ray casting is Godot's native TriangleMesh (a BVH built once from the
## whole scene), so a 256 x 256 page takes seconds, not minutes.
##
## `bake()` only writes texels; the caller (PdDocument.bake_ambient_occlusion)
## wraps it in a snapshot so the whole bake is ONE undo step.

const UNSET := 1.0e9      # "no face covers this texel yet"
const BLEED := 1.5        # texels past a face's edge that still get a value
                          # (linear filtering reads them at island borders)
## Which side of a face is shaded (Params.sides)
const SIDES_AUTO := 0     # closed solids: the normal side; open sheets: both
const SIDES_NORMAL := 1   # always the side the face normal points to
const SIDES_BOTH := 2     # always both sides, the darker one wins


## Everything the user can tune.
class Params extends RefCounted:
        ## 0 = no effect, 1 = full occlusion (a 90-degree crease ends at
        ## about 50% brightness, a three-wall corner at about 25%)
        var strength := 0.8
        ## World-space distance within which a surface occludes
        var radius := 1.0
        ## Rays per texel: more = smoother, slower
        var samples := 24
        ## Exponent on the occlusion: above 1 darkens only tight creases,
        ## below 1 spreads a softer shade
        var contrast := 1.0
        ## Receivers: only the selected shapes (all shapes still occlude)
        var selected_only := false
        ## Texels nothing was painted on become opaque `base_color` x AO.
        ## Off: only existing paint is shaded
        var include_unpainted := true
        var base_color := Color(0.85, 0.85, 0.88)
        ## Which side of each face is measured. A single plane or any open
        ## sheet shows its texture from BOTH sides, and its normal may point
        ## either way, so AUTO shades such faces from both sides (the darker
        ## wins) while faces of a closed solid use the normal side (that is
        ## what makes a room with inward normals shade its inside).
        var sides := SIDES_AUTO


## A running bake: the dialog reads progress and can cancel.
class Job extends RefCounted:
        var cancelled := false
        var progress := 0.0
        var label := ""

        func cancel() -> void:
                cancelled = true


# ------------------------------------------------------------ queries ---
## The shapes a bake would write to (see Params.selected_only).
static func receivers(doc: PdDocument, p: Params) -> PackedInt32Array:
        var out := PackedInt32Array()
        for oi in doc.objects.size():
                var o: PdPolyObj = doc.objects[oi]
                if not doc.obj_editable(oi) or o.is_boolean_tool() \
                                or o.nfaces() == 0:
                        continue
                if p.selected_only:
                        var picked := false
                        if doc.mode == PdDocument.Mode.OBJECT:
                                picked = doc.sel_objs.has(oi)
                        else:
                                picked = oi == doc.active_obj
                        if not picked:
                                continue
                out.append(oi)
        return out


## Rough cost of a bake: number of rays (the page area of every receiver x
## the samples). Used by the dialog to tell the user what to expect.
static func estimate_rays(doc: PdDocument, p: Params) -> int:
        var texels := 0
        for oi in receivers(doc, p):
                var o: PdPolyObj = doc.objects[oi]
                o.ensure_uv()
                for fi in o.nfaces():
                        var r := o.island_rect(fi)
                        texels += r.size.x * r.size.y
        return texels * p.samples


## A sensible starting distance for this scene: a fraction of its size.
static func suggest_radius(doc: PdDocument) -> float:
        var box := AABB()
        var first := true
        for o in doc.objects:
                var po := o as PdPolyObj
                if not po.is_visible or po.is_boolean_tool() or po.nverts() == 0:
                        continue
                box = po.aabb_w() if first else box.merge(po.aabb_w())
                first = false
        if first:
                return 1.0
        var r := box.size.length() * 0.12
        # a round, readable number
        var mag := pow(10.0, floorf(log(maxf(r, 1e-4)) / log(10.0)))
        return clampf(snappedf(r, mag * 0.5), 0.05, 10.0)


## Cosine-weighted hemisphere directions (z up), low-discrepancy spiral.
static func hemisphere(n: int) -> PackedVector3Array:
        var out := PackedVector3Array()
        var golden := PI * (3.0 - sqrt(5.0))
        for i in n:
                var u := (float(i) + 0.5) / float(n)
                var r := sqrt(u)
                var phi := float(i) * golden
                out.append(Vector3(r * cos(phi), r * sin(phi),
                        sqrt(maxf(0.0, 1.0 - u))))
        return out


## Occlusion (0 = open sky, 1 = fully blocked) at world point `pos` with
## surface normal `n` and tangent frame (t, bt). A hit counts more the
## closer it is (linear falloff to zero at `radius`), which keeps the result
## smooth with few rays.
static func occlusion(tm: TriangleMesh, pos: Vector3, n: Vector3, t: Vector3,
                bt: Vector3, dirs: PackedVector3Array, radius: float,
                bias: float) -> float:
        var origin := pos + n * bias
        var occ := 0.0
        for d in dirs:
                var dir := t * d.x + bt * d.y + n * d.z
                var hit: Dictionary = tm.intersect_segment(origin,
                        origin + dir * radius)
                if not hit.is_empty():
                        var hp: Vector3 = hit["position"]
                        occ += 1.0 - origin.distance_to(hp) / radius
        return occ / float(dirs.size())


## One orthonormal tangent frame around the unit normal `n`.
static func frame(n: Vector3) -> Array:
        var helper := Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT
        var t := n.cross(helper).normalized()
        var bt := n.cross(t)
        return [t, bt]


## Fraction of probe directions along which a ray from `pt` crosses the
## shape's surface an ODD number of times. Inside a closed volume that is
## ~1, outside it ~0; just beside an open sheet about half the directions
## pass through the sheet.
static func odd_fraction(own: TriangleMesh, pt: Vector3, reach: float,
                step: float, probe: PackedVector3Array) -> float:
        var odd := 0
        for d in probe:
                var o := pt
                var crossings := 0
                for _i in 48:
                        var hit: Dictionary = own.intersect_segment(o, o + d * reach)
                        if hit.is_empty():
                                break
                        crossings += 1
                        o = (hit["position"] as Vector3) + d * step
                if crossings % 2 == 1:
                        odd += 1
        return float(odd) / float(probe.size())


## Directions spread over the whole sphere (for odd_fraction).
static func sphere_probe(n: int) -> PackedVector3Array:
        var out := PackedVector3Array()
        var golden := PI * (3.0 - sqrt(5.0))
        for i in n:
                var z := 1.0 - 2.0 * (float(i) + 0.5) / float(n)
                var r := sqrt(maxf(0.0, 1.0 - z * z))
                var phi := float(i) * golden
                out.append(Vector3(r * cos(phi), r * sin(phi), z))
        return out


## True when face point `pt` (normal `n`) belongs to an open sheet of its own
## shape, i.e. neither side of it lies inside a closed volume.
static func is_sheet(own: TriangleMesh, pt: Vector3, n: Vector3, reach: float,
                probe: PackedVector3Array) -> bool:
        var off := 2.0e-4 + reach * 1.0e-5
        var f := odd_fraction(own, pt + n * off, reach, off, probe)
        var b := odd_fraction(own, pt - n * off, reach, off, probe)
        return maxf(f, b) < 0.85


# --------------------------------------------------------------- bake ---
## Bake AO into the textures of the receiving shapes. `host` (any node in
## the tree) lets the bake yield to the editor between slices of work so the
## UI stays alive; without it the bake runs straight through (tests). `job`
## carries progress and cancellation. Returns statistics; "cancelled" means
## textures may be half written - the caller restores its snapshot.
static func bake(doc: PdDocument, p: Params, host: Node = null,
                job: Job = null) -> Dictionary:
        var t0 := Time.get_ticks_msec()
        var stats := {"objects": 0, "texels": 0, "rays": 0, "occluders": 0,
                "cancelled": false, "ms": 0}
        # --- 1. every visible shape becomes an occluder
        var soup := PackedVector3Array()
        for o in doc.objects:
                var po := o as PdPolyObj
                if not po.is_visible or po.is_boolean_tool():
                        continue
                for fi in po.nfaces():
                        var tr := po.face_triangulation(fi)
                        var pts: PackedVector3Array = tr["verts"]
                        var tris: PackedInt32Array = tr["tris"]
                        for k in tris:
                                if k >= 0 and k < pts.size():
                                        soup.append(pts[k])
        soup.resize(soup.size() - soup.size() % 3)
        if soup.is_empty():
                stats["ms"] = Time.get_ticks_msec() - t0
                return stats
        var tm := TriangleMesh.new()
        if not tm.create_from_faces(soup):
                stats["ms"] = Time.get_ticks_msec() - t0
                return stats
        stats["occluders"] = soup.size() / 3
        var recv := receivers(doc, p)
        if recv.is_empty():
                stats["ms"] = Time.get_ticks_msec() - t0
                return stats

        var radius := maxf(p.radius, 1e-4)
        var bias := maxf(radius * 0.002, 1e-5)
        var dirs := hemisphere(clampi(p.samples, 1, 1024))
        var probe := sphere_probe(12)
        var strength := clampf(p.strength, 0.0, 1.0)
        var contrast := maxf(p.contrast, 0.05)
        var total_faces := 0
        for oi in recv:
                total_faces += (doc.objects[oi] as PdPolyObj).nfaces()
        var done_faces := 0
        var last_yield := Time.get_ticks_msec()

        for oi in recv:
                var o: PdPolyObj = doc.objects[oi]
                o.ensure_uv()
                var n := o.atlas_size()
                var dist := PackedFloat32Array()
                dist.resize(n * n)
                dist.fill(UNSET)
                var val := PackedFloat32Array()
                val.resize(n * n)
                var cnt := PackedInt32Array()
                cnt.resize(n * n)
                var owner := PackedInt32Array()
                owner.resize(n * n)
                owner.fill(-1)
                if job != null:
                        job.label = o.obj_name
                # this shape ALONE, to tell closed solids from open sheets
                var own: TriangleMesh = null
                var reach := 1.0
                if p.sides == SIDES_AUTO:
                        var own_soup := PackedVector3Array()
                        for fj in o.nfaces():
                                var tj := o.face_triangulation(fj)
                                var pj: PackedVector3Array = tj["verts"]
                                for kj in (tj["tris"] as PackedInt32Array):
                                        if kj >= 0 and kj < pj.size():
                                                own_soup.append(pj[kj])
                        own_soup.resize(own_soup.size() - own_soup.size() % 3)
                        if not own_soup.is_empty():
                                own = TriangleMesh.new()
                                if not own.create_from_faces(own_soup):
                                        own = null
                        reach = maxf(o.aabb_w().size.length() * 2.0, 1.0)

                for fi in o.nfaces():
                        var tr := o.face_triangulation(fi)
                        var pts: PackedVector3Array = tr["verts"]
                        var tris: PackedInt32Array = tr["tris"]
                        var samp: PackedVector2Array = tr.get("samp2",
                                PackedVector2Array())
                        var nrm := o.face_normal_w(fi)
                        if pts.size() < 3 or tris.size() < 3 \
                                        or samp.size() != pts.size() \
                                        or nrm.length_squared() < 1e-10:
                                done_faces += 1
                                continue
                        var fr := frame(nrm)
                        var tng: Vector3 = fr[0]
                        var bit: Vector3 = fr[1]
                        # open sheet (or forced): measure the back side too
                        var both := p.sides == SIDES_BOTH
                        if p.sides == SIDES_AUTO and own != null:
                                var mid := (pts[tris[0]] + pts[tris[1]] + pts[tris[2]]) / 3.0
                                both = is_sheet(own, mid, nrm, reach, probe)
                        var bnrm := -nrm
                        var bfr := frame(bnrm)
                        var btng: Vector3 = bfr[0]
                        var bbit: Vector3 = bfr[1]
                        # pass 0: texels whose centre is inside the face;
                        # pass 1: the ring just outside it (bleed), only
                        # where nothing better exists
                        for pass_i in 2:
                                for t in range(0, tris.size() - 2, 3):
                                        var a := samp[tris[t]]
                                        var b := samp[tris[t + 1]]
                                        var c := samp[tris[t + 2]]
                                        var wa := pts[tris[t]]
                                        var wb := pts[tris[t + 1]]
                                        var wc := pts[tris[t + 2]]
                                        var x0 := maxi(0, int(floorf(minf(a.x, minf(b.x, c.x)))) - 1)
                                        var x1 := mini(n - 1, int(ceilf(maxf(a.x, maxf(b.x, c.x)))) + 1)
                                        var y0 := maxi(0, int(floorf(minf(a.y, minf(b.y, c.y)))) - 1)
                                        var y1 := mini(n - 1, int(ceilf(maxf(a.y, maxf(b.y, c.y)))) + 1)
                                        for y in range(y0, y1 + 1):
                                                for x in range(x0, x1 + 1):
                                                        var idx := y * n + x
                                                        var q := Vector2(float(x) + 0.5, float(y) + 0.5)
                                                        var lam := PdGeo.bary2(a, b, c, q)
                                                        var inside := PdGeo.bary_inside(lam, 0.0)
                                                        var d := 0.0
                                                        if inside:
                                                                if pass_i == 1:
                                                                        continue
                                                        else:
                                                                if pass_i == 0 or dist[idx] < UNSET:
                                                                        continue
                                                                var l := Vector3(maxf(lam.x, 0.0), maxf(lam.y, 0.0), maxf(lam.z, 0.0))
                                                                var s := l.x + l.y + l.z
                                                                if s < 1e-9:
                                                                        continue
                                                                l /= s
                                                                var qc := a * l.x + b * l.y + c * l.z
                                                                d = qc.distance_to(q)
                                                                if d > BLEED:
                                                                        continue
                                                                lam = l
                                                        if dist[idx] < d - 1e-4:
                                                                continue
                                                        var wpos := wa * lam.x + wb * lam.y + wc * lam.z
                                                        var ao := occlusion(tm, wpos, nrm, tng, bit,
                                                                dirs, radius, bias)
                                                        stats["rays"] += dirs.size()
                                                        if both:
                                                                ao = maxf(ao, occlusion(tm, wpos, bnrm, btng, bbit,
                                                                        dirs, radius, bias))
                                                                stats["rays"] += dirs.size()
                                                        if absf(dist[idx] - d) <= 1e-4 and cnt[idx] > 0:
                                                                # two faces share this texel: average
                                                                val[idx] = (val[idx] * cnt[idx] + ao) / float(cnt[idx] + 1)
                                                                cnt[idx] += 1
                                                        else:
                                                                val[idx] = ao
                                                                cnt[idx] = 1
                                                                dist[idx] = d
                                                                owner[idx] = fi
                                        if host != null and host.is_inside_tree():
                                                var now := Time.get_ticks_msec()
                                                if now - last_yield > 25:
                                                        last_yield = now
                                                        if job != null:
                                                                job.progress = float(done_faces) / float(maxi(total_faces, 1))
                                                        await host.get_tree().process_frame
                                                        if job != null and job.cancelled:
                                                                stats["cancelled"] = true
                                                                stats["ms"] = Time.get_ticks_msec() - t0
                                                                return stats
                        done_faces += 1

                # --- write the receiver's texture: shade = 1 - strength * ao
                var img: Image = o.tex
                if img == null and p.include_unpainted:
                        o.ensure_tex()
                        img = o.tex
                if img == null:
                        continue
                var iw := img.get_width()
                var wrote := 0
                for idx in n * n:
                        if dist[idx] >= UNSET:
                                continue
                        var x := idx % n
                        var y := idx / n
                        if x >= iw or y >= img.get_height():
                                continue
                        var shade := 1.0 - strength * pow(clampf(val[idx], 0.0, 1.0), contrast)
                        var col := img.get_pixel(x, y)
                        if col.a > PdPolyObj.PAINTED_MIN:
                                img.set_pixel(x, y, Color(col.r * shade, col.g * shade, col.b * shade, col.a))
                                wrote += 1
                        elif p.include_unpainted:
                                var base := o.face_color(owner[idx])
                                if base.a <= 0.01:
                                        base = p.base_color
                                img.set_pixel(x, y, Color(base.r * shade, base.g * shade, base.b * shade, 1.0))
                                wrote += 1
                if wrote > 0:
                        o._touch()
                        stats["objects"] += 1
                        stats["texels"] += wrote
                if job != null:
                        job.progress = float(done_faces) / float(maxi(total_faces, 1))
                if host != null and host.is_inside_tree():
                        await host.get_tree().process_frame
                        if job != null and job.cancelled:
                                stats["cancelled"] = true
                                stats["ms"] = Time.get_ticks_msec() - t0
                                return stats
        stats["ms"] = Time.get_ticks_msec() - t0
        return stats
