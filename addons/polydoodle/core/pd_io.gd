@tool
class_name PdIo
## Export & project I/O for Polydoodle: ArrayMesh, .tres, .obj (+ .mtl and
## texture PNG), .tscn, add-to-scene, and native .pdoodle project files.


static func build_mesh(o: PdPolyObj, fallback := PdPolyObj.BASE,
                both_sides := true, use_texture := true,
                pixel_filter := false, alpha_tex := false) -> ArrayMesh:
        var st := SurfaceTool.new()
        st.begin(Mesh.PRIMITIVE_TRIANGLES)
        var vc := 0
        var tex_w := 0.0
        if use_texture:
                o.ensure_uv()
                # the atlas ALWAYS has a visual: the empty texture slot
                # renders through the generated checkerboard placeholder
                # (a transparent blank when the checker is hidden)
                tex_w = float(o.atlas_size())
        # Per-object SHADE SMOOTH: average the face normals at every mesh
        # vertex so shared corners shade continuously. Flat (default) keeps
        # the hard per-face normal everywhere.
        var smooth_on: bool = o.shade_smooth
        var vnorm := {}
        if smooth_on:
                for fi2 in o.nfaces():
                        var n2 := o.face_normal_w(fi2)
                        if n2 == Vector3.ZERO:
                                continue
                        for vi in o.face_loop(fi2):
                                vnorm[vi] = (vnorm.get(vi, Vector3.ZERO) as Vector3) + n2
        for fi in o.nfaces():
                # robust triangulation: self-intersecting doodle faces come
                # out filled (union of their loops) instead of erroring
                var tr := o.face_triangulation(fi)
                var pts: PackedVector3Array = tr["verts"]
                var tris: PackedInt32Array = tr["tris"]
                if pts.size() < 3 or tris.size() < 3:
                        continue
                var n := o.face_normal_w(fi)
                if n == Vector3.ZERO:
                        continue
                var loop := o.face_loop(fi)
                for t in range(0, tris.size() - 2, 3):
                        # Godot uses CLOCKWISE winding for front faces; the
                        # triangulator emits CCW (viewed from the normal side),
                        # so reverse each triangle or CULL_BACK shows the
                        # inside of the model.
                        for k in [2, 1, 0]:
                                var nrm: Vector3 = n
                                if smooth_on:
                                        var ti: int = tris[t + k]
                                        if ti < loop.size():
                                                var acc: Vector3 = vnorm.get(
                                                        loop[ti], n)
                                                if acc.length() > 0.0001:
                                                        nrm = acc.normalized()
                                st.set_normal(nrm)
                                if tex_w > 0.0:
                                        st.set_uv(o.uv_of_world(fi, pts[tris[t + k]]))
                                else:
                                        var c := o.face_color(fi)
                                        st.set_color(fallback if c.a < 0.01 else c)
                                st.add_vertex(pts[tris[t + k]])
                                vc += 1
        if vc == 0:
                return null
        var mat := StandardMaterial3D.new()
        mat.roughness = 0.85
        mat.metallic = 0.0
        if tex_w > 0.0:
                # alpha_tex = the checker placeholder is NOT served: the
                # raw page (transparent where unpainted) is used, so the
                # material must alpha-test the holes. Otherwise the
                # checker+page composite renders opaque as always.
                mat.albedo_texture = o.get_texture(not alpha_tex)
                if alpha_tex:
                        mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
                        mat.alpha_scissor_threshold = 0.5
                # Pixel mode samples the texture NEAREST (crisp texels on
                # the model), Smooth mode keeps the filtered default.
                mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST \
                        if pixel_filter \
                        else BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
        else:
                mat.vertex_color_use_as_albedo = true
        # "Render both sides": no backface culling, ON by default
        mat.cull_mode = BaseMaterial3D.CULL_DISABLED if both_sides \
                else BaseMaterial3D.CULL_BACK
        st.set_material(mat)
        st.index()
        return st.commit()


## Godot refuses a mesh with more than 256 surfaces (and Polydoodle exports
## one surface per visible shape), so a big scene is split into several meshes
## of at most this many surfaces instead of silently losing shapes.
const MAX_MESH_SURFACES := 250


## Every mesh of an export: normally ONE; a scene with more than
## MAX_MESH_SURFACES surfaces is split into several.
static func build_document_meshes(doc: PdDocument,
                alpha_tex := false) -> Array:
        var out: Array = []
        var cur := ArrayMesh.new()
        for oi in doc.objects.size():
                var o := doc.obj(oi)
                if o == null or not o.is_visible or o.is_boolean_tool():
                        continue
                var m := build_mesh(o, PdPolyObj.BASE, doc.both_sides,
                        true, doc.tex_filter == 1, alpha_tex)
                if m == null:
                        continue
                for si in m.get_surface_count():
                        if cur.get_surface_count() >= MAX_MESH_SURFACES:
                                out.append(cur)
                                cur = ArrayMesh.new()
                        cur.add_surface_from_arrays(
                                Mesh.PRIMITIVE_TRIANGLES, m.surface_get_arrays(si))
                        cur.surface_set_material(cur.get_surface_count() - 1,
                                m.surface_get_material(si))
        if cur.get_surface_count() > 0:
                out.append(cur)
        return out


## How many meshes an export of this document produces (1 for most scenes).
static func export_chunk_count(doc: PdDocument) -> int:
        return maxi(1, build_document_meshes(doc, export_alpha_tex(doc)).size())


## File a split export's k-th mesh is written to: the first keeps `path`,
## the others get "_part2", "_part3"... before the extension.
static func chunk_path(path: String, k: int) -> String:
        if k == 0:
                return path
        return "%s_part%d.%s" % [path.get_basename(), k + 1, path.get_extension()]


## First mesh of the export (the whole export for scenes under the surface
## limit). Kept for older callers - use build_document_meshes() for exports.
static func build_document_mesh(doc: PdDocument,
                alpha_tex := false) -> ArrayMesh:
        var all := build_document_meshes(doc, alpha_tex)
        return all[0] if not all.is_empty() else null


static func _build_document_mesh_legacy(doc: PdDocument,
                alpha_tex := false) -> ArrayMesh:
        var merged := ArrayMesh.new()
        var any := false
        for oi in doc.objects.size():
                var o := doc.obj(oi)
                if o == null or not o.is_visible or o.is_boolean_tool():
                        continue
                # Apply-baked booleans: an exported model carries exactly
                # what the doc holds - cuts exist only after Apply bakes
                # them into the base, so nothing boolean-specific here
                var m := build_mesh(o, PdPolyObj.BASE, doc.both_sides,
                        true, doc.tex_filter == 1, alpha_tex)
                if m == null:
                        continue
                any = true
                for si in m.get_surface_count():
                        merged.add_surface_from_arrays(
                                Mesh.PRIMITIVE_TRIANGLES, m.surface_get_arrays(si))
                        merged.surface_set_material(merged.get_surface_count() - 1,
                                m.surface_get_material(si))
        return merged if any else null


# ---------------------------------------------------------------- obj ---
## Wavefront OBJ export with TEXTURE support:
##  - "s off" per object so importers (which default to SMOOTH shading when
##    no s-lines exist) render the flat, per-face look Polydoodle shows.
##  - Per-corner "vt" coordinates taken from each face's CURRENT sampling
##    texels (moved UVs export correctly), V flipped to OBJ's bottom-left
##    convention (Godot images are top-left).
##  - A companion .mtl with map_Kd plus the atlas saved as a PNG next to
##    the .obj (one PNG per textured object).
## Returns OK, or the FileAccess error.
static func write_obj(doc: PdDocument, path: String) -> Error:
        var f := FileAccess.open(path, FileAccess.WRITE)
        if f == null:
                return FileAccess.get_open_error()
        var mtl_name := path.get_file().get_basename() + ".mtl"
        f.store_line("# Exported by Polydoodle")
        f.store_line("# %d object(s)" % doc.objects.size())
        f.store_line("mtllib %s" % mtl_name)
        var base := 1
        var vt_base := 1
        var mats := ""                # accumulated .mtl content
        var pngs := []                # [path, Image] pairs to save
        var mid := 0
        for oi in doc.objects.size():
                var o := doc.obj(oi)
                if o == null or not o.is_visible or o.is_boolean_tool():
                        continue
                f.store_line("o %s" % o.obj_name.validate_node_name()
                        if not o.obj_name.is_empty() else "o Shape")
                # s on = smooth shading (importers average normals),
                # s off = the flat per-face look Polydoodle shows by default
                f.store_line("s on" if o.shade_smooth else "s off")
                for i in o.nverts():
                        var w: Vector3 = o.wvert(i)
                        f.store_line("v %.5f %.5f %.5f" % [w.x, w.y, w.z])
                # vt: one per face loop corner, sampling position, V flipped
                var has_tex: bool = o.tex != null
                var mat_id := ""
                if has_tex:
                        mid += 1
                        mat_id = "polydoodle_mat%d" % mid
                        f.store_line("usemtl %s" % mat_id)
                        var tex: Image = o.tex
                        var tw := float(tex.get_width())
                        var th := float(tex.get_height())
                        for fi in o.nfaces():
                                var loop: PackedInt32Array = o.face_loop(fi)
                                for k in loop.size():
                                        var t: Vector2 = o.corner_texel(fi, k)
                                        var u: float = (t.x + 0.5) / tw
                                        var vv: float = 1.0 - (t.y + 0.5) / th
                                        f.store_line("vt %.5f %.5f" % [u, vv])
                        # texture PNG next to the obj (absolute path for
                        # IO). Same bake rule as the mesh exports: the
                        # checker rides along when it is shown in the
                        # editor or "Bake Into Export" is on; otherwise the
                        # raw page (alpha 0 where unpainted) exports.
                        var png_name := "%s_%d.png" % [
                                path.get_file().get_basename(), mid]
                        mats += "newmtl %s\n" % mat_id
                        mats += "Ka 1.000 1.000 1.000\n"
                        mats += "Kd 1.000 1.000 1.000\n"
                        mats += "d 1.000\n"
                        mats += "illum 1\n"
                        mats += "map_Kd %s\n\n" % png_name
                        pngs.append([path.get_base_dir().path_join(png_name),
                                o.export_image(doc.show_checker
                                        or doc.export_checker)])
                for face in o.faces:
                        var parts := PackedStringArray(["f"])
                        for vi in face:
                                if has_tex:
                                        parts.append("%d/%d" % [base + vi, vt_base])
                                        vt_base += 1
                                else:
                                        parts.append(str(base + vi))
                        f.store_line(" ".join(parts))
                base += o.nverts()
        f.close()
        if mats != "":
                var mf := FileAccess.open(
                        path.get_base_dir().path_join(mtl_name), FileAccess.WRITE)
                if mf != null:
                        mf.store_string(mats)
                        mf.close()
                for p in pngs:
                        var gp := ProjectSettings.globalize_path(p[0])
                        (p[1] as Image).save_png(gp)
        return OK


## The export-texture rule shared by every path: the checkerboard bakes
## into the exported texture when it is shown in the editor OR the
## "Export Checkerboard" option is on; otherwise unpainted texels export
## transparent (alpha 0) and the material alpha-tests the holes.
static func export_alpha_tex(doc: PdDocument) -> bool:
        return not (doc.show_checker or doc.export_checker)


# --------------------------------------------------------------- tres ---
static func save_mesh_tres(doc: PdDocument, path: String) -> Error:
        var meshes := build_document_meshes(doc, export_alpha_tex(doc))
        if meshes.is_empty():
                return ERR_CANT_CREATE
        for k in meshes.size():
                var err := ResourceSaver.save(meshes[k], chunk_path(path, k))
                if err != OK:
                        return err
        return OK


# ------------------------------------------------- scene node naming ---
## Exported scene nodes are named after the model(s) you actually see:
##     pine-crooked (Polydoodle Model)
## One visible model -> its name; a few -> "A + B + C"; many -> "A + B + 3
## more". The bracket tells you the node is a Polydoodle model.
const NODE_TAG := "Polydoodle Model"
const NODE_LABEL_MAX := 56


## Names of the models that end up in an export: visible, not a live boolean
## tool, with geometry - the same rule build_document_mesh() applies.
static func exported_model_names(doc: PdDocument) -> Array:
        var names: Array = []
        for oi in doc.objects.size():
                var o := doc.obj(oi)
                if o == null or not o.is_visible or o.is_boolean_tool() \
                                or o.nfaces() == 0:
                        continue
                names.append(o.obj_name)
        return names


## Godot refuses . : @ / " % in node names (and the .tscn text format must
## never see a quote or backslash) - swap them for an underscore.
static func _node_safe(s: String) -> String:
        var out := ""
        for i in s.length():
                var ch := s[i]
                if ch in [".", ":", "@", "/", "\"", "%", "\\"] or ch.unicode_at(0) < 32:
                        ch = "_"
                out += ch
        return out.strip_edges()


## "pine-crooked" / "Cube + Cube 2" / "Cube + Cube 2 + 3 more"
static func model_label(doc: PdDocument) -> String:
        var names := exported_model_names(doc)
        var label := "Model"
        if names.size() == 1:
                label = names[0]
        elif names.size() > 1 and names.size() <= 3:
                label = " + ".join(names)
        elif names.size() > 3:
                label = "%s + %s + %d more" % [names[0], names[1], names.size() - 2]
        label = _node_safe(label)
        if label.length() > NODE_LABEL_MAX:
                label = label.substr(0, NODE_LABEL_MAX).strip_edges()
        return label if not label.is_empty() else "Model"


## Final node name: label, optional counter (to keep siblings unique), then
## the bracketed tag.
static func scene_node_name(label: String, counter := 1) -> String:
        var mid := label if counter <= 1 else "%s %d" % [label, counter]
        return "%s (%s)" % [mid, NODE_TAG]


# --------------------------------------------------------------- tscn ---
static func save_scene_tscn(doc: PdDocument, path: String) -> Error:
        var mesh_path := path.get_basename() + ".tres"
        var err := save_mesh_tres(doc, mesh_path)
        if err != OK:
                return err
        var chunks := export_chunk_count(doc)
        var uid := ResourceUID.create_id()
        var f := FileAccess.open(path, FileAccess.WRITE)
        if f == null:
                return FileAccess.get_open_error()
        f.store_line('[gd_scene load_steps=%d format=3 uid="%s"]' % [chunks + 1, ResourceUID.id_to_text(uid)])
        f.store_line("")
        for k in chunks:
                f.store_line('[ext_resource type="ArrayMesh" path="%s" id="%d_mesh"]' % [chunk_path(mesh_path, k), k + 1])
        f.store_line("")
        f.store_line('[node name="%s" type="MeshInstance3D"]'
                % scene_node_name(model_label(doc)))
        f.store_line('mesh = ExtResource("1_mesh")')
        # a scene over Godot's 256-surface mesh limit: the rest become child nodes
        for k in range(1, chunks):
                f.store_line("")
                f.store_line('[node name="Part %d" type="MeshInstance3D" parent="."]' % (k + 1))
                f.store_line('mesh = ExtResource("%d_mesh")' % (k + 1))
        f.close()
        return OK


# ------------------------------------------------------------ project ---
## Native .pdoodle project files: plain var_to_str text of the full state
## (avoids ResourceSaver's extension registry entirely).

static func save_project(doc: PdDocument, path: String) -> Error:
        var f := FileAccess.open(path, FileAccess.WRITE)
        if f == null:
                return FileAccess.get_open_error()
        var data := {
                "version": 1,
                "app": "polydoodle",
                "objects": doc.snapshot(),
                "bg_color": doc.bg_color,
                "grid_size": doc.grid_size,
                "grid_visible": doc.grid_visible,
                "snap_enabled": doc.snap_enabled,
                "gizmo_on": doc.gizmo_on,
                "draw_free": doc.draw_free,
                "draw_kind": doc.draw_kind,
                "paint_color": doc.paint_color,
                "paint_tool": doc.paint_tool,
                "brush_size": doc.brush_size,
                "pixel_size": doc.pixel_size,
                "recent_colors": doc.recent_colors,
                "both_sides": doc.both_sides,
                "view_shading": doc.view_shading,
                "uv_snap": doc.uv_snap,
                "tex_filter": doc.tex_filter,
                "pixel_px": doc.pixel_px,
                "gizmo_kind": doc.gizmo_kind,
                "brush_opacity": doc.brush_opacity,
                "brush_smooth": doc.brush_smooth,
                "face_lock": doc.face_lock,
                "inset_dist": doc.inset_dist,
                "hints_enabled": doc.hints_enabled,
                "show_checker": doc.show_checker,
                "export_checker": doc.export_checker,
        }
        f.store_string(var_to_str(data))
        f.close()
        return OK


## Project files only ever hold plain data. An Object(...) literal outside
## a quoted string would make str_to_var instantiate engine objects.
static func _has_object_literal(text: String) -> bool:
        if not text.contains("Object("):
                return false
        var rx := RegEx.new()
        rx.compile("\"(?:[^\"\\\\]|\\\\.)*\"")
        return rx.sub(text, "", true).contains("Object(")


static func load_project(path: String) -> PdDocument:
        var f := FileAccess.open(path, FileAccess.READ)
        if f == null:
                return null
        var text := f.get_as_text()
        f.close()
        if _has_object_literal(text):
                return null
        var parsed = str_to_var(text)
        if typeof(parsed) != TYPE_DICTIONARY:
                return null
        if typeof(parsed.get("objects", [])) != TYPE_ARRAY:
                return null
        for od in parsed.get("objects", []):
                if typeof(od) != TYPE_DICTIONARY:
                        return null
        var doc := PdDocument.new()
        doc.restore_snapshot(parsed.get("objects", []))
        doc.bg_color = parsed.get("bg_color", doc.bg_color)
        doc.grid_size = parsed.get("grid_size", doc.grid_size)
        doc.grid_visible = parsed.get("grid_visible", doc.grid_visible)
        doc.snap_enabled = parsed.get("snap_enabled", doc.snap_enabled)
        doc.gizmo_on = parsed.get("gizmo_on", doc.gizmo_on)
        doc.draw_free = parsed.get("draw_free", doc.draw_free)
        doc.draw_kind = parsed.get("draw_kind",
                "Freehand" if doc.draw_free else "Rectangle")
        doc.paint_color = parsed.get("paint_color", doc.paint_color)
        doc.paint_tool = parsed.get("paint_tool", doc.paint_tool)
        doc.brush_size = parsed.get("brush_size", doc.brush_size)
        doc.pixel_size = parsed.get("pixel_size", doc.pixel_size)
        doc.recent_colors = parsed.get("recent_colors", doc.recent_colors)
        doc.both_sides = parsed.get("both_sides", doc.both_sides)
        doc.view_shading = int(parsed.get("view_shading", doc.view_shading))
        doc.uv_snap = bool(parsed.get("uv_snap", doc.uv_snap))
        doc.tex_filter = int(parsed.get("tex_filter", doc.tex_filter))
        doc.pixel_px = int(parsed.get("pixel_px", doc.pixel_px))
        doc.gizmo_kind = int(parsed.get("gizmo_kind", doc.gizmo_kind))
        doc.brush_opacity = parsed.get("brush_opacity", doc.brush_opacity)
        doc.brush_smooth = parsed.get("brush_smooth", doc.brush_smooth)
        doc.face_lock = bool(parsed.get("face_lock", doc.face_lock))
        doc.inset_dist = float(parsed.get("inset_dist", doc.inset_dist))
        doc.hints_enabled = bool(parsed.get("hints_enabled", doc.hints_enabled))
        doc.show_checker = bool(parsed.get("show_checker", doc.show_checker))
        doc.export_checker = bool(parsed.get("export_checker", doc.export_checker))
        return doc


# ------------------------------------------------------------ session ---
## AUTOMATIC SESSION SAVE: the same state a .pdoodle project
## carries, written to user:// so the editor restores the user's models
## exactly as they were left when Polydoodle reopens. Binary store_var
## keeps the atlas bytes compact (the text .pdoodle format would inflate
## them ~4x, which is fine for an explicit save but not for autosaving).

const SESSION_PATH := "user://polydoodle_session.pdoodle"


static func session_data(doc: PdDocument) -> Dictionary:
        return {
                "version": 1,
                "app": "polydoodle_session",
                "objects": doc.snapshot(),
                "bg_color": doc.bg_color,
                "grid_size": doc.grid_size,
                "grid_visible": doc.grid_visible,
                "snap_enabled": doc.snap_enabled,
                "gizmo_on": doc.gizmo_on,
                "draw_free": doc.draw_free,
                "draw_kind": doc.draw_kind,
                "paint_color": doc.paint_color,
                "paint_tool": doc.paint_tool,
                "brush_size": doc.brush_size,
                "pixel_size": doc.pixel_size,
                "recent_colors": doc.recent_colors,
                "both_sides": doc.both_sides,
                "view_shading": doc.view_shading,
                "uv_snap": doc.uv_snap,
                "tex_filter": doc.tex_filter,
                "pixel_px": doc.pixel_px,
                "gizmo_kind": doc.gizmo_kind,
                "brush_opacity": doc.brush_opacity,
                "brush_smooth": doc.brush_smooth,
                "face_lock": doc.face_lock,
                "inset_dist": doc.inset_dist,
                "hints_enabled": doc.hints_enabled,
                "show_checker": doc.show_checker,
                "export_checker": doc.export_checker,
                "mode": doc.mode,
                "tex_edit": doc.tex_edit,
                "uv_tiling": doc.uv_tiling,
        }


## The atlas bytes dominate the session file (a 1024 atlas is 4 MB raw),
## and the autosave rewrites it often - store the texels zlib-compressed
## (the checkerboard and flat paints shrink dramatically). Raw arrays
## stay compatible with older sessions.
static func _pack_textures(d: Dictionary) -> void:
        var objects: Array = d.get("objects", [])
        for o in objects:
            var od: Dictionary = o
            if od.has("tex"):
                od["tex_z"] = (od["tex"] as PackedByteArray).compress()
                od.erase("tex")


static func _unpack_textures(d: Dictionary) -> void:
        var objects: Array = d.get("objects", [])
        for o in objects:
            var od: Dictionary = o
            if od.has("tex_z"):
                var raw := od["tex_z"] as PackedByteArray
                var w := int(od.get("texw", 0))
                if w > 0 and raw.size() > 0:
                    od["tex"] = raw.decompress(w * w * 4)
                od.erase("tex_z")


static func save_session(doc: PdDocument, path := SESSION_PATH) -> Error:
        var tmp := path + ".tmp"
        var f := FileAccess.open(tmp, FileAccess.WRITE)
        if f == null:
                return FileAccess.get_open_error()
        var d := session_data(doc)
        _pack_textures(d)
        f.store_var(d)
        var werr := f.get_error()
        f.close()
        if werr != OK:
                DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
                return werr
        return DirAccess.rename_absolute(
                ProjectSettings.globalize_path(tmp),
                ProjectSettings.globalize_path(path))


## Returns the raw session dictionary, or null when absent / corrupt.
static func load_session(path := SESSION_PATH) -> Dictionary:
        if not FileAccess.file_exists(path):
                return {}
        var f := FileAccess.open(path, FileAccess.READ)
        if f == null:
                return {}
        var parsed: Variant = f.get_var()
        f.close()
        if typeof(parsed) != TYPE_DICTIONARY:
                return {}
        var d: Dictionary = parsed
        if d.get("app", "") != "polydoodle_session":
                return {}
        _unpack_textures(d)
        return d


## Apply a session dictionary (from load_session) onto `doc`. Returns the
## number of restored objects, or -1 when the session is invalid.
static func apply_session(doc: PdDocument, d: Dictionary) -> int:
        if d.is_empty() or d.get("app", "") != "polydoodle_session":
                return -1
        doc.restore_snapshot(d.get("objects", []))
        doc.bg_color = d.get("bg_color", doc.bg_color)
        doc.grid_size = d.get("grid_size", doc.grid_size)
        doc.grid_visible = bool(d.get("grid_visible", doc.grid_visible))
        doc.snap_enabled = bool(d.get("snap_enabled", doc.snap_enabled))
        doc.gizmo_on = bool(d.get("gizmo_on", doc.gizmo_on))
        doc.draw_free = bool(d.get("draw_free", doc.draw_free))
        doc.draw_kind = d.get("draw_kind",
                "Freehand" if doc.draw_free else "Rectangle")
        doc.paint_color = d.get("paint_color", doc.paint_color)
        doc.paint_tool = d.get("paint_tool", doc.paint_tool)
        doc.brush_size = d.get("brush_size", doc.brush_size)
        doc.pixel_size = d.get("pixel_size", doc.pixel_size)
        doc.recent_colors = d.get("recent_colors", doc.recent_colors)
        doc.both_sides = bool(d.get("both_sides", doc.both_sides))
        doc.view_shading = int(d.get("view_shading", doc.view_shading))
        doc.uv_snap = bool(d.get("uv_snap", doc.uv_snap))
        doc.tex_filter = int(d.get("tex_filter", doc.tex_filter))
        doc.pixel_px = int(d.get("pixel_px", doc.pixel_px))
        doc.gizmo_kind = int(d.get("gizmo_kind", doc.gizmo_kind))
        doc.brush_opacity = d.get("brush_opacity", doc.brush_opacity)
        doc.brush_smooth = d.get("brush_smooth", doc.brush_smooth)
        doc.face_lock = bool(d.get("face_lock", doc.face_lock))
        doc.inset_dist = float(d.get("inset_dist", doc.inset_dist))
        doc.hints_enabled = bool(d.get("hints_enabled", doc.hints_enabled))
        doc.show_checker = bool(d.get("show_checker", doc.show_checker))
        doc.export_checker = bool(d.get("export_checker", doc.export_checker))
        doc.uv_tiling = bool(d.get("uv_tiling", doc.uv_tiling))
        return doc.objects.size()


# --------------------------------------------------------- add to scene ---
## A node that carries a Polydoodle model: tagged by meta, named
## "<model> (Polydoodle Model)" (an exported .tscn root carries no meta), or
## simply NAMED PolydoodleModel... by older plugin versions.
static func _is_polydoodle_node(n: Node) -> bool:
        return n is MeshInstance3D \
                and (n.has_meta("polydoodle")
                        or String(n.name).begins_with("PolydoodleModel")
                        or String(n.name).ends_with(" (%s)" % NODE_TAG))


## Is `name` a name this plugin generated (so it may be refreshed when the
## model is renamed), as opposed to one the user chose in the scene dock?
static func _is_auto_name(n: Node) -> bool:
        var nm := String(n.name)
        return nm.begins_with("PolydoodleModel") \
                or nm.ends_with(" (%s)" % NODE_TAG) \
                or (n.has_meta("polydoodle_auto_name")
                        and nm == String(n.get_meta("polydoodle_auto_name")))


## A scene over Godot's 256-surface mesh limit is exported as several meshes:
## the first lives on the model node, the rest on "Part N" children of it (so
## they share its transform). Parts from an earlier export are replaced.
static func _apply_parts(primary: MeshInstance3D, meshes: Array, scene_root: Node) -> void:
        for ch in primary.get_children():
                if ch.has_meta("polydoodle_part"):
                        primary.remove_child(ch)
                        ch.queue_free()
        for k in range(1, meshes.size()):
                var pm := MeshInstance3D.new()
                pm.name = "Part %d" % (k + 1)
                pm.mesh = meshes[k]
                pm.set_meta("polydoodle_part", true)
                primary.add_child(pm)
                pm.owner = scene_root


static func _split_note(n: int) -> String:
        if n <= 1:
                return ""
        return " The scene has more shapes than one Godot mesh can hold (256 surfaces), so it was split into %d meshes (extra \"Part\" child nodes)." % n


## Collect every Polydoodle model node under `root` (inclusive).
static func _collect_polydoodle_nodes(root: Node, out: Array) -> void:
        if _is_polydoodle_node(root):
                out.append(root)
        for c in root.get_children():
                _collect_polydoodle_nodes(c, out)


## Export the document into the current scene. The FIRST time this adds a
## node named after the visible model - "pine-crooked (Polydoodle Model)";
## every LATER export UPDATES that node in place - the mesh resource
## (geometry, UVs, material, texture) is swapped, while the node keeps its
## transform (position / rotation / scale set in the Godot editor) and its
## children. A node still carrying its generated name follows the model's
## name; a name you typed yourself is never touched. With several Polydoodle
## models in one scene the SELECTED one is updated; if the selection is
## ambiguous a new numbered node is added instead.
static func add_to_scene(doc: PdDocument) -> String:
        var scene_root := EditorInterface.get_edited_scene_root()
        if scene_root == null:
                return "Open or create a scene first (Scene > New Scene), then try again."
        var meshes := build_document_meshes(doc, export_alpha_tex(doc))
        if meshes.is_empty():
                return "Nothing to add - the document is empty."
        var mesh: ArrayMesh = meshes[0]
        var existing := []
        _collect_polydoodle_nodes(scene_root, existing)
        var target: MeshInstance3D = null
        if existing.size() == 1:
                target = existing[0]
        elif existing.size() > 1:
                # several candidates: prefer the single selected one
                var sel := EditorInterface.get_selection()
                var picked := []
                for n in sel.get_selected_nodes():
                        if _is_polydoodle_node(n):
                                picked.append(n)
                if picked.size() == 1:
                        target = picked[0]
        var label := model_label(doc)
        if target != null:
                var old_name := String(target.name)
                target.mesh = mesh
                target.owner = scene_root          # keep the node saved
                if _is_auto_name(target):
                        var par := target.get_parent()
                        var fresh := scene_node_name(label)
                        var k := 2
                        while par != null and fresh != old_name \
                                        and par.has_node(NodePath(fresh)):
                                fresh = scene_node_name(label, k)
                                k += 1
                        target.name = fresh
                        target.set_meta("polydoodle_auto_name", String(target.name))
                _apply_parts(target, meshes, scene_root)
                var sel := EditorInterface.get_selection()
                sel.clear()
                sel.add_node(target)
                EditorInterface.mark_scene_as_unsaved()
                if String(target.name) != old_name:
                        return "Updated \"%s\" in the current scene - renamed from \"%s\", position and scale kept.%s" % [
                                String(target.name), old_name, _split_note(meshes.size())]
                return "Updated \"%s\" in the current scene (position and scale kept).%s" % [old_name, _split_note(meshes.size())]
        var mi := MeshInstance3D.new()
        var name := scene_node_name(label)
        var i := 2
        while scene_root.has_node(NodePath(name)):
                name = scene_node_name(label, i)
                i += 1
        mi.name = name
        mi.mesh = mesh
        mi.set_meta("polydoodle", true)
        mi.set_meta("polydoodle_auto_name", name)
        scene_root.add_child(mi)
        mi.owner = scene_root
        _apply_parts(mi, meshes, scene_root)
        var sel2 := EditorInterface.get_selection()
        sel2.clear()
        sel2.add_node(mi)
        EditorInterface.mark_scene_as_unsaved()
        if existing.size() > 1:
                return ("Added \"%s\" to the current scene. Several Polydoodle models "
                        + "already exist - select the stale one and export again "
                        + "to update it in place.%s") % [name, _split_note(meshes.size())]
        return "Added \"%s\" to the current scene.%s" % [name, _split_note(meshes.size())]
