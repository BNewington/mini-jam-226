@tool
extends RefCounted
## RIGHT-CLICK HELP: right-click any button in Polydoodle and the documentation
## opens at the entry that explains it. Nothing is wired button by button -
## every BaseButton under the plugin gets the handler automatically (see
## PdMain), and the entry is found by searching the docs for the button's own
## words: its tooltip headline, its label, its name. A few buttons whose
## wording differs from the docs have an alias below, and any button can
## force a topic with  button.set_meta("pd_help", "docs phrase").

## Words that appear on buttons -> the docs phrase that explains them.
## (lowercase; matched against the button's tooltip headline / label / name)
const ALIASES := {
        "choose a shape to draw": "draw - a split button",
        "texture atlas resolution": "texture resolution",
        "color picker": "picker - the eyedropper",
        "replace color": "replace - click a texel",
        "stop being boolean": "booleans: apply-baked cutters",
        "stop": "booleans: apply-baked cutters",
        "edit uv": "texture editor: edit uv",
        "paint": "texture editor: painting",
        "paint color": "palette swatches",
        "uv snapping": "snap to texels",
        "reset paint": "reset paint",
        "select all": "actions panel",
        "deselect": "actions panel",
        "flat": "shading: flat or smooth",
        "flat shading": "shading: flat or smooth",
        "smooth shading": "shading: flat or smooth",
        "show the opposite view": "opposite view (bottom/back/left)",
        "color of the selected faces": "vertex / edge / face modes",
        "extrude faces": "extrude faces",
        "3d editor": "workspace pair",
        "texture editor": "workspace pair",
        "workspace": "workspace pair",
        "add a primitive shape": "add - the first button",
        "primitive": "add - the first button",
        "vertex mode": "object / vertex / edge / face",
        "edge mode": "object / vertex / edge / face",
        "face mode": "object / vertex / edge / face",
        "object mode": "object / vertex / edge / face",
        "vertex": "vertex / edge / face modes",
        "edge": "vertex / edge / face modes",
        "face": "vertex / edge / face modes",
        "draw": "draw - a split button",
        "move": "move | scale | rotate gizmo",
        "scale": "move | scale | rotate gizmo",
        "rotate": "move | scale | rotate gizmo",
        "snap": "snap / grid / both sides",
        "grid": "snap / grid / both sides",
        "both sides": "snap / grid / both sides",
        "sides": "snap / grid / both sides",
        "duplicate": "duplicate / delete",
        "delete": "duplicate / delete",
        "undo": "undo / redo",
        "redo": "undo / redo",
        "save": "save / open",
        "open": "save / open",
        "import": "import model",
        "export": "export - mesh",
        "background": "background color",
        "viewport background": "background color",
        "settings": "gear - editor settings",
        "editor settings": "gear - editor settings",
        "documentation": "book - this documentation",
        "docs": "book - this documentation",
        "auto uv adjust": "auto uv adjust",
        "move texture with uv": "move texture with uv",
        "show checkerboard": "show checkerboard",
        "bake into export": "bake into export",
        "contextual hints": "contextual hints",
        "shaded + wire": "3d shading mode",
        "shaded": "3d shading mode",
        "wireframe": "3d shading mode",
        "show grid": "grid visibility",
        "smooth": "smooth & pixel filter modes",
        "pixel": "smooth & pixel filter modes",
        "image tiling": "import images (stickers)",
        "face lock": "face lock",
        "snap to texels": "snap to texels",
        "reset uvs": "reset uvs",
        "detach face(s) to a new object": "detach faces to a new object",
        "detach to new object": "detach faces to a new object",
        "fit uvs now": "fill uv space",
        "bake ao": "bake ambient occlusion",
        "set as boolean": "booleans",
        "apply boolean": "booleans",
        "remove boolean": "booleans",
        "flip normals": "flip normals",
        "subdivide smooth": "subdivide smooth",
        "subdivide": "subdivide & subdivide smooth",
        "fill face": "fill face",
        "merge vertices": "merge",
        "extrude": "extrude",
        "inset": "inset",
        "outset": "inset",
}


## Search phrases for a control, most specific first: an explicit topic, then
## the docs' own wording for it (ALIASES), then the full headline / label,
## then shorter and shorter beginnings of it. The first phrase that names an
## entry wins, so a vague one-word fragment can never beat a precise match.
static func phrases_for(c: Control) -> Array:
        var out: Array = []
        if c.has_meta("pd_help"):
                var m = c.get_meta("pd_help")
                if m is Array:
                        out.append_array(m)
                else:
                        out.append(str(m))
        var heads: Array = []
        var tip := c.tooltip_text.strip_edges()
        if tip != "":
                heads.append(_head(tip.split("\n")[0]))
        if c is Button and (c as Button).text.strip_edges() != "":
                heads.append(_head((c as Button).text))
        # the node name only when somebody gave it a real one (not "Button2")
        var nm := str(c.name)
        if heads.is_empty() and not nm.begins_with("@") and not nm.begins_with("_") \
                        and not nm.begins_with(c.get_class()):
                heads.append(_head(nm))
        var full: Array = []
        var partial: Array = []
        for h in heads:
                var hs := str(h)
                if hs == "":
                        continue
                # colour swatches are named by their hex code, the resolution
                # dropdown by its value ("256 x 256")
                if hs.length() == 6 and hs.is_valid_hex_number():
                        out.append("palette swatches")
                        continue
                if hs.contains(" x ") and hs.replace(" x ", "").is_valid_int():
                        out.append("texture resolution")
                        continue
                if ALIASES.has(hs):
                        out.append(ALIASES[hs])
                else:
                        # a specific alias may continue into a longer headline
                        # ("color picker - click the model..."); short generic
                        # keys ("pixel", "smooth") only ever match the whole label
                        for k in ALIASES:
                                if str(k).length() >= 9 and hs.begins_with(str(k) + " "):
                                        out.append(ALIASES[k])
                                        break
                full.append(hs)
                var words := hs.split(" ", false)
                if words.size() > 3:
                        partial.append(" ".join(words.slice(0, 3)))
                if words.size() > 2:
                        partial.append(" ".join(words.slice(0, 2)))
                if words.size() > 1:
                        partial.append(words[0])
        out.append_array(full)
        out.append_array(partial)
        return out


## Lowercase headline: shortcut hints "(G)", trailing colons, punctuation and
## the decorative "..." / arrows removed.
static func _head(s: String) -> String:
        var t := s.strip_edges().to_lower()
        var cut := t.find(" (")
        if cut > 0:
                t = t.substr(0, cut)
        t = t.replace("…", "").replace("...", "").replace(":", "").replace("▾", "")
        return t.strip_edges()


## A human label for the banner: "Subdivide Smooth", "Undo", ...
static func label_for(c: Control) -> String:
        if c is Button and (c as Button).text.strip_edges() != "":
                return (c as Button).text.strip_edges()
        var tip := c.tooltip_text.strip_edges()
        if tip != "":
                var first := tip.split("\n")[0]
                var cut := first.find(" (")
                if cut > 0:
                        first = first.substr(0, cut)
                return first.capitalize() if first == first.to_upper() else first
        return str(c.name)


## Hook the right-click handler onto a button (once).
static func attach(btn: BaseButton, on_help: Callable) -> void:
        if btn.has_meta("pd_help_attached"):
                return
        btn.set_meta("pd_help_attached", true)
        btn.gui_input.connect(func(ev: InputEvent):
                var mb := ev as InputEventMouseButton
                if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
                        btn.accept_event()
                        on_help.call(btn))


## Attach to every button already under `root` (popups and sub-windows too).
static func attach_all(root: Node, on_help: Callable) -> void:
        for n in root.find_children("*", "BaseButton", true, false):
                attach(n as BaseButton, on_help)
