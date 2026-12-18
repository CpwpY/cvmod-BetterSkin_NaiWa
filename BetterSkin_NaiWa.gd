extends Node
## 奶蛙皮肤 mod（内容/发送端）：通过 SkinTransceiver 的 Mod API 注册并发送皮肤。
## 本地体验：若游戏本体没有 SkinTransceiver，则加载 mod 自带的收发器副本（离线/自己看）；
## 联机：其他玩家游戏本体带 SkinTransceiver 时，可收到本 mod 发送的角色皮肤/球皮肤。
## 不改角色配置/AI/数值/碰撞。

const TAG := "[BetterSkin_NaiWa]"
const CHAR_ID := "naiwa/character"
const BALL_ID := "naiwa/ball"
const TICK_MS := 250

var _root := ""
var _tr = null
var _api = null
var _own_tr := false
var _packs_ok := false
var _bound: Dictionary = {}
var _bound_ids: Dictionary = {}
var _bound_ball_id := 0
var _next_ms := 0
var _ball_skin := false
var _connected := false
var _local_key := ""
var _local_stable := 0


func apply(mod_root: String) -> void:
	_root = mod_root
	_read_config()
	set_process(true)
	_connect_game()
	_next_ms = 0


func reset() -> void:
	set_process(false)
	_disconnect_game()
	if _api != null:
		for key in _bound.keys():
			_api.unbind_player(str(key))
		_bound.clear()
		_bound_ids.clear()
		if _bound_ball_id != 0:
			_api.unbind_ball()
		_bound_ball_id = 0
	var old_tr = _tr
	var was_own := _own_tr
	_tr = null
	_api = null
	_packs_ok = false
	if was_own and old_tr != null and is_instance_valid(old_tr):
		old_tr.queue_free()
	_own_tr = false


func _read_config() -> void:
	_ball_skin = false
	var p := _root.path_join("config.json")
	if not FileAccess.file_exists(p):
		return
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		return
	var data = JSON.parse_string(f.get_as_text())
	f.close()
	if data is Dictionary:
		_ball_skin = bool(data.get("ball_skin", false))


func _connect_game() -> void:
	if _connected:
		return
	var g = get_node_or_null("/root/Game")
	if g != null and g.has_signal("game_started") and not g.game_started.is_connected(_on_game_started):
		g.game_started.connect(_on_game_started)
		_connected = true


func _disconnect_game() -> void:
	var g = get_node_or_null("/root/Game")
	if g != null and g.has_signal("game_started") and g.game_started.is_connected(_on_game_started):
		g.game_started.disconnect(_on_game_started)
	_connected = false


func _on_game_started() -> void:
	_bound.clear()
	_bound_ids.clear()
	_bound_ball_id = 0
	_next_ms = 0
	_local_key = ""
	_local_stable = 0


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now < _next_ms:
		return
	_next_ms = now + TICK_MS
	_tick()


func _tick() -> void:
	if not _ensure_transceiver():
		return
	if not _packs_ok:
		_register_packs()
		if not _packs_ok:
			return
	var players := _players()
	if players.is_empty():
		return
	var local = _local_player(players)
	if local == null:
		return
	var lkey := "%d:%d" % [int(local.team.id), int(local.index)]
	if lkey != _local_key:
		# 玩家控制角色切换：先解绑旧角色，并且等新角色稳定 2 个 tick 再绑，避免开场瞬时绑错。
		if not _local_key.is_empty() and _bound.has(_local_key):
			_api.unbind_player(_local_key)
			_bound.erase(_local_key)
			_bound_ids.erase(_local_key)
		_local_key = lkey
		_local_stable = 0
		return
	_local_stable += 1
	if _local_stable < 1:
		return
	var targets := _targets(players, local)
	var bindings: Array = []
	for p in targets:
		var key := "%d:%d" % [int(p.team.id), int(p.index)]
		var pid := int(p.get_instance_id())
		if _bound.has(key):
			# 同一 key 但玩家节点被重建 / applier 丢失（例如从大厅/预开局进入正式游戏）→ 重新绑定
			if int(_bound_ids.get(key, 0)) == pid and p.get_node_or_null("SkinApplier") != null:
				continue
			_api.unbind_player(key)
			_bound.erase(key)
			_bound_ids.erase(key)
		var peer_id := _peer_of(p)
		bindings.append({"player_key": key, "team": int(p.team.id), "idx": int(p.index), "peer_id": peer_id})
		_bound[key] = true
		_bound_ids[key] = pid
	if not bindings.is_empty():
		var r = _api.send_and_bind(CHAR_ID, bindings, [])
		print(TAG, " bind local char=", bindings.size(), " ok=", r.get("ok", false), " key=", str(bindings[0].get("player_key", "")) if not bindings.is_empty() else "")
	_apply_ball()


func _ensure_transceiver() -> bool:
	if _tr != null and is_instance_valid(_tr) and _api != null:
		return true
	_tr = get_node_or_null("/root/SkinTransceiver")
	if _tr == null:
		var script_path := _root.path_join("transceiver/skin_transceiver.gd")
		var scr = load(script_path)
		if scr == null:
			return false
		var node := Node.new()
		node.name = "SkinTransceiver"
		node.set_script(scr)
		get_tree().root.add_child(node)
		_tr = node
		_own_tr = true
		print(TAG, " using bundled transceiver (no base SkinTransceiver)")
	if _tr == null:
		return false
	if _tr.get("mod_api") == null:
		return false
	_api = _tr.mod_api
	return _api != null


func _register_packs() -> void:
	var r1 = _api.register_pack(_root.path_join("Skin/naiwa_character"))
	if not bool(r1.get("ok", false)):
		push_warning(TAG + " 角色皮肤注册失败: " + str(r1.get("errors", [])))
		return
	var r2 = _api.register_pack(_root.path_join("Skin/naiwa_ball"))
	if not bool(r2.get("ok", false)):
		push_warning(TAG + " 球皮肤注册失败: " + str(r2.get("errors", [])))
	_packs_ok = true
	print(TAG, " packs registered char=", str(r1.get("hash", "")).substr(0, 8), " ball=", str(r2.get("hash", "")).substr(0, 8))


func _players() -> Array:
	var out: Array = []
	var g = get_node_or_null("/root/Game")
	if g == null:
		return out
	for p in g.players:
		if p != null and is_instance_valid(p):
			out.append(p)
	return out


func _local_player(players: Array):
	# 玩家控制的角色：Game.cur_player（联机=本地人类；训练/关卡=当前控制角色）
	var g = get_node_or_null("/root/Game")
	if g != null and g.get("cur_player") != null and is_instance_valid(g.cur_player):
		var cp = g.cur_player
		if cp.get("team") != null and cp.team != null:
			return cp
	# 兜底：is_local 且处于 Player 状态（host 的 AI 队友为 AI 状态）
	for p in players:
		if p.get("is_local") != null and bool(p.is_local) and int(p.get("state", 0)) == 1:
			return p
	# 兜底：找与本机 peer_id 相同的球员
	var uid := 0
	if multiplayer != null and multiplayer.has_multiplayer_peer():
		uid = int(multiplayer.get_unique_id())
	for p in players:
		if p.get("peer_id") != null and int(p.peer_id) == uid and uid > 0:
			return p
	return players[0] if not players.is_empty() else null


func _targets(players: Array, local) -> Array:
	# 只给玩家控制的角色装皮肤；其余角色保持原版视觉与原版音效
	return [local]


func _peer_of(p) -> int:
	if p != null and p.get("peer_id") != null and int(p.peer_id) > 0:
		return int(p.peer_id)
	if multiplayer != null and multiplayer.has_multiplayer_peer():
		return int(multiplayer.get_unique_id())
	return 1


func _is_authority() -> bool:
	if _tr == null:
		return true
	var t = _tr.get("transport")
	if t != null and t.has_method("is_host"):
		return bool(t.call("is_host"))
	return true


func _apply_ball() -> void:
	if not _ball_skin or _api == null:
		return
	var rm = get_node_or_null("/root/RoundManager")
	var ball = rm.ball if rm != null else null
	if ball == null or not is_instance_valid(ball):
		return
	var bid := int(ball.get_instance_id())
	if _bound_ball_id == bid:
		return
	_bound_ball_id = bid
	var r
	if _is_authority():
		r = _api.send_and_bind_ball(BALL_ID, [])
	else:
		r = _api.apply_local_ball(BALL_ID)
	print(TAG, " ball skin ok=", r.get("ok", false), " authority=", _is_authority())
