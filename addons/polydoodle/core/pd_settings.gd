@tool
class_name PdSettings
## Bridge to the plugin's EDITOR SETTINGS (Editor > Editor Settings >
## Polydoodle). The plugin registers the settings on load (see plugin.gd);
## this class reads them with safe fallbacks so every script - including
## core classes that may run outside the editor - always gets an answer.

const AUTO_UV_ADJUST := "polydoodle/modeling/auto_uv_adjust"
const MOVE_TEXTURE_WITH_UV := "polydoodle/modeling/move_texture_with_uv"
const FILL_UV_SPACE := "polydoodle/modeling/fill_uv_space"

## Outside the editor (command-line tools, automated tests) there is no
## EditorSettings object, so the switch lives in this static instead.
static var runtime_auto_uv := true
static var runtime_move_texture := true
static var runtime_fill_uv := false


## True (default) when the plugin owns the UV layout: after geometry
## edits (deletes, extrudes, drags, subdivisions) the islands are
## re-derived and the paint is resampled, so other UVs "adjust their
## positions" the way the classic Polydoodle behaves. False = the user
## owns the layout: nothing ever moves by itself.
static func auto_uv_adjust() -> bool:
        if Engine.is_editor_hint():
                var es := EditorInterface.get_editor_settings()
                if es != null and es.has_setting(AUTO_UV_ADJUST):
                        return bool(es.get_setting(AUTO_UV_ADJUST))
                return true
        return runtime_auto_uv


## Write the Auto UV Adjust switch (the gear popup's Modeling section and
## the Editor Settings dialog share this one key). The editor persists its
## settings on its own; the value reads back live either way.
static func set_auto_uv_adjust(on: bool) -> void:
        runtime_auto_uv = on
        if not Engine.is_editor_hint():
                return
        var es := EditorInterface.get_editor_settings()
        if es == null:
                return
        es.set_setting(AUTO_UV_ADJUST, on)


## Only matters while Auto UV Adjust is ON. True (default): when the UV layout
## is re-derived after a geometry edit, the PAINT is resampled into the new
## islands, so the texture follows its UVs. False: the UV layout adjusts but
## the texture image itself is left exactly as it is - every texel stays where
## it was in the atlas, so the faces now sample different parts of it.
static func move_texture_with_uv() -> bool:
        if Engine.is_editor_hint():
                var es := EditorInterface.get_editor_settings()
                if es != null and es.has_setting(MOVE_TEXTURE_WITH_UV):
                        return bool(es.get_setting(MOVE_TEXTURE_WITH_UV))
                return true
        return runtime_move_texture


static func set_move_texture_with_uv(on: bool) -> void:
        runtime_move_texture = on
        if not Engine.is_editor_hint():
                return
        var es := EditorInterface.get_editor_settings()
        if es == null:
                return
        es.set_setting(MOVE_TEXTURE_WITH_UV, on)


## FILL UV SPACE. False (default): islands are laid out at a fixed
## 64 texels per world unit, so a small shape only uses a corner of its
## texture page. True: every layout the plugin makes (a new shape, a full
## re-pack) uses the HIGHEST uniform texel density at which all islands
## still fit the page, so the page - and the resolution - is used as fully
## as possible. Texel density stays the same on every face (square texels,
## no stretching).
static func fill_uv_space() -> bool:
        if Engine.is_editor_hint():
                var es := EditorInterface.get_editor_settings()
                if es != null and es.has_setting(FILL_UV_SPACE):
                        return bool(es.get_setting(FILL_UV_SPACE))
                return false
        return runtime_fill_uv


static func set_fill_uv_space(on: bool) -> void:
        runtime_fill_uv = on
        if not Engine.is_editor_hint():
                return
        var es := EditorInterface.get_editor_settings()
        if es == null:
                return
        es.set_setting(FILL_UV_SPACE, on)
