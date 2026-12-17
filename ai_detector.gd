extends Node
## Generic local-AI detector/monitor.
## Auto mode probes common localhost ports with short timeouts, identifies the backend,
## then polls the found server(s) once per second. Rescans every RESCAN_SEC when nothing
## answers, and every REDISCOVER_SEC to notice extra servers. Read-only GETs only.
## Manual mode polls one user URL with an optional backend hint.
## Results are exposed via "servers" (Array of Dictionaries) - never invents numbers.

signal updated

const PROBE_TIMEOUT := 0.7
const POLL_INTERVAL := 1.0
const RESCAN_SEC := 30.0
const REDISCOVER_SEC := 120.0
const FAIL_LIMIT := 3

const CANDIDATES := [
	{"port": 8080, "hint": "llamacpp"},
	{"port": 11434, "hint": "ollama"},
	{"port": 1234, "hint": "lmstudio"},
	{"port": 5001, "hint": "koboldcpp"},
	{"port": 5000, "hint": "tgwui"},
	{"port": 8000, "hint": "vllm"},
]

const BACKEND_LABEL := {
	"llamacpp": "llama.cpp",
	"ollama": "Ollama",
	"lmstudio": "LM Studio",
	"koboldcpp": "KoboldCpp",
	"tgwui": "text-gen-webui",
	"vllm": "vLLM",
	"openai": "OpenAI-compat",
}

var mode := "auto"          # auto | manual
var manual_url := "http://127.0.0.1:8080"
var backend_pref := "auto"  # auto | llamacpp | ollama | openai

var servers: Array = []
var scanning := false
var scanned_once := false

var _http: HTTPRequest
var _pending := {}
var _busy_req := false
var _queue: Array = []
var _scan_found: Array = []
var _scan_ports_left := 0
var _timer := 0.0
var _since_scan := 0.0
var _cfg_sig := ""


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.timeout = PROBE_TIMEOUT
	_http.use_threads = true
	add_child(_http)
	_http.request_completed.connect(_on_done)


func configure(p_mode: String, p_url: String, p_backend: String) -> void:
	var sig := "%s|%s|%s" % [p_mode, p_url, p_backend]
	if sig == _cfg_sig:
		return
	_cfg_sig = sig
	mode = "manual" if p_mode == "manual" else "auto"
	manual_url = normalize_url(p_url)
	backend_pref = p_backend if p_backend in ["auto", "llamacpp", "ollama", "openai"] else "auto"
	servers.clear()
	scanned_once = false
	_queue.clear()
	_start_scan()
	updated.emit()


static func normalize_url(u: String) -> String:
	u = u.strip_edges()
	if u == "":
		return "http://127.0.0.1:8080"
	if not (u.begins_with("http://") or u.begins_with("https://")):
		u = "http://" + u
	while u.ends_with("/"):
		u = u.substr(0, u.length() - 1)
	if u.ends_with("/v1"):
		u = u.substr(0, u.length() - 3)
	return u


func _process(delta: float) -> void:
	_timer += delta
	_since_scan += delta
	if _timer < POLL_INTERVAL:
		return
	_timer = 0.0
	if scanning:
		return
	if servers.is_empty():
		if _since_scan >= RESCAN_SEC or not scanned_once:
			_start_scan()
		return
	if mode == "auto" and _since_scan >= REDISCOVER_SEC:
		_start_scan()
		return
	for s in servers:
		_poll_server(s)


func _enqueue(url: String, tag: String, ctx: Dictionary = {}) -> void:
	_queue.append({"url": url, "tag": tag, "ctx": ctx})
	_pump()


func _pump() -> void:
	if _busy_req or _queue.is_empty():
		return
	var job: Dictionary = _queue.pop_front()
	_pending = job
	_busy_req = true
	var err := _http.request(job.url)
	if err != OK:
		_busy_req = false
		call_deferred("_handle", HTTPRequest.RESULT_CANT_CONNECT, 0, PackedByteArray(), job)


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_busy_req = false
	_handle(result, code, body, _pending)
	_pump()


func _json(body: PackedByteArray):
	return JSON.parse_string(body.get_string_from_utf8())


func _start_scan() -> void:
	if scanning:
		return
	scanning = true
	_since_scan = 0.0
	_scan_found = []
	if mode == "manual":
		_scan_ports_left = 1
		_probe_base(manual_url, backend_pref)
	else:
		_scan_ports_left = CANDIDATES.size()
		for c in CANDIDATES:
			_probe_base("http://127.0.0.1:%d" % int(c.port), "auto")


func _probe_base(base: String, pref: String) -> void:
	if pref == "llamacpp":
		_enqueue(base + "/health", "probe_health", {"base": base, "pref": pref})
	else:
		_enqueue(base + "/api/version", "probe_ollama", {"base": base, "pref": pref})


func _scan_result(base: String, backend: String, model: String) -> void:
	_scan_found.append({"url": base, "backend": backend, "model": model})


func _scan_done_one() -> void:
	_scan_ports_left -= 1
	if _scan_ports_left > 0:
		return
	scanning = false
	scanned_once = true
	var old := {}
	for s in servers:
		old[s.url] = s
	var fresh := []
	for f in _scan_found:
		var s: Dictionary
		if old.has(f.url):
			s = old[f.url]
			s.backend = f.backend
			if str(f.model) != "":
				s.model = f.model
		else:
			s = {"url": f.url, "backend": f.backend, "model": f.model, "link": "ONLINE",
				"activity": "", "speed": "", "extra": "", "busy": 0, "fails": 0, "prev": {},
				"last_rate": -1.0, "rate": -1.0}
		fresh.append(s)
	servers = fresh
	var names := []
	for s in servers:
		names.append("%s@%s" % [s.backend, s.url])
	print("AI Screensaver: AI scan found %d server(s): %s" % [servers.size(), ", ".join(names)])
	for s in servers:
		_poll_server(s)
	updated.emit()


func _handle(result: int, code: int, body: PackedByteArray, job: Dictionary) -> void:
	var tag: String = job.tag
	var ctx: Dictionary = job.ctx
	var ok := result == HTTPRequest.RESULT_SUCCESS and code >= 200 and code < 300
	var connected := result == HTTPRequest.RESULT_SUCCESS
	var base: String = ctx.get("base", "")
	var pref: String = ctx.get("pref", "auto")

	if tag.begins_with("probe_"):
		if tag == "probe_ollama":
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and d.has("version") and pref != "llamacpp" and pref != "openai":
				_enqueue(base + "/api/ps", "probe_ollama_ps", ctx)
				return
			if not connected:
				_scan_done_one()
				return
			if pref == "openai":
				_enqueue(base + "/v1/models", "probe_models", ctx)
			else:
				_enqueue(base + "/health", "probe_health", ctx)
			return
		if tag == "probe_ollama_ps":
			var model := ""
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY:
				model = ollama_model_name(d)
			_scan_result(base, "ollama", model)
			_scan_done_one()
			return
		if tag == "probe_health":
			if code == 503 and connected:
				_scan_result(base, "llamacpp", "")
				_scan_done_one()
				return
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and d.has("status") and pref != "openai":
				_enqueue(base + "/props", "probe_props", ctx)
				return
			if not connected:
				_scan_done_one()
				return
			_enqueue(base + "/v1/models", "probe_models", ctx)
			return
		if tag == "probe_props":
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and (d.has("model_path") or d.has("build_info") or d.has("total_slots")):
				_scan_result(base, "llamacpp", llamacpp_model_name(d))
				_scan_done_one()
				return
			_enqueue(base + "/v1/models", "probe_models", ctx)
			return
		if tag == "probe_models":
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and (d.has("data") or d.has("models")):
				var kind := classify_models(d)
				if pref == "openai":
					kind = "openai"
				ctx["models"] = d
				ctx["kind"] = kind
				if kind == "llamacpp":
					_scan_result(base, "llamacpp", openai_model_name(d))
					_scan_done_one()
					return
				# LM Studio's OpenAI list isn't always identifiable by owner; its native
				# /api/v0/models exposes per-model "state", which identifies it.
				_enqueue(base + "/api/v0/models", "probe_lmstudio", ctx)
				return
			if connected:
				ctx["models"] = null
				ctx["kind"] = ""
				_enqueue(base + "/api/v1/model", "probe_kobold_model", ctx)
				return
			_scan_done_one()
			return
		if tag == "probe_lmstudio":
			var d = _json(body) if ok else null
			var kind := "openai"
			if typeof(d) == TYPE_DICTIONARY and typeof(d.get("data")) == TYPE_ARRAY:
				for m in d.data:
					if typeof(m) == TYPE_DICTIONARY and m.has("state"):
						kind = "lmstudio"
			if kind == "openai" and str(ctx.get("kind", "")) == "lmstudio":
				kind = "lmstudio"
			var model := openai_model_name(ctx.get("models"))
			if kind == "lmstudio" and typeof(d) == TYPE_DICTIONARY:
				for m in d.get("data", []):
					if typeof(m) == TYPE_DICTIONARY and str(m.get("state", "")) == "loaded":
						model = str(m.get("id", model))
						break
			_scan_result(base, kind, model)
			_scan_done_one()
			return
		if tag == "probe_kobold":
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and (d.has("last_eval_speed") or d.has("idle") or d.has("queue")):
				_enqueue(base + "/api/v1/model", "probe_kobold_model", ctx)
				return
			_enqueue(base + "/metrics", "probe_vllm", ctx)
			return
		if tag == "probe_kobold_model":
			var d = _json(body) if ok else null
			if typeof(d) == TYPE_DICTIONARY and d.has("result"):
				_scan_result(base, "koboldcpp", kobold_model_name(d))
			elif ctx.get("models") != null:
				var kind: String = ctx.get("kind", "openai")
				_scan_result(base, kind if kind != "" else "openai", openai_model_name(ctx.models))
			_scan_done_one()
			return
		if tag == "probe_vllm":
			var txt := body.get_string_from_utf8()
			var kind: String = ctx.get("kind", "openai")
			if ok and txt.contains("vllm:"):
				kind = "vllm"
			_scan_result(base, kind if kind != "" else "openai", openai_model_name(ctx.get("models")))
			_scan_done_one()
			return
		return

	# polling
	var s: Dictionary = ctx.get("server", {})
	if s.is_empty() or not servers.has(s):
		return
	if tag == "poll_llama_metrics" and result == HTTPRequest.RESULT_SUCCESS and code != 200:
		var sm = job.ctx.get("server")
		if sm != null and servers.has(sm) and (code == 501 or code == 404):
			sm["metrics"] = "off"  # llama.cpp started without --metrics; use /slots accumulation
		return
	if not ok and not (code == 503 and tag == "poll_health"):
		if result != HTTPRequest.RESULT_SUCCESS:
			s.fails = int(s.fails) + 1
			if int(s.fails) >= FAIL_LIMIT:
				print("AI Screensaver: AI server %s lost" % s.url)
				servers.erase(s)
				if servers.is_empty():
					_since_scan = RESCAN_SEC
				updated.emit()
			return
		# HTTP error on an optional endpoint: leave previous values
		return
	s.fails = 0
	match tag:
		"poll_health":
			if code == 503:
				s.link = "LOADING"
				s.activity = "LOADING MODEL"
				s.speed = ""
				s.busy = 0
			else:
				s.link = "ONLINE"
				_enqueue(s.url + "/slots", "poll_slots", {"server": s})
		"poll_slots":
			var d = _json(body)
			if typeof(d) == TYPE_ARRAY:
				apply_llamacpp_slots(s, d, Time.get_ticks_msec() / 1000.0)
			else:
				s.activity = "ONLINE"
			if str(s.get("metrics", "unknown")) != "off":
				_enqueue(s.url + "/metrics", "poll_llama_metrics", {"server": s})
		"poll_llama_metrics":
			if code == 200 and apply_llamacpp_metrics(s, body.get_string_from_utf8()):
				s["metrics"] = "on"
			elif code == 501 or code == 404 or code == 200:
				s["metrics"] = "off"  # server started without --metrics
		"poll_ollama_ps":
			var d = _json(body)
			if typeof(d) == TYPE_DICTIONARY:
				apply_ollama_ps(s, d)
		"poll_lmstudio":
			var d = _json(body)
			if typeof(d) == TYPE_DICTIONARY:
				apply_lmstudio(s, d)
			else:
				s.activity = "ONLINE"
		"poll_kobold_perf":
			var d = _json(body)
			if typeof(d) == TYPE_DICTIONARY:
				apply_kobold_perf(s, d)
		"poll_vllm":
			apply_vllm_metrics(s, body.get_string_from_utf8())
		"poll_models":
			var d = _json(body)
			if typeof(d) == TYPE_DICTIONARY:
				var m := openai_model_name(d)
				if m != "":
					s.model = m
			s.link = "ONLINE"
			s.activity = "ONLINE"
			s.speed = ""
			s.extra = "busy state not exposed"
			s.busy = 0
	updated.emit()


func _poll_server(s: Dictionary) -> void:
	match str(s.backend):
		"llamacpp":
			_enqueue(s.url + "/health", "poll_health", {"server": s})
		"ollama":
			_enqueue(s.url + "/api/ps", "poll_ollama_ps", {"server": s})
		"lmstudio":
			_enqueue(s.url + "/api/v0/models", "poll_lmstudio", {"server": s})
		"koboldcpp":
			_enqueue(s.url + "/api/extra/perf", "poll_kobold_perf", {"server": s})
		"vllm":
			_enqueue(s.url + "/metrics", "poll_vllm", {"server": s})
		_:
			_enqueue(s.url + "/v1/models", "poll_models", {"server": s})


# ---------------------------------------------------------------- parsers (pure, unit-testable)
static func _basename_model(path: String) -> String:
	var b := path.get_file()
	for ext in [".gguf", ".GGUF", ".bin", ".safetensors"]:
		if b.ends_with(ext):
			b = b.substr(0, b.length() - ext.length())
	return b


static func llamacpp_model_name(props: Dictionary) -> String:
	var p := str(props.get("model_path", ""))
	if p != "":
		return _basename_model(p)
	return str(props.get("model_alias", ""))


static func openai_model_name(d) -> String:
	if typeof(d) != TYPE_DICTIONARY:
		return ""
	var data = d.get("data", [])
	if typeof(data) == TYPE_ARRAY and data.size() > 0 and typeof(data[0]) == TYPE_DICTIONARY:
		return _basename_model(str(data[0].get("id", "")))
	var models = d.get("models", [])
	if typeof(models) == TYPE_ARRAY and models.size() > 0 and typeof(models[0]) == TYPE_DICTIONARY:
		return _basename_model(str(models[0].get("name", models[0].get("model", ""))))
	return ""


static func classify_models(d: Dictionary) -> String:
	var data = d.get("data", [])
	if typeof(data) == TYPE_ARRAY and data.size() > 0 and typeof(data[0]) == TYPE_DICTIONARY:
		var owner := str(data[0].get("owned_by", "")).to_lower()
		if owner == "llamacpp":
			return "llamacpp"
		if owner == "vllm":
			return "vllm"
		if owner.contains("lmstudio") or owner.contains("lm studio"):
			return "lmstudio"
		if owner.contains("kobold"):
			return "koboldcpp"
	if typeof(d.get("models")) == TYPE_ARRAY:
		var ms: Array = d.models
		if ms.size() > 0 and typeof(ms[0]) == TYPE_DICTIONARY and ms[0].has("capabilities"):
			return "llamacpp"
	return "openai"


static func ollama_model_name(ps: Dictionary) -> String:
	var ms = ps.get("models", [])
	if typeof(ms) == TYPE_ARRAY and ms.size() > 0 and typeof(ms[0]) == TYPE_DICTIONARY:
		return str(ms[0].get("name", ms[0].get("model", "")))
	return ""


static func kobold_model_name(d: Dictionary) -> String:
	var r := str(d.get("result", ""))
	r = r.trim_prefix("koboldcpp/")
	return _basename_model(r)


static func shorten(name: String, max_len: int) -> String:
	if name.length() <= max_len or max_len < 6:
		return name
	var keep_end := int(max_len / 3.0)
	var keep_start := max_len - keep_end - 2
	return name.substr(0, keep_start) + ".." + name.substr(name.length() - keep_end, keep_end)


static func apply_llamacpp_slots(s: Dictionary, data: Array, now: float) -> void:
	var prev: Dictionary = s.get("prev", {})
	var busy := 0
	var generating := 0
	var prompting := 0
	var gen_tokens := 0
	var prompt_done := 0
	var prompt_total := 0
	var gen_delta := 0
	var gen_dt := 0.0
	var prompt_delta := 0
	var prompt_dt := 0.0
	var new_prev := {}
	for sl in data:
		if typeof(sl) != TYPE_DICTIONARY or not bool(sl.get("is_processing", false)):
			continue
		busy += 1
		var id := int(sl.get("id", -1))
		var task := int(sl.get("id_task", -1))
		var decoded := 0
		var nt = sl.get("next_token", [])
		if typeof(nt) == TYPE_ARRAY and nt.size() > 0 and typeof(nt[0]) == TYPE_DICTIONARY:
			decoded = int(nt[0].get("n_decoded", 0))
		var p_done := int(sl.get("n_prompt_tokens_processed", 0))
		var p_total := int(sl.get("n_prompt_tokens", 0))
		var cached := int(sl.get("n_prompt_tokens_cache", 0))
		var is_gen := decoded > 0
		if is_gen:
			generating += 1
			gen_tokens += decoded
		else:
			prompting += 1
			prompt_done += p_done
			prompt_total += max(p_total, cached + p_done)
		if prev.has(id) and int(prev[id].task) == task:
			var dt: float = now - float(prev[id].t)
			if dt > 0.2:
				var dd := decoded - int(prev[id].decoded)
				if dd > 0:
					gen_delta += dd
					gen_dt = maxf(gen_dt, dt)
				var dp := p_done - int(prev[id].prompt)
				if dp > 0 and not is_gen:
					prompt_delta += dp
					prompt_dt = maxf(prompt_dt, dt)
		new_prev[id] = {"task": task, "decoded": decoded, "prompt": p_done, "t": now}
	s.prev = new_prev
	var rate := float(s.get("rate", -1.0))
	if gen_dt > 0.0:
		var r := gen_delta / gen_dt
		rate = r if rate < 0.0 else lerpf(rate, r, 0.5)
		s.last_rate = rate
	var prate := float(s.get("prompt_rate", -1.0))
	if prompt_dt > 0.0:
		var pr := prompt_delta / prompt_dt
		prate = pr if prate < 0.0 else lerpf(prate, pr, 0.5)
	s.prompt_rate = prate
	s.link = "ONLINE"
	s.busy = 2 if generating > 0 else (1 if busy > 0 else 0)
	var total := data.size()
	if busy == 0:
		s.rate = -1.0
		s.prompt_rate = -1.0
		s.activity = "IDLE"
		var lr := float(s.get("last_rate", -1.0))
		s.speed = ("last %.1f tok/s" % lr) if lr > 0.0 else ""
		s.extra = "slots %d/%d busy" % [busy, total]
	elif generating > 0:
		s.rate = rate
		s.activity = "GENERATING"
		s.speed = ("%.1f tok/s" % rate) if rate > 0.0 else "measuring..."
		s.extra = "%d tokens generated" % gen_tokens
		if generating > 1:
			s.extra += " | %d slots generating" % generating
		if prompting > 0:
			s.extra += " | %d on prompt" % prompting
	else:
		s.activity = "PROCESSING PROMPT"
		s.speed = ("%.0f tok/s prompt" % prate) if prate > 0.0 else "reading..."
		s.extra = "prompt %d/%d tokens" % [prompt_done, prompt_total] if prompt_total > 0 else ""
	if str(s.get("totals_src", "")) != "metrics":
		_accumulate_llamacpp_slots(s, data)


static func apply_ollama_ps(s: Dictionary, ps: Dictionary) -> void:
	var ms = ps.get("models", [])
	s.link = "ONLINE"
	s.speed = ""
	s.busy = 0
	if typeof(ms) != TYPE_ARRAY or ms.is_empty():
		s.model = ""
		s.activity = "NO MODEL LOADED"
		s.extra = "Ollama running"
		return
	var m: Dictionary = ms[0] if typeof(ms[0]) == TYPE_DICTIONARY else {}
	s.model = str(m.get("name", m.get("model", "")))
	s.activity = "LOADED"
	var vram := float(m.get("size_vram", 0)) / 1048576.0
	var size := float(m.get("size", 0)) / 1048576.0
	var parts := []
	if ms.size() > 1:
		parts.append("%d models loaded" % ms.size())
	if size > 0.0:
		parts.append("%.1f GB" % (size / 1024.0) if size >= 1024.0 else "%.0f MB" % size)
	if vram > 0.0:
		parts.append("%.0f%% on GPU" % (100.0 * vram / maxf(size, 1.0)))
	parts.append("busy state not exposed")
	s.extra = " | ".join(parts)


static func apply_lmstudio(s: Dictionary, d: Dictionary) -> void:
	var ms = d.get("data", [])
	s.link = "ONLINE"
	s.speed = ""
	s.busy = 0
	var loaded := []
	if typeof(ms) == TYPE_ARRAY:
		for m in ms:
			if typeof(m) == TYPE_DICTIONARY and str(m.get("state", "")) == "loaded":
				loaded.append(m)
	if loaded.is_empty():
		s.activity = "NO MODEL LOADED"
		s.extra = "LM Studio running"
		return
	var m: Dictionary = loaded[0]
	s.model = str(m.get("id", ""))
	s.activity = "LOADED"
	var q := str(m.get("quantization", ""))
	s.extra = ("%d loaded" % loaded.size()) + ((" | " + q) if q != "" else "")


static func apply_kobold_perf(s: Dictionary, d: Dictionary) -> void:
	s.link = "ONLINE"
	var idle := bool(d.get("idle", true))
	var queue := int(d.get("queue", 0))
	var last := float(d.get("last_eval_speed", 0.0))
	if not idle or queue > 0:
		s.activity = "BUSY"
		s.busy = 2
		s.speed = ""
		s.extra = ("queue %d" % queue) + ((" | last %.1f tok/s" % last) if last > 0.0 else "")
	else:
		s.activity = "IDLE"
		s.busy = 0
		s.speed = ("last %.1f tok/s" % last) if last > 0.0 else ""
		s.extra = ""


static func _metric(txt: String, name: String) -> float:
	var total := 0.0
	var found := false
	for line in txt.split("\n"):
		if line.begins_with("#"):
			continue
		if line.begins_with(name + "{") or line.begins_with(name + " "):
			var parts := line.split(" ", false)
			if parts.size() >= 2 and parts[parts.size() - 1].is_valid_float():
				total += float(parts[parts.size() - 1])
				found = true
	return total if found else -1.0


static func apply_vllm_metrics(s: Dictionary, txt: String) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	s.link = "ONLINE"
	var running := _metric(txt, "vllm:num_requests_running")
	var waiting := _metric(txt, "vllm:num_requests_waiting")
	var gen := _metric(txt, "vllm:generation_tokens_total")
	var pin := _metric(txt, "vllm:prompt_tokens_total")
	if pin >= 0.0:
		s["tok_read"] = int(pin)
	if gen >= 0.0:
		s["tok_prod"] = int(gen)
	var prev: Dictionary = s.get("prev", {})
	var rate := -1.0
	if gen >= 0.0 and prev.has("gen"):
		var dt := now - float(prev.t)
		if dt > 0.2 and gen >= float(prev.gen):
			rate = (gen - float(prev.gen)) / dt
	if gen >= 0.0:
		s.prev = {"gen": gen, "t": now}
	if running > 0.0:
		s.activity = "GENERATING"
		s.busy = 2
		if rate > 0.0:
			s.rate = rate if float(s.get("rate", -1.0)) < 0.0 else lerpf(float(s.rate), rate, 0.5)
			s.last_rate = s.rate
		var r := float(s.get("rate", -1.0))
		s.speed = ("%.1f tok/s" % r) if r > 0.0 else ""
		s.extra = "%d running" % int(running) + ((" | %d waiting" % int(waiting)) if waiting > 0.0 else "")
	elif running == 0.0:
		s.activity = "IDLE"
		s.busy = 0
		s.rate = -1.0
		var lr := float(s.get("last_rate", -1.0))
		s.speed = ("last %.1f tok/s" % lr) if lr > 0.0 else ""
		s.extra = ("%d waiting" % int(waiting)) if waiting > 0.0 else ""
	else:
		s.activity = "ONLINE"
		s.busy = 0
		s.speed = ""
		s.extra = "metrics unavailable"


## llama.cpp /metrics (only if the server was started with --metrics): cumulative counters.
## Returns true if at least one counter was found.
static func apply_llamacpp_metrics(s: Dictionary, txt: String) -> bool:
	var p := _metric(txt, "llamacpp:prompt_tokens_total")
	var g := _metric(txt, "llamacpp:tokens_predicted_total")
	if p < 0.0 and g < 0.0:
		return false
	s["totals_src"] = "metrics"
	if p >= 0.0:
		s["tok_read"] = int(p)
	if g >= 0.0:
		s["tok_prod"] = int(g)
	return true


## Fallback when /metrics is disabled: accumulate from /slots while the screensaver runs.
## Per slot, tracks the task id and the last seen prompt-processed / decoded counts and adds
## positive increases. A new task adds its counts from zero. Tokens of a task that starts and
## finishes between two polls (1 s) can be missed, and nothing from before the screensaver
## started is counted, so this is a lower bound. Cached prompt tokens are not counted again.
static func _accumulate_llamacpp_slots(s: Dictionary, data: Array) -> void:
	var seen: Dictionary = s.get("tot_slots", {})
	var rd := int(s.get("tok_read", 0))
	var pr := int(s.get("tok_prod", 0))
	for sl in data:
		if typeof(sl) != TYPE_DICTIONARY:
			continue
		var id := int(sl.get("id", -1))
		var task := int(sl.get("id_task", -1))
		var decoded := 0
		var nt = sl.get("next_token", [])
		if typeof(nt) == TYPE_ARRAY and nt.size() > 0 and typeof(nt[0]) == TYPE_DICTIONARY:
			decoded = int(nt[0].get("n_decoded", 0))
		var p_done := int(sl.get("n_prompt_tokens_processed", 0))
		if not bool(sl.get("is_processing", false)):
			# idle slot: counters read 0; remember the task so a later task counts from zero
			seen[id] = {"task": task, "prompt": 0, "decoded": 0}
			continue
		if seen.has(id) and int(seen[id].task) == task:
			rd += maxi(0, p_done - int(seen[id].prompt))
			pr += maxi(0, decoded - int(seen[id].decoded))
		else:
			rd += maxi(0, p_done)
			pr += maxi(0, decoded)
		seen[id] = {"task": task, "prompt": p_done, "decoded": decoded}
	s["tot_slots"] = seen
	s["tok_read"] = rd
	s["tok_prod"] = pr
	s["totals_src"] = "slots"


## Compact token count: exact below 10K, then 12.4K, 1.2M, 3.4B. Negative = unknown.
static func fmt_tokens(n: int) -> String:
	if n < 0:
		return "--"
	if n < 10000:
		return str(n)
	if n < 1000000:
		return "%.1fK" % (n / 1000.0)
	if n < 1000000000:
		return "%.1fM" % (n / 1000000.0)
	return "%.1fB" % (n / 1000000000.0)


## Readout line with total tokens read (prompt/input) and produced (generated/output).
static func totals_line(s: Dictionary) -> String:
	var rd := int(s.get("tok_read", -1))
	var pr := int(s.get("tok_prod", -1))
	return "TOKENS READ %s  OUT %s" % [fmt_tokens(rd), fmt_tokens(pr)]


func primary() -> Dictionary:
	var best := {}
	for s in servers:
		if best.is_empty() or int(s.get("busy", 0)) > int(best.get("busy", 0)):
			best = s
	return best


func summary_lines(max_name: int, privacy := false) -> Array:
	if servers.is_empty():
		if scanning or not scanned_once:
			return ["[scan] SEARCHING FOR LOCAL AI...", "", ""]
		if mode == "manual":
			return ["[ai] NO SERVER AT CONFIGURED URL", "", ""]
		return ["[ai] NO LOCAL AI DETECTED", "scanning localhost...", ""]
	var p := primary()
	var label: String = BACKEND_LABEL.get(str(p.backend), str(p.backend))
	var model := shorten(str(p.get("model", "")), max_name)
	if privacy and model != "":
		model = "NEURAL-MODEL-7B"
	var l1 := "[%s] %s" % [label, model] if model != "" else "[%s]" % label
	var l2 := "STATUS: %s" % str(p.get("activity", ""))
	if str(p.get("link", "ONLINE")) == "LOADING":
		l2 = "STATUS: LOADING MODEL"
	if str(p.get("speed", "")) != "":
		l2 += "  " + str(p.speed)
	var l3 := str(p.get("extra", ""))
	if servers.size() > 1:
		var others := []
		for s in servers:
			if s != p:
				others.append("%s %s" % [BACKEND_LABEL.get(str(s.backend), str(s.backend)), str(s.get("activity", ""))])
		l3 = (l3 + " | " if l3 != "" else "") + "also: " + ", ".join(others)
	return [l1, l2, l3]


func is_busy() -> bool:
	for s in servers:
		if int(s.get("busy", 0)) > 0:
			return true
	return false
