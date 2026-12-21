@tool
class_name PdAODialog
extends AcceptDialog
## BAKE AMBIENT OCCLUSION: the settings + progress dialog for PdAO.
##
## Opens from the toolbar's AO button. Every value is remembered for the
## session (PdDocument.ao_params). "Bake" runs the whole-scene bake as ONE
## undo step; while it runs the dialog is modal, shows progress, and Close
## cancels it (the scene is restored untouched). When the newest undo step is
## already an AO bake the button reads "Re-bake" and replaces that bake, so
## strength / distance can be tuned without the shades stacking up.

var doc: PdDocument = null
var _p: PdAO.Params = null
var _job: PdAO.Job = null
var _baking := false
var _syncing := false

var _locks: Array = []          # controls disabled while a bake runs
var _sliders := {}              # field name -> [HSlider, Label]
var _sides_opt: OptionButton
var _sel_chk: CheckBox
var _unp_chk: CheckBox
var _base_pick: ColorPickerButton
var _est: Label
var _note: Label
var _prog_row: HBoxContainer
var _prog: ProgressBar
var _prog_label: Label


func setup(d: PdDocument) -> void:
        doc = d
        title = "Bake Ambient Occlusion"
        ok_button_text = "Bake"
        dialog_hide_on_ok = false          # stays open to show progress
        exclusive = true                   # nothing else is editable meanwhile
        min_size = Vector2i(460, 0)
        add_cancel_button("Close")
        confirmed.connect(_on_bake)
        canceled.connect(_on_close)
        close_requested.connect(_on_close)
        about_to_popup.connect(_refresh)
        _build()
        set_process(false)


func _build() -> void:
        var v := VBoxContainer.new()
        v.add_theme_constant_override("separation", 6)
        add_child(v)

        var intro := Label.new()
        intro.text = "Darkens creases and contact areas. Every visible shape casts occlusion onto every editable shape - objects in the scene shade each other. The shade is multiplied into the texture, so painted colors keep their hue. One Undo reverts the whole bake."
        intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        intro.custom_minimum_size = Vector2(430, 0)
        intro.add_theme_font_size_override("font_size", 12)
        intro.modulate = Color(1, 1, 1, 0.8)
        v.add_child(intro)

        _slider(v, "strength", "Strength", 0.0, 1.0, 0.01,
                "How dark the occlusion gets.\n0 = no effect, 1 = full occlusion\n(a 90 degree crease ends at about half brightness).")
        _slider(v, "radius", "Distance", 0.02, 10.0, 0.01,
                "How far (in world units) a surface can be and still shade a point.\nShort = tight contact shadows, long = broad soft shading.\nThe starting value is a fraction of your scene's size.")
        _slider(v, "samples", "Samples", 4.0, 256.0, 4.0,
                "Rays per texel. More samples = smoother result, slower bake.\n16-32 is good for most scenes.")
        _slider(v, "contrast", "Contrast", 0.3, 3.0, 0.05,
                "Shapes the falloff.\nAbove 1 only tight creases darken, below 1 the shade spreads wider.")

        var srow := HBoxContainer.new()
        srow.add_theme_constant_override("separation", 6)
        var sl := Label.new()
        sl.text = "Surface sides"
        sl.custom_minimum_size = Vector2(84, 0)
        sl.add_theme_font_size_override("font_size", 12)
        srow.add_child(sl)
        _sides_opt = OptionButton.new()
        _sides_opt.add_theme_font_size_override("font_size", 12)
        _sides_opt.add_item("Auto (recommended)", PdAO.SIDES_AUTO)
        _sides_opt.add_item("Normal side only", PdAO.SIDES_NORMAL)
        _sides_opt.add_item("Both sides", PdAO.SIDES_BOTH)
        _sides_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _sides_opt.tooltip_text = "Which side of each face is measured.\n\nAuto: closed solids use the side the face normal points to (so a\nroom with inward normals shades its inside); open sheets - a floor\nplane, a wall made of one face - are shaded from BOTH sides, the\ndarker wins, because a sheet shows its texture on both sides and its\nnormal can point either way.\nNormal side only: always the normal side (flip normals to fix a\nface that bakes dark).\nBoth sides: always both."
        _sides_opt.item_selected.connect(func(i: int):
                if not _syncing:
                        _p.sides = _sides_opt.get_item_id(i)
                        _update_estimate())
        srow.add_child(_sides_opt)
        _locks.append(_sides_opt)
        v.add_child(srow)

        _sel_chk = CheckBox.new()
        _sel_chk.text = "Selected shapes only"
        _sel_chk.add_theme_font_size_override("font_size", 12)
        _sel_chk.tooltip_text = "Only write the bake into the selected shapes.\nEvery visible shape still casts occlusion onto them."
        _sel_chk.toggled.connect(func(on: bool):
                if not _syncing:
                        _p.selected_only = on
                        _update_estimate())
        v.add_child(_sel_chk)
        _locks.append(_sel_chk)

        var urow := HBoxContainer.new()
        urow.add_theme_constant_override("separation", 6)
        _unp_chk = CheckBox.new()
        _unp_chk.text = "Include unpainted surfaces"
        _unp_chk.add_theme_font_size_override("font_size", 12)
        _unp_chk.tooltip_text = "ON: texels nothing was painted on become opaque\n(their face color if they have one, else the base color) x AO,\nso a plain gray-box scene shows its occlusion.\nOFF: only existing paint is shaded; unpainted areas stay empty."
        _unp_chk.toggled.connect(func(on: bool):
                if not _syncing:
                        _p.include_unpainted = on
                        _base_pick.disabled = not on
                        _update_estimate())
        urow.add_child(_unp_chk)
        _locks.append(_unp_chk)
        var bl := Label.new()
        bl.text = "Base"
        bl.add_theme_font_size_override("font_size", 12)
        bl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        bl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
        urow.add_child(bl)
        _base_pick = ColorPickerButton.new()
        _base_pick.custom_minimum_size = Vector2(48, 22)
        _base_pick.edit_alpha = false
        _base_pick.focus_mode = Control.FOCUS_NONE
        _base_pick.tooltip_text = "The color unpainted surfaces start from before the shade is applied"
        _base_pick.color_changed.connect(func(c: Color):
                if not _syncing:
                        _p.base_color = c)
        urow.add_child(_base_pick)
        _locks.append(_base_pick)
        v.add_child(urow)

        _est = Label.new()
        _est.add_theme_font_size_override("font_size", 11)
        _est.modulate = Color(1, 1, 1, 0.65)
        v.add_child(_est)

        _note = Label.new()
        _note.add_theme_font_size_override("font_size", 11)
        _note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        _note.custom_minimum_size = Vector2(430, 0)
        _note.modulate = Color(1.0, 0.85, 0.45, 0.95)
        v.add_child(_note)

        _prog_row = HBoxContainer.new()
        _prog_row.add_theme_constant_override("separation", 8)
        _prog = ProgressBar.new()
        _prog.min_value = 0.0
        _prog.max_value = 100.0
        _prog.show_percentage = true
        _prog.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _prog.custom_minimum_size = Vector2(0, 20)
        _prog_row.add_child(_prog)
        _prog_label = Label.new()
        _prog_label.add_theme_font_size_override("font_size", 11)
        _prog_label.custom_minimum_size = Vector2(110, 0)
        _prog_row.add_child(_prog_label)
        _prog_row.visible = false
        v.add_child(_prog_row)


func _slider(parent: Control, field: String, label: String, mn: float,
                mx: float, st: float, tip: String) -> void:
        var r := HBoxContainer.new()
        r.add_theme_constant_override("separation", 6)
        var l := Label.new()
        l.text = label
        l.custom_minimum_size = Vector2(84, 0)
        l.add_theme_font_size_override("font_size", 12)
        r.add_child(l)
        var sl := HSlider.new()
        sl.min_value = mn
        sl.max_value = mx
        sl.step = st
        sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
        sl.custom_minimum_size = Vector2(120, 18)
        sl.tooltip_text = tip
        r.add_child(sl)
        var val := Label.new()
        val.custom_minimum_size = Vector2(46, 0)
        val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
        val.add_theme_font_size_override("font_size", 12)
        r.add_child(val)
        sl.value_changed.connect(func(x: float):
                val.text = _fmt(field, x)
                if _syncing:
                        return
                if field == "samples":
                        _p.samples = int(x)
                else:
                        _p.set(field, x)
                _update_estimate())
        parent.add_child(r)
        _sliders[field] = [sl, val]
        _locks.append(sl)


static func _fmt(field: String, x: float) -> String:
        if field == "samples":
                return str(int(x))
        if field == "radius":
                return "%.2f" % x
        return "%.2f" % x


## Pull the remembered settings into the controls and refresh the notes.
func _refresh() -> void:
        if doc == null:
                return
        _p = doc.get_ao_params()
        _syncing = true
        for field in _sliders:
                var pair: Array = _sliders[field]
                var sl: HSlider = pair[0]
                var val: float = float(_p.get(field))
                # the distance slider must be able to show any suggested value
                if field == "radius":
                        sl.max_value = maxf(10.0, val)
                sl.value = val
                (pair[1] as Label).text = _fmt(field, val)
        _sides_opt.select(_sides_opt.get_item_index(_p.sides))
        _sel_chk.button_pressed = _p.selected_only
        _unp_chk.button_pressed = _p.include_unpainted
        _base_pick.color = _p.base_color
        _base_pick.disabled = not _p.include_unpainted
        _syncing = false
        var rebake := doc.last_action_is_ao_bake()
        get_ok_button().text = "Re-bake" if rebake else "Bake"
        _note.text = "The last step was an AO bake - baking again REPLACES it (Undo, then bake)." if rebake else ""
        _note.visible = rebake
        _update_estimate()
        reset_size()


func _update_estimate() -> void:
        if doc == null or _p == null:
                return
        var recv := PdAO.receivers(doc, _p)
        if recv.is_empty():
                _est.text = "No editable shape to bake onto."
                get_ok_button().disabled = true
                return
        get_ok_button().disabled = _baking
        var rays := PdAO.estimate_rays(doc, _p)
        # measured: roughly 0.8 million rays per second
        var secs := float(rays) / 800000.0
        var when := "under a second" if secs < 1.0 else "about %d s" % int(ceilf(secs))
        _est.text = "%d shape(s) receive  -  about %.1f million rays, %s" % [
                recv.size(), float(rays) / 1.0e6, when]


func _set_busy(on: bool) -> void:
        for c in _locks:
                if c is Slider:
                        (c as Slider).editable = not on
                elif c is BaseButton:
                        (c as BaseButton).disabled = on
        get_ok_button().disabled = on
        if not on and _p != null:
                _base_pick.disabled = not _p.include_unpainted
        _prog_row.visible = on
        if on:
                _prog.value = 0.0
                _prog_label.text = ""
        reset_size()


func _on_bake() -> void:
        if _baking or doc == null or _p == null:
                return
        _baking = true
        # tuning a previous bake: take it away first (kept on the redo stack,
        # so cancelling here can still bring it back with Redo)
        var replaced := doc.last_action_is_ao_bake()
        if replaced:
                doc.do_undo()
        _job = PdAO.Job.new()
        _set_busy(true)
        set_process(true)
        await doc.bake_ambient_occlusion(_p, self, _job)
        if not is_instance_valid(self):
                return
        # a re-bake that did not happen (cancelled, nothing to bake) must not
        # cost the user the bake it was going to replace: put it back
        if replaced and not doc.last_action_is_ao_bake() and doc.undo.has_redo():
                doc.do_redo()
        set_process(false)
        _baking = false
        _job = null
        _set_busy(false)
        # the result is the thing to look at: get out of the way
        hide()


func _on_close() -> void:
        # closing mid-bake IS the cancel button: the bake notices at its next
        # slice and puts the scene back exactly as it was
        if _baking and _job != null:
                _job.cancel()


func _process(_delta: float) -> void:
        if _job == null:
                return
        _prog.value = _job.progress * 100.0
        _prog_label.text = _job.label
