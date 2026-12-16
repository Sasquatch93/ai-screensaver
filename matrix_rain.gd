extends Control
## Matrix-style falling code in an 8-bit pixel font. One Control, batched draw_char calls,
## capped glyph count. Configured by main.gd via configure().

const GLYPHS := "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ@#$%&*+=<>?/|{}[]:;!"
const MAX_GLYPHS := 3000

var font: Font
var font_size := 16
var speed_mult := 1.0
var density := 1.0
var base_color := Color(0.1, 0.85, 0.25)
var head_color := Color(0.85, 1.0, 0.88)
var activity := 0.35  # 0 idle .. 1 busy, set by main

# ---- color modes: "single" (base_color), "cycle" (whole scene fades through hues),
# "columns" (each falling column has its own color; branches inherit it).
# Colors are just the per-draw_char modulate, so no extra passes.
var color_mode := "single"
var cycle_speed := 1.0           # hue cycles per minute
var column_colors := "palette"   # palette | random
var head_mode := "auto"          # auto | white | fixed | random
var head_fixed := Color(1, 1, 1)
const HEAD_MIN_DIFF := 0.38      # min RGB distance between a head and its own trail
var _frame_head := Color(1, 1, 1)
var _cycle_t := 0.0
var _cycle_color := Color(0.1, 0.85, 0.25)
const COLUMN_PALETTE := [
	Color(0.10, 0.85, 0.25), Color(1.00, 0.68, 0.10), Color(0.15, 0.85, 0.95),
	Color(0.95, 0.25, 0.25), Color(0.70, 0.35, 1.00), Color(0.85, 0.88, 0.90),
	Color(1.00, 0.35, 0.75), Color(0.95, 0.95, 0.25),
]

var cell_w := 20.0
var cell_h := 20.0
var cols: Array = []
var rows := 0
var _rng := RandomNumberGenerator.new()

# ---- horizontal "typed" branches ----
var branches_enabled := true
var branch_frequency := 1.0   # multiplier: ~1 new branch per second at 1.0
var typing_speed := 14.0      # characters per second
const MAX_BRANCHES := 6
const LINGER_SEC := 1.2
const FADE_SEC := 1.6
const DATA_LINGER_SEC := 3.0   # data lines stay longer so they can be read
# Branch content: "random" (glyphs only), "mixed" (default), "data" (log/status lines only)
var branch_content := "mixed"
var data_ratio := 0.4
var data_provider: Callable = Callable()
# Fade style when a branch disappears: "flicker" (dying light, default) or "smooth".
var fade_style := "flicker"
# Reduced-flashing mode: smooth fades only, slow typing-cursor blink.
var reduce_flashing := false
var branches: Array = []
var _spawn_timer := 1.0

# ---- rain flicker: individual trail characters briefly dim or drop out, like a failing light.
# Cheap: a hash of (column, row, time slot), no state per glyph and no extra draw calls.
var rain_flicker := true
var _flick_clock := 0.0
const FLICK_SLOT := 0.09        # seconds per flicker step (~11 steps/s, irregular per glyph)
const FLICK_REDUCED_HZ := 0.35  # reduced flashing: slow shimmer
const FLICK_DROP_SHARE := 0.18  # share of drops that flicker (chosen per drop when it spawns)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rng.randomize()
	get_viewport().size_changed.connect(_rebuild)


func configure(f: Font, size_px: int, speed: float, dens: float, col: Color) -> void:
	var need_rebuild := f != font or size_px != font_size or not is_equal_approx(dens, density) or cols.is_empty()
	font = f
	font_size = size_px
	speed_mult = speed
	density = dens
	base_color = col
	head_color = col.lerp(Color(1, 1, 1), 0.8)
	if need_rebuild:
		_rebuild()


func configure_colors(mode: String, cycle_per_min: float, column_src: String) -> void:
	var changed := mode != color_mode or column_src != column_colors
	color_mode = mode if mode in ["single", "cycle", "columns"] else "single"
	cycle_speed = clampf(cycle_per_min, 0.05, 30.0)
	column_colors = column_src if column_src in ["palette", "random"] else "palette"
	if changed:
		for c in cols:
			c["color"] = _pick_column_color()
			c.erase("head_c")
		branches.clear()


func configure_head(mode: String, fixed: Color) -> void:
	var changed := mode != head_mode or fixed != head_fixed
	head_mode = mode if mode in ["auto", "white", "fixed", "random"] else "auto"
	head_fixed = fixed
	if changed:
		for c in cols:
			c["head_rand"] = _rand_head()
			c.erase("head_c")
		branches.clear()


func _rand_head() -> Color:
	return Color.from_hsv(_rng.randf(), _rng.randf_range(0.35, 0.8), 1.0)


static func _dist(a: Color, b: Color) -> float:
	return Vector3(a.r - b.r, a.g - b.g, a.b - b.b).length()


## Leading-letter color for a given trail color; always clearly different from the trail.
func head_for(trail: Color, c = null) -> Color:
	var h: Color
	match head_mode:
		"white":
			h = trail.lerp(Color.WHITE, 0.8)
		"fixed":
			h = head_fixed
		"random":
			h = c.get("head_rand", Color.WHITE) if c is Dictionary else Color.WHITE
		_:  # auto contrast: complementary-ish hue, bright, a little lighter
			h = Color.from_hsv(fposmod(trail.h + 0.45, 1.0), clampf(trail.s, 0.45, 0.7), 1.0).lerp(Color.WHITE, 0.2)
	if _dist(h, trail) < HEAD_MIN_DIFF:
		h = Color.from_hsv(fposmod(h.h + 0.45, 1.0), maxf(h.s, 0.5), 1.0)
		if _dist(h, trail) < HEAD_MIN_DIFF:
			h = h.lerp(Color.WHITE, 0.6) if trail.get_luminance() < 0.6 else Color.from_hsv(fposmod(trail.h + 0.5, 1.0), 0.85, 1.0)
	return h


func _col_head(c: Dictionary, trail: Color) -> Color:
	# per-column trail (columns mode) or per-drop random heads: cache per column
	if color_mode == "columns" or head_mode == "random":
		if color_mode == "cycle":
			return head_for(trail, c)
		if not c.has("head_c"):
			c["head_c"] = head_for(trail, c)
		return c["head_c"]
	return _frame_head


## The color the panels should use right now (cycle color in cycle mode, else the base color).
func current_color() -> Color:
	return _cycle_color if color_mode == "cycle" else base_color


func _pick_column_color() -> Color:
	if column_colors == "random":
		return Color.from_hsv(_rng.randf(), _rng.randf_range(0.55, 0.85), _rng.randf_range(0.85, 1.0))
	return COLUMN_PALETTE[_rng.randi_range(0, COLUMN_PALETTE.size() - 1)]


func _col_color(c: Dictionary) -> Color:
	if color_mode == "columns":
		return c.get("color", base_color)
	if color_mode == "cycle":
		return _cycle_color
	return base_color


func _rebuild() -> void:
	var sz := size
	if sz.x <= 0 or sz.y <= 0:
		sz = get_viewport_rect().size
	cell_w = font_size * 1.25
	cell_h = font_size * 1.25
	var n := int(sz.x / cell_w) + 1
	rows = int(sz.y / cell_h) + 2
	cols.clear()
	for i in n:
		cols.append(_new_col(true))


func _new_col(scattered: bool) -> Dictionary:
	var len_mult: float = max(1.0, density)
	var length := int(_rng.randi_range(10, 30) * len_mult)
	var chars := PackedStringArray()
	for i in length + 1:
		chars.append(_rand_glyph())
	var active := _rng.randf() < clampf(density * 0.85, 0.05, 1.0)
	return {
		"head": _rng.randf_range(-rows, rows) if scattered else _rng.randf_range(-rows * 0.8, -2.0),
		"speed": _rng.randf_range(4.0, 13.0),
		"len": length,
		"chars": chars,
		"active": active,
		"color": _pick_column_color(),
		"head_rand": _rand_head(),
		"flick": _rng.randf() < FLICK_DROP_SHARE,  # only a random subset of drops flicker
	}


func _rand_glyph() -> String:
	return GLYPHS.substr(_rng.randi_range(0, GLYPHS.length() - 1), 1)


func configure_branches(enabled: bool, freq: float, cps: float) -> void:
	branches_enabled = enabled
	branch_frequency = clampf(freq, 0.0, 5.0)
	typing_speed = clampf(cps, 1.0, 60.0)
	if not branches_enabled:
		branches.clear()


func _avoid_rects() -> Array:
	# Terminal / status panels, so branches prefer to start away from them.
	var out := []
	var parent := get_parent()
	if parent == null:
		return out
	for n in ["Terminal", "Hud"]:
		var p := parent.get_node_or_null(n)
		if p != null and p.visible:
			out.append((p as Control).get_global_rect().grow(8.0))
	return out


func configure_content(mode: String, ratio: float) -> void:
	var m := mode if mode in ["random", "mixed", "data"] else "mixed"
	if m != branch_content:
		branches.clear()
	branch_content = m
	data_ratio = clampf(ratio, 0.0, 1.0)


func configure_fade(style: String) -> void:
	fade_style = style if style in ["flicker", "smooth"] else "flicker"


func configure_reduce_flashing(on: bool) -> void:
	reduce_flashing = on
	if on:
		# branches already flickering finish with a smooth fade
		for b in branches:
			if b.has("flick"):
				b.erase("flick")
				b.timer = FADE_SEC * clampf(float(b.alpha), 0.05, 1.0)


## Builds a dying-light flicker timeline: irregular on/off steps (40-150 ms), each
## recovery dimmer than the last, off periods growing, then a last brief flash and dark.
## Returns [[duration, brightness], ...]; randomized per branch so they don't sync.
func _make_flicker() -> Array:
	var steps := []
	var total := _rng.randf_range(0.85, 1.4)
	var level := 1.0
	var t := 0.0
	var flash := _rng.randf_range(0.06, 0.12)
	while t < total - flash - 0.1:
		var on := _rng.randf_range(0.04, 0.15)
		steps.append([on, level * _rng.randf_range(0.8, 1.0)])
		t += on
		var progress := clampf(t / total, 0.0, 1.0)
		var off := _rng.randf_range(0.03, 0.07) + progress * _rng.randf_range(0.08, 0.18)
		steps.append([off, _rng.randf_range(0.0, 0.08)])
		t += off
		level *= _rng.randf_range(0.62, 0.82)
	steps.append([flash, _rng.randf_range(0.7, 1.0)])  # last brief flash
	steps.append([0.05, 0.0])
	# keep the whole fade within ~1.5 s
	var budget := total
	var used := 0.0
	for st in steps:
		var d := minf(float(st[0]), maxf(0.0, budget - used))
		st[0] = d
		used += d
	var dur := 0.0
	for st in steps:
		dur += float(st[0])
	steps.append([dur])  # last entry: total duration
	return steps


func _flicker_done(b: Dictionary) -> bool:
	var steps: Array = b.get("flick", [])
	if steps.is_empty():
		return true
	return float(b.get("flick_t", 0.0)) >= float(steps[-1][0])


func _flicker_alpha(b: Dictionary) -> float:
	var steps: Array = b.get("flick", [])
	var t: float = b.get("flick_t", 0.0)
	for idx in steps.size() - 1:
		var st: Array = steps[idx]
		if t < float(st[0]):
			return float(st[1])
		t -= float(st[0])
	return 0.0


func clear_branches() -> void:
	branches.clear()


func _want_data() -> bool:
	if not data_provider.is_valid():
		return false
	match branch_content:
		"data":
			return true
		"mixed":
			return _rng.randf() < data_ratio
	return false


func _spawn_branch() -> void:
	if branches.size() >= MAX_BRANCHES or cols.is_empty():
		return
	if _want_data():
		var text := str(data_provider.call()).strip_edges()
		if text != "" and _spawn_data_branch(text):
			return
		if branch_content == "data":
			return
	var avoid := _avoid_rects()
	for attempt in 12:
		var i := _rng.randi_range(0, cols.size() - 1)
		var c: Dictionary = cols[i]
		if not c.active:
			continue
		var head: int = int(floor(c.head))
		# usually the bright head, sometimes a glyph in the trail
		var row := head
		if _rng.randf() < 0.3:
			row = head - _rng.randi_range(1, 4)
		if row < 0 or row >= rows - 1:
			continue
		var x := i * cell_w + 2.0
		var y := (row + 1) * cell_h
		var origin := Vector2(x + cell_w * 0.5, y - cell_h * 0.5)
		var blocked := false
		for r in avoid:
			if (r as Rect2).has_point(origin):
				blocked = true
				break
		if blocked and attempt < 9:
			continue
		var dir := 1 if _rng.randf() < 0.5 else -1
		var want := _rng.randi_range(5, 25)
		var space := _space_in_dir(i, dir)
		if space < 5:
			dir = -dir
			space = _space_in_dir(i, dir)
		if space < 3:
			continue
		var length: int = mini(want, space)
		# don't start a branch on the same row as an existing one nearby
		var clash := false
		for b in branches:
			if int(b.row) == row and absi(int(b.col) - i) < 12:
				clash = true
				break
		if clash:
			continue
		var chars := PackedStringArray()
		for k in length:
			chars.append(_rand_glyph())
		branches.append({"col": i, "row": row, "dir": dir, "len": length, "chars": chars,
			"typed": 0.0, "state": 0, "timer": 0.0, "alpha": 1.0, "color": c.get("color", base_color), "src": c})
		return


## Types a log/status line horizontally out of a falling glyph. Picks an origin and
## direction where the whole line fits; truncates with "..." only if it fits nowhere.
func _spawn_data_branch(text: String) -> bool:
	var avoid := _avoid_rects()
	var L := text.length()
	var partial := []  # candidates where the line must be truncated: [i, row, dir, space, c]
	for attempt in 40:
		var i := _rng.randi_range(0, cols.size() - 1)
		var c: Dictionary = cols[i]
		if not c.active:
			continue
		var head: int = int(floor(c.head))
		var row := head
		if _rng.randf() < 0.3:
			row = head - _rng.randi_range(1, 4)
		if row < 0 or row >= rows - 1:
			continue
		var origin := Vector2(i * cell_w + 2.0 + cell_w * 0.5, (row + 1) * cell_h - cell_h * 0.5)
		var blocked := false
		for r in avoid:
			if (r as Rect2).has_point(origin):
				blocked = true
				break
		if blocked:
			continue
		var clash := false
		for b in branches:
			if absi(int(b.row) - row) <= 1 and absi(int(b.col) - i) < 12:
				clash = true
				break
		if clash:
			continue
		var sr := _space_in_dir(i, 1)
		var sl := _space_in_dir(i, -1)
		var fits := []
		if sr >= L + 1:
			fits.append(1)   # +1 leaves room for the typing cursor
		if sl >= L + 1:
			fits.append(-1)
		if not fits.is_empty():
			var dir: int = fits[_rng.randi_range(0, fits.size() - 1)]
			_add_data_branch(i, row, dir, text, c)
			return true
		var best_dir := 1 if sr >= sl else -1
		partial.append([i, row, best_dir, maxi(sr, sl), c])
	if partial.is_empty():
		return false
	partial.sort_custom(func(a, b): return int(a[3]) > int(b[3]))
	var p: Array = partial[0]
	var space: int = int(p[3]) - 1
	if space < 8:
		return false
	_add_data_branch(int(p[0]), int(p[1]), int(p[2]), text.substr(0, space - 3).strip_edges() + "...", p[4])
	return true


func _add_data_branch(i: int, row: int, dir: int, text: String, c: Dictionary) -> void:
	var chars := PackedStringArray()
	for k in text.length():
		chars.append(text.substr(k, 1))
	branches.append({"col": i, "row": row, "dir": dir, "len": chars.size(), "chars": chars,
		"typed": 0.0, "state": 0, "timer": 0.0, "alpha": 1.0, "color": c.get("color", base_color), "src": c,
		"data": true})


func _space_in_dir(i: int, dir: int) -> int:
	# cells available between column i and the screen edge (not counting the source glyph)
	if dir > 0:
		return maxi(0, cols.size() - 1 - i - 1)
	return maxi(0, i - 1)


func _branches_tick(delta: float) -> void:
	if not branches_enabled:
		return
	_spawn_timer -= delta
	if _spawn_timer <= 0.0:
		var rate: float = maxf(branch_frequency, 0.01)
		_spawn_timer = _rng.randf_range(0.5, 1.5) / rate
		_spawn_branch()
	var keep := []
	for b in branches:
		match int(b.state):
			0:  # typing
				b.typed += typing_speed * delta
				if b.typed >= float(b.len):
					b.typed = float(b.len)
					b.state = 1
					b.timer = DATA_LINGER_SEC if bool(b.get("data", false)) else LINGER_SEC
			1:  # linger
				b.timer -= delta
				if b.timer <= 0.0:
					b.state = 2
					b.timer = FADE_SEC
					if fade_style == "flicker" and not reduce_flashing:
						b["flick"] = _make_flicker()
						b["flick_t"] = 0.0
						b["flick_seed"] = _rng.randi()
						b.timer = 10.0  # flicker timeline decides when it ends
			2:  # fade
				b.timer -= delta
				if b.has("flick"):
					b.flick_t = float(b.flick_t) + delta
					b.alpha = _flicker_alpha(b)
					if _flicker_done(b):
						b.timer = 0.0
				else:
					b.alpha = clampf(b.timer / FADE_SEC, 0.0, 1.0)
		if int(b.state) != 2 or b.timer > 0.0:
			keep.append(b)
	branches = keep


func _draw_branches() -> void:
	for b in branches:
		var i: int = b.col
		var row: int = b.row
		var dir: int = b.dir
		var chars: PackedStringArray = b.chars
		var typed: int = int(floor(b.typed))
		var alpha: float = b.alpha
		var bcol: Color = b.get("color", base_color) if color_mode == "columns" else current_color()
		var bhead := _col_head(b.src, bcol) if b.has("src") else head_for(bcol)
		var y := (row + 1) * cell_h
		var ltr := dir < 0 and bool(b.get("data", false))  # reveal from the left end
		var L := chars.size()
		for j in typed:
			var k := j
			var ci := i + dir * (j + 1)
			if ltr:
				ci = i - L + k
			if ci < 0 or ci >= cols.size():
				continue
			var pos := Vector2(ci * cell_w + 2.0, y)
			var is_lead := int(b.state) == 0 and j == typed - 1
			if chars[k] == " ":
				continue
			if is_lead:
				draw_char(font, pos, chars[k], font_size, bhead)
				draw_char(font, pos + Vector2(1, 0), chars[k], font_size, Color(bhead, 0.35))
			else:
				var col := bcol.lerp(Color.WHITE, 0.25)
				var a := alpha
				if int(b.state) == 2 and b.has("flick") and alpha > 0.0:
					# a few characters sputter slightly out of phase (cheap hash)
					var hsh := (int(b.flick_seed) ^ (k * 2654435761) ^ (int(float(b.flick_t) * 12.0) * 40503)) & 0xff
					if hsh < 40:
						a *= 0.35
				col.a = 0.9 * a
				draw_char(font, pos, chars[k], font_size, col)
		# block cursor just past the last typed char while typing
		if int(b.state) == 0 and typed < int(b.len):
			var cc := i + dir * (typed + 1)
			if ltr:
				cc = i - L + typed
			if cc >= 0 and cc < cols.size():
				var cpos := Vector2(cc * cell_w + 2.0, y)
				# blink ~3.1 Hz normally; ~1 Hz with reduced flashing
				var blink_ms := 500 if reduce_flashing else 160
				if int(Time.get_ticks_msec() / blink_ms) % 2 == 0 or typed == 0:
					draw_char(font, cpos, "_", font_size, bhead)


func _process(delta: float) -> void:
	if color_mode == "cycle":
		_cycle_t += delta * cycle_speed / 60.0
		var h := fposmod(base_color.h + _cycle_t, 1.0)
		_cycle_color = Color.from_hsv(h, clampf(maxf(base_color.s, 0.6), 0.6, 0.85), clampf(maxf(base_color.v, 0.9), 0.9, 1.0))
	_frame_head = head_for(current_color())
	var boost := (0.7 + activity * 0.9) * speed_mult
	for i in cols.size():
		var c: Dictionary = cols[i]
		c.head += c.speed * boost * delta
		if c.head - c.len > rows:
			cols[i] = _new_col(false)
			continue
		if _rng.randf() < delta * 3.0:
			var arr: PackedStringArray = c.chars
			arr[_rng.randi_range(0, arr.size() - 1)] = _rand_glyph()
			c.chars = arr
	_flick_clock += delta
	_branches_tick(delta)
	queue_redraw()


static func _fhash(a: int, b: int, c: int) -> int:
	var h := (a * 73856093) ^ (b * 19349663) ^ (c * 83492791)
	h = (h ^ (h >> 13)) * 1274126177
	return (h ^ (h >> 16)) & 0x7fffffff


## Brightness multiplier for one rain glyph. k = 0 is the leading letter.
## Keyed by screen row so a flicker stays put in the column while the drop moves past it,
## which reads as characters flickering in and out as the column falls.
func _flick_mul(i: int, r: int, k: int, drop_flickers: bool) -> float:
	if not rain_flicker or not drop_flickers:
		return 1.0
	if reduce_flashing:
		# slow, small dips only (never below ~0.78), different phase per glyph
		var ph := float(_fhash(i, r, 7) % 6283) / 1000.0
		var w := 0.5 + 0.5 * sin(_flick_clock * TAU * FLICK_REDUCED_HZ + ph)
		var depth := 0.10 if k == 0 else 0.28
		return 1.0 - depth * w
	var slot := int(_flick_clock / FLICK_SLOT)
	var h := _fhash(i, r, slot)
	var v := float(h % 1000) / 1000.0
	if k == 0:
		# leading letter stays mostly solid: rare, slight dip only
		return 0.75 if v < 0.03 else 1.0
	if v < 0.11:
		return 0.0    # dropout
	if v < 0.25:
		return 0.3    # dim
	# short stutter inside a slot for some glyphs
	if v > 0.93 and int(_flick_clock / (FLICK_SLOT * 0.5)) % 2 == 1:
		return 0.5
	return 1.0


func _draw() -> void:
	if font == null:
		return
	var drawn := 0
	for i in cols.size():
		var c: Dictionary = cols[i]
		if not c.active:
			continue
		var ccol := _col_color(c)
		var chead := _col_head(c, ccol)
		var glow := Color(ccol, 0.25)
		var x := i * cell_w + 2.0
		var head: int = int(floor(c.head))
		var length: int = c.len
		var chars: PackedStringArray = c.chars
		for k in length:
			var r := head - k
			if r < 0 or r >= rows:
				continue
			var pos := Vector2(x, (r + 1) * cell_h)
			var ch := chars[k % chars.size()]
			if k == 0:
				var hm := _flick_mul(i, r, 0, bool(c.get("flick", false)))
				var hc := chead
				hc.a *= hm
				var gl := glow
				gl.a *= hm
				draw_char(font, pos + Vector2(1, 0), ch, font_size, gl)
				draw_char(font, pos, ch, font_size, hc)
			else:
				var f := 1.0 - float(k) / float(length)
				var col := ccol
				col.a = (0.16 + 0.8 * f * f) * _flick_mul(i, r, k, bool(c.get("flick", false)))
				if col.a <= 0.01:
					continue
				draw_char(font, pos, ch, font_size, col)
			drawn += 1
			if drawn >= MAX_GLYPHS:
				_draw_branches()
				return
	_draw_branches()
