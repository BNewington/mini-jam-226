@tool
class_name PdRaster
## Software z-buffered rasterizer for the ortho 2D views (Top / Side /
## Front). The old rendering drew faces in one global painter's pass sorted
## by FACE-CENTER depth - structurally wrong whenever faces interpenetrate
## or nest (a crooked pine trunk zig-zags BEHIND tier faces whose centers
## are deeper than its own, so the trunk painted through the foliage).
## This rasterizer depth-tests EVERY PIXEL, so the 2D views show the
## same surfaces the 3D viewport's GPU z-buffer shows.
##
## OUTPUT: an RGBA8 byte buffer sized like the view control, transparent
## where no geometry covers - the view turns it into an ImageTexture and
## draws it over its grid, keeping wires, selection overlays, gizmos and
## previews on top. Ink edges in SHADED mode are rasterized depth-tested
## into the same buffer; wireframe modes keep their x-ray Control lines.
##
## FAST PATH: a face whose island is one flat color fills with a single
## byte write per pixel (no texture fetch) - the dominant case for
## imported palette textures. Faces with NO paint at all fall back to the
## BASE color (the same fallback the 3D mesh builder uses), so fresh
## primitives render their normal light gray instead of black. Textured
## islands take a bilinear path over the display page; fully transparent
## page texels never win the depth test, so holes stay see-through.
##
## THREADING: snapshot() flattens the doc into pure packed arrays on the
## main thread (geometry, per-tri UVs, flat colors, display bytes, ink
## segments); render_snapshot() turns a snapshot + one view transform into
## pixels with NO object access, so the views run it on WorkerThreadPool
## and the editor never blocks on a big model. render() wraps both for
## synchronous callers (probes, tests).
##
## SCREEN CONVENTION: identical to PdView2D.to_screen() - screen.x =
## (w.dot(u) - center.x) * zoom + w/2, screen.y = (-w.dot(v) - center.y)
## * zoom + h/2. The v axis is NEGATED (world up = screen up); `center`
## lives in that same (u, -v) "screen-planar" space.
##
## BOOLEAN DISPLAY: boolean TOOL shapes alpha-blend in pass 2 (the
## Godot-CSG-editor look) and lose exact depth ties, so the base shapes
## read crisply and the tool shows only where it sticks out or fills a
## subtracted hole. Nothing here knows about previews - cuts exist only
## after Apply bakes them into the base itself.

## Flatten `doc`'s visible geometry into pure packed arrays (MAIN THREAD).
## `show_checker` picks the checker composite vs the raw page per object;
## boolean tools get `tool_alpha` and render after everything else.
static func snapshot(doc: PdDocument, show_checker: bool,
                                tool_alpha := 0.55) -> Dictionary:
                return _assemble(doc, show_checker, tool_alpha, false)


## Cached flavor for the live views. All three ortho views need the SAME
## doc snapshot, and every wheel step / drag step used to re-flatten EVERY
## object on the MAIN THREAD once per view (the flatten is the expensive
## half of a redraw: triangulation + per-corner UV math + a full image
## bytes copy per object). That was the post-import UI jitter: three
## back-to-back flattens of a freshly imported model stalled the editor
## right when dialogs and menus had to open.
##  - a DOC-level LRU shares one assembled snapshot across all views;
##  - per-OBJECT blocks are keyed by (visual_epoch, tex_epoch, checker,
##    alpha), so an edit or a drag step only re-flattens the object that
##    actually changed - the untouched rest of the scene is memcpy'd in.
## Packed arrays are copy-on-write: an in-flight worker render keeps its
## buffers alive even when a newer snapshot is assembled over the cache.
static func snapshot_cached(doc: PdDocument, show_checker: bool,
                tool_alpha := 0.55) -> Dictionary:
                return _assemble(doc, show_checker, tool_alpha, true)


static var _blk_cache := {}   # object instance id -> {key, blk}
static var _snap_lru := {}    # doc key -> assembled snapshot


static func _assemble(doc: PdDocument, show_checker: bool,
                tool_alpha: float, use_cache: bool) -> Dictionary:
                var key := "%s|%.3f|" % [show_checker, tool_alpha]
                var ids := PackedInt64Array()
                for oi in doc.objects.size():
                                var o: PdPolyObj = doc.objects[oi]
                                if o == null:
                                                continue
                                var id := o.get_instance_id()
                                ids.append(id)
                                if use_cache:
                                                key += "%d:%d:%d:%d;" % [id,
                                                                o.visual_epoch,
                                                                o.tex_epoch,
                                                                o.xf_hash()]
                if use_cache and _snap_lru.has(key):
                                return _snap_lru[key]
                var tris := PackedFloat32Array()
                var mode := PackedInt32Array()
                var uvs := PackedFloat32Array()
                var flats := PackedFloat32Array()
                var alphas := PackedFloat32Array()
                var imgs: Array = []
                var imgsize := PackedInt32Array()
                var ink := PackedFloat32Array()
                var diag := _scene_diag(doc)
                # ---- pass 1: bases; pass 2: tools (tools blend over the
                # bases and lose exact ties, so the bases stay crisp)
                for pass_i in 2:
                                for id in ids:
                                                var o := instance_from_id(id) \
                                                                as PdPolyObj
                                                if o == null or not o.is_visible:
                                                                continue
                                                var is_tool := o \
                                                                .is_boolean_tool()
                                                if (pass_i == 1) != is_tool:
                                                                continue
                                                var alpha := tool_alpha \
                                                                if is_tool \
                                                                else 1.0
                                                var blk := _obj_block(id, o,
                                                                show_checker,
                                                                alpha,
                                                                use_cache)
                                                tris.append_array(blk["tris"])
                                                uvs.append_array(blk["uvs"])
                                                flats.append_array(blk["flats"])
                                                alphas.append_array(
                                                                blk["alphas"])
                                                ink.append_array(blk["ink"])
                                                var dbytes: PackedByteArray \
                                                                = blk["dbytes"]
                                                if dbytes.is_empty():
                                                                mode.append_array(
                                                                blk["mode"])
                                                else:
                                                                var img_i := imgs \
                                                                                .size()
                                                                imgs.append(dbytes)
                                                                imgsize.append(blk["dw"])
                                                                imgsize.append(blk["dh"])
                                                                for m in blk["mode"]:
                                                                                mode.append(img_i \
                                                                                                if m == 0 \
                                                                                                else -1)
                var out := {"tris": tris, "mode": mode, "uvs": uvs,
                                                "flats": flats, "alphas": alphas,
                                                "imgdata": imgs, "imgsize": imgsize,
                                                "ink": ink,
                                                "bias": maxf(1e-6,
                                                diag * 2e-4)}
                if use_cache:
                                _snap_lru[key] = out
                                while _snap_lru.size() > 4:
                                                _snap_lru.erase(
                                                                _snap_lru.keys()[0])
                                var live := {}
                                for id2 in ids:
                                                live[id2] = true
                                for k in _blk_cache.keys():
                                                if not live.has(k):
                                                                _blk_cache.erase(k)
                return out


## Flatten ONE object (the former snapshot inner loop). `mode` entries are
## 0 (image) or -1 (flat); the assembler assigns the global image slot.
## When the doc's checker toggle is ON, an object with an EMPTY texture
## slot flattens against the generated checker placeholder - the same
## checkerboard the 3D viewport renders for it (it used to fall back to
## flat BASE gray, so the 2D views showed no checker at all).
static func _obj_block(id: int, o: PdPolyObj, show_checker: bool,
                alpha: float, use_cache: bool) -> Dictionary:
                var key := "%d:%d:%s:%.3f" % [o.visual_epoch, o.tex_epoch,
                                show_checker, alpha]
                var xh := o.xf_hash()
                var ltris := PackedVector3Array()   # LOCAL-space triangle corners
                var ink_l := PackedVector3Array()   # LOCAL ink endpoints (pairs)
                var ink_c := PackedFloat32Array()   # ink rgb per segment
                if use_cache:
                                var c: Dictionary = _blk_cache.get(id, {})
                                if c.get("key", "") == key:
                                                if c.get("xh", -1) == xh:
                                                                return c["blk"]
                                                # TRANSFORM-ONLY change (a move/rotate/scale
                                                # drag): UVs, colors and the texture bytes
                                                # are untouched - re-project just the
                                                # triangle corners and ink endpoints from
                                                # their cached local copies, natively. This
                                                # replaces a full re-flatten (including a
                                                # multi-MB texture copy) per drag frame.
                                                if c.has("ltris"):
                                                                var blk2 := _reproject_block(c, o)
                                                                _blk_cache[id] = {"key": key, "xh": xh,
                                                                                "blk": blk2, "ltris": c["ltris"],
                                                                                "ink_l": c["ink_l"], "ink_c": c["ink_c"]}
                                                                return blk2
                var tris := PackedFloat32Array()
                var mode := PackedInt32Array()
                var uvs := PackedFloat32Array()
                var flats := PackedFloat32Array()
                var alphas := PackedFloat32Array()
                var ink := PackedFloat32Array()
                var dbytes := PackedByteArray()
                var dw := 0
                var dh := 0
                if o.tex != null:
                                var disp: Image = o.display_image(show_checker)
                                if disp != null:
                                                dw = disp.get_width()
                                                dh = disp.get_height()
                                                dbytes = disp.get_data()
                elif show_checker:
                                # empty slot + checker ON: flatten against the
                                # checker placeholder so unpainted shapes read
                                # as checkered here exactly like in 3D
                                var disp: Image = o.display_image(true)
                                dw = disp.get_width()
                                dh = disp.get_height()
                                dbytes = disp.get_data()
                var atlas := float(o.atlas_size())
                for fi in o.nfaces():
                                var tr := o.face_triangulation(fi)
                                var pts: PackedVector3Array = tr["verts"]
                                var tis: PackedInt32Array = tr["tris"]
                                if pts.size() < 3 or tis.size() < 3:
                                                continue
                                var solid: Color = o.face_solid_color(fi)
                                # Objects baked by an older version carry an opaque BASE
                                # gray in face_colors for every face that was unpainted.
                                # With no texture page that gray can only be that legacy
                                # marker (the 3D view already draws it as BASE x checker),
                                # so treat it as "unpainted" - otherwise 2D shows flat gray
                                # while 3D shows the checker.
                                if o.tex == null and solid.is_equal_approx(PdPolyObj.BASE):
                                                solid = PdPolyObj.NO_COLOR
                                var use_tex: bool = dw > 0 \
                                                and solid.a <= 0.01
                                if solid.a <= 0.01:
                                                # unpainted face: the 3D mesh builder's BASE
                                                # fallback (a fresh primitive must not draw black)
                                                solid = PdPolyObj.BASE
                                var lvs: PackedVector3Array = tr.get("lv", PackedVector3Array())
                                for t in range(0, tis.size() - 2, 3):
                                                var a := pts[tis[t]]
                                                var b := pts[tis[t + 1]]
                                                var c := pts[tis[t + 2]]
                                                tris.append_array([a.x, a.y,
                                                                a.z, b.x, b.y,
                                                                b.z, c.x, c.y,
                                                                c.z])
                                                if lvs.size() == pts.size():
                                                                ltris.append(lvs[tis[t]])
                                                                ltris.append(lvs[tis[t + 1]])
                                                                ltris.append(lvs[tis[t + 2]])
                                                if use_tex:
                                                                mode.append(0)
                                                                var ua := o.uv_of_world(fi,
                                                                                a) * atlas
                                                                var ub := o.uv_of_world(fi,
                                                                                b) * atlas
                                                                var uc := o.uv_of_world(fi,
                                                                                c) * atlas
                                                                uvs.append_array([
                                                                                ua.x, ua.y,
                                                                                ub.x, ub.y,
                                                                                uc.x, uc.y])
                                                                flats.append_array([
                                                                                0.0, 0.0,
                                                                                0.0, 0.0])
                                                else:
                                                                mode.append(-1)
                                                                uvs.append_array([
                                                                                0.0, 0.0,
                                                                                0.0, 0.0,
                                                                                0.0, 0.0])
                                                                flats.append_array([
                                                                                solid.r,
                                                                                solid.g,
                                                                                solid.b,
                                                                                solid.a])
                                                alphas.append(alpha)
                if not o.is_boolean_tool():
                                # ink edges are for bases only (tools draw
                                # translucent walls without outlines)
                                for fi in o.nfaces():
                                                var loop := o.face_loop(fi)
                                                for k in loop.size():
                                                                var e0: int = loop[k]
                                                                var e1: int = loop[(k + 1) \
                                                                                % loop.size()]
                                                                var ec := o.edge_color(Vector2i(
                                                                                mini(e0, e1),
                                                                                maxi(e0, e1)))
                                                                if ec.a <= 0.01:
                                                                                continue
                                                                var wa := o.wvert(e0)
                                                                var wb := o.wvert(e1)
                                                                ink.append_array([
                                                                                wa.x, wa.y,
                                                                                wa.z, wb.x,
                                                                                wb.y, wb.z,
                                                                                ec.r, ec.g,
                                                                                ec.b])
                                                                ink_l.append(o.verts[e0])
                                                                ink_l.append(o.verts[e1])
                                                                ink_c.append(ec.r)
                                                                ink_c.append(ec.g)
                                                                ink_c.append(ec.b)
                var blk := {"tris": tris, "mode": mode, "uvs": uvs,
                                "flats": flats, "alphas": alphas,
                                "ink": ink, "dbytes": dbytes, "dw": dw,
                                "dh": dh}
                if use_cache:
                                _blk_cache[id] = {"key": key, "xh": xh, "blk": blk}
                                # the local copies are only usable when every
                                # triangle contributed (no skipped/odd faces)
                                if ltris.size() * 3 == tris.size():
                                                _blk_cache[id]["ltris"] = ltris
                                                _blk_cache[id]["ink_l"] = ink_l
                                                _blk_cache[id]["ink_c"] = ink_c
                return blk


## Rebuild a cached block for a changed object transform: everything except
## the world-space triangle corners and ink endpoints is shared with the
## previous block (packed arrays are copy-on-write values, so the unchanged
## ones cost nothing).
static func _reproject_block(c: Dictionary, o: PdPolyObj) -> Dictionary:
                var old: Dictionary = c["blk"]
                var xf: Transform3D = o.xform()
                var lt: PackedVector3Array = c["ltris"]
                var tris: PackedFloat32Array = (xf * lt).to_byte_array() \
                                .to_float32_array()
                var ink := PackedFloat32Array()
                var il: PackedVector3Array = c["ink_l"]
                if il.size() > 0:
                                var iw: PackedVector3Array = xf * il
                                var col: PackedFloat32Array = c["ink_c"]
                                var ns := il.size() / 2
                                ink.resize(ns * 9)
                                for sg in ns:
                                                var wa: Vector3 = iw[sg * 2]
                                                var wb: Vector3 = iw[sg * 2 + 1]
                                                var b := sg * 9
                                                ink[b] = wa.x
                                                ink[b + 1] = wa.y
                                                ink[b + 2] = wa.z
                                                ink[b + 3] = wb.x
                                                ink[b + 4] = wb.y
                                                ink[b + 5] = wb.z
                                                ink[b + 6] = col[sg * 3]
                                                ink[b + 7] = col[sg * 3 + 1]
                                                ink[b + 8] = col[sg * 3 + 2]
                return {"tris": tris, "mode": old["mode"], "uvs": old["uvs"],
                                "flats": old["flats"], "alphas": old["alphas"],
                                "ink": ink, "dbytes": old["dbytes"], "dw": old["dw"],
                                "dh": old["dh"]}


## Render a snapshot into RGBA8 `bytes` (w*h*4) with a parallel depth
## buffer - PURE FUNCTION over packed data, safe on a worker thread.
## `ink` (view_shading == 1) rasterizes the snapshot's ink segments
## depth-tested too.
static func render_snapshot(bytes: PackedByteArray,
                                zbuf: PackedFloat32Array, w: int, h: int, u: Vector3, v: Vector3,
                                n: Vector3, center: Vector2, zoom: float, snap: Dictionary,
                                ink: bool) -> void:
                var tris: PackedFloat32Array = snap["tris"]
                var mode: PackedInt32Array = snap["mode"]
                var uvs: PackedFloat32Array = snap["uvs"]
                var flats: PackedFloat32Array = snap["flats"]
                var alphas: PackedFloat32Array = snap["alphas"]
                var imgdata: Array = snap["imgdata"]
                var imgsize: PackedInt32Array = snap["imgsize"]
                var nt := tris.size() / 9
                for t in nt:
                                var b := t * 9
                                var pa := Vector3(tris[b], tris[b + 1], tris[b + 2])
                                var pb := Vector3(tris[b + 3], tris[b + 4], tris[b + 5])
                                var pc := Vector3(tris[b + 6], tris[b + 7], tris[b + 8])
                                var ax := (pa.dot(u) - center.x) * zoom + w * 0.5
                                var ay := (-pa.dot(v) - center.y) * zoom + h * 0.5
                                var az := pa.dot(n)
                                var bx := (pb.dot(u) - center.x) * zoom + w * 0.5
                                var by := (-pb.dot(v) - center.y) * zoom + h * 0.5
                                var bz := pb.dot(n)
                                var cx := (pc.dot(u) - center.x) * zoom + w * 0.5
                                var cy := (-pc.dot(v) - center.y) * zoom + h * 0.5
                                var cz := pc.dot(n)
                                var mi := mode[t]
                                var ua := Vector2.ZERO
                                var ub := Vector2.ZERO
                                var uc := Vector2.ZERO
                                if mi >= 0:
                                                var uo := t * 6
                                                ua = Vector2(uvs[uo], uvs[uo + 1])
                                                ub = Vector2(uvs[uo + 2], uvs[uo + 3])
                                                uc = Vector2(uvs[uo + 4], uvs[uo + 5])
                                var fo := t * 4
                                var fc := Color(flats[fo], flats[fo + 1], flats[fo + 2],
                                                                flats[fo + 3])
                                if mi >= 0:
                                                var db: PackedByteArray = imgdata[mi]
                                                _fill_tri(bytes, zbuf, w, h, ax, ay, az, bx, by, bz, cx, cy,
                                                                                cz, ua, ub, uc, db, imgsize[mi * 2],
                                                                                imgsize[mi * 2 + 1], fc, alphas[t], true)
                                else:
                                                _fill_tri(bytes, zbuf, w, h, ax, ay, az, bx, by, bz, cx, cy,
                                                                                cz, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO,
                                                                                PackedByteArray(), 0, 0, fc, alphas[t], false)
                if ink:
                                var segs: PackedFloat32Array = snap["ink"]
                                var bias: float = snap["bias"]
                                var ns := segs.size() / 9
                                for s in ns:
                                                var o9 := s * 9
                                                _raster_line(bytes, zbuf, w, h, u, v, n, center, zoom,
                                                                                Vector3(segs[o9], segs[o9 + 1], segs[o9 + 2]),
                                                                                Vector3(segs[o9 + 3], segs[o9 + 4], segs[o9 + 5]),
                                                                                Color(segs[o9 + 6], segs[o9 + 7], segs[o9 + 8]), bias)


## Synchronous one-shot render (probes / tests): snapshot + fill into
## `img`. Returns true when any pixel was written.
static func render(doc: PdDocument, img: Image, zbuf: PackedFloat32Array,
                                w: int, h: int, u: Vector3, v: Vector3, n: Vector3,
                                center: Vector2, zoom: float, ink: bool,
                                tool_alpha := 0.55) -> bool:
                var snap := snapshot(doc, doc.show_checker, tool_alpha)
                var bytes := PackedByteArray()
                bytes.resize(w * h * 4)
                bytes.fill(0)
                render_snapshot(bytes, zbuf, w, h, u, v, n, center, zoom, snap, ink)
                var tmp := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8,
                                                bytes)
                img.blit_rect(tmp, Rect2i(0, 0, w, h), Vector2i.ZERO)
                for k in zbuf.size():
                                if zbuf[k] > -INF:
                                                return true
                return false


## One triangle: scanline fill with incremental edge functions, per-pixel
## depth test (larger n.dot(w) wins, first-writer keeps ties) and color
## write straight into the RGBA8 byte buffer.
static func _fill_tri(bytes: PackedByteArray, zbuf: PackedFloat32Array,
                w: int, h: int, ax: float, ay: float, az: float, bx: float,
                by: float, bz: float, cx: float, cy: float, cz: float,
                ua: Vector2, ub: Vector2, uc: Vector2, dbytes: PackedByteArray,
                dw: int, dh: int, fc: Color, alpha: float, textured: bool) -> void:
        var area := (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
        if absf(area) < 1e-9:
                return
        if area < 0.0:
                # normalize winding so "inside" = all edges >= 0
                var tx := bx
                bx = cx
                cx = tx
                var ty := by
                by = cy
                cy = ty
                var tz := bz
                bz = cz
                cz = tz
                var tu2 := ub
                ub = uc
                uc = tu2
                area = -area
        var inv := 1.0 / area
        var minx := maxi(0, int(floorf(minf(ax, minf(bx, cx)))))
        var maxx := mini(w - 1, int(ceilf(maxf(ax, maxf(bx, cx)))))
        var miny := maxi(0, int(floorf(minf(ay, minf(by, cy)))))
        var maxy := mini(h - 1, int(ceilf(maxf(ay, maxf(by, cy)))))
        if minx > maxx or miny > maxy:
                return
        # edge functions (screen space), one per corner-opposite edge:
        #   e0 -> weight of C, e1 -> weight of A, e2 -> weight of B
        #   e_k(p) = A_k + dK * px + eKdy * (py - anchor_y)
        # with gradients dE/dpx = eKdx and dE/dpy = eKdy
        var e0dx := -(by - ay)
        var e0dy := bx - ax
        var e1dx := -(cy - by)
        var e1dy := cx - bx
        var e2dx := -(ay - cy)
        var e2dy := ax - cx
        # depth + uv gradients (barycentric interpolation, normalized)
        var ddx := (e1dx * az + e2dx * bz + e0dx * cz) * inv
        var ddy := (e1dy * az + e2dy * bz + e0dy * cz) * inv
        var udx := (e1dx * ua.x + e2dx * ub.x + e0dx * uc.x) * inv
        var udy := (e1dy * ua.x + e2dy * ub.x + e0dy * uc.x) * inv
        var vdx := (e1dx * ua.y + e2dx * ub.y + e0dx * uc.y) * inv
        var vdy := (e1dy * ua.y + e2dy * ub.y + e0dy * uc.y) * inv
        # flat color as BYTES (the dominant path writes with no conversion)
        var br := int(roundf(fc.r * 255.0))
        var bg := int(roundf(fc.g * 255.0))
        var bb := int(roundf(fc.b * 255.0))
        var ba := int(roundf(alpha * 255.0))
        var blend := alpha < 0.999
        for j in range(miny, maxy + 1):
                var py := j + 0.5
                # edge intercepts on this row: e_k(px) = A_k + eKdx * px
                var a0 := e0dy * (py - ay) + (by - ay) * ax
                var a1 := e1dy * (py - by) + (cy - by) * bx
                var a2 := e2dy * (py - cy) + (ay - cy) * cx
                # row range where all three edges are >= 0
                var lo := -INF
                var hi := INF
                var empty := false
                for k in 3:
                        var ak := a0
                        var dk := e0dx
                        if k == 1:
                                ak = a1
                                dk = e1dx
                        elif k == 2:
                                ak = a2
                                dk = e2dx
                        if absf(dk) > 1e-12:
                                var xr := -ak / dk
                                if dk > 0.0:
                                        lo = maxf(lo, xr)
                                else:
                                        hi = minf(hi, xr)
                        elif ak < 0.0:
                                empty = true
                                break
                if empty:
                        continue
                var i0 := maxi(minx, int(ceilf(lo - 0.5)))
                var i1 := mini(maxx, int(floorf(hi - 0.5)))
                if i0 > i1:
                        continue
                # exact edge values at the row start from the SAME A_k + dK*px
                # form the range solve used
                var px := i0 + 0.5
                var e0 := a0 + e0dx * px
                var e1 := a1 + e1dx * px
                var e2 := a2 + e2dx * px
                var d := az * (e1 * inv) + bz * (e2 * inv) + cz * (e0 * inv)
                var tu := ua.x * (e1 * inv) + ub.x * (e2 * inv) + uc.x * (e0 * inv)
                var tv := ua.y * (e1 * inv) + ub.y * (e2 * inv) + uc.y * (e0 * inv)
                var idx := j * w + i0
                for i in range(i0, i1 + 1):
                        # inside = all edges >= 0 (winding normalized above;
                        # shared-edge zeros stay covered so no seams open)
                        if e0 >= 0.0 and e1 >= 0.0 and e2 >= 0.0:
                                if d - zbuf[idx] > 1e-5 * maxf(1.0, absf(d)):
                                        if textured:
                                                var sc := _sample(dbytes, dw, dh, tu, tv)
                                                if sc.a > 0.02:
                                                        # transparent page texels never win the
                                                        # depth test - geometry behind stays visible
                                                        var o4 := idx * 4
                                                        if blend:
                                                                var sa := sc.a * alpha
                                                                bytes[o4] = _mix(bytes[o4],
                                                                                int(roundf(sc.r * 255.0)), sa)
                                                                bytes[o4 + 1] = _mix(bytes[o4 + 1],
                                                                                int(roundf(sc.g * 255.0)), sa)
                                                                bytes[o4 + 2] = _mix(bytes[o4 + 2],
                                                                                int(roundf(sc.b * 255.0)), sa)
                                                                bytes[o4 + 3] = _mix(bytes[o4 + 3],
                                                                                int(roundf(sc.a * alpha * 255.0)),
                                                                                sa)
                                                        else:
                                                                bytes[o4] = int(roundf(sc.r * 255.0))
                                                                bytes[o4 + 1] = int(roundf(sc.g * 255.0))
                                                                bytes[o4 + 2] = int(roundf(sc.b * 255.0))
                                                                bytes[o4 + 3] = int(roundf(sc.a * 255.0))
                                                        zbuf[idx] = d
                                        else:
                                                var o4c := idx * 4
                                                if blend:
                                                        bytes[o4c] = _mix(bytes[o4c], br, alpha)
                                                        bytes[o4c + 1] = _mix(bytes[o4c + 1], bg, alpha)
                                                        bytes[o4c + 2] = _mix(bytes[o4c + 2], bb, alpha)
                                                        bytes[o4c + 3] = _mix(bytes[o4c + 3], ba, alpha)
                                                else:
                                                        bytes[o4c] = br
                                                        bytes[o4c + 1] = bg
                                                        bytes[o4c + 2] = bb
                                                        bytes[o4c + 3] = 255
                                                zbuf[idx] = d
                        idx += 1
                        e0 += e0dx
                        e1 += e1dx
                        e2 += e2dx
                        d += ddx
                        tu += udx
                        tv += vdx


## Linear byte mix toward `to` by factor `f` (0..1).
static func _mix(from: int, to: int, f: float) -> int:
                return from + int(roundf(float(to - from) * f))


## Depth-tested ink line (shaded mode): wins against its own face by
## the bias, loses against anything truly nearer.
static func _raster_line(bytes: PackedByteArray,
                                zbuf: PackedFloat32Array, w: int, h: int, u: Vector3, v: Vector3,
                                n: Vector3, center: Vector2, zoom: float, a: Vector3, b: Vector3,
                                col: Color, bias: float) -> void:
                var ax := (a.dot(u) - center.x) * zoom + w * 0.5
                var ay := (-a.dot(v) - center.y) * zoom + h * 0.5
                var az := a.dot(n)
                var bx := (b.dot(u) - center.x) * zoom + w * 0.5
                var by := (-b.dot(v) - center.y) * zoom + h * 0.5
                var bz := b.dot(n)
                var steps := int(ceilf(maxf(absf(bx - ax), absf(by - ay))))
                if steps <= 0:
                                steps = 1
                var ir := int(roundf(col.r * 255.0))
                var ig := int(roundf(col.g * 255.0))
                var ib := int(roundf(col.b * 255.0))
                for k in steps + 1:
                                var f := float(k) / float(steps)
                                var x := ax + (bx - ax) * f
                                var y := ay + (by - ay) * f
                                var d: float = az + (bz - az) * f + bias
                                var i0 := int(floorf(x))
                                var j0 := int(floorf(y))
                                for nj in 2:
                                                for ni in 2:
                                                                var i := i0 + ni
                                                                var j := j0 + nj
                                                                if i < 0 or j < 0 or i >= w or j >= h:
                                                                                continue
                                                                var idx := j * w + i
                                                                if d > zbuf[idx]:
                                                                                zbuf[idx] = d
                                                                                var o := idx * 4
                                                                                bytes[o] = ir
                                                                                bytes[o + 1] = ig
                                                                                bytes[o + 2] = ib
                                                                                bytes[o + 3] = 255


## Bilinear sample of an RGBA8 byte buffer at float texel coords.
## EDGE-CLAMPED: wrapping would jump to the opposite atlas edge and
## smear a neighbouring island's palette color across the face.
static func _sample(d: PackedByteArray, iw: int, ih: int, x: float,
                                y: float) -> Color:
                if iw <= 0 or ih <= 0:
                                return Color(0, 0, 0, 1)
                var fx := x - 0.5
                var fy := y - 0.5
                var x0 := floori(fx)
                var y0 := floori(fy)
                var wx := fx - x0
                var wy := fy - y0
                var xa := clampi(x0, 0, iw - 1)
                var ya := clampi(y0, 0, ih - 1)
                var xb := clampi(x0 + 1, 0, iw - 1)
                var yb := clampi(y0 + 1, 0, ih - 1)
                var i00 := (ya * iw + xa) * 4
                var i10 := (ya * iw + xb) * 4
                var i01 := (yb * iw + xa) * 4
                var i11 := (yb * iw + xb) * 4
                var r := d[i00] * (1.0 - wx) * (1.0 - wy) \
                                                + d[i10] * wx * (1.0 - wy) \
                                                + d[i01] * (1.0 - wx) * wy \
                                                + d[i11] * wx * wy
                var g := d[i00 + 1] * (1.0 - wx) * (1.0 - wy) \
                                                + d[i10 + 1] * wx * (1.0 - wy) \
                                                + d[i01 + 1] * (1.0 - wx) * wy \
                                                + d[i11 + 1] * wx * wy
                var b := d[i00 + 2] * (1.0 - wx) * (1.0 - wy) \
                                                + d[i10 + 2] * wx * (1.0 - wy) \
                                                + d[i01 + 2] * (1.0 - wx) * wy \
                                                + d[i11 + 2] * wx * wy
                var a := d[i00 + 3] * (1.0 - wx) * (1.0 - wy) \
                                                + d[i10 + 3] * wx * (1.0 - wy) \
                                                + d[i01 + 3] * (1.0 - wx) * wy \
                                                + d[i11 + 3] * wx * wy
                # straight alpha over what is already in the buffer
                return Color(r / 255.0, g / 255.0, b / 255.0, a / 255.0)


static func _scene_diag(doc: PdDocument) -> float:
                var lo := Vector3(INF, INF, INF)
                var hi := Vector3(-INF, -INF, -INF)
                var any := false
                for o in doc.objects:
                                if o == null or not o.is_visible:
                                                continue
                                var ab: AABB = o.aabb_w()
                                lo = lo.min(ab.position)
                                hi = hi.max(ab.end)
                                any = true
                if not any:
                                return 1.0
                return maxf(0.001, (hi - lo).length())
