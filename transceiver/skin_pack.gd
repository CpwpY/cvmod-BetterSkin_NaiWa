extends RefCounted
## 皮肤包（角色/球）的清单校验、文件清单、哈希计算。
## 纯数据：只允许 JSON + 图片 + 音频；绝不加载脚本/场景。

const SCHEMA := "cv_skin"
const VERSION := 1
const MAX_TOTAL := 12 * 1024 * 1024
const MAX_FILES := 64
const MAX_IMAGE := 2 * 1024 * 1024
const MAX_AUDIO := 2 * 1024 * 1024
const IMAGE_EXTS := ["png", "webp", "jpg", "jpeg"]
const AUDIO_EXTS := ["ogg", "mp3", "wav"]


static func scope_of(manifest: Dictionary) -> String:
	var s := str(manifest.get("scope", "character")).strip_edges().to_lower()
	if s != "ball":
		s = "character"
	return s


static func normalize_rel(rel: String) -> String:
	return rel.replace("\\", "/").strip_edges()


static func is_safe_rel(rel: String) -> bool:
	var r := normalize_rel(rel)
	if r.is_empty() or r.begins_with("/") or r.contains("..") or r.contains(":"):
		return false
	if r.begins_with("./"):
		r = r.substr(2)
	for part in r.split("/"):
		if part.is_empty() or part == "." or part == "..":
			return false
	return true


static func _ext(rel: String) -> String:
	var r := normalize_rel(rel)
	var i := r.rfind(".")
	if i < 0:
		return ""
	return r.substr(i + 1).to_lower()


static func is_image_rel(rel: String) -> bool:
	return is_safe_rel(rel) and _ext(rel) in IMAGE_EXTS


static func is_audio_rel(rel: String) -> bool:
	return is_safe_rel(rel) and _ext(rel) in AUDIO_EXTS


static func _valid_id(id: String) -> bool:
	if id.is_empty() or id.length() > 96:
		return false
	if id.begins_with("/") or id.ends_with("/") or id.contains(".."):
		return false
	var re := RegEx.new()
	re.compile("^[A-Za-z0-9_.\\-/]+$")
	return re.search(id) != null


static func _valid_vec(v) -> bool:
	if typeof(v) in [TYPE_INT, TYPE_FLOAT]:
		return true
	if not (v is Array) or v.size() < 2:
		return false
	return typeof(v[0]) in [TYPE_INT, TYPE_FLOAT] and typeof(v[1]) in [TYPE_INT, TYPE_FLOAT]


static func validate_manifest(manifest: Dictionary) -> Array:
	var errs: Array = []
	if str(manifest.get("schema", "")) != SCHEMA:
		errs.append("schema_mismatch")
	if int(manifest.get("version", 0)) != VERSION:
		errs.append("version_unsupported")
	var id := str(manifest.get("id", "")).strip_edges()
	if not _valid_id(id):
		errs.append("bad_id")
	var scope := str(manifest.get("scope", "character")).strip_edges().to_lower()
	if scope not in ["character", "ball"]:
		errs.append("bad_scope")
	if errs.size() > 0:
		return errs
	var anims = manifest.get("anims", {})
	if not (anims is Dictionary):
		errs.append("anims_not_dict")
		anims = {}
	for state in anims:
		var a = anims[state]
		if not (a is Dictionary):
			errs.append("anim_not_dict:" + str(state))
			continue
		var fr = a.get("frames", [])
		if not (fr is Array) or fr.is_empty():
			errs.append("anim_no_frames:" + str(state))
		else:
			for f in fr:
				if not is_image_rel(str(f)):
					errs.append("bad_frame:" + str(state) + ":" + str(f))
		if float(a.get("fps", 0)) <= 0.0:
			errs.append("bad_fps:" + str(state))
	var vs = manifest.get("visual_slots", {})
	if not (vs is Dictionary):
		errs.append("visual_slots_not_dict")
		vs = {}
	for slot in vs:
		var v = vs[slot]
		if not (v is Dictionary):
			errs.append("visual_slot_not_dict:" + str(slot))
			continue
		var mode := str(v.get("mode", "default"))
		if mode not in ["default", "hide", "anim", "texture", "color", "modulate"]:
			errs.append("bad_visual_mode:" + str(slot) + ":" + mode)
		if mode == "anim":
			if not anims.has(str(v.get("anim", ""))):
				errs.append("missing_anim:" + str(slot))
		if mode == "texture":
			if not is_image_rel(str(v.get("file", ""))):
				errs.append("bad_texture_file:" + str(slot))
		if v.has("scale") and not _valid_vec(v.get("scale")):
			errs.append("bad_scale:" + str(slot))
		if v.has("offset") and not _valid_vec(v.get("offset")):
			errs.append("bad_offset:" + str(slot))
	var aus = manifest.get("audio_slots", {})
	if not (aus is Dictionary):
		errs.append("audio_slots_not_dict")
		aus = {}
	for slot in aus:
		var a = aus[slot]
		if not (a is Dictionary):
			errs.append("audio_slot_not_dict:" + str(slot))
			continue
		if not is_audio_rel(str(a.get("file", ""))):
			errs.append("bad_audio_file:" + str(slot))
	var sn = manifest.get("slot_nodes", {})
	if not (sn is Dictionary):
		errs.append("slot_nodes_not_dict")
	return errs


static func manifest_files(manifest: Dictionary) -> Array:
	var out: Array = []
	var anims = manifest.get("anims", {})
	if anims is Dictionary:
		for state in anims:
			var a = anims[state]
			if a is Dictionary:
				var fr = a.get("frames", [])
				if fr is Array:
					for f in fr:
						var r := normalize_rel(str(f))
						if not out.has(r):
							out.append(r)
	var vs = manifest.get("visual_slots", {})
	if vs is Dictionary:
		for slot in vs:
			var v = vs[slot]
			if v is Dictionary and str(v.get("mode", "")) == "texture":
				var r := normalize_rel(str(v.get("file", "")))
				if r != "" and not out.has(r):
					out.append(r)
	var aus = manifest.get("audio_slots", {})
	if aus is Dictionary:
		for slot in aus:
			var a = aus[slot]
			if a is Dictionary:
				var r := normalize_rel(str(a.get("file", "")))
				if r != "" and not out.has(r):
					out.append(r)
	return out


static func sha256_hex(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func compute_hash(manifest: Dictionary, files: Dictionary) -> String:
	var m: Dictionary = manifest.duplicate(true)
	m.erase("hash")
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(JSON.stringify(m).to_utf8_buffer())
	ctx.update("\n".to_utf8_buffer())
	var keys: Array = files.keys()
	keys.sort()
	for k in keys:
		ctx.update((str(k) + ":").to_utf8_buffer())
		ctx.update((files[k] as PackedByteArray))
		ctx.update("\n".to_utf8_buffer())
	return ctx.finish().hex_encode()


static func _check_limits(manifest: Dictionary, files: Dictionary) -> Array:
	var errs: Array = []
	if files.size() > MAX_FILES:
		errs.append("too_many_files")
	var total := 0
	for rel in files:
		var r := str(rel)
		var b: PackedByteArray = files[rel]
		var sz := b.size()
		total += sz
		if is_image_rel(r):
			if sz > MAX_IMAGE:
				errs.append("image_too_large:" + r)
		elif is_audio_rel(r):
			if sz > MAX_AUDIO:
				errs.append("audio_too_large:" + r)
		else:
			errs.append("bad_file_type:" + r)
	if total > MAX_TOTAL:
		errs.append("pack_too_large")
	return errs


static func _build(root_path: String, manifest: Dictionary) -> Dictionary:
	var errs := validate_manifest(manifest)
	if errs.size() > 0:
		return {"ok": false, "errors": errs}
	var rels := manifest_files(manifest)
	if rels.size() > MAX_FILES:
		return {"ok": false, "errors": ["too_many_files"]}
	var files: Dictionary = {}
	var total := 0
	for rel in rels:
		var r := str(rel)
		if not is_safe_rel(r):
			return {"ok": false, "errors": ["unsafe_path:" + r]}
		var p := root_path.path_join(r)
		if not FileAccess.file_exists(p):
			return {"ok": false, "errors": ["missing_file:" + r]}
		var f := FileAccess.open(p, FileAccess.READ)
		if f == null:
			return {"ok": false, "errors": ["read_failed:" + r]}
		var b := f.get_buffer(f.get_length())
		f.close()
		files[r] = b
		total += b.size()
	var lim := _check_limits(manifest, files)
	if lim.size() > 0:
		return {"ok": false, "errors": lim}
	var h := compute_hash(manifest, files)
	var m: Dictionary = manifest.duplicate(true)
	m["hash"] = h
	return {
		"ok": true, "id": str(m["id"]), "scope": scope_of(m), "hash": h,
		"manifest": m, "files": files, "total_size": total, "cache_dir": "",
		"errors": [],
	}


static func load_dir(root_path: String) -> Dictionary:
	if root_path.is_empty() or not DirAccess.dir_exists_absolute(root_path):
		return {"ok": false, "errors": ["dir_not_found"]}
	var mp := root_path.path_join("skin.json")
	if not FileAccess.file_exists(mp):
		return {"ok": false, "errors": ["skin_json_not_found"]}
	var f := FileAccess.open(mp, FileAccess.READ)
	if f == null:
		return {"ok": false, "errors": ["skin_json_read_failed"]}
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if not (data is Dictionary):
		return {"ok": false, "errors": ["skin_json_invalid"]}
	return _build(root_path, data as Dictionary)


static func from_parts(manifest: Dictionary, files_in: Dictionary) -> Dictionary:
	var errs := validate_manifest(manifest)
	if errs.size() > 0:
		return {"ok": false, "errors": errs}
	var rels := manifest_files(manifest)
	var files: Dictionary = {}
	for rel in rels:
		var r := str(rel)
		if not files_in.has(r):
			return {"ok": false, "errors": ["missing_file:" + r]}
		var b = files_in[r]
		if not (b is PackedByteArray):
			return {"ok": false, "errors": ["bad_file_data:" + r]}
		files[r] = b
	var lim := _check_limits(manifest, files)
	if lim.size() > 0:
		return {"ok": false, "errors": lim}
	var h := compute_hash(manifest, files)
	var m: Dictionary = manifest.duplicate(true)
	m["hash"] = h
	var total := 0
	for r in files:
		total += (files[r] as PackedByteArray).size()
	return {
		"ok": true, "id": str(m["id"]), "scope": scope_of(m), "hash": h,
		"manifest": m, "files": files, "total_size": total, "cache_dir": "",
		"errors": [],
	}
