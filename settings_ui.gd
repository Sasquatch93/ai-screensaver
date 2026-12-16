extends Control
## Settings window (its own process: <app> -- --settings). Same UI on every platform.
## Saving writes user://settings.json; the background app and a running screensaver
## pick changes up within ~2 seconds.

var cfg := {}
var w := {}
var _status: Label
var _tabs: TabContainer


func _ready() -> void:
	get_tree().root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	var win := get_window()
	win.title = "%s Settings" % Product.NAME
	win.borderless = false
	win.unfocusable = false
	win.min_size = Vector2i(620, 520)
	if win.mode != Window.MODE_WINDOWED:
		win.mode = Window.MODE_WINDOWED
	if win.size.x < 600 or win.size.y < 500:
		win.size = Vector2i(780, 720)
		var scr := DisplayServer.screen_get_usable_rect(win.current_screen)
		win.position = scr.position + (scr.size - win.size) / 2
	Engine.max_fps = 30
	OS.low_processor_usage_mode = true
	DisplayServer.screen_set_keep_on(false)
	cfg = AppSettings.load_settings()
	_build()


func _build() -> void:
	for c in get_children():
		c.queue_free()
	w.clear()
	var th := Theme.new()
	th.default_font_size = 15
	theme = th
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.08, 0.08)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 14)
	add_child(margin)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 10)
	margin.add_child(root)

	var title := Label.new()
	title.text = Product.NAME
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", Color(0.3, 1.0, 0.45))
	root.add_child(title)

	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_tabs)

	var g := _tab("Screensaver")
	_add_check(g, "Reduce flashing", "reduce_flashing")
	var warn_row := HBoxContainer.new()
	warn_row.add_theme_constant_override("separation", 10)
	var warn := Label.new()
	warn.text = "Warning: flickering lights and color changes may trigger seizures in people with photosensitive epilepsy."
	warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	warn.add_theme_color_override("font_color", Color(1.0, 0.78, 0.2))
	warn.add_theme_font_size_override("font_size", 13)
	warn_row.add_child(warn)
	_btn(warn_row, "View warning", _show_warning_popup)
	g.add_child(warn_row)
	g.add_child(Control.new())
	_add_note(g, "Reduce flashing: smooth branch fades, gentle panel fades without glitch, slow color cycling, a slow typing-cursor blink and a slow, gentle rain shimmer instead of flicker.")
	_add_check(g, "Show AI status readout", "show_status")
	_add_slider(g, "Rain speed", "rain_speed", 0.2, 3.0, 0.1)
	_add_slider(g, "Rain density", "rain_density", 0.1, 1.5, 0.1)
	_add_check(g, "Rain flicker", "rain_flicker")
	_add_note(g, "Rain flicker: waves of slow, classic-green drops with a white leading letter (about 1 in 5 drops) flicker like a dying light; the next wave starts only after the current one has fallen away. The leading letter stays mostly solid. With Reduce flashing it becomes a slow, gentle shimmer.")
	_add_option(g, "Color mode", "color_mode", [["single", "Single color"], ["cycle", "Color cycle (fade through hues)"], ["columns", "Per-column colors"]])
	_add_color(g, "Default color", "color")
	_add_spin(g, "Cycle speed (cycles per minute)", "cycle_speed", 0.1, 10.0, 0.1, true)
	_add_option(g, "Column colors", "column_colors", [["palette", "From palette"], ["random", "Random hues"]])
	_add_option(g, "Leading letter color", "head_mode", [["auto", "Auto contrast"], ["white", "White"], ["fixed", "Fixed color"], ["random", "Random per drop"]])
	_add_picker(g, "Leading letter fixed color", "head_color")
	_add_note(g, "The leading letter always stays clearly different from its own trail; colors that are too close are shifted automatically.")
	_add_spin(g, "Font size (px)", "font_size", 8, 48, 8)
	_add_check(g, "Typed side branches", "branches_enabled")
	_add_slider(g, "Branch frequency", "branch_frequency", 0.1, 4.0, 0.1)
	_add_option(g, "Branch content", "branch_content", [["random", "Random only"], ["mixed", "Mixed (default)"], ["data", "Data only"]])
	_add_slider(g, "Data share when mixed", "branch_data_ratio", 0.0, 1.0, 0.05)
	_add_option(g, "Branch fade style", "branch_fade", [["flicker", "Flicker (dying light)"], ["smooth", "Smooth"]])
	_add_spin(g, "Typing speed (chars/s)", "typing_speed", 2, 60, 1)
	_add_spin(g, "Panel move min (s)", "move_min_sec", 5, 600, 5)
	_add_spin(g, "Panel move max (s)", "move_max_sec", 5, 600, 5)
	_add_spin(g, "Mouse exit distance (px)", "mouse_exit_px", 2, 400, 2)
	_add_note(g, "Smaller mouse distance = exits on smaller movements. Any key or click also exits.")

	g = _tab("Local AI")
	_add_option(g, "AI detection", "ai_mode", [["auto", "Auto-detect"], ["manual", "Manual URL"]])
	_add_line(g, "Manual AI server URL", "ai_url", "http://127.0.0.1:8080")
	_add_option(g, "Backend type", "ai_backend", [["auto", "Auto"], ["llamacpp", "llama.cpp"], ["ollama", "Ollama"], ["openai", "OpenAI-compatible"]])
	_add_check(g, "Privacy/demo mode (hide model name)", "privacy_demo")
	_add_note(g, "Auto-detect checks localhost for llama.cpp (8080), Ollama (11434), LM Studio (1234), KoboldCpp (5001), text-generation-webui (5000) and vLLM (8000) with read-only requests. Privacy/demo mode shows a generic model name, for screenshots and recordings.")

	g = _tab("Idle & System")
	_add_check(g, "Start on idle", "idle_enabled")
	_add_spin(g, "Idle timeout (minutes)", "idle_minutes", 0.5, 240, 0.5, true)
	if OS.get_name() != "macOS":
		_add_check(g, "Prefer integrated / low-power GPU", "prefer_low_power_gpu")
	_add_check(g, "Let the display sleep while it runs", "allow_display_sleep")
	var st := _read_status()
	var lines := PackedStringArray()
	lines.append("Idle detection: %s" % str(st.get("idle_backend", "unknown (app not running)")))
	lines.append("Tray icon: %s" % ("active" if bool(st.get("tray", false)) else "not available"))
	if str(st.get("gpu", "")) != "":
		lines.append("Last GPU choice: %s" % str(st.gpu))
	_add_note(g, "\n".join(lines))
	_add_note(g, "Pause the idle trigger or quit from the tray icon menu. Left-clicking the tray icon opens Settings.")
	var sc := ""
	match OS.get_name():
		"Linux":
			sc = "Start the screensaver with a keyboard shortcut: add a custom shortcut in your desktop's keyboard settings that runs\n    " + "~/.local/bin/ai-screensaver" + " --start\n(or the app's executable with --start). If the tray app isn't running, the command starts the screensaver directly."
		"Windows":
			sc = "Start the screensaver with a shortcut: create a desktop shortcut to the app's .exe with \"--start\" appended, then assign a shortcut key in the shortcut's Properties. Or run it from a launcher/macro tool."
		"macOS":
			sc = "Start the screensaver with a shortcut: use the Shortcuts app or a launcher tool to run the app with --start."
	_add_note(g, sc)

	var about := _tab("About")
	about.columns = 1
	var txt := RichTextLabel.new()
	txt.custom_minimum_size = Vector2(560, 420)
	txt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	txt.size_flags_vertical = Control.SIZE_EXPAND_FILL
	txt.selection_enabled = true
	txt.scroll_active = true
	var head := "%s %s\n" % [Product.NAME, Product.VERSION]
	if Product.STUDIO != "":
		head += "by %s\n" % Product.STUDIO
	head += "Made with Godot Engine %s.\n\n" % Engine.get_version_info().string
	var lic := FileAccess.get_file_as_string("res://LICENSES.md")
	if lic == "":
		lic = "Godot Engine\n" + Engine.get_license_text()
	txt.text = head + AppSettings.SEIZURE_WARNING + "\n\n" + lic
	about.add_child(txt)

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 8)
	root.add_child(bar)
	_status = Label.new()
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.add_theme_color_override("font_color", Color(0.6, 0.9, 0.65))
	bar.add_child(_status)
	_btn(bar, "Start now", _on_start)
	_btn(bar, "Defaults", _on_defaults)
	_btn(bar, "Close", func() -> void: get_tree().quit())
	var save := _btn(bar, "Save", _on_save)
	save.add_theme_color_override("font_color", Color(0.4, 1.0, 0.5))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--tab="):
			_tabs.current_tab = clampi(int(a.substr(6)), 0, _tabs.get_tab_count() - 1)


func _tab(name: String) -> GridContainer:
	var sc := ScrollContainer.new()
	sc.name = name
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tabs.add_child(sc)
	var m := MarginContainer.new()
	m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		m.add_theme_constant_override("margin_" + side, 10)
	sc.add_child(m)
	var g := GridContainer.new()
	g.columns = 2
	g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g.add_theme_constant_override("h_separation", 16)
	g.add_theme_constant_override("v_separation", 8)
	m.add_child(g)
	return g


func _label(g: GridContainer, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.custom_minimum_size.x = 230
	g.add_child(l)


func _add_check(g: GridContainer, text: String, key: String) -> void:
	_label(g, text)
	var c := CheckButton.new()
	c.button_pressed = bool(cfg.get(key, false))
	g.add_child(c)
	w[key] = c


func _add_spin(g: GridContainer, text: String, key: String, lo: float, hi: float, step: float, is_float := false) -> void:
	_label(g, text)
	var s := SpinBox.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = float(cfg.get(key, lo))
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.set_meta("float", is_float)
	g.add_child(s)
	w[key] = s


func _add_slider(g: GridContainer, text: String, key: String, lo: float, hi: float, step: float) -> void:
	_label(g, text)
	var h := HBoxContainer.new()
	h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = float(cfg.get(key, lo))
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var v := Label.new()
	v.custom_minimum_size.x = 44
	v.text = "%.1f" % s.value
	s.value_changed.connect(func(x: float) -> void: v.text = "%.1f" % x)
	h.add_child(s)
	h.add_child(v)
	g.add_child(h)
	w[key] = s


func _add_option(g: GridContainer, text: String, key: String, items: Array) -> void:
	_label(g, text)
	var o := OptionButton.new()
	var sel := 0
	for i in items.size():
		o.add_item(str(items[i][1]), i)
		o.set_item_metadata(i, str(items[i][0]))
		if str(items[i][0]) == str(cfg.get(key, "")):
			sel = i
	o.select(sel)
	o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g.add_child(o)
	w[key] = o


## Preset list + custom ColorPickerButton. Stores a preset name or "#rrggbb".
func _add_color(g: GridContainer, text: String, key: String) -> void:
	_label(g, text)
	var h := HBoxContainer.new()
	h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var o := OptionButton.new()
	for i in AppSettings.COLORS.size():
		o.add_item(str(AppSettings.COLORS[i]).capitalize(), i)
	o.add_item("Custom", AppSettings.COLORS.size())
	o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var pick := ColorPickerButton.new()
	pick.custom_minimum_size = Vector2(72, 0)
	pick.edit_alpha = false
	var cur := str(cfg.get(key, "green"))
	var idx := AppSettings.COLORS.find(cur)
	o.select(idx if idx >= 0 else AppSettings.COLORS.size())
	pick.color = AppSettings.resolve_color(cur)
	o.item_selected.connect(func(i: int) -> void:
		if i < AppSettings.COLORS.size():
			pick.color = AppSettings.PALETTE[AppSettings.COLORS[i]])
	pick.color_changed.connect(func(_c: Color) -> void: o.select(AppSettings.COLORS.size()))
	h.add_child(o)
	h.add_child(pick)
	g.add_child(h)
	w[key] = [o, pick]


func _add_picker(g: GridContainer, text: String, key: String) -> void:
	_label(g, text)
	var pick := ColorPickerButton.new()
	pick.edit_alpha = false
	pick.custom_minimum_size = Vector2(72, 28)
	var v := str(cfg.get(key, "#ffffff"))
	pick.color = Color.html(v) if Color.html_is_valid(v) else Color.WHITE
	pick.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	g.add_child(pick)
	w[key] = pick


func _add_line(g: GridContainer, text: String, key: String, placeholder: String) -> void:
	_label(g, text)
	var e := LineEdit.new()
	e.text = str(cfg.get(key, ""))
	e.placeholder_text = placeholder
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g.add_child(e)
	w[key] = e


func _add_note(g: GridContainer, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 300
	l.add_theme_color_override("font_color", Color(0.65, 0.7, 0.68))
	l.add_theme_font_size_override("font_size", 13)
	g.add_child(l)
	g.add_child(Control.new())


func _btn(parent: Control, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


func _collect() -> Dictionary:
	var s := cfg.duplicate()
	for key in w:
		var c = w[key]
		if c is Array:  # color: [OptionButton, ColorPickerButton]
			var o: OptionButton = c[0]
			var pick: ColorPickerButton = c[1]
			if o.selected < AppSettings.COLORS.size():
				s[key] = AppSettings.COLORS[o.selected]
			else:
				s[key] = "#" + AppSettings.readable(pick.color).to_html(false)
		elif c is ColorPickerButton:
			s[key] = "#" + (c as ColorPickerButton).color.to_html(false)
		elif c is CheckButton:
			s[key] = c.button_pressed
		elif c is SpinBox:
			s[key] = snappedf(c.value, 0.01) if c.get_meta("float", false) else (int(c.value) if key != "typing_speed" else float(c.value))
		elif c is HSlider:
			s[key] = snappedf(c.value, 0.01)
		elif c is OptionButton:
			s[key] = str(c.get_item_metadata(c.selected))
		elif c is LineEdit:
			var t: String = c.text.strip_edges()
			s[key] = t if t != "" else str(AppSettings.DEFAULTS.get(key, ""))
	if int(s.move_max_sec) < int(s.move_min_sec):
		s.move_max_sec = s.move_min_sec
	return s


func _on_save() -> void:
	cfg = _collect()
	if AppSettings.save_settings(cfg):
		_status.text = "Saved. Changes apply within a few seconds."
	else:
		_status.text = "Could not save settings."


func _show_warning_popup() -> void:
	var d := AcceptDialog.new()
	d.title = "Photosensitive seizure warning"
	d.dialog_text = AppSettings.SEIZURE_WARNING
	d.min_size = Vector2i(560, 320)
	d.get_label().autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(d)
	d.popup_centered(Vector2i(600, 360))
	d.confirmed.connect(d.queue_free)
	d.canceled.connect(d.queue_free)


func _on_defaults() -> void:
	var seen := bool(cfg.get("seizure_warning_seen", false))
	cfg = AppSettings.DEFAULTS.duplicate(true)
	cfg["seizure_warning_seen"] = seen
	_build()
	_status.text = "Defaults loaded. Press Save to keep them."


func _on_start() -> void:
	_on_save()
	var r := AppInstance.send("start")
	_status.text = "Starting screensaver" if r != "" else "Background app is not running."


func _read_status() -> Dictionary:
	if not FileAccess.file_exists("user://status.json"):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string("user://status.json"))
	return d if typeof(d) == TYPE_DICTIONARY else {}


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		get_tree().quit()
