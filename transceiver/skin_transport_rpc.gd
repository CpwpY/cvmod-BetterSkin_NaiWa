extends Node
## 默认传输：Godot MultiplayerAPI 可靠 RPC。
## 正式接入游戏本体时，作者可实现同样的 send_to_peer/broadcast/packet_received 接口，
## 然后调用 SkinTransceiver.set_transport(adapter) 接到现有可靠通道（ServerProcessor/Local/Client/SteamClient）。

signal packet_received(kind: String, payload: Dictionary, from_peer: int)


func send_to_peer(peer_id: int, kind: String, payload: Dictionary) -> void:
	if peer_id <= 0:
		return
	if not is_inside_tree():
		return
	_recv_rpc.rpc_id(peer_id, kind, payload)


func broadcast(kind: String, payload: Dictionary) -> void:
	if not is_inside_tree() or multiplayer == null or not multiplayer.has_multiplayer_peer():
		return
	for pid in multiplayer.get_peers():
		_recv_rpc.rpc_id(int(pid), kind, payload)


@rpc("any_peer", "call_remote", "reliable")
func _recv_rpc(kind: String, payload: Dictionary) -> void:
	var from := 0
	if multiplayer != null:
		from = int(multiplayer.get_remote_sender_id())
	packet_received.emit(kind, payload, from)


func is_networked() -> bool:
	if not is_inside_tree() or multiplayer == null or not multiplayer.has_multiplayer_peer():
		return false
	return not multiplayer.get_peers().is_empty()


func is_host() -> bool:
	if not is_inside_tree() or multiplayer == null or not multiplayer.has_multiplayer_peer():
		return true
	return multiplayer.is_server()


func get_peers() -> Array:
	if not is_inside_tree() or multiplayer == null or not multiplayer.has_multiplayer_peer():
		return []
	return multiplayer.get_peers()
