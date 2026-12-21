@tool
class_name PdIcons
## Icon loader. The icons are REAL PNG image files stored in
## res://addons/polydoodle/icons/ - generated once, shipped with the
## plugin, editable by anyone with an image editor. They are read as raw
## bytes through FileAccess (NOT the resource loader), so the plugin has
## zero dependency on Godot's import system: no first-boot import errors,
## works straight from a fresh unzip.

const DIR := "res://addons/polydoodle/icons/"

const NAMES := [
        "icon", "ws_3d", "ws_uv",
        "mode_object", "mode_vertex", "mode_edge", "mode_face",
        "mode_draw", "mode_paint", "draw_tools", "paint_tools",
        "tool_freehand", "tool_points", "tool_rect", "tool_circle", "tool_triangle",
        "tool_pentagon", "tool_hexagon", "tool_star", "tool_torus",
        "tool_brush", "tool_fill", "tool_fillobject", "tool_pixel",
        "tool_eraser", "tool_picker", "tool_replace",
        "tool_uv", "uv_reset",
        "gizmo", "gizmo_move", "gizmo_scale", "gizmo_rotate",
        "snap", "grid", "doubleside",
        "add", "duplicate", "delete", "folder",
        "undo", "redo", "save", "open", "export",
        "arrow_down", "flip", "expand",
        "eye", "eye_off", "lock", "unlock",
        "gear", "docs", "rotate", "detach", "image", "import_model", "ao",
]

static var _cache := {}


static func get_icon(icon_name: String) -> Texture2D:
        return _load_sized(icon_name, 0)


## Same icon, resized to an exact `size` x `size` square BEFORE the
## texture is built. Needed anywhere Godot's own control has no icon-size
## theme knob to scale a source texture down - e.g. Tree.add_button()
## always draws its icon at the PNG's native pixel size, so the hierarchy
## panel's eye/lock buttons looked huge next to the 16px toolbar icons
## (which get scaled down via the "icon_max_width" theme constant that
## Button supports but Tree's per-cell buttons do not). Pre-resizing the
## source image keeps every icon in the UI at the SAME visual size
## regardless of which control ends up drawing it.
static func get_icon_sized(icon_name: String, size: int) -> Texture2D:
        return _load_sized(icon_name, size)


static func _load_sized(icon_name: String, size: int) -> Texture2D:
        var key := icon_name.trim_suffix(".svg").trim_suffix(".png")
        var cache_key := key if size <= 0 else "%s@%d" % [key, size]
        if _cache.has(cache_key):
                return _cache[cache_key]
        var path := DIR + key + ".png"
        var tex: Texture2D = null
        if FileAccess.file_exists(path):
                var f := FileAccess.open(path, FileAccess.READ)
                if f != null:
                        var bytes := f.get_buffer(f.get_length())
                        f.close()
                        var img := Image.new()
                        if img.load_png_from_buffer(bytes) == OK:
                                if size > 0 and (img.get_width() != size
                                                or img.get_height() != size):
                                        img.resize(size, size, Image.INTERPOLATE_LANCZOS)
                                tex = ImageTexture.create_from_image(img)
        if tex == null:
                push_warning("Polydoodle: missing icon '%s'" % key)
        _cache[cache_key] = tex
        return tex


## True when every icon file exists - used by the test suite.
static func all_present() -> bool:
        for n in NAMES:
                if not FileAccess.file_exists(DIR + n + ".png"):
                        return false
        return true
