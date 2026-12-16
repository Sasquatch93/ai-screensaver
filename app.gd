extends Node
## Entry point. One binary plays several roles, chosen by user arguments (after "--"):
##   (none) or --background : tray icon + idle watcher. Linux runs this role headless and
##                            uses the bundled SNI helper (bin/linux/aiss-helper) for the
##                            tray and idle detection; Windows/macOS use StatusIndicator.
##   --saver                : the fullscreen screensaver (main.tscn)
##   --settings             : the settings window (settings_ui.tscn)
##   --start | --open-settings | --quit | --status : control a running instance.
## Launching again while running opens Settings.

const SAVER_SCENE := "res://main.tscn"
const SETTINGS_SCENE := "res://settings_ui.tscn"
const MENU_START := 0
const MENU_SETTINGS := 1
const MENU_PAUSE := 2
const MENU_QUIT := 4

var cfg := {}
var paused := false
var _tray_start_pending := false
var saver_pid := -1
var settings_pid := -1

var _args: PackedStringArray
var _cfg_mtime := -2
var _server: TCPServer
var _peers: Array = []
var _token := ""
var _helper := {}
var _helper_thread: Thread
var _helper_restarts := 0
var _lines: Array[String] = []
var _mutex := Mutex.new()
var _tray_ok := false
var _idle_backend := "none"
var _is_idle := false
var _timer_1s := 0.0
var _timer_cfg := 0.0
var _mac_poll := 0.0
var _gpu_desc := ""
var _quitting := false
var _log_file: FileAccess
var _status_indicator: StatusIndicator
var _menu: PopupMenu


func _has(a: String) -> bool:
	return a in _args


func _ready() -> void:
	_args = OS.get_cmdline_user_args()
	if _has("--saver") or _has("--settings"):
		_become_window_app()
		get_tree().change_scene_to_file.call_deferred(SAVER_SCENE if _has("--saver") else SETTINGS_SCENE)
		return
	var cmd := "settings"
	if _has("--start"):
		cmd = "start"
	elif _has("--open-settings"):
		cmd = "settings"
	elif _has("--quit"):
		cmd = "quit"
	elif _has("--status"):
		cmd = "status"
	elif _has("--background"):
		cmd = "ping"
	var reply := AppInstance.send(cmd)
	if reply != "":
		print("%s: %s" % [Product.NAME, reply])
		get_tree().quit()
		return
	if cmd == "quit" or cmd == "status":
		print("%s: not running" % Product.NAME)
		get_tree().quit()
		return
	if cmd == "start":
		# No tray instance running: run the screensaver directly, without starting a tray.
		print("%s: not running; starting the screensaver directly" % Product.NAME)
		if OS.get_name() == "Linux":
			GpuPrefs.apply_linux_env(bool(AppSettings.load_settings().get("prefer_low_power_gpu", true)))
		if OS.get_name() == "Linux" and DisplayServer.get_name() == "headless":
			var a := _base_args() + _display_args(true)
			_x11_prime_fix(a)
			a.append_array(["--fullscreen", "--max-fps", "30", "--", "--saver"])
			OS.execute(OS.get_executable_path(), a)  # wait, so the shortcut command lives as long as the saver
			get_tree().quit()
			return
		_become_window_app()
		get_tree().change_scene_to_file.call_deferred(SAVER_SCENE)
		return
	if OS.get_name() == "Linux" and DisplayServer.get_name() != "headless":
		# The background role needs no window on Linux: re-run headless.
		var extra := PackedStringArray(["--headless", "--", "--background"])
		if _has("--start"):
			extra.append("--start")
		OS.create_process(OS.get_executable_path(), _base_args() + extra)
		get_tree().quit()
		return
	_start_background()


# ------------------------------------------------------------------ roles

func _become_window_app() -> void:
	var win := get_window()
	win.unfocusable = false
	win.transparent = false


func _base_args() -> PackedStringArray:
	# When run from the editor binary, child processes need the project path.
	if OS.has_feature("editor"):
		return PackedStringArray(["--path", ProjectSettings.globalize_path("res://")])
	return PackedStringArray()


## Linux display driver. Settings and the tray stay on Wayland. The screensaver window
## uses XWayland on a Wayland session: on Wayland a client can only change the cursor
## with the serial of a wl_pointer.enter event, and COSMIC does not send that event when
## the window maps under a pointer that is not moving, so the cursor stayed visible.
## X11 sets the cursor per window without needing pointer focus. Set AISS_DISPLAY to
## override (wayland or x11).
func _display_args(saver := false) -> PackedStringArray:
	var a := PackedStringArray()
	if OS.get_name() == "Linux":
		var drv := OS.get_environment("AISS_DISPLAY")
		if drv == "":
			if OS.get_environment("WAYLAND_DISPLAY") == "":
				drv = "x11"
			else:
				drv = "x11" if saver else "wayland"
		a.append_array(["--display-driver", drv, "--rendering-driver", "opengl3"])
	return a


## XWayland + Mesa fails to allocate DRI3 buffers when the integrated GPU is picked with
## DRI_PRIME=1 ("dri3_alloc_render_buffer ... X error: 11", the window exits). Naming the
## integrated GPU by its driver (DRI_PRIME=amdgpu) works and keeps rendering off the
## NVIDIA card. Returns true if it changed the value.
func _x11_prime_fix(a: PackedStringArray) -> bool:
	if OS.get_name() != "Linux" or not a.has("x11"):
		return false
	if OS.get_environment("DRI_PRIME") != "1":
		return false
	for g in GpuPrefs.linux_gpus():
		if g.driver in ["amdgpu", "i915", "xe", "radeon"] and not g.boot_vga:
			OS.set_environment("DRI_PRIME", g.driver)
			return true
	return false


func _start_background() -> void:
	OS.low_processor_usage_mode = true
	OS.low_processor_usage_mode_sleep_usec = 100000
	Engine.max_fps = 10
	if DisplayServer.get_name() != "headless":
		var win := get_window()
		win.unfocusable = true
		win.size = Vector2i(1, 1)
		win.mode = Window.MODE_MINIMIZED
	DirAccess.make_dir_recursive_absolute(OS.get_user_data_dir().path_join("logs"))
	_log_file = FileAccess.open(OS.get_user_data_dir().path_join("logs/app.log"), FileAccess.WRITE)
	_log("%s %s starting (%s, display %s)" % [Product.NAME, Product.VERSION, OS.get_name(), DisplayServer.get_name()])
	_start_server()
	_load_cfg()
	match OS.get_name():
		"Linux", "FreeBSD":
			_start_linux_helper()
		"Windows":
			_start_status_indicator()
			_start_windows_idle()
		"macOS":
			_start_status_indicator()
			_idle_backend = "ioreg HIDIdleTime"
	if OS.get_name() == "Windows":
		_log(GpuPrefs.apply_windows(bool(cfg.prefer_low_power_gpu)))
	_write_status()
	get_tree().auto_accept_quit = false
	if _has("--start"):
		start_saver("launch")


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		if _server != null:
			pass  # background role: ignore window close; quit from the tray menu
		else:
			get_tree().quit()


func _log(msg: String) -> void:
	var line := "%s %s" % [Time.get_datetime_string_from_system(false, true), msg]
	print(line)
	if _log_file != null:
		_log_file.store_line(line)
		_log_file.flush()


func _load_cfg() -> void:
	var mt := AppSettings.mtime()
	if mt == _cfg_mtime:
		return
	var first := _cfg_mtime == -2
	_cfg_mtime = mt
	var old := cfg.duplicate()
	cfg = AppSettings.load_settings()
	if first and mt == -1:
		AppSettings.save_settings(cfg)
		_cfg_mtime = AppSettings.mtime()
	if not first:
		_log("settings reloaded")
	_send_idle_timeout()
	if OS.get_name() == "Windows" and not first and old.get("prefer_low_power_gpu") != cfg.prefer_low_power_gpu:
		_log(GpuPrefs.apply_windows(bool(cfg.prefer_low_power_gpu)))


func _idle_ms() -> int:
	if not bool(cfg.get("idle_enabled", true)):
		return 0
	return int(clampf(float(cfg.get("idle_minutes", 5.0)), 0.1, 1440.0) * 60000.0)


# ------------------------------------------------------------------ control server

func _start_server() -> void:
	_server = TCPServer.new()
	var err := _server.listen(0, "127.0.0.1")
	if err != OK:
		_log("control server failed (%d); single-instance checks disabled" % err)
		return
	var bytes := Crypto.new().generate_random_bytes(16)
	_token = bytes.hex_encode()
	AppInstance.write_info(_server.get_local_port(), _token)


func _poll_server() -> void:
	if _server == null or not _server.is_listening():
		return
	while _server.is_connection_available():
		_peers.append({"peer": _server.take_connection(), "buf": "", "t": Time.get_ticks_msec()})
	for p in _peers.duplicate():
		var peer: StreamPeerTCP = p.peer
		peer.poll()
		var n := peer.get_available_bytes()
		if n > 0:
			var r: Array = peer.get_data(n)
			p.buf += (r[1] as PackedByteArray).get_string_from_utf8()
		var nl: int = p.buf.find("\n")
		if nl >= 0:
			var parts: PackedStringArray = p.buf.substr(0, nl).strip_edges().split(" ", false)
			var reply := "denied"
			if parts.size() == 2 and parts[0] == _token:
				reply = _handle_command(parts[1])
			peer.put_data((reply + "\n").to_utf8_buffer())
			peer.disconnect_from_host()
			_peers.erase(p)
		elif Time.get_ticks_msec() - int(p.t) > 3000 or peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			peer.disconnect_from_host()
			_peers.erase(p)


func _handle_command(c: String) -> String:
	match c:
		"start":
			start_saver("command")
			return "starting screensaver"
		"settings":
			open_settings()
			return "opening settings"
		"pause":
			_set_paused(not paused)
			return "paused" if paused else "resumed"
		"quit":
			quit_app.call_deferred()
			return "quitting"
		"status", "ping":
			return JSON.stringify(_status())
	return "unknown command"


func _status() -> Dictionary:
	return {"running": saver_pid > 0, "paused": paused, "tray": _tray_ok, "idle_backend": _idle_backend,
		"idle_ms": _idle_ms(), "gpu": _gpu_desc, "version": Product.VERSION}


func _write_status() -> void:
	var f := FileAccess.open("user://status.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(_status()))
		f.close()


# ------------------------------------------------------------------ children

func start_saver(reason: String) -> void:
	if saver_pid > 0 and OS.is_process_running(saver_pid):
		return
	if reason == "tray" and OS.get_name() == "Linux" and not _tray_start_pending:
		# Let the tray menu / popup grab close before the fullscreen surface maps,
		# so the pointer can enter it and the hidden cursor takes effect.
		_tray_start_pending = true
		get_tree().create_timer(0.45).timeout.connect(func() -> void:
			_tray_start_pending = false
			start_saver("tray-delayed"))
		return
	if OS.get_name() == "Linux":
		_gpu_desc = GpuPrefs.apply_linux_env(bool(cfg.get("prefer_low_power_gpu", true)))
	var a := _base_args() + _display_args(true)
	if _x11_prime_fix(a):
		_gpu_desc = _gpu_desc.replace("DRI_PRIME=1", "DRI_PRIME=integrated driver name, XWayland")
	a.append_array(["--fullscreen", "--max-fps", "30", "--", "--saver"])
	saver_pid = _spawn_self(a)
	if OS.get_environment("DRI_PRIME") not in ["", "1"]:
		OS.set_environment("DRI_PRIME", "1")
	_log("saver: start (%s) pid %d %s" % [reason, saver_pid, _gpu_desc])
	_write_status()


func _spawn_self(a: PackedStringArray) -> int:
	if OS.get_name() == "macOS" and not OS.has_feature("editor"):
		return OS.create_instance(a)  # handles launching a second copy from inside the .app bundle
	return OS.create_process(OS.get_executable_path(), a)


func open_settings() -> void:
	if settings_pid > 0 and OS.is_process_running(settings_pid):
		_log("settings: already open")
		return
	var a := _base_args() + _display_args()
	a.append_array(["--windowed", "--resolution", "780x720", "--", "--settings"])
	settings_pid = _spawn_self(a)
	_log("settings: open pid %d" % settings_pid)


func _set_paused(p: bool) -> void:
	paused = p
	_log("idle trigger %s" % ("paused" if paused else "active"))
	_helper_send("paused %d" % (1 if paused else 0))
	if _menu != null:
		_menu.set_item_checked(_menu.get_item_index(MENU_PAUSE), paused)
	_write_status()


func _on_idle() -> void:
	if paused or not bool(cfg.get("idle_enabled", true)):
		return
	start_saver("idle")


func quit_app() -> void:
	if _quitting:
		return
	_quitting = true
	_log("quit requested")
	for pid in [saver_pid, settings_pid]:
		if pid > 0 and OS.is_process_running(pid):
			OS.kill(pid)
	_stop_helper()
	AppInstance.clear_info()
	if _server != null:
		_server.stop()
	_write_status()
	get_tree().quit()


func _process(delta: float) -> void:
	if _server == null:
		return
	_poll_server()
	_drain_helper()
	_timer_1s += delta
	if _timer_1s >= 1.0:
		_timer_1s = 0.0
		if saver_pid > 0 and not OS.is_process_running(saver_pid):
			_log("saver: exited")
			saver_pid = -1
			_write_status()
		if settings_pid > 0 and not OS.is_process_running(settings_pid):
			settings_pid = -1
	_timer_cfg += delta
	if _timer_cfg >= 2.0:
		_timer_cfg = 0.0
		_load_cfg()
	if OS.get_name() == "macOS":
		_mac_poll -= delta
		if _mac_poll <= 0.0:
			_mac_poll = 2.0
			_poll_mac_idle()


# ------------------------------------------------------------------ helpers (Linux tray+idle, Windows idle)

## Finds a bundled helper: next to the executable (Steam depot layout) or extracted from the pck.
func _tool_path(file: String, plat: String) -> String:
	var beside := OS.get_executable_path().get_base_dir().path_join(file)
	if not OS.has_feature("editor") and FileAccess.file_exists(beside):
		return beside
	var src := "res://bin/%s/%s" % [plat, file]
	var data := FileAccess.get_file_as_bytes(src)
	if data.is_empty():
		_log("helper %s not found in package" % file)
		return ""
	var dir := OS.get_user_data_dir().path_join("bin")
	DirAccess.make_dir_recursive_absolute(dir)
	var dst := dir.path_join(file)
	var same := false
	if FileAccess.file_exists(dst):
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_MD5)
		ctx.update(data)
		same = ctx.finish().hex_encode() == FileAccess.get_md5(dst)
	if not same:
		var f := FileAccess.open(dst, FileAccess.WRITE)
		if f == null:
			_log("cannot write helper to %s" % dst)
			return ""
		f.store_buffer(data)
		f.close()
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(dst, 493)  # 0755
	return dst


func _start_linux_helper() -> void:
	var path := _tool_path("aiss-helper", "linux")
	if path == "":
		return
	var a := PackedStringArray(["--name", Product.NAME, "--id", Product.SLUG, "--idle-ms", str(_idle_ms())])
	_spawn_helper(path, a)


func _start_windows_idle() -> void:
	var path := _tool_path("aiss-idle.exe", "windows")
	if path == "":
		return
	_idle_backend = "GetLastInputInfo"
	_spawn_helper(path, PackedStringArray())


func _spawn_helper(path: String, a: PackedStringArray) -> void:
	_helper = OS.execute_with_pipe(path, a, true)
	if _helper.is_empty():
		_log("helper failed to start: %s" % path.get_file())
		return
	_log("helper started: %s pid %d" % [path.get_file(), int(_helper.pid)])
	_helper_thread = Thread.new()
	_helper_thread.start(_reader.bind(_helper.stdio))
	_helper["path"] = path
	_helper["args"] = a


func _reader(stdio: FileAccess) -> void:
	while true:
		var line := stdio.get_line()
		if line == "":
			if stdio.get_error() != OK:
				break
			continue
		_mutex.lock()
		_lines.append(line)
		_mutex.unlock()
	_mutex.lock()
	_lines.append("__exit__")
	_mutex.unlock()


func _helper_send(line: String) -> void:
	if _helper.is_empty() or OS.get_name() != "Linux":
		return
	var f: FileAccess = _helper.stdio
	f.store_line(line)
	f.flush()


func _send_idle_timeout() -> void:
	_helper_send("idle-ms %d" % _idle_ms())


func _stop_helper() -> void:
	if _helper.is_empty():
		return
	var f: FileAccess = _helper.stdio
	f.store_line("quit")
	f.flush()
	var pid := int(_helper.pid)
	for i in 20:
		if not OS.is_process_running(pid):
			break
		OS.delay_msec(25)
	if OS.is_process_running(pid):
		OS.kill(pid)
	if _helper_thread != null:
		_helper_thread.wait_to_finish()
		_helper_thread = null
	_helper = {}


func _drain_helper() -> void:
	_mutex.lock()
	var lines := _lines.duplicate()
	_lines.clear()
	_mutex.unlock()
	for line in lines:
		_on_helper_line(line)


func _on_helper_line(line: String) -> void:
	if line == "__exit__":
		if _quitting:
			return
		_log("helper exited unexpectedly")
		if _helper_thread != null:
			_helper_thread.wait_to_finish()
			_helper_thread = null
		var path: String = _helper.get("path", "")
		var a: PackedStringArray = _helper.get("args", PackedStringArray())
		_helper = {}
		if path != "" and _helper_restarts < 5:
			_helper_restarts += 1
			if OS.get_name() == "Linux":
				a = PackedStringArray(["--name", Product.NAME, "--id", Product.SLUG, "--idle-ms", str(_idle_ms())])
			_spawn_helper(path, a)
			_helper_send("paused %d" % (1 if paused else 0))
		return
	if line.begins_with("idle ") and line.length() > 5 and line.substr(5).is_valid_int():
		_on_idle_ms(int(line.substr(5)))  # Windows helper: periodic idle time
		return
	match line:
		"idle":
			_is_idle = true
			_log("idle")
			_on_idle()
		"resumed":
			_is_idle = false
		"activate":
			open_settings()  # left click on the tray icon opens Settings
		"menu start":
			start_saver("tray")
		"menu settings":
			open_settings()
		"menu pause":
			_set_paused(not paused)
		"menu quit":
			quit_app()
		_:
			if line.begins_with("ready "):
				_tray_ok = line.find("tray=1") >= 0
				var i := line.find("idle=")
				_idle_backend = line.substr(i + 5) if i >= 0 else "none"
				_log("helper ready: tray %s, idle backend %s" % ["ok" if _tray_ok else "unavailable", _idle_backend])
				_write_status()
			elif line.begins_with("log "):
				_log("helper: " + line.substr(4))


func _on_idle_ms(ms: int) -> void:
	var limit := _idle_ms()
	if limit <= 0:
		_is_idle = false
		return
	if ms >= limit and not _is_idle:
		_is_idle = true
		_log("idle")
		_on_idle()
	elif ms < limit:
		_is_idle = false


func _poll_mac_idle() -> void:
	var out := []
	if OS.execute("/usr/sbin/ioreg", ["-c", "IOHIDSystem", "-d", "4", "-r", "-k", "HIDIdleTime"], out) != 0 or out.is_empty():
		return
	var s := str(out[0])
	var i := s.find("\"HIDIdleTime\" = ")
	if i < 0:
		return
	var num := s.substr(i + 16).get_slice("\n", 0).strip_edges()
	if num.is_valid_int():
		_on_idle_ms(int(int(num) / 1000000))  # nanoseconds -> ms


# ------------------------------------------------------------------ Windows/macOS tray

func _start_status_indicator() -> void:
	_menu = PopupMenu.new()
	_menu.add_item("Settings\u2026", MENU_SETTINGS)
	_menu.add_check_item("Pause idle trigger", MENU_PAUSE)
	_menu.add_separator()
	_menu.add_item("Quit %s" % Product.NAME, MENU_QUIT)
	_menu.id_pressed.connect(_on_menu_id)
	add_child(_menu)
	_status_indicator = StatusIndicator.new()
	_status_indicator.tooltip = Product.NAME
	_status_indicator.icon = load("res://icon.png")
	add_child(_status_indicator)
	_status_indicator.menu = _status_indicator.get_path_to(_menu)
	_tray_ok = true


func _on_menu_id(id: int) -> void:
	match id:
		MENU_START:
			start_saver("menu")
		MENU_SETTINGS:
			open_settings()
		MENU_PAUSE:
			_set_paused(not paused)
		MENU_QUIT:
			quit_app()
