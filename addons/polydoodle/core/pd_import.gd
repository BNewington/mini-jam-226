@tool
class_name PdImport
extends RefCounted
## Model import: reads OBJ / glTF / FBX / Godot scene files into Polydoodle
## objects. Geometry is welded and merged into polygons, then every source
## texture is baked into the per-face island atlas.

const MAX_FACES := 5000
const SOFT_FACES := 1500
const MAX_OBJECTS := 32
const MAX_SOURCE_TRIS := 60000
const MAX_FILE_BYTES := 48 * 1024 * 1024
const MAX_TEXTURE_SIDE := 4096
const FIT_SIZE := 2.0
const SLICE_MS := 12

const DOC_EXT := ["gltf", "glb", "fbx"]
const PROJECT_EXT := ["tscn", "scn", "res", "tres", "mesh"]


static func dialog_filters() -> PackedStringArray:
        return PackedStringArray([
                "*.obj, *.gltf, *.glb, *.fbx, *.tscn, *.scn, *.res, *.tres, *.mesh ; 3D Models",
                "*.obj ; Wavefront OBJ",
                "*.gltf, *.glb ; glTF",
                "*.fbx ; FBX",
                "* ; All files"])


# ------------------------------------------------------------- yielding ---

static func _alive(host: Node) -> bool:
        return host == null or (is_instance_valid(host) and host.is_inside_tree())


## Hand control back to the editor once the time slice is used up. Returns
## false when the host went away and the work should stop.
static func _slice(host: Node, st: Dictionary) -> bool:
        if host == null:
                return true
        if Time.get_ticks_msec() - int(st["t"]) < SLICE_MS:
                return true
        if not _alive(host):
                return false
        await host.get_tree().process_frame
        st["t"] = Time.get_ticks_msec()
        return _alive(host)


static func _new_state() -> Dictionary:
        return {"t": Time.get_ticks_msec()}


static func _report(progress: Callable, f: float, text: String) -> void:
        if progress.is_valid():
                progress.call(f, text)


# -------------------------------------------------------------- loading ---

## Returns {ok, error, meshes, warnings}. `meshes` holds neutral mesh
## dictionaries (see _mesh_dict); winding is always counter-clockwise.
static func load_model(path: String, opts: Dictionary = {},
                host: Node = null, progress := Callable()) -> Dictionary:
        var out := {"ok": false, "error": "", "meshes": [],
                "warnings": [],
                "textures": bool(opts.get("textures", true))}
        if not FileAccess.file_exists(path):
                out["error"] = "File not found: %s" % path
                return out
        var f := FileAccess.open(path, FileAccess.READ)
        if f == null:
                out["error"] = "Cannot open %s (%s)" % [path.get_file(),
                        error_string(FileAccess.get_open_error())]
                return out
        var size := f.get_length()
        f.close()
        if size <= 0:
                out["error"] = "%s is empty" % path.get_file()
                return out
        if size > MAX_FILE_BYTES:
                out["error"] = "%s is too large (%d MB, limit %d MB)" % [
                        path.get_file(), size / 1048576, MAX_FILE_BYTES / 1048576]
                return out
        var ext := path.get_extension().to_lower()
        _report(progress, 0.0, "Reading %s" % path.get_file())
        if ext == "obj":
                await _load_obj(path, out, host, progress)
        elif ext in DOC_EXT:
                _load_document(path, ext, out)
        elif ext in PROJECT_EXT:
                _load_project_resource(path, out)
        else:
                out["error"] = "Unsupported file type: .%s" % ext
                return out
        if out["error"] == "" and (out["meshes"] as Array).is_empty():
                out["error"] = "No triangle meshes found in %s" % path.get_file()
        out["ok"] = out["error"] == ""
        return out


static func _mesh_dict(name: String) -> Dictionary:
        return {
                "name": name,
                "positions": PackedVector3Array(),
                "uvs": PackedVector2Array(),
                "polys": [],
                "poly_mat": PackedInt32Array(),
                "materials": [],
        }


static func _material_dict() -> Dictionary:
        return {"color": Color.WHITE, "image": null, "name": ""}


# --------------------------------------------------------------- images ---

## RGBA8 + mip chain, packaged for the baker.
static func _prep_image(src: Image) -> Variant:
        if src == null or src.is_empty():
                return null
        var img := src.duplicate() as Image
        if img.is_compressed():
                if img.decompress() != OK:
                        return null
        if img.get_format() != Image.FORMAT_RGBA8:
                img.convert(Image.FORMAT_RGBA8)
        var side := maxi(img.get_width(), img.get_height())
        if side > MAX_TEXTURE_SIDE:
                var k := float(MAX_TEXTURE_SIDE) / float(side)
                img.resize(maxi(1, int(img.get_width() * k)),
                        maxi(1, int(img.get_height() * k)), Image.INTERPOLATE_LANCZOS)
        if img.get_width() < 1 or img.get_height() < 1:
                return null
        img.generate_mipmaps()
        var levels := img.get_mipmap_count() + 1
        var offs := PackedInt32Array()
        for l in levels:
                offs.append(img.get_mipmap_offset(l))
        return {"w": img.get_width(), "h": img.get_height(),
                "data": img.get_data(), "offs": offs, "levels": levels}


static func _load_image_file(path: String) -> Variant:
        var img := Image.new()
        if img.load(path) != OK:
                return null
        return _prep_image(img)


# ------------------------------------------------------------ OBJ + MTL ---

static func _resolve_path(base_dir: String, rel: String) -> String:
        var p := rel.strip_edges().replace("\\", "/")
        if p.is_empty():
                return ""
        var absolute := p.begins_with("/") or p.begins_with("res://") \
                or p.begins_with("user://") or (p.length() > 2 and p[1] == ":")
        var full := p if absolute else base_dir.path_join(p)
        if FileAccess.file_exists(full):
                return full
        var alt := base_dir.path_join(p.get_file())
        if FileAccess.file_exists(alt):
                return alt
        return ""


## `map_Kd -s 1 1 1 file name.png` -> "file name.png".
static func _mtl_map_name(rest: String) -> String:
        var arity := {"-s": 3, "-o": 3, "-t": 3, "-mm": 2, "-bm": 1,
                "-blendu": 1, "-blendv": 1, "-cc": 1, "-clamp": 1, "-imfchan": 1,
                "-texres": 1, "-type": 1}
        var tok := rest.strip_edges().split(" ", false)
        var i := 0
        while i < tok.size():
                var t := tok[i]
                if t.begins_with("-") and arity.has(t.to_lower()):
                        i += 1 + int(arity[t.to_lower()])
                        continue
                return " ".join(tok.slice(i))
        return ""


## Parse one .mtl into `mats` (appending) and `names` (name -> index).
static func _parse_mtl(path: String, mats: Array, names: Dictionary,
                cache: Dictionary, warnings: Array, use_tex: bool) -> void:
        var text := FileAccess.get_file_as_string(path)
        var dir := path.get_base_dir()
        var cur := -1
        for raw in text.split("\n"):
                var line := raw.strip_edges().replace("\t", " ")
                if line.is_empty() or line.begins_with("#"):
                        continue
                var sp := line.find(" ")
                var cmd := (line.substr(0, sp) if sp > 0 else line).to_lower()
                var rest := line.substr(sp + 1).strip_edges() if sp > 0 else ""
                if cmd == "newmtl":
                        var m := _material_dict()
                        m["name"] = rest
                        mats.append(m)
                        cur = mats.size() - 1
                        names[rest] = cur
                elif cur < 0:
                        continue
                elif cmd == "kd":
                        var c := rest.split(" ", false)
                        if c.size() >= 3:
                                (mats[cur] as Dictionary)["color"] = Color(
                                        clampf(c[0].to_float(), 0.0, 1.0),
                                        clampf(c[1].to_float(), 0.0, 1.0),
                                        clampf(c[2].to_float(), 0.0, 1.0), 1.0)
                elif cmd == "map_kd" and use_tex:
                        var rel := _mtl_map_name(rest)
                        var full := _resolve_path(dir, rel)
                        if full.is_empty():
                                warnings.append("Texture not found: %s" % rel)
                                continue
                        if not cache.has(full):
                                cache[full] = _load_image_file(full)
                        var img: Variant = cache[full]
                        if img == null:
                                warnings.append("Texture could not be read: %s" % rel)
                        else:
                                (mats[cur] as Dictionary)["image"] = img
                                (mats[cur] as Dictionary)["color"] = Color.WHITE


static func _obj_index(tok: String, count: int) -> int:
        if tok.is_empty() or not (tok.is_valid_int()):
                return -1
        var i := tok.to_int()
        if i > 0:
                i -= 1
        elif i < 0:
                i = count + i
        else:
                return -1
        return i if i >= 0 and i < count else -1


static func _load_obj(path: String, out: Dictionary, host: Node,
                progress: Callable) -> void:
        var warnings: Array = out["warnings"]
        var use_tex: bool = bool(out.get("textures", true))
        var text := FileAccess.get_file_as_string(path)
        var lines := text.split("\n")
        text = ""
        var dir := path.get_base_dir()
        var pos := PackedVector3Array()
        var tc := PackedVector2Array()
        var cpos := PackedVector3Array()
        var cuv := PackedVector2Array()
        var corner := {}
        var mats: Array = [_material_dict()]
        var mat_names := {}
        var img_cache := {}
        var cur_mat := 0
        var buckets: Array = []
        var cur: Dictionary = {}
        var bad_faces := 0
        var st := _new_state()
        var total := lines.size()
        for li in total:
                if li % 400 == 0:
                        if not await _slice(host, st):
                                out["error"] = "Import cancelled"
                                return
                        _report(progress, 0.15 * float(li) / maxf(1.0, total),
                                "Reading %s" % path.get_file())
                var line := (lines[li] as String).strip_edges()
                if line.is_empty() or line[0] == "#":
                        continue
                line = line.replace("\t", " ")
                var sp := line.find(" ")
                if sp < 0:
                        continue
                var cmd := line.substr(0, sp)
                var rest := line.substr(sp + 1).strip_edges()
                match cmd:
                        "v":
                                var c := rest.split(" ", false)
                                if c.size() >= 3:
                                        pos.append(Vector3(c[0].to_float(), c[1].to_float(),
                                                c[2].to_float()))
                        "vt":
                                var c2 := rest.split(" ", false)
                                if c2.size() >= 2:
                                        tc.append(Vector2(c2[0].to_float(), 1.0 - c2[1].to_float()))
                                elif c2.size() == 1:
                                        tc.append(Vector2(c2[0].to_float(), 1.0))
                        "o":
                                if not cur.is_empty() and not (cur["polys"] as Array).is_empty():
                                        buckets.append(cur)
                                cur = {}
                                cur["name"] = rest
                                cur["polys"] = []
                                cur["poly_mat"] = PackedInt32Array()
                        "mtllib":
                                var mp := _resolve_path(dir, rest)
                                if mp.is_empty():
                                        warnings.append("Material library not found: %s" % rest)
                                else:
                                        _parse_mtl(mp, mats, mat_names, img_cache, warnings,
                                                use_tex)
                        "usemtl":
                                if mat_names.has(rest):
                                        cur_mat = int(mat_names[rest])
                                else:
                                        cur_mat = 0
                                        warnings.append("Unknown material: %s" % rest)
                        "f":
                                var toks := rest.split(" ", false)
                                if toks.size() < 3:
                                        bad_faces += 1
                                        continue
                                var poly := PackedInt32Array()
                                var ok := true
                                var textured := true
                                for tk in toks:
                                        var parts := tk.split("/")
                                        var vi := _obj_index(parts[0], pos.size())
                                        if vi < 0:
                                                ok = false
                                                break
                                        var ti := -1
                                        if parts.size() > 1 and parts[1] != "":
                                                ti = _obj_index(parts[1], tc.size())
                                        if ti < 0:
                                                textured = false
                                        var key: int = (vi << 32) | (ti + 1)
                                        var ci: int = int(corner.get(key, -1))
                                        if ci < 0:
                                                ci = cpos.size()
                                                corner[key] = ci
                                                cpos.append(pos[vi])
                                                cuv.append(tc[ti] if ti >= 0 else Vector2.ZERO)
                                        poly.append(ci)
                                if not ok:
                                        bad_faces += 1
                                        continue
                                if cur.is_empty():
                                        cur["name"] = path.get_file().get_basename()
                                        cur["polys"] = []
                                        cur["poly_mat"] = PackedInt32Array()
                                var mi := cur_mat
                                if not textured and (mats[mi] as Dictionary)["image"] != null:
                                        mi = _flat_variant(mats, mi)
                                (cur["polys"] as Array).append(poly)
                                var pm: PackedInt32Array = cur["poly_mat"]
                                pm.append(mi)
                                cur["poly_mat"] = pm
                                if (cur["polys"] as Array).size() > MAX_SOURCE_TRIS:
                                        out["error"] = "Model has too many faces (limit %d source polygons)" % MAX_SOURCE_TRIS
                                        return
                        _:
                                pass
        if not cur.is_empty() and not (cur["polys"] as Array).is_empty():
                buckets.append(cur)
        if bad_faces > 0:
                warnings.append("%d invalid faces were skipped" % bad_faces)
        for b in buckets:
                var m := _mesh_dict(String(b["name"]))
                m["positions"] = cpos
                m["uvs"] = cuv
                m["polys"] = b["polys"]
                m["poly_mat"] = b["poly_mat"]
                m["materials"] = mats
                (out["meshes"] as Array).append(m)


## A copy of material `idx` without its texture, for faces that carry no UVs.
static func _flat_variant(mats: Array, idx: int) -> int:
        var src: Dictionary = mats[idx]
        for i in mats.size():
                var m: Dictionary = mats[i]
                if m["image"] == null and m["name"] == "%s#flat" % src["name"]:
                        return i
        var v := _material_dict()
        v["name"] = "%s#flat" % src["name"]
        v["color"] = Color(0.8, 0.8, 0.8, 1.0)
        mats.append(v)
        return mats.size() - 1


# ----------------------------------------------- glTF / FBX / scene files ---

static func _load_document(path: String, ext: String, out: Dictionary) -> void:
        var doc: GLTFDocument
        var state: GLTFState
        if ext == "fbx":
                if not ClassDB.class_exists("FBXDocument"):
                        out["error"] = "FBX import is not available in this Godot build"
                        return
                doc = ClassDB.instantiate("FBXDocument") as GLTFDocument
                state = ClassDB.instantiate("FBXState") as GLTFState
        else:
                doc = GLTFDocument.new()
                state = GLTFState.new()
        # keep embedded textures in memory: the editor default extracts them to
        # image files next to the model and then tries to import those
        var mode_prop := "handle_binary_image_mode" if "handle_binary_image_mode" in state \
                else "handle_binary_image"
        state.set(mode_prop, GLTFState.HANDLE_BINARY_EMBED_AS_UNCOMPRESSED)
        var err := doc.append_from_file(path, state, 0, path.get_base_dir())
        if err != OK:
                var hint := ""
                if ext == "gltf":
                        hint = ". A .gltf needs its .bin and texture files in the same folder; a single .glb has everything inside"
                out["error"] = "Could not read %s (%s)%s" % [path.get_file(),
                        error_string(err), hint]
                return
        var root := doc.generate_scene(state)
        if root == null:
                out["error"] = "Could not build a scene from %s" % path.get_file()
                return
        _collect_scene(root, out)
        root.free()


static func _load_project_resource(path: String, out: Dictionary) -> void:
        if not path.begins_with("res://"):
                out["error"] = "Scene and mesh resources must be inside the project"
                return
        var res := ResourceLoader.load(path)
        if res == null:
                out["error"] = "Could not load %s" % path.get_file()
                return
        if res is PackedScene:
                var root := (res as PackedScene).instantiate()
                if root == null:
                        out["error"] = "Could not instantiate %s" % path.get_file()
                        return
                _collect_scene(root, out)
                root.free()
        elif res is Mesh:
                var cache := {}
                var m := _extract_mesh(path.get_file().get_basename(), res as Mesh,
                        Transform3D.IDENTITY, null, out, cache)
                if not m.is_empty():
                        (out["meshes"] as Array).append(m)
        else:
                out["error"] = "%s does not contain a mesh" % path.get_file()


static func _collect_scene(root: Node, out: Dictionary) -> void:
        var found: Array = []
        _walk(root, found)
        var cache := {}
        for node in found:
                var n3 := node as Node3D
                var m: Dictionary
                if node is MeshInstance3D:
                        var inst := node as MeshInstance3D
                        m = _extract_mesh(String(inst.name), inst.mesh, _tree_xform(inst),
                                inst, out, cache)
                else:
                        # the editor's glTF / FBX loaders emit import-time mesh nodes
                        var im: ImporterMesh = node.get("mesh")
                        var baked := im.get_mesh()
                        if baked == null:
                                continue
                        m = _extract_mesh(String(n3.name), baked, _tree_xform(n3), null,
                                out, cache)
                if not m.is_empty():
                        (out["meshes"] as Array).append(m)


static func _walk(n: Node, found: Array) -> void:
        if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
                found.append(n)
        elif n.get_class() == "ImporterMeshInstance3D" and n.get("mesh") != null:
                found.append(n)
        for c in n.get_children():
                _walk(c, found)


static func _tree_xform(n: Node3D) -> Transform3D:
        var xf := n.transform
        var p := n.get_parent()
        while p is Node3D:
                xf = (p as Node3D).transform * xf
                p = p.get_parent()
        return xf


static func _surface_material(mesh: Mesh, mi: MeshInstance3D, s: int,
                cache: Dictionary, use_tex: bool) -> Dictionary:
        var m := _material_dict()
        var mat: Material = null
        if mi != null:
                mat = mi.get_active_material(s)
        else:
                mat = mesh.surface_get_material(s)
        if mat is BaseMaterial3D:
                var b := mat as BaseMaterial3D
                m["color"] = b.albedo_color
                m["name"] = b.resource_name
                m["uv_scale"] = Vector2(b.uv1_scale.x, b.uv1_scale.y)
                m["uv_offset"] = Vector2(b.uv1_offset.x, b.uv1_offset.y)
                var t := b.albedo_texture
                if t != null and use_tex:
                        var key := t.get_instance_id()
                        if not cache.has(key):
                                cache[key] = _prep_image(t.get_image())
                        m["image"] = cache[key]
        return m


static func _extract_mesh(name: String, mesh: Mesh, xf: Transform3D,
                mi: MeshInstance3D, out: Dictionary, cache: Dictionary) -> Dictionary:
        var m := _mesh_dict(name)
        var warnings: Array = out["warnings"]
        var use_tex: bool = bool(out.get("textures", true))
        var positions := PackedVector3Array()
        var uvs := PackedVector2Array()
        var polys: Array = []
        var pmat := PackedInt32Array()
        var mats: Array = []
        var tri_total := 0
        for s in mesh.get_surface_count():
                if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(s) \
                                != Mesh.PRIMITIVE_TRIANGLES:
                        warnings.append("%s: non-triangle surface skipped" % name)
                        continue
                var arr := mesh.surface_get_arrays(s)
                var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
                if v.is_empty():
                        continue
                var uv := PackedVector2Array()
                if arr[Mesh.ARRAY_TEX_UV] != null:
                        uv = arr[Mesh.ARRAY_TEX_UV]
                var has_uv := uv.size() == v.size()
                var idx := PackedInt32Array()
                if arr[Mesh.ARRAY_INDEX] != null:
                        idx = arr[Mesh.ARRAY_INDEX]
                else:
                        idx.resize(v.size())
                        for i in v.size():
                                idx[i] = i
                tri_total += idx.size() / 3
                if tri_total > MAX_SOURCE_TRIS:
                        out["error"] = "Model has too many triangles (limit %d)" % MAX_SOURCE_TRIS
                        return {}
                var mat := _surface_material(mesh, mi, s, cache, use_tex)
                var sc: Vector2 = mat.get("uv_scale", Vector2.ONE)
                var off: Vector2 = mat.get("uv_offset", Vector2.ZERO)
                if not has_uv:
                        mat["image"] = null
                var base := positions.size()
                for i in v.size():
                        positions.append(xf * v[i])
                        uvs.append(uv[i] * sc + off if has_uv else Vector2.ZERO)
                var mi_idx := mats.size()
                mats.append(mat)
                for t in range(0, idx.size() - 2, 3):
                        # engine front faces are clockwise; flip to counter-clockwise
                        polys.append(PackedInt32Array([base + idx[t], base + idx[t + 2],
                                base + idx[t + 1]]))
                        pmat.append(mi_idx)
        if polys.is_empty():
                return {}
        m["positions"] = positions
        m["uvs"] = uvs
        m["polys"] = polys
        m["poly_mat"] = pmat
        m["materials"] = mats
        return m


# ------------------------------------------------------------- building ---

## Turn a loaded model into Polydoodle objects. Returns
## {ok, error, objects, warnings, faces}.
static func build(model: Dictionary, opts: Dictionary, host: Node = null,
                progress := Callable()) -> Dictionary:
        var warnings: Array = (model["warnings"] as Array).duplicate()
        var out := {"ok": false, "error": "", "objects": [], "warnings": warnings,
                "faces": 0}
        var meshes: Array = model["meshes"]
        if meshes.size() > MAX_OBJECTS:
                warnings.append("%d meshes found; only the first %d were imported" % [
                        meshes.size(), MAX_OBJECTS])
                meshes = meshes.slice(0, MAX_OBJECTS)
        var st := _new_state()
        var preps: Array = []
        var faces := 0
        for m in meshes:
                var prep := _prepare(m as Dictionary, opts, warnings)
                if prep.is_empty():
                        continue
                faces += (prep["loops"] as Array).size()
                if faces > MAX_FACES:
                        out["error"] = "The model has %d faces; the limit is %d. Reduce the polygon count in your 3D software and try again." % [faces, MAX_FACES]
                        return out
                preps.append(prep)
                if not await _slice(host, st):
                        out["error"] = "Import cancelled"
                        return out
        if preps.is_empty():
                out["error"] = "Nothing to import: every face was degenerate"
                return out
        if faces > SOFT_FACES:
                warnings.append("Large model (%d faces): painting and editing will be slower than usual. Models under %d faces stay fastest." % [faces, SOFT_FACES])
        var center := Vector3.ZERO
        var scale := 1.0
        if bool(opts.get("fit", true)):
                var lo := Vector3(INF, INF, INF)
                var hi := Vector3(-INF, -INF, -INF)
                for prep in preps:
                        for v in (prep["verts"] as PackedVector3Array):
                                lo = lo.min(v)
                                hi = hi.max(v)
                var ext := hi - lo
                var side := maxf(ext.x, maxf(ext.y, ext.z))
                if side < 1e-9:
                        out["error"] = "The model has no size"
                        return out
                scale = FIT_SIZE / side
                center = (lo + hi) * 0.5
        var objects: Array = []
        var done := 0
        for prep in preps:
                var f0 := 0.2 + 0.8 * float(done) / float(faces)
                var f1 := 0.2 + 0.8 * float(done + (prep["loops"] as Array).size()) / float(faces)
                var obj: PdPolyObj = await _make_object(prep as Dictionary, center,
                        scale, opts, host, st, progress, f0, f1)
                if obj == null:
                        out["error"] = "Import cancelled"
                        return out
                objects.append(obj)
                done += (prep["loops"] as Array).size()
        _report(progress, 1.0, "Done")
        out["objects"] = objects
        out["faces"] = faces
        out["ok"] = true
        return out


static func _convex_quad(verts: PackedVector3Array, q: PackedInt32Array,
                n: Vector3) -> bool:
        for i in 4:
                var p0 := verts[q[i]]
                var p1 := verts[q[(i + 1) % 4]]
                var p2 := verts[q[(i + 2) % 4]]
                var e0 := p1 - p0
                var e1 := p2 - p1
                if e0.cross(e1).dot(n) <= 1e-6 * e0.length() * e1.length():
                        return false
        return true


## Weld coincident vertices, drop degenerate faces, merge coplanar triangle
## pairs into quads. Positions stay in source units (fitted later).
static func _prepare(m: Dictionary, opts: Dictionary,
                warnings: Array) -> Dictionary:
        var positions: PackedVector3Array = m["positions"]
        var uvs: PackedVector2Array = m["uvs"]
        var polys: Array = m["polys"]
        var pmat: PackedInt32Array = m["poly_mat"]
        var lo := Vector3(INF, INF, INF)
        var hi := Vector3(-INF, -INF, -INF)
        for poly in polys:
                for ci in (poly as PackedInt32Array):
                        var p := positions[ci]
                        if p.is_finite():
                                lo = lo.min(p)
                                hi = hi.max(p)
        var diag := (hi - lo).length()
        if not is_finite(diag) or diag <= 0.0:
                return {}
        var inv := 1.0 / maxf(diag * 1e-5, 1e-9)
        var min_area := 1e-10 * diag * diag
        var weld := {}
        var verts := PackedVector3Array()
        var loops: Array = []
        var luv: Array = []
        var lmat := PackedInt32Array()
        var lnrm := PackedVector3Array()
        var skipped := 0
        var duplicates := 0
        var seen_faces := {}
        for pi in polys.size():
                var poly: PackedInt32Array = polys[pi]
                var keys: Array = []
                var pts := PackedVector3Array()
                var cuv := PackedVector2Array()
                var finite := true
                for ci in poly:
                        var p := positions[ci]
                        if not p.is_finite():
                                finite = false
                                break
                        var key := Vector3i(roundi(p.x * inv), roundi(p.y * inv),
                                roundi(p.z * inv))
                        if not keys.is_empty() and keys[keys.size() - 1] == key:
                                continue
                        keys.append(key)
                        pts.append(p)
                        cuv.append(uvs[ci] if ci < uvs.size() else Vector2.ZERO)
                if not finite:
                        skipped += 1
                        continue
                if keys.size() > 1 and keys[0] == keys[keys.size() - 1]:
                        keys.pop_back()
                        pts.remove_at(pts.size() - 1)
                        cuv.remove_at(cuv.size() - 1)
                if keys.size() < 3:
                        skipped += 1
                        continue
                var uniq := {}
                for k in keys:
                        uniq[k] = true
                if uniq.size() != keys.size():
                        skipped += 1
                        continue
                var nrm := Vector3.ZERO
                for i in pts.size():
                        var a := pts[i]
                        var b := pts[(i + 1) % pts.size()]
                        nrm += Vector3((a.y - b.y) * (a.z + b.z),
                                (a.z - b.z) * (a.x + b.x), (a.x - b.x) * (a.y + b.y))
                if nrm.length() * 0.5 < min_area:
                        skipped += 1
                        continue
                var loop := PackedInt32Array()
                for i in keys.size():
                        var vi: int = int(weld.get(keys[i], -1))
                        if vi < 0:
                                vi = verts.size()
                                weld[keys[i]] = vi
                                verts.append(pts[i])
                        loop.append(vi)
                # an identical face listed twice would z-fight: keep the first only
                var first := 0
                for i in loop.size():
                        if loop[i] < loop[first]:
                                first = i
                var canon := ""
                for i in loop.size():
                        canon += "%d," % loop[(first + i) % loop.size()]
                if seen_faces.has(canon):
                        duplicates += 1
                        continue
                seen_faces[canon] = true
                loops.append(loop)
                luv.append(cuv)
                lmat.append(pmat[pi] if pi < pmat.size() else 0)
                lnrm.append(nrm.normalized())
        if skipped > 0:
                warnings.append("%s: %d degenerate faces were skipped" % [m["name"], skipped])
        if duplicates > 0:
                warnings.append("%s: %d duplicate faces were removed" % [m["name"], duplicates])
        # coincident faces with OPPOSITE winding (a face sitting exactly on its
        # own reversed twin): internal walls between touching parts, or the two
        # sides of a double-sided sheet - both z-fight in the viewport
        if loops.size() > 1:
                var rp := _resolve_coincident_pairs(verts, loops, diag, (lo + hi) * 0.5)
                if rp["removed"] > 0:
                        var dead: PackedByteArray = rp["dead"]
                        var nl: Array = []
                        var nu: Array = []
                        var nm := PackedInt32Array()
                        var nn := PackedVector3Array()
                        for f in loops.size():
                                if dead[f] != 0:
                                        continue
                                nl.append(loops[f])
                                nu.append(luv[f])
                                nm.append(lmat[f])
                                nn.append(lnrm[f])
                        loops = nl
                        luv = nu
                        lmat = nm
                        lnrm = nn
                        if int(rp["internal"]) > 0:
                                warnings.append("%s: %d hidden internal faces (where parts touch face to face) were removed" % [m["name"], int(rp["internal"])])
                        if int(rp["sheets"]) > 0:
                                warnings.append("%s: %d double-sided faces were reduced to a single face" % [m["name"], int(rp["sheets"])])
        if loops.is_empty():
                return {}
        var f_loops: Array = []
        var f_uv: Array = []
        var f_src: Array = []
        var f_mat := PackedInt32Array()
        var merge := bool(opts.get("merge", true))
        var edge := {}
        if merge:
                for f in loops.size():
                        var l: PackedInt32Array = loops[f]
                        if l.size() != 3:
                                continue
                        for e in 3:
                                var ek: int = (l[e] << 32) | l[(e + 1) % 3]
                                if not edge.has(ek):
                                        edge[ek] = f
        var used := PackedByteArray()
        used.resize(loops.size())
        for f in loops.size():
                if used[f] != 0:
                        continue
                used[f] = 1
                var l2: PackedInt32Array = loops[f]
                var merged := false
                if merge and l2.size() == 3:
                        for e in 3:
                                var a := l2[e]
                                var b := l2[(e + 1) % 3]
                                var c := l2[(e + 2) % 3]
                                var u: int = int(edge.get((b << 32) | a, -1))
                                if u < 0 or u == f or used[u] != 0 or lmat[u] != lmat[f]:
                                        continue
                                if lnrm[f].dot(lnrm[u]) < 0.9999:
                                        continue
                                var lu: PackedInt32Array = loops[u]
                                var q := -1
                                for k in 3:
                                        if lu[k] != a and lu[k] != b:
                                                q = lu[k]
                                if q < 0:
                                        continue
                                var quad := PackedInt32Array([a, q, b, c])
                                if not _convex_quad(verts, quad, lnrm[f]):
                                        continue
                                f_loops.append(quad)
                                f_uv.append(null)
                                f_mat.append(lmat[f])
                                f_src.append([_tri_src(verts, l2, luv[f]),
                                        _tri_src(verts, lu, luv[u])])
                                used[u] = 1
                                merged = true
                                break
                if not merged:
                        f_loops.append(l2)
                        f_uv.append(luv[f])
                        f_mat.append(lmat[f])
                        f_src.append(null)
        return {"name": String(m["name"]), "verts": verts, "loops": f_loops,
                "cuv": f_uv, "src": f_src, "mat": f_mat,
                "materials": m["materials"]}


# ------------------------------------------------- coincident face pairs ---
static func _ring_key(loop: PackedInt32Array) -> String:
        var first := 0
        for i in loop.size():
                if loop[i] < loop[first]:
                        first = i
        var key := ""
        for i in loop.size():
                key += "%d," % loop[(first + i) % loop.size()]
        return key


static func _reversed_loop(loop: PackedInt32Array) -> PackedInt32Array:
        var r := PackedInt32Array()
        r.resize(loop.size())
        for i in loop.size():
                r[i] = loop[loop.size() - 1 - i]
        return r


## Find every face whose reversed twin (same vertices, opposite winding) is also
## present and decide what each pair is by ray-casting AWAY from the pair on
## both sides (odd crossings = inside a solid):
##   solid on BOTH sides  -> internal wall between touching parts: drop both
##   air on both sides    -> double-sided sheet: keep one face
##   solid on ONE side    -> keep the face that points to the air
## Returns {dead: PackedByteArray, removed, internal, sheets}.
static func _resolve_coincident_pairs(verts: PackedVector3Array, loops: Array,
                diag: float, center: Vector3) -> Dictionary:
        var n := loops.size()
        var dead := PackedByteArray()
        dead.resize(n)
        var out := {"dead": dead, "removed": 0, "internal": 0, "sheets": 0}
        var fwd := {}
        for i in n:
                fwd[_ring_key(loops[i])] = i
        var pairs: Array = []
        for i in n:
                var j: int = int(fwd.get(_ring_key(_reversed_loop(loops[i])), -1))
                if j > i:
                        pairs.append([i, j])
        if pairs.is_empty():
                return out
        # triangle soup of every face for the ray tests
        var tv := PackedVector3Array()
        for f in n:
                var l: PackedInt32Array = loops[f]
                for k in range(1, l.size() - 1):
                        tv.append(verts[l[0]])
                        tv.append(verts[l[k]])
                        tv.append(verts[l[k + 1]])
        var nt := tv.size() / 3
        var cells := clampi(roundi(pow(float(nt), 1.0 / 3.0) * 1.5), 3, 48)
        var cs := maxf(diag / float(cells), 1e-9)
        var grid := {}
        for t in nt:
                var a := tv[t * 3]
                var b := tv[t * 3 + 1]
                var c := tv[t * 3 + 2]
                var mn := a.min(b).min(c)
                var mx := a.max(b).max(c)
                var c0 := Vector3i(floori(mn.x / cs), floori(mn.y / cs), floori(mn.z / cs))
                var c1 := Vector3i(floori(mx.x / cs), floori(mx.y / cs), floori(mx.z / cs))
                for x in range(c0.x, c1.x + 1):
                        for y in range(c0.y, c1.y + 1):
                                for z in range(c0.z, c1.z + 1):
                                        var k := Vector3i(x, y, z)
                                        var arr: PackedInt32Array = grid.get(k, PackedInt32Array())
                                        arr.append(t)
                                        grid[k] = arr
        var eps := diag * 2e-4
        # Ray-classifying a pair costs ~6 ray walks. The importer runs without
        # yielding, so past this many pairs (huge double-sided foliage sets) the
        # remaining ones are simply reduced to their outward face.
        var seen_limit := 2500
        var stamps := PackedInt32Array()
        stamps.resize(nt)
        var ray_id := [0]
        var handled := 0
        for pr in pairs:
                var fi: int = pr[0]
                var gi: int = pr[1]
                var lp: PackedInt32Array = loops[fi]
                var cen := Vector3.ZERO
                for v in lp:
                        cen += verts[v]
                cen /= float(lp.size())
                var nrm := Vector3.ZERO
                for k in range(1, lp.size() - 1):
                        nrm += (verts[lp[k]] - verts[lp[0]]).cross(verts[lp[k + 1]] - verts[lp[0]])
                if nrm.length_squared() < 1e-30:
                        dead[gi] = 1
                        out["removed"] += 1
                        continue
                nrm = nrm.normalized()
                handled += 1
                if handled > seen_limit:
                        if nrm.dot(cen - center) >= 0.0:
                                dead[gi] = 1
                        else:
                                dead[fi] = 1
                        out["removed"] += 1
                        out["sheets"] += 1
                        continue
                # inside the solid on the side face fi points to / its back side
                var in_front := _inside_by_rays(cen + nrm * eps, nrm, grid, cs, tv, diag,
                                stamps, ray_id)
                var in_back := _inside_by_rays(cen - nrm * eps, -nrm, grid, cs, tv, diag,
                                stamps, ray_id)
                if in_front and in_back:
                        dead[fi] = 1
                        dead[gi] = 1
                        out["removed"] += 2
                        out["internal"] += 2
                elif in_back and not in_front:
                        dead[gi] = 1        # fi faces the air, gi is its inward copy
                        out["removed"] += 1
                        out["sheets"] += 1
                elif in_front and not in_back:
                        dead[fi] = 1
                        out["removed"] += 1
                        out["sheets"] += 1
                else:
                        # A SHEET (air on both sides), e.g. a double-sided cone or
                        # leaf: one side is enough, and it must be the OUTWARD one -
                        # the face looking away from the model's centre. (Keeping
                        # "whichever came first" kept the inside copy for half of
                        # them, in the inside colour.)
                        if nrm.dot(cen - center) >= 0.0:
                                dead[gi] = 1
                        else:
                                dead[fi] = 1
                        out["removed"] += 1
                        out["sheets"] += 1
        return out


## Odd number of surface crossings along a ray = the point is inside a solid.
## Two slightly tilted rays; a third one only breaks a tie (a ray can graze an
## edge and double count, so a single ray is not trustworthy).
static func _inside_by_rays(p: Vector3, dir: Vector3, grid: Dictionary,
                cs: float, tv: PackedVector3Array, diag: float,
                stamps: PackedInt32Array, ray_id: Array) -> bool:
        var t1 := dir.cross(Vector3.UP if absf(dir.y) < 0.9 else Vector3.RIGHT).normalized()
        var t2 := dir.cross(t1).normalized()
        var jits := [Vector2(0.07, 0.05), Vector2(-0.06, 0.08), Vector2(0.03, -0.09)]
        var votes := 0
        for r in 3:
                if r == 2 and (votes == 0 or votes == 2):
                        break          # the first two rays already agree
                var jit: Vector2 = jits[r]
                var d: Vector3 = (dir + t1 * jit.x + t2 * jit.y).normalized()
                ray_id[0] += 1
                var id: int = ray_id[0]
                var hits := 0
                for ck in PdBoolClean._cells_on_segment(p, p + d * diag * 1.5, cs):
                        var lst = grid.get(ck)
                        if lst == null:
                                continue
                        for t in (lst as PackedInt32Array):
                                if stamps[t] == id:
                                        continue
                                stamps[t] = id
                                if Geometry3D.ray_intersects_triangle(p, d, tv[t * 3],
                                                tv[t * 3 + 1], tv[t * 3 + 2]) != null:
                                        hits += 1
                if hits % 2 == 1:
                        votes += 1
        return votes >= 2


## One source triangle: [positions(3), uvs(3)].
static func _tri_src(verts: PackedVector3Array, loop: PackedInt32Array,
                uv: PackedVector2Array) -> Array:
        return [PackedVector3Array([verts[loop[0]], verts[loop[1]], verts[loop[2]]]),
                PackedVector2Array([uv[0], uv[1], uv[2]])]


static func _is_white(c: Color) -> bool:
        return c.r > 0.998 and c.g > 0.998 and c.b > 0.998 and c.a > 0.998


static func _make_object(prep: Dictionary, center: Vector3, scale: float,
                opts: Dictionary, host: Node, st: Dictionary, progress: Callable,
                f0: float, f1: float) -> PdPolyObj:
        var obj := PdPolyObj.new()
        obj.obj_name = String(prep["name"])
        var src_verts: PackedVector3Array = prep["verts"]
        var verts := PackedVector3Array()
        verts.resize(src_verts.size())
        for i in src_verts.size():
                verts[i] = (src_verts[i] - center) * scale
        obj.verts = verts
        obj.faces = prep["loops"]
        var mats: Array = prep["materials"]
        var fmat: PackedInt32Array = prep["mat"]
        var paint := false
        var max_side := 0
        for fi in fmat.size():
                var mt: Dictionary = mats[fmat[fi]] if fmat[fi] < mats.size() else _material_dict()
                var img: Variant = mt["image"]
                if img != null:
                        paint = true
                        max_side = maxi(max_side, maxi(int((img as Dictionary)["w"]),
                                int((img as Dictionary)["h"])))
                elif not _is_white(mt["color"]):
                        paint = true
        var atlas := 256
        if max_side > 512:
                atlas = 1024
        elif max_side > 256:
                atlas = 512
        obj.pack_for_import(atlas)
        if paint:
                var ok := await _bake(obj, prep, center, scale, host, st, progress,
                        f0, f1)
                if not ok:
                        return null
        return obj


# --------------------------------------------------------------- baking ---

## Coefficients that give a texel's source UV: for each source triangle the
## barycentric weights and UV are affine in the texel index, so the inner
## loop only evaluates a few multiply-adds per texel.
static func _sampler(obj: PdPolyObj, fi: int, prep: Dictionary,
                center: Vector3, scale: float, mat: Dictionary) -> Dictionary:
        var tris: Array = []
        var src: Variant = (prep["src"] as Array)[fi]
        var loop: PackedInt32Array = obj.faces[fi]
        if src != null:
                for t in (src as Array):
                        var p: PackedVector3Array = t[0]
                        tris.append([PackedVector3Array([(p[0] - center) * scale,
                                (p[1] - center) * scale, (p[2] - center) * scale]), t[1]])
        else:
                var cuv: PackedVector2Array = (prep["cuv"] as Array)[fi]
                if loop.size() == 3:
                        tris.append([PackedVector3Array([obj.verts[loop[0]],
                                obj.verts[loop[1]], obj.verts[loop[2]]]), cuv])
                else:
                        var tr := obj.face_triangulation(fi)
                        var tv: PackedVector3Array = tr["verts"]
                        var ti: PackedInt32Array = tr["tris"]
                        var corner_of := PackedInt32Array()
                        for k in tv.size():
                                var best := 0
                                var bd := INF
                                for j in loop.size():
                                        var d := obj.verts[loop[j]].distance_squared_to(tv[k])
                                        if d < bd:
                                                bd = d
                                                best = j
                                corner_of.append(best)
                        for t in range(0, ti.size() - 2, 3):
                                tris.append([PackedVector3Array([tv[ti[t]], tv[ti[t + 1]],
                                        tv[ti[t + 2]]]), PackedVector2Array([
                                        cuv[corner_of[ti[t]]], cuv[corner_of[ti[t + 1]]],
                                        cuv[corner_of[ti[t + 2]]]])])
        var img: Variant = mat["image"]
        var tint: Color = mat["color"]
        var p00 := obj._planar_world_of_local2(fi, obj._texel_local2(fi, 0.5, 0.5))
        var px := obj._planar_world_of_local2(fi, obj._texel_local2(fi, 1.5, 0.5)) - p00
        var py := obj._planar_world_of_local2(fi, obj._texel_local2(fi, 0.5, 1.5)) - p00
        var coef := PackedFloat64Array()
        var nt := 0
        for t in tris:
                var tp: PackedVector3Array = t[0]
                var tu: PackedVector2Array = t[1]
                var a := tp[0]
                var v0 := tp[1] - a
                var v1 := tp[2] - a
                var d00 := v0.dot(v0)
                var d01 := v0.dot(v1)
                var d11 := v1.dot(v1)
                var den := d00 * d11 - d01 * d01
                if absf(den) < 1e-30:
                        continue
                var q := p00 - a
                var du := tu[1] - tu[0]
                var dv := tu[2] - tu[0]
                var w1c := (d11 * q.dot(v0) - d01 * q.dot(v1)) / den
                var w1x := (d11 * px.dot(v0) - d01 * px.dot(v1)) / den
                var w1y := (d11 * py.dot(v0) - d01 * py.dot(v1)) / den
                var w2c := (d00 * q.dot(v1) - d01 * q.dot(v0)) / den
                var w2x := (d00 * px.dot(v1) - d01 * px.dot(v0)) / den
                var w2y := (d00 * py.dot(v1) - d01 * py.dot(v0)) / den
                var lvl := 0.0
                if img != null:
                        # source texels covered by one atlas texel -> mip level
                        var uvx := du.x * w1x + dv.x * w2x
                        var uvy := du.x * w1y + dv.x * w2y
                        var vvx := du.y * w1x + dv.y * w2x
                        var vvy := du.y * w1y + dv.y * w2y
                        var ratio := sqrt(absf(uvx * vvy - uvy * vvx)
                                * float((img as Dictionary)["w"]) * float((img as Dictionary)["h"]))
                        if ratio > 1.0:
                                lvl = clampf(roundf(log(ratio) / log(2.0)), 0.0,
                                        float(int((img as Dictionary)["levels"]) - 1))
                coef.append_array(PackedFloat64Array([w1c, w1x, w1y, w2c, w2x, w2y,
                        tu[0].x, tu[0].y, du.x, du.y, dv.x, dv.y, lvl]))
                nt += 1
        return {"coef": coef, "nt": nt, "img": img, "tint": tint}


static func _run(buf: PackedByteArray, occ: PackedByteArray, iw: int,
                ty: int, a: int, b: int, sam: Dictionary, ring: bool,
                acc: PackedFloat64Array, ai: int) -> void:
        var coef: PackedFloat64Array = sam["coef"]
        var nt: int = sam["nt"]
        var tint: Color = sam["tint"]
        var img: Variant = sam["img"]
        var idata := PackedByteArray()
        var offs := PackedInt32Array()
        var iw0 := 0
        var ih0 := 0
        if img != null:
                idata = (img as Dictionary)["data"]
                offs = (img as Dictionary)["offs"]
                iw0 = int((img as Dictionary)["w"])
                ih0 = int((img as Dictionary)["h"])
        var fr := int(tint.r * 255.0 + 0.5)
        var fg := int(tint.g * 255.0 + 0.5)
        var fb := int(tint.b * 255.0 + 0.5)
        var fa := int(tint.a * 255.0 + 0.5)
        for tx in range(a, b + 1):
                var o := ty * iw + tx
                if ring and occ[o] != 0:
                        continue
                var o4 := o * 4
                if img == null:
                        buf[o4] = fr
                        buf[o4 + 1] = fg
                        buf[o4 + 2] = fb
                        buf[o4 + 3] = fa
                        occ[o] = 1
                        if not ring:
                                acc[ai] += tint.r
                                acc[ai + 1] += tint.g
                                acc[ai + 2] += tint.b
                                acc[ai + 3] += 1.0
                        continue
                var ti := 0
                var bw1 := 0.0
                var bw2 := 0.0
                var bm := -1e30
                for t in nt:
                        var c := t * 13
                        var w1 := coef[c] + coef[c + 1] * tx + coef[c + 2] * ty
                        var w2 := coef[c + 3] + coef[c + 4] * tx + coef[c + 5] * ty
                        var m := minf(1.0 - w1 - w2, minf(w1, w2))
                        if m > bm:
                                bm = m
                                ti = t
                                bw1 = w1
                                bw2 = w2
                        if m >= -1e-4:
                                break
                if bm < 0.0:
                        bw1 = clampf(bw1, 0.0, 1.0)
                        bw2 = clampf(bw2, 0.0, 1.0)
                        var s := bw1 + bw2
                        if s > 1.0:
                                bw1 /= s
                                bw2 /= s
                var c2 := ti * 13
                var u: float = coef[c2 + 6] + bw1 * coef[c2 + 8] + bw2 * coef[c2 + 10]
                var v: float = coef[c2 + 7] + bw1 * coef[c2 + 9] + bw2 * coef[c2 + 11]
                var lvl := int(coef[c2 + 12])
                var lw := maxi(1, iw0 >> lvl)
                var lh := maxi(1, ih0 >> lvl)
                var base := offs[lvl]
                u -= floorf(u)
                v -= floorf(v)
                var fx := u * lw - 0.5
                var fy := v * lh - 0.5
                var x0 := floori(fx)
                var y0 := floori(fy)
                var wx := fx - x0
                var wy := fy - y0
                x0 = posmod(x0, lw)
                y0 = posmod(y0, lh)
                var x1 := x0 + 1 if x0 + 1 < lw else 0
                var y1 := y0 + 1 if y0 + 1 < lh else 0
                var i00 := base + (y0 * lw + x0) * 4
                var i10 := base + (y0 * lw + x1) * 4
                var i01 := base + (y1 * lw + x0) * 4
                var i11 := base + (y1 * lw + x1) * 4
                var w00 := (1.0 - wx) * (1.0 - wy)
                var w10 := wx * (1.0 - wy)
                var w01 := (1.0 - wx) * wy
                var w11 := wx * wy
                var r := (idata[i00] * w00 + idata[i10] * w10 + idata[i01] * w01
                        + idata[i11] * w11) * tint.r
                var g := (idata[i00 + 1] * w00 + idata[i10 + 1] * w10
                        + idata[i01 + 1] * w01 + idata[i11 + 1] * w11) * tint.g
                var bl := (idata[i00 + 2] * w00 + idata[i10 + 2] * w10
                        + idata[i01 + 2] * w01 + idata[i11 + 2] * w11) * tint.b
                var al := (idata[i00 + 3] * w00 + idata[i10 + 3] * w10
                        + idata[i01 + 3] * w01 + idata[i11 + 3] * w11) * tint.a
                buf[o4] = clampi(int(r + 0.5), 0, 255)
                buf[o4 + 1] = clampi(int(g + 0.5), 0, 255)
                buf[o4 + 2] = clampi(int(bl + 0.5), 0, 255)
                buf[o4 + 3] = clampi(int(al + 0.5), 0, 255)
                occ[o] = 1
                if not ring:
                        acc[ai] += r / 255.0
                        acc[ai + 1] += g / 255.0
                        acc[ai + 2] += bl / 255.0
                        acc[ai + 3] += 1.0


## Bake every source texture into the object's atlas. Island interiors are
## written first; a second pass extends each island into its bleed ring but
## only over texels no island owns, so neighbours are never overwritten.
static func _bake(obj: PdPolyObj, prep: Dictionary, center: Vector3,
                scale: float, host: Node, st: Dictionary, progress: Callable,
                f0: float, f1: float) -> bool:
        var iw := obj.atlas_size()
        var buf := PackedByteArray()
        buf.resize(iw * iw * 4)
        buf.fill(0)
        var occ := PackedByteArray()
        occ.resize(iw * iw)
        occ.fill(0)
        var mats: Array = prep["materials"]
        var fmat: PackedInt32Array = prep["mat"]
        var nf := obj.nfaces()
        var sams: Array = []
        var rows_all: Array = []
        var py0s := PackedInt32Array()
        var acc := PackedFloat64Array()
        sams.resize(nf)
        rows_all.resize(nf)
        py0s.resize(nf)
        acc.resize(nf * 4)
        acc.fill(0.0)
        for fi in nf:
                var mt: Dictionary = mats[fmat[fi]] if fmat[fi] < mats.size() else _material_dict()
                var tr := obj.face_triangulation(fi)
                var samp: PackedVector2Array = tr["samp2"]
                var tris: PackedInt32Array = tr["tris"]
                if samp.size() < 3 or tris.size() < 3:
                        continue
                var y0f := samp[0].y
                var y1f := y0f
                for p in samp:
                        y0f = minf(y0f, p.y)
                        y1f = maxf(y1f, p.y)
                var py0 := maxi(0, int(floorf(y0f)))
                var py1 := mini(iw - 1, int(ceilf(y1f)))
                if py1 < py0:
                        continue
                var sam := _sampler(obj, fi, prep, center, scale, mt)
                if int(sam["nt"]) == 0:
                        continue
                var rows := PdPolyObj._scan_intervals(tris, samp, py0, py1)
                sams[fi] = sam
                rows_all[fi] = rows
                py0s[fi] = py0
                for r in rows.size():
                        var ivs: PackedInt32Array = rows[r]
                        for i in range(0, ivs.size() - 1, 2):
                                var a := maxi(0, ivs[i])
                                var b := mini(iw - 1, ivs[i + 1])
                                if b >= a:
                                        _run(buf, occ, iw, py0 + r, a, b, sam, false, acc, fi * 4)
                if fi % 8 == 0:
                        _report(progress, f0 + (f1 - f0) * 0.7 * float(fi) / float(nf),
                                "Baking textures")
                        if not await _slice(host, st):
                                return false
        for fi in nf:
                var sam: Variant = sams[fi]
                if sam == null:
                        continue
                var rows: Array = rows_all[fi]
                var ring := obj._bleed_candidates(rows, py0s[fi], Rect2i(0, 0, iw, iw),
                        PdPolyObj.FILL_BLEED)
                for k in ring:
                        var q: Vector2i = k
                        if occ[q.y * iw + q.x] == 0:
                                _run(buf, occ, iw, q.y, q.x, q.x, sam as Dictionary, true,
                                        acc, fi * 4)
                if fi % 8 == 0:
                        _report(progress, f0 + (f1 - f0) * (0.7 + 0.3 * float(fi) / float(nf)),
                                "Finishing edges")
                        if not await _slice(host, st):
                                return false
        obj.tex = Image.create_from_data(iw, iw, false, Image.FORMAT_RGBA8, buf)
        var colors := PackedColorArray()
        colors.resize(nf)
        for fi in nf:
                var n := acc[fi * 4 + 3]
                colors[fi] = Color(acc[fi * 4] / n, acc[fi * 4 + 1] / n,
                        acc[fi * 4 + 2] / n, 1.0) if n > 0.0 else PdPolyObj.NO_COLOR
        obj.face_colors = colors
        obj._invalidate_gpu()
        obj._touch()
        return true
