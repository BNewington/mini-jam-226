@tool
extends EditorPlugin
## Polydoodle - a cute little poly modeler. Main screen editor plugin.

var _screen: Control


func _enter_tree() -> void:
        _register_settings()
        _screen = load("res://addons/polydoodle/editor/pd_main.gd").new()
        _screen.name = "PolydoodleScreen"
        EditorInterface.get_editor_main_screen().add_child(_screen)
        _screen.hide()
        # SAVE SYSTEM: bring back the user's models when the
        # editor reopens. Deferred: the screen finishes building its views
        # on ready.
        _screen.restore_session.call_deferred()


## EDITOR SETTINGS (Editor > Editor Settings > Polydoodle). Registered on
## plugin load so the dialog shows them with proper types and defaults.
## Order matters: the setting must EXIST first (Godot 4.7 raises an engine
## error when property info is added for a missing key), then its property
## info, then its initial value - that way the row shows up in the dialog AND
## reads back correctly.
func _register_settings() -> void:
        var es := EditorInterface.get_editor_settings()
        if es == null:
                return
        # Godot 4.7 requires the setting to EXIST before its property info is
        # added (add_property_info on a missing key raises an engine error on
        # every first load). Create the default first, then describe it.
        if not es.has_setting(PdSettings.AUTO_UV_ADJUST):
                es.set_setting(PdSettings.AUTO_UV_ADJUST, true)
        es.add_property_info({
                "name": PdSettings.AUTO_UV_ADJUST,
                "type": TYPE_BOOL,
                "hint": PROPERTY_HINT_NONE,
                "hint_string": "",
        })
        es.set_initial_value(PdSettings.AUTO_UV_ADJUST, true, false)
        if not es.has_setting(PdSettings.MOVE_TEXTURE_WITH_UV):
                es.set_setting(PdSettings.MOVE_TEXTURE_WITH_UV, true)
        es.add_property_info({
                "name": PdSettings.MOVE_TEXTURE_WITH_UV,
                "type": TYPE_BOOL,
                "hint": PROPERTY_HINT_NONE,
                "hint_string": "",
        })
        es.set_initial_value(PdSettings.MOVE_TEXTURE_WITH_UV, true, false)
        if not es.has_setting(PdSettings.FILL_UV_SPACE):
                es.set_setting(PdSettings.FILL_UV_SPACE, false)
        es.add_property_info({
                "name": PdSettings.FILL_UV_SPACE,
                "type": TYPE_BOOL,
                "hint": PROPERTY_HINT_NONE,
                "hint_string": "",
        })
        es.set_initial_value(PdSettings.FILL_UV_SPACE, false, false)


func _exit_tree() -> void:
        # flush the session BEFORE freeing the screen, so closing the
        # editor (or disabling the plugin) never loses the user's models
        if is_instance_valid(_screen) and _screen.has_method("persist_session"):
                _screen.persist_session()
        if is_instance_valid(_screen):
                _screen.queue_free()
        _screen = null


func _has_main_screen() -> bool:
        return true


func _get_plugin_name() -> String:
        return "Polydoodle"


func _get_plugin_icon() -> Texture2D:
        # Godot draws the main-screen tab icon at the texture's NATIVE size
        # (there is no icon_max_width knob on those tabs), while every built-in
        # tab (2D / 3D / Script / AssetLib) is a 16 px SVG. Pre-resize to 16 so
        # the Polydoodle logo matches the native icons exactly.
        return preload("res://addons/polydoodle/core/pd_icons.gd").get_icon_sized("icon", 16)


func _make_visible(visible: bool) -> void:
        if is_instance_valid(_screen):
                _screen.visible = visible
