@tool
class_name PdMeshOps
## SHARED MESH-OPS CATALOG for Polydoodle - the single source of the
## right-click context menus (3D editor, ortho 2D views, Edit UV canvas)
## AND the "Actions" group on the right side panel. Every entry is
## [id, label, enabled]; separators are [-1, "", true]. run() dispatches a
## chosen id against the doc, so a click in the panel behaves EXACTLY like
## the same item in the popup menu, in every mode where the ops exist
## (Object / Vertex / Edge / Face modeling and Edit UV).

# UV-scope operation ids (the mesh-op ids below 100 are shared with the
# popup menus; UV ops live above 100 so the two spaces never collide).
const UV_MERGE_VERTS := 100
const UV_EXTRUDE_FACE := 101
const UV_EXTRUDE_EDGES := 102
const UV_FILL_FACES := 103
const UV_CLEAR_PAINT := 104
const UV_DELETE_FACES := 105
const UV_DELETE_EDGES := 106
const UV_DELETE_VERTS := 107
const UV_SELECT_ALL := 108
const UV_DESELECT := 109
const UV_RESET := 110
const DETACH_FACES := 41   # Face mode: faces -> their own object
const UV_ROTATE_CW := 112
const UV_ROTATE_CCW := 113


## The entries for `doc`'s current mode + selection. variant "3d" offers
## the full face set (individual/combined extrude, inset, outset);
## "2d" the compact ortho-view set. The panel always uses "3d".
static func entries(doc: PdDocument, variant := "3d") -> Array:
        var oi := doc.active_obj
        var o := doc.obj(oi)
        match doc.mode:
                PdDocument.Mode.OBJECT:
                        if o != null and o.is_boolean_tool():
                                # the active shape IS a boolean tool: Apply
                                # bakes it, Remove releases it - the op type
                                # lives in the panel's Boolean Tool group
                                return [[50, "Apply Boolean", true],
                                        [51, "Remove Boolean", true],
                                        [-1, "", true],
                                        [0, "Duplicate", doc.sel_objs.size() > 0],
                                        [1, "Delete", doc.sel_objs.size() > 0]]
                        return [[0, "Duplicate", doc.sel_objs.size() > 0],
                                [1, "Delete", doc.sel_objs.size() > 0],
                                [-1, "", true],
                                [4, "Flip Normals", doc.sel_objs.size() > 0],
                                [5, "Subdivide", doc.sel_objs.size() > 0],
                                [6, "Subdivide Smooth", doc.sel_objs.size() > 0],
                                [-1, "", true],
                                [7, "Set as Boolean", doc.sel_objs.size() > 0],
                                [-1, "", true],
                                [60, "Group  (Ctrl+G)", doc.sel_objs.size() >= 2],
                                [61, "Ungroup  (Ctrl+Shift+G)", _sel_has_group(doc)],
                                [62, "Select Whole Group", _sel_has_group(doc)],
                                [-1, "", true],
                                [2, "Select All", doc.objects.size() > 0],
                                [3, "Deselect", doc.sel_objs.size() > 0]]
                PdDocument.Mode.VERTEX:
                        return [[10, "Merge Vertices", doc.sel_verts.size() >= 2],
                                [14, "Fill Face", doc.sel_verts.size() >= 3],
                                [11, "Delete Vertex(es)", doc.sel_verts.size() > 0],
                                [-1, "", true],
                                [12, "Select All", o != null],
                                [13, "Deselect", doc.sel_verts.size() > 0]]
                PdDocument.Mode.EDGE:
                        return [[20, "Extrude Edges", doc.sel_edges.size() > 0],
                                [24, "Fill Face", doc.sel_edges.size() >= 2],
                                [21, "Delete Edge(s)", doc.sel_edges.size() > 0],
                                [-1, "", true],
                                [22, "Select All", o != null],
                                [23, "Deselect", doc.sel_edges.size() > 0]]
                PdDocument.Mode.FACE:
                        if variant == "2d":
                                return [[30, "Extrude Face(s)", doc.sel_faces.size() > 0],
                                        [39, "Flip Face(s)", doc.sel_faces.size() > 0],
                                        [40, "Subdivide Face(s)", doc.sel_faces.size() > 0],
                                        [DETACH_FACES, "Detach to New Object", can_detach_faces(doc)],
                                        [32, "Clear Face Paint", doc.sel_faces.size() > 0],
                                        [33, "Delete Face(s)", doc.sel_faces.size() > 0],
                                        [-1, "", true],
                                        [34, "Select All", o != null],
                                        [35, "Deselect", doc.sel_faces.size() > 0]]
                        # multi-face selection: BOTH extrude modes - each
                        # face along its own normal, or the whole selection
                        # as one region (shared edges get no walls)
                        if doc.sel_faces.size() > 1:
                                return [[30, "Extrude Faces (Individual)", true],
                                        [36, "Extrude Faces (Combined)", true],
                                        [37, "Inset Faces", true],
                                        [38, "Outset Faces", true],
                                        [39, "Flip Faces", true],
                                        [40, "Subdivide Faces", true],
                                        [DETACH_FACES, "Detach to New Object", can_detach_faces(doc)],
                                        [32, "Clear Face Paint", true],
                                        [33, "Delete Face(s)", true],
                                        [-1, "", true],
                                        [34, "Select All", o != null],
                                        [35, "Deselect", true]]
                        return [[30, "Extrude Face", doc.sel_faces.size() > 0],
                                [37, "Inset Face", doc.sel_faces.size() > 0],
                                [38, "Outset Face", doc.sel_faces.size() > 0],
                                [39, "Flip Face", doc.sel_faces.size() > 0],
                                [40, "Subdivide Face", doc.sel_faces.size() > 0],
                                [DETACH_FACES, "Detach to New Object", can_detach_faces(doc)],
                                [32, "Clear Face Paint", doc.sel_faces.size() > 0],
                                [33, "Delete Face(s)", doc.sel_faces.size() > 0],
                                [-1, "", true],
                                [34, "Select All", o != null],
                                [35, "Deselect", doc.sel_faces.size() > 0]]
                PdDocument.Mode.TEXTURE:
                        if not doc.tex_edit or o == null:
                                return []
                        # the Edit UV canvas menu: UV remap ops + the same
                        # mesh ops, driven by the canvas' element selection
                        var sv: PackedInt32Array = uv_mesh_verts(doc)
                        return [[UV_ROTATE_CW, "Rotate UV 90° CW",
                                        doc.sel_faces.is_empty() == false],
                                [UV_ROTATE_CCW, "Rotate UV 90° CCW",
                                        doc.sel_faces.is_empty() == false],
                                [-1, "", true],
                                [UV_MERGE_VERTS, "Merge Vertices",
                                        sv.size() >= 2],
                                [UV_EXTRUDE_FACE, "Extrude Face",
                                        doc.sel_faces.size() == 1],
                                [UV_EXTRUDE_EDGES, "Extrude Edges",
                                        doc.sel_uv_edges.is_empty() == false],
                                [-1, "", true],
                                [UV_FILL_FACES, "Fill Face(s)",
                                        doc.sel_faces.is_empty() == false],
                                [UV_CLEAR_PAINT, "Clear Face Paint",
                                        doc.sel_faces.is_empty() == false],
                                [-1, "", true],
                                [UV_DELETE_FACES, "Delete Face(s)",
                                        doc.sel_faces.is_empty() == false],
                                [UV_DELETE_EDGES, "Delete Edge(s)",
                                        doc.sel_uv_edges.is_empty() == false],
                                [UV_DELETE_VERTS, "Delete Vertex(es)",
                                        sv.is_empty() == false],
                                [-1, "", true],
                                [UV_SELECT_ALL, "Select All Islands",
                                        o.nfaces() > 0],
                                [UV_DESELECT, "Deselect", true],
                                [UV_RESET, "Reset UVs",
                                        o.uv_ofs.is_empty() == false]]
        return []


## Does the current mode have anything selected to act on?
## True when any selected shape lives in a folder.
static func _sel_has_group(doc: PdDocument) -> bool:
        for i in doc.sel_objs:
                var o := doc.obj(i)
                if o != null and o.group_name != "":
                        return true
        return false


static func has_selection(doc: PdDocument) -> bool:
        match doc.mode:
                PdDocument.Mode.OBJECT:
                        return not doc.sel_objs.is_empty()
                PdDocument.Mode.VERTEX:
                        return not doc.sel_verts.is_empty()
                PdDocument.Mode.EDGE:
                        return not doc.sel_edges.is_empty()
                PdDocument.Mode.FACE:
                        return not doc.sel_faces.is_empty()
                PdDocument.Mode.TEXTURE:
                        if not doc.tex_edit or doc.obj(doc.active_obj) == null:
                                return false
                        return not doc.sel_faces.is_empty() \
                                        or not doc.sel_uv_edges.is_empty() \
                                        or not uv_mesh_verts(doc).is_empty()
        return false


## The entries the right PANEL shows: nothing at all while nothing is
## selected, and otherwise only the options that apply to the selection right
## now (the right-click POPUP keeps using entries(), where a greyed-out item
## is normal). Options appear and disappear as the selection grows or
## shrinks - e.g. Merge Vertices only shows once two vertices are selected.
## Separators that would end up leading, trailing or doubled are dropped.
static func visible_entries(doc: PdDocument, variant := "3d") -> Array:
        if not has_selection(doc):
                return []
        var out: Array = []
        for e in entries(doc, variant):
                if int(e[0]) < 0:
                        if not out.is_empty() and int(out[out.size() - 1][0]) >= 0:
                                out.append(e)
                elif bool(e[2]):
                        out.append(e)
        while not out.is_empty() and int(out[out.size() - 1][0]) < 0:
                out.pop_back()
        return out


## Keyboard actions -> the menu id to run in each mode. A keypress goes
## through run() below, so it does EXACTLY what the same item in the
## right-click menu / Actions panel does.
const ACTIONS := {
        "extrude": {PdDocument.Mode.EDGE: 20, PdDocument.Mode.FACE: 30},
        "extrude_combined": {PdDocument.Mode.FACE: 36},
        "delete": {PdDocument.Mode.OBJECT: 1, PdDocument.Mode.VERTEX: 11,
                PdDocument.Mode.EDGE: 21, PdDocument.Mode.FACE: 33},
        "inset": {PdDocument.Mode.FACE: 37},
        "outset": {PdDocument.Mode.FACE: 38},
        "merge": {PdDocument.Mode.VERTEX: 10},
        "fill": {PdDocument.Mode.VERTEX: 14, PdDocument.Mode.EDGE: 24},
        "flip": {PdDocument.Mode.OBJECT: 4, PdDocument.Mode.FACE: 39},
        "subdivide": {PdDocument.Mode.OBJECT: 5, PdDocument.Mode.FACE: 40},
        "group": {PdDocument.Mode.OBJECT: 60},
        "ungroup": {PdDocument.Mode.OBJECT: 61},
}
const ACTION_HELP := {
        "extrude": "Extrude works on faces or edges - switch to Face (4) or Edge (3) mode.",
        "extrude_combined": "Extrude as one region works on faces - switch to Face (4) mode.",
        "delete": "Select something to delete first.",
        "inset": "Inset works on faces - switch to Face (4) mode.",
        "outset": "Outset works on faces - switch to Face (4) mode.",
        "merge": "Merge works on vertices - switch to Vertex (2) mode and select 2 or more.",
        "fill": "Fill Face works on vertices or edges - switch to Vertex (2) or Edge (3) mode.",
        "flip": "Flip Normals works on objects or faces - switch to Object (1) or Face (4) mode.",
        "subdivide": "Subdivide works on objects or faces - switch to Object (1) or Face (4) mode.",
        "group": "Group works on whole shapes - press 1 for Object mode and select two or more.",
        "ungroup": "Ungroup works on whole shapes - press 1 for Object mode first.",
}


## Run a named keyboard action for the current mode. Returns false (after
## telling the user why) when the action has no meaning in this mode.
static func run_action(doc: PdDocument, action: String) -> bool:
        var by_mode: Dictionary = ACTIONS.get(action, {})
        if not by_mode.has(doc.mode):
                doc.warn(str(ACTION_HELP.get(action, "That action isn't available in this mode.")))
                return false
        run(doc, int(by_mode[doc.mode]))
        return true


## Run one operation - the exact dispatch the popup menus use.
static func run(doc: PdDocument, id: int) -> void:
        var oi := doc.active_obj
        match id:
                0:
                        doc.duplicate_selected()
                1:
                        doc.delete_selection()
                2, 12, 22, 34, UV_SELECT_ALL:
                        doc.select_all()
                3:
                        doc.clear_all_sel()
                4:
                        doc.flip_object_normals()
                5:
                        doc.subdivide_selected_objects(false)
                6:
                        doc.subdivide_selected_objects(true)
                60:
                        doc.group_selected()
                61:
                        doc.ungroup_selected()
                62:
                        var gs := {}
                        for i in doc.sel_objs:
                                var go := doc.obj(i)
                                if go != null and go.group_name != "":
                                        gs[go.group_name] = true
                        for gn in gs:
                                doc.select_group(String(gn), true)
                7:
                        # Set as Boolean: no type picking here - the op is
                        # chosen in the panel's Boolean Tool group (default
                        # Subtract keeps the tool useful immediately)
                        doc.set_object_boolean(oi, PdBoolean.OP_DIFFERENCE)
                8:
                        doc.set_object_boolean(oi, PdBoolean.OP_UNION)
                9:
                        doc.set_object_boolean(oi, PdBoolean.OP_INTERSECTION)
                50:
                        doc.boolean_apply_tool(oi)
                51:
                        doc.set_object_boolean(oi, -1)
                52:
                        doc.set_boolean_op(oi, PdBoolean.OP_DIFFERENCE)
                53:
                        doc.set_boolean_op(oi, PdBoolean.OP_UNION)
                54:
                        doc.set_boolean_op(oi, PdBoolean.OP_INTERSECTION)
                10, UV_MERGE_VERTS:
                        if id == 10:
                                doc.merge_selected_verts()
                        else:
                                doc.merge_uv_verts(oi)
                11, UV_DELETE_VERTS:
                        if id == 11:
                                doc.delete_verts_list(oi,
                                                PackedInt32Array(doc.sel_verts))
                        else:
                                doc.delete_verts_list(oi, uv_mesh_verts(doc))
                13, 23, 35, UV_DESELECT:
                        doc.clear_element_sel()
                        doc.notify_sel()
                14:
                        doc.fill_face_from_verts()
                20, UV_EXTRUDE_EDGES:
                        if id == 20:
                                doc.extrude_selected_edges()
                        else:
                                doc.extrude_uv_edges(oi)
                21, UV_DELETE_EDGES:
                        if id == 21:
                                doc.delete_edges_list(oi,
                                                doc.sel_edges.duplicate())
                        else:
                                var es := []
                                var o := doc.obj(oi)
                                if o == null:
                                        return
                                for e in doc.sel_uv_edges:
                                        var fi: int = (e as Vector2i).x
                                        var k: int = (e as Vector2i).y
                                        var loop := o.face_loop(fi)
                                        if loop.size() >= 2:
                                                es.append(Vector2i(
                                                        loop[k % loop.size()],
                                                        loop[(k + 1)
                                                        % loop.size()]))
                                doc.delete_edges_list(oi, es)
                24:
                        doc.fill_face_from_edges()
                30, UV_EXTRUDE_FACE:
                        if id == 30:
                                doc.extrude_selected_faces()
                        elif doc.sel_faces.size() == 1:
                                doc.extrude_uv_face(oi, doc.sel_faces[0])
                36:
                        doc.extrude_selected_faces_combined()
                37:
                        doc.inset_selected_faces(doc.inset_dist)
                38:
                        doc.inset_selected_faces(-doc.inset_dist)
                32, UV_CLEAR_PAINT:
                        for fi in doc.sel_faces:
                                doc.tex_fill_island(oi, fi, true)
                33, UV_DELETE_FACES:
                        doc.delete_faces_list(oi,
                                        PackedInt32Array(doc.sel_faces))
                39:
                        doc.flip_selected_faces()
                40:
                        doc.subdivide_selected_faces()
                UV_FILL_FACES:
                        for fi in doc.sel_faces:
                                doc.tex_fill_island(oi, fi, false)
                DETACH_FACES:
                        doc.detach_faces_to_object(oi,
                                        PackedInt32Array(doc.sel_faces))
                UV_ROTATE_CW:
                        doc.rotate_uv_selected(oi, 1)
                UV_ROTATE_CCW:
                        doc.rotate_uv_selected(oi, -1)
                UV_RESET:
                        doc.uv_reset_object(oi)


## Detach needs at least one selected face and at least one face left
## behind (selecting every face would leave an empty shape).
static func can_detach_faces(doc: PdDocument) -> bool:
        var o := doc.obj(doc.active_obj)
        return o != null and doc.sel_faces.size() > 0 \
                and doc.sel_faces.size() < o.nfaces()


## The mesh vertex ids behind the Edit UV canvas' UV-corner selection
## (same derivation the canvas' own menu uses).
static func uv_mesh_verts(doc: PdDocument) -> PackedInt32Array:
        var ids := PackedInt32Array()
        var o := doc.obj(doc.active_obj)
        if o == null:
                return ids
        for c in doc.sel_uvs:
                var fi: int = (c as Vector2i).x
                var k: int = (c as Vector2i).y
                if fi >= 0 and fi < o.nfaces():
                        var loop := o.face_loop(fi)
                        if k >= 0 and k < loop.size() and not ids.has(loop[k]):
                                ids.append(loop[k])
        return ids
