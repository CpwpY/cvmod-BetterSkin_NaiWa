extends RefCounted
## 给未来 mod 用的稳定接口：SkinTransceiver.mod_api
## 只做高层调用；校验/缓存/传输/应用由收发器负责。

signal skin_offered(skin_id: String, hash: String, from_peer: int)
signal skin_downloaded(skin_id: String, hash: String)
signal skin_bound(player_key: String, skin_id: String, hash: String, from_peer: int)
signal skin_unbound(player_key: String)
signal skin_applied(player_key: String, skin_id: String)
signal skin_error(code: String, detail: String)
signal peer_left(peer_id: int)
signal ball_skin_applied(skin_id: String)
signal ball_skin_unbound()

var api_version: String = "1.0"
var _tr = null


func _init(tr = null) -> void:
	_tr = tr
	if _tr == null:
		return
	if _tr.has_signal("skin_offered"):
		_tr.skin_offered.connect(func(a, b, c): skin_offered.emit(a, b, c))
	if _tr.has_signal("skin_downloaded"):
		_tr.skin_downloaded.connect(func(a, b): skin_downloaded.emit(a, b))
	if _tr.has_signal("skin_bound"):
		_tr.skin_bound.connect(func(a, b, c, d): skin_bound.emit(a, b, c, d))
	if _tr.has_signal("skin_unbound"):
		_tr.skin_unbound.connect(func(a): skin_unbound.emit(a))
	if _tr.has_signal("skin_applied"):
		_tr.skin_applied.connect(func(a, b): skin_applied.emit(a, b))
	if _tr.has_signal("skin_error"):
		_tr.skin_error.connect(func(a, b): skin_error.emit(a, b))
	if _tr.has_signal("peer_left"):
		_tr.peer_left.connect(func(a): peer_left.emit(a))
	if _tr.has_signal("ball_skin_applied"):
		_tr.ball_skin_applied.connect(func(a): ball_skin_applied.emit(a))
	if _tr.has_signal("ball_skin_unbound"):
		_tr.ball_skin_unbound.connect(func(): ball_skin_unbound.emit())


func has_capability(cap: String) -> bool:
	return cap in ["send", "receive", "local_apply", "character", "ball", "cache"]


# ---- 皮肤包 ----
func register_pack(path: String) -> Dictionary:
	return _tr.register_pack(path)

func unregister_pack(skin_id: String) -> void:
	if _tr != null and _tr.has_method("unregister_pack"):
		_tr.unregister_pack(skin_id)

func list_local_packs() -> Array:
	return _tr.list_local_packs() if _tr != null else []

func validate_pack(path: String) -> Dictionary:
	return _tr.validate_pack(path) if _tr != null else {"ok": false, "errors": ["no_transceiver"]}


# ---- 发送/绑定：角色 ----
func offer_skin(skin_id: String, target_peer_ids: Array = []) -> Dictionary:
	return _tr.offer_skin(skin_id, target_peer_ids)

func send_and_bind(skin_id: String, bindings: Array, target_peer_ids: Array = []) -> Dictionary:
	return _tr.send_and_bind(skin_id, bindings, target_peer_ids)

func bind_player(player_key: String, skin_id: String) -> Dictionary:
	return _tr.bind_player(player_key, skin_id)

func unbind_player(player_key: String) -> void:
	_tr.unbind_player(player_key)

func apply_local(player_key: String, skin_id: String) -> Dictionary:
	return _tr.apply_local(player_key, skin_id)


# ---- 发送/绑定：球 ----
func send_and_bind_ball(skin_id: String, target_peer_ids: Array = []) -> Dictionary:
	return _tr.send_and_bind_ball(skin_id, target_peer_ids)

func bind_ball(skin_id: String) -> Dictionary:
	return _tr.bind_ball(skin_id)

func unbind_ball() -> void:
	_tr.unbind_ball()

func apply_local_ball(skin_id: String) -> Dictionary:
	return _tr.apply_local_ball(skin_id)

func get_ball_skin() -> String:
	return _tr.get_ball_skin() if _tr != null else ""


# ---- 查询/缓存 ----
func has_cached(skin_id: String, hash: String = "") -> bool:
	return _tr.has_cached(skin_id, hash) if _tr != null else false

func get_skin_info(skin_id: String) -> Dictionary:
	return _tr.get_skin_info(skin_id) if _tr != null else {}

func list_cached_skins() -> Array:
	return _tr.list_cached_skins() if _tr != null else []

func get_player_skin(player_key: String) -> String:
	return _tr.get_player_skin(player_key) if _tr != null else ""

func request_skin(skin_id: String, hash: String, from_peer: int = 0) -> Dictionary:
	return _tr.request_skin(skin_id, hash, from_peer)

func clear_cache(only_if_unused: bool = true) -> void:
	if _tr != null:
		_tr.clear_cache(only_if_unused)


# ---- 资源勘察 / 本地原生覆盖（只影响本机） ----
func get_character_resources(player_key: String) -> Dictionary:
	return _tr.get_character_resources(player_key)

func get_ball_resources() -> Dictionary:
	return _tr.get_ball_resources()

# node_or_slot 可以是节点路径（如 "%Sprite2D"、"Tail/TargetPosition"）或资源槽名
func override_visual_resource(player_key: String, node_or_slot: String, resource_or_props) -> Dictionary:
	return _tr.override_visual_resource(player_key, node_or_slot, resource_or_props)

func override_audio_resource(player_key: String, node_or_slot: String, stream_or_path, policy: String = "interrupt_restart") -> Dictionary:
	return _tr.override_audio_resource(player_key, node_or_slot, stream_or_path, policy)

func restore_visual_resource(player_key: String, node_or_slot: String) -> void:
	_tr.restore_visual_resource(player_key, node_or_slot)

func restore_audio_resource(player_key: String, node_or_slot: String) -> void:
	_tr.restore_audio_resource(player_key, node_or_slot)

func override_ball_visual_resource(node_or_slot: String, resource_or_props) -> Dictionary:
	return _tr.override_ball_visual_resource(node_or_slot, resource_or_props)

func override_ball_audio_resource(node_or_slot: String, stream_or_path, policy: String = "interrupt_restart") -> Dictionary:
	return _tr.override_ball_audio_resource(node_or_slot, stream_or_path, policy)

func restore_ball_visual_resource(node_or_slot: String) -> void:
	_tr.restore_ball_visual_resource(node_or_slot)

func restore_ball_audio_resource(node_or_slot: String) -> void:
	_tr.restore_ball_audio_resource(node_or_slot)
