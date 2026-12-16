class_name AppSettings
## Settings shared by every role of the app (tray/background, screensaver, settings window).
## Stored as JSON in user:// (Linux ~/.local/share/<dir>, Windows %APPDATA%\<dir>,
## macOS ~/Library/Application Support/<dir>; <dir> = application/config/custom_user_dir_name).

const FILE := "user://settings.json"

const DEFAULTS := {
	"idle_enabled": true,
	"idle_minutes": 5.0,
	"rain_speed": 1.0,
	"rain_density": 1.0,
	"rain_flicker": true,        # trail characters flicker in and out as the rain falls
	"color": "green",            # preset name or "#rrggbb" (custom) - the default color
	"color_mode": "single",      # single | cycle | columns
	"cycle_speed": 1.0,          # hue cycles per minute (cycle mode)
	"column_colors": "palette",  # palette | random (columns mode)
	"head_mode": "auto",         # auto | white | fixed | random (leading letter)
	"head_color": "#ffffff",     # leading letter color for head_mode "fixed"
	"font_size": 16,
	"move_min_sec": 20,
	"move_max_sec": 60,
	"show_status": true,
	"branch_content": "mixed",     # random | mixed | data (what horizontal branches type)
	"branch_data_ratio": 0.4,      # share of branches that type data lines in mixed mode
	"branch_fade": "flicker",      # flicker | smooth (how branches disappear)
	"mouse_exit_px": 24,
	"branches_enabled": true,
	"branch_frequency": 1.0,
	"typing_speed": 14.0,
	"ai_mode": "auto",
	"ai_url": "http://127.0.0.1:8080",
	"ai_backend": "auto",
	"privacy_demo": false,
	"prefer_low_power_gpu": true,
	"allow_display_sleep": false,
	"reduce_flashing": false,           # reduced-flashing mode (photosensitivity)
	"seizure_warning_seen": false,      # first-run photosensitivity warning acknowledged
}

## Standard photosensitivity warning, shown on first run, in Settings > About and in WARNING.txt.
const SEIZURE_WARNING := """PHOTOSENSITIVE SEIZURE WARNING

This screensaver contains flickering lights, flashing patterns and rapidly changing colors that may trigger seizures in people with photosensitive epilepsy. If you or anyone in your household has an epileptic condition, consult a doctor before use.

Stop using it immediately if you experience dizziness, altered vision, eye or muscle twitches, loss of awareness, disorientation, or convulsions.

If you are sensitive to flashing, turn on Reduce flashing in Settings."""


const COLORS := ["green", "amber", "cyan", "red", "purple", "white"]

const PALETTE := {
	"green": Color(0.10, 0.85, 0.25),
	"amber": Color(1.00, 0.68, 0.10),
	"cyan": Color(0.15, 0.85, 0.95),
	"red": Color(0.95, 0.20, 0.20),
	"purple": Color(0.70, 0.35, 1.00),
	"white": Color(0.85, 0.88, 0.90),
}


## Keeps a color readable on black: no very dark or over-saturated colors.
static func readable(c: Color) -> Color:
	var v := clampf(c.v, 0.75, 1.0)
	var sat := clampf(c.s, 0.0, 0.9)
	var out := Color.from_hsv(c.h, sat, v, 1.0)
	# deep blues/violets stay dim even at full value: lift them toward white
	var t := 0.0
	while out.get_luminance() < 0.35 and t < 0.6:
		t += 0.05
		out = Color.from_hsv(c.h, sat, v, 1.0).lerp(Color.WHITE, t)
	return out


## Default color from the "color" setting: a preset name or "#rrggbb".
static func resolve_color(value) -> Color:
	var s := str(value)
	if PALETTE.has(s):
		return PALETTE[s]
	if s.begins_with("#") and Color.html_is_valid(s):
		return readable(Color.html(s))
	return PALETTE["green"]


static func path() -> String:
	return ProjectSettings.globalize_path(FILE)


static func mtime() -> int:
	if not FileAccess.file_exists(FILE):
		return -1
	return FileAccess.get_modified_time(FILE)


static func load_settings() -> Dictionary:
	migrate_legacy()
	var s: Dictionary = DEFAULTS.duplicate(true)
	if FileAccess.file_exists(FILE):
		var data = JSON.parse_string(FileAccess.get_file_as_string(FILE))
		if typeof(data) == TYPE_DICTIONARY:
			for k in DEFAULTS.keys():
				if data.has(k):
					s[k] = data[k]
	return s


static func save_settings(s: Dictionary) -> bool:
	var out := {}
	for k in DEFAULTS.keys():
		out[k] = s.get(k, DEFAULTS[k])
	var tmp := FILE + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(out, "  ", false))
	f.close()
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), path()) == OK


## One-time import of the settings file used by the earlier Linux-only version
## ($XDG_CONFIG_HOME or ~/.config, then <slug>/settings.json).
static func migrate_legacy() -> void:
	if FileAccess.file_exists(FILE) or OS.get_name() != "Linux":
		return
	var base := OS.get_environment("XDG_CONFIG_HOME")
	if base == "":
		base = OS.get_environment("HOME").path_join(".config")
	var legacy := base.path_join(Product.SLUG).path_join("settings.json")
	if FileAccess.file_exists(legacy):
		var data = JSON.parse_string(FileAccess.get_file_as_string(legacy))
		if typeof(data) == TYPE_DICTIONARY:
			var s: Dictionary = DEFAULTS.duplicate(true)
			for k in DEFAULTS.keys():
				if data.has(k):
					s[k] = data[k]
			save_settings(s)
			print("%s: imported settings from the previous version" % Product.NAME)
