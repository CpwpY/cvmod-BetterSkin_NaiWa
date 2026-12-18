@tool
extends EditorPlugin
## 在编辑器中启用插件时注册 autoload SkinTransceiver；禁用时移除。
## 正式收编进游戏本体时也可以不启插件，直接在 project.godot [autoload] 加：
## SkinTransceiver="*res://addons/skin_transceiver/skin_transceiver.gd"

const AUTOLOAD_NAME := "SkinTransceiver"


func _enter_tree() -> void:
	var dir := get_script().resource_path.get_base_dir()
	var script_path := dir.path_join("skin_transceiver.gd")
	if not ProjectSettings.has_setting("autoload/" + AUTOLOAD_NAME):
		add_autoload_singleton(AUTOLOAD_NAME, script_path)


func _exit_tree() -> void:
	if ProjectSettings.has_setting("autoload/" + AUTOLOAD_NAME):
		remove_autoload_singleton(AUTOLOAD_NAME)
