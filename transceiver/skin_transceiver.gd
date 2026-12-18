extends Node
## SkinTransceiver — 通用角色/球皮肤收发器（可被游戏本体收编的 addon autoload）。
## 接收器在游戏本体；发送方只需皮肤包 + 调 Mod API。
## 不依赖 ModLoader/ModMarket；不写 user://mods/；不执行任何收到的脚本。

signal skin_offered(skin_id: String, hash: String, from_peer: int)
signal skin_downloaded(skin_id: String, hash: String)
signal skin_bound(player_key: String, skin_id: String, hash: String, from_peer: int)
signal skin_unbound(player_key: String)
signal skin_applied(player_key: String, skin_id: String)
signal skin_error(code: String, detail: String)
signal peer_left(peer_id: int)
signal ball_skin_applied(skin_id: String)
signal ball_skin_unbound()
signal skin_progress(skin_id: String, hash: String, received: int, total: int)

const PROTOCOL_VERSION := 1
const CHUNK_SIZE := 24576
const CHAR_VISUAL_DEFAULTS := {
	"body": "%Sprite2D", "outline": "%Outline", "attack_fx": "%SpikeSprite",
	"accessory": "%AccessoryNode", "trail": ["%TailLine", "%TailLineOutline"],
	"defend": ["%Defend", "%DefendPolygon"], "attack": "%AtkAudio",
}
const BALL_VISUAL_DEFAULTS := {
	"body": "Sprite2D", "tail": "Tail/TailLine", "tail_outline": "Tail/TailOutline",
	"target": "Tail/TargetPosition", "shoot_line": ["ShootLine/ShootLineLow", "ShootLine/ShootLineHigh"],
	"get_ball": "GetBall", "pass": "PassBall", "shoot": "ShootBall", "down": "DownBall",
}
const CHAR_AUDIO_DEFAULTS := {"attack": "%AtkAudio"}

var mod_api = null
var transport = null
var allow_remote_skins: bool = true
var allow_bind_other: bool = false
var allow_ball_from_any: bool = false

var _dir := ""
var _pack_script = null
var _cache_script = null
var _applier_script = null
var _transport_script = null
var _mod_api_script = null
var _packs: Dictionary = {}
var _offers: Dictionary = {}
var _downloads: Dictionary = {}
var _pending_binds: Array = []
var _pending_ball: Dictionary = {}
var _bindings: Dictionary = {}
var _appliers: Dictionary = {}
var _ball_binding: Dictionary = {}
var _ball_applier = null
var _local_saved: Dictionary = {}
var _local_overrides: Dictionary = {}
var _req_seq := 0


func _ready() -> void:
	_dir = get_script().resource_path.get_base_dir()
	_pack_script = load(_dir.path_join("skin_pack.gd"))
	_cache_script = load(_dir.path_join("skin_cache.gd"))
	_applier_script = load(_dir.path_join("skin_applier.gd"))
	_transport_script = load(_dir.path_join("skin_transport_rpc.gd"))
	_mod_api_script = load(_dir.path_join("skin_mod_api.gd"))
	if _mod_api_script != null:
		mod_api = _mod_api_script.new(self)
	_ensure_transport()


func _ensure_transport() -> void:
	if transport != null and is_instance_valid(transport):
		return
	if _transport_script == null:
		return
	var t = _transport_script.new()
	t.name = "Transport"
	add_child(t)
	set_transport(t)


func set_transport(t) -> void:
	if transport != null and is_instance_valid(transport):
		if transport.has_signal("packet_received") and transport.packet_received.is_connected(_on_packet):
			transport.packet_received.disconnect(_on_packet)
	transport = t
	if transport != null:
		if transport is Node and transport.get_parent() == null:
			add_child(transport)
		if transport.has_signal("packet_received") and not transport.packet_received.is_connected(_on_packet):
			transport.packet_received.connect(_on_packet)


func _emit_error(code: String, detail: String = "") -> void:
	skin_error.emit(code, detail)


func _next_req() -> String:
	_req_seq += 1
	return "req_%d" % _req_seq


# ============================ 皮肤包 ============================

func validate_pack(path: String) -> Dictionary:
	var res: Dictionary = _pack_script.load_dir(path)
	if not bool(res.get("ok", false)):
		return res
	return _pack_info(res)


func register_pack(path: String) -> Dictionary:
	var res: Dictionary = _pack_script.load_dir(path)
	if not bool(res.get("ok", false)):
		_emit_error("pack_invalid", str(res.get("errors", [])))
		return res
	var cache := str(_cache_script.store(res))
	if cache.is_empty():
		_emit_error("cache_failed", str(res.get("id", "")))
		return {"ok": false, "errors": ["cache_failed"]}
	res["cache_dir"] = cache
	_packs[str(res["id"])] = res
	return _pack_info(res)


func unregister_pack(skin_id: String) -> void:
	_packs.erase(skin_id)


func list_local_packs() -> Array:
	var out: Array = []
	for id in _packs:
		out.append(_pack_info(_packs[id]))
	return out


func _pack_info(pack: Dictionary) -> Dictionary:
	return {
		"ok": true, "skin_id": str(pack.get("id", "")), "id": str(pack.get("id", "")),
		"scope": str(pack.get("scope", "character")), "hash": str(pack.get("hash", "")),
		"size": int(pack.get("total_size", 0)), "manifest": pack.get("manifest", {}),
		"cache_dir": str(pack.get("cache_dir", "")), "errors": [],
	}


func _get_pack(skin_id: String, hash: String = "") -> Dictionary:
	if _packs.has(skin_id):
		var p: Dictionary = _packs[skin_id]
		if hash.is_empty() or str(p.get("hash", "")) == hash:
			return p
	if not hash.is_empty():
		var c: Dictionary = _cache_script.load_pack(skin_id, hash, _pack_script)
		if bool(c.get("ok", false)):
			return c
	return {}


func _find_cached_pack(skin_id: String) -> Dictionary:
	for it in _cache_script.list_cached():
		if str(it.get("id", "")) == skin_id:
			var p: Dictionary = _cache_script.load_pack(str(it.id), str(it.hash), _pack_script)
			if bool(p.get("ok", false)):
				return p
	return {}


# ============================ 发送（本地 API/Mod API 调用） ============================

func _send_offer(pack: Dictionary, target_peer_ids: Array = []) -> void:
	var payload := {
		"protocol": PROTOCOL_VERSION,
		"skin_id": str(pack["id"]), "hash": str(pack["hash"]),
		"scope": str(pack["scope"]), "total_size": int(pack["total_size"]),
		"manifest": pack["manifest"],
	}
	if target_peer_ids.is_empty():
		transport.broadcast("skin_announce", payload)
	else:
		for pid in target_peer_ids:
			transport.send_to_peer(int(pid), "skin_announce", payload)


func offer_skin(skin_id: String, target_peer_ids: Array = []) -> Dictionary:
	var pack := _get_pack(skin_id)
	if pack.is_empty():
		_emit_error("pack_not_registered", skin_id)
		return {"ok": false, "errors": ["pack_not_registered"]}
	_send_offer(pack, target_peer_ids)
	return {"ok": true, "request_id": _next_req(), "skin_id": skin_id, "hash": str(pack["hash"])}


func _binding_dict(binding) -> Dictionary:
	if binding is Dictionary:
		var b: Dictionary = binding.duplicate(true)
		if not b.has("player_key") or str(b["player_key"]).is_empty():
			b["player_key"] = "%d:%d" % [int(b.get("team", 0)), int(b.get("idx", 0))]
		return b
	var s := str(binding)
	var parts := s.split(":")
	if parts.size() == 2:
		return {"player_key": s, "team": int(parts[0]), "idx": int(parts[1]), "peer_id": 0}
	return {"player_key": s, "team": 0, "idx": 0, "peer_id": 0}


func send_and_bind(skin_id: String, bindings: Array, target_peer_ids: Array = []) -> Dictionary:
	var pack := _get_pack(skin_id)
	if pack.is_empty():
		pack = _find_cached_pack(skin_id)
	if pack.is_empty():
		_emit_error("pack_not_registered", skin_id)
		return {"ok": false, "errors": ["pack_not_registered"]}
	_send_offer(pack, target_peer_ids)
	var rid := _next_req()
	for raw in bindings:
		var b := _binding_dict(raw)
		if str(b.get("skin_id", "")).is_empty():
			b["skin_id"] = skin_id
		if str(b.get("hash", "")).is_empty():
			b["hash"] = str(pack["hash"])
		var payload := {
			"protocol": PROTOCOL_VERSION, "player_key": str(b["player_key"]),
			"team": int(b.get("team", 0)), "idx": int(b.get("idx", 0)),
			"peer_id": int(b.get("peer_id", 0)), "skin_id": skin_id,
			"hash": str(pack["hash"]),
		}
		if target_peer_ids.is_empty():
			transport.broadcast("skin_bind", payload)
		else:
			for pid in target_peer_ids:
				transport.send_to_peer(int(pid), "skin_bind", payload)
		# 发送方本地也立即应用（房主/自己看到）
		_apply_binding_local(payload, pack, 0, true)
	return {"ok": true, "request_id": rid, "skin_id": skin_id, "hash": str(pack["hash"])}


func bind_player(player_key: String, skin_id: String) -> Dictionary:
	return apply_local(player_key, skin_id)


func apply_local(player_key: String, skin_id: String) -> Dictionary:
	var pack := _get_pack(skin_id)
	if pack.is_empty():
		pack = _find_cached_pack(skin_id)
	if pack.is_empty():
		_emit_error("pack_not_registered", skin_id)
		return {"ok": false, "errors": ["pack_not_registered"]}
	var b := _binding_dict(player_key)
	return _apply_binding_local(b, pack, 0, false)


func unbind_player(player_key: String) -> void:
	var key := str(_binding_dict(player_key).get("player_key", ""))
	if _appliers.has(key):
		var ap = _appliers[key]
		if is_instance_valid(ap):
			ap.cleanup()
			ap.queue_free()
		_appliers.erase(key)
	_bindings.erase(key)
	skin_unbound.emit(key)
	transport.broadcast("skin_unbind", {"protocol": PROTOCOL_VERSION, "player_key": key})


# ---- 球皮肤 ----
func send_and_bind_ball(skin_id: String, target_peer_ids: Array = []) -> Dictionary:
	var pack := _get_pack(skin_id)
	if pack.is_empty():
		pack = _find_cached_pack(skin_id)
	if pack.is_empty():
		_emit_error("pack_not_registered", skin_id)
		return {"ok": false, "errors": ["pack_not_registered"]}
	_send_offer(pack, target_peer_ids)
	var payload := {"protocol": PROTOCOL_VERSION, "skin_id": skin_id, "hash": str(pack["hash"])}
	if target_peer_ids.is_empty():
		transport.broadcast("ball_skin_bind", payload)
	else:
		for pid in target_peer_ids:
			transport.send_to_peer(int(pid), "ball_skin_bind", payload)
	_apply_ball_local(pack, 0, true)
	return {"ok": true, "request_id": _next_req(), "skin_id": skin_id, "hash": str(pack["hash"])}


func bind_ball(skin_id: String) -> Dictionary:
	return apply_local_ball(skin_id)


func apply_local_ball(skin_id: String) -> Dictionary:
	var pack := _get_pack(skin_id)
	if pack.is_empty():
		pack = _find_cached_pack(skin_id)
	if pack.is_empty():
		_emit_error("pack_not_registered", skin_id)
		return {"ok": false, "errors": ["pack_not_registered"]}
	return _apply_ball_local(pack, 0, false)


func unbind_ball() -> void:
	_cleanup_ball()
	_ball_binding = {}
	ball_skin_unbound.emit()
	transport.broadcast("ball_skin_unbind", {"protocol": PROTOCOL_VERSION})


func _cleanup_ball() -> void:
	if _ball_applier != null and is_instance_valid(_ball_applier):
		_ball_applier.cleanup()
		_ball_applier.queue_free()
	_ball_applier = null


func _apply_ball_local(pack: Dictionary, from_peer: int, local_send: bool) -> Dictionary:
	var ball = _ball()
	if ball == null:
		_emit_error("ball_not_found", "")
		return {"ok": false, "errors": ["ball_not_found"]}
	_cleanup_ball()
	var ap = _applier_script.new()
	ap.name = "SkinBallApplier"
	ball.add_child(ap)
	if not ap.apply(ball, "ball", pack):
		ap.cleanup()
		ap.queue_free()
		_emit_error("apply_failed", "ball")
		return {"ok": false, "errors": ["apply_failed"]}
	_ball_applier = ap
	_ball_binding = {"skin_id": str(pack["id"]), "hash": str(pack["hash"])}
	ball_skin_applied.emit(str(pack["id"]))
	return {"ok": true, "skin_id": str(pack["id"]), "hash": str(pack["hash"])}


func get_ball_skin() -> String:
	return str(_ball_binding.get("skin_id", ""))


# ============================ 网络接收 ============================

func _on_packet(kind: String, payload: Dictionary, from_peer: int) -> void:
	if int(payload.get("protocol", 0)) != PROTOCOL_VERSION and kind != "skin_error":
		_emit_error("protocol_mismatch", kind)
		return
	match kind:
		"skin_announce": _on_announce(payload, from_peer)
		"skin_request": _on_request(payload, from_peer)
		"skin_chunk": _on_chunk(payload, from_peer)
		"skin_bind": _on_bind(payload, from_peer)
		"skin_unbind": _on_unbind(payload, from_peer)
		"ball_skin_bind": _on_ball_bind(payload, from_peer)
		"ball_skin_unbind": _on_ball_unbind(payload, from_peer)
		"skin_ack": pass
		"skin_error": _emit_error("remote_error", str(payload.get("code", "")))
		_: _emit_error("unknown_message", kind)


func _can_accept_binding(binding: Dictionary, from_peer: int) -> bool:
	if from_peer == 0:
		return true
	if not allow_remote_skins:
		return false
	if allow_bind_other:
		return true
	if from_peer == 1:
		return true
	if int(binding.get("peer_id", 0)) == from_peer:
		return true
	var sender = _player_by_peer(from_peer)
	var target = _resolve_player(binding)
	if sender != null and target != null:
		if sender == target:
			return true
		if int(sender.team.id) == int(target.team.id):
			return true
	return false


func _on_announce(payload: Dictionary, from_peer: int) -> void:
	var manifest = payload.get("manifest", {})
	if not (manifest is Dictionary):
		_emit_error("bad_manifest", "")
		return
	var errs: Array = _pack_script.validate_manifest(manifest)
	if errs.size() > 0:
		_emit_error("bad_manifest", str(errs))
		return
	var skin_id := str(manifest.get("id", ""))
	var hash := str(manifest.get("hash", ""))
	if skin_id.is_empty() or hash.is_empty():
		_emit_error("bad_manifest", "id/hash")
		return
	var key := _hk(skin_id, hash)
	_offers[key] = {
		"manifest": manifest, "skin_id": skin_id, "hash": hash,
		"scope": str(manifest.get("scope", "character")), "from": from_peer,
	}
	skin_offered.emit(skin_id, hash, from_peer)
	if _cache_script.has(skin_id, hash):
		_on_pack_available(skin_id, hash)
		return
	var rels: Array = _pack_script.manifest_files(manifest)
	_downloads[key] = {
		"skin_id": skin_id, "hash": hash, "manifest": manifest,
		"from": from_peer, "rel": rels, "files": {}, "done": {}, "recv": 0,
	}
	transport.send_to_peer(from_peer, "skin_request", {
		"protocol": PROTOCOL_VERSION, "skin_id": skin_id, "hash": hash, "files": rels,
	})


func _on_request(payload: Dictionary, from_peer: int) -> void:
	var skin_id := str(payload.get("skin_id", ""))
	var hash := str(payload.get("hash", ""))
	var pack := _get_pack(skin_id, hash)
	if pack.is_empty():
		_emit_error("request_unknown_pack", skin_id + "/" + hash)
		return
	var files: Dictionary = pack.get("files", {})
	var req = payload.get("files", [])
	if not (req is Array):
		return
	for rel in req:
		var r := str(rel)
		if not files.has(r):
			continue
		var b: PackedByteArray = files[r]
		var total := int(ceil(float(b.size()) / float(CHUNK_SIZE)))
		for i in range(total):
			var start := i * CHUNK_SIZE
			var end := mini(start + CHUNK_SIZE, b.size())
			var part := b.slice(start, end)
			transport.send_to_peer(from_peer, "skin_chunk", {
				"protocol": PROTOCOL_VERSION, "skin_id": skin_id, "hash": hash,
				"file": r, "index": i, "total": total, "data": part, "final": i == total - 1,
			})


func _on_chunk(payload: Dictionary, from_peer: int) -> void:
	var key := _hk(str(payload.get("skin_id", "")), str(payload.get("hash", "")))
	if not _downloads.has(key):
		return
	var dl: Dictionary = _downloads[key]
	if int(dl.get("from", 0)) != from_peer:
		return
	var rel := str(payload.get("file", ""))
	var idx := int(payload.get("index", 0))
	var total := int(payload.get("total", 0))
	var data = payload.get("data", PackedByteArray())
	if not (data is PackedByteArray) or total <= 0 or idx < 0 or idx >= total:
		_emit_error("bad_chunk", rel)
		return
	var fstate: Dictionary = dl["files"].get(rel, {"chunks": {}, "got": 0, "total": total})
	if fstate["chunks"].has(idx):
		return
	fstate["chunks"][idx] = data
	fstate["got"] = int(fstate["got"]) + 1
	fstate["total"] = total
	dl["files"][rel] = fstate
	dl["recv"] = int(dl.get("recv", 0)) + (data as PackedByteArray).size()
	skin_progress.emit(str(dl.get("skin_id", "")), str(dl.get("hash", "")), int(dl["recv"]), int(payload.get("total_size", 0)))
	# 全部文件的所有块到齐
	var all_ok := true
	var files_out: Dictionary = {}
	for r in dl["rel"]:
		if not fstate.has("x") and not dl["files"].has(str(r)):
			all_ok = false
			break
		var fs: Dictionary = dl["files"].get(str(r), {})
		if int(fs.get("got", 0)) < int(fs.get("total", 1)):
			all_ok = false
			break
		var arr := PackedByteArray()
		for ci in range(int(fs.get("total", 0))):
			if not fs["chunks"].has(ci):
				all_ok = false
				break
			arr.append_array(fs["chunks"][ci])
		files_out[str(r)] = arr
	if all_ok:
		_finalize_download(key, files_out)


func _finalize_download(key: String, files: Dictionary) -> void:
	if not _downloads.has(key):
		return
	var dl: Dictionary = _downloads[key]
	_downloads.erase(key)
	var res: Dictionary = _pack_script.from_parts(dl["manifest"], files)
	if not bool(res.get("ok", false)):
		_emit_error("hash_or_pack_invalid", str(res.get("errors", [])))
		return
	var expect_h := str(dl.get("hash", ""))
	if str(res.get("hash", "")) != expect_h:
		_emit_error("hash_mismatch", str(dl.get("skin_id", "")))
		return
	var cache := str(_cache_script.store(res))
	if cache.is_empty():
		_emit_error("cache_failed", str(dl.get("skin_id", "")))
		return
	res["cache_dir"] = cache
	skin_downloaded.emit(str(res["id"]), str(res["hash"]))
	_on_pack_available(str(res["id"]), str(res["hash"]))


func _on_pack_available(skin_id: String, hash: String) -> void:
	# 等待中的绑定
	var remain: Array = []
	for pb in _pending_binds:
		if str(pb.get("skin_id", "")) == skin_id and str(pb.get("hash", "")) == hash:
			var pack := _get_pack(skin_id, hash)
			if not pack.is_empty():
				var b: Dictionary = pb["binding"]
				_apply_binding_local(b, pack, int(pb.get("from_peer", 0)), false)
				continue
		remain.append(pb)
	_pending_binds = remain
	if not _pending_ball.is_empty() and str(_pending_ball.get("skin_id", "")) == skin_id and str(_pending_ball.get("hash", "")) == hash:
		var pack2 := _get_pack(skin_id, hash)
		if not pack2.is_empty():
			var fromp := int(_pending_ball.get("from_peer", 0))
			_pending_ball = {}
			_apply_ball_local(pack2, fromp, false)


func _on_bind(payload: Dictionary, from_peer: int) -> void:
	var b := _binding_dict(payload)
	b["skin_id"] = str(payload.get("skin_id", ""))
	b["hash"] = str(payload.get("hash", ""))
	if not _can_accept_binding(b, from_peer):
		_emit_error("bind_rejected", str(b.get("player_key", "")))
		return
	var pack := _get_pack(str(b["skin_id"]), str(b["hash"]))
	if pack.is_empty():
		_pending_binds.append({"binding": b, "skin_id": str(b["skin_id"]), "hash": str(b["hash"]), "from_peer": from_peer})
		return
	_apply_binding_local(b, pack, from_peer, false)


func _on_unbind(payload: Dictionary, from_peer: int) -> void:
	if from_peer != 0 and from_peer != 1 and not allow_bind_other:
		return
	var key := str(payload.get("player_key", ""))
	if _appliers.has(key):
		var ap = _appliers[key]
		if is_instance_valid(ap):
			ap.cleanup()
			ap.queue_free()
		_appliers.erase(key)
	_bindings.erase(key)
	skin_unbound.emit(key)


func _on_ball_bind(payload: Dictionary, from_peer: int) -> void:
	if not allow_remote_skins:
		return
	if from_peer != 0 and not allow_ball_from_any and from_peer != 1:
		_emit_error("ball_bind_rejected", "only_host")
		return
	var skin_id := str(payload.get("skin_id", ""))
	var hash := str(payload.get("hash", ""))
	var pack := _get_pack(skin_id, hash)
	if pack.is_empty():
		_pending_ball = {"skin_id": skin_id, "hash": hash, "from_peer": from_peer}
		return
	_apply_ball_local(pack, from_peer, false)


func _on_ball_unbind(_payload: Dictionary, from_peer: int) -> void:
	if from_peer != 0 and from_peer != 1 and not allow_ball_from_any:
		return
	_cleanup_ball()
	_ball_binding = {}
	ball_skin_unbound.emit()


# ============================ 绑定/应用 ============================

func _ball():
	var rm = get_node_or_null("/root/RoundManager")
	if rm != null and rm.get("ball") != null:
		return rm.ball
	var g = get_node_or_null("/root/Game")
	if g != null and g.get("map") != null and g.map.get("ball") != null:
		return g.map.ball
	return null


func _all_players() -> Array:
	var out: Array = []
	var g = get_node_or_null("/root/Game")
	if g == null:
		return out
	for p in g.players:
		if p != null and is_instance_valid(p):
			out.append(p)
	return out


func _key_for_player(p) -> String:
	return "%d:%d" % [int(p.team.id), int(p.index)]


func _player_by_key(key: String):
	var parts := key.split(":")
	if parts.size() != 2:
		return null
	var t := int(parts[0])
	var i := int(parts[1])
	for p in _all_players():
		if int(p.team.id) == t and int(p.index) == i:
			return p
	return null


func _player_by_peer(peer_id: int):
	for p in _all_players():
		if p.get("peer_id") != null and int(p.peer_id) == peer_id:
			return p
	return null


func _resolve_player(binding: Dictionary):
	var key := str(binding.get("player_key", ""))
	if not key.is_empty():
		var p = _player_by_key(key)
		if p != null:
			return p
	var t := int(binding.get("team", 0))
	var i := int(binding.get("idx", 0))
	if t >= 1 and i >= 1:
		for p in _all_players():
			if int(p.team.id) == t and int(p.index) == i:
				return p
	if int(binding.get("peer_id", 0)) > 0:
		return _player_by_peer(int(binding["peer_id"]))
	return null


func _apply_binding_local(binding: Dictionary, pack: Dictionary, from_peer: int, local_send: bool) -> Dictionary:
	var p = _resolve_player(binding)
	if p == null:
		_emit_error("player_not_found", str(binding.get("player_key", "")))
		return {"ok": false, "errors": ["player_not_found"]}
	var key := str(binding.get("player_key", ""))
	if key.is_empty():
		key = _key_for_player(p)
	binding["player_key"] = key
	if _appliers.has(key):
		var old = _appliers[key]
		if is_instance_valid(old):
			old.cleanup()
			old.queue_free()
		_appliers.erase(key)
	var ap = _applier_script.new()
	ap.name = "SkinApplier"
	p.add_child(ap)
	if not ap.apply(p, "character", pack):
		ap.cleanup()
		ap.queue_free()
		_emit_error("apply_failed", key)
		return {"ok": false, "errors": ["apply_failed"]}
	_appliers[key] = ap
	_bindings[key] = {"skin_id": str(pack["id"]), "hash": str(pack["hash"])}
	skin_bound.emit(key, str(pack["id"]), str(pack["hash"]), from_peer)
	skin_applied.emit(key, str(pack["id"]))
	return {"ok": true, "player_key": key, "skin_id": str(pack["id"]), "hash": str(pack["hash"])}


# ============================ 查询/缓存 ============================

func has_cached(skin_id: String, hash: String = "") -> bool:
	if not hash.is_empty():
		return _cache_script.has(skin_id, hash) or _packs.has(skin_id)
	if _packs.has(skin_id):
		return true
	for it in _cache_script.list_cached():
		if str(it.get("id", "")) == skin_id:
			return true
	return false


func get_skin_info(skin_id: String) -> Dictionary:
	var p := _get_pack(skin_id)
	if p.is_empty():
		p = _find_cached_pack(skin_id)
	if p.is_empty():
		return {}
	return _pack_info(p)


func list_cached_skins() -> Array:
	return _cache_script.list_cached()


func get_player_skin(player_key: String) -> String:
	return str(_bindings.get(player_key, {}).get("skin_id", ""))


func request_skin(skin_id: String, hash: String, from_peer: int = 0) -> Dictionary:
	var key := _hk(skin_id, hash)
	if not _offers.has(key):
		_emit_error("offer_not_found", skin_id + "/" + hash)
		return {"ok": false, "errors": ["offer_not_found"]}
	var o: Dictionary = _offers[key]
	var peer := from_peer if from_peer > 0 else int(o.get("from", 0))
	if peer <= 0:
		return {"ok": false, "errors": ["no_peer"]}
	var rels: Array = _pack_script.manifest_files(o["manifest"])
	_downloads[key] = {"skin_id": skin_id, "hash": hash, "manifest": o["manifest"], "from": peer, "rel": rels, "files": {}, "done": {}, "recv": 0}
	transport.send_to_peer(peer, "skin_request", {"protocol": PROTOCOL_VERSION, "skin_id": skin_id, "hash": hash, "files": rels})
	return {"ok": true, "request_id": _next_req()}


func clear_cache(only_if_unused: bool = true) -> void:
	_cache_script.clear(only_if_unused)


# ============================ 资源勘察 / 本地原生覆盖 ============================

func _find_node(root: Node, spec) -> Array:
	if root == null or not is_instance_valid(root):
		return []
	if spec is Array:
		var out: Array = []
		for s in spec:
			for n in _find_node(root, s):
				out.append(n)
		return out
	if spec is String:
		var s := str(spec)
		if s.is_empty():
			return []
		var n: Node = root.get_node_or_null(s)
		if n == null and not s.begins_with("%"):
			n = root.find_child(s.get_file(), true, false)
		return [n] if n != null else []
	return []


func _slot_node_specs(scope: String) -> Dictionary:
	if scope == "ball":
		return BALL_VISUAL_DEFAULTS
	return {
		"body": CHAR_VISUAL_DEFAULTS.body, "outline": CHAR_VISUAL_DEFAULTS.outline,
		"attack_fx": CHAR_VISUAL_DEFAULTS.attack_fx, "accessory": CHAR_VISUAL_DEFAULTS.accessory,
		"trail": CHAR_VISUAL_DEFAULTS.trail, "defend": CHAR_VISUAL_DEFAULTS.defend,
	}


func _describe_nodes(root: Node, specs: Dictionary) -> Dictionary:
	var out := {}
	for slot in specs:
		var arr: Array = []
		for n in _find_node(root, specs[slot]):
			if n == null:
				continue
			var d := {"path": str(root.get_path_to(n)), "class": n.get_class(), "visible": n.visible}
			if "texture" in n:
				d["has_texture"] = n.texture != null
			if "stream" in n:
				d["has_stream"] = n.stream != null
			arr.append(d)
		out[slot] = arr
	return out


func get_character_resources(player_key: String) -> Dictionary:
	var p = _resolve_player(_binding_dict(player_key))
	if p == null:
		return {}
	var specs := _slot_node_specs("character")
	for k in CHAR_AUDIO_DEFAULTS:
		specs[k] = CHAR_AUDIO_DEFAULTS[k]
	var ball = _ball()
	var audio_specs := {"attack": "%AtkAudio"}
	if ball != null:
		audio_specs["get_ball"] = "GetBall"
		audio_specs["pass"] = "PassBall"
		audio_specs["shoot"] = "ShootBall"
		audio_specs["down"] = "DownBall"
	return {
		"scope": "character", "player_key": _key_for_player(p),
		"visual": _describe_nodes(p, _slot_node_specs("character")),
		"audio": _describe_nodes(p, {"attack": "%AtkAudio"}),
		"ball_audio": _describe_nodes(ball, {"get_ball": "GetBall", "pass": "PassBall", "shoot": "ShootBall", "down": "DownBall"}) if ball != null else {},
	}


func get_ball_resources() -> Dictionary:
	var ball = _ball()
	if ball == null:
		return {}
	return {
		"scope": "ball",
		"visual": _describe_nodes(ball, _slot_node_specs("ball")),
		"audio": _describe_nodes(ball, {"get_ball": "GetBall", "pass": "PassBall", "shoot": "ShootBall", "down": "DownBall"}),
	}


func _override_node(root: Node, node_or_slot: String, scope: String) -> Node:
	var defaults := _slot_node_specs(scope)
	var spec = defaults.get(node_or_slot, node_or_slot)
	var arr := _find_node(root, spec)
	return arr[0] if not arr.is_empty() else null


func _ov_key(scope: String, root_id: String, node_or_slot: String) -> String:
	return scope + "|" + root_id + "|" + node_or_slot


func _save_override_node(key: String, n: Node) -> void:
	if _local_saved.has(key) or not is_instance_valid(n):
		return
	var d := {"node": n, "visible": n.visible}
	if "texture" in n:
		d["texture"] = n.texture
	if "modulate" in n:
		d["modulate"] = n.modulate
	if "self_modulate" in n:
		d["self_modulate"] = n.self_modulate
	if "scale" in n:
		d["scale"] = n.scale
	if "position" in n:
		d["position"] = n.position
	if "stream" in n:
		d["stream"] = n.stream
	_local_saved[key] = d


func _do_override_visual(scope: String, root: Node, root_id: String, node_or_slot: String, props) -> Dictionary:
	if root == null:
		return {"ok": false, "errors": ["target_not_found"]}
	var n := _override_node(root, node_or_slot, scope)
	if n == null:
		return {"ok": false, "errors": ["node_not_found:" + node_or_slot]}
	var key := _ov_key(scope, root_id, node_or_slot)
	_save_override_node(key, n)
	if props is Texture2D:
		if "texture" in n:
			n.texture = props
		else:
			return {"ok": false, "errors": ["node_has_no_texture"]}
	elif props is Dictionary:
		if props.has("texture") and "texture" in n:
			var t = props["texture"]
			if t is Texture2D:
				n.texture = t
			elif t is String and ResourceLoader.exists(str(t)):
				n.texture = load(str(t))
		if props.has("visible"):
			n.visible = bool(props["visible"])
		if props.has("modulate") and "modulate" in n:
			n.modulate = _to_color(props["modulate"])
		if props.has("self_modulate") and "self_modulate" in n:
			n.self_modulate = _to_color(props["self_modulate"])
		if props.has("scale") and "scale" in n:
			n.scale = _to_vec2(props["scale"], n.scale)
		if props.has("position") and "position" in n:
			n.position = _to_vec2(props["position"], n.position)
	else:
		return {"ok": false, "errors": ["bad_props"]}
	_local_overrides[key] = n
	return {"ok": true, "key": key, "node": str(root.get_path_to(n))}


func _do_override_audio(scope: String, root: Node, root_id: String, node_or_slot: String, stream_or_path) -> Dictionary:
	if root == null:
		return {"ok": false, "errors": ["target_not_found"]}
	var n := _override_node(root, node_or_slot, scope)
	if n == null or not ("stream" in n):
		return {"ok": false, "errors": ["audio_node_not_found:" + node_or_slot]}
	var st: AudioStream = null
	if stream_or_path is AudioStream:
		st = stream_or_path
	elif stream_or_path is String:
		st = _load_audio_path(str(stream_or_path))
	if st == null:
		return {"ok": false, "errors": ["bad_stream"]}
	var key := _ov_key(scope, root_id, node_or_slot)
	_save_override_node(key, n)
	n.stream = st
	_local_overrides[key] = n
	return {"ok": true, "key": key, "node": str(root.get_path_to(n))}


func _restore_override(scope: String, root_id: String, node_or_slot: String) -> void:
	var key := _ov_key(scope, root_id, node_or_slot)
	if not _local_saved.has(key):
		return
	var d: Dictionary = _local_saved[key]
	var n = d.get("node")
	if is_instance_valid(n):
		if d.has("visible"):
			n.visible = d["visible"]
		if d.has("texture") and "texture" in n:
			n.texture = d["texture"]
		if d.has("modulate") and "modulate" in n:
			n.modulate = d["modulate"]
		if d.has("self_modulate") and "self_modulate" in n:
			n.self_modulate = d["self_modulate"]
		if d.has("scale") and "scale" in n:
			n.scale = d["scale"]
		if d.has("position") and "position" in n:
			n.position = d["position"]
		if d.has("stream") and "stream" in n:
			n.stream = d["stream"]
	_local_saved.erase(key)
	_local_overrides.erase(key)


func override_visual_resource(player_key: String, node_or_slot: String, resource_or_props) -> Dictionary:
	var p = _resolve_player(_binding_dict(player_key))
	if p == null:
		return {"ok": false, "errors": ["player_not_found"]}
	return _do_override_visual("character", p, _key_for_player(p), node_or_slot, resource_or_props)


func override_audio_resource(player_key: String, node_or_slot: String, stream_or_path, policy: String = "interrupt_restart") -> Dictionary:
	var p = _resolve_player(_binding_dict(player_key))
	if p == null:
		return {"ok": false, "errors": ["player_not_found"]}
	return _do_override_audio("character", p, _key_for_player(p), node_or_slot, stream_or_path)


func restore_visual_resource(player_key: String, node_or_slot: String) -> void:
	var p = _resolve_player(_binding_dict(player_key))
	if p != null:
		_restore_override("character", _key_for_player(p), node_or_slot)


func restore_audio_resource(player_key: String, node_or_slot: String) -> void:
	var p = _resolve_player(_binding_dict(player_key))
	if p != null:
		_restore_override("character", _key_for_player(p), node_or_slot)


func override_ball_visual_resource(node_or_slot: String, resource_or_props) -> Dictionary:
	var b = _ball()
	if b == null:
		return {"ok": false, "errors": ["ball_not_found"]}
	return _do_override_visual("ball", b, "ball", node_or_slot, resource_or_props)


func override_ball_audio_resource(node_or_slot: String, stream_or_path, policy: String = "interrupt_restart") -> Dictionary:
	var b = _ball()
	if b == null:
		return {"ok": false, "errors": ["ball_not_found"]}
	return _do_override_audio("ball", b, "ball", node_or_slot, stream_or_path)


func restore_ball_visual_resource(node_or_slot: String) -> void:
	_restore_override("ball", "ball", node_or_slot)


func restore_ball_audio_resource(node_or_slot: String) -> void:
	_restore_override("ball", "ball", node_or_slot)


func _to_color(v) -> Color:
	if v is Color:
		return v
	if v is String:
		return Color.from_string(v, Color.WHITE)
	if v is Array and v.size() >= 3:
		return Color(float(v[0]), float(v[1]), float(v[2]), float(v[3]) if v.size() > 3 else 1.0)
	return Color.WHITE


func _to_vec2(v, def: Vector2 = Vector2.ZERO) -> Vector2:
	if v is Vector2:
		return v
	if v is Array and v.size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	if typeof(v) in [TYPE_INT, TYPE_FLOAT]:
		return Vector2(float(v), float(v))
	return def


func _load_audio_path(path: String) -> AudioStream:
	if path.is_empty():
		return null
	var ext := path.substr(path.rfind(".") + 1).to_lower()
	if FileAccess.file_exists(path):
		match ext:
			"ogg": return AudioStreamOggVorbis.load_from_file(path)
			"mp3": return AudioStreamMP3.load_from_file(path)
			"wav": return AudioStreamWAV.load_from_file(path)
	if ResourceLoader.exists(path):
		var r = load(path)
		if r is AudioStream:
			return r
	return null


# ============================ 给作者钩子用的查询 ============================

func should_suppress_audio(actor, slot: String) -> bool:
	if actor == null or not is_instance_valid(actor):
		return false
	# 角色皮肤：按球员查 applier
	var p = actor
	if p.has_method("get_parent") or "team" in p:
		var key := ""
		if "team" in p and "index" in p:
			key = "%d:%d" % [int(p.team.id), int(p.index)]
		if not key.is_empty() and _appliers.has(key):
			var ap = _appliers[key]
			if is_instance_valid(ap) and ap.has_method("has_audio_override"):
				return bool(ap.has_audio_override(slot))
	return false


func should_suppress_atk_effect(actor) -> bool:
	if actor == null or not is_instance_valid(actor):
		return false
	if "team" in actor and "index" in actor:
		var key := "%d:%d" % [int(actor.team.id), int(actor.index)]
		if _appliers.has(key):
			var ap = _appliers[key]
			if is_instance_valid(ap) and ap.has_method("suppress_atk_effect"):
				return bool(ap.suppress_atk_effect())
	return false


func should_skip_synced_audio(node) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	return bool(node.get_meta("_skin_suppress", false))


func _hk(skin_id: String, hash: String) -> String:
	return skin_id + "@" + hash


func get_binding(player_key: String) -> Dictionary:
	return _bindings.get(player_key, {})
