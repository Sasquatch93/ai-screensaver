extends Control
## Fullscreen screensaver role (started as: <app> -- --saver). Hacking / terminal theme.
## Settings come from user://settings.json (see settings.gd) and are re-read live every 2 s.
## True fullscreen. A real mouse move (past a small jitter threshold, after a startup
## grace period), any key, or a click closes it. The outlined panels relocate to new
## random positions every 20-60 s with a quick glitch/fade.
## Auto-detects local AI servers (llama.cpp, Ollama, LM Studio, KoboldCpp, vLLM,
## OpenAI-compatible) via ai_detector.gd using read-only requests; never blocks or
## crashes if nothing is running.

const AIDetector := preload("res://ai_detector.gd")
const POLL_INTERVAL := 1.0
const REQUEST_TIMEOUT := 1.5
const INPUT_GRACE_SEC := 1.5  # ignore input right after launch
const PANEL_MARGIN := 24.0
const FONT_PATH := "res://fonts/PressStart2P-Regular.ttf"

const PALETTE := AppSettings.PALETTE

# Live settings (defaults; overridden by settings.json)
var mouse_exit_px := 24.0
var move_min_sec := 20.0
var move_max_sec := 60.0
var cfg := {
	"rain_speed": 1.0, "rain_density": 1.0, "rain_flicker": true, "color": "green", "font_size": 16,
	"move_min_sec": 20, "move_max_sec": 60, "show_status": true, "show_terminal": true,
	"mouse_exit_px": 24,
	"branches_enabled": true,
	"branch_frequency": 1.0,
	"typing_speed": 14.0,
	"ai_mode": "auto",
	"ai_url": "http://127.0.0.1:8080",
	"ai_backend": "auto",
	"privacy_demo": false,
	"allow_display_sleep": false,
	"color_mode": "single",
	"cycle_speed": 1.0,
	"column_colors": "palette",
	"head_mode": "auto",
	"head_color": "#ffffff",
	"reduce_flashing": false,
}
var _cfg_path := ""
var _cfg_mtime := -1
var _cfg_timer := 0.0
var _hud_timer := 0.0
var _privacy_seen := false
var _privacy_seen_init := false
var _ui_color := Color(0.10, 0.85, 0.25)
var _panel_styles: Array[StyleBoxFlat] = []
var _tint_timer := 0.0
const REDUCED_CYCLE_MAX := 0.5  # cycles per minute when reduced flashing is on
const TYPE_CPS := 45.0        # terminal typing speed, chars/second

@onready var rain: Control = $Rain
@onready var hud: Label = $Hud/Margin/Text

var font: Font
var ai: Node
var _quitting := false
var _start_sec := 0.0
var _loading := false

# Per-slot sampling for tokens/second: slot id -> {task, decoded, prompt, t}
var _prev := {}
var _gen_rate := -1.0
var _prompt_rate := -1.0
var _last_gen_rate := -1.0

# Status summary for the HUD
var _state := "CHECKING"    # CHECKING / ONLINE / OFFLINE / LOADING
var _activity := "UNKNOWN"  # IDLE / GENERATING / PROMPT / UNKNOWN
var _speed := ""
var _extra := ""
var _slots_busy := 0
var _slots_total := 0
var _gen_tokens := 0

# Fake terminal typing
var _lines: Array[String] = []
var _queue: Array[String] = []
var _typing := ""
var _typed := 0
var _type_acc := 0.0
var _pause := 0.8
var _script_i := 0
var _rng := RandomNumberGenerator.new()
const MAX_LINES := 15

const SCRIPT := [
	"> initializing neural uplink .......... [ OK ]",
	"> mounting /opt/core on /mnt/mind ..... [ OK ]",
	"> handshake with local inference ...... [ OK ]",
	"> scanning memory banks",
	"  bank 0x7FFE01A4 .... 0x7FFE09FC .... clean",
	"> loading attention kernels ........... [ OK ]",
	"> decrypting token stream ############# done",
	"> kv-cache integrity check ............ [ PASS ]",
	"> tracing inference graph",
	"  embed -> attn[0..n] -> moe_experts -> logits",
	"> enumerating processes",
	"user@node:~$ ps aux | grep inference",
	"  PID    PROC              STATE",
	"  ----   inference-server  LISTEN",
	"  ----   compositor        RUN",
	"> entropy pool ....................... 4096 bits",
	"> routing packets through hidden layers",
	"> checksum 0xDEADBEEF ................ [ OK ]",
	"> awaiting operator input_",
]


func _ready() -> void:
	_start_sec = Time.get_ticks_msec() / 1000.0
	_rng.randomize()
	Engine.max_fps = 30
	_setup_window()

	font = _load_pixel_font()
	for l in [hud]:
		l.add_theme_font_override("font", font)
		l.add_theme_constant_override("shadow_offset_x", 0)
		l.add_theme_constant_override("shadow_offset_y", 0)
		l.add_theme_constant_override("line_spacing", 6)
	hud.add_theme_constant_override("shadow_outline_size", 6)
	_cfg_path = AppSettings.path()
	get_window().title = Product.NAME
	_load_cfg(true)

	ai = AIDetector.new()
	add_child(ai)
	ai.updated.connect(_update_hud)
	_configure_ai()

	_setup_panels()
	_queue.append_array(SCRIPT)
	rain.data_provider = _next_line
	_update_hud()
	_maybe_show_warning()

	var adapter := RenderingServer.get_video_adapter_name()
	var api := RenderingServer.get_video_adapter_api_version()
	var scr := DisplayServer.window_get_current_screen()
	print("AI Screensaver: GPU = %s | API = %s | DRI_PRIME = %s | display = %s" % [adapter, api, OS.get_environment("DRI_PRIME"), DisplayServer.get_name()])
	print("AI Screensaver: screen %s usable %s" % [DisplayServer.screen_get_size(scr), DisplayServer.screen_get_usable_rect(scr)])
	print("AI Screensaver: window size %s pos %s mode %d borderless %s" % [DisplayServer.window_get_size(), DisplayServer.window_get_position(), DisplayServer.window_get_mode(), DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_BORDERLESS)])
	get_tree().create_timer(1.5).timeout.connect(func() -> void:
		print("AI Screensaver: window later size %s pos %s mode %d borderless %s" % [DisplayServer.window_get_size(), DisplayServer.window_get_position(), DisplayServer.window_get_mode(), DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_BORDERLESS)])
	)


func _load_pixel_font() -> Font:
	# Load the imported font resource (works from the exported .pck; the raw .ttf isn't packed).
	var res = load(FONT_PATH)
	var ff: FontFile = (res as FontFile).duplicate() if res is FontFile else null
	if ff == null:
		push_warning("AI Screensaver: could not load pixel font %s, using fallback" % FONT_PATH)
		var sf := SystemFont.new()
		sf.font_names = PackedStringArray(["DejaVu Sans Mono", "monospace"])
		return sf
	ff.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	ff.hinting = TextServer.HINTING_NONE
	ff.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	ff.allow_system_fallback = false
	var missing := 0
	for ch in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ@#$%&*+=<>?/|{}[]:;!abcz.-_":
		if not ff.has_char(ch.unicode_at(0)):
			missing += 1
	print("AI Screensaver: font = %s (%s), missing glyphs in test set: %d" % [ff.get_font_name(), FONT_PATH.get_file(), missing])
	return ff


func _load_cfg(force: bool) -> void:
	if not FileAccess.file_exists(_cfg_path):
		if force:
			_apply_cfg()
		return
	var mt := FileAccess.get_modified_time(_cfg_path)
	if not force and mt == _cfg_mtime:
		return
	_cfg_mtime = mt
	var txt := FileAccess.get_file_as_string(_cfg_path)
	var data = JSON.parse_string(txt)
	if typeof(data) == TYPE_DICTIONARY:
		for k in cfg.keys():
			if data.has(k):
				cfg[k] = data[k]
		print("AI Screensaver: settings loaded %s" % JSON.stringify(cfg))
	_apply_cfg()


func _apply_cfg() -> void:
	var fs := clampi(int(cfg.font_size), 8, 48)
	var ui := 16 if fs >= 16 else 8  # Press Start 2P is crisp at multiples of 8; 16 keeps panels on screen
	var col: Color = AppSettings.resolve_color(cfg.color)
	_ui_color = col
	mouse_exit_px = clampf(float(cfg.mouse_exit_px), 2.0, 400.0)
	move_min_sec = clampf(float(cfg.move_min_sec), 5.0, 600.0)
	move_max_sec = maxf(move_min_sec, clampf(float(cfg.move_max_sec), 5.0, 600.0))
	rain.configure(font, fs, clampf(float(cfg.rain_speed), 0.1, 5.0), clampf(float(cfg.rain_density), 0.05, 2.0), col)
	rain.configure_branches(bool(cfg.branches_enabled), float(cfg.branch_frequency), float(cfg.typing_speed))
	var reduce := bool(cfg.get("reduce_flashing", false))
	rain.configure_reduce_flashing(reduce)
	rain.configure_fade(str(cfg.get("branch_fade", "flicker")))
	rain.rain_flicker = bool(cfg.get("rain_flicker", true))
	rain.configure_content(str(cfg.get("branch_content", "mixed")), float(cfg.get("branch_data_ratio", 0.4)))
	var hc := str(cfg.get("head_color", "#ffffff"))
	rain.configure_head(str(cfg.get("head_mode", "auto")), Color.html(hc) if Color.html_is_valid(hc) else Color.WHITE)
	var cyc := float(cfg.get("cycle_speed", 1.0))
	if reduce:
		cyc = minf(cyc, REDUCED_CYCLE_MAX)  # slow color changes only
	rain.configure_colors(str(cfg.get("color_mode", "single")), cyc, str(cfg.get("column_colors", "palette")))

	hud.add_theme_font_size_override("font_size", ui)
	hud.add_theme_color_override("font_shadow_color", Color(col, 0.45))
	# fixed panel sizes from font metrics so they don't resize as text changes
	var cw := font.get_string_size("M", HORIZONTAL_ALIGNMENT_LEFT, -1, ui).x
	var lh := font.get_height(ui) + 6
	hud.custom_minimum_size = Vector2(cw * 40, lh * 5)
	_panel_styles.clear()
	for panel in [$Hud]:
		var sb := StyleBoxFlat.new()
		_panel_styles.append(sb)
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.75)
		sb.border_color = Color(col, 0.55)
		sb.set_border_width_all(2)
		sb.content_margin_left = 4
		panel.add_theme_stylebox_override("panel", sb)
		panel.reset_size()
	DisplayServer.screen_set_keep_on(not bool(cfg.get("allow_display_sleep", false)))
	$Hud.visible = bool(cfg.show_status)
	var privacy := bool(cfg.get("privacy_demo", false))
	if _privacy_seen != privacy:
		if _privacy_seen_init:
			# drop queued/typed lines so an earlier real model name can't linger on screen
			_queue.clear()
			_queue.append_array(SCRIPT)
			if rain != null:
				rain.clear_branches()
		_privacy_seen = privacy
		_privacy_seen_init = true
	_configure_ai()
	if not _panels.is_empty():
		_place_all_random()  # sizes may have changed; re-place without overlap
	_update_hud()


func _clamp_on_screen(p: Control) -> void:
	var vp := get_viewport_rect().size
	p.position.x = clampf(p.position.x, PANEL_MARGIN, maxf(PANEL_MARGIN, vp.x - p.size.x - PANEL_MARGIN))
	p.position.y = clampf(p.position.y, PANEL_MARGIN, maxf(PANEL_MARGIN, vp.y - p.size.y - PANEL_MARGIN))


func _want_exclusive() -> bool:
	# macOS: exclusive mode avoids the Spaces animation and hides the menu bar and Dock.
	return OS.get_environment("AISS_EXCLUSIVE") == "1" or OS.get_name() == "macOS"


## Hide the pointer while the screensaver is showing. Only this process hides it, so the
## cursor returns as soon as the screensaver exits. Settings window and tray are untouched.
var _blank_cursor: ImageTexture
var _blank_applied := false
var _cursor_timer := 0.0
var _pointer_inside := false
var _motion_count := 0
var _first_motion_hidden := false


func _hide_cursor(reason := "") -> void:
	if _quitting or _warning_open:
		return
	if _blank_cursor == null:
		var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		_blank_cursor = ImageTexture.create_from_image(img)
	if _use_blank_cursor():
		# Wayland: Godot hides the cursor by attaching an empty buffer to its cursor
		# surface, which COSMIC does not treat as hidden. A fully transparent cursor
		# image hides it reliably. Setting it again re-sends it with the current
		# pointer-enter serial, so it also works once the pointer enters the window.
		if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		if not _blank_applied:
			# First time only: clear any custom cursor, which resets the compositor's
			# cursor-shape state (set_shape shows the default arrow). After that just
			# re-send the transparent image, so nothing flashes the arrow back.
			for shape in [Input.CURSOR_ARROW, Input.CURSOR_IBEAM, Input.CURSOR_POINTING_HAND, Input.CURSOR_CROSS, Input.CURSOR_WAIT]:
				Input.set_custom_mouse_cursor(null, shape)
			_blank_applied = true
		for shape in [Input.CURSOR_ARROW, Input.CURSOR_IBEAM, Input.CURSOR_POINTING_HAND, Input.CURSOR_CROSS, Input.CURSOR_WAIT]:
			Input.set_custom_mouse_cursor(_blank_cursor, shape, Vector2.ZERO)
	else:
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	_cursor_log("hide applied (%s): mode=%d (%s) pointer_inside=%s motions=%d" % [reason, Input.mouse_mode, "transparent cursor" if _use_blank_cursor() else "hidden mode", str(_pointer_inside), _motion_count])


func _use_blank_cursor() -> bool:
	return OS.get_name() == "Linux" and DisplayServer.get_name() == "Wayland"


func _cursor_log(msg: String) -> void:
	var f := FileAccess.open("user://logs/cursor.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://logs/cursor.log") else FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line("%s %s" % [Time.get_time_string_from_system(), msg])
	f.close()


func _notification(what: int) -> void:
	if _quitting:
		return
	match what:
		NOTIFICATION_WM_MOUSE_ENTER:
			_pointer_inside = true
			_cursor_log("mouse enter")
			_hide_cursor("mouse enter")
		NOTIFICATION_WM_MOUSE_EXIT:
			_pointer_inside = false
			_cursor_log("mouse exit")
		NOTIFICATION_APPLICATION_FOCUS_IN, NOTIFICATION_WM_WINDOW_FOCUS_IN, NOTIFICATION_APPLICATION_RESUMED:
			_hide_cursor("focus %d" % what)


func _setup_window() -> void:
	var win := get_window()
	win.borderless = true
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, true)
	# Real fullscreen so desktop panels are covered. Exclusive fullscreen can be
	# requested with AI_SCREENSAVER_EXCLUSIVE=1.
	if _want_exclusive():
		win.mode = Window.MODE_EXCLUSIVE_FULLSCREEN
	else:
		win.mode = Window.MODE_FULLSCREEN
	if OS.get_name() == "Windows" or OS.get_name() == "macOS":
		win.unfocusable = false
		win.move_to_foreground()
		win.grab_focus()
	_hide_cursor()
	# Re-apply a few times while the window is being mapped, and periodically in case
	# the compositor shows the pointer again.
	var cf := FileAccess.open("user://logs/cursor.log", FileAccess.WRITE)
	if cf != null:
		cf.store_line("---- %s screensaver start (%s, display %s)" % [Time.get_datetime_string_from_system(false, true), OS.get_name(), DisplayServer.get_name()])
		cf.close()
	var w := get_window()
	w.mouse_entered.connect(func() -> void:
		_pointer_inside = true
		_cursor_log("window mouse_entered")
		_hide_cursor("mouse entered"))
	w.mouse_exited.connect(func() -> void:
		_pointer_inside = false
		_cursor_log("window mouse_exited"))
	w.focus_entered.connect(func() -> void: _hide_cursor("focus entered"))
	_hide_cursor.call_deferred("deferred")
	for t in [0.1, 0.3, 0.6, 1.0, 1.5, 2.0]:
		get_tree().create_timer(t).timeout.connect(_hide_cursor.bind("timer %.1f" % t))
	# Re-assert shortly after mapping in case the compositor ignored the first request.
	get_tree().create_timer(0.6).timeout.connect(func() -> void:
		if win.mode != Window.MODE_FULLSCREEN and win.mode != Window.MODE_EXCLUSIVE_FULLSCREEN:
			win.mode = Window.MODE_EXCLUSIVE_FULLSCREEN if _want_exclusive() else Window.MODE_FULLSCREEN
	)


# ---------------- moving panels ----------------

var _panels: Array[Control] = []
var _panel_timers: Array[float] = []
var _mouse_anchor := Vector2(-1, -1)
var _mouse_armed := false
var _travel := 0.0


func _setup_panels() -> void:
	_panels = [$Hud]
	for p in _panels:
		# switch to top-left anchored free positioning
		var r := p.get_global_rect()
		p.set_anchors_preset(Control.PRESET_TOP_LEFT, false)
		p.position = r.position
		p.size = r.size
		_panel_timers.append(_rng.randf_range(move_min_sec, move_max_sec))
	_place_all_random()


func _panel_rect_at(p: Control, pos: Vector2) -> Rect2:
	return Rect2(pos, p.size)


func _random_pos_for(p: Control, others: Array) -> Vector2:
	var vp := get_viewport_rect().size
	var max_x: float = max(PANEL_MARGIN, vp.x - p.size.x - PANEL_MARGIN)
	var max_y: float = max(PANEL_MARGIN, vp.y - p.size.y - PANEL_MARGIN)
	var best := Vector2(PANEL_MARGIN, PANEL_MARGIN)
	for attempt in 30:
		var cand := Vector2(_rng.randf_range(PANEL_MARGIN, max_x), _rng.randf_range(PANEL_MARGIN, max_y))
		var cr := _panel_rect_at(p, cand).grow(16.0)
		var ok := true
		for o in others:
			if o == p:
				continue
			if (o as Control).visible and cr.intersects((o as Control).get_global_rect()):
				ok = false
				break
		# also require a noticeable move from the current spot
		if ok and cand.distance_to(p.position) < 120.0 and attempt < 20:
			ok = false
		if ok:
			return cand
	return best


func _place_all_random() -> void:
	for p in _panels:
		p.position = _random_pos_for(p, _panels)


func _relocate(p: Control) -> void:
	var tw := create_tween()
	if bool(cfg.get("reduce_flashing", false)):
		# gentle fade out, move, gentle fade in: no flicker or glitch
		tw.tween_property(p, "modulate:a", 0.0, 0.8)
		tw.tween_callback(func() -> void:
			p.position = _random_pos_for(p, _panels)
		)
		tw.tween_property(p, "modulate:a", 1.0, 0.8)
		return
	# quick glitch/fade out, jump, glitch/fade in
	for i in 3:
		tw.tween_property(p, "modulate:a", 0.15, 0.05)
		tw.tween_property(p, "modulate:a", 0.7, 0.04)
	tw.tween_property(p, "modulate:a", 0.0, 0.12)
	tw.tween_callback(func() -> void:
		p.position = _random_pos_for(p, _panels)
	)
	tw.tween_property(p, "modulate:a", 1.0, 0.25)


func _panels_tick(delta: float) -> void:
	for i in _panels.size():
		_panel_timers[i] -= delta
		if _panel_timers[i] <= 0.0:
			_panel_timers[i] = _rng.randf_range(move_min_sec, move_max_sec)
			_relocate(_panels[i])


## Panels follow the rain's current color (cycle mode); cheap: only color overrides change.
func _tint_panels(col: Color) -> void:
	_ui_color = col
	hud.add_theme_color_override("font_shadow_color", Color(col, 0.45))
	for sb in _panel_styles:
		sb.border_color = Color(col, 0.55)
	_update_hud()


func _process(delta: float) -> void:
	if rain != null and rain.color_mode == "cycle":
		_tint_timer += delta
		if _tint_timer >= 0.1:
			_tint_timer = 0.0
			_tint_panels(rain.current_color())
	_hud_timer += delta
	if _hud_timer >= 1.0:
		_hud_timer = 0.0
		_update_hud()
	_panels_tick(delta)
	_cfg_timer += delta
	if _cfg_timer >= 2.0:
		_cfg_timer = 0.0
		_load_cfg(false)
	_mouse_tick()


# ---------------- fake terminal typing ----------------

func _next_line() -> String:
	if not _queue.is_empty():
		return _queue.pop_front()
	# After the intro script, mix canned lines with live status readouts.
	_script_i += 1
	if _script_i % 3 == 0:
		return _status_line()
	var s: String = SCRIPT[_rng.randi_range(3, SCRIPT.size() - 1)]
	return s


func _ai_name() -> String:
	if ai == null or ai.servers.is_empty():
		return "local AI"
	var p: Dictionary = ai.primary()
	var m := str(p.get("model", ""))
	if m == "":
		m = str(AIDetector.BACKEND_LABEL.get(str(p.get("backend", "")), "local AI"))
	if bool(cfg.get("privacy_demo", false)):
		return "NEURAL-MODEL"
	return AIDetector.shorten(m, 28)


func _status_line() -> String:
	var t := Time.get_time_string_from_system()
	if ai == null or ai.servers.is_empty():
		return "[%s] no local AI detected - scanning localhost" % t
	var p: Dictionary = ai.primary()
	var act := str(p.get("activity", ""))
	var spd := str(p.get("speed", ""))
	var name := _ai_name()
	if act == "GENERATING" or act == "BUSY":
		return "[%s] %s busy: %s%s" % [t, name, act.to_lower(), (", " + spd) if spd != "" else ""]
	if act == "PROCESSING PROMPT":
		return "[%s] %s ingesting prompt%s" % [t, name, (" " + spd) if spd != "" else ""]
	return "[%s] %s %s%s" % [t, name, act.to_lower(), (" " + str(p.get("extra", ""))) if str(p.get("extra", "")) != "" else ""]


# ---------------- HUD ----------------

func _configure_ai() -> void:
	if ai != null:
		ai.configure(str(cfg.get("ai_mode", "auto")), str(cfg.get("ai_url", "")), str(cfg.get("ai_backend", "auto")))


func _update_hud() -> void:
	var t := Time.get_datetime_dict_from_system()
	var hour: int = t.hour
	var ampm := "AM" if hour < 12 else "PM"
	var h12 := hour % 12
	if h12 == 0:
		h12 = 12
	var lines: Array = ai.summary_lines(26, bool(cfg.get("privacy_demo", false))) if ai != null else ["[scan] ...", "", ""]
	var line4 := "[clock] %d:%02d:%02d %s %04d-%02d-%02d" % [h12, t.minute, t.second, ampm, t.year, t.month, t.day]
	var out := ""
	for l in lines:
		if str(l) != "":
			out += str(l) + "\n"
	if ai != null and not ai.servers.is_empty():
		out += AIDetector.totals_line(ai.primary()) + "\n"
	hud.text = out + line4
	var col := _ui_color.lerp(Color.WHITE, 0.35)
	var busy: bool = ai != null and ai.is_busy()
	if ai != null and ai.servers.is_empty() and ai.scanned_once:
		col = _ui_color.lerp(Color.WHITE, 0.1)
		col.a = 0.8
	elif busy:
		col = _ui_color.lerp(Color.WHITE, 0.6)
	hud.add_theme_color_override("font_color", col)
	if rain != null:
		rain.activity = 1.0 if busy else 0.3


# ---------------- input ----------------

func _input(event: InputEvent) -> void:
	if _quitting or _warning_open:
		return  # the warning dialog handles its own buttons
	if event is InputEventMouseMotion:
		_motion_count += 1
		if not _first_motion_hidden or not _pointer_inside:
			_first_motion_hidden = true
			_pointer_inside = true
			_hide_cursor("motion %d" % _motion_count)
	var since_start := Time.get_ticks_msec() / 1000.0 - _start_sec
	if since_start < INPUT_GRACE_SEC:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		_quit("key")
	elif event is InputEventMouseButton and event.pressed:
		_quit("click")
	elif event is InputEventMouseMotion:
		_on_mouse_motion(event.position, (event as InputEventMouseMotion).relative)


func _on_mouse_motion(pos: Vector2, rel := Vector2.ZERO) -> void:
	# With a hidden cursor some backends still deliver relative deltas even if the
	# reported position does not move; track travel since the anchor as well.
	_travel += rel.length()
	var since_start := Time.get_ticks_msec() / 1000.0 - _start_sec
	if since_start < INPUT_GRACE_SEC:
		_mouse_anchor = pos  # keep re-anchoring during the grace period
		_travel = 0.0
		return
	if not _mouse_armed:
		_mouse_armed = true
		_mouse_anchor = pos
		_travel = 0.0
		return
	if pos.distance_to(_mouse_anchor) > mouse_exit_px or _travel > mouse_exit_px * 1.5:
		_quit("mouse move")


func _mouse_tick() -> void:
	# Arm the anchor once the grace period ends even if no motion event arrived.
	if not _mouse_armed and Time.get_ticks_msec() / 1000.0 - _start_sec >= INPUT_GRACE_SEC:
		_mouse_armed = true
		_mouse_anchor = get_viewport().get_mouse_position()
		_travel = 0.0
	_cursor_timer += get_process_delta_time()
	if _cursor_timer >= 1.0:
		_cursor_timer = 0.0
		_hide_cursor("tick")


func _quit(reason: String) -> void:
	_quitting = true
	if _use_blank_cursor():
		for shape in [Input.CURSOR_ARROW, Input.CURSOR_IBEAM, Input.CURSOR_POINTING_HAND, Input.CURSOR_CROSS, Input.CURSOR_WAIT]:
			Input.set_custom_mouse_cursor(null, shape)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_cursor_log("exit (%s)" % reason)
	print("AI Screensaver: exiting (%s)" % reason)
	get_tree().quit()


# ---------------- first-run photosensitivity warning ----------------

var _warning_open := false
var _warning_layer: CanvasLayer


func _maybe_show_warning() -> void:
	var s := AppSettings.load_settings()
	if bool(s.get("seizure_warning_seen", false)):
		return
	_warning_open = true
	_show_cursor_for_dialog()
	_warning_layer = CanvasLayer.new()
	_warning_layer.layer = 10
	add_child(_warning_layer)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.82)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_warning_layer.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_warning_layer.add_child(center)
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.02, 0.03, 0.02, 1.0)
	sb.border_color = Color(1.0, 0.75, 0.15)
	sb.set_border_width_all(3)
	sb.set_content_margin_all(28)
	panel.add_theme_stylebox_override("panel", sb)
	center.add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 18)
	panel.add_child(vb)
	var vp := get_viewport_rect().size
	var text_w := clampf(vp.x * 0.6, 480.0, 900.0)
	var parts := AppSettings.SEIZURE_WARNING.split("\n\n")
	var title := Label.new()
	title.text = parts[0]
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_override("font", font)
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color(1.0, 0.78, 0.2))
	vb.add_child(title)
	for i in range(1, parts.size()):
		var l := Label.new()
		l.text = parts[i]
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size = Vector2(text_w, 0)
		l.add_theme_font_override("font", font)
		l.add_theme_font_size_override("font_size", 16)
		l.add_theme_constant_override("line_spacing", 10)
		l.add_theme_color_override("font_color", Color(0.92, 0.95, 0.92))
		vb.add_child(l)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 24)
	vb.add_child(row)
	var ok := _warning_button("I understand")
	ok.pressed.connect(_warning_done.bind(false))
	row.add_child(ok)
	var red := _warning_button("Enable reduced flashing")
	red.pressed.connect(_warning_done.bind(true))
	row.add_child(red)
	ok.call_deferred("grab_focus")
	print("AI Screensaver: first-run photosensitivity warning shown")


func _warning_button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 48)
	b.add_theme_font_override("font", font)
	b.add_theme_font_size_override("font_size", 16)
	var n := StyleBoxFlat.new()
	n.bg_color = Color(0.05, 0.12, 0.06)
	n.border_color = Color(0.3, 1.0, 0.45)
	n.set_border_width_all(2)
	n.content_margin_left = 18
	n.content_margin_right = 18
	var h := n.duplicate() as StyleBoxFlat
	h.bg_color = Color(0.12, 0.3, 0.14)
	b.add_theme_stylebox_override("normal", n)
	b.add_theme_stylebox_override("hover", h)
	b.add_theme_stylebox_override("focus", h)
	b.add_theme_stylebox_override("pressed", h)
	b.add_theme_color_override("font_color", Color(0.6, 1.0, 0.65))
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_focus_color", Color.WHITE)
	return b


func _warning_done(reduce: bool) -> void:
	if not _warning_open:
		return
	var s := AppSettings.load_settings()
	s["seizure_warning_seen"] = true
	if reduce:
		s["reduce_flashing"] = true
	AppSettings.save_settings(s)
	_warning_open = false
	if _warning_layer != null:
		_warning_layer.queue_free()
		_warning_layer = null
	print("AI Screensaver: photosensitivity warning acknowledged%s" % (" (reduced flashing enabled)" if reduce else ""))
	# restart the exit grace period and re-hide the pointer
	_start_sec = Time.get_ticks_msec() / 1000.0
	_mouse_armed = false
	_travel = 0.0
	_hide_cursor("warning closed")
	_load_cfg(true)


func _show_cursor_for_dialog() -> void:
	if _use_blank_cursor():
		for shape in [Input.CURSOR_ARROW, Input.CURSOR_IBEAM, Input.CURSOR_POINTING_HAND, Input.CURSOR_CROSS, Input.CURSOR_WAIT]:
			Input.set_custom_mouse_cursor(null, shape)
		_blank_applied = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
