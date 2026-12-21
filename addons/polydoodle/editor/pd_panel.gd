@tool
class_name PdPanel
extends VSplitContainer
## Right panel, split in the middle: HIERARCHY on top, CONTEXTUAL SETTINGS
## on the bottom. The bottom half only ever shows the extra options for the
## current mode / selection / tool - never a feature that already lives in
## the toolbar (grid, snap, gizmo, background are all hotbar-only). Each
## settings block sits in its own bordered group box. Both the panel width
## (drag the outer splitter) and the two halves (drag this splitter) are
## resizable.

var doc: PdDocument
var main: Control

var _tree: Tree
var _props: VBoxContainer
var _stats: Label
var _updating := false
var _collapsed := {}      # folder name -> collapsed in the hierarchy
var _refreshers: Array = []
var _defer_depth := 0            # >0 while a picker popup / spinner drag is live
var _pending := false
var _refresh_scheduled := false  # a deferred refresh is already queued
var _user_split := false         # user dragged the top/bottom divider
var _face_pick_before: Array = []   # snapshot captured when the FACE-mode
                                    # picker opens (lambdas capture locals
                                    # by value - this must be a member)
var _actions_pc: PanelContainer = null  # the Actions group's box
var _flash_pending := false             # a right-click asked to reveal it

const PALETTE := PdDocument.PALETTE


## Five animated rating stars at the top of the hierarchy panel. They bob
## up and down in sequence and light up white-to-yellow one after another;
## clicking anywhere on them opens the plugin's rating page.
class PdStars:
        extends Control

        const STAR_SEGS := 10
        const YELLOW := Color(1.0, 0.83, 0.15)

        var _t := 0.0

        func _init() -> void:
                custom_minimum_size = Vector2(84, 18)
                size_flags_vertical = Control.SIZE_SHRINK_CENTER
                mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
                tooltip_text = "Enjoying Polydoodle? Rate it!\nOpens the rating page in your browser"
                focus_mode = Control.FOCUS_NONE

        func _process(delta: float) -> void:
                if not is_visible_in_tree():
                        return
                _t += delta
                queue_redraw()

        func _star_poly(center: Vector2, outer: float) -> PackedVector2Array:
                var pts := PackedVector2Array()
                pts.resize(STAR_SEGS)
                for i in STAR_SEGS:
                        var a := -PI * 0.5 + TAU * i / STAR_SEGS
                        var r := outer if i % 2 == 0 else outer * 0.45
                        pts[i] = center + Vector2(cos(a), sin(a)) * r
                return pts

        func _draw() -> void:
                var step := _t * 2.4
                for i in 5:
                        # sequential phase: each star peaks a beat after the
                        # previous one, bobbing up while it brightens
                        var ph := step - i * 0.62
                        var wave := 0.5 + 0.5 * sin(ph)
                        var lift := -3.2 * wave * wave
                        var col := Color(1, 1, 1, 0.30).lerp(YELLOW, wave)
                        var c := Vector2(9 + i * 16.5, 9 + lift)
                        var poly := _star_poly(c, 7.2)
                        var cols := PackedColorArray()
                        cols.resize(poly.size())
                        cols.fill(col)
                        draw_polygon(poly, cols)

        func _gui_input(event: InputEvent) -> void:
                if event is InputEventMouseButton \
                                and event.button_index == MOUSE_BUTTON_LEFT \
                                and event.pressed:
                        accept_event()
                        OS.shell_open(PdDocs.URL_RATE)


func setup(d: PdDocument, m: Control) -> void:
        doc = d
        main = m
        _build()
        doc.doc_changed.connect(_schedule_refresh)
        doc.sel_changed.connect(_schedule_refresh)
        doc.settings_changed.connect(_schedule_refresh)


func _build() -> void:
        add_theme_constant_override("separation", 10)
        var top_box := VBoxContainer.new()
        top_box.custom_minimum_size = Vector2(0, 96)
        top_box.add_theme_constant_override("separation", 4)
        var head_row := HBoxContainer.new()
        head_row.add_theme_constant_override("separation", 6)
        var top_head := Label.new()
        top_head.text = "Hierarchy"
        top_head.add_theme_font_size_override("font_size", 12)
        top_head.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        head_row.add_child(top_head)
        head_row.add_child(PdStars.new())
        top_box.add_child(head_row)
        _tree = Tree.new()
        _tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
        _tree.columns = 4
        _tree.set_column_title(0, "Name")
        _tree.set_column_title(1, "Verts")
        _tree.set_column_title(2, "")
        _tree.set_column_title(3, "")
        _tree.set_column_titles_visible(true)
        for c in 4:
                _tree.set_column_expand(c, c == 0)
        _tree.set_column_custom_minimum_width(1, 56)   # fits the "Verts" title
        _tree.set_column_custom_minimum_width(2, 26)
        _tree.set_column_custom_minimum_width(3, 26)
        _tree.hide_root = true
        _tree.allow_reselect = true
        # multi-select: rows mirror the viewport's object multi-selection
        # and ctrl/shift-clicking rows multi-selects objects back - the
        # rebuild already lights up every row in doc.sel_objs
        _tree.select_mode = Tree.SELECT_MULTI
        _tree.add_theme_font_size_override("font_size", 12)
        _tree.item_selected.connect(_on_tree_sel)
        _tree.multi_selected.connect(func(_item: TreeItem, _col: int, _sel: bool):
                _on_tree_sel())
        _tree.button_clicked.connect(_on_tree_button)
        _tree.item_collapsed.connect(_on_folder_collapsed)
        _tree.gui_input.connect(_tree_input)
        top_box.add_child(_tree)
        _stats = Label.new()
        _stats.add_theme_font_size_override("font_size", 11)
        _stats.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))
        top_box.add_child(_stats)
        add_child(top_box)

        var bottom_scroll := ScrollContainer.new()
        bottom_scroll.custom_minimum_size = Vector2(0, 96)
        bottom_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
        bottom_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        _props = VBoxContainer.new()
        _props.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _props.add_theme_constant_override("separation", 8)
        bottom_scroll.add_child(_props)
        add_child(bottom_scroll)

        # start with the divider in the middle: hierarchy half, settings half
        resized.connect(_balance_split)
        dragged.connect(func(_off: int):
                _user_split = true
                queue_redraw())
        _balance_split.call_deferred()
        _full_refresh()


## Visible separator between the hierarchy and settings halves, styled
## like the gaps between the four viewports (dark gap + thin light line
## with a grabber in the middle) so the panel reads as part of the same
## layout family.
func _draw() -> void:
        if size.y < 60.0:
                return
        var y := _divider_y()
        draw_line(Vector2(0, y), Vector2(size.x, y), Color(1, 1, 1, 0.10), 1.0)
        var w := 44.0
        draw_line(Vector2(size.x * 0.5 - w * 0.5, y),
                Vector2(size.x * 0.5 + w * 0.5, y), Color(1, 1, 1, 0.30), 2.0)
        for i in 3:
                var dx := size.x * 0.5 + (i - 1) * 5.0
                draw_circle(Vector2(dx, y), 1.2, Color(1, 1, 1, 0.45))


func _divider_y() -> float:
        if get_child_count() > 0:
                var top := get_child(0) as Control
                if top != null and top.size.y > 0.0:
                        return top.size.y + 5.0
        return size.y * 0.5


func _notification(what: int) -> void:
        if what == NOTIFICATION_SORT_CHILDREN:
                queue_redraw.call_deferred()


func _balance_split() -> void:
        if _user_split or size.y < 240.0:
                return
        split_offset = clampf(size.y * 0.5 - 24.0, 96.0, size.y - 96.0)


var _pending_guard := false


## Rebuilding the panel while the user is interacting with one of its
## widgets would kill the widget (e.g. free a ColorPickerButton while its
## popup window is still tearing down - that hard-crashes the editor).
## Refreshes are therefore ALWAYS deferred to the next idle frame and
## coalesced; interactions raise _defer_depth so they wait even longer.
## A live viewport gesture (paint stroke, drag) ALSO holds refreshes off:
## emitting doc_changed every drag step would rebuild this whole panel per
## frame; the gesture end emits one final change and everything catches up.
func _schedule_refresh() -> void:
        if _defer_depth > 0:
                _pending = true
                return
        if doc != null and doc.gesture_depth > 0:
                _pending = true
                return
        if _refresh_scheduled:
                return
        _refresh_scheduled = true
        _run_refresh.call_deferred()


func _run_refresh() -> void:
        _refresh_scheduled = false
        if _defer_depth > 0:
                _pending = true
                return
        _full_refresh()


func _begin_interact() -> void:
        _defer_depth += 1


func _end_interact() -> void:
        _defer_depth = maxi(0, _defer_depth - 1)
        if _defer_depth == 0 and _pending:
                # extra frame of margin: popup_closed arrives while the
                # popup is still hiding; freeing its owner too early
                # crashes the editor
                _flush_pending.call_deferred()


func _flush_pending() -> void:
        if _defer_depth == 0 and _pending:
                _pending = false
                _full_refresh()


## Colour scope of the group currently being built (see PdTheme).
var _cur_scope: int = PdTheme.Scope.MODELER


func _full_refresh() -> void:
        _cur_scope = PdTheme.workspace_scope(doc)
        _updating = true
        _refreshers = []
        _actions_pc = null
        for c in _props.get_children():
                _props.remove_child(c)
                c.queue_free()
        _rebuild_tree()
        _rebuild_props()
        _updating = false
        if _flash_pending:
                _flash_pending = false
                _pulse_actions.call_deferred()
        queue_redraw()


## A right-click in a viewport opened its context menu: the SAME options
## live in this panel's Actions group - rebuild with the current enable
## states, scroll it into view and pulse it so the user sees where they
## are. The popup menu still opens as before; this is the persistent,
## always-visible twin.
func flash_actions() -> void:
        _flash_pending = true
        _schedule_refresh()


func _pulse_actions() -> void:
        if _actions_pc == null or not is_instance_valid(_actions_pc):
                return
        var sc := _props.get_parent() as ScrollContainer
        if sc != null:
                sc.scroll_vertical = int(maxf(0.0, _actions_pc.position.y
                                - 4.0))
        _actions_pc.modulate = Color(1.65, 1.65, 1.65, 1.0)
        var tw := create_tween()
        tw.tween_property(_actions_pc, "modulate",
                        Color(1, 1, 1, 1), 0.5)


# ----------------------------------------------------------- hierarchy ---
func _rebuild_tree() -> void:
        _tree.clear()
        var root := _tree.create_item()
        if root == null:
                return
        var folders := {}
        for i in doc.objects.size():
                var o: PdPolyObj = doc.objects[i]
                var parent_item: TreeItem = root
                if o.group_name != "":
                        if not folders.has(o.group_name):
                                folders[o.group_name] = _make_folder_item(root, o.group_name)
                        parent_item = folders[o.group_name]
                var item := _tree.create_item(parent_item)
                if item == null:
                        continue
                # a live boolean tool is labeled right in the hierarchy
                item.set_text(0, o.obj_name + " (boolean)"
                        if o.is_boolean_tool() else o.obj_name)
                # renaming is done by _begin_rename (double-click / F2), not
                # by the Tree's built-in cell editor: that one cannot touch
                # hidden rows and never starts on a double-click in
                # multi-select mode
                item.set_editable(0, false)
                item.set_metadata(0, i)
                item.set_text(1, str(o.nverts()))
                item.set_selectable(1, false)
                item.set_selectable(2, false)
                item.set_selectable(3, false)
                if not o.is_visible:
                        item.set_custom_color(0, Color(1, 1, 1, 0.38))
                        # hidden shapes must not join a selection - not by
                        # click, not by a shift range across two visible
                        # rows (the "hidden object gets selected" bug)
                        item.set_selectable(0, false)
                elif o.is_locked:
                        item.set_custom_color(0, Color(1, 1, 1, 0.62))
                elif o.is_boolean_tool():
                        # live boolean tool: the warm Godot-CSG-cutter tint
                        item.set_custom_color(0, Color(1.0, 0.58, 0.25))
                # visibility toggle (eye / crossed-out eye) - the texture
                # must be pre-resized to 16px: Tree.add_button() has no
                # icon-scaling theme knob of its own.
                item.add_button(2, PdIcons.get_icon_sized("eye" if o.is_visible else "eye_off", 16),
                        0, false,
                        "Visible - click to hide\n(auto-locks the object)" if o.is_visible
                                else "Hidden - click to show\n(releases the auto-lock)")
                # lock toggle (padlock)
                item.add_button(3, PdIcons.get_icon_sized("lock" if o.is_locked else "unlock", 16),
                        1, false,
                        "Locked - click to unlock" if o.is_locked
                                else "Unlocked - click to lock\n(blocks picking and editing)")
                if doc.mode == PdDocument.Mode.OBJECT and doc.sel_objs.has(i):
                        item.select(0)
                elif i == doc.active_obj and doc.mode != PdDocument.Mode.TEXTURE \
                                and doc.mode != PdDocument.Mode.DRAW:
                        item.select(0)
        for gn in folders:
                if folders[gn] != null:
                        _finish_folder(folders[gn], String(gn))
        var nv := 0
        var nf := 0
        for o in doc.objects:
                nv += o.nverts()
                nf += o.nfaces()
        _stats.text = "%d object(s)  ·  %d verts  ·  %d faces" % [
                doc.objects.size(), nv, nf]


## A folder row of the hierarchy (a group). Its metadata is a Dictionary
## {"group": name} - object rows keep their int index.
func _make_folder_item(root: TreeItem, gname: String) -> TreeItem:
        var f := _tree.create_item(root)
        if f == null:
                return null
        f.set_text(0, gname)
        f.set_metadata(0, {"group": gname})
        f.set_icon(0, PdIcons.get_icon_sized("folder", 16))
        f.set_editable(0, false)
        f.set_selectable(1, false)
        f.set_selectable(2, false)
        f.set_selectable(3, false)
        f.set_custom_color(0, PdTheme.color(PdTheme.Scope.MODELER).lerp(Color.WHITE, 0.55))
        f.collapsed = bool(_collapsed.get(gname, false))
        return f


## Totals, eye / lock state and selection for a folder row (needs its children).
func _finish_folder(f: TreeItem, gname: String) -> void:
        var mem := doc.group_members(gname)
        var nv := 0
        var any_visible := false
        var all_locked := true
        var all_sel := not mem.is_empty()
        for i in mem:
                var o := doc.obj(i)
                nv += o.nverts()
                any_visible = any_visible or o.is_visible
                all_locked = all_locked and o.is_locked
                if not (doc.mode == PdDocument.Mode.OBJECT and doc.sel_objs.has(i)):
                        all_sel = false
        f.set_text(0, "%s  (%d)" % [gname, mem.size()])
        f.set_text(1, str(nv))
        f.add_button(2, PdIcons.get_icon_sized("eye" if any_visible else "eye_off", 16), 0, false,
                "Visible - click to hide the whole group" if any_visible
                        else "Hidden - click to show the whole group")
        f.add_button(3, PdIcons.get_icon_sized("lock" if all_locked else "unlock", 16), 1, false,
                "Locked - click to unlock the whole group" if all_locked
                        else "Unlocked - click to lock the whole group")
        if all_sel:
                f.select(0)


func _on_folder_collapsed(item: TreeItem) -> void:
        if _updating or item == null:
                return
        var md = item.get_metadata(0)
        if md is Dictionary:
                _collapsed[String(md["group"])] = item.collapsed


## The doc.objects indices a hierarchy row stands for: [i] for a shape row,
## every member for a folder row.
func _item_objs(item: TreeItem) -> Array:
        var md = item.get_metadata(0)
        if md is Dictionary:
                var out := []
                for i in doc.group_members(String(md["group"])):
                        out.append(int(i))
                return out
        if md == null:
                return []
        return [int(md)]


## What a double-click / F2 on a row renames: a shape index or a folder name.
func _rename_target(item: TreeItem) -> Variant:
        var md = item.get_metadata(0)
        if md is Dictionary:
                return String(md["group"])
        return int(md)


## Defer the document call out of the Tree's own mouse-selection event:
## selecting an item emits sel_changed, and rebuilding the tree while Godot
## is still processing that selection is forbidden ("The tree cannot be
## cleared during mouse selection events" + null item crash).
## With SELECT_MULTI, ctrl/shift-clicking rows multi-selects objects (and
## the rebuild already mirrors every doc.sel_objs row back), so viewport
## multi-selections now show in the hierarchy too.
func _on_tree_sel() -> void:
        if _updating:
                return
        var idxs := []
        var it := _tree.get_next_selected(null)
        while it != null:
                for k in _item_objs(it):
                        if not idxs.has(k):
                                idxs.append(k)
                it = _tree.get_next_selected(it)
        if idxs.is_empty():
                return
        # active object = the row the user actually clicked last
        # (get_selected), unless a ctrl-click toggle-off deselected it;
        # then the last row still selected
        var active := -1
        var cur := _tree.get_selected()
        if cur != null and cur.is_selected(0):
                var ko := _item_objs(cur)
                if not ko.is_empty():
                        active = int(ko[ko.size() - 1])
        if active < 0:
                active = int(idxs[idxs.size() - 1])
        _apply_tree_sel.call_deferred(idxs, active)


func _apply_tree_sel(idxs: Array, active: int) -> void:
        if doc == null or active < 0:
                return
        # REPLACE the object selection (a plain hierarchy click must not
        # keep stale viewport multi-selections alive), then set the active
        # object LAST so gizmos/mode targets follow the clicked row.
        # Hidden shapes are skipped (select_object refuses them too).
        doc.clear_all_sel()
        for i in idxs:
                doc.select_object(int(i), true)
        doc.select_object(active, true)


## Hierarchy input:
##  * clicking the empty area below the rows releases the selection - with
##    SELECT_MULTI a tree click never deselects on its own, which made a
##    selected object feel impossible to unselect;
##  * double-clicking a NAME (or pressing F2 on the selected row) renames it.
func _tree_input(event: InputEvent) -> void:
        if doc == null or _updating:
                return
        if event is InputEventMouseButton and event.pressed \
                        and event.button_index == MOUSE_BUTTON_LEFT:
                var at := _tree.get_item_at_position(event.position)
                if at == null:
                        _tree.deselect_all()
                        doc.clear_all_sel.call_deferred()
                elif event.double_click \
                                and _tree.get_column_at_position(event.position) == 0:
                        _tree.accept_event()
                        _begin_rename.call_deferred(_rename_target(at))
        elif event is InputEventKey and event.pressed and not event.echo \
                        and event.keycode == KEY_F2:
                var cur := _tree.get_selected()
                if cur != null:
                        _tree.accept_event()
                        _begin_rename.call_deferred(_rename_target(cur))


# ---------------------------------------------------- inline rename ---
var _rename_edit: LineEdit = null
var _rename_idx := -1
var _rename_group := ""


func _tree_item_for(target: Variant) -> TreeItem:
        var root := _tree.get_root()
        if root == null:
                return null
        return _find_item(root, target)


## Depth-first search: shape rows may now sit inside folder rows.
func _find_item(parent: TreeItem, target: Variant) -> TreeItem:
        var it := parent.get_first_child()
        while it != null:
                var md = it.get_metadata(0)
                if md is Dictionary:
                        if target is String and String(md["group"]) == String(target):
                                return it
                        var sub := _find_item(it, target)
                        if sub != null:
                                return sub
                elif not (target is String) and int(md) == int(target):
                        return it
                it = it.get_next()
        return null


## Open a small text field right over the name cell. Enter / clicking away
## applies it, Escape cancels. Works for hidden and locked rows too. Panel
## refreshes are held off while it is open (see _begin_interact), otherwise
## the rebuild would free the very row it sits on.
func _begin_rename(target: Variant) -> void:
        if doc == null or _rename_edit != null:
                return
        var is_group := target is String
        var o: PdPolyObj = null if is_group else doc.obj(int(target))
        var item := _tree_item_for(target)
        if item == null or (not is_group and o == null):
                return
        _tree.scroll_to_item(item)
        var r := _tree.get_item_area_rect(item, 0)
        var le := LineEdit.new()
        le.top_level = true
        le.text = String(target) if is_group else o.obj_name
        le.max_length = PdDocument.NAME_MAX
        le.select_all_on_focus = true
        le.add_theme_font_size_override("font_size", 12)
        le.tooltip_text = "Enter: apply  -  Esc: cancel"
        # compact look so the field is exactly as tall as the row it replaces
        # (the stock LineEdit padding would cover the neighbouring rows)
        var sb := StyleBoxFlat.new()
        sb.bg_color = Color(0.09, 0.09, 0.09, 1.0)
        sb.set_corner_radius_all(3)
        sb.set_border_width_all(1)
        sb.border_color = Color(1, 1, 1, 0.35)
        sb.content_margin_left = 6
        sb.content_margin_right = 6
        sb.content_margin_top = 0
        sb.content_margin_bottom = 0
        var sbf := sb.duplicate() as StyleBoxFlat
        sbf.border_color = PdTheme.color(PdTheme.Scope.MODELER)
        le.add_theme_stylebox_override("normal", sb)
        le.add_theme_stylebox_override("read_only", sb)    # also sets the minimum height
        le.add_theme_stylebox_override("focus", sbf)
        var want := Vector2(maxf(r.size.x, 60.0), r.size.y)
        le.custom_minimum_size = want
        _tree.add_child(le)
        # size / position only AFTER the node is in the tree: before that its
        # minimum size is measured against the default theme (31px tall)
        le.size = want
        le.global_position = _tree.global_position + r.position
        _rename_edit = le
        _rename_idx = -1 if is_group else int(target)
        _rename_group = String(target) if is_group else ""
        _begin_interact()
        le.text_submitted.connect(func(_t: String): _close_rename(true))
        le.focus_exited.connect(func(): _close_rename(true))
        le.gui_input.connect(func(ev: InputEvent):
                if ev is InputEventKey and ev.pressed and ev.keycode == KEY_ESCAPE:
                        le.accept_event()
                        _close_rename(false))
        le.grab_focus()
        le.select_all()


func _close_rename(apply: bool) -> void:
        if _rename_edit == null:
                return
        var le := _rename_edit
        var idx := _rename_idx
        var gname := _rename_group
        var t := le.text
        _rename_edit = null
        _rename_idx = -1
        _rename_group = ""
        le.queue_free()
        if apply:
                if gname != "":
                        doc.rename_group(gname, t)
                else:
                        doc.rename_object(idx, t)
        _end_interact()


## Eye / padlock clicks in the hierarchy. Deferred like the selection so
## the rebuild never happens inside the Tree's own input event.
func _on_tree_button(item: TreeItem, _col: int, id: int, _mb: int) -> void:
        if _updating or item == null:
                return
        var md = item.get_metadata(0)
        if md is Dictionary:
                if id == 0:
                        _toggle_group_visible.call_deferred(String(md["group"]))
                else:
                        _toggle_group_locked.call_deferred(String(md["group"]))
                return
        var i: int = md
        if id == 0:
                _toggle_visible.call_deferred(i)
        else:
                _toggle_locked.call_deferred(i)


func _toggle_group_visible(gname: String) -> void:
        var any_visible := false
        for i in doc.group_members(gname):
                if doc.obj(i).is_visible:
                        any_visible = true
        doc.set_group_visible(gname, not any_visible)


func _toggle_group_locked(gname: String) -> void:
        var all_locked := true
        for i in doc.group_members(gname):
                if not doc.obj(i).is_locked:
                        all_locked = false
        doc.set_group_locked(gname, not all_locked)


func _toggle_visible(i: int) -> void:
        var o := doc.obj(i)
        if o != null:
                doc.set_object_visible(i, not o.is_visible)


func _toggle_locked(i: int) -> void:
        var o := doc.obj(i)
        if o != null:
                doc.set_object_locked(i, not o.is_locked)




# ------------------------------------------------------- group widgets ---
## A CARVED group box: solid color darker than the panel, NO outline, and
## a darker inner bottom edge so the block reads as recessed into the
## panel (pressed-in 3D) - the inverse of the toolbar buttons' raised look.
func _group(title: String) -> VBoxContainer:
        # every group is drawn in the colour of the group it belongs to
        # (modeler blue / texture green / UV purple - see PdTheme); the
        # buttons built after this call pick the same colour up in _style()
        _cur_scope = PdTheme.panel_scope(doc, title)
        var accent := PdTheme.color(_cur_scope)
        var pc := PanelContainer.new()
        var sb := StyleBoxFlat.new()
        sb.bg_color = Color(accent.r * 0.20, accent.g * 0.20, accent.b * 0.20, 0.30)
        sb.border_width_bottom = 2
        sb.border_color = Color(0, 0, 0, 0.52)
        sb.set_corner_radius_all(4)
        sb.content_margin_left = 9
        sb.content_margin_right = 9
        sb.content_margin_top = 7
        sb.content_margin_bottom = 9
        pc.add_theme_stylebox_override("panel", sb)
        pc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        var v := VBoxContainer.new()
        v.add_theme_constant_override("separation", 5)
        pc.add_child(v)
        var t := Label.new()
        t.text = title
        t.add_theme_font_size_override("font_size", 11)
        t.add_theme_color_override("font_color", Color(accent.r, accent.g, accent.b, 0.95))
        v.add_child(t)
        _props.add_child(pc)
        return v


func _row(parent: Control) -> HBoxContainer:
        var r := HBoxContainer.new()
        r.add_theme_constant_override("separation", 6)
        parent.add_child(r)
        return r


func _label(parent: Control, text: String) -> Label:
        var l := Label.new()
        l.text = text
        l.add_theme_font_size_override("font_size", 12)
        l.custom_minimum_size = Vector2(56, 0)
        parent.add_child(l)
        return l


func _spinner(v: float, tip := "") -> SpinBox:
        var s := SpinBox.new()
        s.min_value = -100000.0
        s.max_value = 100000.0
        s.step = 0.01
        s.allow_greater = true
        s.allow_lesser = true
        s.value = v
        s.custom_minimum_size = Vector2(58, 0)
        s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        s.add_theme_font_size_override("font_size", 12)
        if tip != "":
                s.tooltip_text = tip
        # Don't rebuild the panel mid-drag (that would kill the drag).
        # SpinBox has no drag signals in 4.x; while the user drags or
        # types, its internal LineEdit holds focus, so defer until the
        # focus goes away.
        var le := s.get_line_edit()
        # the LineEdit's intrinsic 4-char minimum (~71 px) would force
        # every vec_row to ~350 px and shove the panel off-screen; the
        # SpinBox itself already reserves the right width
        le.add_theme_constant_override("minimum_character_width", 0)
        le.focus_entered.connect(_begin_interact)
        le.focus_exited.connect(_end_interact)
        return s


## Slider + numeric spinner bound to one setting: drag for feel, type for
## precision. Both stay in sync and route through the same setter.
func _slider_spin(parent: Control, label: String, getter: Callable,
                setter: Callable, mn: float, mx: float, st: float, tip: String) -> void:
        var r := _row(parent)
        _label(r, label)
        var sl := HSlider.new()
        sl.min_value = mn
        sl.max_value = mx
        sl.step = st
        sl.value = getter.call()
        sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
        sl.custom_minimum_size = Vector2(56, 16)
        sl.tooltip_text = tip
        # Slider drags need the same protection the SpinBox's LineEdit focus
        # already gives its own drags: value_changed fires on EVERY frame of
        # the drag, notify_doc() schedules a panel rebuild, and a rebuild
        # would destroy the slider under the pressed mouse - the drag dies
        # after one step ("sliders are clickable but not slidable"). Godot
        # 4.7.1 arities (probed): Slider.drag_started() emits 0 args,
        # Slider.drag_ended(value_changed: bool) emits 1 - the callbacks
        # must match or Godot errors on every press.
        sl.drag_started.connect(_begin_interact)
        sl.drag_ended.connect(func(_value_changed: bool): _end_interact())
        var sp := _spinner(getter.call(), tip)
        sp.min_value = mn
        sp.max_value = mx
        sp.step = st
        sp.allow_greater = false
        sp.allow_lesser = false
        sp.custom_minimum_size = Vector2(62, 0)
        # Spinner drags need the same protection: a left press over the
        # SpinBox starts a horizontal value drag whose value_changed storm
        # would otherwise schedule the killing rebuild mid-gesture.
        sp.gui_input.connect(func(ev: InputEvent):
                if ev is InputEventMouseButton \
                                and ev.button_index == MOUSE_BUTTON_LEFT:
                        if ev.pressed:
                                _begin_interact()
                        else:
                                _end_interact())
        sl.value_changed.connect(func(v: float):
                if _updating:
                        return
                _updating = true
                sp.value = v
                _updating = false
                setter.call(v)
                doc.notify_doc())
        sp.value_changed.connect(func(v: float):
                if _updating:
                        return
                _updating = true
                sl.value = v
                _updating = false
                setter.call(v)
                doc.notify_doc())
        r.add_child(sl)
        r.add_child(sp)
        _refreshers.append(func():
                if _updating:
                        return
                _updating = true
                var v: float = getter.call()
                sl.value = v
                sp.value = v
                _updating = false)


## Color picker whose open popup survives panel refreshes.
func _color_pick(c: Color, tip: String) -> ColorPickerButton:
        var p := ColorPickerButton.new()
        p.color = c
        p.focus_mode = Control.FOCUS_NONE
        p.tooltip_text = tip
        p.pressed.connect(_begin_interact)
        p.popup_closed.connect(_end_interact)
        return p


# ---------------------------------------------------- tactile buttons ---
## Same tactile button styling as the toolbar: flat dark idle, solid
## accent pressed with a darker bottom bevel - clear on/off at a glance.
func _style(b: Button) -> void:
        var accent := PdTheme.color(_cur_scope)
        var accent_dark := PdTheme.dark(_cur_scope)
        var base := StyleBoxFlat.new()
        base.bg_color = Color(1, 1, 1, 0.04)
        base.set_corner_radius_all(4)
        base.content_margin_left = 5
        base.content_margin_right = 5
        base.content_margin_top = 3
        base.content_margin_bottom = 3
        var hover := base.duplicate()
        hover.bg_color = Color(1, 1, 1, 0.10)
        var pressed := base.duplicate()
        pressed.bg_color = accent
        pressed.border_width_bottom = 3
        pressed.border_color = accent_dark
        pressed.content_margin_top = 4
        pressed.content_margin_bottom = 2
        var hover_pressed := base.duplicate()
        hover_pressed.bg_color = accent.lightened(0.08)
        hover_pressed.border_width_bottom = 3
        hover_pressed.border_color = accent_dark
        hover_pressed.content_margin_top = 4
        hover_pressed.content_margin_bottom = 2
        b.add_theme_stylebox_override("normal", base)
        b.add_theme_stylebox_override("hover", hover)
        b.add_theme_stylebox_override("pressed", pressed)
        b.add_theme_stylebox_override("hover_pressed", hover_pressed)
        b.add_theme_color_override("icon_pressed_color", Color(1, 1, 1, 1))
        b.add_theme_color_override("icon_normal_color", Color(1, 1, 1, 0.82))
        b.add_theme_color_override("icon_hover_color", Color(1, 1, 1, 1))


func _vec_row(parent: Control, label: String,
                getter: Callable, setter: Callable) -> void:
        var r := _row(parent)
        _label(r, label)
        for i in 3:
                var cur0: Vector3 = getter.call()
                var s := _spinner([cur0.x, cur0.y, cur0.z][i], "%s %s" % [label, ["X", "Y", "Z"][i]])
                var idx := i
                s.value_changed.connect(func(v: float):
                        if _updating:
                                return
                        var cur: Vector3 = getter.call()
                        var arr := [cur.x, cur.y, cur.z]
                        arr[idx] = v
                        setter.call(Vector3(arr[0], arr[1], arr[2]))
                        _sync_spinners())
                r.add_child(s)
                _refreshers.append(func():
                        if _updating:
                                return
                        _updating = true
                        var cur: Vector3 = getter.call()
                        s.value = [cur.x, cur.y, cur.z][idx]
                        _updating = false)


func _sync_spinners() -> void:
        # one spinner changed -> update the rest of the registered ones
        _updating = true
        for f in _refreshers:
                f.call()
        _updating = false
        doc.notify_sel()
        doc.notify_doc()


func _static_row(parent: Control, label: String, value: String) -> void:
        var r := _row(parent)
        _label(r, label)
        var l := Label.new()
        l.text = value
        l.add_theme_font_size_override("font_size", 12)
        l.add_theme_color_override("font_color", Color(1, 1, 1, 0.7))
        r.add_child(l)


func _hint(parent: Control, text: String) -> void:
        var l := Label.new()
        l.text = text
        l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        l.add_theme_font_size_override("font_size", 11)
        l.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))
        l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        parent.add_child(l)


# ---------------------------------------------------------- properties ---
## Rebuild the contextual half. Anything already offered by the toolbar
## (mode buttons, tool dropdowns, snap/grid/gizmo toggles, background
## color, undo/redo, file ops) is deliberately NOT duplicated here.
func _rebuild_props() -> void:
        _actions_group()
        match doc.mode:
                PdDocument.Mode.OBJECT:
                        _props_object()
                PdDocument.Mode.VERTEX:
                        _props_vertex()
                PdDocument.Mode.EDGE:
                        _props_edge()
                PdDocument.Mode.FACE:
                        _props_face()
                PdDocument.Mode.DRAW:
                        _props_draw()
                PdDocument.Mode.TEXTURE:
                        _props_texture()

        _updating = false
        for f in _refreshers:
                f.call()
        _updating = false


## The ACTIONS group: the options the viewport right-click menu offers, for
## the current mode and selection - but DYNAMIC. Nothing is shown while
## nothing is selected (no wall of greyed-out buttons), and once something is
## selected only the options that apply to it right now appear: select two
## vertices and Merge Vertices shows up, three and Fill Face joins it.
## (A right-click still opens the popup AND scrolls/pulses this group.)
## Built from the shared PdMeshOps catalog, so a click here behaves
## exactly like the same item in the popup menu.
func _actions_group() -> void:
        var entries: Array = PdMeshOps.visible_entries(doc, "3d")
        if entries.is_empty():
                _actions_pc = null
                return
        var g := _group("Actions")
        _actions_pc = g.get_parent() as PanelContainer
        for e in entries:
                var id: int = e[0]
                if id < 0:
                        var sp := Control.new()
                        sp.custom_minimum_size = Vector2(0, 2)
                        g.add_child(sp)
                        continue
                var b := Button.new()
                b.text = str(e[1])
                b.clip_text = true
                b.tooltip_text = str(e[1])
                b.focus_mode = Control.FOCUS_NONE
                b.add_theme_font_size_override("font_size", 12)
                _style(b)
                b.pressed.connect(func():
                        if doc != null:
                                PdMeshOps.run(doc, id))
                g.add_child(b)


func _props_object() -> void:
        if doc.sel_objs.is_empty():
                var g := _group("Object")
                _hint(g, "Click a shape to select it.\nDrag empty space to box-select. Shift-click to multi-select - a dragged selection moves as one.")
                return
        var g := _group("Object")
        if doc.sel_objs.size() > 1:
                _static_row(g, "Selected", "%d objects" % doc.sel_objs.size())
        var o := doc.obj(doc.active_obj)
        if o == null:
                return
        var name_row := _row(g)
        _label(name_row, "Name")
        var ne := LineEdit.new()
        ne.text = o.obj_name
        ne.add_theme_font_size_override("font_size", 12)
        ne.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        ne.focus_entered.connect(_begin_interact)
        ne.focus_exited.connect(_end_interact)
        ne.text_submitted.connect(func(t: String):
                doc.rename_object(doc.active_obj, t)
                _sync_spinners())
        name_row.add_child(ne)
        _vec_row(g, "Position",
                func(): return doc.obj(doc.active_obj).position if doc.obj(doc.active_obj) else Vector3.ZERO,
                func(v: Vector3): doc.set_object_pos(doc.active_obj, v))
        _vec_row(g, "Scale",
                func(): return doc.obj(doc.active_obj).scale3 if doc.obj(doc.active_obj) else Vector3.ONE,
                func(v: Vector3): doc.set_object_scale(doc.active_obj, v))
        # whole-object rotation: euler degrees around the object's own
        # center (its position), saved with the object
        _vec_row(g, "Rotation",
                func(): return doc.obj(doc.active_obj).rotation_deg if doc.obj(doc.active_obj) else Vector3.ZERO,
                func(v: Vector3): doc.set_object_rotation(doc.active_obj, v))
        _hint(g, "Rotation pivots on the shape's center (its Position).")
        # mesh actions: flip the whole shape inside-out, or densify it
        var act := _row(g)
        var flip_btn := Button.new()
        flip_btn.text = "Flip Normals"
        flip_btn.icon = PdIcons.get_icon("flip")
        flip_btn.focus_mode = Control.FOCUS_NONE
        flip_btn.add_theme_font_size_override("font_size", 12)
        flip_btn.custom_minimum_size = Vector2(0, 26)
        flip_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        flip_btn.tooltip_text = "FLIP NORMALS\nReverse every face of the shape - for a closed model this\nturns it inside-out / right-side-out. Undoable."
        flip_btn.pressed.connect(func(): doc.flip_object_normals())
        _style(flip_btn)
        act.add_child(flip_btn)
        _props_object_actions(g)
        # per-object shading: flat (hard faceted edges) or smooth (averaged
        # vertex normals) - each object carries its own flag
        var shrw := _row(g)
        _label(shrw, "Shading")
        var sgrp := ButtonGroup.new()
        var sflat := Button.new()
        sflat.text = "Flat"
        sflat.toggle_mode = true
        sflat.button_group = sgrp
        sflat.focus_mode = Control.FOCUS_NONE
        sflat.add_theme_font_size_override("font_size", 12)
        sflat.custom_minimum_size = Vector2(0, 26)
        sflat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sflat.tooltip_text = "FLAT shading\nEvery face keeps its own hard normal - the classic\nlow-poly faceted look."
        sflat.pressed.connect(func(): doc.set_object_smooth(doc.active_obj, false))
        _style(sflat)
        var ssmooth := Button.new()
        ssmooth.text = "Smooth"
        ssmooth.toggle_mode = true
        ssmooth.button_group = sgrp
        ssmooth.focus_mode = Control.FOCUS_NONE
        ssmooth.add_theme_font_size_override("font_size", 12)
        ssmooth.custom_minimum_size = Vector2(0, 26)
        ssmooth.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        ssmooth.tooltip_text = "SMOOTH shading\nShared corners average their face normals - rounded,\ncontinuous shading (per object, saved with the project)."
        ssmooth.pressed.connect(func(): doc.set_object_smooth(doc.active_obj, true))
        _style(ssmooth)
        sflat.set_pressed_no_signal(not o.shade_smooth)
        ssmooth.set_pressed_no_signal(o.shade_smooth)
        shrw.add_child(sflat)
        shrw.add_child(ssmooth)
        # APPLY-BAKED BOOLEAN: when the shape is a tool, show its operation
        # and the Apply / Stop actions; when it is not, leave the menu in
        # charge
        if o.is_boolean_tool():
                var bg := _group("Boolean Tool")
                _hint(bg, "%s is a boolean cutter. Nothing is\ncut while you move it - place it, pick the\ntype below, then press Apply Boolean.\nThe boolean stays after Apply."
                        % PdBoolean.op_name(o.boolean_op))
                var orow := _row(bg)
                var bgrp := ButtonGroup.new()
                for op_def in [[PdBoolean.OP_DIFFERENCE, "Subtract"],
                                [PdBoolean.OP_UNION, "Union"],
                                [PdBoolean.OP_INTERSECTION, "Intersect"]]:
                        var b := Button.new()
                        b.text = op_def[1]
                        b.toggle_mode = true
                        b.button_group = bgrp
                        b.focus_mode = Control.FOCUS_NONE
                        b.add_theme_font_size_override("font_size", 12)
                        b.custom_minimum_size = Vector2(0, 26)
                        b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                        b.set_pressed_no_signal(o.boolean_op == op_def[0])
                        b.pressed.connect(func():
                                doc.set_boolean_op(doc.active_obj, op_def[0]))
                        _style(b)
                        orow.add_child(b)
                var arow := _row(bg)
                var apply_b := Button.new()
                apply_b.text = "Apply Boolean"
                apply_b.focus_mode = Control.FOCUS_NONE
                apply_b.add_theme_font_size_override("font_size", 12)
                apply_b.custom_minimum_size = Vector2(0, 26)
                apply_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                apply_b.tooltip_text = "APPLY BOOLEAN\nBake the operation into every overlapping\nshape right now (they keep their names, transforms\nand paint). One undoable step - the boolean\nstays, so you can move it and Apply again."
                apply_b.pressed.connect(func():
                        doc.boolean_apply_tool(doc.active_obj))
                _style(apply_b)
                arow.add_child(apply_b)
                var stop_b := Button.new()
                stop_b.text = "Stop"
                stop_b.focus_mode = Control.FOCUS_NONE
                stop_b.add_theme_font_size_override("font_size", 12)
                stop_b.custom_minimum_size = Vector2(0, 26)
                stop_b.tooltip_text = "STOP BEING BOOLEAN\nBack to a normal shape - already applied cuts\nstay baked in the shapes they cut."
                stop_b.pressed.connect(func():
                        doc.set_object_boolean(doc.active_obj, -1))
                _style(stop_b)
                arow.add_child(stop_b)
        _static_row(g, "Verts", str(o.nverts()))
        _static_row(g, "Faces", str(o.nfaces()))


## The subdivide row shared by the Object and Face panels: two buttons,
## flat (shape unchanged, denser) and smooth (Catmull-Clark rounding).
func _props_object_actions(g: VBoxContainer) -> void:
        var row := _row(g)
        var sub := Button.new()
        sub.text = "Subdivide"
        sub.focus_mode = Control.FOCUS_NONE
        sub.add_theme_font_size_override("font_size", 12)
        sub.custom_minimum_size = Vector2(0, 26)
        sub.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sub.tooltip_text = "SUBDIVIDE\nEvery face splits into a ring of quads at its edge\nmidpoints - the shape stays exactly as it is, just denser."
        sub.pressed.connect(func(): doc.subdivide_selected_objects(false))
        _style(sub)
        row.add_child(sub)
        var sm := Button.new()
        sm.text = "Subdivide Smooth"
        sm.focus_mode = Control.FOCUS_NONE
        sm.add_theme_font_size_override("font_size", 12)
        sm.custom_minimum_size = Vector2(0, 26)
        sm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sm.tooltip_text = "SUBDIVIDE SMOOTH\nEvery face splits into quads AND the surface relaxes\n(Catmull-Clark) - boxes become rounded. Undoable."
        sm.pressed.connect(func(): doc.subdivide_selected_objects(true))
        _style(sm)
        row.add_child(sm)


func _props_vertex() -> void:
        if doc.sel_verts.is_empty():
                var g := _group("Vertices")
                _hint(g, "Click a vertex to select it (Shift for more).\nDrag to move. Drag empty space to box-select.\nDel removes the selection.")
                return
        var g := _group("Vertices")
        _static_row(g, "Count", "%d vertex(es)" % doc.sel_verts.size())
        _vec_row(g, "Position",
                func(): return doc.sel_center_w(),
                func(v: Vector3): _move_sel_to(v))
        # rotation + scale chain for the selected vertices
        _vec_row(g, "Rotation",
                func(): return doc.elem_rot_total(),
                func(v: Vector3):
                        if not doc.elem_rot_apply_abs(v):
                                doc.warn(doc.why_blocked("verts"))
                        _sync_spinners())
        _vec_row(g, "Scale",
                func(): return doc.elem_scale_total(),
                func(v: Vector3):
                        if not doc.elem_scale_apply_abs(v):
                                doc.warn(doc.why_blocked("verts"))
                        _sync_spinners())
        # FILL FACE: build a new polygon face from the selected vertices.
        # Sits AFTER the transform rows - it is a mesh action, not a
        # transform, and must not split Position from Rotation/Scale.
        var fill_row := _row(g)
        var fill_btn := Button.new()
        fill_btn.text = "Fill Face"
        fill_btn.icon = PdIcons.get_icon("tool_fill")
        fill_btn.focus_mode = Control.FOCUS_NONE
        fill_btn.add_theme_font_size_override("font_size", 12)
        fill_btn.custom_minimum_size = Vector2(0, 26)
        fill_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fill_btn.tooltip_text = "FILL FACE\nCreate ONE new polygon face across the selected vertices\n(3 or more). They are ordered around their center so the\nface cannot self-cross, and it is oriented like the\nsurrounding faces. Also in the right-click menu."
        fill_btn.pressed.connect(func(): doc.fill_face_from_verts())
        _style(fill_btn)
        fill_row.add_child(fill_btn)
        _hint(g, "Editing the position moves the whole selection.\nRotation and Scale turn / stretch the selection around\nits center.")


func _props_edge() -> void:
        if doc.sel_edges.is_empty():
                var g := _group("Edges")
                _hint(g, "Click an edge to select it (Shift for more).\nDrag to move the edge. Del removes it.")
                return
        var g := _group("Edges")
        var o := doc.active()
        _static_row(g, "Count", "%d edge(s)" % doc.sel_edges.size())
        if o != null and doc.sel_edges.size() == 1:
                var e: Vector2i = doc.sel_edges[0]
                _static_row(g, "Length",
                        "%.3f" % o.wvert(e.x).distance_to(o.wvert(e.y)))
        _vec_row(g, "Position",
                func(): return doc.sel_center_w(),
                func(v: Vector3): _move_sel_to(v))
        _vec_row(g, "Rotation",
                func(): return doc.elem_rot_total(),
                func(v: Vector3):
                        if not doc.elem_rot_apply_abs(v):
                                doc.warn(doc.why_blocked("edges"))
                        _sync_spinners())
        _vec_row(g, "Scale",
                func(): return doc.elem_scale_total(),
                func(v: Vector3):
                        if not doc.elem_scale_apply_abs(v):
                                doc.warn(doc.why_blocked("edges"))
                        _sync_spinners())
        # FILL FACE: fill a closed edge loop, bridge two edges with a quad,
        # or bridge two matching edge loops with a wall of quads - after the
        # transform rows, with the other mesh actions
        var fill_row := _row(g)
        var fill_btn := Button.new()
        fill_btn.text = "Fill Face"
        fill_btn.icon = PdIcons.get_icon("tool_fill")
        fill_btn.focus_mode = Control.FOCUS_NONE
        fill_btn.add_theme_font_size_override("font_size", 12)
        fill_btn.custom_minimum_size = Vector2(0, 26)
        fill_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fill_btn.tooltip_text = "FILL FACE\nOne closed loop of edges: filled with one face.\nTwo separate edges: bridged with one quad.\nTwo matching closed loops: bridged with a wall of quads.\nAlso in the right-click menu."
        fill_btn.pressed.connect(func(): doc.fill_face_from_edges())
        _style(fill_btn)
        fill_row.add_child(fill_btn)


func _props_face() -> void:
        if doc.sel_faces.is_empty():
                var g := _group("Faces")
                _hint(g, "Click inside a face to select it (Shift for more).\nDrag to move the face. Del removes it.")
                return
        var g := _group("Faces")
        _static_row(g, "Count", "%d face(s)" % doc.sel_faces.size())
        _vec_row(g, "Position",
                func(): return doc.sel_center_w(),
                func(v: Vector3): _move_sel_to(v))
        _vec_row(g, "Rotation",
                func(): return doc.elem_rot_total(),
                func(v: Vector3):
                        if not doc.elem_rot_apply_abs(v):
                                doc.warn(doc.why_blocked("faces"))
                        _sync_spinners())
        _vec_row(g, "Scale",
                func(): return doc.elem_scale_total(),
                func(v: Vector3):
                        if not doc.elem_scale_apply_abs(v):
                                doc.warn(doc.why_blocked("faces"))
                        _sync_spinners())
        _hint(g, "Rotation and Scale turn / stretch the selection\naround its center.")
        # face actions: flip the selected faces' winding / normals, or
        # split each selected face into a ring of quads
        var act := _row(g)
        var flip_btn := Button.new()
        flip_btn.text = "Flip Faces"
        flip_btn.icon = PdIcons.get_icon("flip")
        flip_btn.focus_mode = Control.FOCUS_NONE
        flip_btn.add_theme_font_size_override("font_size", 12)
        flip_btn.custom_minimum_size = Vector2(0, 26)
        flip_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        flip_btn.tooltip_text = "FLIP FACES\nReverse the selected faces' winding - their normals\npoint the other way. Undoable."
        flip_btn.pressed.connect(func(): doc.flip_selected_faces())
        _style(flip_btn)
        act.add_child(flip_btn)
        var sub_btn := Button.new()
        sub_btn.text = "Subdivide"
        sub_btn.focus_mode = Control.FOCUS_NONE
        sub_btn.add_theme_font_size_override("font_size", 12)
        sub_btn.custom_minimum_size = Vector2(0, 26)
        sub_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sub_btn.tooltip_text = "SUBDIVIDE FACES\nSplit each selected face into a ring of quads at its\nedge midpoints (shared edges split at the same point)."
        sub_btn.pressed.connect(func(): doc.subdivide_selected_faces())
        _style(sub_btn)
        act.add_child(sub_btn)
        # color of the selected faces - editable right here
        var cur := Color(1, 1, 1, 0)
        var o := doc.active()
        if o != null:
                for fi in doc.sel_faces:
                        if fi < o.nfaces() and o.face_color(fi).a > 0.01:
                                cur = o.face_color(fi)
                                break
        var crow := _row(g)
        _label(crow, "Color")
        var pick := _color_pick(cur, "Color of the selected faces")
        pick.custom_minimum_size = Vector2(40, 24)
        # live preview while dragging, ONE undo commit when the popup
        # closes (snapshot captured at press = state before the drag).
        # NOTE: the snapshot lives on the INSTANCE - two lambdas capturing
        # the same local variable do not share rebindings in GDScript 2.
        pick.pressed.connect(func(): _face_pick_before = doc.snapshot())
        pick.color_changed.connect(func(c: Color):
                if doc.sel_faces.is_empty():
                        return
                doc.paint_faces_live(PackedInt32Array(doc.sel_faces), c))
        pick.popup_closed.connect(func():
                if _face_pick_before.is_empty():
                        return
                doc.commit("Edit face color", _face_pick_before)
                _face_pick_before = []
                _sync_spinners())
        crow.add_child(pick)
        _hint(g, "Pick a color to paint the selected face(s).")
        # Inset / Outset depth: used by the right-click menu's Inset/Outset
        # Face(s) actions (Face mode) - each selected face gets a coplanar
        # ring strip plus an inner face, with no duplicate faces.
        _slider_spin(g, "Inset",
                func(): return doc.inset_dist,
                func(v: float): doc.set_inset_dist(v),
                0.05, 4.0, 0.05,
                "INSET / OUTSET DEPTH\nDistance used by the right-click Inset Face(s) /\nOutset Face(s) actions in Face mode. The ring moves\ntoward the face center (inset) or away from it\n(outset) by this many world units.")
        _hint(g, "Right-click in a viewport for Inset / Outset.")


func _props_draw() -> void:
        var g := _group("Draw")
        match doc.draw_kind:
                "Points":
                        _hint(g, "Click to place the corners of a face. From the third point on the face is created right away and grows with every click - there is nothing to confirm. Click the FIRST point, double-click, press Enter / Esc or pick another tool to finish. Backspace or right-click removes the last point; Ctrl+Z removes the whole polygon. Orbit with the middle mouse button between clicks.")
                        for spec in [["Finish Polygon", "FINISH POLYGON (Enter)\nEnds the polygon you are drawing so the next click starts a new one.\nThe face is already a mesh - nothing is lost.", 0],
                                        ["Undo Last Point", "UNDO LAST POINT (Backspace)\nRemoves the last corner; the face updates. Below 3 points\nthe face disappears.", 1]]:
                                var pb := Button.new()
                                pb.text = spec[0]
                                pb.tooltip_text = spec[1]
                                pb.focus_mode = Control.FOCUS_NONE
                                pb.add_theme_font_size_override("font_size", 12)
                                pb.custom_minimum_size = Vector2(0, 26)
                                _style(pb)
                                var which: int = spec[2]
                                pb.pressed.connect(func():
                                        if doc == null:
                                                return
                                        if which == 0:
                                                doc.draw_finish.emit()
                                        else:
                                                doc.draw_undo_point.emit())
                                g.add_child(pb)
                "Torus":
                        _hint(g, "Drag to draw a flat ring - a circle with a hole. Shift makes it a true circle.")
                        _slider_spin(g, "Hole",
                                func(): return doc.ring_hole,
                                func(v: float): doc.set_ring_hole(v),
                                0.1, 0.9, 0.05,
                                "RING HOLE SIZE\nThe hole's radius as a fraction of the ring's outer radius:\n0.1 = a thick ring with a tiny hole, 0.9 = a thin wire.")
                "Freehand":
                        _hint(g, "Hold the button and sketch an outline; release to fill it. The stroke is smoothed to a clean polygon.")
                _:
                        _hint(g, "Drag in any viewport to sketch - pick the shape from the dropdown on the Draw button. Shift drags a square / circle.")
        _hint(g, "Snap (toolbar) snaps points to the grid inside the drawing plane - what the preview shows is exactly what is created.")


func _props_texture() -> void:
        # Paint-only controls (palette, brush sizes) belong to the PAINT
        # submode. Edit UV swaps the right panel to its own toolset - the
        # color picker and brush rows make no sense while re-mapping UVs.
        if not doc.tex_edit:
                var pal := _group("Paint color")
                var row := _row(pal)
                var pick := _color_pick(doc.paint_color, "Paint color")
                pick.custom_minimum_size = Vector2(40, 28)
                pick.size_flags_vertical = Control.SIZE_SHRINK_CENTER
                # color_changed streams continuously while the user drags
                # inside the picker popup - only mirror the live color here.
                # The Recent row is updated ONCE on popup_closed, otherwise
                # one drag would fill it with near-identical intermediates.
                pick.color_changed.connect(func(c: Color):
                        doc.paint_color = c)
                pick.popup_closed.connect(func():
                        doc.remember_color(doc.paint_color)
                        doc.settings_changed.emit())
                row.add_child(pick)
                var grid := GridContainer.new()
                grid.columns = 6
                grid.add_theme_constant_override("h_separation", 3)
                grid.add_theme_constant_override("v_separation", 3)
                row.add_child(grid)
                for c in PALETTE:
                        var b := Button.new()
                        b.custom_minimum_size = Vector2(22, 22)
                        b.focus_mode = Control.FOCUS_NONE
                        b.tooltip_text = c.to_html(false)
                        var col := c
                        b.pressed.connect(func():
                                doc.paint_color = col
                                doc.remember_color(col)
                                doc.settings_changed.emit())
                        var sb := StyleBoxFlat.new()
                        sb.bg_color = c
                        sb.set_corner_radius_all(4)
                        sb.border_width_bottom = 2
                        sb.border_color = c.darkened(0.35)   # tactile 3D bottom edge
                        b.add_theme_stylebox_override("normal", sb)
                        var sbh := StyleBoxFlat.new()
                        sbh.bg_color = c.lightened(0.2)
                        sbh.set_corner_radius_all(4)
                        sbh.border_width_bottom = 2
                        sbh.border_color = c.darkened(0.35)
                        b.add_theme_stylebox_override("hover", sbh)
                        grid.add_child(b)
                if not doc.recent_colors.is_empty():
                        var rrow := _row(pal)
                        _label(rrow, "Recent")
                        var rgrid := HBoxContainer.new()
                        rgrid.add_theme_constant_override("separation", 3)
                        rrow.add_child(rgrid)
                        for c in doc.recent_colors:
                                var b := Button.new()
                                b.custom_minimum_size = Vector2(20, 20)
                                b.focus_mode = Control.FOCUS_NONE
                                var col := c
                                b.pressed.connect(func():
                                        doc.paint_color = col
                                        doc.settings_changed.emit())
                                var sb := StyleBoxFlat.new()
                                sb.bg_color = c
                                sb.set_corner_radius_all(4)
                                sb.border_width_bottom = 2
                                sb.border_color = c.darkened(0.35)
                                b.add_theme_stylebox_override("normal", sb)
                                rgrid.add_child(b)

        # --- TEXTURE settings: resolution + filter mode stay in BOTH
        # submodes (the atlas geometry and its sampling are shared state).
        var tg := _group("Texture")
        var resrow := _row(tg)
        _label(resrow, "Resolution")
        var res := OptionButton.new()
        res.focus_mode = Control.FOCUS_NONE
        res.add_theme_font_size_override("font_size", 12)
        res.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        res.tooltip_text = "Texture atlas resolution (texels per side).\nResamples the paint, keeps the UV mapping, undoable.\n\"Custom...\" shows a size row for any resolution 16-1024."
        for s in PdPolyObj.ATLAS_SIZES:
                res.add_item("%d x %d" % [s, s])
        res.add_item("Custom...")
        var o := doc.active()
        var cur_n := o.atlas_size() if o != null else 256
        var best_i := -1
        for i in PdPolyObj.ATLAS_SIZES.size():
                if int(PdPolyObj.ATLAS_SIZES[i]) == cur_n:
                        best_i = i
        res.selected = best_i if best_i >= 0 else PdPolyObj.ATLAS_SIZES.size()
        var custom_box := VBoxContainer.new()
        custom_box.add_theme_constant_override("separation", 2)
        _slider_spin(custom_box, "Size",
                func(): return float(cur_n),
                func(v: float): doc.set_atlas_size_px(int(v)),
                16.0, float(PdPolyObj.ATLAS_MAX), 1.0,
                "Custom atlas resolution in texels per side (16-1024).\nResamples the paint and keeps the UV mapping, undoable.")
        custom_box.visible = best_i < 0
        res.item_selected.connect(func(idx: int):
                if idx < PdPolyObj.ATLAS_SIZES.size():
                        custom_box.visible = false
                        doc.set_atlas_size_px(int(PdPolyObj.ATLAS_SIZES[idx]))
                else:
                        # show the manual size row (the Custom... picker
                        # entry); the canvas resamples exactly like a preset
                        custom_box.visible = true)
        resrow.add_child(res)
        tg.add_child(custom_box)

        # FILL UV SPACE: use as much of the page (= as much resolution) as
        # possible. The toggle is the same editor setting as the gear popup's.
        var fillrow := _row(tg)
        var fillb := Button.new()
        fillb.text = "Fill UV Space"
        fillb.toggle_mode = true
        fillb.button_pressed = PdSettings.fill_uv_space()
        fillb.focus_mode = Control.FOCUS_NONE
        fillb.add_theme_font_size_override("font_size", 12)
        fillb.custom_minimum_size = Vector2(0, 26)
        fillb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fillb.tooltip_text = "Use as much of the texture page as possible\n\nON: new shapes and every re-pack lay the islands out at the highest\ntexel density that still fits the page (the same density on every face,\nso texels stay square) - more resolution per face instead of a small\ncorner of the page. Turning it on also re-fits the existing shapes\n(one undo step).\nOFF (default): fixed 64 texels per unit.\nThe same switch is in the gear menu and Editor Settings > Polydoodle."
        fillb.pressed.connect(func(): doc.set_fill_uv_space(fillb.button_pressed))
        _style(fillb)
        fillrow.add_child(fillb)
        var fitb := Button.new()
        fitb.text = "Fit UVs Now"
        fitb.focus_mode = Control.FOCUS_NONE
        fitb.add_theme_font_size_override("font_size", 12)
        fitb.custom_minimum_size = Vector2(0, 26)
        fitb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fitb.tooltip_text = "Re-fit this shape's UVs to the texture page right now\n\nRaises the texel density as far as the page allows (never lowers\nit) and the paint follows. Hand-made UV edits are kept: such a\nlayout is scaled up as a whole instead of re-packed. Undoable."
        fitb.pressed.connect(func(): doc.fit_uv_space(false))
        _style(fitb)
        fillrow.add_child(fitb)

        var frow := _row(tg)
        _label(frow, "Filter")
        var fgrp := ButtonGroup.new()
        var fsmooth := Button.new()
        fsmooth.text = "Smooth"
        fsmooth.toggle_mode = true
        fsmooth.button_group = fgrp
        fsmooth.focus_mode = Control.FOCUS_NONE
        fsmooth.add_theme_font_size_override("font_size", 12)
        fsmooth.custom_minimum_size = Vector2(0, 26)
        fsmooth.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fsmooth.tooltip_text = "SMOOTH mode\nThe texture is filtered (linear): soft look on the model and in\nthe editor. Best with the normal Brush."
        fsmooth.pressed.connect(func(): doc.set_tex_filter(0))
        _style(fsmooth)
        var fpixel := Button.new()
        fpixel.text = "Pixel"
        fpixel.toggle_mode = true
        fpixel.button_group = fgrp
        fpixel.focus_mode = Control.FOCUS_NONE
        fpixel.add_theme_font_size_override("font_size", 12)
        fpixel.custom_minimum_size = Vector2(0, 26)
        fpixel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        fpixel.tooltip_text = "PIXEL mode\nNo filter anywhere: crisp texels on the model AND in the editor.\nBest with the texel-perfect Pixel brush."
        fpixel.pressed.connect(func(): doc.set_tex_filter(1))
        _style(fpixel)
        fsmooth.set_pressed_no_signal(doc.tex_filter == 0)
        fpixel.set_pressed_no_signal(doc.tex_filter == 1)
        frow.add_child(fsmooth)
        frow.add_child(fpixel)

        # IMAGE TILING: ON makes an imported image repeat at its current
        # scale until the whole canvas is full - the sticker preview and
        # the placed result both tile, and moving / scaling the sticker
        # updates the tiling live.
        var trow := _row(tg)
        var tb := Button.new()
        tb.text = "Image Tiling"
        tb.icon = PdIcons.get_icon("image")
        tb.toggle_mode = true
        tb.button_pressed = doc.uv_tiling
        tb.focus_mode = Control.FOCUS_NONE
        tb.add_theme_font_size_override("font_size", 12)
        tb.custom_minimum_size = Vector2(0, 26)
        tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        tb.tooltip_text = "IMAGE TILING\nWhen you import an image (the picture button on the toolbar)\nwith this ON, it repeats at its current scale to fill the WHOLE\ncanvas. Moving the image shifts the pattern, wheel-scaling it\nchanges the tile size - all live. Click places the tiled result.\nOFF places the image once, like a sticker."
        tb.pressed.connect(func():
                doc.uv_tiling = tb.button_pressed
                doc.say("Image tiling %s" % ("ON - imported images repeat to fill the whole canvas"
                        if doc.uv_tiling else "OFF - images place once")))
        _style(tb)
        trow.add_child(tb)

        if not doc.tex_edit:
                _slider_spin(tg, "Brush size",
                        func(): return doc.brush_size,
                        func(v: float): doc.set_brush_size(v),
                        0.05, 4.0, 0.05,
                        "Brush radius in world units")
                # opacity + edge smoothness, shared by the Brush AND the
                # Eraser tool (the eraser restores the checker with the same
                # strength and falloff).
                if doc.paint_tool == "Brush" or doc.paint_tool == "Eraser":
                        _slider_spin(tg, "Opacity",
                                func(): return doc.brush_opacity,
                                func(v: float): doc.set_brush_opacity(v),
                                0.02, 1.0, 0.02,
                                "Stamp strength: 100% = solid paint, lower = see-through\n(builds up along the stroke). Shared by the Eraser.")
                        _slider_spin(tg, "Edge smoothness",
                                func(): return doc.brush_smooth,
                                func(v: float): doc.set_brush_smooth(v),
                                0.0, 1.0, 0.02,
                                "Airbrush falloff: 0 = hard circle edge, 1 = fully\nsoft airbrush spray. Shared by the Eraser.")
                # FACE LOCK - paint (or erase) stays inside the face the
                # stroke started on; its edges still get fully covered by the
                # same bleed margin the Fill tool uses, but no other face is
                # touched.
                if doc.paint_tool == "Brush" or doc.paint_tool == "Eraser" \
                                or doc.paint_tool == "Pixel":
                        var lockrow := _row(tg)
                        var lockbtn := Button.new()
                        lockbtn.text = "Face lock"
                        lockbtn.icon = PdIcons.get_icon("lock")
                        lockbtn.toggle_mode = true
                        lockbtn.button_pressed = doc.face_lock
                        lockbtn.focus_mode = Control.FOCUS_NONE
                        lockbtn.add_theme_font_size_override("font_size", 12)
                        lockbtn.custom_minimum_size = Vector2(0, 26)
                        lockbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                        lockbtn.tooltip_text = "FACE LOCK\nPaint stays inside the face the stroke started on (in the\n2D canvas AND on the 3D model). The face's own edges still get\nfully covered, but no other face - or empty canvas - is touched.\nWorks for the Brush, Eraser and Pixel tools."
                        lockbtn.pressed.connect(func(): doc.set_face_lock(lockbtn.button_pressed))
                        _style(lockbtn)
                        lockrow.add_child(lockbtn)
                _slider_spin(tg, "Pixel size",
                        func(): return float(doc.pixel_px),
                        func(v: float): doc.set_pixel_px(v),
                        1.0, 64.0, 1.0,
                        "Pixel brush size in ATLAS TEXELS (texel-perfect: 1 = one texel)")
                # REPLACE tool match radius
                if doc.paint_tool == "Replace":
                        _slider_spin(tg, "Tolerance",
                                func(): return doc.replace_tolerance,
                                func(v: float): doc.set_replace_tolerance(v),
                                0.0, 1.0, 0.01,
                                "How wide a color match the Replace tool accepts:\n0% replaces only the exact color, higher values also replace\nnearby shades. Replace acts on the WHOLE canvas (all faces).")

        # Tool details moved to the Docs window (book button in the
        # toolbar) - the panel only shows controls, no reading material.
        if doc.tex_edit:
                _uv_edit_group()


## The Edit-UV right-panel toolset: element mode (what clicks and box
## selects grab), snapping, the island actions and the Rotate / Scale
## precise sliders.
func _uv_edit_group() -> void:
        var ug := _group("Edit UV")
        # element mode: what a click / box select grabs
        var mrow := _row(ug)
        _label(mrow, "Select")
        var mgrp := ButtonGroup.new()
        for m in [["Vertex", "vertex"], ["Edge", "edge"], ["Face", "face"]]:
                var mb := Button.new()
                mb.text = m[0]
                mb.toggle_mode = true
                mb.button_group = mgrp
                mb.focus_mode = Control.FOCUS_NONE
                mb.add_theme_font_size_override("font_size", 12)
                mb.custom_minimum_size = Vector2(0, 26)
                mb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                mb.tooltip_text = "%s mode\nClicks and the rectangular selection work on UV %ss.\nCtrl or Shift+click adds to the selection, a plain click\nreplaces it, an empty click clears it." % [m[0], m[0].to_lower()]
                mb.pressed.connect(func(): doc.set_uv_elem_mode(m[1]))
                _style(mb)
                mb.set_pressed_no_signal(doc.uv_elem_mode == m[1])
                mrow.add_child(mb)
        # snapping toggle (same state the toolbar button drives)
        var snaprow := _row(ug)
        var snapb := Button.new()
        snapb.text = "Snap to texels"
        snapb.icon = PdIcons.get_icon("snap")
        snapb.toggle_mode = true
        snapb.button_pressed = doc.uv_snap
        snapb.focus_mode = Control.FOCUS_NONE
        snapb.add_theme_font_size_override("font_size", 12)
        snapb.custom_minimum_size = Vector2(0, 26)
        snapb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        snapb.tooltip_text = "UV snapping (texel grid)\nUV drags land on whole texels. Hold Ctrl to drag freely."
        snapb.pressed.connect(func(): doc.set_uv_snap(snapb.button_pressed))
        _style(snapb)
        snaprow.add_child(snapb)
        var rrow := _row(ug)
        var ru := Button.new()
        ru.text = "Reset UVs"
        ru.focus_mode = Control.FOCUS_NONE
        ru.tooltip_text = "Re-unwrap every face to its planar projection"
        ru.pressed.connect(func(): doc.uv_reset_object(doc.active_obj))
        rrow.add_child(ru)
        var rp := Button.new()
        rp.text = "Reset Paint"
        rp.focus_mode = Control.FOCUS_NONE
        rp.tooltip_text = "Clear all paint of this object - the texture slot becomes empty again"
        rp.pressed.connect(func(): doc.tex_clear_object(doc.active_obj))
        rrow.add_child(rp)
        # UV transform tools: the toolbar toggles the tool, this
        # row is its precise control (select faces first)
        if doc.uv_tool == "rotate":
                _uv_transform_slider(ug, "Angle", "rotate",
                        "Rotate UVs", 0.0, 360.0, 1.0,
                        "Rotate the selected faces' UVs around their center.\nThe angle is ABSOLUTE: 0 = the position the face had when\nthe rotation started, 360 = one full turn. Drag the slider\nor type a number. One undo step per drag / typed value.")
        elif doc.uv_tool == "scale":
                _uv_transform_slider(ug, "Scale %", "scale",
                        "Scale UVs", 10.0, 400.0, 1.0,
                        "Scale the selected faces' UVs around their\ncenter. Uniform only - the aspect ratio never\nchanges. Drag the slider, type a percent, or drag\na corner handle in the canvas.")


## The Rotate / Scale control row. ROTATE is ABSOLUTE and PERSISTENT: the
## widgets show the doc's uv_rot_total, dragging or typing sets the face's
## total rotation for the current chain (0 = default position, 360 = one
## full turn) and the value STAYS after release instead of snapping back to
## zero. SCALE keeps the relative gesture semantics (100% = no scale for
## this gesture). Dragging opens a UV gesture - light live deltas, ONE undo
## commit on release. Typed values run the same gesture per change.
func _uv_transform_slider(parent: Control, label: String, tool: String,
                undo_label: String, mn: float, mx: float, st: float,
                tip: String) -> void:
        var r := _row(parent)
        _label(r, label)
        var absolute := tool == "rotate"
        var neutral := 0.0 if tool == "rotate" else 100.0
        var applied := doc.uv_rot_total if absolute else neutral
        var dragging := {"on": false}
        var typed_open := {"on": false}
        var sl := HSlider.new()
        sl.min_value = mn
        sl.max_value = mx
        sl.step = st
        sl.value = doc.uv_rot_total if absolute else neutral
        sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
        sl.custom_minimum_size = Vector2(56, 16)
        sl.tooltip_text = tip
        var sp := _spinner(doc.uv_rot_total if absolute else neutral, tip)
        sp.min_value = mn
        sp.max_value = mx
        sp.step = st
        sp.allow_greater = false
        sp.allow_lesser = false
        sp.custom_minimum_size = Vector2(62, 0)
        var set_widgets := func(v: float):
                _updating = true
                sl.value = v
                sp.value = v
                _updating = false
        # close a typed gesture: one undo commit for the whole typed run.
        # Rotate keeps its absolute value visible; scale re-arms at 100%.
        var close_typed := func():
                if not typed_open["on"]:
                        return
                typed_open["on"] = false
                if doc.uv_gesture_active():
                        doc.uv_gesture_end(undo_label)
                applied = doc.uv_rot_total if absolute else neutral
                set_widgets.call(applied)
        var apply_value := func(v: float):
                if _updating:
                        return
                if absf(v - applied) < 0.0001:
                        return
                if tool == "scale" and applied <= 0.0:
                        return
                if not doc.uv_gesture_active():
                        if not doc.uv_gesture_begin(doc.active_obj):
                                doc.say("Select the faces to %s first"
                                        % ("rotate" if tool == "rotate" else "scale"))
                                set_widgets.call(applied)
                                applied = doc.uv_rot_total if absolute else neutral
                                return
                if absolute:
                        doc.apply_uv_rotation_abs(v)
                elif tool == "rotate":
                        doc.apply_uv_rotation(v - applied)
                else:
                        doc.apply_uv_scale(v / applied)
                applied = v if not absolute else doc.uv_rot_total
                if not dragging["on"]:
                        var le_focused: bool = sp.get_line_edit().has_focus()
                        if le_focused:
                                # keep ONE gesture open while typing - "4"
                                # then "45" lands on 45 degrees total
                                typed_open["on"] = true
                        else:
                                # arrows / programmatic: commit per change
                                # (UndoRedo merges the consecutive steps)
                                doc.uv_gesture_end(undo_label)
                                applied = doc.uv_rot_total if absolute else neutral
                                if not absolute:
                                        set_widgets.call(neutral)
        sl.drag_started.connect(func():
                _begin_interact()
                dragging["on"] = true
                if not doc.uv_gesture_active():
                        doc.uv_gesture_begin(doc.active_obj))
        sl.drag_ended.connect(func(_value_changed: bool):
                dragging["on"] = false
                if doc.uv_gesture_active():
                        doc.uv_gesture_end(undo_label)
                _end_interact()
                # rotate: the value STAYS (it is the face's real angle);
                # scale re-arms at 100% for the next gesture
                applied = doc.uv_rot_total if absolute else neutral
                if not absolute:
                        set_widgets.call(neutral))
        sl.value_changed.connect(func(v: float):
                _updating = true
                sp.value = v
                _updating = false
                apply_value.call(v))
        sp.value_changed.connect(func(v: float):
                _updating = true
                sl.value = v
                _updating = false
                apply_value.call(v))
        sp.get_line_edit().text_submitted.connect(func(_text: String):
                close_typed.call())
        sp.get_line_edit().focus_exited.connect(func():
                close_typed.call())
        r.add_child(sl)
        r.add_child(sp)


## Move the whole current element selection so its center lands at `to`.
func _move_sel_to(to: Vector3) -> void:
        var o := doc.active()
        if o == null:
                return
        var from := doc.sel_center_w()
        if from == Vector3.INF:
                return
        var delta := to - from
        var affected := doc.affected_verts()
        var targets := {}
        for oi in affected:
                var oo := doc.obj(oi)
                if oo == null:
                        continue
                for vi in affected[oi]:
                        targets[vi] = oo.wvert(vi) + delta
        doc.move_element_targets(doc.active_obj, targets, "Edit position")
        _sync_spinners()
