@tool
class_name PdPolyObj
extends Resource
## One editable shape: verts in object space, polygon face loops,
## optional face / edge colors, a simple position + scale transform, and a
## paintable texture atlas.
##
## Paint model: every face owns one rectangular "island" in a shared atlas
## image. The island starts as a straight planar projection of the face
## (dominant axis dropped), so world-space points map 1:1 to texels and
## back; every corner additionally carries a user-editable 2D offset
## (uv_ofs) so UVs can be dragged in the texture canvas. The texel<->world
## mapping is BARYCENTRIC through the face triangulation - the exact same
## interpolation the GPU performs - so warped islands render and paint
## consistently. An untouched object has NO canvas at all: the
## checkerboard in the viewports is a generated placeholder image for the
## empty texture slot, never texel data. The first paint stroke creates a
## FULLY TRANSPARENT canvas - only texels the user actually paints become
## opaque, everything else stays see-through so the checker placeholder
## and the texel grid remain visible underneath. Erasing restores
## transparency. Geometry edits keep island rects stable and just
## re-stretch the mapping, so painted pixels survive vertex drags.

const NO_COLOR := Color(0, 0, 0, 0)
# BLANK is the unpainted texel state: fully transparent. The CHECK_A /
# CHECK_B squares are the EMPTY-SLOT placeholder pattern only - generated
# for the viewports and never stored in the canvas data. "Painted" means
# alpha > PAINTED_MIN; painted texels carry their color in RGB exactly as
# the user picked it (no white blending anywhere in the data model).
const BASE := Color(158.0 / 255.0, 158.0 / 255.0, 168.0 / 255.0, 1.0)
const CHECK_A := Color(158.0 / 255.0, 158.0 / 255.0, 168.0 / 255.0, 1.0)
const CHECK_B := Color(118.0 / 255.0, 118.0 / 255.0, 130.0 / 255.0, 1.0)
const CHECK_CELL := 16
const BLANK := Color(0.0, 0.0, 0.0, 0.0)
## Alpha above which a texel counts as painted (8-bit safe: 1/255 = 0.0039).
const PAINTED_MIN := 0.004
const TPU_START := 64.0                        # texels per world unit target
const TPU_MIN_FIT := 24.0                      # below this, grow the atlas
const ATLAS_MAX := 1024
const ATLAS_SIZES := [64, 128, 256, 512, 1024]  # user-selectable resolutions

@export var obj_name := "Shape"
@export var position := Vector3.ZERO
@export var scale3 := Vector3.ONE
## Whole-object rotation in EULER DEGREES (YXZ order, like Godot nodes),
## pivoting on `position` - which for drawn / imported / primitive shapes
## is the object's own center. The Basis is cached: wvert() runs for
## every vertex on every redraw, so the inverse must never be derived
## per call.
@export var rotation_deg := Vector3.ZERO:
        set(v):
                rotation_deg = v
                _rot_basis = Basis.from_euler(v * PI / 180.0)
                _rot_inv = _rot_basis.inverse()
var _rot_basis := Basis()
var _rot_inv := Basis()
@export var is_visible := true
@export var is_locked := false      # locked: rendered but not pickable / editable
@export var lock_auto := false      # lock was applied by the visibility toggle
@export var group_name := ""          # hierarchy folder this shape lives in ("" = none)
@export var shade_smooth := false   # smooth shading: shared corners average their face normals
@export var verts := PackedVector3Array()
@export var faces := []                    # Array of PackedInt32Array loops
@export var face_colors := PackedColorArray()   # alpha 0 = no color
@export var edge_colors := {}              # Vector2i (a<b) -> Color
# Per-corner UV offsets, edited by dragging island corners / edges in the
# texture canvas: fi -> PackedVector2Array (one entry per loop corner, in
# LOCAL 2D projection units). Zero offsets = the plain planar projection.
# Per-corner UV offsets in ATLAS TEXEL units, keyed by face index: the
# SAMPLING position of corner k of face fi is
#     base_texel(fi, k) + uv_ofs[fi][k]
# where base_texel is the plain projected corner bbox-stretched into the
# island rect. Dragging a corner therefore slides the sampling window over
# the atlas EXACTLY (1 texel = 1 texel), with no re-stretching.
@export var uv_ofs := {}

# --- runtime paint state (recreated on demand, carried by serialize) ---
var tex: Image                             # RGBA8 atlas (page data only -
                                           # never the checker pattern)
var _tex_gpu: ImageTexture
var _tex_dirty := true                     # needs GPU re-upload
# Checker-under-page composite served to every viewport: transparent
# (unpainted) texels show the generated placeholder pattern without the
# pattern ever entering the page data.
var _checker_img: Image = null             # full-atlas placeholder pattern
var _comp: Image = null                    # checker + page composite
var _comp_gpu: ImageTexture = null
var _comp_dirty := Rect2i()                # page region needing recomposite
var _dirty_full := false                   # whole composite stale
var _comp_upload := false                  # composite changed since upload
var _tex_serial := PackedByteArray()       # cached bytes for undo/save
var _tex_serial_valid := false
var _uv_rects: Array = []                  # Rect2i per face (island)
var _uv_bb: Array = []                     # Rect2 per face (local 2D bbox)
var _uv_poly: Array = []                   # PackedVector2Array (local 2D)
var _sb_cache: Array = []                  # per face: inputs + sampling bbox
var _bulk_depth := 0
var _grid := {}                            # coarse cell -> face ids (bulk only)
const GRID_SHIFT := 5                      # 32-texel cells
var _uv_axis_u := PackedInt32Array()       # local axes kept by projection
var _uv_axis_v := PackedInt32Array()
var _uv_axis_n := PackedInt32Array()       # dropped axis
var _uv_nrm: Array = []                    # Vector3 local plane normal
var _uv_plane_d := PackedFloat32Array()    # plane offset along normal
var _uv_tpu := 0.0
var _atlas := 256
var _pack_x := 0
var _pack_y := 0
var _pack_row := 0
var _uv_valid := false
var _tex_restored := false               # image came from a snapshot:
                                        # its content is authoritative, so
                                        # re-packing must NEVER re-bake
                                        # face_colors over the islands
# faces packed for the first time in the current ensure_uv pass
var _fresh_faces := PackedInt32Array()
# per-face robust triangulation cache ({} = not computed yet)
var _tri_cache: Array = []
# Set by every REAL geometry mutation (vertex moves, merges, extrudes,
# deletes). Plain position/scale changes do NOT set it - islands are
# projections of LOCAL space, so moving/scaling the object keeps them
# valid. Flushed by PdDocument.commit(): the UV mapping is re-derived
# from the edited geometry (islands re-packed, content resampled, stale
# per-corner offsets cleared), so the texture follows model edits.
var _geo_dirty := false
# Old-face-index -> new-face-index map describing the ONE face-list
# rewrite that produced the current pending geometry edit (extrude / face
# deletion reorders or shrinks the list). flush_geo_reunwrap uses it to
# resample each kept face's paint from the RIGHT old island instead of the
# positional guess, and treats unmapped faces (extrude walls/tops) as
# brand-new. Consumed (cleared) by the flush; ops that keep the face list
# in order leave it empty (identity).
var _geo_remap := {}

# True when the pending edit was a SUBDIVIDE: the faces in _geo_remap are
# children of their old face (not stand-ins for it), so the "keep the
# layout" flush gives them islands of their own.
var _geo_split := false

# Per-face vertex ids / vertex count the cached projection (_uv_poly,
# _uv_bb) was built from. They let ensure_uv() work out where every corner
# was sampling BEFORE a geometry edit, so that with Auto UV Adjust OFF the
# sampling position can be carried over to the edited geometry.
var _uv_loops: Array = []
var _uv_vcount := 0

# Render-state version, bumped whenever anything the 3D view renders from
# mesh data changes (geometry, UV mapping). Texture-only edits do NOT bump
# it: their pixels reach the model through the shared ImageTexture update.
var visual_epoch := 0

# Texture-page version, bumped by every page write (stamps, fills, restore,
# resolution). The 2D views' software rasterizer keys its color cache on
# this so painted texels reach the ortho views without a full re-raster.
var tex_epoch := 0

# LIVE BOOLEAN state: -1 = a normal shape; PdBoolean.OP_* (0..2) = this
# object is a live boolean TOOL of that operation (Subtract / Union /
# Intersect). NOTHING is cut while it moves - "Apply Boolean" bakes the
# operation into every overlapping base in one undoable step and the tool
# STAYS (move it and Apply again). Saved with the object.
var boolean_op := -1
## Bake history: which boolean operations are ALREADY baked into this
## shape - one record per Apply that changed it: {"op": int,
## "p": Vector3, "r": Vector3, "s": Vector3} (the tool's operation and
## transform at bake time). Re-applying the SAME operation with the tool
## at the SAME transform is a mathematical no-op (A-B where A is already
## A-B) - and running it through the BSP anyway shreds the exact-coincident
## cut walls of the previous bake (the "second apply makes the first cut's
## faces disappear" bug) - so bake() skips such bases instead.
var bake_hist: Array = []


## Is this shape currently a live boolean tool?
func is_boolean_tool() -> bool:
        return boolean_op >= 0


# --------------------------------------------- empty-slot placeholder ---
## The placeholder color at (tx, ty) for the EMPTY texture slot: the
## 8-bit checkerboard the viewports show while no canvas exists. Pure
## visualization - nothing in the data model reads or writes it.
static func checker_at(tx: int, ty: int) -> Color:
        var c := int(floorf(float(tx) / CHECK_CELL)) \
                + int(floorf(float(ty) / CHECK_CELL))
        return CHECK_A if c % 2 == 0 else CHECK_B


## Fill `r` (clipped to the image) with the placeholder checker pattern
## (empty-slot visualization images only, never canvas data).
func _fill_checker_rect(img: Image, r: Rect2i) -> void:
        var x0 := maxi(0, r.position.x)
        var y0 := maxi(0, r.position.y)
        var x1 := mini(img.get_width() - 1, r.end.x - 1)
        var y1 := mini(img.get_height() - 1, r.end.y - 1)
        for ty in range(y0, y1 + 1):
                var a := checker_at(x0, ty)
                var b := checker_at(x0 + CHECK_CELL, ty)
                for tx in range(x0, x1 + 1):
                        img.set_pixel(tx, ty,
                                a if checker_at(tx, ty) == a else b)


func _fill_checker(img: Image) -> void:
        _fill_checker_rect(img, Rect2i(0, 0, img.get_width(), img.get_height()))


# ------------------------------------------------------------ helpers ---
func nverts() -> int:
        return verts.size()


## Side length of the atlas image in texels.
func atlas_size() -> int:
        ensure_uv()
        return _atlas


## The island rect of face fi (atlas texel space) - for the texture canvas.
func island_rect(fi: int) -> Rect2i:
        ensure_uv()
        if fi < 0 or fi >= _uv_rects.size():
                return Rect2i()
        return _uv_rects[fi]


## Per-corner offsets of face fi, always loop-length long (zeros when the
## face was never UV-edited).
func uv_offsets(fi: int) -> PackedVector2Array:
        var out := PackedVector2Array()
        var loop := face_loop(fi)
        out.resize(loop.size())
        if uv_ofs.has(fi):
                var o: PackedVector2Array = uv_ofs[fi]
                for k in mini(loop.size(), o.size()):
                        out[k] = o[k]
        return out


## BASE texel position of loop corner k of face fi: the plain projected
## corner bbox-stretched into the island rect. The fixed UV anchor.
func base_texel(fi: int, k: int) -> Vector2:
        ensure_uv()
        if fi < 0 or fi >= _uv_poly.size() or _uv_poly[fi] == null:
                return Vector2.ZERO
        return _texel_of_local2(fi, _uv_poly[fi][k])


## SAMPLING texel position of loop corner k of face fi: base position
## plus the user's texel-space UV offset. This is where the face samples
## the atlas for that corner - and exactly what the texture canvas draws.
func corner_texel(fi: int, k: int) -> Vector2:
        ensure_uv()
        if fi < 0 or fi >= _uv_poly.size() or _uv_poly[fi] == null:
                return Vector2.ZERO
        var poly: PackedVector2Array = _uv_poly[fi]
        if k < 0 or k >= poly.size() or fi >= _uv_rects.size():
                return Vector2.ZERO
        var ofs: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        return base_texel(fi, k) + (ofs[k] if k < ofs.size() else Vector2.ZERO)


## Texels per LOCAL unit of the current island packing (the canvas brush
## converts world-space brush sizes with this).
func texels_per_unit() -> float:
        ensure_uv()
        return _uv_tpu


## Does the atlas texel point lie inside face fi's SAMPLING polygon (the
## outline drawn in the texture canvas)? Barycentric test against the
## face triangulation mapped to sampling texels.
func island_contains(fi: int, texel: Vector2, eps := 1.0 / 256.0) -> bool:
        ensure_uv()
        if fi < 0 or fi >= _uv_rects.size() or _uv_poly[fi] == null:
                return false
        if not _uv_rects[fi].grow(1).has_point(Vector2i(texel)) \
                        and not _samp_bbox(fi).grow(1).has_point(Vector2i(texel)):
                return false
        var tr := face_triangulation(fi)
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        if samp.size() < 3 or tris.size() < 3:
                return false
        for t in range(0, tris.size() - 2, 3):
                var lam := PdGeo.bary2(samp[tris[t]], samp[tris[t + 1]],
                        samp[tris[t + 2]], texel)
                if PdGeo.bary_inside(lam, eps):
                        return true
        return false


## Bounding rect of face fi's SAMPLING polygon (atlas texel space).
func _samp_bbox(fi: int) -> Rect2i:
        ensure_uv()
        if fi < 0 or fi >= _uv_rects.size() or fi >= _uv_poly.size() \
                        or fi >= _uv_bb.size() or _uv_poly[fi] == null:
                return _samp_bbox_compute(fi)
        while _sb_cache.size() <= fi:
                _sb_cache.append(null)
        var rect: Rect2i = _uv_rects[fi]
        var bb: Rect2 = _uv_bb[fi]
        var poly: PackedVector2Array = _uv_poly[fi]
        var ofs: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        var hit = _sb_cache[fi]
        if hit != null and hit[0] == rect and hit[1] == bb \
                        and hit[2] == poly and hit[3] == ofs:
                return hit[4]
        var box := _samp_bbox_compute(fi)
        _sb_cache[fi] = [rect, bb, poly.duplicate(), ofs.duplicate(), box]
        return box


func _samp_bbox_compute(fi: int) -> Rect2i:
        var sp := samp_poly(fi)
        if sp.is_empty():
                return Rect2i()
        var lo := Vector2i(int(floorf(sp[0].x)), int(floorf(sp[0].y)))
        var hi := Vector2i(int(ceilf(sp[0].x)), int(ceilf(sp[0].y)))
        for p in sp:
                lo = Vector2i(mini(lo.x, int(floorf(p.x))),
                        mini(lo.y, int(floorf(p.y))))
                hi = Vector2i(maxi(hi.x, int(ceilf(p.x))),
                        maxi(hi.y, int(ceilf(p.y))))
        return Rect2i(lo, hi - lo)


## The island-space 2D polygon of face fi (BASE projection, for helpers).
func island_poly(fi: int) -> PackedVector2Array:
        ensure_uv()
        if fi < 0 or fi >= _uv_poly.size() or _uv_poly[fi] == null:
                return PackedVector2Array()
        return _uv_poly[fi]


## Island-space 2D position -> atlas texel coords (BASE mapping, offsets
## ignored - used for triangulation interior points of canvas fills).
func island_pos_to_texel(fi: int, p2: Vector2) -> Vector2:
        ensure_uv()
        if fi < 0 or fi >= _uv_rects.size():
                return Vector2.ZERO
        return _texel_of_local2(fi, p2)


## The SAMPLING polygon of face fi in atlas texel coords: per-corner base
## texels plus offsets (corner_texel), aligned with the face loop. This is
## the outline the texture canvas draws and the region the face samples.
func samp_poly(fi: int) -> PackedVector2Array:
        ensure_uv()
        var loop := face_loop(fi)
        var out := PackedVector2Array()
        out.resize(loop.size())
        for k in loop.size():
                out[k] = corner_texel(fi, k)
        return out


## Drop uv_ofs entries whose face vanished or whose loop length changed.
func _validate_uv_ofs() -> void:
        var out := {}
        for fi in uv_ofs:
                if fi is int and fi >= 0 and fi < faces.size():
                        var o: PackedVector2Array = uv_ofs[fi]
                        if o.size() == (faces[fi] as PackedInt32Array).size():
                                out[fi] = o
        uv_ofs = out


func nfaces() -> int:
        return faces.size()


func wvert(i: int) -> Vector3:
        if i < 0 or i >= verts.size():
                return position
        return position + _rot_basis * (scale3 * verts[i])


func set_wvert(i: int, w: Vector3) -> void:
        if i < 0 or i >= verts.size():
                return
        var s := scale3
        s.x = 0.0 if absf(s.x) < 1e-6 else s.x
        s.y = 0.0 if absf(s.y) < 1e-6 else s.y
        s.z = 0.0 if absf(s.z) < 1e-6 else s.z
        var ls := _rot_inv * (w - position)
        verts[i] = Vector3(ls.x / s.x, ls.y / s.y, ls.z / s.z)
        note_geo_edit()


## The object's local->world transform (what world_of / wvert apply).
func xform() -> Transform3D:
        return Transform3D(_rot_basis * Basis.from_scale(scale3), position)


## Cheap value hash of the transform. Caches that hold WORLD-space data key
## on this, so a pure move / rotate / scale re-projects instead of
## rebuilding - and a direct `position = ...` assignment can never leave a
## stale world cache behind (nothing depends on a caller remembering to
## invalidate).
func xf_hash() -> int:
        return hash(position) ^ (hash(rotation_deg) * 31) ^ (hash(scale3) * 131)


func local_of(w: Vector3) -> Vector3:
        var s := scale3
        s.x = 1.0 if absf(s.x) < 1e-6 else s.x
        s.y = 1.0 if absf(s.y) < 1e-6 else s.y
        s.z = 1.0 if absf(s.z) < 1e-6 else s.z
        var ls := _rot_inv * (w - position)
        return Vector3(ls.x / s.x, ls.y / s.y, ls.z / s.z)


## World-space direction of a LOCAL direction (rotation + scale applied,
## no translation).
func world_dir(local: Vector3) -> Vector3:
        return _rot_basis * (scale3 * local)


## Any change to verts / faces / UV offsets invalidates the cached face
## parameters and triangulations. Island rects are kept stable, so painted
## pixels survive edits.
func mark_geo_changed() -> void:
        _uv_valid = false
        _tri_cache = []
        visual_epoch += 1


## A REAL geometry edit (vertex moved, merged, extruded, deleted): the
## local shape changed, so the UV mapping must be re-derived from the new
## geometry on the next commit (see flush_geo_reunwrap).
func note_geo_edit() -> void:
        _geo_dirty = true
        mark_geo_changed()


## Same as mark_geo_changed - a UV drag re-projects islands and re-warps
## the mapping. Kept as a named alias for readability at call sites.
func mark_uv_changed() -> void:
        _uv_valid = false
        _tri_cache = []
        visual_epoch += 1


func face_loop(fi: int) -> PackedInt32Array:
        if fi < 0 or fi >= faces.size():
                return PackedInt32Array()
        return faces[fi]


func face_pts_w(fi: int) -> PackedVector3Array:
        var loop := face_loop(fi)
        var out := PackedVector3Array()
        out.resize(loop.size())
        for i in loop.size():
                out[i] = wvert(loop[i])
        return out


func face_center_w(fi: int) -> Vector3:
        return PdGeo.face_center(face_pts_w(fi))


func face_normal_w(fi: int) -> Vector3:
        return PdGeo.face_normal(face_pts_w(fi))


func face_color(fi: int) -> Color:
        if fi >= 0 and fi < face_colors.size():
                var c := face_colors[fi]
                if c.a > 0.01:
                        return c
        return NO_COLOR


func set_face_color(fi: int, c: Color) -> void:
        while face_colors.size() <= fi:
                face_colors.append(NO_COLOR)
        face_colors[fi] = c
        ensure_tex()     # a face color on an empty slot creates the canvas
        _bake_face(fi, c)


func clear_face_color(fi: int) -> void:
        if fi >= 0 and fi < face_colors.size():
                face_colors[fi] = NO_COLOR
        _bake_face_blank(fi)


static func edge_key(a: int, b: int) -> Vector2i:
        return Vector2i(mini(a, b), maxi(a, b))


func edge_color(e: Vector2i) -> Color:
        if edge_colors.has(e):
                return edge_colors[e]
        return NO_COLOR


func set_edge_color(e: Vector2i, c: Color) -> void:
        edge_colors[Vector2i(mini(e.x, e.y), maxi(e.x, e.y))] = c


func clear_edge_color(e: Vector2i) -> void:
        edge_colors.erase(Vector2i(mini(e.x, e.y), maxi(e.x, e.y)))


func edges() -> Array:
        return PdGeo.unique_edges(faces)


func center_w() -> Vector3:
        if verts.is_empty():
                return position
        var c := Vector3.ZERO
        for i in verts.size():
                c += wvert(i)
        return c / float(verts.size())


func aabb_w() -> AABB:
        if verts.is_empty():
                return AABB(position, Vector3.ZERO)
        var ab := AABB(wvert(0), Vector3.ZERO)
        for i in range(1, verts.size()):
                ab = ab.expand(wvert(i))
        return ab


# --------------------------------------------------- triangulation ---
## Robust triangulation of face `fi`, cached until the geometry or UV
## offsets change. Handles self-intersecting loops (freehand doodles) by
## splitting them at crossing points. Returns
##   {"verts": PackedVector3Array (world space, possibly longer than the
##             face loop - crossing points are appended),
##    "tris":  PackedInt32Array indexing verts,
##    "base2": PackedVector2Array aligned with verts - the PLAIN axis
##             projection of each vertex (no offsets). Barycentric coords
##             of a world point are computed against these.
##    "uv2":   PackedVector2Array aligned with verts - the ISLAND-space
##             2D position of each vertex (BASE projection, no offsets).
##    "samp2": PackedVector2Array aligned with verts - the SAMPLING texel
##             position of each vertex (base texels plus per-corner UV
##             offsets). Interpolating barycentric weights between samp2
##             positions is EXACTLY what the GPU does with the mesh UVs.}
func face_triangulation(fi: int) -> Dictionary:
        var empty := {"verts": PackedVector3Array(), "tris": PackedInt32Array(),
                "base2": PackedVector2Array(), "uv2": PackedVector2Array(),
                "samp2": PackedVector2Array()}
        if fi < 0 or fi >= nfaces():
                return empty
        ensure_uv()
        if _tri_cache.size() != nfaces():
                _tri_cache.resize(nfaces())
                for k in _tri_cache.size():
                        if _tri_cache[k] == null:
                                _tri_cache[k] = {}
        var c: Dictionary = _tri_cache[fi]
        if not c.is_empty():
                if c.has("lv") and (c["xp"] != position or c["xr"] != rotation_deg
                                or c["xs"] != scale3):
                        # TRANSFORM-ONLY change (a move / rotate / scale drag): the
                        # triangles, base projections and UVs are all LOCAL-space data
                        # and stay valid - just re-project the world positions. This
                        # replaces a full re-triangulation of every face per drag step.
                        _tri_refresh_xf(c)
                if c.has("src2"):
                        # UV offsets may have changed since this entry was
                        # built (a live UV drag): refresh only the sampling
                        # positions - O(corners), so drags never re-triangulate
                        _tri_refresh_samp(fi, c)
                return c
        var res := PdGeo.triangulate_robust(face_pts_w(fi))
        if res["verts"].size() < 3 or res["tris"].size() < 3:
                _tri_cache[fi] = empty
                return empty
        # build the aligned 2D position arrays
        var pts: PackedVector3Array = res["verts"]
        var loop_size := face_loop(fi).size()
        var ax_u: int = _uv_axis_u[fi]
        var ax_v: int = _uv_axis_v[fi]
        var poly: PackedVector2Array = _uv_poly[fi]
        var r: Rect2i = _uv_rects[fi]
        var bb: Rect2 = _uv_bb[fi]
        var ofs: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        var base2 := PackedVector2Array()
        var uv2 := PackedVector2Array()
        var samp2 := PackedVector2Array()
        var lverts := PackedVector3Array()
        base2.resize(pts.size())
        uv2.resize(pts.size())
        samp2.resize(pts.size())
        lverts.resize(pts.size())
        for j in pts.size():
                var lp := local_of(pts[j])
                lverts[j] = lp
                var p2 := Vector2(lp[ax_u], lp[ax_v])
                base2[j] = p2
                # loop corners carry their island position + user offset;
                # crossing points simply project (no offset)
                var island_p := p2 if j >= poly.size() else poly[j]
                uv2[j] = island_p
                # base texel of this vertex via the bbox stretch, then the
                # per-corner offset for loop corners
                var u := (island_p.x - bb.position.x) / maxf(bb.size.x, 1e-6)
                var v := (island_p.y - bb.position.y) / maxf(bb.size.y, 1e-6)
                var st := Vector2(r.position.x + u * r.size.x,
                        r.position.y + v * r.size.y)
                if j < loop_size and j < ofs.size():
                        st += ofs[j]
                samp2[j] = st
        res["base2"] = base2
        res["uv2"] = uv2
        res["samp2"] = samp2
        # sampling-refresh sources: everything samp2 derives from besides
        # the UV offsets (which set_uv_offset_light changes per drag step)
        res["src2"] = uv2.duplicate()
        res["r"] = r
        res["bb"] = bb
        res["loop_size"] = loop_size
        # local-space copy + the transform the world verts were built under
        res["lv"] = lverts
        res["xp"] = position
        res["xr"] = rotation_deg
        res["xs"] = scale3
        _tri_cache[fi] = res
        return res


## Re-project a cached triangulation's WORLD vertices from its local copy
## (O(corners)); the heavy triangulation stays cached.
func _tri_refresh_xf(c: Dictionary) -> void:
        var lv: PackedVector3Array = c["lv"]
        var pv: PackedVector3Array = c["verts"]
        pv.resize(lv.size())
        var rb := _rot_basis
        var sc := scale3
        var pos := position
        for j in lv.size():
                pv[j] = pos + rb * (sc * lv[j])
        c["xp"] = position
        c["xr"] = rotation_deg
        c["xs"] = scale3


## Recompute ONLY the cached triangulation's sampling positions from the
## CURRENT UV offsets (O(corners)). The heavy part of the triangulation -
## the robust polygon clip, the triangles, the base projections - stays
## cached, so a live UV drag costs microseconds per face.
func _tri_refresh_samp(fi: int, c: Dictionary) -> void:
        var src: PackedVector2Array = c["src2"]
        var r: Rect2i = c["r"]
        var bb: Rect2 = c["bb"]
        var loop_size: int = c["loop_size"]
        var ofs: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        var samp: PackedVector2Array = c["samp2"]
        samp.resize(src.size())
        for j in src.size():
                var ip: Vector2 = src[j]
                var u := (ip.x - bb.position.x) / maxf(bb.size.x, 1e-6)
                var v := (ip.y - bb.position.y) / maxf(bb.size.y, 1e-6)
                var st := Vector2(r.position.x + u * r.size.x,
                        r.position.y + v * r.size.y)
                if j < loop_size and j < ofs.size():
                        st += ofs[j]
                samp[j] = st


# ------------------------------------------------------ texture atlas ---
## Create the BLANK canvas. Called lazily by the first operation that
## paints - an untouched object keeps tex == null (empty texture slot).
## This ONLY creates the page: the island layout (uv_rects, pack cursor,
## texel density) already exists from ensure_uv and must survive, or the
## first paint's bakes would silently no-op (the v1.0.1 "fill turns the
## canvas white and paints nothing" bug).
func _init_tex() -> void:
        tex = Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
        tex.fill(BLANK)
        _invalidate_gpu()
        _tex_serial_valid = false
        _tex_restored = false


## Make sure every face has projection params + an island rect.
func ensure_uv() -> void:
        if _uv_valid and _uv_rects.size() == nfaces():
                return
        if _uv_tpu <= 0.0:
                _uv_tpu = TPU_START
        var had := _uv_rects.size()
        # refresh per-face projection params (cheap, no image work). With Auto
        # UV Adjust OFF every face whose projection CHANGED has its corner
        # offsets adjusted so it keeps sampling the same texels.
        var freeze := _freeze_ready()
        _resize_uv_arrays()
        for fi in nfaces():
                if freeze:
                        var op = _uv_poly[fi]
                        var ol = _uv_loops[fi]
                        var ob: Rect2 = _uv_bb[fi]
                        _param_face(fi)
                        if op != null and ol != null and (op != _uv_poly[fi]
                                        or ob != _uv_bb[fi] or ol != _uv_loops[fi]):
                                _freeze_face(fi, op, ob, ol)
                else:
                        _param_face(fi)
        _uv_vcount = verts.size()
        # keep islands of surviving faces; pack rects for new ones
        _fresh_faces = PackedInt32Array()
        if nfaces() < had:
                _uv_rects.resize(nfaces())
        elif had == 0 and nfaces() > 0 and tex == null and uv_ofs.is_empty() \
                        and PdSettings.fill_uv_space():
                # FILL UV SPACE: the FIRST layout of a shape with no paint
                # yet (nothing can be disturbed) fills the page at the
                # highest density that fits instead of a corner at the fixed
                # default density
                _repack_all()
                _fresh_faces = PackedInt32Array()
        else:
                for fi in range(had, nfaces()):
                        if not _pack_one(fi):
                                _repack_all()
                                _fresh_faces = PackedInt32Array()
                                break
                        _fresh_faces.append(fi)
        # islands for genuinely new faces of a LIVE image: bake their fill
        # color. A restored image is authoritative - its texels already
        # carry the paint, so re-baking metadata averages would destroy it.
        if not _tex_restored:
                for fi in _fresh_faces:
                        var fc := face_color(fi)
                        if fc.a > 0.01:
                                _bake_face(fi, fc)
        _tex_restored = false
        _uv_valid = true


## Install per-face island rects computed EXTERNALLY (the boolean result
## conversion derives exact rects from the source texels). Runs the same
## projection-param derivation as ensure_uv but takes the given rects as
## authoritative - NO shelf packing, NO repack growth, NO island baking,
## so a converted object keeps the exact page layout it was built with.
## The caller sets uv_ofs AFTER this (samp2 needs the final rects).
func adopt_uv(rects: Array) -> void:
        if _uv_tpu <= 0.0:
                _uv_tpu = TPU_START
        _param_all()
        _uv_rects = rects
        _fresh_faces = PackedInt32Array()
        _tex_restored = true
        _uv_valid = true


## Lay out the islands for imported geometry: `atlas` is the requested page
## size and the island density is the highest one that still fits, so a
## detailed source texture is not baked down to the default density.
func pack_for_import(atlas: int) -> void:
        _atlas = clampi(atlas, 16, ATLAS_MAX)
        ensure_uv()
        var tpu := 1024.0
        while tpu >= 4.0:
                var rects = _try_pack_all(tpu)
                if rects != null:
                        _uv_rects = rects
                        _uv_tpu = tpu
                        break
                tpu *= 0.85
        _uv_valid = true
        mark_uv_changed()


## Make sure a BLANK canvas exists before any operation writes texels.
## The empty texture slot (tex == null) stays empty until something
## actually paints; the viewports render the checker placeholder for it.
func ensure_tex() -> void:
        if tex == null:
                ensure_uv()
                _init_tex()


# ------------------------------------------------- slot placeholder GPU ---
var _checker_gpu: ImageTexture = null    # empty-slot placeholder (visual)
var _blank_gpu: ImageTexture = null      # checker hidden: transparent 1x1


## Drop every cached GPU/composite image - call whenever the PAGE itself
## is created, replaced or resized (not for ordinary texel edits).
func _invalidate_gpu() -> void:
        _tex_gpu = null
        _comp = null
        _comp_gpu = null
        _checker_img = null
        _checker_gpu = null
        _blank_gpu = null
        _comp_dirty = Rect2i()
        _dirty_full = true
        _tex_dirty = true
        tex_epoch += 1


## GPU image for the EMPTY texture slot: the generated checkerboard.
## Pure viewport visualization - the data model never sees it.
func _placeholder_texture() -> ImageTexture:
        if _checker_gpu == null:
                var img := Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
                _fill_checker(img)
                _checker_gpu = ImageTexture.create_from_image(img)
        return _checker_gpu


## Texture served when the checker placeholder is HIDDEN: the raw page as
## it really is (transparent where unpainted); an empty slot is a shared
## transparent 1x1 so the model reads as fully unpainted surface.
func _blank_texture() -> ImageTexture:
        if _blank_gpu == null:
                var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
                img.fill(BLANK)
                _blank_gpu = ImageTexture.create_from_image(img)
        return _blank_gpu


## The atlas texture the viewports render. `show` (the document's
## checkerboard visibility) decides WHAT is served:
##  - show=true: the checker+page composite - transparent (unpainted)
##    texels show the generated placeholder underneath, in every viewport.
##    The composite is maintained per dirty rect - paint strokes only
##    recomposite the stamp's bbox, never the whole atlas.
##  - show=false: the RAW page (or a transparent blank for the empty
##    slot). Unpainted areas are genuinely see-through, previewing the
##    transparent export. Display-only: the page data never changes.
func get_texture(show := true) -> ImageTexture:
        ensure_uv()
        if tex == null:
                return _placeholder_texture() if show else _blank_texture()
        if not show:
                # raw page path: keep _tex_gpu updated per dirty rect, the
                # same way the composite path updates _comp_gpu
                if _tex_gpu == null:
                        _tex_gpu = ImageTexture.create_from_image(tex)
                        _tex_dirty = false
                elif Vector2(tex.get_width(), tex.get_height()) \
                                != _tex_gpu.get_size():
                        _tex_gpu = ImageTexture.create_from_image(tex)
                        _tex_dirty = false
                elif _tex_dirty:
                        _tex_gpu.update(tex)
                        _tex_dirty = false
                return _tex_gpu
        if _checker_img == null:
                _checker_img = Image.create(_atlas, _atlas, false,
                        Image.FORMAT_RGBA8)
                _fill_checker(_checker_img)
        if _comp == null or _comp.get_width() != tex.get_width():
                _comp = _checker_img.duplicate()
                _comp.blend_rect(tex, Rect2i(Vector2i.ZERO, tex.get_size()),
                        Vector2i.ZERO)
                _comp_dirty = Rect2i()
                _dirty_full = false
                _comp_gpu = null
                _tex_dirty = false
        if _dirty_full:
                _comp.blit_rect(_checker_img,
                        Rect2i(Vector2i.ZERO, _comp.get_size()), Vector2i.ZERO)
                _comp.blend_rect(tex, Rect2i(Vector2i.ZERO, tex.get_size()),
                        Vector2i.ZERO)
                _dirty_full = false
                _comp_dirty = Rect2i()
                _comp_upload = true
        elif _comp_dirty.size.x > 0 and _comp_dirty.size.y > 0:
                var r := _comp_dirty.intersection(
                        Rect2i(Vector2i.ZERO, _comp.get_size()))
                if r.size.x > 0 and r.size.y > 0:
                        _comp.blit_rect(_checker_img, r, r.position)
                        _comp.blend_rect(tex, r, r.position)
                        _comp_upload = true
                _comp_dirty = Rect2i()
        if _comp_gpu == null:
                _comp_gpu = ImageTexture.create_from_image(_comp)
        elif Vector2(_comp.get_width(), _comp.get_height()) \
                        != _comp_gpu.get_size():
                # The CPU atlas changed size (resolution change or an
                # automatic atlas grow). ImageTexture.update() REJECTS
                # mismatched dimensions with "The new image dimensions
                # must match the texture size" and keeps the stale old
                # image - recreate the GPU texture instead.
                _comp_gpu = ImageTexture.create_from_image(_comp)
        elif _comp_upload:
                _comp_gpu.update(_comp)
        _comp_upload = false
        return _comp_gpu


## The texture IMAGE exports should embed. `baked` gives the exact pixels
## the viewports serve when the checkerboard is visible (the placeholder
## under every unpainted texel - an opaque texture); otherwise the RAW
## page (unpainted texels stay alpha 0 - a transparent texture). Returns
## null for the empty slot (no canvas to export; callers decide).
func export_image(baked: bool) -> Image:
        if tex == null:
                return null
        ensure_uv()
        if not baked:
                return tex.duplicate()
        var comp := Image.create(tex.get_width(), tex.get_height(), false,
                Image.FORMAT_RGBA8)
        _fill_checker(comp)
        comp.blend_rect(tex, Rect2i(Vector2i.ZERO, tex.get_size()),
                Vector2i.ZERO)
        return comp


## The exact CPU image the textured views sample (checker composite when
## the checkerboard shows, raw page otherwise; the placeholder checker
## for the empty slot). CPU-side twin of get_texture() for the 2D views'
## software rasterizer. The composite is cached per tex epoch.
func display_image(show_checker: bool) -> Image:
        ensure_uv()
        if tex == null:
                if not show_checker:
                        var b := Image.create(1, 1, false, Image.FORMAT_RGBA8)
                        b.fill(BLANK)
                        return b
                var img := Image.create(_atlas, _atlas, false,
                        Image.FORMAT_RGBA8)
                _fill_checker(img)
                return img
        if show_checker:
                if _disp_comp == null or _disp_comp_epoch != tex_epoch:
                        _disp_comp = export_image(true)
                        _disp_comp_epoch = tex_epoch
                return _disp_comp
        return tex

var _disp_comp: Image = null
var _disp_comp_epoch := -1


## The face's island color when EVERY texel of its island rect is (nearly)
## the same color, else transparent black. The 2D views' rasterizer uses
## this to fill solid islands with one write per pixel instead of a
## bilinear fetch (the dominant case for palette-textured imports).
func face_solid_color(fi: int) -> Color:
        if tex == null:
                return face_color(fi)
        ensure_uv()
        if _solid_fi != fi or _solid_epoch != tex_epoch:
                _solid_fi = fi
                _solid_epoch = tex_epoch
                _solid_col = _compute_solid(fi)
        return _solid_col


var _solid_fi := -1
var _solid_epoch := -1
var _solid_col := Color(0, 0, 0, 0)


func _compute_solid(fi: int) -> Color:
        if fi < 0 or fi >= _uv_rects.size():
                return Color(0, 0, 0, 0)
        # the SAMPLING bbox (island + live UV offsets), not the home
        # rect: after a UV drag the face samples elsewhere
        var r: Rect2i = _samp_bbox(fi)
        r = r.intersection(Rect2i(0, 0, tex.get_width(), tex.get_height()))
        if r.size.x <= 0 or r.size.y <= 0:
                return Color(0, 0, 0, 0)
        var first := tex.get_pixel(r.position.x, r.position.y)
        for ty in range(r.position.y, r.end.y):
                for tx in range(r.position.x, r.end.x):
                        var c := tex.get_pixel(tx, ty)
                        if absf(c.r - first.r) > 0.004 \
                                        or absf(c.g - first.g) > 0.004 \
                                        or absf(c.b - first.b) > 0.004 \
                                        or absf(c.a - first.a) > 0.004:
                                return Color(0, 0, 0, 0)
        return first


## Mark the whole page composite stale (structural changes: new page,
## restored image, resolution change).
func _touch() -> void:
        _tex_dirty = true
        _tex_serial_valid = false
        _dirty_full = true
        tex_epoch += 1


## Mark only `r` (atlas texel space) stale - the hot path for stamps and
## fills, so a stroke recomposites its own bbox instead of the atlas.
func _touch_rect(r: Rect2i) -> void:
        _tex_dirty = true
        _tex_serial_valid = false
        tex_epoch += 1
        if _dirty_full or r.size.x <= 0 or r.size.y <= 0:
                return
        var full := Rect2i(0, 0, tex.get_width(), tex.get_height()) \
                if tex != null else Rect2i()
        var rc := r.intersection(full)
        if rc.size.x <= 0 or rc.size.y <= 0:
                return
        _comp_dirty = rc if _comp_dirty.size.x <= 0 \
                else _comp_dirty.merge(rc)


## Projection params of one face: dominant-axis drop, 2D poly + bbox,
## local plane (normal + offset) for the inverse mapping.
func _param_face(fi: int) -> void:
        var loop := face_loop(fi)
        var lp := PackedVector3Array()
        lp.resize(loop.size())
        for i in loop.size():
                lp[i] = verts[loop[i]] if loop[i] < verts.size() else Vector3.ZERO
        var n := PdGeo.face_normal(lp)
        if n == Vector3.ZERO:
                n = Vector3.UP
        # sort axis indices by |normal component|, largest first (the
        # dropped axis); plain Array - packed arrays have no sort_custom
        var an: Array = [0, 1, 2]
        an.sort_custom(func(a, b): return absf(n[a]) > absf(n[b]))
        var ax_n: int = an[0]
        var i1: int = an[1]
        var i2: int = an[2]
        var ax_u: int = i1 if absf(n[i1]) >= absf(n[i2]) else i2
        var ax_v: int = i2 if ax_u == i1 else i1
        _uv_axis_n[fi] = ax_n
        _uv_axis_u[fi] = ax_u
        _uv_axis_v[fi] = ax_v
        _uv_nrm[fi] = n
        # BASE projection poly (no offsets): UV offsets live in ATLAS
        # TEXEL units and are added at sampling time (see corner_texel),
        # so dragging a corner moves the sampling window 1:1 instead of
        # re-stretching the island's bbox.
        var poly := PackedVector2Array()
        poly.resize(lp.size())
        var bb := Rect2(Vector2(lp[0][ax_u], lp[0][ax_v]), Vector2.ZERO)
        for i in lp.size():
                var p := Vector2(lp[i][ax_u], lp[i][ax_v])
                poly[i] = p
                bb = bb.expand(p)
        if bb.size.x < 1e-5:
                bb.size.x = 1e-5
        if bb.size.y < 1e-5:
                bb.size.y = 1e-5
        _uv_poly[fi] = poly
        _uv_bb[fi] = bb
        _uv_plane_d[fi] = n.dot(lp[0])
        if fi >= _uv_loops.size():
                # callers outside ensure_uv() (boolean bake, ...) size the other
                # caches themselves - never let this one lag behind
                _uv_loops.resize(maxi(nfaces(), fi + 1))
        _uv_loops[fi] = PackedInt32Array(loop)


## Resize every per-face projection cache to the current face count.
func _resize_uv_arrays() -> void:
        var n := nfaces()
        _uv_bb.resize(n)
        _uv_poly.resize(n)
        _uv_axis_u.resize(n)
        _uv_axis_v.resize(n)
        _uv_axis_n.resize(n)
        _uv_nrm.resize(n)
        _uv_plane_d.resize(n)
        _uv_loops.resize(n)


## Re-derive the projection of EVERY face from the current geometry.
func _param_all() -> void:
        _resize_uv_arrays()
        for fi in nfaces():
                _param_face(fi)
        _uv_vcount = verts.size()


# ---- frozen sampling (Auto UV Adjust OFF) --------------------------------
## Which corner of the cached loop `ol` does each corner of `nl` correspond
## to? Matched by VERTEX ID (so a flipped or rotated loop still lines up).
## `id_to_old` (Dictionary new id -> old id) is null when ids are stable.
## Returns an empty array when any corner has no counterpart.
func _corner_map(nl: PackedInt32Array, ol: PackedInt32Array,
                id_to_old = null) -> PackedInt32Array:
        var out := PackedInt32Array()
        if nl.size() < 3 or ol.size() < 3:
                return out
        out.resize(nl.size())
        for k in nl.size():
                var v: int = nl[k]
                if id_to_old != null:
                        v = int((id_to_old as Dictionary).get(v, -1))
                        if v < 0:
                                return PackedInt32Array()
                var j := ol.find(v)
                if j < 0:
                        return PackedInt32Array()
                out[k] = j
        return out


## With Auto UV Adjust OFF a geometry edit must not move the UV. This says
## whether the cached projection (_uv_poly / _uv_bb / _uv_loops) still
## describes the PREVIOUS state of the whole mesh, so that ensure_uv() can
## carry each changed face's sampling over while it rebuilds the projection.
## False when the feature is off, or when the face list itself was rewritten
## (deletes, extrudes, subdivides): PdDocument.commit() then rebuilds the
## layout from the pre-edit snapshot instead.
func _freeze_ready() -> bool:
        if PdSettings.auto_uv_adjust():
                return false
        var n := nfaces()
        return n > 0 and _geo_remap.is_empty() and _uv_poly.size() == n \
                and _uv_loops.size() == n and _uv_rects.size() == n \
                and _uv_bb.size() == n and _uv_vcount == verts.size()


## Called right AFTER _param_face(fi) rebuilt face fi's projection for the
## edited geometry, with what the projection WAS (`op`, `ob`, `ol`). Sets the
## per-corner offsets so every corner still samples exactly the atlas texel
## it sampled before. Faces whose geometry did not change are not touched.
func _freeze_face(fi: int, op: PackedVector2Array, ob: Rect2,
                ol: PackedInt32Array) -> void:
        var nl: PackedInt32Array = faces[fi]
        var poly: PackedVector2Array = _uv_poly[fi]
        if op.size() != ol.size() or poly.size() != nl.size():
                return
        var cm := _corner_map(nl, ol)
        if cm.is_empty():
                return
        var r: Rect2i = _uv_rects[fi]
        var cur: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        var fresh := PackedVector2Array()
        fresh.resize(nl.size())
        var changed := false
        var any := false
        for k in nl.size():
                var j: int = cm[k]
                # where corner j sampled under the OLD projection
                var u := (op[j].x - ob.position.x) / maxf(ob.size.x, 1e-6)
                var v := (op[j].y - ob.position.y) / maxf(ob.size.y, 1e-6)
                var samp := Vector2(r.position.x + u * r.size.x,
                        r.position.y + v * r.size.y)
                if j < cur.size():
                        samp += cur[j]
                var o := samp - _texel_of_local2(fi, poly[k])
                fresh[k] = o
                var c: Vector2 = cur[k] if k < cur.size() else Vector2.ZERO
                if o.distance_to(c) > 0.001:
                        changed = true
                if o.length() > 0.001:
                        any = true
        if not changed:
                return
        if any:
                uv_ofs[fi] = fresh
        else:
                uv_ofs.erase(fi)


## Pack the next island. Returns false when the atlas is out of space
## (caller triggers a full repack at a lower texel density).
func _pack_one(fi: int) -> bool:
        var bb: Rect2 = _uv_bb[fi]
        var w := ceili(bb.size.x * _uv_tpu) + 2
        var h := ceili(bb.size.y * _uv_tpu) + 2
        w = mini(w, _atlas)
        h = mini(h, _atlas)
        if _pack_x + w > _atlas:
                _pack_x = 0
                _pack_y += _pack_row
                _pack_row = 0
        if _pack_y + h > _atlas:
                return false
        while _uv_rects.size() <= fi:
                _uv_rects.append(Rect2i())
        _uv_rects[fi] = Rect2i(_pack_x, _pack_y, w, h)
        _pack_x += w
        _pack_row = maxi(_pack_row, h)
        return true


## Full repack: pick the best texel density that fits, recompute every
## rect, and resample the old islands into the new layout.
func _repack_all(remap: Dictionary = {}, force_fill := false) -> void:
        var old_rects: Array = _uv_rects.duplicate()
        var old_tex := tex
        var tpu := TPU_START
        _invalidate_gpu()        # the image may be replaced below
        if force_fill or PdSettings.fill_uv_space():
                # FILL UV SPACE: the highest uniform density that fits
                _fill_layout(true)
                tpu = _uv_tpu
        else:
                while true:
                        var rects = _try_pack_all(tpu)
                        if rects != null:
                                _uv_rects = rects
                                _uv_tpu = tpu
                                break
                        if tpu > TPU_MIN_FIT:
                                tpu = maxf(TPU_MIN_FIT, tpu * 0.65)
                        elif _atlas < ATLAS_MAX:
                                _atlas *= 2
                                tpu = TPU_START
                        elif tpu > 4.0:
                                tpu = maxf(4.0, tpu * 0.65)
                        else:
                                _uv_rects = _try_pack_all(tpu, true)
                                _uv_tpu = tpu
                                break
        _finish_relayout(old_rects, old_tex, remap)


## Second half of a re-layout: the NEW rects are installed in `_uv_rects`
## (and the density in `_uv_tpu`); resample the painted content of the OLD
## islands into them.
func _finish_relayout(old_rects: Array, old_tex: Image,
                remap: Dictionary) -> void:
        if old_tex == null:
                # empty texture slot: only the rect layout is re-derived,
                # no canvas is created (the placeholder keeps rendering)
                _invalidate_gpu()
                _tex_serial_valid = false
                mark_uv_changed()
                return
        var fresh := Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
        fresh.fill(BLANK)
        for fi in nfaces():
                if fi >= _uv_rects.size():
                        break
                # a pending face-list rewrite maps NEW index -> OLD index
                var oi: int = fi
                if not remap.is_empty():
                        oi = int(remap.get(fi, -1))
                if oi >= 0 and oi < old_rects.size():
                        _resample_painted(old_tex, old_rects[oi], fresh,
                                _uv_rects[fi])
                else:
                        var fc := face_color(fi)
                        if fc.a > 0.01:
                                fresh.fill_rect(_uv_rects[fi],
                                        Color(fc.r, fc.g, fc.b, 1.0))
        tex = fresh
        _touch()
        mark_uv_changed()


## Try to shelf-pack all faces at a given density; null when it overflows.
## `clamp_all` force-fits oversized islands (last resort).
func _try_pack_all(tpu: float, clamp_all := false):
        var rects: Array = []
        var px := 0
        var py := 0
        var row := 0
        for fi in nfaces():
                var bb: Rect2 = _uv_bb[fi]
                var w := ceili(bb.size.x * tpu) + 2
                var h := ceili(bb.size.y * tpu) + 2
                w = mini(w, _atlas)
                h = mini(h, _atlas)
                if clamp_all:
                        h = mini(h, _atlas - py if _atlas - py > 8 else 8)
                if px + w > _atlas:
                        px = 0
                        py += row
                        row = 0
                if py + h > _atlas:
                        return null
                rects.append(Rect2i(px, py, w, h))
                px += w
                row = maxi(row, h)
        _pack_x = px
        _pack_y = py
        _pack_row = row
        return rects


# ---------------------------------------------------- FILL UV SPACE ---
## Face order for the fill packer: tallest islands first (classic shelf
## packing - a shelf is as tall as its first item, so sorting wastes far
## less of the page than the face-order packer does). Ties keep face order.
func _fill_order() -> Array:
        var order: Array = []
        for fi in nfaces():
                order.append(fi)
        order.sort_custom(func(a: int, b: int) -> bool:
                var ba: Rect2 = _uv_bb[a]
                var bb: Rect2 = _uv_bb[b]
                if not is_equal_approx(ba.size.y, bb.size.y):
                        return ba.size.y > bb.size.y
                if not is_equal_approx(ba.size.x, bb.size.x):
                        return ba.size.x > bb.size.x
                return a < b)
        return order


## Shelf-pack every island, in `order`, at density `tpu` into the CURRENT
## page. Island sizes use exactly the formula of _pack_one / _try_pack_all.
## Returns the rect array (indexed by face) or null when it overflows; on
## success the shelf cursor is left behind the last island, so a face added
## later is still placed after the layout.
func _fill_try(tpu: float, order: Array):
        var rects: Array = []
        rects.resize(nfaces())
        var px := 0
        var py := 0
        var row := 0
        for fi in order:
                var bb: Rect2 = _uv_bb[fi]
                var w := mini(ceili(bb.size.x * tpu) + 2, _atlas)
                var h := mini(ceili(bb.size.y * tpu) + 2, _atlas)
                if px + w > _atlas:
                        px = 0
                        py += row
                        row = 0
                if py + h > _atlas:
                        return null
                rects[fi] = Rect2i(px, py, w, h)
                px += w
                row = maxi(row, h)
        _pack_x = px
        _pack_y = py
        _pack_row = row
        return rects


## The highest density (texels per local unit) at which _fill_try fits the
## CURRENT page, found by bisection; 0.0 when not even 4 texels per unit
## fit. Shelf packing is not strictly monotonic in the density (rounding),
## so the answer is verified, not just bracketed.
func _fill_best_tpu(order: Array) -> float:
        var hi := 4096.0
        for fi in nfaces():
                var bb: Rect2 = _uv_bb[fi]
                var m := maxf(bb.size.x, bb.size.y)
                if m > 1e-6:
                        # beyond this ONE island alone no longer fits
                        hi = minf(hi, float(_atlas - 2) / m)
        if nfaces() == 0:
                return TPU_START
        if _fill_try(hi, order) != null:
                return hi
        var lo := 4.0
        if _fill_try(lo, order) == null:
                return 0.0
        for _i in 24:
                var mid := (lo + hi) * 0.5
                if _fill_try(mid, order) != null:
                        lo = mid
                else:
                        hi = mid
        return lo


## Lay every island out at the highest density that fits the page. With
## `allow_grow` a page that cannot reach the minimum useful density
## (TPU_MIN_FIT) is doubled first, exactly like the normal repack does.
## Sets _uv_rects and _uv_tpu (and _atlas when it grew).
func _fill_layout(allow_grow := true) -> void:
        var order := _fill_order()
        var best := _fill_best_tpu(order)
        while allow_grow and best < TPU_MIN_FIT and _atlas < ATLAS_MAX:
                _atlas *= 2
                best = _fill_best_tpu(order)
        if best <= 0.0:
                # nothing fits even at the lowest density: last resort
                _uv_rects = _try_pack_all(4.0, true)
                _uv_tpu = 4.0
                return
        # the verified-fit pack also leaves the shelf cursor in place
        _uv_rects = _fill_try(best, order)
        _uv_tpu = best


## FILL UV SPACE, on demand: re-fit the existing layout to the page. Never
## lowers the density, never grows the page. Without hand-made UV edits the
## islands are re-packed (sorted, at the highest density that fits) and the
## paint is resampled into them; a layout with UV edits keeps its exact
## arrangement and is scaled up uniformly as far as the page allows, so no
## edit is lost. Returns true when anything changed.
func fit_uv_to_page() -> bool:
        if nfaces() == 0:
                return false
        ensure_uv()
        if uv_ofs.is_empty():
                var order := _fill_order()
                var best := _fill_best_tpu(order)
                if best <= _uv_tpu * 1.02:
                        return false
                var old_rects: Array = _uv_rects.duplicate()
                var old_tex := tex
                var rects = _fill_try(best, order)
                if rects == null:
                        return false
                _invalidate_gpu()
                _uv_rects = rects
                _uv_tpu = best
                _finish_relayout(old_rects, old_tex, {})
                return true
        # hand-edited UVs: uniform scale of the whole page content
        var ex := 1
        var ey := 1
        for fi in nfaces():
                var r: Rect2i = _uv_rects[fi]
                ex = maxi(ex, r.end.x)
                ey = maxi(ey, r.end.y)
                var sb := _samp_bbox(fi)
                if sb.size.x > 0 and sb.size.y > 0:
                        ex = maxi(ex, sb.end.x)
                        ey = maxi(ey, sb.end.y)
        var f := floorf(float(_atlas) / float(maxi(ex, ey)) * 1000.0) / 1000.0
        if f < 1.02:
                return false
        while f > 1.0:
                # rounding of the rect edges must not push anything past the
                # page: shrink the factor until every edge still fits
                var ok := true
                for fi in nfaces():
                        var r2: Rect2i = _uv_rects[fi]
                        if int(roundf(r2.end.x * f)) > _atlas \
                                        or int(roundf(r2.end.y * f)) > _atlas:
                                ok = false
                                break
                if ok:
                        break
                f -= 0.002
        if f < 1.02:
                return false
        if tex != null:
                var big := tex.duplicate()
                var nn := int(ceilf(float(_atlas) * f))
                big.resize(nn, nn, Image.INTERPOLATE_NEAREST)
                tex = big.get_region(Rect2i(0, 0, _atlas, _atlas))
                _touch()
        _uv_tpu *= f
        _rescale_rects_and_offsets(f)
        _pack_x = 0
        _pack_y = _atlas      # the page is full: later faces go through the
        _pack_row = 0         # normal "no room -> repack" path
        _invalidate_gpu()
        mark_uv_changed()
        return true


# ----------------------------------------------------------- DETACH ---
## Build a NEW shape out of the faces `fis` of this one (this shape is not
## touched). The part keeps the exact world position, rotation and scale, so
## it sits precisely where the faces were; its vertices are NOT shared with
## this shape; its origin is moved to its own center. It gets its OWN page:
## the same resolution and texel density as this shape (unless Fill UV Space
## lays it out denser), laid out from scratch, with the paint of every
## detached face copied across - also for faces whose UVs were hand-edited.
## Returns null when `fis` holds no valid face.
func extract_faces(fis: PackedInt32Array) -> PdPolyObj:
        ensure_uv()
        var keep := {}
        for fi in fis:
                if fi >= 0 and fi < nfaces():
                        keep[fi] = true
        var order: Array = keep.keys()
        order.sort()
        if order.is_empty():
                return null
        var part := PdPolyObj.new()
        part.obj_name = obj_name
        part.scale3 = scale3
        part.rotation_deg = rotation_deg
        part.shade_smooth = shade_smooth
        part.boolean_op = boolean_op
        part.is_visible = is_visible
        # geometry: only the vertices the faces use, re-indexed
        var remap := {}
        var nv := PackedVector3Array()
        var nf := []
        var nc := PackedColorArray()
        for fi in order:
                var loop := PackedInt32Array()
                for v in (faces[fi] as PackedInt32Array):
                        if not remap.has(v):
                                remap[v] = nv.size()
                                nv.append(verts[v])
                        loop.append(remap[v])
                nf.append(loop)
                nc.append(face_colors[fi] if fi < face_colors.size() \
                        else NO_COLOR)
        # colored edges that border a detached face follow it
        for fi in order:
                var src: PackedInt32Array = faces[fi]
                for k in src.size():
                        var a: int = src[k]
                        var b: int = src[(k + 1) % src.size()]
                        var ek := edge_key(a, b)
                        if edge_colors.has(ek):
                                part.edge_colors[edge_key(remap[a], remap[b])] \
                                        = edge_colors[ek]
        # origin at the part's own center - world positions stay identical
        var lo := nv[0]
        var hi := nv[0]
        for v in nv:
                lo = lo.min(v)
                hi = hi.max(v)
        var c := (lo + hi) * 0.5
        for i in nv.size():
                nv[i] -= c
        part.verts = nv
        part.faces = nf
        part.face_colors = nc
        part.position = position + _rot_basis * (scale3 * c)
        # its own UV page: same size and density as the source
        part._atlas = _atlas
        part._uv_tpu = _uv_tpu
        part.ensure_uv()
        if tex != null:
                part.ensure_tex()
                for k in order.size():
                        part._copy_face_paint(self, order[k], k)
                part._touch()
        return part


## Copy the paint face `sfi` of `src` shows into face `fi` of this shape
## (the same geometry in the same place, laid out on its own page).
func _copy_face_paint(src: PdPolyObj, sfi: int, fi: int) -> void:
        if src.tex == null or tex == null or fi >= _uv_rects.size() \
                        or sfi >= src._uv_rects.size():
                return
        var dr: Rect2i = _uv_rects[fi]
        if not src.uv_ofs.has(sfi):
                # plain projection: both islands are the same bbox-stretch
                # of the face, so rect -> rect is exact
                _resample_painted(src.tex, src._uv_rects[sfi], tex, dr)
                return
        # hand-edited UVs: the source samples somewhere else than its island,
        # so ask it what it shows at the world position of each of OUR texels
        var sw := src.tex.get_width()
        var sh := src.tex.get_height()
        for ty in dr.size.y:
                for tx in dr.size.x:
                        var tx_i := dr.position.x + tx
                        var ty_i := dr.position.y + ty
                        var w := texel_to_world(fi, float(tx_i) + 0.5,
                                float(ty_i) + 0.5)
                        var st := src.world_to_texel(sfi, w)
                        var sx := clampi(int(floorf(st.x)), 0, sw - 1)
                        var sy := clampi(int(floorf(st.y)), 0, sh - 1)
                        var sp := src.tex.get_pixel(sx, sy)
                        if sp.a > PAINTED_MIN:
                                tex.set_pixel(tx_i, ty_i, sp)


## Resample an island from its OLD rect into its NEW rect, but ONLY the
## texels that carry real painted content. Texels matching BLANK are
## skipped, so the freshly blank destination stays clean: re-deriving the
## UV layout (vertex stretch, merge, repack) must never drag unpainted
## texels around - only USER paint follows the islands.
func _resample_painted(src: Image, src_r: Rect2i, dst: Image,
                dst_r: Rect2i) -> void:
        var sw := maxi(1, src_r.size.x)
        var sh := maxi(1, src_r.size.y)
        for ty in dst_r.size.y:
                var v := (float(ty) + 0.5) / dst_r.size.y
                var sy := src_r.position.y + clampi(int(v * sh), 0, src_r.size.y - 1)
                for tx in dst_r.size.x:
                        var u := (float(tx) + 0.5) / dst_r.size.x
                        var sx := src_r.position.x + clampi(int(u * sw), 0,
                                src_r.size.x - 1)
                        var sp := src.get_pixel(sx, sy)
                        if sp.a <= PAINTED_MIN:
                                continue    # unpainted: never resampled
                        dst.set_pixel(dst_r.position.x + tx,
                                dst_r.position.y + ty, sp)


## Paint `col` (or BLANK when `erase`) into every texel of face fi's
## CURRENT SAMPLING polygon - the region the face actually renders with,
## wherever the user dragged its UVs. Every scanline's covered span is
## computed from the triangle edges (O(rows x triangles)) and painted with
## native fill_rect calls; the old per-texel barycentric hit tests scanned
## every texel of the island and froze large atlases. Returns the bounding
## rect of everything drawn (Rect2i() when nothing changed) so callers can
## _touch_rect exactly.
func _fill_sampling_poly(fi: int, col: Color, erase: bool) -> Rect2i:
        if tex == null or fi < 0 or fi >= nfaces():
                return Rect2i()
        var tr := face_triangulation(fi)
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        var iw := tex.get_width()
        var ih := tex.get_height()
        if samp.size() < 3 or tris.size() < 3:
                # degenerate face: fall back to the home rect
                if fi < _uv_rects.size():
                        var r0: Rect2i = (_uv_rects[fi] as Rect2i).intersection(
                                Rect2i(0, 0, iw, ih))
                        if r0.size.x > 0 and r0.size.y > 0:
                                tex.fill_rect(r0, BLANK if erase else col)
                                return r0
                return Rect2i()
        var x0f := samp[0].x
        var x1f := x0f
        var y0f := samp[0].y
        var y1f := y0f
        for p in samp:
                x0f = minf(x0f, p.x)
                x1f = maxf(x1f, p.x)
                y0f = minf(y0f, p.y)
                y1f = maxf(y1f, p.y)
        var px0 := maxi(0, int(floorf(x0f)))
        var px1 := mini(iw - 1, int(ceilf(x1f)))
        var py0 := maxi(0, int(floorf(y0f)))
        var py1 := mini(ih - 1, int(ceilf(y1f)))
        if px1 < px0 or py1 < py0:
                return Rect2i()
        var target := BLANK if erase else col
        var rows := _scan_intervals(tris, samp, py0, py1)
        var lo := Vector2i(1 << 29, 1 << 29)
        var hi := Vector2i(-(1 << 29), -(1 << 29))
        # vertical run batching: rows with the SAME single interval become
        # one fill_rect instead of one per scanline (axis-aligned islands
        # collapse to a handful of native calls)
        var run_a := -1
        var run_b := -1
        var run_y := -1
        var run_h := 0
        for r in rows.size():
                var ivs: PackedInt32Array = rows[r]
                var ty := py0 + r
                if ivs.size() == 2:
                        var a2: int = maxi(px0, ivs[0])
                        var b2: int = mini(px1, ivs[1])
                        if b2 >= a2 and a2 == run_a and b2 == run_b \
                                        and ty == run_y + run_h:
                                run_h += 1
                                lo = lo.min(Vector2i(a2, ty))
                                hi = hi.max(Vector2i(b2, ty))
                                continue
                        if run_h > 0:
                                tex.fill_rect(
                                        Rect2i(run_a, run_y, run_b - run_a + 1,
                                                run_h), target)
                        run_a = a2
                        run_b = b2
                        run_y = ty
                        run_h = 1 if b2 >= a2 else 0
                        if run_h > 0:
                                lo = lo.min(Vector2i(a2, ty))
                                hi = hi.max(Vector2i(b2, ty))
                        continue
                if run_h > 0:
                        tex.fill_rect(Rect2i(run_a, run_y, run_b - run_a + 1,
                                run_h), target)
                        run_h = 0
                for i in range(0, ivs.size() - 1, 2):
                        var a: int = maxi(px0, ivs[i])
                        var b: int = mini(px1, ivs[i + 1])
                        if b < a:
                                continue
                        tex.fill_rect(Rect2i(a, ty, b - a + 1, 1), target)
                        lo = lo.min(Vector2i(a, ty))
                        hi = hi.max(Vector2i(b, ty))
        if run_h > 0:
                tex.fill_rect(Rect2i(run_a, run_y, run_b - run_a + 1, run_h),
                        target)
        # TOUCHED pass: the scanline covers texels whose CENTER is inside
        # the sampling polygon, but the GPU samples every texel the polygon
        # TOUCHES - a fragment anywhere in an edge cell floors into it, even
        # when the cell center sits outside. On slanted island edges (the
        # sphere / cylinder packs) that mismatch left a one-texel transparent
        # wedge between neighbors: linear filtering blended it in as a dark
        # line on the model and no island owned it, so clicking Fill on the
        # line did nothing ("i can't fill the line"). The touched ring is
        # computed from the polygon's real overlap with each pixel ROW, so
        # degenerate corner rows (a polygon edge grazing the row) are
        # included, and ownership is still respected.
        var boxes := _owned_candidate_bboxes(fi, Rect2i(
                maxi(0, px0 - FILL_BLEED - 1), maxi(0, py0 - FILL_BLEED - 1),
                mini(iw, px1 + FILL_BLEED + 2) - maxi(0, px0 - FILL_BLEED - 1),
                mini(ih, py1 + FILL_BLEED + 2) - maxi(0, py0 - FILL_BLEED - 1)))
        var ymin := samp[0].y
        var ymax := samp[0].y
        for p in samp:
                ymin = minf(ymin, p.y)
                ymax = maxf(ymax, p.y)
        var ty0 := maxi(py0, int(floorf(ymin)))
        # floor(ymax): a polygon whose bottom edge sits EXACTLY on a texel
        # boundary (ymax integer - detached islands land there) still
        # touches that boundary row, and its degenerate cross-section must
        # fill the outline's own texels (the corner texel the GPU floors
        # into and the canvas outline sits on)
        var ty1 := mini(py1, int(floorf(ymax + 1e-9)))
        var nt := tris.size() / 3
        for ty in range(ty0, ty1 + 1):
                # the y range of the polygon's overlap with this row;
                # edges are linear, so the x extremes sit at the ends
                var ylo := maxf(ymin, float(ty))
                var yhi := minf(ymax, float(ty) + 1.0)
                if yhi < ylo:
                        continue
                var txa := 1 << 29
                var txb := -(1 << 29)
                var touched := false
                for t in nt:
                        var a: Vector2 = samp[tris[t * 3]]
                        var b: Vector2 = samp[tris[t * 3 + 1]]
                        var c: Vector2 = samp[tris[t * 3 + 2]]
                        var tmin: float = minf(a.y, minf(b.y, c.y))
                        var tmax: float = maxf(a.y, maxf(b.y, c.y))
                        var ov_lo := maxf(tmin, ylo)
                        var ov_hi := minf(tmax, yhi)
                        if ov_hi < ov_lo:
                                continue
                        var pp := [a, b, c]
                        for yy in [ov_lo, ov_hi]:
                                var xs := []
                                for e in 3:
                                        var p1: Vector2 = pp[e]
                                        var p2: Vector2 = pp[(e + 1) % 3]
                                        if absf(p1.y - p2.y) < 1e-12:
                                                if absf(p1.y - yy) < 1e-9:
                                                        xs.append(p1.x)
                                                        xs.append(p2.x)
                                                continue
                                        var tt: float = ((yy as float) - p1.y) \
                                                        / (p2.y - p1.y)
                                        if tt >= 0.0 and tt <= 1.0:
                                                xs.append(p1.x + (p2.x - p1.x) * tt)
                                if xs.size() < 2:
                                        continue
                                var xl: float = xs[0]
                                var xh: float = xs[0]
                                for x in xs:
                                        xl = minf(xl, x)
                                        xh = maxf(xh, x)
                                # touched range with a small slack: a corner
                                # resting EXACTLY on a texel boundary must
                                # also cover the neighbor cell the GPU's
                                # interpolated vertex (a few 1e-3 texels
                                # off through the barycentric sampler path)
                                # floors into
                                txa = mini(txa, int(ceilf(xl - 1.01)))
                                txb = maxi(txb, int(floorf(xh + 0.01)))
                                touched = true
                if not touched:
                        continue
                # one texel of slack per side: the SAMPLER path (uv_of_world
                # through the barycentric world_to_texel) and the FILL path
                # (corner_texel) can disagree by ~0.003 texel on a shared
                # vertex, so a polygon corner can floor into the texel just
                # OUTSIDE the bbox - the GPU still samples it and it must be
                # painted. Ownership checks keep neighbors intact.
                txa = maxi(txa, maxi(0, px0 - 1))
                txb = mini(txb, mini(iw - 1, px1 + 1))
                var own: PackedInt32Array = rows[ty - py0] \
                                if ty - py0 >= 0 and ty - py0 < rows.size() \
                                else PackedInt32Array()
                for tx in range(txa, txb + 1):
                        var interior := false
                        for i in range(0, own.size() - 1, 2):
                                if tx >= own[i] and tx <= own[i + 1]:
                                        interior = true
                                        break
                        if interior:
                                continue
                        var qp := Vector2i(tx, ty)
                        if _fill_blocked(fi, qp, boxes, erase):
                                continue
                        tex.set_pixel(tx, ty, target)
                        lo = lo.min(qp)
                        hi = hi.max(qp)
        # BLEED: push the fill a couple of texels past the sampling polygon
        # so linear filtering can never blend unpainted neighbors at the
        # face edges (the "gap at the edges" report). Only the thin border
        # strip is walked and bleeding never enters another face's island.
        var grown := Rect2i(px0 - FILL_BLEED, py0 - FILL_BLEED,
                (px1 - px0 + 1) + FILL_BLEED * 2,
                (py1 - py0 + 1) + FILL_BLEED * 2)
        var bled := _bleed_candidates(rows, py0,
                Rect2i(0, 0, iw, ih), FILL_BLEED)
        for q in bled:
                var qp: Vector2i = q
                if _fill_blocked(fi, qp, boxes, erase):
                        continue
                tex.set_pixel(qp.x, qp.y, target)
                lo = lo.min(qp)
                hi = hi.max(qp)
        if hi.x < lo.x:
                return Rect2i()
        return Rect2i(lo, hi - lo + Vector2i.ONE)


const FILL_BLEED := 2


## Scanline coverage of the mapped triangulation: for every image row in
## [ry0, ry1], the merged x-intervals of texels whose CENTER lies inside
## any triangle. Rows come back as Array[PackedInt32Array] holding
## [a0, b0, a1, b1, ...] texel index pairs (inclusive); empty arrays for
## uncovered rows. The same interval data drives the fills, the bleed
## ring and the replace tool.
static func _scan_intervals(tris: PackedInt32Array,
                samp: PackedVector2Array, ry0: int, ry1: int) -> Array:
        var rows := []
        if ry1 < ry0 or tris.size() < 3 or samp.size() < 3:
                return rows
        rows.resize(ry1 - ry0 + 1)
        var nt := tris.size() / 3
        var ax := PackedFloat32Array()
        var ay := PackedFloat32Array()
        var bx := PackedFloat32Array()
        var by := PackedFloat32Array()
        var cx := PackedFloat32Array()
        var cy := PackedFloat32Array()
        ax.resize(nt)
        ay.resize(nt)
        bx.resize(nt)
        by.resize(nt)
        cx.resize(nt)
        cy.resize(nt)
        for t in nt:
                var a: Vector2 = samp[tris[t * 3]]
                var b: Vector2 = samp[tris[t * 3 + 1]]
                var c: Vector2 = samp[tris[t * 3 + 2]]
                ax[t] = a.x
                ay[t] = a.y
                bx[t] = b.x
                by[t] = b.y
                cx[t] = c.x
                cy[t] = c.y
        for ty in range(ry0, ry1 + 1):
                var yc := float(ty) + 0.5
                var los := []
                var his := []
                for t in nt:
                        var tmin: float = minf(ay[t], minf(by[t], cy[t]))
                        var tmax: float = maxf(ay[t], maxf(by[t], cy[t]))
                        if yc < tmin or yc > tmax:
                                continue
                        # intersect the scanline with all three edges; a
                        # triangle's cross-section at any height is ONE
                        # interval between the outermost intersections
                        var xs := []
                        var p_x: float = ax[t]
                        var p_y: float = ay[t]
                        var q_x: float = bx[t]
                        var q_y: float = by[t]
                        for e in 3:
                                if e == 1:
                                        p_x = bx[t]
                                        p_y = by[t]
                                        q_x = cx[t]
                                        q_y = cy[t]
                                elif e == 2:
                                        p_x = cx[t]
                                        p_y = cy[t]
                                        q_x = ax[t]
                                        q_y = ay[t]
                                if absf(p_y - q_y) < 1e-12:
                                        if absf(p_y - yc) < 1e-9:
                                                xs.append(p_x)
                                                xs.append(q_x)
                                        continue
                                var tt := (yc - p_y) / (q_y - p_y)
                                if tt >= 0.0 and tt <= 1.0:
                                        xs.append(p_x + (q_x - p_x) * tt)
                        if xs.size() < 2:
                                continue
                        var xlo: float = xs[0]
                        var xhi: float = xs[0]
                        for x in xs:
                                xlo = minf(xlo, x)
                                xhi = maxf(xhi, x)
                        los.append(xlo)
                        his.append(xhi)
                if los.is_empty():
                        rows[ty - ry0] = PackedInt32Array()
                        continue
                # insertion sort by start - small N (a face contributes 1-4
                # triangles per scanline). A sort_custom lambda here would
                # allocate one Callable PER SCANLINE - thousands per fill -
                # and the GC ramped the per-face cost 10x mid-stroke.
                for i in range(1, los.size()):
                        var vl: float = los[i]
                        var vh: float = his[i]
                        var j := i - 1
                        while j >= 0 and los[j] > vl:
                                los[j + 1] = los[j]
                                his[j + 1] = his[j]
                                j -= 1
                        los[j + 1] = vl
                        his[j + 1] = vh
                # merge overlapping/adjacent intervals, texel centers
                # (x + 0.5) inside each
                var ivs := PackedInt32Array()
                var ca := int(ceilf(los[0] - 0.5))
                var cb := int(floorf(his[0] - 0.5))
                for k in range(1, los.size()):
                        var na := int(ceilf(los[k] - 0.5))
                        var nb := int(floorf(his[k] - 0.5))
                        if na <= cb + 1:
                                cb = maxi(cb, nb)
                        else:
                                ivs.append(ca)
                                ivs.append(cb)
                                ca = na
                                cb = nb
                ivs.append(ca)
                ivs.append(cb)
                rows[ty - ry0] = ivs
        return rows


## Texels within a Chebyshev `bleed` ring of the filled scanline spans
## (`rows` over [ry0, ry1]) - the thin border strip only, never the
## polygon interior. Returns {Vector2i: true}; ownership (other islands)
## is left to the caller. Interior texels are skipped with interval jumps,
## so the walk costs the border, not the area.
func _bleed_candidates(rows: Array, ry0: int, img: Rect2i,
                bleed: int) -> Dictionary:
        var out := {}
        if bleed <= 0 or rows.is_empty():
                return out
        for rr in range(-bleed, rows.size() + bleed):
                var ty := ry0 + rr
                if ty < img.position.y or ty >= img.end.y:
                        continue
                var own: PackedInt32Array = rows[rr] \
                        if rr >= 0 and rr < rows.size() else PackedInt32Array()
                # dilate every covered row within `bleed` horizontally by
                # (bleed - row distance): the exact BFS reach of the old
                # frontier expansion, computed from the spans directly
                for r2 in range(maxi(0, rr - bleed),
                                mini(rows.size() - 1, rr + bleed) + 1):
                        var ivs: PackedInt32Array = rows[r2]
                        if ivs.is_empty():
                                continue
                        var grow: int = bleed - absi(rr - r2)
                        for i in range(0, ivs.size() - 1, 2):
                                var s0: int = maxi(img.position.x,
                                        ivs[i] - grow)
                                var s1: int = mini(img.end.x - 1,
                                        ivs[i + 1] + grow)
                                # walk the span, jumping over the interior
                                var x := s0
                                for j in range(0, own.size() - 1, 2):
                                        var oa: int = own[j]
                                        var ob: int = own[j + 1]
                                        if ob < x or oa > s1:
                                                continue
                                        for xx in range(x, mini(s1, oa - 1) + 1):
                                                out[Vector2i(xx, ty)] = true
                                        x = maxi(x, ob + 1)
                                for xx in range(x, s1 + 1):
                                        out[Vector2i(xx, ty)] = true
        return out


## Faces whose sampling bbox intersects `bb` - the cheap candidate set for
## the per-texel "owned by another island" tests (replaces scanning every
## face of the object for every texel).
## Bulk fills (Fill Object and friends) ask for the neighbours of every face
## in turn. Between begin_bulk / end_bulk the island boxes are indexed in a
## coarse grid, so each lookup touches only nearby faces instead of all of
## them. The island layout must not change while a bulk scope is open.
func begin_bulk(face_count: int) -> void:
        _bulk_depth += 1
        if _bulk_depth == 1 and face_count >= 8:
                _build_candidate_grid()


func end_bulk() -> void:
        _bulk_depth = maxi(0, _bulk_depth - 1)
        if _bulk_depth == 0:
                _grid = {}


func _build_candidate_grid() -> void:
        _grid = {}
        ensure_uv()
        for f in nfaces():
                if f >= _uv_rects.size() or _uv_poly[f] == null:
                        continue
                var box := _samp_bbox(f).grow(1)
                for cy in range(box.position.y >> GRID_SHIFT, (box.end.y >> GRID_SHIFT) + 1):
                        for cx in range(box.position.x >> GRID_SHIFT, (box.end.x >> GRID_SHIFT) + 1):
                                var key := Vector2i(cx, cy)
                                var lst: PackedInt32Array = _grid.get(key, PackedInt32Array())
                                lst.append(f)
                                _grid[key] = lst


func _other_island_candidates(fi: int, bb: Rect2i) -> PackedInt32Array:
        if _bulk_depth > 0 and not _grid.is_empty():
                var seen := {}
                var ids := PackedInt32Array()
                for cy in range(bb.position.y >> GRID_SHIFT, (bb.end.y >> GRID_SHIFT) + 1):
                        for cx in range(bb.position.x >> GRID_SHIFT, (bb.end.x >> GRID_SHIFT) + 1):
                                var lst: PackedInt32Array = _grid.get(Vector2i(cx, cy), PackedInt32Array())
                                for f2 in lst:
                                        if f2 != fi and not seen.has(f2):
                                                seen[f2] = true
                                                ids.append(f2)
                ids.sort()
                var near := PackedInt32Array()
                for f2 in ids:
                        if _samp_bbox(f2).grow(1).intersects(bb):
                                near.append(f2)
                return near
        var out := PackedInt32Array()
        for f2 in nfaces():
                if f2 == fi or f2 >= _uv_rects.size() or _uv_poly[f2] == null:
                        continue
                if _samp_bbox(f2).grow(1).intersects(bb):
                        out.append(f2)
        return out


## Precomputed ownership candidates: [[face, grown sampling bbox], ...].
## Building this ONCE per fill turns the per-texel ownership test into a
## couple of int compares for most texels (calling _samp_bbox +
## island_contains per texel cost ~40us each and froze big fills).
func _owned_candidate_bboxes(fi: int, bb: Rect2i) -> Array:
        var out := []
        for f2 in _other_island_candidates(fi, bb):
                out.append([f2, _samp_bbox(f2).grow(1)])
        return out


## Does texel point `p` lie inside any OTHER face's sampling polygon?
## Used by the fill bleed so expansion stops at neighboring islands.
## `boxes` (from _owned_candidate_bboxes) makes the test nearly free for
## texels outside every neighbor bbox; without it a local candidate set
## is computed (fine for one-off calls).
func _texel_owned_by_other(fi: int, p: Vector2, boxes := [],
                eps := 1.0 / 256.0) -> bool:
        var use_boxes: Array = boxes
        if use_boxes.is_empty():
                use_boxes = _owned_candidate_bboxes(fi, Rect2i(
                        int(p.x) - 1, int(p.y) - 1, 3, 3))
        var pv := Vector2i(p)
        for entry in use_boxes:
                var sb: Rect2i = entry[1]
                if sb.size.x <= 0 or sb.size.y <= 0:
                        continue
                if not sb.has_point(pv):
                        continue
                if island_contains(entry[0], p, eps):
                        return true
        return false


## Should a fill of face `fi` leave texel `qp` alone? Texels inside another
## island's sampling polygon always stay. A blank texel that only sits within
## the tolerance margin of a neighbor (typically a shared island corner that
## both faces reject) is painted, so no unpainted hole is left where two
## islands meet.
func _fill_blocked(fi: int, qp: Vector2i, boxes: Array, erase: bool) -> bool:
        var p := Vector2(qp) + Vector2(0.5, 0.5)
        if not _texel_owned_by_other(fi, p, boxes):
                return false
        if _texel_owned_by_other(fi, p, boxes, 0.0):
                return true
        return not erase and tex.get_pixel(qp.x, qp.y).a >= PAINTED_MIN


## Is any texel within a Chebyshev radius of `p` inside the mapped
## polygon? (Cheap "near the island" test for replace/bleed margins.)
func _near_mapped(tris: PackedInt32Array, samp: PackedVector2Array,
                p: Vector2, rad: int) -> bool:
        for dy in range(-rad, rad + 1):
                for dx in range(-rad, rad + 1):
                        if _point_in_mapped(tris, samp,
                                        p + Vector2(dx, dy)):
                                return true
        return false


# ----------------------------------------------------- replace / pick ---
## REPLACE COLOR: every texel of `from_col` inside face fi's sampling
## polygon (plus the same bleed margin the fills use, never crossing into
## another island) becomes `to_col`. Clicking a blank (unpainted) texel
## replaces "the unpainted color" of the island. Undoable at
## the document level. Returns how many texels changed.
func island_replace_color(fi: int, from_col: Color, to_col: Color) -> int:
        if fi < 0 or fi >= nfaces():
                return 0
        ensure_tex()
        if tex == null:
                return 0
        ensure_uv()
        var tr := face_triangulation(fi)
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        if samp.size() < 3 or tris.size() < 3:
                return 0
        var sb := _samp_bbox(fi).grow(FILL_BLEED).intersection(Rect2i(
                0, 0, tex.get_width(), tex.get_height()))
        if sb.size.x <= 0 or sb.size.y <= 0:
                return 0
        # scanline intervals + thin bleed ring - the same data the fills
        # use, so a replace never scans the whole island per texel
        var rows := _scan_intervals(tris, samp, sb.position.y, sb.end.y - 1)
        var boxes := _owned_candidate_bboxes(fi, sb)
        var from_check := from_col.a < PAINTED_MIN
        var out := Color(to_col.r, to_col.g, to_col.b, 1.0)
        var changed := 0
        var lo := Vector2i(1 << 29, 1 << 29)
        var hi := Vector2i(-(1 << 29), -(1 << 29))
        for r in rows.size():
                var ty := sb.position.y + r
                var ivs: PackedInt32Array = rows[r]
                for i in range(0, ivs.size() - 1, 2):
                        for tx in range(maxi(sb.position.x, ivs[i]),
                                        mini(sb.end.x - 1, ivs[i + 1]) + 1):
                                var c := tex.get_pixel(tx, ty)
                                var hit := (from_check and c.a < PAINTED_MIN) \
                                        or c.is_equal_approx(from_col)
                                if not hit:
                                        continue
                                tex.set_pixel(tx, ty, out)
                                changed += 1
                                lo = lo.min(Vector2i(tx, ty))
                                hi = hi.max(Vector2i(tx, ty))
        # bleed margin only: near the polygon and owned by no other island
        var bled := _bleed_candidates(rows, sb.position.y,
                Rect2i(0, 0, tex.get_width(), tex.get_height()), FILL_BLEED)
        for q in bled:
                var qp: Vector2i = q
                if _texel_owned_by_other(fi, Vector2(qp) + Vector2(0.5, 0.5),
                                boxes):
                        continue
                var c2 := tex.get_pixel(qp.x, qp.y)
                var hit2 := (from_check and c2.a < PAINTED_MIN) \
                        or c2.is_equal_approx(from_col)
                if not hit2:
                        continue
                tex.set_pixel(qp.x, qp.y, out)
                changed += 1
                lo = lo.min(qp)
                hi = hi.max(qp)
        if changed > 0:
                _touch_rect(Rect2i(lo, hi - lo + Vector2i.ONE))
                _meta_from_island(fi, false)
        return changed


## Color of one atlas texel (alpha 0 = out of bounds / no atlas).
## With an EMPTY texture slot the picker reads the placeholder pattern -
## the color the user actually sees at that texel.
## REPLACE COLOR across the ENTIRE canvas: every texel of ALL faces whose
## color matches `from_col` becomes `to_col`. `tol` is 0..1 - 0 matches the
## exact color only, 1 matches everything; in between the RGBA byte distance
## decides. A blank `from_col` targets the unpainted texels (the same rule
## the island replace uses). One pass over the image BYTES - no per-pixel
## Color allocations - so even a 1024 atlas replaces in a few milliseconds.
## Returns how many texels changed.
func replace_color_everywhere(from_col: Color, to_col: Color,
                tol := 0.0) -> int:
        ensure_tex()
        if tex == null:
                return 0
        var w := tex.get_width()
        var h := tex.get_height()
        var data := tex.get_data()
        var fr := int(roundf(clampf(from_col.r, 0.0, 1.0) * 255.0))
        var fg := int(roundf(clampf(from_col.g, 0.0, 1.0) * 255.0))
        var fb := int(roundf(clampf(from_col.b, 0.0, 1.0) * 255.0))
        var blank_from: bool = from_col.a < PAINTED_MIN
        var out := Color(to_col.r, to_col.g, to_col.b, 1.0)
        var orr := int(roundf(clampf(out.r, 0.0, 1.0) * 255.0))
        var og := int(roundf(clampf(out.g, 0.0, 1.0) * 255.0))
        var ob := int(roundf(clampf(out.b, 0.0, 1.0) * 255.0))
        var thr := tol * 510.0
        var thr2 := thr * thr
        var changed := 0
        var lo_i := data.size()
        var hi_i := -1
        var i := 0
        while i < data.size():
                var hit := false
                if blank_from:
                        hit = data[i + 3] <= 1
                else:
                        var dr := data[i] - fr
                        var dg := data[i + 1] - fg
                        var db := data[i + 2] - fb
                        var da := data[i + 3] - int(roundf(
                                clampf(from_col.a, 0.0, 1.0) * 255.0))
                        hit = float(dr * dr + dg * dg + db * db + da * da) \
                                        <= thr2
                if hit and (data[i] != orr or data[i + 1] != og \
                                or data[i + 2] != ob or data[i + 3] != 255):
                        data[i] = orr
                        data[i + 1] = og
                        data[i + 2] = ob
                        data[i + 3] = 255
                        if i < lo_i:
                                lo_i = i
                        hi_i = i + 3
                        changed += 1
                i += 4
        if changed > 0:
                tex.set_data(w, h, false, Image.FORMAT_RGBA8, data)
                var first_row := (lo_i / 4) / w
                var last_row := (hi_i / 4) / w
                _touch_rect(Rect2i(0, first_row, w, last_row - first_row + 1))
        return changed


func texel_color_at(tx: int, ty: int) -> Color:
        if tex == null:
                if tx < 0 or ty < 0 or tx >= _atlas or ty >= _atlas:
                        return Color(0, 0, 0, 0)
                return checker_at(tx, ty)
        if tx < 0 or ty < 0 \
                        or tx >= tex.get_width() or ty >= tex.get_height():
                return Color(0, 0, 0, 0)
        return tex.get_pixel(tx, ty)


func _bake_face(fi: int, c: Color) -> void:
        if tex == null or fi < 0 or fi >= _uv_rects.size():
                return
        var drawn := _fill_sampling_poly(fi, Color(c.r, c.g, c.b, 1.0), false)
        if drawn.size.x > 0 and drawn.size.y > 0:
                _touch_rect(drawn)


## Restore face fi's island to BLANK (transparent - the checker and grid
## show again), following the face's CURRENT sampling polygon.
func _bake_face_blank(fi: int) -> void:
        if tex == null or fi < 0 or fi >= _uv_rects.size():
                return
        var drawn := _fill_sampling_poly(fi, BLANK, true)
        if drawn.size.x > 0 and drawn.size.y > 0:
                _touch_rect(drawn)


# ---------------------------------------------------- texel mapping ---
## Texel -> island-space 2D position (bbox stretch of the island rect).
func _texel_local2(fi: int, tx: float, ty: float) -> Vector2:
        var r: Rect2i = _uv_rects[fi]
        var bb: Rect2 = _uv_bb[fi]
        var u := (tx - r.position.x) / maxf(1.0, float(r.size.x))
        var v := (ty - r.position.y) / maxf(1.0, float(r.size.y))
        return bb.position + Vector2(u, v) * bb.size


## Island-space 2D -> world position through the face plane (the planar
## fallback used when no triangle owns the point).
func _planar_world_of_local2(fi: int, p2: Vector2) -> Vector3:
        var n: Vector3 = _uv_nrm[fi]
        var ax_u: int = _uv_axis_u[fi]
        var ax_v: int = _uv_axis_v[fi]
        var ax_n: int = _uv_axis_n[fi]
        var local := Vector3.ZERO
        local[ax_u] = p2.x
        local[ax_v] = p2.y
        var dn := n[ax_n]
        local[ax_n] = (_uv_plane_d[fi] - n[ax_u] * p2.x - n[ax_v] * p2.y) \
                / (dn if absf(dn) > 1e-6 else 1.0)
        return position + _rot_basis * (scale3 * local)


## Texel -> world position on the face surface. Barycentric against the
## face's SAMPLING triangles (the mapped triangulation): the exact inverse
## of the GPU's per-vertex interpolation, valid under UV offsets in both
## texture modes. Texels outside every sampling triangle fall back to the
## planar base projection.
func texel_to_world(fi: int, tx: float, ty: float) -> Vector3:
        ensure_uv()
        var p := Vector2(tx, ty)
        var tr := face_triangulation(fi)
        var pts: PackedVector3Array = tr["verts"]
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        if pts.size() >= 3 and tris.size() >= 3 and samp.size() == pts.size():
                for t in range(0, tris.size() - 2, 3):
                        var lam := PdGeo.bary2(samp[tris[t]], samp[tris[t + 1]],
                                samp[tris[t + 2]], p)
                        if PdGeo.bary_inside(lam, 1.0 / 1024.0):
                                return pts[tris[t]] * lam.x \
                                        + pts[tris[t + 1]] * lam.y \
                                        + pts[tris[t + 2]] * lam.z
        var p2 := _texel_local2(fi, tx, ty)
        return _planar_world_of_local2(fi, p2)


## Local point -> island-space 2D (plain axis projection).
func _local2_of_local(fi: int, local: Vector3) -> Vector2:
        return Vector2(local[_uv_axis_u[fi]], local[_uv_axis_v[fi]])


## World point (expected on the face plane) -> float texel coords within
## face fi's island. Computed barycentrically against the PLAIN projected
## triangulation (affine-invariant, = the 3D position's true triangle
## weights), then applied to the SAMPLING texel positions (base + per-
## corner UV offsets) - so the answer is the texel that RENDERS at the
## world point under the current UV mapping.
func world_to_texel(fi: int, w: Vector3) -> Vector2:
        ensure_uv()
        var tr := face_triangulation(fi)
        var pts: PackedVector3Array = tr["verts"]
        var base2: PackedVector2Array = tr["base2"]
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        if pts.size() >= 3 and tris.size() >= 3 and samp.size() == pts.size() \
                        and base2.size() == pts.size():
                # project w onto the face plane in local space
                var lp := local_of(w)
                var n: Vector3 = _uv_nrm[fi]
                lp -= n * (n.dot(lp) - _uv_plane_d[fi])
                var p2 := _local2_of_local(fi, lp)
                for t in range(0, tris.size() - 2, 3):
                        var lam := PdGeo.bary2(base2[tris[t]],
                                base2[tris[t + 1]], base2[tris[t + 2]], p2)
                        if PdGeo.bary_inside(lam):
                                return samp[tris[t]] * lam.x \
                                        + samp[tris[t + 1]] * lam.y \
                                        + samp[tris[t + 2]] * lam.z
        return local_to_texel(fi, local_of(w))


## Island-space 2D -> float texel coords.
func _texel_of_local2(fi: int, p2: Vector2) -> Vector2:
        var bb: Rect2 = _uv_bb[fi]
        var r: Rect2i = _uv_rects[fi]
        var u := (p2.x - bb.position.x) / maxf(bb.size.x, 1e-6)
        var v := (p2.y - bb.position.y) / maxf(bb.size.y, 1e-6)
        return Vector2(r.position.x + u * r.size.x, r.position.y + v * r.size.y)


## Local point -> float texel coords within face fi's island (planar
## bbox-stretch path; also the world_to_texel fallback).
func local_to_texel(fi: int, local: Vector3) -> Vector2:
        return _texel_of_local2(fi, _local2_of_local(fi, local))


## Normalized [0,1] UV for a world point on face fi (for mesh building and
## the textured 2D faces). Godot ImageTextures put image row 0 at V=0, so
## the texel Y maps DIRECTLY to V - no flip.
## PIXEL-PERFECT mapping: `world_to_texel` works in corner space (integer
## values are texel BOUNDARIES, exactly what the texture canvas outlines),
## so the normalized UV must be t / s with NO half-texel shift. Texel k then
## renders on the face across exactly [ k/s, (k+1)/s ) - the mesh shows the
## same texel region the canvas draws, 1:1. The old "+0.5 texel center"
## offset shifted every face by half a texel, cut off the last texel
## row/column and bled the neighbor island in at the edges.
func uv_of_world(fi: int, w: Vector3) -> Vector2:
        var t := world_to_texel(fi, w)
        # _atlas (not tex.get_width()): the empty texture slot has no
        # Image, but UV mapping must stay well-defined for the placeholder
        var s := float(_atlas)
        return Vector2(t.x / s, t.y / s)


# -------------------------------------------------------- paint ops ---
## Brush stamp: paint every texel of the object whose world position lies
## within `radius` of `point`. There is deliberately NO polygon-containment
## test (unless a face lock is active): texels between the face polygon and
## its island boundary still RENDER inside the face, so skipping them would
## leave an unpainted sliver along every face edge. The radius test on the
## exact world position keeps the stamp local. Erasing restores the
## checkerboard.
## Stamp strength and airbrush falloff (shared by the Brush AND the
## Eraser tool):
##   `opacity` 0..1  - per-texel alpha blend toward the target color.
##   `smooth`  0..1  - airbrush edge falloff (0 = hard circle, 1 = soft).
##   `lock_fi` >= 0  - FACE LOCK: only texels of that face are touched (its
##                     sampling polygon + the fill bleed ring, never another
##                     face's texels).
## Returns the number of faces that received new texels.
func brush_stamp(point: Vector3, radius: float, color: Color, erase: bool,
                opacity := 1.0, smooth := 0.0, lock_fi := -1) -> int:
        if nfaces() == 0:
                return 0
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null:
                return 0
        ensure_uv()
        var r := maxf(0.01, radius)
        var paint := Color(color.r, color.g, color.b, 1.0)
        var touched := {}
        var scan: Array = range(nfaces())
        if lock_fi >= 0:
                if lock_fi >= nfaces():
                        return 0
                scan = [lock_fi]
        for fi in scan:
                var pts := face_pts_w(fi)
                if pts.size() < 3:
                        continue
                var ab := AABB(pts[0], Vector3.ZERO)
                for p in pts:
                        ab = ab.expand(p)
                var near := point.clamp(ab.position, ab.end)
                if near.distance_to(point) > r:
                        continue
                # Scan the face's SAMPLING bbox (island rect + the user's UV
                # offsets), NOT the home rect: after a UV drag the face
                # renders from the moved island, so the stamp must reach
                # texels the face actually samples. Clamped to the image.
                var rect := _samp_bbox(fi).intersection(Rect2i(
                        0, 0, tex.get_width(), tex.get_height()))
                if rect.size.x <= 0 or rect.size.y <= 0:
                        continue
                # tight texel window around the stamp. The island is a
                # projection of LOCAL space, so a world radius r becomes a
                # local radius r/|scale| on each kept axis; multiply by the
                # texel density to get the pad in texels (scale-correct).
                var c := world_to_texel(fi, point)
                var su := absf(scale3[_uv_axis_u[fi]])
                var sv := absf(scale3[_uv_axis_v[fi]])
                su = 1.0 if su < 1e-6 else su
                sv = 1.0 if sv < 1e-6 else sv
                var pad := ceilf(maxf(r / su, r / sv) * _uv_tpu) + 2.0
                var x0 := maxi(rect.position.x, int(c.x - pad))
                var x1 := mini(rect.end.x - 1, int(c.x + pad))
                var y0 := maxi(rect.position.y, int(c.y - pad))
                var y1 := mini(rect.end.y - 1, int(c.y + pad))
                var tr := {} if lock_fi < 0 else face_triangulation(fi)
                # face-lock neighbor boxes: computed once per stamp, not
                # once per texel
                var owned_boxes := []
                if lock_fi >= 0:
                        owned_boxes = _owned_candidate_bboxes(fi, Rect2i(
                                x0 - FILL_BLEED - 1, y0 - FILL_BLEED - 1,
                                (x1 - x0 + 1) + FILL_BLEED * 2 + 2,
                                (y1 - y0 + 1) + FILL_BLEED * 2 + 2))
                var painted := false
                for ty in range(y0, y1 + 1):
                        for tx in range(x0, x1 + 1):
                                var wp := texel_to_world(fi, float(tx) + 0.5, float(ty) + 0.5)
                                var d := wp.distance_to(point)
                                if d > r:
                                        continue
                                if lock_fi >= 0 and not _locked_face_accepts(fi, tr,
                                                Vector2(tx + 0.5, ty + 0.5),
                                                owned_boxes):
                                        continue
                                var fall := _stamp_falloff(d / r, smooth)
                                var target := BLANK if erase else paint
                                var a := opacity * fall
                                if a >= 0.999:
                                        var solid := target
                                        if tex.get_pixel(tx, ty).is_equal_approx(solid):
                                                continue
                                        tex.set_pixel(tx, ty, solid)
                                elif _blend_texel(tx, ty, target, a):
                                        pass
                                else:
                                        continue
                                painted = true
                if painted:
                        touched[fi] = true
        if not touched.is_empty():
                # stamps stay local: recomposite only the scanned windows,
                # never the whole atlas (a full _touch() here re-blitted the
                # entire checker+page composite on EVERY stamp of a stroke)
                for fi in touched:
                        _touch_rect(_samp_bbox(fi).grow(2))
                        _meta_from_island(fi, erase)
        return touched.size()


## Airbrush falloff for the stamp edge: t = distance / radius (0..1).
## smooth = 0 keeps the classic hard circle; larger values ease the alpha
## from 1 at `inner` down to 0 at the rim (1 = fully smooth airbrush).
static func _stamp_falloff(t: float, smooth: float) -> float:
        if smooth <= 0.001 or t <= 0.0:
                return 1.0
        var inner := 1.0 - smooth
        if t <= inner:
                return 1.0
        if t >= 1.0:
                return 0.0
        var k := (t - inner) / maxf(0.0001, 1.0 - inner)
        return 1.0 - (k * k * (3.0 - 2.0 * k))


## Alpha-blend one atlas texel toward `target` by factor `a` (0..1).
## Proper source-over compositing so soft brush edges stay the paint color
## over TRANSPARENT texels (no dark fringe from lerping RGB toward black):
## paint builds coverage up, erase attenuates coverage down.
## Returns true when the texel actually changed.
func _blend_texel(tx: int, ty: int, target: Color, a: float) -> bool:
        if a <= 0.002:
                return false
        if tex == null or tx < 0 or ty < 0 \
                        or tx >= tex.get_width() or ty >= tex.get_height():
                return false
        var cur := tex.get_pixel(tx, ty)
        var out: Color
        if target.a < 0.004:
                # ERASE: attenuate the existing coverage, keep its color
                out = Color(cur.r, cur.g, cur.b, cur.a * (1.0 - a))
        else:
                var sa := clampf(a, 0.0, 1.0)
                var oa := sa + cur.a * (1.0 - sa)
                if oa <= 0.0001:
                        out = BLANK
                else:
                        var w := cur.a * (1.0 - sa) / oa
                        out = Color(
                                target.r * sa / oa + cur.r * w,
                                target.g * sa / oa + cur.g * w,
                                target.b * sa / oa + cur.b * w, oa)
        if out.is_equal_approx(cur):
                return false
        tex.set_pixel(tx, ty, out)
        return true


## FACE-LOCK containment: a texel belongs to the locked stroke
## when it lies inside the locked face's SAMPLING polygon, or within the
## same FILL_BLEED ring the fills use - so the face's own edges get fully
## covered - and it must never lie inside ANOTHER face's sampling polygon
## (no leak onto neighboring faces or unrelated canvas).
func _locked_face_accepts(fi: int, tr: Dictionary, p: Vector2,
                boxes := []) -> bool:
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr.get("tris", PackedInt32Array())
        if samp.size() < 3 or tris.size() < 3:
                return false
        if _point_in_mapped(tris, samp, p):
                return true
        if _near_mapped(tris, samp, p, FILL_BLEED) \
                        and not _texel_owned_by_other(fi, p, boxes):
                return true
        return false


## Pixel-art stamp: paint every texel whose world position falls into the
## same `cell_size` world-space cell as `point`. Like the brush there is
## no polygon-containment test, so pixel cells reach the face edges too.
## Chunky, grid-aligned, consistent across faces and viewports. Only a
## tight texel window around the cell's projected bounds is scanned, so
## big meshes stay fast. Erasing restores the checkerboard.
func pixel_stamp(point: Vector3, cell_size: float, color: Color, erase: bool) -> int:
        if nfaces() == 0:
                return 0
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null:
                return 0
        ensure_uv()
        var ps := maxf(0.01, cell_size)
        var cell := Vector3i((point / ps).floor())
        var cell_min := Vector3(cell) * ps
        var cell_ab := AABB(cell_min - Vector3.ONE * 1e-4, Vector3.ONE * ps + Vector3.ONE * 2e-4)
        var paint := Color(color.r, color.g, color.b, 1.0)
        var touched := {}
        for fi in nfaces():
                var pts := face_pts_w(fi)
                if pts.size() < 3:
                        continue
                var ab := AABB(pts[0], Vector3.ZERO)
                for p in pts:
                        ab = ab.expand(p)
                if not ab.intersects(cell_ab):
                        continue
                # sampling bbox (follows UV offsets), clamped to the image
                var rect := _samp_bbox(fi).intersection(Rect2i(
                        0, 0, tex.get_width(), tex.get_height()))
                if rect.size.x <= 0 or rect.size.y <= 0:
                        continue
                # scan only the texels whose world position can fall inside
                # the cell: project the cell's world AABB corners onto the
                # island and take their bounding window.
                var minx := INF
                var miny := INF
                var maxx := -INF
                var maxy := -INF
                for ci in 8:
                        var corner := Vector3(
                                cell_min.x + ps * float((ci & 1) != 0),
                                cell_min.y + ps * float((ci & 2) != 0),
                                cell_min.z + ps * float((ci & 4) != 0))
                        var t := world_to_texel(fi, corner)
                        minx = minf(minx, t.x)
                        miny = minf(miny, t.y)
                        maxx = maxf(maxx, t.x)
                        maxy = maxf(maxy, t.y)
                var x0 := maxi(rect.position.x, int(minx) - 1)
                var x1 := mini(rect.end.x - 1, int(maxx) + 1)
                var y0 := maxi(rect.position.y, int(miny) - 1)
                var y1 := mini(rect.end.y - 1, int(maxy) + 1)
                var painted := false
                for ty in range(y0, y1 + 1):
                        for tx in range(x0, x1 + 1):
                                var wp := texel_to_world(fi, float(tx) + 0.5, float(ty) + 0.5)
                                var c := Vector3i((wp / ps).floor())
                                if c != cell:
                                        continue
                                var target := BLANK if erase else paint
                                var cur := tex.get_pixel(tx, ty)
                                if cur.is_equal_approx(target):
                                        continue
                                tex.set_pixel(tx, ty, target)
                                painted = true
                if painted:
                        touched[fi] = true
        if not touched.is_empty():
                for fi in touched:
                        _touch_rect(_samp_bbox(fi).grow(2))
                        _meta_from_island(fi, erase)
        return touched.size()


## Approximate the island's average color into face_colors so per-face
## metadata (Fill-tool matching, the FACE-mode color editor) stays aware
## of texel painting. Rendering does not consume this - both viewports draw
## the real texels - but the fill tools still match on it. An island that
## is entirely default checkerboard counts as unpainted. Samples the
## face's SAMPLING bbox so the metadata follows moved UVs.
func _meta_from_island(fi: int, _erase: bool) -> void:
        if tex == null or fi >= _uv_rects.size():
                return
        var r := _samp_bbox(fi).intersection(Rect2i(
                0, 0, tex.get_width(), tex.get_height()))
        if r.size.x <= 0 or r.size.y <= 0:
                r = _uv_rects[fi]
        var cr := 0.0
        var cg := 0.0
        var cb := 0.0
        var n := 0
        # adaptive stride: huge islands no longer issue tens of thousands
        # of get_pixel calls per stamp - the average over ~2k samples is
        # just as good for the fill-matching metadata
        var step := 2
        while (r.size.x / step) * (r.size.y / step) > 2048:
                step += 1
        for ty in range(r.position.y, r.end.y, step):
                for tx in range(r.position.x, r.end.x, step):
                        var c := tex.get_pixel(tx, ty)
                        if c.a <= PAINTED_MIN:
                                continue    # unpainted texel: no color to read
                        cr += c.r
                        cg += c.g
                        cb += c.b
                        n += 1
        if n == 0:
                while face_colors.size() <= fi:
                        face_colors.append(NO_COLOR)
                face_colors[fi] = NO_COLOR
                return
        while face_colors.size() <= fi:
                face_colors.append(NO_COLOR)
        face_colors[fi] = Color(cr / n, cg / n, cb / n, 1.0)


# ---------------------------------------------------- canvas paint ---
## Islands whose rect intersects `aabb` (the candidate set for canvas
## stamp metadata updates).
func _islands_in(aabb: Rect2i) -> PackedInt32Array:
        var out := PackedInt32Array()
        for fi in _uv_rects.size():
                if _uv_rects[fi].intersects(aabb):
                        out.append(fi)
        return out


## Canvas Brush: paint a round stamp directly in ATLAS texel space (the
## 2D texture canvas). `center` and `radius_px` are in texels. Painting is
## pure image-space - every texel within the radius is set - and the
## metadata of every intersecting island is refreshed afterwards.
## `opacity` / `smooth` (shared with the Eraser tool) and
## `lock_fi` (FACE LOCK - only texels of that face's sampling polygon plus
## the fill bleed ring, never another island's texels).
## Returns how many islands were touched.
func canvas_brush(center: Vector2, radius_px: float, color: Color, erase: bool,
                opacity := 1.0, smooth := 0.0, lock_fi := -1) -> int:
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null or radius_px < 0.5:
                return 0
        var paint := Color(color.r, color.g, color.b, 1.0)
        var x0 := maxi(0, int(center.x - radius_px) - 1)
        var x1 := mini(tex.get_width() - 1, int(center.x + radius_px) + 1)
        var y0 := maxi(0, int(center.y - radius_px) - 1)
        var y1 := mini(tex.get_height() - 1, int(center.y + radius_px) + 1)
        var tr := {}
        if lock_fi >= 0:
                if lock_fi >= nfaces():
                        return 0
                tr = face_triangulation(lock_fi)
                # clip the scan window to the locked island (+ bleed ring)
                var sb := _samp_bbox(lock_fi).grow(FILL_BLEED + 1).intersection(
                        Rect2i(0, 0, tex.get_width(), tex.get_height()))
                if sb.size.x <= 0 or sb.size.y <= 0:
                        return 0
                x0 = maxi(x0, sb.position.x)
                x1 = mini(x1, sb.end.x - 1)
                y0 = maxi(y0, sb.position.y)
                y1 = mini(y1, sb.end.y - 1)
        if x1 < x0 or y1 < y0:
                return 0
        var cands := _islands_in(Rect2i(x0, y0, x1 - x0 + 1, y1 - y0 + 1)) \
                if lock_fi < 0 else PackedInt32Array([lock_fi])
        # face-lock neighbor boxes: computed once per stamp
        var owned_boxes := []
        if lock_fi >= 0:
                owned_boxes = _owned_candidate_bboxes(lock_fi, Rect2i(
                        x0 - 1, y0 - 1, x1 - x0 + 3, y1 - y0 + 3))
        var changed := false
        for ty in range(y0, y1 + 1):
                for tx in range(x0, x1 + 1):
                        var d := Vector2(tx + 0.5, ty + 0.5).distance_to(center)
                        if d > radius_px:
                                continue
                        if lock_fi >= 0 and not _locked_face_accepts(lock_fi, tr,
                                        Vector2(tx + 0.5, ty + 0.5), owned_boxes):
                                continue
                        var target := BLANK if erase else paint
                        var a := opacity * _stamp_falloff(d / radius_px, smooth)
                        if a >= 0.999:
                                if tex.get_pixel(tx, ty).is_equal_approx(target):
                                        continue
                                tex.set_pixel(tx, ty, target)
                                changed = true
                        elif _blend_texel(tx, ty, target, a):
                                changed = true
        if changed:
                _touch_rect(Rect2i(x0, y0, x1 - x0 + 1, y1 - y0 + 1))
                for fi in cands:
                        _meta_from_island(fi, erase)
                return cands.size()
        return 0


## Set one texel of the atlas (bounds-clipped). Returns true when the
## pixel actually changed.
func _set_texel(tx: int, ty: int, color: Color, erase: bool) -> bool:
        if tex == null or tx < 0 or ty < 0 \
                        or tx >= tex.get_width() or ty >= tex.get_height():
                return false
        var target := BLANK if erase else color
        if tex.get_pixel(tx, ty).is_equal_approx(target):
                return false
        tex.set_pixel(tx, ty, target)
        return true


## Pixel-art stamp, CANVAS side: paint an N x N texel block aligned to the
## atlas texel grid (top-left `tl`). Pure image-space like the canvas
## brush; refreshes the metadata of every intersecting island. Returns the
## number of texels that changed.
func pixel_block_texels(tl: Vector2i, n: int, color: Color, erase: bool) -> int:
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null or n < 1:
                return 0
        var changed := 0
        for ty in range(tl.y, tl.y + n):
                for tx in range(tl.x, tl.x + n):
                        if _set_texel(tx, ty, color, erase):
                                changed += 1
        if changed > 0:
                _touch_rect(Rect2i(tl, Vector2i(n, n)))
                for fi in _islands_in(Rect2i(tl, Vector2i(n, n))):
                        _meta_from_island(fi, erase)
        return changed


## Pixel-art stamp, 3D side: paint the N x N texel block whose top-left
## covers `texel` (a float texel position from the ray hit), restricted to
## the hit face's SAMPLING polygon plus the same edge ring the fills paint
## (ownership keeps neighboring islands safe) - so a stray unpainted edge
## texel is ALWAYS reachable with the pixel tool, never a dead zone.
## Returns the number of texels that changed.
func pixel_face_block(fi: int, texel: Vector2, n: int,
                color: Color, erase: bool) -> int:
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null or fi < 0 or fi >= nfaces() or n < 1:
                return 0
        var tr := face_triangulation(fi)
        var samp: PackedVector2Array = tr.get("samp2", PackedVector2Array())
        var tris: PackedInt32Array = tr["tris"]
        if samp.size() < 3 or tris.size() < 3:
                return 0
        var tl := Vector2i(int(floorf(texel.x - (n - 1) * 0.5)),
                int(floorf(texel.y - (n - 1) * 0.5)))
        var own_boxes := _owned_candidate_bboxes(fi, Rect2i(
                tl.x - FILL_BLEED - 1, tl.y - FILL_BLEED - 1,
                n + FILL_BLEED * 2 + 2, n + FILL_BLEED * 2 + 2))
        var changed := 0
        for ty in range(tl.y, tl.y + n):
                for tx in range(tl.x, tl.x + n):
                        if not _locked_face_accepts(fi, tr,
                                        Vector2(tx + 0.5, ty + 0.5), own_boxes):
                                continue
                        if _set_texel(tx, ty, color, erase):
                                changed += 1
        if changed > 0:
                _touch_rect(Rect2i(tl, Vector2i(n, n)))
                _meta_from_island(fi, erase)
        return changed


## Bresenham line of pixel blocks between two texel positions (same face
## semantics as pixel_face_block) - keeps fast 3D pixel strokes gap-free.
## `prev_valid == false` stamps only the `to` block. Returns texels changed.
func pixel_face_line(fi: int, from_t: Vector2, to_t: Vector2,
                prev_valid: bool, n: int, color: Color, erase: bool) -> int:
        if not prev_valid:
                return pixel_face_block(fi, to_t, n, color, erase)
        var x0 := int(floorf(from_t.x))
        var y0 := int(floorf(from_t.y))
        var x1 := int(floorf(to_t.x))
        var y1 := int(floorf(to_t.y))
        var dx := absi(x1 - x0)
        var dy := -absi(y1 - y0)
        var sx := 1 if x0 < x1 else -1
        var sy := 1 if y0 < y1 else -1
        var err := dx + dy
        var changed := 0
        while true:
                changed += pixel_face_block(fi, Vector2(x0, y0), n,
                        color, erase)
                if x0 == x1 and y0 == y1:
                        break
                var e2 := 2 * err
                if e2 >= dy:
                        err += dy
                        x0 += sx
                if e2 <= dx:
                        err += dx
                        y0 += sy
        return changed


## Canvas Fill: repaint ONE island edge to edge - solid color, or the
## checkerboard when erasing. Fills the face's CURRENT sampling polygon,
## so a moved island is repainted where it actually renders.
func canvas_fill(fi: int, color: Color, erase: bool) -> bool:
        if fi < 0 or fi >= _uv_rects.size():
                return false
        if erase:
                if tex == null:
                        return false    # nothing painted yet: nothing to clear
                while face_colors.size() <= fi:
                        face_colors.append(NO_COLOR)
                face_colors[fi] = NO_COLOR
                var drawn := _fill_sampling_poly(fi, BLANK, true)
                if drawn.size.x > 0 and drawn.size.y > 0:
                        _touch_rect(drawn)
        else:
                ensure_tex()
                if tex == null:
                        return false
                set_face_color(fi, color)
        return true


## Canvas Fill Object: repaint every island of the object at once.
func canvas_fill_all(color: Color, erase: bool) -> void:
        if not erase:
                ensure_tex()
        begin_bulk(nfaces())
        for fi in nfaces():
                canvas_fill(fi, color, erase)
        end_bulk()


## Canvas Pixel: paint one grid-aligned cell of `cell_px` texels (the
## cell the canvas point falls into). Erasing restores blank.
func canvas_pixel(center: Vector2, cell_px: float, color: Color, erase: bool) -> int:
        if erase:
                if tex == null:
                        return 0    # nothing painted yet: nothing to erase
        else:
                ensure_tex()
        if tex == null or cell_px < 1.0:
                return 0
        var c := (center / cell_px).floor()
        var r := Rect2i(int(c.x * cell_px), int(c.y * cell_px),
                int(ceilf(cell_px)), int(ceilf(cell_px)))
        r.position = r.position.max(Vector2i.ZERO)
        r.size = r.size.min(tex.get_size() - r.position)
        if r.size.x <= 0 or r.size.y <= 0:
                return 0
        var paint := Color(color.r, color.g, color.b, 1.0)
        var cands := _islands_in(r)
        var changed := false
        for ty in range(r.position.y, r.end.y):
                for tx in range(r.position.x, r.end.x):
                        var target := BLANK if erase else paint
                        if tex.get_pixel(tx, ty).is_equal_approx(target):
                                continue
                        tex.set_pixel(tx, ty, target)
                        changed = true
        if changed:
                _touch_rect(r)
                for fi in cands:
                        _meta_from_island(fi, erase)
                return cands.size()
        return 0


## Clear ALL paint of this object: the canvas is discarded and the object
## goes back to the EMPTY texture slot (the checkerboard placeholder
## returns in the viewports).
func canvas_clear_all() -> void:
        tex = null
        _invalidate_gpu()
        _tex_serial_valid = false
        for fi in nfaces():
                clear_face_color(fi)
        face_colors = PackedColorArray()
        edge_colors = {}


# ------------------------------------------------------- resolution ---
## Change the atlas resolution to n x n texels. The image is resampled
## (nearest), and the island rects, texel density and ALL UV offsets are
## scaled by the same factor, so the mapping - and every existing paint
## stroke - stays exactly where it was. Undo is handled by the
## document (a snapshot carries the old image, rects and offsets).
func set_atlas_size(n: int) -> void:
        n = clampi(n, 16, ATLAS_MAX)
        ensure_uv()
        if n == _atlas:
                return
        var f := float(n) / float(_atlas)
        if tex == null:
                # empty slot: no canvas to resample - just rescale the
                # geometry of the mapping and refresh the placeholder
                _atlas = n
                _uv_tpu *= f
                _rescale_rects_and_offsets(f)
                _invalidate_gpu()       # placeholder renders at the new size
                mark_uv_changed()
                return
        var resized := tex.duplicate()
        resized.resize(n, n, Image.INTERPOLATE_NEAREST)
        tex = resized
        _touch()
        _atlas = n
        _uv_tpu *= f
        _rescale_rects_and_offsets(f)
        _invalidate_gpu()        # image size changed: force GPU recreate
        mark_uv_changed()        # cached triangulations hold OLD texel
                                 # positions - without this the texture
                                 # canvas keeps hit-testing (and previewing)
                                 # against stale island geometry, so UV
                                 # drags after a resolution change silently
                                 # fail and fall back to box-select


## Shared rescale of island rects + per-corner UV offsets by `f`
## (resolution change). Offsets get NEW arrays: packed arrays are
## reference-passed, so mutating in place would also rewrite the arrays
## inside undo snapshots taken before the resize.
## The rects round their SHARED EDGES, not their sizes: pos' and end' are
## rounded independently and the size re-derived from them. Shelf-packed
## neighbors share their touching edge (A.end == B.position), so both
## round the SAME value and can never overlap - rounding pos and size
## separately could disagree by one texel (round-half cases) and make
## islands overlap on the canvas after a custom-resolution change.
func _rescale_rects_and_offsets(f: float) -> void:
        for fi in _uv_rects.size():
                var r: Rect2i = _uv_rects[fi]
                var np := Vector2i(
                        int(roundf(r.position.x * f)),
                        int(roundf(r.position.y * f)))
                var ne := Vector2i(
                        int(roundf((r.position.x + r.size.x) * f)),
                        int(roundf((r.position.y + r.size.y) * f)))
                _uv_rects[fi] = Rect2i(np,
                        Vector2i(maxi(1, ne.x - np.x), maxi(1, ne.y - np.y)))
        for fi in uv_ofs:
                var arr: PackedVector2Array = uv_ofs[fi]
                var fresh := PackedVector2Array()
                fresh.resize(arr.size())
                for k in arr.size():
                        fresh[k] = arr[k] * f
                uv_ofs[fi] = fresh


## Record an order-preserving face-list shrink (`keep[fi] == true` faces
## survive in order) so the next flush resamples paint from the right old
## islands. Used by face deletion and by the extrude batch (which appends
## its new walls/tops AFTER the kept faces - those stay unmapped).
func _set_remap_kept(kill: Dictionary) -> void:
        # NEW face index -> OLD face index (the direction the flush and
        # merge_verts / subdivide use)
        _geo_remap = {}
        var n := 0
        for fi in faces.size():
                if not kill.has(fi):
                        _geo_remap[n] = fi
                        n += 1


## Re-derive the UV mapping after a geometry edit (vertex stretch, merge,
## extrude, delete): islands are re-packed from the CURRENT 2D
## projections at the current texel density (falling back to a lower
## density when the atlas no longer fits), the painted content is
## resampled from the old island rects into the new ones, and the
## per-corner UV offsets are cleared - they were anchored to the OLD
## projection, so keeping them would displace sampling away from the
## freshly laid content. Called by PdDocument.commit() right before the
## after-snapshot is taken, so undo/redo capture the new layout.
func flush_geo_reunwrap(before_state: Dictionary = {}) -> void:
        if not _geo_dirty:
                return
        # The authoritative PRE-EDIT layout comes from the snapshot the
        # document took before the gesture. The live caches cannot be used:
        # ensure_uv() truncates / re-packs _uv_rects as soon as the face list
        # changes, long before this flush runs.
        var old: PdPolyObj = null
        if not before_state.is_empty():
                old = PdPolyObj.new()
                old.restore(before_state)
                old.ensure_uv()
        # AUTO UV ADJUST (Editor Settings > Polydoodle): when OFF the user
        # owns the UV layout - every surviving face keeps its island AND the
        # exact texels its corners sample, whatever happened to the geometry.
        if not PdSettings.auto_uv_adjust():
                if old != null and _flush_frozen(old):
                        _geo_dirty = false
                        _geo_remap = {}
                        _geo_split = false
                        return
                if old == null:
                        # nothing to anchor to: leave the layout as it is
                        _geo_dirty = false
                        _geo_remap = {}
                        _geo_split = false
                        mark_uv_changed()
                        return
                # the page has no room left for the new faces: fall through
                # to a full re-layout rather than overlap islands
        _geo_dirty = false
        var remap: Dictionary = _geo_remap
        _geo_remap = {}
        _geo_split = false
        if nfaces() == 0:
                uv_ofs = {}
                return
        var old_rects: Array
        var old_tex: Image
        if old != null:
                _atlas = old._atlas
                if old._uv_tpu > 0.0:
                        _uv_tpu = old._uv_tpu
                old_rects = old._uv_rects.duplicate()
                old_tex = old.tex
        else:
                old_rects = _uv_rects.duplicate()
                old_tex = tex
        if _uv_tpu <= 0.0:
                _uv_tpu = TPU_START
        _param_all()
        uv_ofs = {}
        if not PdSettings.move_texture_with_uv():
                # UVs adjust, the texture image stays exactly as it is
                _relayout_keep_paint(old_tex)
                return
        var rects = _try_pack_all(_uv_tpu)
        if rects == null:
                # current density no longer fits: full descent (this also
                # handles the atlas-growth path and rebuilds `tex`)
                _uv_rects = old_rects
                tex = old_tex
                _repack_all(remap)
                mark_uv_changed()
                return
        _uv_rects = rects
        if old_tex == null:
                # empty slot: the rect layout is re-derived, no canvas is
                # created - the placeholder keeps rendering
                tex = null
                mark_uv_changed()
                return
        var fresh := Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
        fresh.fill(BLANK)
        for fi in nfaces():
                if fi >= _uv_rects.size():
                        break
                # follow the remap when the face list was reordered/shrunk
                # (extrude / deletes / subdivides): kept faces resample from
                # their OLD index, not the positional guess. Unmapped faces
                # (extrude walls/tops, or a flush without a remap) are
                # brand-new.
                # An EMPTY remap means the face LIST never changed (plain
                # vertex/edge/face move, rotate or scale drag): old index ==
                # fi. Without this identity fallback every island fell
                # through to the flat face-color fill and a geometry drag
                # wiped all painted/texture content down to the colors.
                var oi: int = remap.get(fi, -1)
                if oi < 0 and remap.is_empty() and fi < old_rects.size():
                        oi = fi
                if oi >= 0 and oi < old_rects.size():
                        _resample_painted(old_tex, old_rects[oi], fresh,
                                _uv_rects[fi])
                else:
                        var fc := face_color(fi)
                        if fc.a > 0.01:
                                fresh.fill_rect(_uv_rects[fi],
                                        Color(fc.r, fc.g, fc.b, 1.0))
        tex = fresh
        _touch()
        _tex_gpu = null
        mark_uv_changed()


## "Move Texture With UV" OFF: re-derive the island layout for the edited
## geometry (same density search as a full repack) but do NOT resample the
## paint - `keep` is the texture as it was before the edit, untouched. If the
## page has to grow to fit, the image is only padded (existing texels stay
## at the same coordinates).
func _relayout_keep_paint(keep: Image) -> void:
        var tpu := _uv_tpu
        var rects = null
        while true:
                rects = _try_pack_all(tpu)
                if rects != null:
                        break
                if tpu > TPU_MIN_FIT:
                        tpu = maxf(TPU_MIN_FIT, tpu * 0.65)
                elif _atlas < ATLAS_MAX:
                        _atlas *= 2
                        tpu = TPU_START
                elif tpu > 4.0:
                        tpu = maxf(4.0, tpu * 0.65)
                else:
                        rects = _try_pack_all(tpu, true)
                        break
        _uv_rects = rects
        _uv_tpu = tpu
        if keep == null:
                tex = null
        elif keep.get_width() == _atlas:
                tex = keep
        else:
                var grown := Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
                grown.fill(BLANK)
                grown.blit_rect(keep, Rect2i(0, 0, keep.get_width(),
                        keep.get_height()), Vector2i.ZERO)
                tex = grown
        _touch()
        _tex_gpu = null
        _tex_serial_valid = false
        mark_uv_changed()


## True while a geometry edit is waiting for flush_geo_reunwrap().
func has_pending_geo_edit() -> bool:
        return _geo_dirty


## Vertex ids of the edited mesh -> vertex ids of `old` (the pre-edit
## state). null = the ids are unchanged (the mesh only gained vertices or
## kept the count). Ops that delete vertices compact the list, so those are
## matched by position instead.
func _vertex_id_map(old: PdPolyObj):
        if verts.size() >= old.verts.size():
                return null
        var by_pos := {}
        for i in old.verts.size():
                var key := _vkey(old.verts[i])
                if not by_pos.has(key):
                        by_pos[key] = []
                (by_pos[key] as Array).append(i)
        var out := {}
        var taken := {}
        for j in verts.size():
                var lst = by_pos.get(_vkey(verts[j]))
                if lst == null:
                        continue
                for oid in lst:
                        if not taken.has(oid):
                                out[j] = oid
                                taken[oid] = true
                                break
        return out


func _vkey(v: Vector3) -> Vector3i:
        return Vector3i(roundi(v.x * 10000.0), roundi(v.y * 10000.0),
                roundi(v.z * 10000.0))


## Auto UV Adjust OFF flush. Every face that survives the edit keeps its
## island rect, its paint and the exact atlas texels its corners sample;
## deleted faces vacate their island; genuinely new faces (extrude walls,
## subdivide children, filled faces) get fresh islands in free page space.
## Returns false - WITHOUT having changed anything but cache state - when
## there is no room for the new islands.
func _flush_frozen(old: PdPolyObj) -> bool:
        var n := nfaces()
        var on := old.nfaces()
        if n == 0:
                uv_ofs = {}
                _uv_rects = []
                tex = old.tex
                _atlas = old._atlas
                mark_uv_changed()
                return true
        var atlas := old._atlas
        var tpu: float = old._uv_tpu if old._uv_tpu > 0.0 else TPU_START
        # --- where every OLD face lived and sampled
        var o_rects: Array = old._uv_rects
        var o_loops: Array = old._uv_loops
        var o_samp: Array = []
        for fi in on:
                o_samp.append(old.samp_poly(fi))
        var id_map = _vertex_id_map(old)
        var remap: Dictionary = _geo_remap
        # --- projection of the edited geometry (needed for island sizes)
        _param_all()
        # --- decide the fate of every NEW face
        var new_rects: Array = []
        new_rects.resize(n)
        var targets: Array = []
        targets.resize(n)
        var parent := PackedInt32Array()
        parent.resize(n)
        parent.fill(-1)
        var is_new := PackedByteArray()
        is_new.resize(n)
        var used_old := {}
        for fi in n:
                var oi: int = fi
                if not remap.is_empty():
                        oi = int(remap.get(fi, -1))
                if oi < 0 or oi >= on:
                        is_new[fi] = 1
                        continue
                var cm := _corner_map(faces[fi], o_loops[oi], id_map)
                if cm.is_empty():
                        if _geo_split:
                                # a child of a subdivided face: own island,
                                # content resampled from the parent
                                is_new[fi] = 1
                                parent[fi] = oi
                                continue
                        # the loop changed shape (welded / inserted vertex):
                        # keep the island, re-fit the face into it
                        new_rects[fi] = o_rects[oi]
                        used_old[oi] = true
                        continue
                var sp: PackedVector2Array = o_samp[oi]
                var tgt := PackedVector2Array()
                tgt.resize(cm.size())
                for k in cm.size():
                        tgt[k] = sp[cm[k]]
                new_rects[fi] = o_rects[oi]
                targets[fi] = tgt
                used_old[oi] = true
        # --- page space already claimed by the faces we keep
        var kept_boxes: Array = []
        var ymax := 0
        for fi in n:
                if is_new[fi] == 1:
                        continue
                var kr: Rect2i = new_rects[fi]
                kept_boxes.append(kr.grow(1))
                ymax = maxi(ymax, kr.end.y)
                var tg = targets[fi]
                if tg != null:
                        var tb := Rect2(tg[0], Vector2.ZERO)
                        for p in (tg as PackedVector2Array):
                                tb = tb.expand(p)
                        kept_boxes.append(Rect2i(Vector2i(tb.position.floor()),
                                Vector2i(tb.size.ceil())).grow(2))
        # --- islands for the new faces: a fresh shelf below everything
        # first (cheap, never overlaps), then any hole in the page. When the
        # page is full it GROWS (2x, existing texels stay exactly where they
        # are) instead of re-packing the layout the user is keeping.
        var any_new := false
        for fi in n:
                if is_new[fi] == 1:
                        any_new = true
                        break
        var page := atlas
        while any_new:
                var occupied: Array = kept_boxes.duplicate()
                var sx := 0
                var sy := ymax
                var srow := 0
                var placed := true
                for fi in n:
                        if is_new[fi] != 1:
                                continue
                        var bb: Rect2 = _uv_bb[fi]
                        var w := mini(ceili(bb.size.x * tpu) + 2, page)
                        var h := mini(ceili(bb.size.y * tpu) + 2, page)
                        if sx + w > page:
                                sx = 0
                                sy += srow
                                srow = 0
                        var spot := Rect2i()
                        if sy + h <= page:
                                spot = Rect2i(sx, sy, w, h)
                                sx += w
                                srow = maxi(srow, h)
                        elif occupied.size() <= 600:
                                spot = _find_free_rect(Rect2i(0, 0, w, h),
                                        occupied, page)
                        if spot.size.x <= 0:
                                placed = false
                                break
                        new_rects[fi] = spot
                        occupied.append(spot.grow(1))
                if placed:
                        break
                if page >= ATLAS_MAX:
                        return false
                page *= 2
        # ---- planned: install the new state ----
        _atlas = page
        _uv_tpu = tpu
        tex = old.tex
        if tex != null and tex.get_width() != page:
                var grown := Image.create(page, page, false, Image.FORMAT_RGBA8)
                grown.fill(BLANK)
                grown.blit_rect(tex, Rect2i(0, 0, tex.get_width(),
                        tex.get_height()), Vector2i.ZERO)
                tex = grown
        _uv_rects = new_rects
        var new_ofs := {}
        for fi in n:
                var tg = targets[fi]
                if tg == null:
                        continue
                var poly: PackedVector2Array = _uv_poly[fi]
                if poly.size() != (tg as PackedVector2Array).size():
                        continue
                var o := PackedVector2Array()
                o.resize(poly.size())
                var any := false
                for k in poly.size():
                        o[k] = (tg as PackedVector2Array)[k] \
                                - _texel_of_local2(fi, poly[k])
                        if o[k].length() > 0.001:
                                any = true
                if any:
                        new_ofs[fi] = o
        uv_ofs = new_ofs
        if tex != null:
                var src: Image = null
                for fi in n:
                        if parent[fi] >= 0:
                                src = old.tex.duplicate()
                                break
                # faces that are gone take their paint with them (unless a
                # surviving face deliberately samples there)
                for oj in on:
                        if used_old.has(oj):
                                continue
                        var r: Rect2i = o_rects[oj]
                        var clash := false
                        for kb in kept_boxes:
                                if (kb as Rect2i).intersects(r):
                                        clash = true
                                        break
                        if not clash:
                                tex.fill_rect(r, BLANK)
                for fi in n:
                        if is_new[fi] != 1:
                                continue
                        var nr: Rect2i = new_rects[fi]
                        tex.fill_rect(nr, BLANK)
                        if parent[fi] >= 0 and src != null:
                                _resample_painted(src, o_rects[parent[fi]], tex, nr)
                        else:
                                var fc := face_color(fi)
                                if fc.a > 0.01:
                                        tex.fill_rect(nr, Color(fc.r, fc.g, fc.b, 1.0))
        # the next appended face continues below everything
        var bottom := 0
        for r in new_rects:
                bottom = maxi(bottom, (r as Rect2i).end.y)
        _pack_x = 0
        _pack_y = bottom
        _pack_row = 0
        _touch()
        _tex_gpu = null
        mark_uv_changed()
        return true


## UV drag support: add `delta` (ATLAS TEXEL units) to corner k of face fi.
func add_uv_offset(fi: int, k: int, delta: Vector2) -> void:
        if fi < 0 or fi >= nfaces():
                return
        var n := face_loop(fi).size()
        if k < 0 or k >= n:
                return
        var o: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        if o.size() != n:
                var fresh := PackedVector2Array()
                fresh.resize(n)
                for i in n:
                        fresh[i] = o[i] if i < o.size() else Vector2.ZERO
                o = fresh
        o[k] += delta
        uv_ofs[fi] = o
        mark_uv_changed()


## Set the offset of corner (fi, k) directly (drag orig + delta), in
## ATLAS TEXEL units.
func set_uv_offset(fi: int, k: int, v: Vector2) -> void:
        if fi < 0 or fi >= nfaces():
                return
        var n := face_loop(fi).size()
        if k < 0 or k >= n:
                return
        var o: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        if o.size() != n:
                var fresh := PackedVector2Array()
                fresh.resize(n)
                for i in n:
                        fresh[i] = o[i] if i < o.size() else Vector2.ZERO
                o = fresh
        o[k] = v
        uv_ofs[fi] = o
        mark_uv_changed()


## Drag-path UV offset write: updates the offset WITHOUT the heavy
## invalidation - no ensure_uv re-param, no triangulation wipe - but DOES
## bump visual_epoch, so the pooled 3D mesh rebuilds while the UVs move.
func set_uv_offset_light(fi: int, k: int, v: Vector2) -> void:
        if fi < 0 or fi >= nfaces():
                return
        var n := face_loop(fi).size()
        if k < 0 or k >= n:
                return
        var o: PackedVector2Array = uv_ofs.get(fi, PackedVector2Array())
        if o.size() != n:
                var fresh := PackedVector2Array()
                fresh.resize(n)
                for i in n:
                        fresh[i] = o[i] if i < o.size() else Vector2.ZERO
                o = fresh
        o[k] = v
        uv_ofs[fi] = o
        visual_epoch += 1


## Clear the user UV offsets of one face (fi < 0) or the whole object.
func uv_reset(fi := -1) -> void:
        if fi < 0:
                uv_ofs = {}
        else:
                uv_ofs.erase(fi)
        mark_uv_changed()


## Is `p` inside ANY mapped triangle of `tris` over `samp` positions?
## Used by the fill bleed, the face-lock containment and the replace
## tool. `eps` grows (+) or shrinks (-) the triangles.
func _point_in_mapped(tris: PackedInt32Array, samp: PackedVector2Array,
                p: Vector2, eps := 1.0 / 1024.0) -> bool:
        for t in range(0, tris.size() - 2, 3):
                var lam := PdGeo.bary2(samp[tris[t]], samp[tris[t + 1]],
                        samp[tris[t + 2]], p)
                if PdGeo.bary_inside(lam, eps):
                        return true
        return false


# ------------------------------------------------------------ stickers ---
## Alpha-blend `img` into the atlas at `pos` (top-left texel, clipped).
## Used by the texture editor's image-import sticker placement. Refreshes
## island metadata for every intersecting island.
func bake_image(img: Image, pos: Vector2) -> bool:
        if img == null or img.is_empty():
                return false
        ensure_tex()     # placing an image onto an empty slot creates the canvas
        if tex == null:
                return false
        ensure_uv()
        img.convert(Image.FORMAT_RGBA8)
        var x0 := maxi(0, int(floorf(pos.x)))
        var y0 := maxi(0, int(floorf(pos.y)))
        var x1 := mini(tex.get_width(), int(floorf(pos.x)) + img.get_width())
        var y1 := mini(tex.get_height(), int(floorf(pos.y)) + img.get_height())
        if x1 <= x0 or y1 <= y0:
                return false
        for ty in range(y0, y1):
                for tx in range(x0, x1):
                        var s := img.get_pixel(tx - x0, ty - y0)
                        if s.a < 0.004:
                                continue
                        var d := tex.get_pixel(tx, ty)
                        # straight source-over: over TRANSPARENT page texels
                        # the image keeps its own color and alpha (forcing
                        # alpha 1 here would darken semi-transparent imports
                        # against the black underlying RGB)
                        var oa := s.a + d.a * (1.0 - s.a)
                        if oa <= 0.004:
                                tex.set_pixel(tx, ty, BLANK)
                                continue
                        var dw := d.a * (1.0 - s.a) / oa
                        tex.set_pixel(tx, ty, Color(
                                s.r * s.a / oa + d.r * dw,
                                s.g * s.a / oa + d.g * dw,
                                s.b * s.a / oa + d.b * dw,
                                oa))
        _touch_rect(Rect2i(x0, y0, x1 - x0, y1 - y0))
        for fi in _islands_in(Rect2i(x0, y0, x1 - x0, y1 - y0)):
                _meta_from_island(fi, false)
        return true


# ----------------------------------------------------- detach islands ---
## Detach the given faces' UV islands: each island's content is moved to a
## guaranteed-FREE area of the atlas (no overlap with any other island's
## home rect or sampling bbox), vacated texels are restored to the
## checkerboard, and the UV offsets are updated so the face keeps sampling
## its own content. Returns how many faces were moved.
func detach_faces(sel: PackedInt32Array) -> int:
        if tex == null:
                ensure_uv()
        var moved := 0
        # occupied: every face's home rect AND sampling bbox (grew margin)
        var occupied: Array = []
        for fi in nfaces():
                if fi < _uv_rects.size():
                        occupied.append(_uv_rects[fi].grow(2))
                var sb := _samp_bbox(fi)
                if sb.size.x > 0 and sb.size.y > 0:
                        occupied.append(sb.grow(2))
        for fi in sel:
                if fi < 0 or fi >= nfaces():
                        continue
                var sb := _samp_bbox(fi)
                if sb.size.x <= 0 or sb.size.y <= 0:
                        continue
                var need := sb.grow(2)
                var spot := _find_free_rect(need, occupied)
                if spot == Rect2i():
                        continue
                # place the island's bbox back with a 2 texel margin inside
                # the found free rect
                var delta := Vector2i(spot.position + Vector2i(2, 2)) \
                        - sb.position
                # content move only when a canvas exists; an EMPTY slot has
                # nothing to carry - the island (its offsets) still moves
                if tex != null:
                        # copy the content region, then move it
                        var src_region := sb.grow(1)
                        src_region.position = src_region.position.max(
                                Vector2i.ZERO)
                        src_region.size = src_region.size.min(
                                Vector2i(_atlas, _atlas) - src_region.position)
                        if src_region.size.x <= 0 or src_region.size.y <= 0:
                                continue
                        var content := tex.get_region(src_region)
                        # restore blank where the island's sampling was
                        for ty in range(sb.position.y, sb.end.y):
                                for tx in range(sb.position.x, sb.end.x):
                                        if tx < 0 or ty < 0 \
                                                        or tx >= _atlas or ty >= _atlas:
                                                continue
                                        if not tex.get_pixel(tx, ty) \
                                                        .is_equal_approx(BLANK):
                                                tex.set_pixel(tx, ty, BLANK)
                        # stamp the content at the new spot (1:1 copy)
                        for ty in src_region.size.y:
                                for tx in src_region.size.x:
                                        var dpos := src_region.position + delta \
                                                + Vector2i(tx, ty)
                                        if dpos.x < 0 or dpos.y < 0 \
                                                        or dpos.x >= _atlas or dpos.y >= _atlas:
                                                continue
                                        tex.set_pixel(dpos.x, dpos.y,
                                                content.get_pixel(tx, ty))
                # shift the UV offsets so sampling follows the content
                var ofs: PackedVector2Array = uv_offsets(fi)
                for k in ofs.size():
                        ofs[k] += Vector2(delta)
                uv_ofs[fi] = ofs
                # keep the occupancy bookkeeping honest for the next faces
                var nsb := Rect2i(sb.position + delta, sb.size)
                occupied.append(nsb.grow(2))
                _meta_from_island(fi, false)
                moved += 1
        if moved > 0:
                mark_uv_changed()
                _touch()
        return moved


## First free position (row-major scan, 4-texel steps) fitting `need`
## without overlapping any rect in `occupied`. Rect2i() when the atlas is
## too full.
func _find_free_rect(need: Rect2i, occupied: Array, atlas: int = -1) -> Rect2i:
        var a: int = _atlas if atlas < 0 else atlas
        if need.size.x >= a or need.size.y >= a:
                return Rect2i()
        var step := 4
        var y := 0
        while y + need.size.y <= a:
                var x := 0
                while x + need.size.x <= a:
                        var cand := Rect2i(x, y, need.size.x, need.size.y)
                        var ok := true
                        for r in occupied:
                                if (r as Rect2i).intersects(cand):
                                        ok = false
                                        break
                        if ok:
                                return cand
                        x += step
                y += step
        return Rect2i()


# ------------------------------------------------------- mesh edits ---
## Weld the given vertices into one placed at their world-space centroid.
## Faces referencing any of them end up referencing the survivor;
## degenerate loops collapse. Returns "" on success or an error message.
func merge_verts(ids: PackedInt32Array) -> String:
        var uniq := PackedInt32Array()
        for v in ids:
                if v >= 0 and v < nverts() and not uniq.has(v):
                        uniq.append(v)
        if uniq.size() < 2:
                return "Select at least two different vertices"
        var c := Vector3.ZERO
        for v in uniq:
                c += wvert(v)
        c /= float(uniq.size())
        var keep: int = uniq[0]
        set_wvert(keep, c)
        var remap := {}
        for v in uniq:
                remap[v] = keep
        var nf := []
        var nc := PackedColorArray()
        var changed := false
        # old->new FACE index remap for the flush: welded faces keep their
        # island content, faces dropped by the weld vanish from it
        var fremap := {}
        for fi in nfaces():
                var loop: PackedInt32Array = faces[fi]
                var nl := PackedInt32Array()
                var face_changed := false
                for v in loop:
                        var nv: int = remap.get(v, v)
                        if nv != v:
                                face_changed = true
                        if nl.size() > 0 and nl[nl.size() - 1] == nv:
                                face_changed = true
                                continue
                        nl.append(nv)
                while nl.size() > 1 and nl[0] == nl[nl.size() - 1]:
                        nl.resize(nl.size() - 1)
                        face_changed = true
                if face_changed:
                        changed = true
                        if nl.size() >= 3:
                                fremap[nf.size()] = fi
                                nf.append(nl)
                                if fi < face_colors.size():
                                        nc.append(face_colors[fi])
                else:
                        fremap[nf.size()] = fi
                        nf.append(loop)
                        if fi < face_colors.size():
                                nc.append(face_colors[fi])
        if not changed:
                return "Those vertices share no faces to weld"
        _geo_remap = fremap
        faces = nf
        face_colors = nc
        _compact_verts()
        _validate_uv_ofs()
        note_geo_edit()
        return ""


# -------------------------------------------------- flip / subdivide ---
## Reverse the winding (and so the normal) of the given faces; an EMPTY
## selection flips every face of the object. UV islands are point
## projections - flipping does not move any painted texel. Callers commit.
func flip_faces(sel: PackedInt32Array) -> int:
        var all := sel.is_empty()
        var done := 0
        for fi in faces.size():
                if not all and not sel.has(fi):
                        continue
                var loop: PackedInt32Array = faces[fi]
                if loop.size() < 3:
                        continue
                loop.reverse()
                faces[fi] = loop
                done += 1
        if done > 0:
                note_geo_edit()
        return done


## Subdivide this object in place. Every face becomes a ring of quads
## (corner -> edge midpoint -> face center -> previous edge midpoint), so
## quads, ngons and triangles all subdivide with one uniform rule and
## shared edges always split at the SAME midpoint (no cracks).
## smooth=false keeps every old vertex exactly where it was.
## smooth=true runs Catmull-Clark: face points, edge points and the
## standard interior/boundary vertex rules, which relaxes the mesh toward
## a rounded surface. Paint follows: the face-list rewrite records an
## old->new remap so the flush resamples each new quad from its parent
## face's island. Returns the new face count (-1 when there was nothing
## to subdivide). Object-wide: pass an empty `sel`.
func subdivide(sel: PackedInt32Array, smooth: bool) -> int:
        if faces.is_empty():
                return -1
        var want_all := sel.is_empty()
        var sel_set := {}
        for fi in sel:
                sel_set[fi] = true
        # ---- adjacency for Catmull-Clark (built once, only when needed)
        var v_edges := {}          # vert -> {edge_key: true}
        var v_faces := {}          # vert -> {face: true}
        var e_faces := {}          # edge_key -> [faces]
        var e_mid := {}            # edge_key -> midpoint (smooth only)
        if smooth:
                for fi in faces.size():
                        var l0: PackedInt32Array = faces[fi]
                        for v in l0:
                                if not v_faces.has(v):
                                        v_faces[v] = {}
                                (v_faces[v] as Dictionary)[fi] = true
                        for k in l0.size():
                                var ek := edge_key(l0[k], l0[(k + 1) % l0.size()])
                                if not v_edges.has(l0[k]):
                                        v_edges[l0[k]] = {}
                                (v_edges[l0[k]] as Dictionary)[ek] = true
                                if not e_faces.has(ek):
                                        e_faces[ek] = []
                                (e_faces[ek] as Array).append(fi)
                for ek in e_faces:
                        var a := verts[(ek as Vector2i).x]
                        var b := verts[(ek as Vector2i).y]
                        e_mid[ek] = (a + b) * 0.5
        # ---- new vertex pool: old verts first (CC moves them), then
        #      midpoints, then face centers
        var nv := PackedVector3Array(verts)
        var mid_vi := {}            # edge_key -> new vert index
        var face_vi := {}           # old face -> new vert index
        # pass 1: midpoints / edge points for every edge of every
        # subdivided face
        for fi in faces.size():
                if not want_all and not sel_set.has(fi):
                        continue
                var l: PackedInt32Array = faces[fi]
                for k in l.size():
                        var ek := edge_key(l[k], l[(k + 1) % l.size()])
                        if mid_vi.has(ek):
                                continue
                        var m := Vector3.ZERO
                        if smooth:
                                m = e_mid[ek]
                                var users: Array = e_faces[ek]
                                if users.size() == 2:
                                        var f2: int = users[0] if users[0] != fi else users[1]
                                        var l2: PackedInt32Array = faces[f2]
                                        var c_cur := Vector3.ZERO
                                        for v2 in l:
                                                c_cur += verts[v2]
                                        var c_oth := Vector3.ZERO
                                        for v2 in l2:
                                                c_oth += verts[v2]
                                        m = (verts[l[k]] + verts[l[(k + 1) % l.size()]]
                                                + c_cur / float(l.size())
                                                + c_oth / float(l2.size())) * 0.25
                        else:
                                m = (verts[l[k]] + verts[l[(k + 1) % l.size()]]) * 0.5
                        mid_vi[ek] = nv.size()
                        nv.append(m)
        # pass 2: face centers
        for fi in faces.size():
                if not want_all and not sel_set.has(fi):
                        continue
                var l: PackedInt32Array = faces[fi]
                var c := Vector3.ZERO
                for v in l:
                        c += verts[v]
                face_vi[fi] = nv.size()
                nv.append(c / float(l.size()))
        # pass 3: Catmull-Clark vertex points replace the old verts
        if smooth:
                for v in verts.size():
                        var p := verts[v]
                        if not v_edges.has(v):
                                continue
                        var edges: Array = (v_edges[v] as Dictionary).keys()
                        var fs: Array = (v_faces[v] as Dictionary).keys()
                        var boundary: Array = []
                        for ek in edges:
                                if (e_faces[ek] as Array).size() == 1:
                                        boundary.append(ek)
                        if boundary.size() == 2:
                                var m0: Vector3 = e_mid[boundary[0]]
                                var m1: Vector3 = e_mid[boundary[1]]
                                nv[v] = (m0 + m1 + p * 6.0) * 0.125
                                continue
                        if boundary.size() > 0 or fs.is_empty():
                                continue        # crease corner: keep position
                        var q := Vector3.ZERO
                        for f3 in fs:
                                q += nv[face_vi[f3]]
                        q = q / float(fs.size())
                        var r := Vector3.ZERO
                        for ek in edges:
                                r += e_mid[ek]
                        r = r / float(edges.size())
                        var nn := float(edges.size())
                        if nn < 3.0:
                                continue
                        nv[v] = (q + r * 2.0 + p * (nn - 3.0)) / nn
        # ---- rebuild the face list with an exact old->new remap so the
        #      flush resamples every new quad from its parent's island
        var nf: Array = []
        var nfc := PackedColorArray()
        var remap := {}
        for fi in faces.size():
                var old_col := Color(0, 0, 0, 0)
                if fi < face_colors.size():
                        old_col = face_colors[fi]
                if not want_all and not sel_set.has(fi):
                        remap[nf.size()] = fi
                        nf.append(faces[fi])
                        nfc.append(old_col)
                        continue
                var l: PackedInt32Array = faces[fi]
                var fp: int = face_vi[fi]
                for k in l.size():
                        var kn: int = (k + 1) % l.size()
                        var ek := edge_key(l[k], l[kn])
                        var quad := PackedInt32Array([
                                l[k], int(mid_vi[ek]), fp,
                                int(mid_vi[edge_key(l[(k - 1 + l.size()) % l.size()], l[k])])])
                        remap[nf.size()] = fi
                        nf.append(quad)
                        nfc.append(old_col)
        # ---- edge colors ride along: an old edge's color lands on its
        #      two half-edges (old vert -> midpoint)
        var nec := {}
        for e in edge_colors:
                var a := (e as Vector2i).x
                var b := (e as Vector2i).y
                var ma: int = int(mid_vi.get(edge_key(a, b), -1))
                if ma >= 0:
                        nec[edge_key(a, ma)] = edge_colors[e]
                        nec[edge_key(ma, b)] = edge_colors[e]
        verts = nv
        faces = nf
        face_colors = nfc
        edge_colors = nec
        _geo_remap = remap
        _geo_split = true
        _compact_verts()
        _validate_uv_ofs()
        note_geo_edit()
        return nf.size()


## Stretch-resample the island content of a SOURCE image (another
## object's atlas region) into face fi's island rect of THIS object's
## canvas. Used by the boolean result so new faces inherit the painted
## texture of the operand face they came from. Unpainted source texels
## are skipped, so flat color baked first stays visible where the source
## island was never painted.
func resample_island_from(src_img: Image, src_rect: Rect2i, fi: int) -> void:
        if tex == null or src_img == null or fi < 0 \
                        or fi >= _uv_rects.size():
                return
        _resample_painted(src_img, src_rect, tex, _uv_rects[fi])
        _touch_rect(_uv_rects[fi])


## Tile-bake an image across the WHOLE atlas: `pos` anchors one tile
## instance (the same anchor the sticker preview shows) and repeats
## extend in every direction at the image's current scale until the
## canvas is full. Source-over compositing, so transparent source texels
## never erase the paint underneath. One undoable commit via the caller.
func bake_image_tiled(img: Image, pos: Vector2) -> bool:
        if img == null or img.is_empty():
                return false
        ensure_tex()
        if tex == null:
                return false
        ensure_uv()
        img.convert(Image.FORMAT_RGBA8)
        var w := maxi(1, img.get_width())
        var h := maxi(1, img.get_height())
        var scratch := Image.create(_atlas, _atlas, false, Image.FORMAT_RGBA8)
        scratch.fill(BLANK)
        # the phase: the first tile origin at or left/above the canvas,
        # aligned to `pos` modulo the tile size
        var sx := posmod(int(floorf(pos.x)), w) - w
        var sy := posmod(int(floorf(pos.y)), h) - h
        var ty := sy
        while ty < _atlas:
                var tx := sx
                while tx < _atlas:
                        scratch.blit_rect(img,
                                Rect2i(0, 0, w, h), Vector2i(tx, ty))
                        tx += w
                ty += h
        tex.blend_rect(scratch, Rect2i(0, 0, _atlas, _atlas), Vector2i.ZERO)
        _touch()
        for fi in nfaces():
                _meta_from_island(fi, false)
        return true


## Remove unreferenced vertices, remapping face loops and edge colors.
func _compact_verts() -> void:
        var used := {}
        for f in faces:
                for v in f:
                        used[v] = true
        var remap := {}
        var nv := PackedVector3Array()
        for i in verts.size():
                if used.has(i):
                        remap[i] = nv.size()
                        nv.append(verts[i])
        if nv.size() == verts.size():
                return
        verts = nv
        for fi in faces.size():
                var loop: PackedInt32Array = faces[fi]
                for k in loop.size():
                        loop[k] = remap.get(loop[k], loop[k])
                faces[fi] = loop
        if not edge_colors.is_empty():
                var ec := {}
                for e in edge_colors:
                        if remap.has(e.x) and remap.has(e.y):
                                ec[edge_key(remap[e.x], remap[e.y])] = edge_colors[e]
                edge_colors = ec


## Extrude face fi along its normal by `dist_w` world units. CORRECT
## extrude semantics: the original face is CONSUMED - side walls
## connect the old boundary to a moved copy, and the moved copy becomes the
## new top face. Keeping the original face would leave a duplicate buried
## inside the solid. Returns the new top face index (-1 on failure).
func extrude_face(fi: int, dist_w: float) -> int:
        if fi < 0 or fi >= nfaces():
                return -1
        var tops := extrude_faces(PackedInt32Array([fi]), dist_w)
        return tops[0] if not tops.is_empty() else -1


## Batch extrude of the selected faces (Blender-style MOVE semantics): the
## originals are removed, each gets side walls + a moved top face. Batch is
## required because removing faces shifts indices mid-loop; this builds the
## whole new face list in one pass. Returns the new top face indices (in
## the same order as `sel`).
func extrude_faces(sel: PackedInt32Array, dist_w: float) -> PackedInt32Array:
        var kill := {}
        for fi in sel:
                if fi >= 0 and fi < nfaces() and face_loop(fi).size() >= 3:
                        kill[fi] = true
        if kill.is_empty():
                return []
        # normals + loops of the ORIGINAL faces, captured before anything
        # is appended (the cache is still valid at this point)
        var info := []
        for fi in kill:
                var n_w := face_normal_w(fi)
                if n_w == Vector3.ZERO:
                        kill.erase(fi)
                else:
                        info.append([fi, face_loop(fi), n_w])
        if info.is_empty():
                return []
        info.sort_custom(func(a, b): return a[0] < b[0])
        # new face list: kept faces (in order), then walls + top per
        # extruded face. `_geo_remap` tells flush_geo_reunwrap which OLD
        # island each kept face resamples its paint from; the walls/tops
        # are brand-new faces with no old island.
        _set_remap_kept(kill)
        var nf := []
        var nc := PackedColorArray()
        for fi in nfaces():
                if kill.has(fi):
                        continue
                nf.append(PackedInt32Array(faces[fi]))
                nc.append(face_colors[fi] if fi < face_colors.size() else NO_COLOR)
        var tops := PackedInt32Array()
        for entry in info:
                var loop: PackedInt32Array = entry[1]
                var n_w: Vector3 = entry[2]
                var base := nverts()
                for v in loop:
                        verts.append(local_of(wvert(v) + n_w * dist_w))
                var top := PackedInt32Array()
                for k in loop.size():
                        top.append(base + k)
                var n := loop.size()
                for i in n:
                        var a: int = loop[i]
                        var b: int = loop[(i + 1) % n]
                        var wa: int = base + i
                        var wb: int = base + ((i + 1) % n)
                        nf.append(PackedInt32Array([a, b, wb, wa]))
                        nc.append(NO_COLOR)
                nf.append(top)
                nc.append(NO_COLOR)
                tops.append(nf.size() - 1)
        faces = nf
        face_colors = nc
        note_geo_edit()
        return tops


## Combined (region) extrude of the selected faces: the selection moves as
## ONE sheet. Edges shared between two selected faces get NO side wall -
## walls are built only around the region boundary - and every new top
## vertex is a single offset copy of its original along the AREA-WEIGHTED
## average normal of the region, so the whole selection behaves like a
## single face. Originals are consumed (same Blender semantics as
## extrude_faces); the remapped top faces become the new region. Returns
## the new top face indices (same order as `sel`) - empty on failure.
func extrude_faces_combined(sel: PackedInt32Array,
                dist_w: float) -> PackedInt32Array:
        var kill := {}
        for fi in sel:
                if fi >= 0 and fi < nfaces() and face_loop(fi).size() >= 3:
                        kill[fi] = true
        if kill.is_empty():
                return []
        var order: Array = kill.keys()
        order.sort_custom(func(a, b): return a < b)
        # region normal: area-weighted average of the selected faces'
        # normals (a flat region keeps its plane normal; a bent region
        # splits the difference, exactly like a single warped face would)
        var n_sum := Vector3.ZERO
        var loops := {}
        for fi in order:
                var n_w := face_normal_w(fi)
                if n_w == Vector3.ZERO:
                        return []   # a zero-normal face: refuse the region
                var tr := face_triangulation(fi)
                var vs: PackedVector3Array = tr["verts"]
                var tris: PackedInt32Array = tr["tris"]
                var area := 0.0
                for t in range(0, tris.size() - 2, 3):
                        area += (vs[tris[t + 1]] - vs[tris[t]]) \
                                .cross(vs[tris[t + 2]] - vs[tris[t]]) \
                                .length() * 0.5
                n_sum += n_w * maxf(area, 0.0001)
                loops[fi] = face_loop(fi)
        if n_sum.length() < 1e-9:
                return []
        var nrm := n_sum.normalized()
        # boundary edges: used by exactly ONE selected face (shared edges
        # count twice and get no wall)
        var edge_count := {}
        for fi in order:
                var loop: PackedInt32Array = loops[fi]
                var n := loop.size()
                for i in n:
                        var k := PdPolyObj.edge_key(loop[i], loop[(i + 1) % n])
                        edge_count[k] = int(edge_count.get(k, 0)) + 1
        var boundary := {}
        for k in edge_count:
                if int(edge_count[k]) == 1:
                        boundary[k] = true
        # ONE offset copy per original vertex keeps the region connected
        var copy_of := {}
        for fi in order:
                for v in loops[fi]:
                        if copy_of.has(v):
                                continue
                        copy_of[v] = nverts()
                        verts.append(local_of(wvert(v) + nrm * dist_w))
        # new face list: kept faces, boundary walls only, remapped tops
        _set_remap_kept(kill)
        var nf := []
        var nc := PackedColorArray()
        for fi in nfaces():
                if kill.has(fi):
                        continue
                nf.append(PackedInt32Array(faces[fi]))
                nc.append(face_colors[fi] if fi < face_colors.size() else NO_COLOR)
        for fi in order:
                var loop: PackedInt32Array = loops[fi]
                var n := loop.size()
                for i in n:
                        var a: int = loop[i]
                        var b: int = loop[(i + 1) % n]
                        if not boundary.has(PdPolyObj.edge_key(a, b)):
                                continue
                        nf.append(PackedInt32Array(
                                [a, b, copy_of[b], copy_of[a]]))
                        nc.append(NO_COLOR)
        var tops := PackedInt32Array()
        for fi in order:
                var top := PackedInt32Array()
                for v in loops[fi]:
                        top.append(copy_of[v])
                nf.append(top)
                nc.append(NO_COLOR)
                tops.append(nf.size() - 1)
        faces = nf
        face_colors = nc
        note_geo_edit()
        return tops


## Distance from point `p` to segment (a, b) - 3D, used to clamp the inset
## depth so the inner ring can never cross the face's own edges.
static func _point_seg_dist(p: Vector3, a: Vector3, b: Vector3) -> float:
        var ab := b - a
        var l2 := ab.length_squared()
        if l2 < 1e-12:
                return p.distance_to(a)
        var t: float = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
        return p.distance_to(a + ab * t)


## Inset (dist_w > 0) or outset (dist_w < 0) every selected face IN ITS OWN
## PLANE: the face's vertex ring moves toward (or away from) the face
## centroid by |dist_w|, the ORIGINAL face becomes the smaller/larger inner
## face (it keeps its face-list slot, so its color, selection index and
## paint-island remap all stay valid), and one coplanar quad strip per
## original edge closes the ring - the surface stays closed and the old
## face's area is covered exactly once, so NO duplicate or overlapping
## faces are created. Returns the inner-face indices (same order as `sel`;
## same values, since the slots are kept). New faces inherit the original
## face's color.
func inset_faces(sel: PackedInt32Array, dist_w: float) -> PackedInt32Array:
        if is_equal_approx(dist_w, 0.0):
                return PackedInt32Array()
        var info := []
        for fi in sel:
                if fi < 0 or fi >= nfaces():
                        continue
                var loop := face_loop(fi)
                if loop.size() < 3:
                        continue
                var lp := PackedVector3Array()
                for vi in loop:
                        lp.append(verts[vi])
                var c := PdGeo.face_center(lp)
                var n_l := PdGeo.face_normal(lp)
                if n_l == Vector3.ZERO:
                        continue          # degenerate / zero-area face
                n_l = n_l.normalized()
                # clamp the depth: an inset may never push the ring past
                # the face's own edges (that would fold it inside out)
                var d := dist_w
                if d > 0.0:
                        var dmin := INF
                        for k in loop.size():
                                dmin = minf(dmin, _point_seg_dist(c,
                                        lp[k], lp[(k + 1) % loop.size()]))
                        if dmin < 0.002:
                                continue          # degenerate / zero-area
                        d = minf(d, dmin * 0.9)
                else:
                        var rmax := 0.0
                        for v in lp:
                                rmax = maxf(rmax, c.distance_to(v))
                        d = maxf(d, -rmax * 4.0)  # outset cap
                # in-plane radial direction per vertex
                var dirs := PackedVector3Array()
                var ok := true
                for v in lp:
                        var dir := v - c
                        dir -= n_l * dir.dot(n_l)
                        if dir.length() < 0.0005:
                                ok = false        # vertex above centroid
                                break
                        dirs.append(dir.normalized())
                if not ok:
                        continue
                info.append([fi, loop, c, d, dirs])
        if info.is_empty():
                return PackedInt32Array()
        # face_colors may be SPARSE (shorter than the face list - colors
        # are appended lazily). Normalize it to nfaces() BEFORE appending
        # the rim colors, or the appended entries land on the wrong faces.
        while face_colors.size() < nfaces():
                face_colors.append(NO_COLOR)
        # every original face keeps its list slot (selected faces become
        # their inner faces in place); rim strips are appended at the end.
        # Identity remap = kept faces AND inner faces resample their paint
        # from their own old island; rim strips are brand-new faces.
        _geo_remap = {}
        for fi in nfaces():
                _geo_remap[fi] = fi
        for entry in info:
                var fi: int = entry[0]
                var loop: PackedInt32Array = entry[1]
                var c: Vector3 = entry[2]
                var d: float = entry[3]
                var dirs: PackedVector3Array = entry[4]
                var col := face_color(fi)
                var n := loop.size()
                var base := nverts()
                var inner := PackedInt32Array()
                for k in n:
                        var v := verts[loop[k]]
                        var nv := v - dirs[k] * d
                        verts.append(nv)
                        inner.append(base + k)
                faces[fi] = inner
                # coplanar ring strips; the winding flips with the sign of
                # d so every quad keeps the face's orientation
                for k in n:
                        var a: int = loop[k]
                        var b: int = loop[(k + 1) % n]
                        var ia: int = base + k
                        var ib: int = base + ((k + 1) % n)
                        if d > 0.0:
                                faces.append(PackedInt32Array([a, b, ib, ia]))
                        else:
                                faces.append(PackedInt32Array([a, ia, ib, b]))
                        face_colors.append(col)
        note_geo_edit()
        return PackedInt32Array(info.map(func(e): return e[0]))


## Extrude UV-selected edges as outward fins: each edge (fi, k) gets a
## quad pushed `dist_w` world units along its face's normal. Returns how
## many fins were created.
func extrude_edges_uv(edges: Array, dist_w: float) -> int:
        var made := 0
        var nf := []
        for f in faces:
                nf.append(PackedInt32Array(f))
        for e in edges:
                var fi: int = (e as Vector2i).x
                var k: int = (e as Vector2i).y
                if fi < 0 or fi >= nfaces():
                        continue
                var loop := face_loop(fi)
                if loop.size() < 3:
                        continue
                var nrm := face_normal_w(fi)
                if nrm == Vector3.ZERO:
                        continue
                var a: int = loop[k % loop.size()]
                var b: int = loop[(k + 1) % loop.size()]
                if a == b:
                        continue
                var base := nverts()
                verts.append(local_of(wvert(a) + nrm * dist_w))
                verts.append(local_of(wvert(b) + nrm * dist_w))
                nf.append(PackedInt32Array([a, b, base + 1, base]))
                made += 1
        if made > 0:
                faces = nf
                note_geo_edit()
        return made


## Extrude MESH edges (Vector2i vertex pairs) as fins pushed along the
## normal of the first face that contains each edge. Used by the 3D
## viewport's edge-mode context menu. Returns how many fins were created.
func extrude_edges_mesh(edges: Array, dist_w: float) -> int:
        var made := 0
        var nf := []
        for f in faces:
                nf.append(PackedInt32Array(f))
        for e in edges:
                var a: int = (e as Vector2i).x
                var b: int = (e as Vector2i).y
                if a < 0 or b < 0 or a >= nverts() or b >= nverts() or a == b:
                        continue
                # find a face containing a->b (in either order) for the normal
                var nrm := Vector3.ZERO
                for fi in nfaces():
                        var loop := face_loop(fi)
                        for k in loop.size():
                                if loop[k] == a and loop[(k + 1) % loop.size()] == b:
                                        nrm = face_normal_w(fi)
                                        break
                        if nrm != Vector3.ZERO:
                                break
                if nrm == Vector3.ZERO:
                        continue
                var base := nverts()
                verts.append(local_of(wvert(a) + nrm * dist_w))
                verts.append(local_of(wvert(b) + nrm * dist_w))
                nf.append(PackedInt32Array([a, b, base + 1, base]))
                made += 1
        if made > 0:
                faces = nf
                note_geo_edit()
        return made


## Deep-copy the uv_ofs dict (packed arrays are reference-passed - a
## shallow dict copy would let later edits rewrite snapshot history).
func uv_ofs_copy() -> Dictionary:
        var out := {}
        for fi in uv_ofs:
                out[fi] = (uv_ofs[fi] as PackedVector2Array).duplicate()
        return out


# ------------------------------------------------------------ state ---
func serialize() -> Dictionary:
        # The island layout must ALWAYS be part of a snapshot. It is only
        # re-derivable by the shelf packer when nothing ever moved it - with
        # Auto UV Adjust OFF (or after a Detach) it is the user's own layout,
        # and a snapshot without it would be re-packed on undo/redo/reload.
        if nfaces() > 0 and not _uv_valid:
                ensure_uv()
        var faces_copy := []
        for f in faces:
                faces_copy.append(PackedInt32Array(f))
        var d := {
                "name": obj_name,
                "position": position,
                "scale": scale3,
                "rotation": rotation_deg,
                "visible": is_visible,
                "locked": is_locked,
                "lock_auto": lock_auto,
                "group": group_name,
                "verts": PackedVector3Array(verts),
                "faces": faces_copy,
                "fc": PackedColorArray(face_colors),
                "ec": edge_colors.duplicate(),
                "uv_ofs": uv_ofs_copy(),
                "uvo_t": 1,     # offsets are ATLAS TEXEL units (v1.5+)
                "atlas": _atlas,
                "tpu": _uv_tpu,
                "smooth": shade_smooth,
                "bop": boolean_op,
        }
        if tex != null:
                if not _tex_serial_valid:
                        _tex_serial = tex.get_data()
                        _tex_serial_valid = true
                d["tex"] = _tex_serial
                d["texw"] = _atlas
                d["texv"] = 3     # transparent-blank model (no checker, no
                                  # white fill in the data)
        # The per-face island LAYOUT is state too: results built by the
        # boolean baker (adopt_uv) and externally re-laid-out objects do
        # NOT follow the shelf packer, so a snapshot restore that re-packed
        # them scattered every island and the whole texture read scrambled
        # (the "ctrl+z messed up the entire object texture" bug). Serialize
        # the rects + shelf cursor when they are authoritative.
        if _uv_valid and _uv_rects.size() == nfaces():
                var rs := PackedInt32Array()
                rs.resize(nfaces() * 4)
                for fi in nfaces():
                        var r: Rect2i = _uv_rects[fi]
                        rs[fi * 4] = r.position.x
                        rs[fi * 4 + 1] = r.position.y
                        rs[fi * 4 + 2] = r.size.x
                        rs[fi * 4 + 3] = r.size.y
                d["uvr"] = rs
                d["uvp"] = PackedInt32Array([_pack_x, _pack_y, _pack_row])
        if not bake_hist.is_empty():
                d["bkt"] = bake_hist.duplicate(true)
        return d


func restore(d: Dictionary) -> void:
        obj_name = d.get("name", "Shape")
        position = d.get("position", Vector3.ZERO)
        scale3 = d.get("scale", Vector3.ONE)
        rotation_deg = d.get("rotation", Vector3.ZERO)
        is_visible = d.get("visible", true)
        is_locked = d.get("locked", false)
        lock_auto = d.get("lock_auto", false)
        group_name = String(d.get("group", ""))
        shade_smooth = bool(d.get("smooth", false))
        boolean_op = int(d.get("bop", -1))
        verts = d.get("verts", PackedVector3Array())
        faces = []
        for f in d.get("faces", []):
                faces.append(PackedInt32Array(f))
        face_colors = d.get("fc", PackedColorArray())
        edge_colors = d.get("ec", {}).duplicate()
        uv_ofs = uv_ofs_copy_of(d.get("uv_ofs", {}))
        _validate_uv_ofs()
        var bytes: PackedByteArray = d.get("tex", PackedByteArray())
        var w := int(d.get("texw", 0))
        if bytes.size() == w * w * 4 and w > 0:
                tex = Image.create_from_data(w, w, false, Image.FORMAT_RGBA8, bytes)
                _atlas = w
                _tex_serial = bytes
                _tex_serial_valid = true
                _tex_restored = true       # image bytes are authoritative
                if int(d.get("texv", 0)) < 3:
                        _migrate_legacy_page(int(d.get("texv", 0)))
        else:
                tex = null
                _tex_serial = PackedByteArray()
                _tex_serial_valid = false
                _tex_restored = false
        # the saved image was laid out with this density - repacking at the
        # same value from the same face order reproduces identical rects
        _uv_tpu = float(d.get("tpu", _uv_tpu if _uv_tpu > 0.0 else TPU_START))
        _atlas = int(d.get("atlas", _atlas))
        if _atlas < 16:
                _atlas = 64
        # UV offset units: v1.5+ stores ATLAS TEXELS ("uvo_t" = 1). Older
        # projects stored LOCAL 2D units - approximate the conversion with
        # the texel density so old files keep their approximate UV edits.
        if int(d.get("uvo_t", 0)) != 1 and _uv_tpu > 0.0 and not uv_ofs.is_empty():
                var conv := {}
                for fi in uv_ofs:
                        var arr: PackedVector2Array = uv_ofs[fi]
                        for k in arr.size():
                                arr[k] = arr[k] * _uv_tpu
                        conv[fi] = arr
                uv_ofs = conv
        _invalidate_gpu()
        _tri_cache = []
        _geo_dirty = false       # restored state is authoritative
        # Reinstall the serialized island layout when present (see
        # serialize()): adopt_uv marks it authoritative so ensure_uv never
        # re-packs - the restored object renders EXACTLY the state that was
        # snapshotted. Saves older than the "uvr" key keep the legacy
        # behavior: rects re-derived by the shelf packer (deterministic for
        # packer-laid-out objects).
        var uvr: PackedInt32Array = d.get("uvr", PackedInt32Array())
        if uvr.size() == nfaces() * 4:
                var rects: Array = []
                rects.resize(nfaces())
                for fi in nfaces():
                        rects[fi] = Rect2i(uvr[fi * 4], uvr[fi * 4 + 1],
                                        uvr[fi * 4 + 2], uvr[fi * 4 + 3])
                adopt_uv(rects)
                var uvp: PackedInt32Array = d.get("uvp", PackedInt32Array())
                if uvp.size() == 3:
                        _pack_x = uvp[0]
                        _pack_y = uvp[1]
                        _pack_row = uvp[2]
        else:
                _pack_x = 0
                _pack_y = 0
                _pack_row = 0
                _uv_rects = []
                _uv_valid = false
        bake_hist = (d.get("bkt", []) as Array).duplicate(true)


## Deep-copy a uv_ofs dictionary arriving from a snapshot / file.
static func uv_ofs_copy_of(src: Dictionary) -> Dictionary:
        var out := {}
        for fi in src:
                out[fi] = (src[fi] as PackedVector2Array).duplicate()
        return out


## v1.0.0-and-earlier atlases carried the checkerboard AS the unpainted
## texel state, and v1.0.1 filled the page with opaque white. Both are
## wrong for the transparent-blank model: migrate checker texels and
## exact-white texels to fully transparent, and a page that is ENTIRELY
## old-blank (all checker, or all pure white) goes back to being an empty
## texture slot. Byte-buffer scan - this runs per object on session load.
func _migrate_legacy_page(version: int) -> void:
        if tex == null:
                return
        var w := tex.get_width()
        var h := tex.get_height()
        var buf := tex.get_data()
        var all_base := true
        var i := 0
        for y in h:
                for x in w:
                        var pi := i * 4
                        var is_base: bool
                        if version < 2:
                                # legacy: the checker pattern itself
                                var c := checker_at(x, y)
                                is_base = absf(float(buf[pi]) / 255.0 - c.r) < 0.004 \
                                        and absf(float(buf[pi + 1]) / 255.0 - c.g) < 0.004 \
                                        and absf(float(buf[pi + 2]) / 255.0 - c.b) < 0.004
                        else:
                                # v1.0.1: opaque white page
                                is_base = buf[pi] == 255 and buf[pi + 1] == 255 \
                                        and buf[pi + 2] == 255 and buf[pi + 3] == 255
                        if is_base:
                                buf[pi] = 0
                                buf[pi + 1] = 0
                                buf[pi + 2] = 0
                                buf[pi + 3] = 0
                        else:
                                all_base = false
                        i += 1
        if all_base:
                # nothing was ever painted: back to the empty slot
                tex = null
                _tex_serial = PackedByteArray()
                _tex_serial_valid = false
                _tex_restored = false
                return
        tex.set_data(w, h, false, Image.FORMAT_RGBA8, buf)
        _tex_serial = buf
        _tex_serial_valid = true


func duplicate_obj() -> PdPolyObj:
        var o := PdPolyObj.new()
        o.restore(serialize())
        return o
