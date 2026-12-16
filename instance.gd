class_name AppInstance
## Single-instance control channel: the running background app listens on a random
## localhost TCP port written (with a random token) to user://instance.json.

const FILE := "user://instance.json"


## Sends a command to the running instance. Returns its reply, or "" if none is running.
static func send(cmd: String, timeout_ms := 1500) -> String:
	if not FileAccess.file_exists(FILE):
		return ""
	var d = JSON.parse_string(FileAccess.get_file_as_string(FILE))
	if typeof(d) != TYPE_DICTIONARY:
		return ""
	var peer := StreamPeerTCP.new()
	if peer.connect_to_host("127.0.0.1", int(d.get("port", 0))) != OK:
		return ""
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < timeout_ms:
		peer.poll()
		var st := peer.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			break
		if st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
			return ""
		OS.delay_msec(10)
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return ""
	peer.put_data(("%s %s\n" % [str(d.get("token", "")), cmd]).to_utf8_buffer())
	var buf := ""
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < timeout_ms:
		peer.poll()
		var n := peer.get_available_bytes()
		if n > 0:
			var r: Array = peer.get_data(n)
			buf += (r[1] as PackedByteArray).get_string_from_utf8()
			if buf.find("\n") >= 0:
				break
		elif peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			break
		OS.delay_msec(10)
	peer.disconnect_from_host()
	return buf.strip_edges()


static func write_info(port: int, token: String) -> void:
	var f := FileAccess.open(FILE, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({"port": port, "token": token, "pid": OS.get_process_id()}))
	f.close()
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(ProjectSettings.globalize_path(FILE), FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)


static func clear_info() -> void:
	if FileAccess.file_exists(FILE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(FILE))
