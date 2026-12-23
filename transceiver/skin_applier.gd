extends Node
## 把一个皮肤包套到 Player（character）或 Ball（ball）上。
## 只改视觉/音效节点；绝不改 CollisionShape2D / AtkArea / SpikeColl / Defend / PlayerConfig 数值。
## 音效规则：每个角色一个专用播放器；每次触发先 stop() 再从 0 play()（不叠音、不回声）。

const CHARACTER_VISUAL_DEFAULTS := {
	"body": "%Sprite2D",
	"outline": "%Outline",
	"attack_fx": "%SpikeSprite",
	"accessory": "%AccessoryNode",
	"trail": ["%TailLine", "%TailLineOutline"],
	"defend": ["%Defend", "%DefendPolygon"],
}
const BALL_VISUAL_DEFAULTS := {
	"body": "Sprite2D",
	"tail": "Tail/TailLine",
	"tail_outline": "Tail/TailOutline",
	"target": "Tail/TargetPosition",
	"shoot_line": ["ShootLine/ShootLineLow", "ShootLine/ShootLineHigh"],
}
const BALL_AUDIO_DEFAULTS := {
	"get_ball": "GetBall",
	"pass": "PassBall",
	"shoot": "ShootBall",
	"down": "DownBall",
}

var applied := false
var target: Node = null
var scope := "character"
var pack: Dictionary = {}
var manifest: Dictionary = {}
var cache_dir := ""
var visual_slots: Dictionary = {}
var audio_slots: Dictionary = {}
var anims: Dictionary = {}
var slot_nodes: Dictionary = {}
var frames: Dictionary = {}
var audio_streams: Dictionary = {}
var overlay: Sprite2D = null
var fx_overlay: Sprite2D = null
var audio_player: AudioStreamPlayer = null
var state := "idle"
var frame_i := 0
var frame_t := 0.0
var _saved_nodes: Dictionary = {}
var _connections: Array = []
var _suppress_attack := false
var _suppress_pass := false
var _suppress_shoot := false
var _attack_played := false
var _attack_pending := false
var _pass_muted := false
var _saved_pass_stream: AudioStream = null
var _ball_audio_nodes: Dictionary = {}
var _ball_frames: Array = []
## 0.72.10 完美格挡：原版身体闪光打在已被皮肤隐藏的 %Sprite2D 上，且皮肤 overlay 的 z=100 会盖住官方 PerfectLine。
## 因此记下 overlay 原始自调制色，监听官方 on_perfect_block_result 在皮肤上重放同款金/灰闪光，并在应用期间提高官方描边层级。
var _overlay_base_self_modulate: Color = Color.WHITE
var _perfect_flash_tween: Tween = null
## 0.73.0：默认 Glow 成功时官方改 %Defend.modulate=2.6→白，且官方 _clear_perfect_outline() 会把 modulate 复位白。
## 记下 %Defend 与皮肤自定义的 defend 着色；仅当皮肤确实自定义了非白 modulate 时，在官方发光结束/被复位后补回，
## 不干扰官方 Glow 本身。奶蛙自带皮肤未自定义 defend 颜色，此保护对其透明，仅保护通用 SkinTransceiver 皮肤。
var _defend_node: CanvasItem = null
var _defend_custom_modulate: Color = Color.WHITE
var _defend_has_custom_modulate := false


func apply(t: Node, sc: String, p: Dictionary) -> bool:
	if t == null or not is_instance_valid(t):
		return false
	target = t
	scope = sc
	pack = p
	manifest = p.get("manifest", {})
	cache_dir = str(p.get("cache_dir", ""))
	visual_slots = manifest.get("visual_slots", {})
	audio_slots = manifest.get("audio_slots", {})
	anims = manifest.get("anims", {})
	slot_nodes = manifest.get("slot_nodes", {})
	if not (visual_slots is Dictionary):
		visual_slots = {}
	if not (audio_slots is Dictionary):
		audio_slots = {}
	if not (anims is Dictionary):
		anims = {}
	if not (slot_nodes is Dictionary):
		slot_nodes = {}
	_load_assets()
	if scope == "ball":
		_apply_ball()
	else:
		_apply_character()
	applied = true
	set_process(true)
	_update_visual()
	return true


func cleanup() -> void:
	set_process(false)
	if _perfect_flash_tween != null and _perfect_flash_tween.is_valid():
		_perfect_flash_tween.kill()
	_perfect_flash_tween = null
	_defend_node = null
	_defend_has_custom_modulate = false
	for pair in _connections:
		var sig = pair[0]
		var cb = pair[1]
		if sig is Signal and sig.is_connected(cb):
			sig.disconnect(cb)
	_connections.clear()
	for node in _saved_nodes:
		if is_instance_valid(node):
			_restore_node(node, _saved_nodes[node])
	_saved_nodes.clear()
	for node in _ball_audio_nodes:
		if is_instance_valid(node):
			var old = _ball_audio_nodes[node]
			if old != null and old is AudioStream:
				node.stream = old
			_remove_meta(node)
	_ball_audio_nodes.clear()
	if is_instance_valid(overlay):
		overlay.queue_free()
	overlay = null
	if is_instance_valid(fx_overlay):
		fx_overlay.queue_free()
	fx_overlay = null
	if is_instance_valid(audio_player):
		audio_player.stop()
		audio_player.queue_free()
	audio_player = null
	applied = false


func has_audio_override(slot: String) -> bool:
	if audio_slots.has(slot):
		return true
	if scope == "character" and slot == "pass":
		return audio_slots.has("set") or audio_slots.has("receive")
	return false


func suppress_atk_effect() -> bool:
	return _suppress_attack


func suppress_pass_audio() -> bool:
	return _suppress_pass


func suppress_shoot_audio() -> bool:
	return _suppress_shoot


func _load_assets() -> void:
	frames.clear()
	audio_streams.clear()
	for state_name in anims:
		var a = anims[state_name]
		if not (a is Dictionary):
			continue
		var arr: Array = []
		var fr = a.get("frames", [])
		if fr is Array:
			for f in fr:
				var tex := _load_texture(str(f))
				if tex != null:
					arr.append(tex)
		if not arr.is_empty():
			frames[str(state_name)] = arr
	for slot in audio_slots:
		var a = audio_slots[slot]
		if a is Dictionary:
			var st := _load_audio(str(a.get("file", "")))
			if st != null:
				audio_streams[str(slot)] = st


func _load_texture(rel: String) -> Texture2D:
	var files = pack.get("files", {})
	if not (files is Dictionary) or not files.has(rel):
		return null
	var b = files[rel]
	if not (b is PackedByteArray):
		return null
	var img := Image.new()
	var err := ERR_UNAVAILABLE
	var ext := rel.substr(rel.rfind(".") + 1).to_lower()
	match ext:
		"png": err = img.load_png_from_buffer(b)
		"webp": err = img.load_webp_from_buffer(b)
		"jpg", "jpeg": err = img.load_jpg_from_buffer(b)
	if err != OK:
		return null
	return ImageTexture.create_from_image(img)


func _load_audio(rel: String) -> AudioStream:
	if rel.is_empty() or cache_dir.is_empty():
		return null
	var path := cache_dir.path_join(rel)
	if not FileAccess.file_exists(path):
		return null
	var ext := rel.substr(rel.rfind(".") + 1).to_lower()
	match ext:
		"ogg": return AudioStreamOggVorbis.load_from_file(path)
		"mp3": return AudioStreamMP3.load_from_file(path)
		"wav": return AudioStreamWAV.load_from_file(path)
	return null


func _node(spec) -> Array:
	if spec is Array:
		var out: Array = []
		for s in spec:
			for n in _node(s):
				if n != null and is_instance_valid(n):
					out.append(n)
		return out
	if spec is String:
		var s := str(spec)
		if s.is_empty() or target == null:
			return []
		var n: Node = target.get_node_or_null(s)
		if n == null and not s.begins_with("%"):
			n = target.find_child(s.get_file(), true, false)
		return [n] if n != null else []
	return []


func _slot_nodes(slot: String, defaults: Dictionary) -> Array:
	if slot_nodes.has(slot):
		return _node(slot_nodes[slot])
	return _node(defaults.get(slot, ""))


func _save_node(n: Node) -> void:
	if not is_instance_valid(n) or _saved_nodes.has(n):
		return
	# 0.73：%AtkAudio 为 MoreAudio（纯 AudioStreamPlayer，不是 CanvasItem），没有 visible/modulate；
	# 只保存节点实际拥有的属性，避免套皮肤时对音频节点报 Invalid access。
	var d: Dictionary = {}
	if "visible" in n:
		d["visible"] = n.visible
	if "modulate" in n:
		d["modulate"] = n.modulate
	if "texture" in n:
		d["texture"] = n.texture
	if "scale" in n:
		d["scale"] = n.scale
	if "self_modulate" in n:
		d["self_modulate"] = n.self_modulate
	if "z_index" in n:
		d["z_index"] = n.z_index
	if "z_as_relative" in n:
		d["z_as_relative"] = n.z_as_relative
	if "stream" in n:
		d["stream"] = n.stream
	_saved_nodes[n] = d


func _restore_node(n: Node, d: Dictionary) -> void:
	if not is_instance_valid(n):
		return
	if d.has("visible") and "visible" in n:
		n.visible = d["visible"]
	if d.has("modulate") and "modulate" in n:
		n.modulate = d["modulate"]
	if d.has("texture") and "texture" in n:
		n.texture = d["texture"]
	if d.has("scale") and "scale" in n:
		n.scale = d["scale"]
	if d.has("self_modulate") and "self_modulate" in n:
		n.self_modulate = d["self_modulate"]
	if d.has("z_index") and "z_index" in n:
		n.z_index = d["z_index"]
	if d.has("z_as_relative") and "z_as_relative" in n:
		n.z_as_relative = d["z_as_relative"]
	if d.has("stream") and "stream" in n:
		n.stream = d["stream"]
	_remove_meta(n)


func _set_meta(n: Node) -> void:
	if is_instance_valid(n):
		n.set_meta("_skin_suppress", true)


func _remove_meta(n: Node) -> void:
	if is_instance_valid(n):
		n.remove_meta("_skin_suppress")


func _vec2(v, def: Vector2 = Vector2.ZERO) -> Vector2:
	if v is Array and v.size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	if v is Vector2:
		return v
	if typeof(v) in [TYPE_INT, TYPE_FLOAT]:
		return Vector2(float(v), float(v))
	return def


func _color(v) -> Color:
	if v is Color:
		return v
	if v is String:
		return Color.from_string(v, Color.WHITE)
	if v is Array and v.size() >= 3:
		return Color(float(v[0]), float(v[1]), float(v[2]), float(v[3]) if v.size() > 3 else 1.0)
	return Color.WHITE


func _apply_character() -> void:
	var body_slot: Dictionary = visual_slots.get("body", {})
	var body_mode := str(body_slot.get("mode", ""))
	if body_mode.is_empty() and frames.has("idle"):
		body_mode = "anim"
		body_slot = {"mode": "anim", "anim": "idle"}
	var body_nodes := _slot_nodes("body", CHARACTER_VISUAL_DEFAULTS)
	if body_mode in ["anim", "texture"] and not body_nodes.is_empty():
		var body_node: Node = body_nodes[0]
		_save_node(body_node)
		body_node.visible = false
		overlay = Sprite2D.new()
		overlay.name = "SkinOverlay"
		overlay.z_index = 100
		target.add_child(overlay)
		overlay.position = _vec2(body_slot.get("offset", [0, 0]))
		overlay.scale = _vec2(body_slot.get("scale", [1, 1]), Vector2.ONE)
		if bool(body_slot.get("mirror_by_team", false)):
			var td := 1
			if target != null and target.get("team_dir") != null:
				td = int(target.team_dir)
			if td < 0:
				overlay.scale.x = -overlay.scale.x
				overlay.position.x = -overlay.position.x
		if body_slot.has("modulate"):
			overlay.modulate = _color(body_slot["modulate"])
		elif body_slot.has("color"):
			overlay.self_modulate = _color(body_slot["color"])
		_overlay_base_self_modulate = overlay.self_modulate
		# 0.72.10：官方 PerfectLine 默认 z=0，皮肤 overlay z=100 会把它盖住；只在套皮肤期间把官方线提到皮肤之上。
		var pl: CanvasItem = null
		var defend_node: Node = target.get_node_or_null("%Defend")
		if defend_node == null:
			defend_node = target.get_node_or_null("Defend")
		if defend_node != null:
			_save_node(defend_node)
			_defend_node = defend_node as CanvasItem
			_defend_has_custom_modulate = false
			pl = defend_node.get_node_or_null("%PerfectLine") as CanvasItem
			if pl == null:
				pl = defend_node.get_node_or_null("PerfectLine") as CanvasItem
		if pl != null:
			_save_node(pl)
			pl.z_as_relative = true
			pl.z_index = maxi(pl.z_index, 101)
		if body_mode == "texture":
			var tex := _load_texture(str(body_slot.get("file", "")))
			if tex != null:
				overlay.texture = tex
		# 只改 pack 明确包含的槽；未在 visual_slots 里出现的槽保持原版（不默认隐藏）。
	# outline / accessory 显式颜色/隐藏（未在 body 换皮时也生效）
	for slot in ["outline", "accessory"]:
		if not visual_slots.has(slot):
			continue
		var sv: Dictionary = visual_slots.get(slot, {})
		var m := str(sv.get("mode", "default"))
		for n in _slot_nodes(slot, CHARACTER_VISUAL_DEFAULTS):
			_save_node(n)
			if m == "hide":
				n.visible = false
			elif m == "color":
				n.modulate = _color(sv.get("color", sv.get("modulate", "#ffffff")))
	# attack_fx：取消原挥臂/刀光，或换成 anim 叠加
	var fx_slot: Dictionary = visual_slots.get("attack_fx", {})
	var fx_mode := str(fx_slot.get("mode", "default"))
	var fx_nodes := _slot_nodes("attack_fx", CHARACTER_VISUAL_DEFAULTS)
	if fx_mode in ["hide", "anim"]:
		for n in fx_nodes:
			_save_node(n)
			n.visible = false
		_suppress_attack = true
		if fx_mode == "anim" and frames.has(str(fx_slot.get("anim", ""))):
			fx_overlay = Sprite2D.new()
			fx_overlay.name = "SkinFxOverlay"
			fx_overlay.z_index = 101
			fx_overlay.visible = false
			target.add_child(fx_overlay)
			if not fx_nodes.is_empty():
				fx_overlay.position = fx_nodes[0].position + _vec2(fx_slot.get("offset", [0, 0]))
			else:
				fx_overlay.position = _vec2(fx_slot.get("offset", [0, 0]))
			fx_overlay.scale = _vec2(fx_slot.get("scale", [1, 1]), Vector2.ONE)
	elif fx_mode == "color":
		for n in fx_nodes:
			_save_node(n)
			n.modulate = _color(fx_slot.get("color", fx_slot.get("modulate", "#ffffff")))
	# trail / defend 可选隐藏/改色
	for slot in ["trail", "defend"]:
		if not visual_slots.has(slot):
			continue
		var sv: Dictionary = visual_slots.get(slot, {})
		var m := str(sv.get("mode", "default"))
		for n in _slot_nodes(slot, CHARACTER_VISUAL_DEFAULTS):
			_save_node(n)
			if m == "hide":
				n.visible = false
			elif m in ["color", "modulate"]:
				n.modulate = _color(sv.get("color", sv.get("modulate", "#ffffff")))
	if _defend_node != null and is_instance_valid(_defend_node) and visual_slots.has("defend"):
		var dv: Dictionary = visual_slots.get("defend", {})
		var dm := str(dv.get("mode", "default"))
		if dm in ["color", "modulate"]:
			_defend_has_custom_modulate = true
			_defend_custom_modulate = _defend_node.modulate
	# 角色音效
	if not audio_slots.is_empty():
		audio_player = AudioStreamPlayer.new()
		audio_player.name = "SkinAudio"
		target.add_child(audio_player)
		if audio_slots.has("attack"):
			_suppress_attack = true
			for n in _slot_nodes("attack", {"attack": "%AtkAudio"}):
				_save_node(n)
				if "stream" in n:
					n.stream = null
				_set_meta(n)
				if n.has_method("stop"):
					n.stop()
			# attack_fx 隐藏时也压原攻球音，避免“取消挥臂但原音还在”
		if audio_slots.has("set") or audio_slots.has("receive"):
			_suppress_pass = true
		if audio_slots.has("shoot"):
			_suppress_shoot = true
	# 信号
	_connect_signal("on_player_atk", _on_player_atk)
	_connect_signal("on_player_dig", _on_player_dig)
	_connect_signal("on_player_defend", _on_player_defend)
	_connect_signal("on_player_jump", _on_player_jump)
	_connect_signal("on_player_dash", _on_player_dash)
	_connect_signal("on_atk_over", _on_atk_over)
	_connect_signal("on_perfect_block_result", _on_perfect_block_result)
	if target != null:
		var ap = target.get_node_or_null("%AnimationPlayer")
		if ap != null and ap.has_signal("animation_started"):
			var sig2: Signal = ap.animation_started
			if not sig2.is_connected(_on_anim_started):
				sig2.connect(_on_anim_started)
				_connections.append([sig2, _on_anim_started])
	state = "idle"
	_set_state("idle")
	_attack_pending = false
	_attack_played = false


func _apply_ball() -> void:
	# body
	var body_slot: Dictionary = visual_slots.get("body", {})
	var body_mode := str(body_slot.get("mode", ""))
	if body_mode.is_empty() and frames.has("idle"):
		body_mode = "anim"
		body_slot = {"mode": "anim", "anim": "idle"}
	var body_nodes := _slot_nodes("body", BALL_VISUAL_DEFAULTS)
	if body_mode in ["anim", "texture"] and not body_nodes.is_empty():
		var bn: Node = body_nodes[0]
		_save_node(bn)
		bn.visible = false
		overlay = Sprite2D.new()
		overlay.name = "SkinBallOverlay"
		overlay.z_index = 100
		target.add_child(overlay)
		overlay.position = _vec2(body_slot.get("offset", [0, 0]))
		overlay.scale = _vec2(body_slot.get("scale", [1, 1]), Vector2.ONE)
		if body_slot.has("modulate"):
			overlay.modulate = _color(body_slot["modulate"])
		if body_mode == "texture":
			var tex := _load_texture(str(body_slot.get("file", "")))
			if tex != null:
				overlay.texture = tex
	# tail / tail_outline / target / shoot_line
	for slot in ["tail", "tail_outline"]:
		if not visual_slots.has(slot):
			continue
		var sv: Dictionary = visual_slots.get(slot, {})
		var m := str(sv.get("mode", "default"))
		for n in _slot_nodes(slot, BALL_VISUAL_DEFAULTS):
			_save_node(n)
			if m == "hide":
				n.visible = false
			elif m in ["color", "modulate"]:
				n.modulate = _color(sv.get("color", sv.get("modulate", "#ffffff")))
	var tgt_slot: Dictionary = visual_slots.get("target", {})
	if not tgt_slot.is_empty():
		for n in _slot_nodes("target", BALL_VISUAL_DEFAULTS):
			_save_node(n)
			var m := str(tgt_slot.get("mode", "default"))
			if m == "hide":
				n.visible = false
			else:
				if tgt_slot.has("texture") and "texture" in n:
					var t := _load_texture(str(tgt_slot.get("texture", "")))
					if t != null:
						n.texture = t
				if tgt_slot.has("color"):
					n.modulate = _color(tgt_slot["color"])
	var sl_slot: Dictionary = visual_slots.get("shoot_line", {})
	if not sl_slot.is_empty():
		var m := str(sl_slot.get("mode", "default"))
		for n in _slot_nodes("shoot_line", BALL_VISUAL_DEFAULTS):
			_save_node(n)
			if m == "hide":
				n.visible = false
			elif m in ["color", "modulate"]:
				n.modulate = _color(sl_slot.get("color", sl_slot.get("modulate", "#ffffff")))
	# ball audio
	for slot in audio_slots:
		var a = audio_slots[slot]
		if not (a is Dictionary):
			continue
		var st := _load_audio(str(a.get("file", "")))
		if st == null:
			continue
		for n in _slot_nodes(str(slot), BALL_AUDIO_DEFAULTS):
			if "stream" in n:
				_save_node(n)
				_ball_audio_nodes[n] = n.stream
				n.stream = st
	if audio_slots.has("pass") or audio_slots.has("shoot"):
		_suppress_pass = audio_slots.has("pass")
		_suppress_shoot = audio_slots.has("shoot")
	state = "idle"
	_set_state("idle")


func _connect_signal(sig_name: String, cb: Callable) -> void:
	if target == null or not target.has_signal(sig_name):
		return
	var sig: Signal = target.get(sig_name)
	if not sig.is_connected(cb):
		sig.connect(cb)
		_connections.append([sig, cb])


func _on_player_atk(_type = 0, _custom = false, _angle = Vector2.ZERO, _length = 0.0) -> void:
	# 触球瞬间：播放/重播笑声（不依赖动画起点）
	_attack_pending = true
	if _attack_played:
		return
	_play_attack_audio()
	var ball = RoundManager.ball if has_node("/root/RoundManager") else null
	if ball != null:
		if ball.get("shoot_ball") != null and ball.shoot_ball != null and is_instance_valid(ball.shoot_ball):
			ball.shoot_ball.stop()
		if ball.get("pass_ball_audio") != null and ball.pass_ball_audio != null and is_instance_valid(ball.pass_ball_audio):
			ball.pass_ball_audio.stop()


func _on_player_dig(_type = 0, _cancel = false, _angle = Vector2.ZERO, _length = 0.0) -> void:
	var ball = RoundManager.ball if has_node("/root/RoundManager") else null
	var ht := int(ball.hit_times) if ball != null else 0
	var s := "receive" if ht <= 1 else "set"
	if not frames.has(s) and not audio_slots.has(s):
		s = "set" if (frames.has("set") or audio_slots.has("set")) else "receive"
	_set_state(s)
	_play_audio(s)
	if ball != null and ball.get("pass_ball_audio") != null:
		var pba = ball.pass_ball_audio
		if pba != null and is_instance_valid(pba):
			# 本地原版“叮”声在信号之后才 play_rpc()；先静音这一帧，避免盖住奶蛙笑声，
			# 延迟到本帧末恢复（其他角色不受影响）。
			if not _pass_muted:
				_pass_muted = true
				_saved_pass_stream = pba.stream if "stream" in pba else null
				pba.set_meta("_skin_saved_volume_db", pba.volume_db)
				pba.volume_db = -80.0
				pba.stop()
				_restore_pass_volume.call_deferred(pba)


func _on_anim_started(anim_name: String = "") -> void:
	if scope != "character":
		return
	if anim_name == "Atk":
		# 动画起点只切动作；笑声等真正触球（on_player_atk 或 ball.atker==self）再播。
		_attack_played = false
		_attack_pending = true
		if state != "attack":
			_set_state("attack")


func _on_player_defend(on = false) -> void:
	if bool(on) and frames.has("defend"):
		_set_state("defend")
	elif not bool(on) and state == "defend":
		_set_state("idle")


## 0.72.10 完美格挡反馈：与 Player.play_perfect_block_feedback 的官方闪光同色同时长，但作用在皮肤 overlay 上。
## 成功金色 (1.0,0.84,0.25)，失败灰色 (0.35,0.35,0.4)；0.08s 达到闪光色、0.32s 回原色。
func _on_perfect_block_result(success: bool = false) -> void:
	if scope != "character" or not is_instance_valid(overlay):
		return
	if _perfect_flash_tween != null and _perfect_flash_tween.is_valid():
		_perfect_flash_tween.kill()
	overlay.self_modulate = _overlay_base_self_modulate
	_perfect_flash_tween = create_tween()
	var flash := Color(1.0, 0.84, 0.25) if success else Color(0.35, 0.35, 0.4)
	_perfect_flash_tween.tween_property(overlay, "self_modulate", flash, 0.08)
	_perfect_flash_tween.tween_property(overlay, "self_modulate", _overlay_base_self_modulate, 0.32)


func _on_player_jump(_value = 0.0) -> void:
	if frames.has("jump"):
		_set_state("jump")


func _on_player_dash(_dir = Vector2.ZERO) -> void:
	if frames.has("dash"):
		_set_state("dash")


func _on_atk_over(on = false) -> void:
	if not bool(on):
		_attack_played = false
		_attack_pending = false
		if state == "attack":
			_set_state("idle")
	elif bool(on):
		_attack_pending = false
		_set_state("idle")


func _set_state(s: String) -> void:
	var use := s
	if not frames.has(use) and use != "idle":
		if frames.has("idle"):
			use = "idle"
		elif not frames.is_empty():
			use = str(frames.keys()[0])
		else:
			use = ""
	if use.is_empty():
		return
	if use != state:
		state = use
		frame_i = 0
		frame_t = 0.0
	_update_visual()


func _anim_fps(s: String) -> float:
	var a = anims.get(s, {})
	if a is Dictionary:
		return maxf(1.0, float(a.get("fps", 8)))
	return 8.0


func _anim_loop(s: String) -> bool:
	var a = anims.get(s, {})
	if a is Dictionary:
		return bool(a.get("loop", s == "idle"))
	return s == "idle"


func _process(delta: float) -> void:
	if not applied:
		return
	_maintain_defend_modulate()
	if scope == "character" and _attack_pending and not _attack_played:
		# 远端/非主机没有 on_player_atk：用同步过来的 ball.atker 判断真正触球
		var ball = RoundManager.ball if has_node("/root/RoundManager") else null
		if ball != null and ball.get("atker") != null and ball.atker == target:
			_play_attack_audio()
	if frames.is_empty() or state.is_empty() or not frames.has(state):
		return
	var arr: Array = frames[state]
	if arr.is_empty():
		return
	frame_t += delta * _anim_fps(state)
	if frame_t >= 1.0:
		var steps := int(frame_t)
		frame_t -= steps
		frame_i += steps
		if frame_i >= arr.size():
			if _anim_loop(state):
				frame_i = frame_i % arr.size()
			else:
				frame_i = arr.size() - 1
				if state != "idle":
					_set_state("idle")
					return
		_update_visual()


## 0.73.0：皮肤若自定义了 %Defend 的 modulate，官方 Glow 会把 2.6→白，官方/回放清理还会直接复位白。
## 只等官方调制回到白色后再补回皮肤自定义色；因此不会截断官方 Glow 的 2.6 发光或淡出。
func _maintain_defend_modulate() -> void:
	if not _defend_has_custom_modulate or _defend_custom_modulate == Color.WHITE:
		return
	if _defend_node == null or not is_instance_valid(_defend_node):
		return
	if _defend_node.modulate != Color.WHITE:
		return
	_defend_node.modulate = _defend_custom_modulate


func _update_visual() -> void:
	if frames.is_empty() or state.is_empty() or not frames.has(state):
		return
	var arr: Array = frames[state]
	if arr.is_empty():
		return
	var tex: Texture2D = arr[clampi(frame_i, 0, arr.size() - 1)]
	if scope == "character":
		if is_instance_valid(overlay) and overlay.visible:
			overlay.texture = tex
		if is_instance_valid(fx_overlay):
			fx_overlay.visible = state == "attack"
			if fx_overlay.visible:
				fx_overlay.texture = tex
	else:
		if is_instance_valid(overlay):
			overlay.texture = tex


func _play_audio(slot: String) -> void:
	if not audio_streams.has(slot):
		return
	var st: AudioStream = audio_streams[slot]
	if is_instance_valid(audio_player):
		audio_player.stop()
		audio_player.stream = st
		audio_player.play()
		return
	# 球皮肤：直接替换节点 stream 后，触发时停掉再从头播
	var nodes := _slot_nodes(slot, BALL_AUDIO_DEFAULTS)
	for n in nodes:
		if n != null and is_instance_valid(n) and n.has_method("stop"):
			n.stop()
			if "stream" in n:
				n.stream = st
			if n.has_method("play"):
				n.play()


func _play_attack_audio() -> void:
	if _attack_played:
		return
	_play_audio("attack")
	_attack_played = true


func _restore_pass_volume(pba) -> void:
	if is_instance_valid(pba):
		if pba.has_meta("_skin_saved_volume_db"):
			pba.volume_db = float(pba.get_meta("_skin_saved_volume_db"))
			pba.remove_meta("_skin_saved_volume_db")
	_pass_muted = false
	_saved_pass_stream = null
