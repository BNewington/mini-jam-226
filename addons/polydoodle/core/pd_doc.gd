@tool
class_name PdDocument
extends Resource
## The Polydoodle document: shapes, selection, view settings, and a
## private snapshot-based UndoRedo. The private UndoRedo never touches the
## editor's scene histories, so "history mismatch" errors cannot happen.

signal doc_changed
signal sel_changed
signal settings_changed
signal status_msg(text: String)
signal warning_msg(text: String)

## Point-by-point drawing ("Points" shape): the viewport that owns the
## polygon in progress listens to these. The main screen raises them from the
## keyboard (Enter = close the face, Esc = cancel, Backspace = remove the last
## point) - but only while `poly_busy` says a polygon is actually in progress.
signal draw_finish
signal draw_cancel
signal draw_undo_point
## An outside change (Ctrl+Z, another edit...) removed or replaced the live
## polygon, so the viewports must forget their point list.
signal poly_lost

enum Mode { OBJECT, VERTEX, EDGE, FACE, DRAW, TEXTURE }

const ACCENT := Color("4da3ff")
const ACCENT_DARK := Color("2d6cbf")       # bevel of pressed tactile buttons
const SEL_VERT := Color("ffd15c")
const AXIS_COLORS := [Color("ff5f5f"), Color("8be06a"), Color("5f9dff")]
const PALETTE: Array[Color] = [
        Color("4da3ff"), Color("ff5f5f"), Color("ff9f43"), Color("ffd15c"),
        Color("8be06a"), Color("2ecc71"), Color("5f9dff"), Color("5fd0ff"),
        Color("a78bfa"), Color("f472b6"), Color("e8e8ec"), Color("787c88"),
]

@export var objects := []                       # Array[PdPolyObj]
@export var bg_color := Color("23262e")
@export var grid_size := 1.0
@export var grid_visible := true
@export var snap_enabled := false
@export var gizmo_on := true
@export var draw_free := false                    # kept in sync with draw_kind
@export var draw_kind := "Rectangle"              # Freehand / Rectangle / Circle / ...
@export var ring_hole := 0.5                       # Torus (flat ring): inner / outer radius
var poly_busy := false                             # a Points polygon is in progress
var live_poly_exists := false                      # its face already exists as a mesh
var _live_updating := false
@export var paint_color := Color("4da3ff")
@export var paint_tool := "Brush"                 # Brush / Fill / Fill Object / Pixel
@export var brush_size := 0.4                     # world-units radius of the Brush tool
@export var pixel_size := 0.25
@export var recent_colors := PackedColorArray()
@export var both_sides := true                    # render without backface culling
@export var view_shading := 0                     # 0 = shaded+wire, 1 = shaded, 2 = wireframe
@export var uv_snap := true                       # texture editor: snap UV drags to texels
@export var tex_filter := 0                       # 0 = Smooth (linear), 1 = Pixel (nearest)
@export var pixel_px := 1                         # pixel brush size in ATLAS TEXELS
@export var gizmo_kind := 0                       # 0 = move, 1 = scale, 2 = rotate
@export var brush_opacity := 1.0                  # stamp strength (0.02..1)
@export var brush_smooth := 0.0                   # edge smoothness / airbrush falloff (0..1)
@export var face_lock := false                    # paint stays inside the stroke's face
@export var inset_dist := 0.25                    # Inset/Outset depth in world units (0.05..4)
@export var hints_enabled := true                 # in-viewport contextual tip lines
@export var replace_tolerance := 0.0              # Replace tool color match radius (0..1)
@export var show_checker := true                  # viewports: checker placeholder under unpainted texels
@export var export_checker := false               # exports: bake the checker into the texture

# Active UV transform tool in the texture editor: "none" (plain drag),
# "rotate" (angle slider) or "scale" (corner-drag uniform scale). Drives
# the right-panel slider rows and the canvas gesture routing.
var uv_tool := "none"

# Which element type the Edit-UV picks and box selects work on:
# "vertex" / "edge" / "face" (default keeps the classic island clicking).
var uv_elem_mode := "face"

# IMAGE TILING (texture editor): when ON, an imported image sticker
# repeats at its current scale until the whole canvas is full - moving
# and scaling the sticker shifts the phase live, and placing it bakes the
# full tiled pattern in one undoable step. OFF = the classic single
# sticker. Toggled from the right panel's Texture group.
var uv_tiling := false:
        set(v):
                uv_tiling = v
                settings_changed.emit()

# Total rotation currently applied to the active UV selection by the
# rotate chain (0..360, absolute). 0 = the orientation the selection had
# when the chain started; the Angle slider shows and drives THIS value,
# so the slider always agrees with what the face shows on screen.
var uv_rot_total := 0.0
var _uv_rot_sig := ""            # face selection the rotation chain is bound to

var mode: int = Mode.OBJECT
var undo := UndoRedo.new()

# Depth of the viewport gesture currently in progress (a paint stroke, a
# drag, a shape sketch). Listeners that only need the FINAL state - the
# properties panel rebuild, the session autosave - hold off while this is
# above zero and catch up on the gesture end.
var gesture_depth := 0
# True from the first change after the last session save. Lets the
# autosave skip rewriting an unchanged document.
var session_dirty := true

# Face-lock runtime: the object/face the CURRENT paint stroke started on
# (texture mode). Set by the views at press, cleared at release.
var paint_stroke_obj := -1
var paint_stroke_face := -1

# --- selection ---
var active_obj := -1                            # element modes operate here
var sel_objs := PackedInt32Array()              # object-mode selection
var sel_verts := PackedInt32Array()
var sel_edges := []                             # Array[Vector2i] (a<b)
var sel_faces := PackedInt32Array()
# Texture-mode UV selection: corners as Vector2i(fi, corner_k) and island
# edges as Vector2i(fi, k) (the edge from corner k to corner k+1).
var sel_uvs := []
var sel_uv_edges := []

# Texture-mode sub-state: false = paint on the canvas, true = edit UVs.
var tex_edit := false

# Pixel-brush stroke memory: last painted texel per "obj_face" key, so a
# drag draws continuous texel lines (cleared by pixel_stroke_begin).
var pixel_prev := {}


func _init() -> void:
        undo.max_steps = 48
        doc_changed.connect(_mark_session_dirty)
        settings_changed.connect(_mark_session_dirty)


## Break the document <-> undo history reference cycle and free the
## private UndoRedo. Call when a document is discarded; the document must
## not be edited afterwards.
func release() -> void:
        if not is_instance_valid(undo):
                return
        for c in undo.version_changed.get_connections():
                undo.version_changed.disconnect(c["callable"])
        undo.clear_history()
        undo.free()
        undo = null


func _mark_session_dirty() -> void:
        session_dirty = true


func begin_gesture() -> void:
        gesture_depth += 1


func end_gesture() -> void:
        gesture_depth = maxi(0, gesture_depth - 1)
        if gesture_depth == 0:
                # panels and other final-state listeners may have skipped
                # intermediate updates - give them one catch-up pass
                doc_changed.emit()


func set_hints(v: bool) -> void:
        if hints_enabled == v:
                return
        hints_enabled = v
        settings_changed.emit()


# ------------------------------------------------------- notifications ---
func notify_doc() -> void:
        doc_changed.emit()


func _emit_sel_changed() -> void:
        sel_changed.emit()


func notify_sel() -> void:
        _emit_sel_changed()


func say(text: String) -> void:
        status_msg.emit(text)


## Something the user tried cannot work right now. Reaches the status bar
## like say() and also raises the on-screen notice.
func warn(text: String) -> void:
        status_msg.emit(text)
        warning_msg.emit(text)


## Why an action that works on `need` cannot run right now, as one sentence
## the user can act on ("" when nothing is in the way). need is one of
## "object", "objects", "faces", "edges", "verts".
func why_blocked(need: String) -> String:
        if objects.is_empty():
                return "The scene is empty. Add a shape from the toolbar first."
        if need == "objects":
                if mode != Mode.OBJECT:
                        return "This works on whole shapes. Press 1 for Object mode, then select a shape."
                if sel_objs.is_empty():
                        return "No shape selected. Click one in the viewport first."
                return ""
        var o := active()
        if need == "object":
                if o == null:
                        return "No shape selected. Press 1 for Object mode and click one first."
        else:
                var uv_edit := mode == Mode.TEXTURE and tex_edit
                var fits := (need == "faces" and (mode == Mode.FACE or uv_edit)) \
                        or (need == "edges" and (mode == Mode.EDGE or uv_edit)) \
                        or (need == "verts" and (mode == Mode.VERTEX or uv_edit))
                if not fits:
                        match need:
                                "faces":
                                        return "Switch to Face mode (press 4), then click a face."
                                "edges":
                                        return "Switch to Edge mode (press 3), then click an edge."
                                _:
                                        return "Switch to Vertex mode (press 2), then click a vertex."
        if o != null:
                if not o.is_visible:
                        return "%s is hidden. Show it (eye icon in the hierarchy) to edit it." % o.obj_name
                if o.is_locked:
                        return "%s is locked. Unlock it (padlock in the hierarchy) to edit it." % o.obj_name
        match need:
                "faces":
                        if sel_faces.is_empty():
                                return "No face selected. Click a face first (Shift+click adds more)."
                "edges":
                        if sel_edges.is_empty():
                                return "No edge selected. Click an edge first (Shift+click adds more)."
                "verts":
                        if sel_verts.is_empty():
                                return "No vertex selected. Click a vertex first (Shift+click adds more)."
        return ""


## Say why the action cannot run; `fallback` covers the rare case where the
## resolver finds nothing in the way.
func _blocked(need: String, fallback: String) -> void:
        var why := why_blocked(need)
        warn(why if why != "" else fallback)


## Reason an object cannot be edited, or "" when it can.
func edit_block_text(oi: int) -> String:
        var o := obj(oi)
        if o == null:
                return "No shape selected. Press 1 for Object mode and click one first."
        if not o.is_visible:
                return "%s is hidden. Show it (eye icon in the hierarchy) to edit it." % o.obj_name
        if o.is_locked:
                return "%s is locked. Unlock it (padlock in the hierarchy) to edit it." % o.obj_name
        return ""


## Where the move / scale / rotate gizmo belongs: only on a real selection
## that is visible, otherwise Vector3.INF (no gizmo).
func gizmo_anchor_w() -> Vector3:
        if not has_selection():
                return Vector3.INF
        match mode:
                Mode.OBJECT:
                        var c := Vector3.ZERO
                        var n := 0
                        for i in sel_objs:
                                var o := obj(i)
                                if o != null and o.is_visible and o.nverts() > 0:
                                        c += o.center_w()
                                        n += 1
                        return c / float(n) if n > 0 else Vector3.INF
                Mode.TEXTURE:
                        return sel_center_w()
                _:
                        var o2 := active()
                        if o2 == null or not o2.is_visible or affected_verts().is_empty():
                                return Vector3.INF
                        return sel_center_w()


## One sentence for a user who turned the gizmo on while there is nothing
## to attach it to ("" when it has a target).
func gizmo_hint() -> String:
        if mode == Mode.DRAW or mode == Mode.TEXTURE or gizmo_anchor_w() != Vector3.INF:
                return ""
        var need := "objects"
        match mode:
                Mode.VERTEX:
                        need = "verts"
                Mode.EDGE:
                        need = "edges"
                Mode.FACE:
                        need = "faces"
        var why := why_blocked(need)
        if why == "":
                why = "Nothing visible is selected."
        return why + " The gizmo appears on your selection."


## Shapes an export could write: visible, holding geometry, and NOT a live
## boolean tool (tools are modifiers - Apply first to bake their result
## into the bases, then export).
func exportable_count() -> int:
        var n := 0
        for o in objects:
                var po := o as PdPolyObj
                if po.is_visible and po.nfaces() > 0 \
                                and not po.is_boolean_tool():
                        n += 1
        return n


func has_visible_locked() -> bool:
        for o in objects:
                var po := o as PdPolyObj
                if po.is_visible and po.is_locked:
                        return true
        return false


# ------------------------------------------------------------- objects ---
func obj(i: int) -> PdPolyObj:
        if i >= 0 and i < objects.size():
                return objects[i]
        return null


func active() -> PdPolyObj:
        return obj(active_obj)


func unique_name(base: String, skip: int = -1) -> String:
        var used := {}
        for oi in objects.size():
                if oi != skip:
                        used[objects[oi].obj_name] = true
        if not used.has(base):
                return base
        var i := 2
        while used.has("%s %d" % [base, i]):
                i += 1
        return "%s %d" % [base, i]


## An object can be picked / edited only when it is visible and unlocked.
func obj_editable(i: int) -> bool:
        var o := obj(i)
        return o != null and o.is_visible and not o.is_locked


# ---------------------------------------------------------- selection ---
func set_mode(m: int) -> void:
        if mode == m:
                return
        mode = m
        if m != Mode.OBJECT:
                if active_obj < 0 and not sel_objs.is_empty():
                        active_obj = sel_objs[sel_objs.size() - 1]
                if active_obj >= objects.size():
                        active_obj = -1
        if m == Mode.TEXTURE and active_obj < 0:
                # entering the texture editor with nothing active: pick the
                # first editable object so the canvas is never mysteriously
                # empty
                for i in objects.size():
                        if obj_editable(i):
                                active_obj = i
                                if sel_objs.is_empty():
                                        sel_objs = PackedInt32Array([i])
                                break
        clear_element_sel()
        _emit_sel_changed()


func clear_element_sel() -> void:
        elem_rot_chain_reset()
        sel_verts = PackedInt32Array()
        sel_edges = []
        sel_faces = PackedInt32Array()
        sel_uvs = []
        sel_uv_edges = []
        _uv_rot_sig = ""
        uv_rot_total = 0.0


func clear_all_sel() -> void:
        sel_objs = PackedInt32Array()
        active_obj = -1
        clear_element_sel()
        _emit_sel_changed()


func select_object(i: int, additive: bool = false) -> void:
        if i < 0 or i >= objects.size():
                return
        # hidden shapes cannot join a selection (nothing may edit them and
        # a shift-range in the hierarchy must not pick them up)
        var o: PdPolyObj = objects[i]
        if o != null and not o.is_visible:
                return
        if additive:
                if not sel_objs.has(i):
                        sel_objs.append(i)
        else:
                sel_objs = PackedInt32Array([i])
        active_obj = i
        _emit_sel_changed()


## Select a face on a SPECIFIC object (texture editor click-select). The
## object becomes active FIRST: face selections are pruned to the active
## object, so without this a click on a non-active object's face would
## vanish instantly (the "clicking the 3D model in UV mode does nothing"
## bug).
func select_face_on(oi: int, fi: int, additive := false) -> void:
        if oi < 0 or oi >= objects.size():
                return
        if oi != active_obj:
                sel_objs = PackedInt32Array([oi])
                active_obj = oi
        select_faces(PackedInt32Array([fi]), additive)


func toggle_object(i: int) -> void:
        if i < 0 or i >= objects.size():
                return
        # hidden shapes are not selectable (eye-off means off)
        var o: PdPolyObj = objects[i]
        if o != null and not o.is_visible:
                return
        var out := PackedInt32Array()
        for k in sel_objs:
                if k != i:
                        out.append(k)
        if sel_objs.has(i):
                sel_objs = out
        else:
                sel_objs.append(i)
        active_obj = sel_objs[sel_objs.size() - 1] if not sel_objs.is_empty() else -1
        _emit_sel_changed()


func select_verts(arr: PackedInt32Array, additive: bool = false) -> void:
        elem_rot_chain_reset()
        sel_verts = arr if not additive else _union_i(sel_verts, arr)
        _prune_sel_to_mode()
        _emit_sel_changed()


func select_edges(arr: Array, additive: bool = false) -> void:
        elem_rot_chain_reset()
        if additive:
                for e in arr:
                        if not sel_edges.has(e):
                                sel_edges.append(e)
        else:
                sel_edges = arr.duplicate()
        _prune_sel_to_mode()
        _emit_sel_changed()


func select_faces(arr: PackedInt32Array, additive: bool = false) -> void:
        elem_rot_chain_reset()
        sel_faces = arr if not additive else _union_i(sel_faces, arr)
        _prune_sel_to_mode()
        _emit_sel_changed()


## Texture-mode UV corner selection: Vector2i(fi, corner_k).
func select_uvs(arr: Array, additive: bool = false) -> void:
        if not additive:
                sel_uvs = []
        for c in arr:
                if not sel_uvs.has(c):
                        sel_uvs.append(c)
        _prune_sel_to_mode()
        _emit_sel_changed()


## Texture-mode UV edge selection: Vector2i(fi, k) = corner k -> k+1.
func select_uv_edges(arr: Array, additive: bool = false) -> void:
        if not additive:
                sel_uv_edges = []
        for e in arr:
                if not sel_uv_edges.has(e):
                        sel_uv_edges.append(e)
        _prune_sel_to_mode()
        _emit_sel_changed()


func _union_i(a: PackedInt32Array, b: PackedInt32Array) -> PackedInt32Array:
        var out := PackedInt32Array(a)
        for v in b:
                if not out.has(v):
                        out.append(v)
        return out


func _prune_sel_to_mode() -> void:
        var o := active()
        if o == null:
                clear_element_sel()
                return
        var valid_verts := PackedInt32Array()
        for v in sel_verts:
                if v < o.nverts():
                        valid_verts.append(v)
        sel_verts = valid_verts
        var valid_faces := PackedInt32Array()
        for f in sel_faces:
                if f < o.nfaces():
                        valid_faces.append(f)
        sel_faces = valid_faces
        var valid_edges := []
        for e in sel_edges:
                if e.x < o.nverts() and e.y < o.nverts():
                        valid_edges.append(e)
        sel_edges = valid_edges
        # texture-mode UV refs
        var valid_uvs := []
        for c in sel_uvs:
                var fi: int = (c as Vector2i).x
                var k: int = (c as Vector2i).y
                if fi < o.nfaces() and k < o.face_loop(fi).size():
                        valid_uvs.append(c)
        sel_uvs = valid_uvs
        var valid_uv_e := []
        for e in sel_uv_edges:
                var fi: int = (e as Vector2i).x
                var k: int = (e as Vector2i).y
                if fi < o.nfaces() and k < o.face_loop(fi).size():
                        valid_uv_e.append(e)
        sel_uv_edges = valid_uv_e


func _clamp_sel() -> void:
        if active_obj >= objects.size():
                active_obj = -1
        var keep := PackedInt32Array()
        for i in sel_objs:
                if i < objects.size():
                        keep.append(i)
        sel_objs = keep
        _prune_sel_to_mode()


func has_selection() -> bool:
        match mode:
                Mode.OBJECT:
                        return not sel_objs.is_empty()
                Mode.VERTEX:
                        return not sel_verts.is_empty()
                Mode.EDGE:
                        return not sel_edges.is_empty()
                Mode.FACE:
                        return not sel_faces.is_empty()
                Mode.TEXTURE:
                        return not sel_faces.is_empty() or not sel_uvs.is_empty() \
                                or not sel_uv_edges.is_empty()
                _:
                        return false


## World-space center of whatever is selected (Vector3.INF when none).
func sel_center_w() -> Vector3:
        match mode:
                Mode.OBJECT:
                        if sel_objs.is_empty():
                                return Vector3.INF
                        var c := Vector3.ZERO
                        var n := 0
                        for i in sel_objs:
                                var o := obj(i)
                                if o != null:
                                        c += o.center_w()
                                        n += 1
                        return c / maxf(1.0, float(n))
                Mode.TEXTURE:
                        var o := active()
                        if o == null or sel_faces.is_empty():
                                # fall back to the selected objects so
                                # frame-selection (F) still works before a
                                # face is picked
                                if sel_objs.is_empty():
                                        return Vector3.INF
                                var c2 := Vector3.ZERO
                                var n2 := 0
                                for i2 in sel_objs:
                                        var o2 := obj(i2)
                                        if o2 != null:
                                                c2 += o2.center_w()
                                                n2 += 1
                                return c2 / maxf(1.0, float(n2))
                        var c := Vector3.ZERO
                        var n := 0
                        for fi in sel_faces:
                                if fi < o.nfaces():
                                        c += o.face_center_w(fi)
                                        n += 1
                        return c / maxf(1.0, float(n))
                _:
                        var affected := affected_verts()
                        if affected.is_empty():
                                # nothing element-selected: report the ACTIVE
                                # object's center so the gizmo still has an
                                # anchor after a hierarchy click
                                var o := active()
                                if o != null:
                                        return o.center_w()
                                return Vector3.INF
                        var c := Vector3.ZERO
                        var n := 0
                        for oi in affected:
                                var o := obj(oi)
                                if o == null:
                                        continue
                                for vi in affected[oi]:
                                        c += o.wvert(vi)
                                        n += 1
                        return c / maxf(1.0, float(n))
        return Vector3.INF


## {obj_index: PackedInt32Array of world verts a move would affect}.
## Objects with an EMPTY vertex list are omitted entirely - callers use
## an empty result to mean "nothing element-selected" (the gizmo then
## falls back to moving the whole active object).
func affected_verts() -> Dictionary:
        var out := {}
        var o := active()
        if o == null:
                return out
        match mode:
                Mode.VERTEX:
                        if not sel_verts.is_empty():
                                out[active_obj] = PackedInt32Array(sel_verts)
                Mode.EDGE:
                        var vs := {}
                        for e in sel_edges:
                                vs[e.x] = true
                                vs[e.y] = true
                        var arr := PackedInt32Array()
                        for v in vs:
                                arr.append(v)
                        if not arr.is_empty():
                                out[active_obj] = arr
                Mode.FACE:
                        var vs := {}
                        for fi in sel_faces:
                                for v in o.face_loop(fi):
                                        vs[v] = true
                        var arr := PackedInt32Array()
                        for v in vs:
                                arr.append(v)
                        if not arr.is_empty():
                                out[active_obj] = arr
        return out


func select_all() -> void:
        if objects.is_empty():
                warn("The scene is empty. Add a shape from the toolbar first.")
                return
        match mode:
                Mode.OBJECT:
                        var all := PackedInt32Array()
                        for i in objects.size():
                                all.append(i)
                        sel_objs = all
                        active_obj = objects.size() - 1 if not objects.is_empty() else -1
                _:
                        var o := active()
                        if o == null and not objects.is_empty():
                                active_obj = 0
                                o = active()
                        if o == null:
                                return
                        match mode:
                                Mode.VERTEX:
                                        var all := PackedInt32Array()
                                        for i in o.nverts():
                                                all.append(i)
                                        sel_verts = all
                                Mode.EDGE:
                                        sel_edges = o.edges()
                                Mode.FACE:
                                        var all := PackedInt32Array()
                                        for i in o.nfaces():
                                                all.append(i)
                                        sel_faces = all
                                Mode.TEXTURE:
                                        var all := PackedInt32Array()
                                        for i in o.nfaces():
                                                all.append(i)
                                        sel_faces = all
        _emit_sel_changed()


# --------------------------------------------------------------- undo ---
func snapshot() -> Array:
        var arr := []
        for o in objects:
                arr.append(o.serialize())
        return arr


func restore_snapshot(s: Array) -> void:
        if live_poly_exists and not _live_updating:
                live_poly_exists = false          # Ctrl+Z / Open / ... took it away
                poly_lost.emit()
        objects.clear()
        for d in s:
                var o := PdPolyObj.new()
                o.restore(d)
                objects.append(o)
        _clamp_sel()
        doc_changed.emit()
        _emit_sel_changed()


static func _states_equal(a: Array, b: Array) -> bool:
        if a.size() != b.size():
                return false
        for i in a.size():
                var x: Dictionary = a[i]
                var y: Dictionary = b[i]
                if x["name"] != y["name"] or x["position"] != y["position"] \
                                or x["scale"] != y["scale"] or x["visible"] != y["visible"] \
                                or x["verts"] != y["verts"] or x["faces"] != y["faces"] \
                                or x["fc"] != y["fc"] or x["ec"] != y["ec"]:
                        return false
                if x.get("rotation", Vector3.ZERO) != y.get("rotation", Vector3.ZERO):
                        return false
                if x.get("uv_ofs", {}) != y.get("uv_ofs", {}):
                        return false
                if bool(x.get("smooth", false)) != bool(y.get("smooth", false)):
                        return false
                # the hierarchy folder is state too (group / ungroup / rename
                # must commit and undo on their own)
                if String(x.get("group", "")) != String(y.get("group", "")):
                        return false
                # the live boolean flag is state too (set/stop must commit
                # and undo on its own, even though nothing else moved)
                if int(x.get("bop", -1)) != int(y.get("bop", -1)):
                        return false
                var xt: PackedByteArray = x.get("tex", PackedByteArray())
                var yt: PackedByteArray = y.get("tex", PackedByteArray())
                if xt != yt:
                        return false
                # the island LAYOUT is state too (a different layout renders
                # a different object from the same page bytes)
                var xr: PackedInt32Array = x.get("uvr", PackedInt32Array())
                var yr: PackedInt32Array = y.get("uvr", PackedInt32Array())
                if xr != yr:
                        return false
                # atlas geometry is state even with an EMPTY texture slot
                # (resolution changes must commit / undo on a null canvas)
                if int(x.get("atlas", 0)) != int(y.get("atlas", 0)):
                        return false
                if absf(float(x.get("tpu", 0.0)) - float(y.get("tpu", 0.0))) \
                                > 0.0001:
                        return false
        return true


## Commit a gesture. `before` was captured before the live mutation;
## the document already holds the after-state. Any object whose GEOMETRY
## was really edited gets its UV mapping re-derived FIRST (flush), so the
## committed after-snapshot (and the undo step) carries the new islands.
func commit(label: String, before: Array, merge := false) -> void:
        if live_poly_exists and not _live_updating:
                live_poly_exists = false
                poly_lost.emit()
        # Each edited object is handed ITS pre-edit state, so the UV layout
        # can be carried over faithfully even when the face list was
        # rewritten (deletes, extrudes, subdivides). Only trusted when the
        # object list is the same shape - add/remove-object gestures never
        # re-flow UVs through this path.
        var same_shape := before.size() == objects.size()
        for i in objects.size():
                var o: PdPolyObj = objects[i]
                var prior := {}
                if same_shape and o.has_pending_geo_edit():
                        var cand = before[i]
                        if cand is Dictionary \
                                        and str(cand.get("name", "")) == o.obj_name:
                                prior = cand
                o.flush_geo_reunwrap(prior)
        var after := snapshot()
        if _states_equal(before, after):
                return
        undo.create_action(label, UndoRedo.MERGE_ENDS if merge else UndoRedo.MERGE_DISABLE)
        undo.add_undo_method(restore_snapshot.bind(before))
        undo.add_do_method(restore_snapshot.bind(after))
        undo.commit_action(false)
        doc_changed.emit()


func do_undo() -> void:
        if undo.has_undo():
                undo.undo()
                uv_rot_total = 0.0
                _uv_rot_sig = ""
        else:
                warn("Nothing to undo.")


func do_redo() -> void:
        if undo.has_redo():
                undo.redo()
                uv_rot_total = 0.0
                _uv_rot_sig = ""
        else:
                warn("Nothing to redo.")


# ------------------------------------------------------------- editing ---
func add_primitive(kind: String) -> void:
        var data := {}
        match kind:
                "Plane":
                        data = PdGeo.make_plane(1.0, 1.0, 1)
                "Cylinder":
                        data = PdGeo.make_cylinder(0.5, 1.0, 12)
                "Sphere":
                        data = PdGeo.make_sphere(0.5, 10)
                "Prism":
                        data = PdGeo.make_prism(1.0)
                "Torus":
                        data = PdGeo.make_torus(0.5, 0.18, 16, 8)
                _:
                        data = PdGeo.make_cube(1.0)
                        kind = "Cube"
        var before := snapshot()
        var o := PdPolyObj.new()
        o.obj_name = unique_name(kind)
        o.verts = data["verts"]
        o.faces = data["faces"]
        objects.append(o)
        commit("Add %s" % kind, before)
        select_object(objects.size() - 1)
        say("Added %s" % o.obj_name)


## Add objects produced by PdImport as one undoable step and select them.
func add_imported_objects(objs: Array, label: String) -> void:
        if objs.is_empty():
                return
        var before := snapshot()
        var first := objects.size()
        for o in objs:
                var po := o as PdPolyObj
                var base := po.obj_name if po.obj_name != "" else label
                po.obj_name = unique_name(base)
                objects.append(po)
        commit("Import %s" % label, before)
        select_object(first)
        for i in range(first + 1, objects.size()):
                select_object(i, true)
        active_obj = first
        _emit_sel_changed()
        say("Imported %s (%d objects)" % [label, objs.size()])


## Create a face from world points. `live` is the point-by-point mode, where
## this is called again after every click: it stays quiet (no warnings or
## status spam) and reports whether a mesh was actually created.
func add_polygon(verts_w: PackedVector3Array, base_name: String, live := false) -> bool:
        # never create a face with repeated points (a closed doodle used to end
        # on a copy of its first point = a zero-length edge)
        verts_w = PdGeo.clean_loop(verts_w)
        if verts_w.size() < 3:
                if not live:
                        warn("That outline has fewer than 3 distinct points - nothing was created.")
                return false
        if PdGeo.face_normal(verts_w).length() < 1e-9:
                if not live:
                        warn("Those points are on one straight line - a face needs some area.")
                return false
        var before := snapshot()
        var o := PdPolyObj.new()
        o.obj_name = unique_name(base_name)
        # CENTER THE OBJECT ON ITSELF: the origin (and so the Position /
        # Rotation / Scale rows and every gizmo) belongs at the shape's
        # own center, not at the world origin.
        var lo := verts_w[0]
        var hi := verts_w[0]
        for v in verts_w:
                lo = lo.min(v)
                hi = hi.max(v)
        var center := (lo + hi) * 0.5
        var local := PackedVector3Array()
        local.resize(verts_w.size())
        for i in verts_w.size():
                local[i] = verts_w[i] - center
        o.position = center
        o.verts = local
        o.faces = [PackedInt32Array()]
        var loop := PackedInt32Array()
        for i in verts_w.size():
                loop.append(i)
        o.faces[0] = loop
        objects.append(o)
        commit("Draw polygon" if live else "Doodle shape", before)
        select_object(objects.size() - 1)
        if not live:
                say("Doodled %s (%d points)" % [o.obj_name, verts_w.size()])
        return true


## Point-by-point drawing: make the polygon of `pts` exist as a real mesh,
## REPLACING the previous version of it. The previous version is rolled back
## through the undo stack and the new one committed, so the whole polygon is
## always exactly ONE undo step (Ctrl+Z removes it, however many points it has).
## Fewer than 3 usable points = no mesh.
func live_polygon_set(pts: PackedVector3Array) -> void:
        _live_updating = true
        if live_poly_exists:
                live_poly_exists = false
                if undo.has_undo():
                        undo.undo()
        if pts.size() >= 3:
                live_poly_exists = add_polygon(pts, "Polygon", true)
        _live_updating = false


## The polygon is finished: it stays as a normal object.
func live_polygon_end() -> void:
        live_poly_exists = false


## Add a full solid mesh (e.g. a torus drawn on a plane).
func add_mesh_data(data: Dictionary, base_name: String) -> void:
        if data.is_empty() or data.get("verts", PackedVector3Array()).size() < 3:
                return
        var before := snapshot()
        var o := PdPolyObj.new()
        o.obj_name = unique_name(base_name)
        # centered on itself, exactly like the doodled polygons above
        var src: PackedVector3Array = data["verts"]
        var lo := src[0]
        var hi := src[0]
        for v in src:
                lo = lo.min(v)
                hi = hi.max(v)
        var center := (lo + hi) * 0.5
        var local := PackedVector3Array()
        local.resize(src.size())
        for i in src.size():
                local[i] = src[i] - center
        o.position = center
        o.verts = local
        o.faces = data["faces"]
        objects.append(o)
        commit("Add %s" % base_name, before)
        select_object(objects.size() - 1)
        say("Added %s" % o.obj_name)


func delete_selection() -> void:
        var before := snapshot()
        var did := false
        match mode:
                Mode.OBJECT:
                        if not sel_objs.is_empty():
                                var keep := []
                                for i in objects.size():
                                        var o: PdPolyObj = objects[i]
                                        # locked objects are protected from deletion
                                        if not sel_objs.has(i) or o.is_locked:
                                                keep.append(o)
                                if keep.size() != objects.size():
                                        objects = keep
                                        sel_objs = PackedInt32Array()
                                        active_obj = -1
                                        did = true
                Mode.VERTEX:
                        did = _delete_verts()
                Mode.EDGE:
                        did = _delete_edges()
                Mode.FACE:
                        did = _delete_faces()
        if did:
                commit("Delete", before)
                _emit_sel_changed()
        else:
                _explain_delete()


func _explain_delete() -> void:
        if objects.is_empty():
                warn("The scene is empty. There is nothing to delete.")
                return
        match mode:
                Mode.OBJECT:
                        for i in sel_objs:
                                var o := obj(i)
                                if o != null and o.is_locked:
                                        warn("%s is locked and cannot be deleted. Unlock it (padlock in the hierarchy) first." % o.obj_name)
                                        return
                        warn("No shape selected. Click one in the viewport first.")
                Mode.VERTEX:
                        _blocked("verts", "Select vertices to delete first.")
                Mode.EDGE:
                        _blocked("edges", "Select edges to delete first.")
                Mode.FACE:
                        _blocked("faces", "Select faces to delete first.")
                _:
                        warn("Delete works in Object, Vertex, Edge and Face modes. Press 1 to 4 to switch.")


# ------------------------------------------------- list-based deletes ---
## Delete explicit faces of one object (texture-mode context menu).
func delete_faces_list(oi: int, fis: PackedInt32Array) -> void:
        var o := obj(oi)
        if o == null or fis.is_empty():
                return
        var before := snapshot()
        var kill := {}
        for fi in fis:
                if fi >= 0 and fi < o.nfaces():
                        kill[fi] = true
        o._set_remap_kept(kill)   # flush must resample the RIGHT old islands
        var nf := []
        var nc := PackedColorArray()
        for fi in o.nfaces():
                if not kill.has(fi):
                        nf.append(o.faces[fi])
                        if fi < o.face_colors.size():
                                nc.append(o.face_colors[fi])
        o.faces = nf
        o.face_colors = nc
        o._compact_verts()
        o._validate_uv_ofs()
        o.note_geo_edit()
        commit("Delete faces", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Deleted %d face(s)" % kill.size())


## DETACH: turn faces `fis` of object `oi` into a NEW, separate object with
## its own UV page and texture (Blender's "Separate"). The faces leave the
## original through the same path as Delete Faces - its remaining UVs and
## paint are carried exactly like there - and the new object stays exactly
## where the faces were. One undo step. Returns the new object's index, -1
## when nothing was detached.
func detach_faces_to_object(oi: int, fis: PackedInt32Array) -> int:
        var o := obj(oi)
        if o == null or not obj_editable(oi) or fis.is_empty():
                _blocked("faces", "Select faces to detach first.")
                return -1
        var pick := {}
        for fi in fis:
                if fi >= 0 and fi < o.nfaces():
                        pick[fi] = true
        if pick.is_empty():
                _blocked("faces", "Select faces to detach first.")
                return -1
        if pick.size() >= o.nfaces():
                warn("Every face is selected - nothing would be left behind. Select fewer faces.")
                return -1
        var before := snapshot()
        var part := o.extract_faces(PackedInt32Array(pick.keys()))
        if part == null:
                return -1
        part.obj_name = unique_name(o.obj_name)
        # take the faces out of the original (the Delete Faces path)
        o._set_remap_kept(pick)
        var nf := []
        var nc := PackedColorArray()
        for fi in o.nfaces():
                if not pick.has(fi):
                        nf.append(o.faces[fi])
                        if fi < o.face_colors.size():
                                nc.append(o.face_colors[fi])
        o.faces = nf
        o.face_colors = nc
        o._compact_verts()
        o._validate_uv_ofs()
        o.note_geo_edit()
        # commit() only hands an object its pre-edit state when the object
        # LIST keeps its shape - ours grows - so re-derive the original's UVs
        # here, from the snapshot taken before the edit
        o.flush_geo_reunwrap(before[oi])
        objects.append(part)
        var ni := objects.size() - 1
        commit("Detach faces to new object", before)
        # land on the new object, ready to move
        if mode == Mode.VERTEX or mode == Mode.EDGE or mode == Mode.FACE:
                set_mode(Mode.OBJECT)
        clear_element_sel()
        select_object(ni)
        _emit_sel_changed()
        say("Detached %d face(s) into \"%s\"" % [pick.size(), part.obj_name])
        return ni


## Delete explicit vertices of one object (texture-mode context menu).
func delete_verts_list(oi: int, vis: PackedInt32Array) -> void:
        var o := obj(oi)
        if o == null or vis.is_empty():
                return
        var before := snapshot()
        var kill := {}
        for v in vis:
                if v >= 0 and v < o.nverts():
                        kill[v] = true
        var remap := {}
        var nv := PackedVector3Array()
        for i in o.nverts():
                if not kill.has(i):
                        remap[i] = nv.size()
                        nv.append(o.verts[i])
        var remap_kill := {}
        var nf := []
        for fi in o.nfaces():
                var loop: PackedInt32Array = o.faces[fi]
                var fresh := PackedInt32Array()
                var ok := true
                for v in loop:
                        if kill.has(v):
                                ok = false
                                break
                        fresh.append(remap[v])
                if ok and fresh.size() >= 3:
                        nf.append(fresh)
                else:
                        remap_kill[fi] = true
        o._set_remap_kept(remap_kill)
        o.verts = nv
        o.faces = nf
        o.face_colors = PackedColorArray()
        o._compact_verts()
        o._validate_uv_ofs()
        o.note_geo_edit()
        commit("Delete vertices", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Deleted %d vertex(es)" % kill.size())


## Delete explicit edges of one object (texture-mode context menu): every
## face that uses one of the edges loses that edge (and vanishes when it
## becomes degenerate).
func delete_edges_list(oi: int, es: Array) -> void:
        var o := obj(oi)
        if o == null or es.is_empty():
                return
        var before := snapshot()
        var kill := {}
        for e in es:
                var a: int = (e as Vector2i).x
                var b: int = (e as Vector2i).y
                kill[PdPolyObj.edge_key(a, b)] = true
        var remap_kill := {}
        var nf := []
        for fi in o.nfaces():
                var loop: PackedInt32Array = o.faces[fi]
                var has_killed := false
                var n := loop.size()
                for i in n:
                        if kill.has(PdPolyObj.edge_key(loop[i], loop[(i + 1) % n])):
                                has_killed = true
                                break
                if not has_killed:
                        nf.append(loop)
                else:
                        remap_kill[fi] = true
        o._set_remap_kept(remap_kill)
        o.faces = nf
        o.face_colors = PackedColorArray()
        o._compact_verts()
        o._validate_uv_ofs()
        o.note_geo_edit()
        commit("Delete edges", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Deleted %d edge(s)" % es.size())


## Show/hide one object. Hiding auto-locks it and remembers that the lock
## came from the visibility toggle; showing it again releases an auto-lock
## but leaves a manual lock untouched (the user can unlock manually).
func set_object_visible(i: int, v: bool) -> void:
        var o := obj(i)
        if o == null or o.is_visible == v:
                return
        var before := snapshot()
        o.is_visible = v
        o.visual_epoch += 1     # the 3D mesh pool must re-evaluate this object
        if not v:
                # hiding auto-locks ONLY an unlocked object; a manually
                # locked object keeps its manual lock (lock_auto stays
                # false), so showing it later does not release the lock
                if not o.is_locked:
                        o.is_locked = true
                        o.lock_auto = true
        elif o.lock_auto:
                o.is_locked = false
                o.lock_auto = false
        _drop_uneditable_sel()
        commit("Toggle visibility", before)
        say("%s %s" % [o.obj_name, "shown" if v else "hidden (auto-locked)"])


## Lock/unlock one object. A manual toggle always clears the auto flag,
## so a later visibility round-trip will not release it.
func set_object_locked(i: int, v: bool) -> void:
        var o := obj(i)
        if o == null or o.is_locked == v:
                return
        var before := snapshot()
        o.is_locked = v
        o.lock_auto = false
        _drop_uneditable_sel()
        commit("Toggle lock", before)
        say("%s %s" % [o.obj_name, "locked" if v else "unlocked"])


## Remove hidden / locked objects from the selection: they cannot stay
## selected, because nothing may edit them.
func _drop_uneditable_sel() -> void:
        var keep := PackedInt32Array()
        for i in sel_objs:
                if obj_editable(i):
                        keep.append(i)
        sel_objs = keep
        if active_obj >= 0 and not obj_editable(active_obj):
                active_obj = -1
                clear_element_sel()
        _emit_sel_changed()


func _delete_verts() -> bool:
        var o := active()
        if o == null or sel_verts.is_empty():
                return false
        var kill := {}
        for v in sel_verts:
                kill[v] = true
        var remap := {}
        var nv := PackedVector3Array()
        for i in o.nverts():
                if not kill.has(i):
                        remap[i] = nv.size()
                        nv.append(o.verts[i])
        var remap_kill := {}
        var nf := []
        for fi in o.nfaces():
                var loop: PackedInt32Array = o.faces[fi]
                var fresh := PackedInt32Array()
                var ok := true
                for v in loop:
                        if kill.has(v):
                                ok = false
                                break
                        fresh.append(remap[v])
                if ok and fresh.size() >= 3:
                        nf.append(fresh)
                else:
                        remap_kill[fi] = true
        o._set_remap_kept(remap_kill)
        o.verts = nv
        o.faces = nf
        o.face_colors = PackedColorArray()
        o._compact_verts()
        o.note_geo_edit()
        clear_element_sel()
        return true


func _delete_edges() -> bool:
        var o := active()
        if o == null or sel_edges.is_empty():
                return false
        var kill := {}
        for e in sel_edges:
                kill[e] = true
        var remap_kill := {}
        var nf := []
        for fi in o.nfaces():
                var loop: PackedInt32Array = o.faces[fi]
                var has_killed := false
                var n := loop.size()
                for i in n:
                        if kill.has(PdPolyObj.edge_key(loop[i], loop[(i + 1) % n])):
                                has_killed = true
                                break
                if not has_killed:
                        nf.append(loop)
                else:
                        remap_kill[fi] = true
        o._set_remap_kept(remap_kill)
        o.faces = nf
        o.face_colors = PackedColorArray()
        o._compact_verts()
        o.note_geo_edit()
        clear_element_sel()
        return true


func _delete_faces() -> bool:
        var o := active()
        if o == null or sel_faces.is_empty():
                return false
        var kill := {}
        for fi in sel_faces:
                kill[fi] = true
        o._set_remap_kept(kill)   # flush must resample the RIGHT old islands
        var nf := []
        var nc := PackedColorArray()
        for fi in o.nfaces():
                if not kill.has(fi):
                        nf.append(o.faces[fi])
                        if fi < o.face_colors.size():
                                nc.append(o.face_colors[fi])
        o.faces = nf
        o.face_colors = nc
        o._compact_verts()
        o.note_geo_edit()
        clear_element_sel()
        return true


func duplicate_selected() -> void:
        if mode != Mode.OBJECT or sel_objs.is_empty():
                if objects.is_empty():
                        warn("The scene is empty. Add a shape from the toolbar first.")
                elif mode != Mode.OBJECT:
                        warn("Duplicate works on whole shapes. Press 1 for Object mode, select a shape, then duplicate.")
                else:
                        warn("No shape selected. Click the shape you want to duplicate first.")
                return
        var before := snapshot()
        var new_ids := PackedInt32Array()
        # a group whose members are ALL selected is duplicated as a NEW group
        # (so a duplicated tree stays one folder); a partly selected group's
        # copies simply join the original folder
        var gmap := {}
        for gn in group_names():
                var all_sel := true
                for mi in group_members(gn):
                        if not sel_objs.has(mi):
                                all_sel = false
                                break
                if all_sel:
                        gmap[gn] = unique_group_name(gn)
        for i in sel_objs:
                var src := obj(i)
                if src == null:
                        continue
                var copy := src.duplicate_obj()
                copy.obj_name = unique_name(src.obj_name)
                if gmap.has(src.group_name):
                        copy.group_name = gmap[src.group_name]
                copy.position += Vector3(grid_size, 0, 0) if grid_size > 0.01 else Vector3(0.5, 0, 0)
                objects.append(copy)
                new_ids.append(objects.size() - 1)
        if new_ids.is_empty():
                return
        commit("Duplicate", before)
        sel_objs = new_ids
        active_obj = new_ids[new_ids.size() - 1]
        _emit_sel_changed()
        say("Duplicated %d object(s)" % new_ids.size())


func paint_hit(hit: Dictionary, erase: bool) -> void:
        # hit = {"obj": int, "kind": "face"/"edge", "idx": fi or Vector2i}
        var o := obj(hit.get("obj", -1))
        if o == null:
                return
        var before := snapshot()
        if hit["kind"] == "face":
                if erase:
                        o.clear_face_color(hit["idx"])
                else:
                        o.set_face_color(hit["idx"], paint_color)
        else:
                if erase:
                        o.clear_edge_color(hit["idx"])
                else:
                        o.set_edge_color(hit["idx"], paint_color)
        # merged only for sweep-style tools, so Fill / Fill Object undos
        # step back exactly one operation
        commit("Paint" if not erase else "Erase paint", before,
                paint_tool == "Brush")
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Central paint dispatch honoring the active paint tool. Hidden or locked
## objects never accept paint.
func paint_apply(hit: Dictionary, erase: bool) -> void:
        var oi: int = hit.get("obj", -1)
        if not obj_editable(oi):
                if oi >= 0:
                        warn(edit_block_text(oi))
                return
        match paint_tool:
                "Fill":
                        if hit.get("kind", "") == "face":
                                paint_fill(oi, hit["idx"], erase)
                        else:
                                paint_hit(hit, erase)
                "Fill Object":
                        paint_object(oi, erase)
                "Pixel":
                        paint_pixel(hit, erase)
                "Brush":
                        # Texel-precise stamp around the hit point; edge hits
                        # (no face under the cursor) still color the edge.
                        if hit.get("kind", "") == "face":
                                paint_brush(oi, brush_point(hit), erase)
                        else:
                                paint_hit(hit, erase)
                "Eraser":
                        # The dedicated erase TOOL (right-click erase is
                        # gone): brush-style stamp restoring blank.
                        if hit.get("kind", "") == "face":
                                paint_brush(oi, brush_point(hit), true)
                        else:
                                paint_hit(hit, true)
                "Picker":
                        paint_pick(hit)
                "Replace":
                        paint_replace(hit)
                _:
                        paint_hit(hit, erase)


## Eyedropper: sample the texel under the hit and make it the paint
## color (Recent row updated too). A pure setting - no undo entry,
## no texel changes.
func paint_pick(hit: Dictionary) -> void:
        var o := obj(hit.get("obj", -1))
        if o == null:
                return
        if hit.get("kind", "") != "face":
                return
        var fi: int = hit["idx"]
        if fi < 0 or fi >= o.nfaces():
                return
        var p: Vector3 = hit.get("point",
                PdGeo.face_center(o.face_pts_w(fi)))
        var t := o.world_to_texel(fi, p)
        var c := o.texel_color_at(int(floorf(t.x)), int(floorf(t.y)))
        if c.a < 0.01:
                return
        paint_color = c
        remember_color(c)
        settings_changed.emit()
        say("Picked color %s" % c.to_html(false))


## REPLACE COLOR: swap the clicked texel's color for the paint color
## across the clicked face's whole island (blank counts as ONE color,
## so replacing it recolors the unpainted area). Undoable.
func paint_replace(hit: Dictionary) -> void:
        if hit.get("kind", "") != "face":
                return
        var oi: int = hit.get("obj", -1)
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                return
        var fi: int = hit["idx"]
        if fi < 0 or fi >= o.nfaces():
                return
        var p: Vector3 = hit.get("point",
                PdGeo.face_center(o.face_pts_w(fi)))
        var t := o.world_to_texel(fi, p)
        var from := o.texel_color_at(int(floorf(t.x)), int(floorf(t.y)))
        if from.a < 0.01:
                return
        var before := snapshot()
        var n := o.island_replace_color(fi, from, paint_color)
        if n == 0:
                warn("Nothing in that island has the clicked color")
                return
        # merged: a drag across several islands undoes as one sweep
        commit("Replace color", before, true)
        remember_color(paint_color)
        doc_changed.emit()
        say("Replaced the color in that island (%d texels)" % n)


## World-space anchor a Brush gesture paints around: the exact mesh hit
## point when the picker provides one, otherwise the face/edge center.
func brush_point(hit: Dictionary) -> Vector3:
        var o := obj(hit.get("obj", -1))
        if o == null:
                return Vector3.INF
        if hit.get("kind", "") == "face":
                if hit.has("point"):
                        return hit["point"]
                return PdGeo.face_center(o.face_pts_w(hit["idx"]))
        var e: Vector2i = hit["idx"]
        return (o.wvert(e.x) + o.wvert(e.y)) * 0.5


## Brush paint: stamps a circular TEXEL footprint of radius brush_size
## around `point` on the mesh surface. Only texels whose world position
## lies inside the radius (and inside their face polygon) are painted, so
## the stroke lands exactly where the ring cursor drags - never the whole
## face. Opacity / edge smoothness / face lock ride along (the
## Eraser tool uses the exact same settings).
func paint_brush(oi: int, point: Vector3, erase: bool) -> void:
        var o := obj(oi)
        if o == null or point == Vector3.INF:
                return
        var before := snapshot()
        var n := o.brush_stamp(point, brush_size, paint_color, erase,
                brush_opacity, brush_smooth, stroke_lock_face(oi))
        if n == 0:
                return
        commit("Brush paint" if not erase else "Erase brush", before, true)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Paint (or clear) a fixed set of faces WITHOUT touching undo history -
## used for the live preview while the user drags inside a color picker.
## A single commit is created when the picker closes (see the panel).
func paint_faces_live(faces: PackedInt32Array, c: Color) -> void:
        var o := active()
        if o == null:
                return
        o.begin_bulk(faces.size())
        for fi in faces:
                if fi >= 0 and fi < o.nfaces():
                        if c.a < 0.01:
                                o.clear_face_color(fi)
                        else:
                                o.set_face_color(fi, c)
        o.end_bulk()
        doc_changed.emit()


## Paint (or clear) a fixed set of faces - used by the panel's face-color
## editor so a selected face's color can be adjusted directly.
func paint_faces(faces: PackedInt32Array, c: Color) -> void:
        var o := active()
        if o == null or faces.is_empty():
                return
        var before := snapshot()
        o.begin_bulk(faces.size())
        for fi in faces:
                if fi >= 0 and fi < o.nfaces():
                        if c.a < 0.01:
                                o.clear_face_color(fi)
                        else:
                                o.set_face_color(fi, c)
        o.end_bulk()
        commit("Edit face color", before)
        doc_changed.emit()


## Bucket fill: paints EXACTLY the face under the cursor - its whole
## island, every texel it renders with, edge to edge. It never spreads to
## neighboring faces; painting an entire object at once is Fill Object's
## job.
func paint_fill(oi: int, fi: int, erase: bool) -> void:
        var o := obj(oi)
        if o == null or fi < 0 or fi >= o.nfaces():
                return
        o.ensure_uv()
        var before := snapshot()
        if erase:
                o.clear_face_color(fi)
        else:
                o.set_face_color(fi, paint_color)
        commit("Fill face" if not erase else "Erase fill", before)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Paint (or clear) every face of one object.
func paint_object(oi: int, erase: bool) -> void:
        var o := obj(oi)
        if o == null:
                return
        var before := snapshot()
        o.begin_bulk(o.nfaces())
        for f in o.nfaces():
                if erase:
                        o.clear_face_color(f)
                else:
                        o.set_face_color(f, paint_color)
        o.end_bulk()
        commit("Fill object" if not erase else "Erase object", before)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Pixel-art paint: a TEXEL-PERFECT brush. The hit point is converted to
## the exact atlas texel the GPU samples there; an N x N texel block
## (doc.pixel_px) aligned to the texel grid is painted, restricted to the
## hit face's sampling polygon. Successive hits are joined by a texel
## line so fast strokes leave no gaps. `hit` must carry obj/idx/point.
func paint_pixel(hit: Dictionary, erase: bool) -> void:
        if hit.get("kind", "") != "face":
                paint_hit(hit, erase)
                return
        var oi: int = hit.get("obj", -1)
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                return
        var fi: int = hit["idx"]
        if fi < 0 or fi >= o.nfaces():
                return
        var p: Vector3 = hit.get("point",
                PdGeo.face_center(o.face_pts_w(fi)))
        var t := o.world_to_texel(fi, p)
        var prev := Vector2.ZERO
        var have_prev := false
        var key := "%d_%d" % [oi, fi]
        if pixel_prev.has(key):
                prev = pixel_prev[key]
                have_prev = true
        var before := snapshot()
        # FACE LOCK: the pixel stroke may not leave the face it
        # started on.
        if stroke_lock_face(oi) >= 0 and fi != stroke_lock_face(oi):
                return
        var n := o.pixel_face_line(fi, prev, t, have_prev,
                maxi(1, int(pixel_px)), paint_color, erase)
        pixel_prev[key] = t
        if n == 0:
                return
        commit("Pixel paint" if not erase else "Erase pixel", before, true)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Reset the pixel-brush stroke memory (called when a paint gesture
## starts) so a new stroke never connects to the previous one.
func pixel_stroke_begin() -> void:
        pixel_prev = {}


## Push a color onto the Recent list (most recent first, deduped with an
## 8-bit tolerance: colors closer than ~2/255 per channel are invisible
## apart in the tiny swatches, so they must not pile up in the row).
func remember_color(c: Color) -> void:
        var out := PackedColorArray([c])
        for k in recent_colors:
                if absf(k.r - c.r) > 0.008 or absf(k.g - c.g) > 0.008 \
                                or absf(k.b - c.b) > 0.008:
                        out.append(k)
        recent_colors = out.slice(0, 8)


const NAME_MAX := 64

# ------------------------------------------------------------- groups ---
## Groups are hierarchy FOLDERS: a shape's `group_name` says which folder it is
## in ("" = none). Folders hold no transform of their own - selecting a folder
## selects its shapes and the existing multi-selection moves / rotates /
## scales / duplicates / deletes them as one.

## Folder names in order of first appearance.
func group_names() -> PackedStringArray:
        var out := PackedStringArray()
        for o in objects:
                if o.group_name != "" and not out.has(o.group_name):
                        out.append(o.group_name)
        return out


func group_members(gname: String) -> PackedInt32Array:
        var out := PackedInt32Array()
        if gname == "":
                return out
        for i in objects.size():
                if objects[i].group_name == gname:
                        out.append(i)
        return out


func unique_group_name(base: String) -> String:
        var b := base.strip_edges()
        if b == "":
                b = "Group"
        if b.length() > NAME_MAX - 5:
                b = b.substr(0, NAME_MAX - 5).strip_edges()
        var names := group_names()
        if not names.has(b):
                return b
        var n := 2
        while names.has("%s %d" % [b, n]):
                n += 1
        return "%s %d" % [b, n]


## Put the selected shapes into one new folder (Ctrl+G).
func group_selected(gname: String = "") -> void:
        if mode != Mode.OBJECT:
                warn("Group works on whole shapes. Press 1 for Object mode, select two or more shapes, then group.")
                return
        var ids := PackedInt32Array()
        for i in sel_objs:
                if obj(i) != null:
                        ids.append(i)
        if ids.size() < 2:
                warn("Select two or more shapes to group them (Shift+click adds to the selection).")
                return
        var before := snapshot()
        var g := unique_group_name(gname if gname.strip_edges() != "" else "Group")
        for i in ids:
                obj(i).group_name = g
        commit("Group", before)
        say("Grouped %d shapes into \"%s\"" % [ids.size(), g])


## Dissolve every folder that holds a selected shape (Ctrl+Shift+G). The
## shapes stay exactly where they are.
func ungroup_selected() -> void:
        var gs := {}
        for i in sel_objs:
                var o := obj(i)
                if o != null and o.group_name != "":
                        gs[o.group_name] = true
        if gs.is_empty():
                warn("The selection is not inside a group.")
                return
        var before := snapshot()
        var n := 0
        for o in objects:
                if gs.has(o.group_name):
                        o.group_name = ""
                        n += 1
        commit("Ungroup", before)
        say("Ungrouped %d shape(s)" % n)


## Select every shape of a folder.
func select_group(gname: String, additive: bool = false) -> void:
        var mem := group_members(gname)
        if mem.is_empty():
                return
        if not additive:
                clear_all_sel()
        var last := -1
        for i in mem:
                if obj_editable(i):
                        select_object(i, true)
                        last = i
        if last >= 0:
                select_object(last, true)


func rename_group(old_name: String, new_name: String) -> void:
        var nm := new_name.strip_edges()
        if nm.length() > NAME_MAX:
                nm = nm.substr(0, NAME_MAX).strip_edges()
        if nm == "" or nm == old_name:
                return
        var mem := group_members(old_name)
        if mem.is_empty():
                return
        if group_names().has(nm):
                warn("A group named \"%s\" already exists." % nm)
                return
        var before := snapshot()
        for i in mem:
                obj(i).group_name = nm
        commit("Rename group", before)


## Eye toggle of a folder row: one undo step for the whole folder.
func set_group_visible(gname: String, v: bool) -> void:
        var mem := group_members(gname)
        if mem.is_empty():
                return
        var before := snapshot()
        var changed := false
        for i in mem:
                var o := obj(i)
                if o.is_visible == v:
                        continue
                changed = true
                o.is_visible = v
                o.visual_epoch += 1
                if not v:
                        if not o.is_locked:
                                o.is_locked = true
                                o.lock_auto = true
                elif o.lock_auto:
                        o.is_locked = false
                        o.lock_auto = false
        if not changed:
                return
        _drop_uneditable_sel()
        commit("Toggle group visibility", before)
        say("%s %s" % [gname, "shown" if v else "hidden (auto-locked)"])


func set_group_locked(gname: String, v: bool) -> void:
        var mem := group_members(gname)
        if mem.is_empty():
                return
        var before := snapshot()
        var changed := false
        for i in mem:
                var o := obj(i)
                if o.is_locked == v:
                        continue
                changed = true
                o.is_locked = v
                o.lock_auto = false
        if not changed:
                return
        _drop_uneditable_sel()
        commit("Toggle group lock", before)
        say("%s %s" % [gname, "locked" if v else "unlocked"])


func rename_object(i: int, new_name: String) -> void:
        var o := obj(i)
        if o == null:
                return
        var nm := new_name.replace("\n", " ").replace("\t", " ").strip_edges()
        # the hierarchy's own " (boolean)" label never becomes part of a name
        nm = nm.trim_suffix(" (boolean)").strip_edges()
        if nm.length() > NAME_MAX:
                nm = nm.substr(0, NAME_MAX).strip_edges()
        if nm.is_empty() or nm == o.obj_name:
                return
        # two models with one name would be indistinguishable in the hierarchy
        # and in exported scenes
        var final_name := unique_name(nm, i)
        var before := snapshot()
        o.obj_name = final_name
        commit("Rename", before)
        if final_name != nm:
                warn("\"%s\" is already used - named it \"%s\"" % [nm, final_name])
        _emit_sel_changed()


func set_object_pos(i: int, p: Vector3) -> void:
        var o := obj(i)
        if o == null:
                return
        var before := snapshot()
        o.position = p
        # (world-space caches follow the transform values by themselves)
        commit("Edit position", before, true)


func set_object_scale(i: int, s: Vector3) -> void:
        var o := obj(i)
        if o == null:
                return
        var before := snapshot()
        o.scale3 = Vector3(
                maxf(0.001, s.x), maxf(0.001, s.y), maxf(0.001, s.z))
        # (world-space caches follow the transform values by themselves)
        commit("Edit scale", before, true)


## Whole-object rotation (euler degrees, pivots on the object's center).
## The typed Rotation row lands here; merged commits keep a spinner drag
## as one undo step.
func set_object_rotation(i: int, r: Vector3) -> void:
        var o := obj(i)
        if o == null:
                return
        var before := snapshot()
        o.rotation_deg = r
        # (world-space caches follow the transform values by themselves)
        commit("Edit rotation", before, true)


## Where a selection "stands": the centre of its footprint at its lowest
## point - the natural pivot for placing a tree / prop / building on the ground.
func selection_base_pivot() -> Vector3:
        var n := 0
        var c := Vector3.ZERO
        var low := INF
        for i in sel_objs:
                var o := obj(i)
                if o == null:
                        continue
                var bb := o.aabb_w() if o.has_method("aabb_w") else AABB(o.position, Vector3.ZERO)
                c.x += bb.position.x + bb.size.x * 0.5
                c.z += bb.position.z + bb.size.z * 0.5
                low = minf(low, bb.position.y)
                n += 1
        if n == 0:
                return Vector3.ZERO
        return Vector3(c.x / n, low, c.z / n)


## Move, yaw and uniformly scale the WHOLE object selection as one rigid body
## in ONE undo step - the way to place a duplicated tree, prop or building.
## `move` is applied after yaw/scale; the pivot defaults to selection_base_pivot().
func transform_selected(move: Vector3, yaw_deg: float = 0.0, scale_mul: float = 1.0, pivot: Variant = null) -> void:
        var ids := PackedInt32Array()
        for i in sel_objs:
                if obj(i) != null and obj_editable(i):
                        ids.append(i)
        if ids.is_empty():
                warn("Select one or more shapes first.")
                return
        var s := maxf(0.001, scale_mul)
        var pv: Vector3 = pivot if pivot is Vector3 else selection_base_pivot()
        var before := snapshot()
        var rot := Basis(Vector3.UP, deg_to_rad(yaw_deg))
        for i in ids:
                var o := obj(i)
                o.position = pv + rot * ((o.position - pv) * s) + move
                o.scale3 = Vector3(maxf(0.001, o.scale3.x * s), maxf(0.001, o.scale3.y * s), maxf(0.001, o.scale3.z * s))
                if not is_zero_approx(yaw_deg):
                        var b := rot * Basis.from_euler(Vector3(deg_to_rad(o.rotation_deg.x), deg_to_rad(o.rotation_deg.y), deg_to_rad(o.rotation_deg.z)))
                        var e := b.get_euler()
                        o.rotation_deg = Vector3(rad_to_deg(e.x), rad_to_deg(e.y), rad_to_deg(e.z))
        commit("Transform selection", before)
        say("Transformed %d shape(s)" % ids.size())


# -------------------------------------- element rotation + scale rows ---
# The Rotation and Scale fields for VERTEX / EDGE / FACE selections turn /
# stretch the affected verts around the frozen selection center. There is
# no per-face transform property to persist, so the rows drive a CHAIN:
# it freezes the selection's vertex positions and center once, every
# change recomposes from those frozen originals to the ABSOLUTE totals
# (drift-free - a 37° step then a 323° step lands exactly back on 0/360),
# and the chain resets when the selection changes. Rotation and scale
# COMPOSE (scale first, then rotate - Blender's local-S-then-R order), so
# using one row never undoes the other. Each committed change merges into
# one undo step, exactly like the move/scale rows.
var _elem_rot_total := Vector3.ZERO
var _elem_scale_total := Vector3.ONE
var _elem_sig := ""
var _elem_gesture := {}


## Start (or reuse) the element chain for the current selection.
## Returns false with no editable selection.
func _elem_chain_begin() -> bool:
        var o := active()
        if o == null or not obj_editable(active_obj):
                return false
        var affected := affected_verts()
        if affected.is_empty():
                return false
        var sig := "%d:%s:%s:%s:%d" % [mode, sel_verts, sel_edges,
                sel_faces, active_obj]
        if sig != _elem_sig:
                _elem_sig = sig
                _elem_rot_total = Vector3.ZERO
                _elem_scale_total = Vector3.ONE
                var origs := {}
                var lo := Vector3.INF
                var hi := -Vector3.INF
                for oi in affected:
                        var oo := obj(oi)
                        if oo == null:
                                continue
                        var ids: PackedInt32Array = affected[oi]
                        var arr := PackedVector3Array()
                        arr.resize(ids.size())
                        for k in ids.size():
                                arr[k] = oo.wvert(ids[k])
                                lo = lo.min(arr[k])
                                hi = hi.max(arr[k])
                        origs[oi] = {"verts": ids, "pos": arr}
                if origs.is_empty():
                        return false
                _elem_gesture = {
                        "origs": origs,
                        "ctr": (lo + hi) * 0.5 if lo != Vector3.INF
                                else sel_center_w(),
                }
        return not _elem_gesture.is_empty()


## The chain's accumulated absolute rotation (what the panel shows).
func elem_rot_total() -> Vector3:
        return _elem_rot_total


## The chain's accumulated absolute scale (what the panel shows).
func elem_scale_total() -> Vector3:
        return _elem_scale_total


## Re-place every affected vert from the FROZEN originals: scale first
## (world-axis factors, Blender's local-S-then-R order), then rotate.
## Shared by both rows, so the two always compose.
func _elem_recompose() -> void:
        var origs: Dictionary = _elem_gesture["origs"]
        var ctr: Vector3 = _elem_gesture["ctr"]
        var rot := Basis.from_euler(_elem_rot_total * PI / 180.0)
        var s := _elem_scale_total
        var scl := Basis.from_scale(Vector3(
                maxf(0.001, absf(s.x)), maxf(0.001, absf(s.y)),
                maxf(0.001, absf(s.z))))
        for oi in origs:
                var o := obj(oi)
                if o == null:
                        continue
                var ids: PackedInt32Array = origs[oi]["verts"]
                var pos: PackedVector3Array = origs[oi]["pos"]
                for k in ids.size():
                        var w := ctr + rot * (scl * (pos[k] - ctr))
                        o.set_wvert(ids[k], snap_v3(w) if snap_enabled else w)


## Rotate the chain selection to the ABSOLUTE euler `target_deg` around
## the frozen center. Commits as a merged undo step per call.
func elem_rot_apply_abs(target_deg: Vector3) -> bool:
        if not _elem_chain_begin():
                return false
        var before := snapshot()
        _elem_rot_total = target_deg
        _elem_recompose()
        commit("Edit rotation", before, true)
        return true


## Scale the chain selection to the ABSOLUTE world-axis factors `target_s`
## around the frozen center (1 = unchanged). Components are clamped away
## from zero so a typo can never collapse the geometry. Commits as a
## merged undo step per call.
func elem_scale_apply_abs(target_s: Vector3) -> bool:
        if not _elem_chain_begin():
                return false
        var before := snapshot()
        _elem_scale_total = target_s
        _elem_recompose()
        commit("Edit scale", before, true)
        return true


## Clear the chain (selection changed / action replaced it).
func elem_rot_chain_reset() -> void:
        _elem_sig = ""
        _elem_rot_total = Vector3.ZERO
        _elem_scale_total = Vector3.ONE
        _elem_gesture = {}


func move_element_targets(oi: int, targets: Dictionary, label: String) -> void:
        # targets: {vert_index: world_position}; commits as a merged edit.
        var o := obj(oi)
        if o == null:
                return
        var before := snapshot()
        for vi in targets:
                o.set_wvert(vi, targets[vi])
        commit(label, before, true)


# -------------------------------------------------- texture mode ops ---
## Commit a canvas stroke that was applied directly to the object's texels
## (the canvas captured `before` at stroke start and mutated live).
func commit_tex(label: String, before: Array) -> void:
        commit(label, before, true)
        doc_changed.emit()


## Canvas Fill: repaint exactly the clicked face's texture island.
func tex_fill_island(oi: int, fi: int, erase: bool) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                warn(edit_block_text(oi))
                return
        var before := snapshot()
        if not o.canvas_fill(fi, paint_color, erase):
                return
        commit("Fill island" if not erase else "Clear island", before)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Canvas Fill Object: repaint every island of the object.
func tex_fill_object(oi: int, erase: bool) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                warn(edit_block_text(oi))
                return
        var before := snapshot()
        o.canvas_fill_all(paint_color, erase)
        commit("Fill object" if not erase else "Clear object", before)
        if not erase:
                remember_color(paint_color)
        doc_changed.emit()


## Canvas REPLACE COLOR: every texel of `from_col` across the WHOLE canvas
## (all faces, the entire atlas) becomes the paint color. `replace_tolerance`
## widens the match: 0 = the exact color, 1 = everything. Undoable.
func tex_replace_color(oi: int, from_col: Color) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                warn(edit_block_text(oi))
                return
        var before := snapshot()
        var n := o.replace_color_everywhere(from_col, paint_color,
                replace_tolerance)
        if n == 0:
                warn("Nothing on the canvas has that color")
                return
        commit("Replace color", before, true)
        remember_color(paint_color)
        doc_changed.emit()
        say("Replaced the color on the whole canvas (%d texels)" % n)


## Reset ALL paint of an object: the canvas is discarded and the texture
## slot is EMPTY again (the checkerboard placeholder returns).
func tex_clear_object(oi: int) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                warn(edit_block_text(oi))
                return
        var before := snapshot()
        o.canvas_clear_all()
        commit("Reset paint", before)
        say("Paint reset - texture slot is empty again")
        doc_changed.emit()


## Weld the mesh vertices under the selected UV corners (texture-mode
## context menu). Undoable.
func merge_uv_verts(oi: int) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                return
        var ids := PackedInt32Array()
        for c in sel_uvs:
                var fi: int = (c as Vector2i).x
                var k: int = (c as Vector2i).y
                if fi >= 0 and fi < o.nfaces():
                        var loop := o.face_loop(fi)
                        if k >= 0 and k < loop.size():
                                ids.append(loop[k])
        if ids.is_empty():
                warn("Select UV vertices to merge first")
                return
        var before := snapshot()
        var err := o.merge_verts(ids)
        if err != "":
                warn(err)
                return
        commit("Merge vertices", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Merged %d vertices" % ids.size())


## Extrude the selected island (face) along its normal; the new top face
## becomes the selection. Undoable.
func extrude_uv_face(oi: int, fi: int) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                return
        if fi < 0 or fi >= o.nfaces():
                return
        var before := snapshot()
        var new_fi := o.extrude_face(fi, grid_size)
        if new_fi < 0:
                warn("Could not extrude that face")
                return
        commit("Extrude face", before)
        select_faces(PackedInt32Array([new_fi]))
        say("Extruded face")


## Extrude the selected UV edges as fins pushed along their face normal.
func extrude_uv_edges(oi: int) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi):
                return
        if sel_uv_edges.is_empty():
                warn("Select UV edges to extrude first")
                return
        var before := snapshot()
        var made := o.extrude_edges_uv(sel_uv_edges, grid_size)
        if made == 0:
                warn("Could not extrude those edges")
                return
        commit("Extrude edges", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Extruded %d edge(s)" % made)


## Clear all UV offsets of an object (re-unwrap every face flat).
func uv_reset_object(oi: int) -> void:
        var o := obj(oi)
        if o == null:
                _blocked("object", "Select a shape first.")
                return
        if not obj_editable(oi):
                warn(edit_block_text(oi))
                return
        var before := snapshot()
        if o.uv_ofs.is_empty():
                warn("Nothing to reset. The UVs are already in their default layout.")
                return
        o.uv_reset(-1)
        commit("Reset UVs", before)
        uv_rot_total = 0.0
        _uv_rot_sig = ""
        say("UVs reset to planar unwrap")
        doc_changed.emit()


func set_tex_edit(v: bool) -> void:
        tex_edit = v
        clear_element_sel()
        settings_changed.emit()
        _emit_sel_changed()


func set_uv_snap(v: bool) -> void:
        uv_snap = v
        settings_changed.emit()
        say("UV snapping %s" % ("ON - drags land on texel boundaries" if v else "OFF"))


# ------------------------------------------------- 3D context menu ops ---
## Extrude every selected face of the active object along its normal.
## Blender semantics: the original faces are CONSUMED - side
## walls connect the old boundaries to moved copies, and the moved copies
## become the new selection. No leftover face stays behind.
func extrude_selected_faces() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty() \
                        or mode != Mode.FACE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("faces", "Select faces to extrude first.")
                return
        var before := snapshot()
        var dist := maxf(0.25, grid_size)
        var new_ids := o.extrude_faces(PackedInt32Array(sel_faces), dist)
        if new_ids.is_empty():
                warn("Could not extrude those faces")
                return
        commit("Extrude faces", before)
        select_faces(new_ids)
        say("Extruded %d face(s) - drag them to shape" % new_ids.size())


## Extrude every selected face of the active object as ONE REGION: shared
## edges get no walls, the whole selection moves along the area-weighted
## average normal like a single face. Undoable; the moved region becomes
## the selection.
func extrude_selected_faces_combined() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty() \
                        or mode != Mode.FACE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("faces", "Select faces to extrude first.")
                return
        var before := snapshot()
        var dist := maxf(0.25, grid_size)
        var new_ids := o.extrude_faces_combined(
                PackedInt32Array(sel_faces), dist)
        if new_ids.is_empty():
                warn("Could not extrude those faces as one region")
                return
        commit("Extrude faces combined", before)
        select_faces(new_ids)
        say("Extruded %d face(s) as one region - drag them to shape"
                % new_ids.size())


## Depth used by the right-click Inset / Outset actions (world units).
func set_inset_dist(v: float) -> void:
        inset_dist = clampf(v, 0.05, 4.0)
        settings_changed.emit()


## Inset (dist_w > 0) or outset (dist_w < 0) every selected face of the
## active object: each face gets a coplanar ring strip plus a smaller /
## larger inner face - no duplicate faces, the surface stays closed.
## Undoable; the inner faces stay selected (they keep the originals' slots).
func inset_selected_faces(dist_w: float) -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty() \
                        or mode != Mode.FACE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("faces", "Select faces to inset/outset first.")
                return
        var before := snapshot()
        var done: PackedInt32Array = o.inset_faces(
                PackedInt32Array(sel_faces), dist_w)
        if done.is_empty():
                warn("Could not inset/outset those faces")
                return
        commit("Inset faces" if dist_w > 0.0 else "Outset faces", before)
        say("%s %d face(s) by %.2f - drag the edges to shape"
                % ["Inset" if dist_w > 0.0 else "Outset", done.size(),
                absf(dist_w)])


# ------------------------------------------------- boolean / flip / sub ---
## APPLY-BAKED BOOLEANS. A shape set as a boolean TOOL (Set as Boolean >
## op) carries one operation - Subtract, Union or Intersect. NOTHING is
## computed while the tool moves (real-time re-evaluation rebuilt a whole
## BSP tree per drag step and read as editor lag); the cut exists only
## when boolean_apply_tool bakes it into the bases (ONE undoable step).
## The tool STAYS after Apply: move it, Apply again, or right-click >
## Remove Boolean to finish.


## Set (op = PdBoolean.OP_*) or clear (op = -1) the boolean flag on
## one shape. Undoable.
func set_object_boolean(i: int, op: int) -> void:
        var o := obj(i)
        if o == null or not obj_editable(i):
                _blocked("objects", "Select a visible, unlocked shape first.")
                return
        if o.is_boolean_tool() and op == o.boolean_op:
                return
        var before := snapshot()
        o.boolean_op = op if op >= 0 else -1
        o.mark_geo_changed()      # render state (translucency) must follow
        commit("Set as boolean" if op >= 0 else "Stop being boolean", before)
        _emit_sel_changed()
        if op >= 0:
                say(("%s is set as Boolean - apply the boolean type "
                        + "(Subtract / Union / Intersect) from the right "
                        + "side panel, move it over a shape, then press "
                        + "Apply Boolean to cut") % o.obj_name)
        else:
                say("%s is a normal shape again" % o.obj_name)


## Cycle or set the operation of the boolean tool `i` (panel row).
## Nothing is cut here - the choice only takes effect on Apply.
func set_boolean_op(i: int, op: int) -> void:
        var o := obj(i)
        if o == null or not o.is_boolean_tool() or o.boolean_op == op:
                return
        var before := snapshot()
        o.boolean_op = op
        o.mark_geo_changed()
        commit("Boolean operation", before)
        _emit_sel_changed()
        say("%s set to %s - nothing is cut until you press Apply Boolean"
                % [o.obj_name, PdBoolean.op_name(op)])


## ASYNC. Bake the boolean tool `i` into every base it currently
## affects: each base is replaced by the full-quality result (same name,
## transform, shading, inherited paint). ONE undoable step. The tool
## STAYS a boolean and stays selected, so it can be moved and applied
## again elsewhere. A base that was already baked with this exact
## operation + transform is skipped (a re-apply without moving the tool
## must not touch it - the engine would shred the first cut's walls).
func boolean_apply_tool(i: int) -> void:
        var cutter := obj(i)
        if cutter == null or not cutter.is_boolean_tool():
                warn("That shape is not a boolean tool. Right-click a shape > Set as Boolean first.")
                return
        if not obj_editable(i):
                warn(edit_block_text(i))
                return
        for bi in PdBoolean.affected_bases(self, i):
                if not obj_editable(bi):
                        warn(edit_block_text(bi))
                        return
        var before := snapshot()
        say("Applying boolean %s..." % PdBoolean.op_name(cutter.boolean_op))
        var res: Dictionary = await PdBoolean.bake(self, i)
        if not bool(res.get("ok", false)):
                warn(String(res.get("error", "The boolean failed")))
                return
        var results: Dictionary = res["results"]
        if results.is_empty():
                # every overlapping base was already baked with this exact
                # operation + transform: nothing to do, nothing to undo
                say(("%s was already applied right here - the shape is "
                        + "unchanged. Move the boolean to a new spot and "
                        + "Apply again, or Remove Boolean when done.")
                        % PdBoolean.op_name(cutter.boolean_op))
                return
        # each result inherits the base's bake history + this bake's record
        var record: Dictionary = PdBoolean.bake_record(cutter)
        for oi in results:
                var base_obj := obj(oi)
                var ro: PdPolyObj = results[oi]
                if base_obj != null:
                        ro.bake_hist = base_obj.bake_hist.duplicate(true)
                ro.bake_hist.append(record.duplicate(true))
                objects[oi] = ro
        commit("Apply boolean", before)
        # the tool keeps the selection so it can be moved and applied
        # again right away
        active_obj = i
        sel_objs = PackedInt32Array([i])
        clear_element_sel()
        _emit_sel_changed()
        var skip_note := ""
        if int(res.get("skipped", 0)) > 0:
                skip_note = " (%d shape(s) were already cut here and stayed unchanged)" \
                                % int(res["skipped"])
        say(("%s applied to %d shape(s) (%d faces)%s - the boolean stays: "
                + "move it and Apply again, or Remove Boolean when done")
                % [PdBoolean.op_name(cutter.boolean_op), results.size(),
                int(res["faces"]), skip_note])


## FLIP: reverse the winding (and with it the normal) of the selected
## faces. Faces with no selection: nothing. Undoable.
func flip_selected_faces() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty() \
                        or mode != Mode.FACE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("faces", "Select faces to flip first.")
                return
        var before := snapshot()
        var n := o.flip_faces(PackedInt32Array(sel_faces))
        if n == 0:
                warn("Nothing to flip")
                return
        commit("Flip faces", before)
        say("Flipped %d face(s) - their normals now point the other way" % n)


## FLIP: reverse every face of the selected object(s) - the classic
## "my model is inside-out" fix. Undoable.
func flip_object_normals() -> void:
        if mode != Mode.OBJECT or sel_objs.is_empty():
                _blocked("objects", "Select a shape in Object mode to flip its normals.")
                return
        var before := snapshot()
        var n := 0
        for i in sel_objs:
                var o := obj(i)
                if o != null and obj_editable(i):
                        n += o.flip_faces(PackedInt32Array())
        if n == 0:
                warn("Nothing to flip")
                return
        commit("Flip normals", before)
        say("Flipped the normals of %d object(s)" % sel_objs.size())


## SUBDIVIDE: every face of the selected object(s) splits into a ring of
## quads at its edge midpoints. smooth=false keeps the shape exact;
## smooth=true relaxes it (Catmull-Clark) toward a rounded surface.
## Undoable; the paint follows the split (each new quad resamples from
## its parent face's island).
func subdivide_selected_objects(smooth: bool) -> void:
        if mode != Mode.OBJECT or sel_objs.is_empty():
                _blocked("objects", "Select a shape in Object mode to subdivide it.")
                return
        var before := snapshot()
        var did := 0
        for i in sel_objs:
                var o := obj(i)
                if o == null or not obj_editable(i) or o.nfaces() == 0:
                        continue
                var nf: int = o.subdivide(PackedInt32Array(), smooth)
                if nf > 0:
                        did += 1
        if did == 0:
                warn("Nothing to subdivide")
                return
        commit("Subdivide smooth" if smooth else "Subdivide", before)
        say("Subdivided %d object(s)%s - %s"
                % [did, " with smoothing" if smooth else "",
                "the surface is now rounded" if smooth
                else "the shape is unchanged, just denser"])


## SUBDIVIDE the selected faces only (Face mode): each selected face
## splits into a ring of quads at its edge midpoints. Undoable.
func subdivide_selected_faces() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty() \
                        or mode != Mode.FACE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("faces", "Select faces to subdivide first.")
                return
        var before := snapshot()
        var nf: int = o.subdivide(PackedInt32Array(sel_faces), false)
        if nf <= 0:
                warn("Could not subdivide those faces")
                return
        commit("Subdivide faces", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Subdivided the selection into %d faces" % nf)


## Active UV transform tool: "none" / "rotate" / "scale". The texture
## toolbar toggles it; the right panel shows the matching slider row.
func set_uv_tool(t: String) -> void:
        var v := t if t in ["none", "rotate", "scale"] else "none"
        if uv_tool == v:
                return
        uv_tool = v
        uv_rot_total = 0.0
        _uv_rot_sig = ""
        settings_changed.emit()


## Which element type Edit-UV picks / box selects: "vertex" / "edge" /
# "face".
func set_uv_elem_mode(m: String) -> void:
        var v := m if m in ["vertex", "edge", "face"] else "face"
        if uv_elem_mode == v:
                return
        uv_elem_mode = v
        settings_changed.emit()
        _emit_sel_changed()


## Per-object shading: smooth (averaged vertex normals) or flat (hard
## per-face normals). Undoable, saved with the object.
func set_object_smooth(oi: int, v: bool) -> void:
        var o := obj(oi)
        if o == null or o.shade_smooth == v:
                return
        var before := snapshot()
        o.shade_smooth = v
        commit("Shade smooth" if v else "Shade flat", before)
        say("%s shading for %s" % ["Smooth" if v else "Flat", o.obj_name])


## Extrude every selected edge of the active object as a fin along the
## normal of its containing face. Undoable.
func extrude_selected_edges() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_edges.is_empty() \
                        or mode != Mode.EDGE and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("edges", "Select edges to extrude first.")
                return
        var before := snapshot()
        var dist := maxf(0.25, grid_size)
        var made := o.extrude_edges_mesh(sel_edges, dist)
        if made == 0:
                warn("Could not extrude those edges")
                return
        commit("Extrude edges", before)
        say("Extruded %d edge(s)" % made)


## Weld the selected vertices of the active object to their centroid.
## Undoable. Works in Vertex mode AND on UV-corner selections.
func merge_selected_verts() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) \
                        or mode != Mode.VERTEX and not (mode == Mode.TEXTURE and tex_edit):
                _blocked("verts", "Select two or more vertices to merge first.")
                return
        var ids := PackedInt32Array(sel_verts)
        if ids.size() < 2 and not sel_uvs.is_empty():
                for c in sel_uvs:
                        var fi: int = (c as Vector2i).x
                        var k: int = (c as Vector2i).y
                        if fi >= 0 and fi < o.nfaces():
                                var loop := o.face_loop(fi)
                                if k >= 0 and k < loop.size() and not ids.has(loop[k]):
                                        ids.append(loop[k])
        if ids.size() < 2:
                warn("Merge needs at least two vertices. Shift+click to add more.")
                return
        var before := snapshot()
        var err := o.merge_verts(ids)
        if err != "":
                warn(err)
                return
        commit("Merge vertices", before)
        clear_element_sel()
        _emit_sel_changed()
        say("Merged %d vertices" % ids.size())


# --------------------------------------------------------- fill face ---
## FILL FACE from a vertex selection: 3+ selected vertices become ONE new
## polygon face, corner-ordered around their centroid so the loop cannot
## self-cross. The face's orientation follows the normals of the faces
## the selected verts already belong to, so on a solid the new face
## points outward like its neighbours. Undoable.
func fill_face_from_verts() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or mode != Mode.VERTEX:
                _blocked("verts", "Switch to Vertex mode and select 3+ vertices to fill a face.")
                return
        if sel_verts.size() < 3:
                warn("Fill Face needs at least 3 selected vertices. Shift+click more vertices.")
                return
        var ids := PackedInt32Array(sel_verts)
        # reference normal: the faces these verts already sit on
        var ref_n := Vector3.ZERO
        for fi in o.nfaces():
                var shared := 0
                for v in o.face_loop(fi):
                        if ids.has(v):
                                shared += 1
                if shared >= 2:
                        ref_n += o.face_normal_w(fi)
        var ordered := PdGeo.order_ngon(ids, o.verts, ref_n)
        if ordered.size() < 3:
                warn("Those vertices do not form a fillable face")
                return
        # refuse an exact duplicate of an existing face
        var want := {}
        for v in ordered:
                want[v] = true
        for fi in o.nfaces():
                var loop := o.face_loop(fi)
                if loop.size() != ordered.size():
                        continue
                var have := {}
                for v in loop:
                        have[v] = true
                if have.size() == want.size() and have == want:
                        warn("That face already exists")
                        return
        # orientation: neighbour normals when they agree, otherwise the
        # reliable "outward = away from the object's center" heuristic
        # (fills are almost always caps of holes on solids)
        var pts := PackedVector3Array()
        for v in ordered:
                pts.append(o.wvert(v))
        var n := PdGeo.face_normal(pts)
        if n != Vector3.ZERO:
                var ref := ref_n if ref_n.length() > 0.001 \
                        else (PdGeo.face_center(pts) - o.center_w())
                if ref.length() > 0.001 and n.dot(ref) < 0.0:
                        ordered.reverse()
        var before := snapshot()
        o.faces.append(ordered)
        o.note_geo_edit()
        commit("Fill face", before)
        say("Filled 1 face (%d corners)" % ordered.size())


## FILL FACE from an edge selection - the "bridge" builder:
##  - 2+ edges forming one closed loop are capped with one polygon face
##  - two disjoint edges are bridged with one quad
##  - two closed edge loops of equal length are bridged with a wall of
##    quads (Blender's Bridge Edge Loops, twist-minimizing)
## Undoable; reports precisely what is missing when it cannot run.
func fill_face_from_edges() -> void:
        var oi := active_obj
        var o := obj(oi)
        if o == null or not obj_editable(oi) or mode != Mode.EDGE:
                _blocked("edges", "Switch to Edge mode and select 2+ edges to fill or bridge.")
                return
        if sel_edges.size() < 2:
                warn("Fill Face needs at least 2 selected edges. Shift+click more edges.")
                return
        var chains := PdGeo.edge_chains(sel_edges)
        var loops: Array = []
        var open: Array = []
        for c in chains:
                if (c as Dictionary)["closed"]:
                        loops.append((c as Dictionary)["verts"])
                else:
                        open.append(c)
        # --- one closed loop: cap it
        if loops.size() == 1 and open.is_empty() and chains.size() == 1:
                var loop: PackedInt32Array = loops[0]
                if loop.size() < 3:
                        warn("The selected edges form a loop that is too small to fill")
                        return
                _orient_face_outward(o, loop)
                var before := snapshot()
                o.faces.append(loop)
                o.note_geo_edit()
                commit("Fill face", before)
                say("Filled 1 face (%d edges)" % loop.size())
                return
        # --- exactly two disjoint edges: one bridging quad
        if sel_edges.size() == 2 and chains.size() == 2 and open.size() == 2:
                var ea: Vector2i = sel_edges[0]
                var eb: Vector2i = sel_edges[1]
                if _edges_share_vert(o, ea, eb):
                        warn("The two edges share a vertex - select 3 vertices (Vertex mode) to fill that corner instead")
                        return
                # orientation: agree with the surrounding faces' normals
                var ref_n := _edge_ref_normal(o, [ea, eb])
                var quad := _bridge_quad(o, ea, eb, ref_n)
                if quad.is_empty():
                        warn("Those two edges cannot be bridged into a face")
                        return
                _orient_face_outward(o, quad)
                var before := snapshot()
                o.faces.append(quad)
                o.note_geo_edit()
                commit("Fill face", before)
                say("Bridged the 2 edges with 1 quad face")
                return
        # --- two closed loops of equal length: bridge with a wall of quads
        if loops.size() == 2 and open.is_empty():
                var la: PackedInt32Array = loops[0]
                var lb: PackedInt32Array = loops[1]
                if la.size() != lb.size():
                        warn("Bridging needs two edge loops with the SAME number of edges (%d vs %d). Select matching loops."
                                % [la.size(), lb.size()])
                        return
                if la.size() < 3:
                        warn("Edge loops need at least 3 edges to bridge")
                        return
                var quads := PdGeo.bridge_loops(la, lb, o.verts)
                if quads.is_empty():
                        warn("Those edge loops cannot be bridged")
                        return
                # wall orientation: neighbour normals when they agree,
                # otherwise each wall points away from the object's center
                var ref_n := _edge_ref_normal(o, sel_edges)
                if ref_n.length() > 0.001:
                        var q0: PackedInt32Array = quads[0]
                        var pts_q := PackedVector3Array()
                        for v in q0:
                                pts_q.append(o.wvert(v))
                        var nq := PdGeo.face_normal(pts_q)
                        if nq != Vector3.ZERO and nq.dot(ref_n) < 0.0:
                                for qi in quads.size():
                                        var q: PackedInt32Array = quads[qi]
                                        q.reverse()
                                        quads[qi] = q
                else:
                        for qi in quads.size():
                                _orient_face_outward(o, quads[qi])
                var before := snapshot()
                for quad in quads:
                        o.faces.append(quad)
                o.note_geo_edit()
                commit("Bridge edge loops", before)
                say("Bridged the loops with %d quad faces" % quads.size())
                return
        # --- anything else: explain what is missing
        if open.size() == 1 and chains.size() == 1:
                warn("The selected edges form an OPEN chain - close the loop, or select a second chain of edges to bridge to")
                return
        if loops.size() > 2:
                warn("Too many loops selected (%d). Select exactly two edge loops to bridge, or one to fill." % loops.size())
                return
        warn("Fill Face works on one closed edge loop (fills it), two separate edges (bridges them), or two closed edge loops (bridges the walls)")


## Flip a candidate face loop in place so its normal points AWAY from
## the object's center - the outward heuristic for hole caps and bridge
## walls (used when the surrounding faces' normals cancel out).
func _orient_face_outward(o: PdPolyObj, quad: PackedInt32Array) -> void:
        var pts := PackedVector3Array()
        for v in quad:
                pts.append(o.wvert(v))
        var n := PdGeo.face_normal(pts)
        if n == Vector3.ZERO:
                return
        var outward := PdGeo.face_center(pts) - o.center_w()
        if outward.length() > 0.001 and n.dot(outward) < 0.0:
                quad.reverse()


func _edges_share_vert(o: PdPolyObj, a: Vector2i, b: Vector2i) -> bool:
        for va in [a.x, a.y]:
                for vb in [b.x, b.y]:
                        if va == vb:
                                return true
        return false


## Average normal of the faces touching the given edges (orientation
## reference for new fill faces). Empty when nothing usable surrounds them.
func _edge_ref_normal(o: PdPolyObj, edges: Array) -> Vector3:
        var n := Vector3.ZERO
        var fis := {}
        for e in edges:
                var ea: int = (e as Vector2i).x
                var eb: int = (e as Vector2i).y
                for fi in o.nfaces():
                        if fis.has(fi):
                                continue
                        var loop := o.face_loop(fi)
                        for k in loop.size():
                                if PdPolyObj.edge_key(loop[k],
                                                loop[(k + 1) % loop.size()]) \
                                                == PdPolyObj.edge_key(ea, eb):
                                        fis[fi] = true
                                        n += o.face_normal_w(fi)
                                        break
        return n


## One quad face bridging two edges. Both corner pairings are tried and
## the one whose normal best agrees with `ref_n` wins (no reference: the
## shorter pairing wins - the non-twisted one).
func _bridge_quad(o: PdPolyObj, ea: Vector2i, eb: Vector2i,
                ref_n: Vector3) -> PackedInt32Array:
        # four DISTINCT corners required - shared or duplicate verts
        # would make a zero-area loop
        var uniq := {}
        for v in [ea.x, ea.y, eb.x, eb.y]:
                uniq[v] = true
        if uniq.size() < 4:
                return PackedInt32Array()
        var cands := [
                PackedInt32Array([ea.x, ea.y, eb.x, eb.y]),
                PackedInt32Array([ea.x, ea.y, eb.y, eb.x]),
        ]
        var best := PackedInt32Array()
        var best_score := -INF
        for q in cands:
                var pts := PackedVector3Array()
                for v in q:
                        pts.append(o.wvert(v))
                var n := PdGeo.face_normal(pts)
                if n == Vector3.ZERO:
                        continue
                var score := n.dot(ref_n) if ref_n.length() > 0.001 \
                        else 0.0
                if score > best_score:
                        best_score = score
                        best = q
        return best


## Detach the selected faces' UV islands into free atlas space so they can
## be moved individually without touching other faces' texture.
func uv_detach_selected(oi: int) -> void:
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty():
                _blocked("faces", "Select faces to detach first.")
                return
        var before := snapshot()
        var moved := o.detach_faces(PackedInt32Array(sel_faces))
        if moved == 0:
                warn("No free atlas space to detach into")
                return
        commit("Detach UV islands", before)
        uv_rot_total = 0.0
        _uv_rot_sig = ""
        say("Detached %d island(s) - they now move individually" % moved)


## Rotate the selected faces' UVs by 90 degrees around the shared center
## of the selection's sampling polygons. dir = 1 is CLOCKWISE on screen
## (the canvas Y axis points down), -1 counter-clockwise. One face spins
## about its own center; a multi-face selection rotates as one rigid
## group, so the faces of an island stay glued together. With UV snapping
## on the rotated corners land exactly on the texel grid (Ctrl keeps
## sub-texel precision, exactly like drags). Undoable.
func rotate_uv_selected(oi: int, dir := 1) -> void:
        if not uv_gesture_begin(oi):
                _blocked("faces", "Select faces to rotate first.")
                return
        apply_uv_rotation(90.0 * float(dir))
        var n := sel_faces.size()
        uv_gesture_end("Rotate UVs")
        uv_rot_total = wrapf(uv_rot_total + 90.0 * float(dir), 0.0, 360.0)
        say("Rotated %d face(s) %s" % [n,
                "clockwise" if dir > 0 else "counter-clockwise"])


# ------------------------------------------------ UV transform gestures ---
# Live rotate/scale of the selected faces' UVs (the angle/scale sliders and
# the canvas scale drag). A gesture freezes the selection, its corners and
# the pivot ONCE; every change applies a delta around that frozen pivot
# with light UV writes (no undo entry, no heavy invalidation), and the
# whole gesture commits as ONE undo step at the end.
var _uv_gesture := {}


## Start a rotate/scale gesture over the current face selection. Returns
## false (and says so) when there is nothing to transform. The rotation
## chain (uv_rot_total) is bound to the face selection: selecting a
## different set of faces starts a new chain at 0.
func uv_gesture_begin(oi: int) -> bool:
        var o := obj(oi)
        if o == null or not obj_editable(oi) or sel_faces.is_empty():
                return false
        var sig := str(sel_faces)
        if sig != _uv_rot_sig:
                _uv_rot_sig = sig
                uv_rot_total = 0.0
        var corners := []
        var pos := {}
        var lo := Vector2.INF
        var hi := -Vector2.INF
        for fi in sel_faces:
                if fi < 0 or fi >= o.nfaces():
                        continue
                var loop := o.face_loop(fi)
                for k in loop.size():
                        var c := Vector2i(fi, k)
                        corners.append(c)
                        var p := o.corner_texel(fi, k)
                        pos[c] = p
                        lo = lo.min(p)
                        hi = hi.max(p)
        if corners.is_empty():
                return false
        begin_gesture()
        _uv_gesture = {
                "oi": oi,
                "corners": corners,
                "pos": pos,
                "ctr": (lo + hi) * 0.5,
                "before": snapshot(),
                "base": uv_rot_total,
                "rot": 0.0,
                "scl": 1.0,
        }
        return true


## The frozen pivot of the active gesture (Vector2.INF when none).
func uv_gesture_center() -> Vector2:
        return _uv_gesture.get("ctr", Vector2.INF)


func uv_gesture_active() -> bool:
        return not _uv_gesture.is_empty()


## Rotate the gesture selection to the ABSOLUTE angle `target_deg`
## (0..360) measured from the orientation the selection had when the
## rotation chain started: 0 is the default position of the face, 360 one
## full turn. The slider and the typed value both land here. Opens a
## gesture if none is active (typed values), keeps the live one otherwise.
func apply_uv_rotation_abs(target_deg: float) -> void:
        var t := clampf(target_deg, 0.0, 360.0)
        if not uv_gesture_active():
                if not uv_gesture_begin(active_obj):
                        return
        var base: float = _uv_gesture.get("base", 0.0)
        var cur: float = _uv_gesture.get("rot", 0.0)
        apply_uv_rotation(t - (base + cur))
        uv_rot_total = t


## Rotate the gesture selection by `delta_deg` degrees clockwise on screen
## around the frozen center. The angle ACCUMULATES inside the gesture and
## every step re-derives the corners from the FROZEN positions - so a 37°
## step followed by a 323° step lands exactly back on the start (360°),
## and rounding can never drift. The rotation is RIGID: intermediate angles
## keep sub-texel positions (per-step texel rounding made the face jump
## and distort - the "rotation happens rapidly" report). With UV snapping
## on, corners land exactly on the texel grid when the total angle is a
## multiple of 90 - the pixel-perfect rest positions. Live preview - no
## undo entry until the gesture ends.
func apply_uv_rotation(delta_deg: float) -> void:
        if _uv_gesture.is_empty() or absf(delta_deg) < 0.0001:
                return
        var o := obj(_uv_gesture["oi"])
        if o == null:
                return
        _uv_gesture["rot"] = _uv_gesture.get("rot", 0.0) + delta_deg
        var rad := deg_to_rad(_uv_gesture["rot"])
        var ctr: Vector2 = _uv_gesture["ctr"]
        var pos: Dictionary = _uv_gesture["pos"]
        var free_drag := Input.is_key_pressed(KEY_CTRL)
        var total: float = (_uv_gesture.get("base", 0.0) as float) \
                        + (_uv_gesture["rot"] as float)
        var snap_now := false
        if uv_snap and not free_drag:
                var m := fposmod(total, 90.0)
                snap_now = m < 0.01 or m > 89.99
        for c in _uv_gesture["corners"]:
                var fi: int = (c as Vector2i).x
                var k: int = (c as Vector2i).y
                var np: Vector2 = ctr + ((pos[c] as Vector2) - ctr).rotated(rad)
                if snap_now:
                        np = np.round()
                o.set_uv_offset_light(fi, k, np - (o.base_texel(fi, k) as Vector2))
        notify_doc()


## Scale the gesture selection by `factor` (uniform - the aspect ratio is
## preserved by construction) around the frozen center. Factors MULTIPLY
## inside the gesture and every step re-derives the corners from the
## FROZEN positions, so a x2 followed by a x1.5 is exactly x3. Live
## preview.
func apply_uv_scale(factor: float) -> void:
        if _uv_gesture.is_empty() or factor <= 0.0 \
                        or is_equal_approx(factor, 1.0):
                return
        var o := obj(_uv_gesture["oi"])
        if o == null:
                return
        _uv_gesture["scl"] = _uv_gesture.get("scl", 1.0) * factor
        var scl: float = clampf(_uv_gesture["scl"], 0.001, 1000.0)
        var ctr: Vector2 = _uv_gesture["ctr"]
        var pos: Dictionary = _uv_gesture["pos"]
        var free_drag := Input.is_key_pressed(KEY_CTRL)
        for c in _uv_gesture["corners"]:
                var fi: int = (c as Vector2i).x
                var k: int = (c as Vector2i).y
                var np: Vector2 = ctr + ((pos[c] as Vector2) - ctr) * scl
                if uv_snap and not free_drag:
                        np = np.round()
                o.set_uv_offset_light(fi, k, np - (o.base_texel(fi, k) as Vector2))
        notify_doc()


## Commit the whole gesture as ONE undo step and release the frozen state.
func uv_gesture_end(label: String) -> void:
        if _uv_gesture.is_empty():
                return
        var before: Array = _uv_gesture.get("before", [])
        _uv_gesture = {}
        if not before.is_empty():
                commit_tex(label, before)
        end_gesture()


## Bake a pasted image (sticker) into the active object's texture.
## `before` was captured by the canvas when the sticker was picked up.
func tex_place_image(img: Image, pos: Vector2, before: Array) -> void:
        var o := active()
        if o == null or not obj_editable(active_obj):
                return
        if not o.bake_image(img, pos):
                return
        commit_tex("Place image", before)


## Bake a TILED image: the sticker repeats at its current scale until the
## whole canvas is full, anchored on the phase the user positioned.
## One undoable commit.
func tex_place_image_tiled(img: Image, pos: Vector2, before: Array) -> void:
        var o := active()
        if o == null or not obj_editable(active_obj):
                return
        if not o.bake_image_tiled(img, pos):
                return
        commit_tex("Place tiled image", before)


# ------------------------------------------------------------ settings ---
const DRAW_KINDS := ["Freehand", "Points", "Rectangle", "Circle", "Triangle",
        "Pentagon", "Hexagon", "Star", "Torus"]
const PAINT_TOOLS := ["Brush", "Fill", "Fill Object", "Pixel",
        "Eraser", "Picker", "Replace"]


func set_draw_kind(k: String) -> void:
        draw_kind = k
        draw_free = k == "Freehand"
        settings_changed.emit()


func set_ring_hole(v: float) -> void:
        ring_hole = clampf(v, 0.1, 0.9)
        settings_changed.emit()


func set_paint_tool(t: String) -> void:
        paint_tool = t
        settings_changed.emit()


func set_pixel_size(v: float) -> void:
        pixel_size = clampf(v, 0.05, 8.0)
        settings_changed.emit()


func set_pixel_px(v: float) -> void:
        pixel_px = int(clampf(roundf(v), 1, 64))
        settings_changed.emit()


## Smooth / Pixel filter mode: switches texture sampling between linear
## (smooth) and nearest (pixel-crisp) on the 3D model AND in the texture
## editor. Also swaps the default tool so the mode's brush is at hand.
func set_tex_filter(v: int) -> void:
        v = clampi(v, 0, 1)
        if tex_filter == v:
                return
        tex_filter = v
        if v == 1 and paint_tool == "Brush":
                set_paint_tool("Pixel")
        elif v == 0 and paint_tool == "Pixel":
                set_paint_tool("Brush")
        settings_changed.emit()
        doc_changed.emit()      # 3D materials must rebuild
        say("Texture filter: %s" % ("PIXEL - crisp texels on the model and canvas"
                if v == 1 else "SMOOTH - filtered texture, soft look"))


func set_gizmo_kind(v: int) -> void:
        gizmo_kind = clampi(v, 0, 2)
        settings_changed.emit()


## Change the active object's atlas resolution (64..1024), undoable.
func set_atlas_size_px(n: int) -> void:
        var o := active()
        if o == null:
                _blocked("object", "Select a shape first, then change the resolution.")
                return
        var before := snapshot()
        var old := o.atlas_size()
        o.set_atlas_size(n)
        if o.atlas_size() == old:
                return
        commit("Texture resolution %d" % o.atlas_size(), before)
        say("Texture resolution: %d x %d" % [o.atlas_size(), o.atlas_size()])
        doc_changed.emit()


## FILL UV SPACE switch (the toolbar gear / Texture panel toggle). Turning it
## ON also re-fits the shapes that already exist, so the effect is visible
## at once - one undo step. Turning it off only stops future layouts from
## filling the page; existing layouts are left as they are.
func set_fill_uv_space(on: bool) -> void:
        PdSettings.set_fill_uv_space(on)
        if on:
                fit_uv_space(true)
        doc_changed.emit()


## Re-fit the UV layout to the texture page - the active shape, or every
## editable shape with `all_objects`. The texel density only ever goes UP
## (uniformly on every face, so texels stay square) and the paint follows;
## see PdPolyObj.fit_uv_to_page. One undo step. Returns how many shapes
## changed.
func fit_uv_space(all_objects := false) -> int:
        var targets: Array = []
        if all_objects:
                for i in objects.size():
                        if obj_editable(i):
                                targets.append(i)
        elif obj_editable(active_obj):
                targets.append(active_obj)
        if targets.is_empty():
                _blocked("object", "Select a shape first, then fit its UVs.")
                return 0
        var before := snapshot()
        var changed := 0
        for i in targets:
                if (objects[i] as PdPolyObj).fit_uv_to_page():
                        changed += 1
        if changed == 0:
                say("UV layout already fills the texture page")
                return 0
        commit("Fit UVs to page", before)
        say("Fitted %d shape(s) to the texture page" % changed)
        doc_changed.emit()
        return changed


## The undo-step name of an AO bake (the AO dialog recognises its own bake
## on top of the stack by it, so "Re-bake" can replace it).
const AO_LABEL := "Bake ambient occlusion"

## The AO dialog's settings, kept for the whole session (not saved).
var ao_params: PdAO.Params = null


func get_ao_params() -> PdAO.Params:
        if ao_params == null:
                ao_params = PdAO.Params.new()
                ao_params.radius = PdAO.suggest_radius(self)
        return ao_params


## True while the newest undo step is an AO bake (so a re-bake can replace it).
func last_action_is_ao_bake() -> bool:
        return undo.has_undo() and undo.get_current_action_name() == AO_LABEL


## Bake ambient occlusion into the whole scene as ONE undo step. Every
## visible shape occludes, every editable shape receives (see PdAO). `host`
## keeps the editor responsive while it works; `job` reports progress and
## can cancel - a cancelled bake leaves the scene exactly as it was.
## Returns the bake statistics.
func bake_ambient_occlusion(p: PdAO.Params, host: Node = null,
                job: PdAO.Job = null) -> Dictionary:
        var before := snapshot()
        var stats: Dictionary = await PdAO.bake(self, p, host, job)
        if stats.get("cancelled", false):
                restore_snapshot(before)
                doc_changed.emit()
                say("Ambient occlusion bake cancelled - nothing changed")
                return stats
        if int(stats.get("objects", 0)) == 0:
                if int(stats.get("occluders", 0)) == 0:
                        warn("Nothing to bake: the scene has no visible geometry.")
                else:
                        warn("Nothing to bake onto: no editable shape matches (unlock or select a shape).")
                return stats
        commit(AO_LABEL, before)
        say("Baked ambient occlusion onto %d shape(s) in %.1f s" % [
                int(stats["objects"]), float(stats["ms"]) / 1000.0])
        doc_changed.emit()
        return stats


## Apply the scale gizmo: scale the current selection by `factor` around
## the FROZEN press-time selection center (`frozen_center`; the live
## center is only a fallback). Recomputing the center from the already-
## snapped vertices each step fed the snap back into itself and made the
## drag jitter violently. axis 0/1/2 = world X/Y/Z single-axis scale,
## axis -1 = uniform. Object mode scales `scale3`; element modes scale
## the affected verts around the center. Returns true when applied.
func apply_scale_gizmo(axis: int, factor: float, origs: Dictionary,
                frozen_center: Variant = null) -> bool:
        if origs.is_empty():
                return false
        factor = maxf(0.001, factor)
        var c: Vector3 = frozen_center if frozen_center != null \
                else sel_center_w()
        if c == Vector3.INF:
                return false
        if mode == Mode.OBJECT:
                for oi in origs:
                        var o := obj(oi)
                        if o == null:
                                continue
                        var s0: Vector3 = origs[oi]
                        var s := Vector3(s0.x, s0.y, s0.z)
                        if axis < 0:
                                s *= factor
                        else:
                                s[axis] = s0[axis] * factor
                        o.scale3 = Vector3(
                                maxf(0.001, s.x), maxf(0.001, s.y), maxf(0.001, s.z))
                        # (world-space caches follow the transform values by themselves)
        else:
                for oi in origs:
                        var o := obj(oi)
                        if o == null:
                                continue
                        var ids: PackedInt32Array = origs[oi]["verts"]
                        var pos: PackedVector3Array = origs[oi]["pos"]
                        for k in ids.size():
                                var w := pos[k]
                                if axis < 0:
                                        w = c + (w - c) * factor
                                else:
                                        w[axis] = c[axis] \
                                                + (w[axis] - c[axis]) * factor
                                if snap_enabled:
                                        w = snap_v3(w)
                                o.set_wvert(ids[k], w)
        doc_changed.emit()
        return true


## Apply the rotate gizmo: rotate the current selection by `angle` radians
## around `axis_vec` (world-space, need not be a plain X/Y/Z unit vector -
## the 2D views pass their own view-normal axis), pivoting on the FROZEN
## press-time selection center exactly like apply_scale_gizmo. Unlike
## scale, this always rotates actual vertex POSITIONS (the panel's
## Rotation row uses the per-object rotation_deg property instead), so
## Object mode rotates every vertex of the selected object(s) as a rigid
## group around the shared center; element modes rotate just the affected
## verts. `origs` is always the uniform {oi -> {"verts": ids, "pos":
## world_positions}} shape (see _capture_rotate_origs in the views) -
## there is no separate object-mode dict the way scale needs one, since
## both cases already reduce to "rotate these world points". Returns true
## when applied.
func apply_rotate_gizmo(axis_vec: Vector3, angle: float, origs: Dictionary,
                frozen_center: Variant = null) -> bool:
        if origs.is_empty() or axis_vec.length_squared() < 0.0001:
                return false
        var c: Vector3 = frozen_center if frozen_center != null \
                else sel_center_w()
        if c == Vector3.INF:
                return false
        var rot := Basis(axis_vec.normalized(), angle)
        for oi in origs:
                var o := obj(oi)
                if o == null:
                        continue
                var ids: PackedInt32Array = origs[oi]["verts"]
                var pos: PackedVector3Array = origs[oi]["pos"]
                for k in ids.size():
                        o.set_wvert(ids[k], c + rot * (pos[k] - c))
        doc_changed.emit()
        return true


func set_replace_tolerance(v: float) -> void:
        replace_tolerance = clampf(v, 0.0, 1.0)
        settings_changed.emit()


func set_brush_size(v: float) -> void:
        brush_size = clampf(v, 0.05, 4.0)
        settings_changed.emit()


func set_brush_opacity(v: float) -> void:
        brush_opacity = clampf(v, 0.02, 1.0)
        settings_changed.emit()


func set_brush_smooth(v: float) -> void:
        brush_smooth = clampf(v, 0.0, 1.0)
        settings_changed.emit()


func set_face_lock(v: bool) -> void:
        face_lock = v
        settings_changed.emit()
        say("Face lock %s" % ("ON - paint stays inside the face the stroke started on"
                if v else "OFF - paint flows across faces as usual"))


## A paint stroke begins on object oi / face fi (fi = -1 when the press
## landed on an edge or empty space: no lock applies to that stroke).
func paint_stroke_begin(oi: int, fi: int) -> void:
        paint_stroke_obj = oi
        paint_stroke_face = fi
        if face_lock and fi >= 0:
                say("Face lock: this stroke stays inside the clicked face")


func paint_stroke_end() -> void:
        paint_stroke_obj = -1
        paint_stroke_face = -1


## The face the current stroke is locked to for object oi (-1 = none).
func stroke_lock_face(oi: int) -> int:
        if face_lock and oi == paint_stroke_obj:
                return paint_stroke_face
        return -1


func set_grid_size(v: float) -> void:
        grid_size = clampf(v, 0.05, 16.0)
        settings_changed.emit()


func set_snap(v: bool) -> void:
        snap_enabled = v
        settings_changed.emit()


func set_grid_visible(v: bool) -> void:
        grid_visible = v
        settings_changed.emit()


func set_gizmo(v: bool) -> void:
        gizmo_on = v
        settings_changed.emit()


func set_both_sides(v: bool) -> void:
        both_sides = v
        settings_changed.emit()
        doc_changed.emit()


## Show the checkerboard placeholder under unpainted texels in the
## viewports. OFF = unpainted areas are genuinely see-through in every
## view (and preview the transparent export). Pure display state - the
## page data never changes.
func set_show_checker(v: bool) -> void:
        if show_checker == v:
                return
        show_checker = v
        settings_changed.emit()
        doc_changed.emit()      # 3D materials must rebuild
        say("Checkerboard: %s" % ("visible in the viewports" if v
                else "HIDDEN - unpainted areas are transparent"))


## Bake the checkerboard into every exported texture (mesh .tres/.tscn,
## add-to-scene, OBJ PNGs) even when it is hidden in the editor, so the
## exported texture is NOT transparent where nothing was painted. OFF
## keeps the raw page: unpainted texels export fully transparent.
func set_export_checker(v: bool) -> void:
        if export_checker == v:
                return
        export_checker = v
        settings_changed.emit()
        say("Export checkerboard: %s" % ("BAKED into exported textures" if v
                else "off - unpainted areas export transparent"))


func set_view_shading(v: int) -> void:
        view_shading = clampi(v, 0, 2)
        settings_changed.emit()
        doc_changed.emit()


func set_bg(c: Color) -> void:
        bg_color = c
        settings_changed.emit()


func snap_v3(w: Vector3) -> Vector3:
        if not snap_enabled:
                return w
        return Vector3(
                snappedf(w.x, grid_size), snappedf(w.y, grid_size), snappedf(w.z, grid_size))


func touch() -> void:
        doc_changed.emit()
