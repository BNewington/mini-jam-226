@tool
class_name PdTheme
extends RefCounted
## The plugin's colour themes. Each "scope" is a group of the UI with its own
## accent colour, so you can tell at a glance WHERE you are:
##
##   MODELER  blue   - the 3D modeling workspace (the original accent)
##   TEXTURE  green  - the texture editor workspace (painting)
##   UV       purple - UV editing, the CHILD mode of the texture editor
##
## The toolbar and the right panel follow these. Rules:
##  * everything on the toolbar follows the WORKSPACE (blue in the modeler,
##    green in the texture editor) - including the Modeler/Texture switch,
##    which therefore stays green while you edit UVs (UV is its child);
##  * only the controls that belong to UV editing (the UV button, the UV tools)
##    use the UV colour;
##  * each right-panel group uses the colour of the group it belongs to.
##
## To re-colour the plugin, change the six constants below.

const MODELER := Color("4da3ff")
const MODELER_DARK := Color("2d6cbf")     # bevel under pressed tactile buttons
const TEXTURE := Color("3fbf7a")
const TEXTURE_DARK := Color("23814f")
const UV := Color("a77bff")
const UV_DARK := Color("6a42c2")

enum Scope { MODELER, TEXTURE, UV }


static func color(scope: int) -> Color:
        match scope:
                Scope.TEXTURE:
                        return TEXTURE
                Scope.UV:
                        return UV
        return MODELER


static func dark(scope: int) -> Color:
        match scope:
                Scope.TEXTURE:
                        return TEXTURE_DARK
                Scope.UV:
                        return UV_DARK
        return MODELER_DARK


## The WORKSPACE the document is in: texture editor (any submode) or modeler.
static func workspace_scope(doc: PdDocument) -> int:
        if doc != null and doc.mode == PdDocument.Mode.TEXTURE:
                return Scope.TEXTURE
        return Scope.MODELER


## Which colour a right-panel group is drawn in.
static func panel_scope(doc: PdDocument, title: String) -> int:
        if doc == null or doc.mode != PdDocument.Mode.TEXTURE:
                return Scope.MODELER
        # UV editing is the child group: its own toolset and its UV actions
        if title == "Edit UV" or (title == "Actions" and doc.tex_edit):
                return Scope.UV
        return Scope.TEXTURE
