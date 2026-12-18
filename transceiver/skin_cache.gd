extends RefCounted
## 安全缓存：把校验过的皮肤包写到 user://skin_cache/<id>_<hash>/。
## 原子写；只接受白名单相对路径；不执行任何内容。

const ROOT := "user://skin_cache"


static func _safe_id(id: String) -> String:
	var out := ""
	for ch in id:
		if ch in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-":
			out += ch
		else:
			out += "_"
	if out.is_empty():
		out = "skin"
	return out.substr(0, 80)


static func _safe_hash(h: String) -> String:
	var out := ""
	for ch in h.to_lower():
		if ch in "0123456789abcdef":
			out += ch
	return out.substr(0, 64)


static func path_for(id: String, hash: String) -> String:
	return ROOT.path_join(_safe_id(id) + "_" + _safe_hash(hash))


static func has(id: String, hash: String) -> bool:
	var p := path_for(id, hash)
	return DirAccess.dir_exists_absolute(p) and FileAccess.file_exists(p.path_join("skin.json"))


static func store(pack: Dictionary) -> String:
	if not bool(pack.get("ok", false)):
		return ""
	var id := str(pack.get("id", ""))
	var h := str(pack.get("hash", ""))
	if id.is_empty() or h.is_empty():
		return ""
	var manifest: Dictionary = pack.get("manifest", {})
	var files: Dictionary = pack.get("files", {})
	var target := path_for(id, h)
	if has(id, h):
		return target
	DirAccess.make_dir_recursive_absolute(ROOT)
	var stamp := str(Time.get_ticks_usec())
	var tmp := target + ".tmp" + stamp
	DirAccess.make_dir_recursive_absolute(tmp)
	for rel in files:
		var r := str(rel)
		if not _safe_rel(r):
			_rm_tree(tmp)
			return ""
		var out_path := tmp.path_join(r)
		DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		if f == null:
			_rm_tree(tmp)
			return ""
		f.store_buffer(files[rel])
		f.close()
	var mf := FileAccess.open(tmp.path_join("skin.json"), FileAccess.WRITE)
	if mf == null:
		_rm_tree(tmp)
		return ""
	mf.store_string(JSON.stringify(manifest, "\t"))
	mf.close()
	if DirAccess.dir_exists_absolute(target):
		_rm_tree(tmp)
		return target
	var err := DirAccess.rename_absolute(tmp, target)
	if err != OK:
		_rm_tree(tmp)
		return ""
	return target


static func _safe_rel(rel: String) -> bool:
	var r := rel.replace("\\", "/").strip_edges()
	if r.is_empty() or r.begins_with("/") or r.contains("..") or r.contains(":"):
		return false
	for part in r.split("/"):
		if part.is_empty() or part == "." or part == "..":
			return false
	return true


static func _rm_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for f in d.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	for sub in d.get_directories():
		_rm_tree(path.path_join(sub))
	DirAccess.remove_absolute(path)


static func load_pack(id: String, hash: String, pack_script = null) -> Dictionary:
	if not has(id, hash):
		return {"ok": false, "errors": ["not_in_cache"]}
	var p := path_for(id, hash)
	if pack_script == null:
		return {"ok": false, "errors": ["no_pack_script"]}
	var res: Dictionary = pack_script.load_dir(p)
	if not bool(res.get("ok", false)):
		return res
	var m: Dictionary = res.get("manifest", {})
	if str(m.get("hash", "")) != hash:
		return {"ok": false, "errors": ["cache_hash_mismatch"]}
	res["cache_dir"] = p
	return res


static func remove(id: String, hash: String) -> bool:
	var p := path_for(id, hash)
	if not DirAccess.dir_exists_absolute(p):
		return false
	_rm_tree(p)
	return true


static func list_cached() -> Array:
	var out: Array = []
	var d := DirAccess.open(ROOT)
	if d == null:
		return out
	for name in d.get_directories():
		var p := ROOT.path_join(name)
		if FileAccess.file_exists(p.path_join("skin.json")):
			var f := FileAccess.open(p.path_join("skin.json"), FileAccess.READ)
			if f != null:
				var data = JSON.parse_string(f.get_as_text())
				f.close()
				if data is Dictionary:
					out.append({
						"id": str(data.get("id", "")), "hash": str(data.get("hash", "")),
						"scope": str(data.get("scope", "character")), "dir": p,
						"name": str(data.get("name", data.get("id", ""))),
					})
	return out


static func clear(only_unused: bool = true) -> void:
	var d := DirAccess.open(ROOT)
	if d == null:
		return
	for name in d.get_directories():
		_rm_tree(ROOT.path_join(name))
