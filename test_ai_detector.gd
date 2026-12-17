extends SceneTree
## Unit tests for ai_detector.gd parsers with sample JSON responses.

const D := preload("res://ai_detector.gd")
var fails := 0


func check(name: String, cond: bool, detail := "") -> void:
	if cond:
		print("PASS ", name)
	else:
		fails += 1
		print("FAIL ", name, " ", detail)


func _init() -> void:
	# llama.cpp /props (real shape from llama.cpp b13265)
	var props := {"total_slots": 4, "model_alias": "example", "model_path": "/srv/models/Example-Model-7B-Instruct.i1-Q4_K_S.gguf", "build_info": "b13265"}
	check("llamacpp name from path", D.llamacpp_model_name(props) == "Example-Model-7B-Instruct.i1-Q4_K_S", D.llamacpp_model_name(props))
	check("shorten", D.shorten("Example-Model-7B-Instruct.i1-Q4_K_S", 26).length() <= 26, D.shorten("Example-Model-7B-Instruct.i1-Q4_K_S", 26))
	print("   shortened: ", D.shorten("Example-Model-7B-Instruct.i1-Q4_K_S", 26))

	var s := {"prev": {}, "rate": -1.0, "last_rate": -1.0}
	var slots1 := [{"id": 0, "is_processing": true, "id_task": 7, "n_prompt_tokens": 100, "n_prompt_tokens_processed": 100, "next_token": [{"n_decoded": 10}]}, {"id": 1, "is_processing": false}]
	D.apply_llamacpp_slots(s, slots1, 100.0)
	check("llamacpp generating", s.activity == "GENERATING", str(s))
	var slots2 := [{"id": 0, "is_processing": true, "id_task": 7, "n_prompt_tokens": 100, "n_prompt_tokens_processed": 100, "next_token": [{"n_decoded": 40}]}, {"id": 1, "is_processing": false}]
	D.apply_llamacpp_slots(s, slots2, 101.0)
	check("llamacpp tok/s ~30", s.speed.begins_with("30.0"), s.speed)
	D.apply_llamacpp_slots(s, [{"id": 0, "is_processing": false}], 102.0)
	check("llamacpp idle", s.activity == "IDLE" and str(s.speed).begins_with("last"), str(s.speed))
	var s2 := {"prev": {}}
	D.apply_llamacpp_slots(s2, [{"id": 0, "is_processing": true, "id_task": 9, "n_prompt_tokens": 500, "n_prompt_tokens_processed": 120, "next_token": [{"n_decoded": 0}]}], 1.0)
	check("llamacpp prompt", s2.activity == "PROCESSING PROMPT", str(s2.activity))

	# classification
	check("classify llamacpp", D.classify_models({"data": [{"id": "m", "owned_by": "llamacpp"}]}) == "llamacpp")
	check("classify vllm", D.classify_models({"data": [{"id": "meta-llama/Llama-3-8B", "owned_by": "vllm"}]}) == "vllm")
	check("classify generic", D.classify_models({"data": [{"id": "x", "owned_by": "organization_owner"}]}) == "openai")

	# Ollama /api/ps
	var o := {}
	D.apply_ollama_ps(o, {"models": [{"name": "llama3.1:8b", "size": 5000000000, "size_vram": 5000000000}]})
	check("ollama loaded", o.activity == "LOADED" and o.model == "llama3.1:8b" and str(o.extra).contains("100% on GPU"), str(o))
	check("ollama no fake speed", o.speed == "")
	D.apply_ollama_ps(o, {"models": []})
	check("ollama none loaded", o.activity == "NO MODEL LOADED", str(o.activity))

	# LM Studio /api/v0/models
	var l := {}
	D.apply_lmstudio(l, {"data": [{"id": "qwen2.5-7b", "state": "not-loaded"}, {"id": "mistral-7b-instruct", "state": "loaded", "quantization": "Q4_K_M"}]})
	check("lmstudio loaded", l.activity == "LOADED" and l.model == "mistral-7b-instruct", str(l))

	# KoboldCpp perf
	var k := {}
	D.apply_kobold_perf(k, {"idle": false, "queue": 1, "last_eval_speed": 22.5})
	check("kobold busy", k.activity == "BUSY" and str(k.extra).contains("last 22.5 tok/s"), str(k))
	D.apply_kobold_perf(k, {"idle": true, "queue": 0, "last_eval_speed": 22.5})
	check("kobold idle", k.activity == "IDLE", str(k))
	check("kobold name", D.kobold_model_name({"result": "koboldcpp/Model-X.gguf"}) == "Model-X")

	# vLLM metrics
	var v := {"prev": {}, "rate": -1.0, "last_rate": -1.0}
	var m1 := "# HELP\nvllm:num_requests_running{model_name=\"x\"} 2.0\nvllm:num_requests_waiting{model_name=\"x\"} 1.0\nvllm:generation_tokens_total{model_name=\"x\"} 1000.0\n"
	D.apply_vllm_metrics(v, m1)
	check("vllm generating", v.activity == "GENERATING" and str(v.extra).contains("2 running"), str(v))
	v.prev.t = Time.get_ticks_msec() / 1000.0 - 1.0
	var m2 := "vllm:num_requests_running{model_name=\"x\"} 2.0\nvllm:generation_tokens_total{model_name=\"x\"} 1050.0\n"
	D.apply_vllm_metrics(v, m2)
	check("vllm tok/s ~50", str(v.speed).begins_with("5") or str(v.speed).begins_with("4"), str(v.speed))
	D.apply_vllm_metrics(v, "vllm:num_requests_running 0.0\n")
	check("vllm idle", v.activity == "IDLE", str(v.activity))

	# token totals: formatting
	check("fmt small", D.fmt_tokens(0) == "0" and D.fmt_tokens(987) == "987" and D.fmt_tokens(9999) == "9999", D.fmt_tokens(9999))
	check("fmt K", D.fmt_tokens(12400) == "12.4K", D.fmt_tokens(12400))
	check("fmt M", D.fmt_tokens(1234567) == "1.2M", D.fmt_tokens(1234567))
	check("fmt unknown", D.fmt_tokens(-1) == "--")

	# llama.cpp /slots accumulation
	var ts := {}
	D.apply_llamacpp_slots(ts, [{"id": 0, "is_processing": true, "id_task": 1, "n_prompt_tokens": 500, "n_prompt_tokens_processed": 300, "n_prompt_tokens_cache": 200, "next_token": [{"n_decoded": 10}]}], 1.0)
	check("slots totals first sight", int(ts.tok_read) == 300 and int(ts.tok_prod) == 10, str(ts))
	D.apply_llamacpp_slots(ts, [{"id": 0, "is_processing": true, "id_task": 1, "n_prompt_tokens": 500, "n_prompt_tokens_processed": 300, "next_token": [{"n_decoded": 45}]}], 2.0)
	check("slots totals grow", int(ts.tok_read) == 300 and int(ts.tok_prod) == 45, str(ts))
	D.apply_llamacpp_slots(ts, [{"id": 0, "is_processing": false, "id_task": 1, "n_prompt_tokens": 0, "n_prompt_tokens_processed": 0, "next_token": [{"n_decoded": 0}]}], 3.0)
	check("slots totals keep after idle", int(ts.tok_read) == 300 and int(ts.tok_prod) == 45, str(ts))
	D.apply_llamacpp_slots(ts, [{"id": 0, "is_processing": true, "id_task": 2, "n_prompt_tokens": 50, "n_prompt_tokens_processed": 50, "next_token": [{"n_decoded": 5}]}, {"id": 1, "is_processing": true, "id_task": 3, "n_prompt_tokens": 20, "n_prompt_tokens_processed": 20, "next_token": [{"n_decoded": 0}]}], 4.0)
	check("slots totals new task + second slot", int(ts.tok_read) == 370 and int(ts.tok_prod) == 50, str(ts))
	check("totals line", D.totals_line(ts) == "TOKENS READ 370  OUT 50", D.totals_line(ts))
	check("totals line unknown", D.totals_line({}) == "TOKENS READ --  OUT --", D.totals_line({}))

	# llama.cpp /metrics counters win over slot accumulation
	var tm := {}
	var mt := "# HELP llamacpp:prompt_tokens_total Number of prompt tokens processed.\nllamacpp:prompt_tokens_total 123456\nllamacpp:tokens_predicted_total 65432\n"
	check("llama metrics parsed", D.apply_llamacpp_metrics(tm, mt) and int(tm.tok_read) == 123456 and int(tm.tok_prod) == 65432, str(tm))
	D.apply_llamacpp_slots(tm, [{"id": 0, "is_processing": true, "id_task": 5, "n_prompt_tokens_processed": 10, "next_token": [{"n_decoded": 3}]}], 5.0)
	check("metrics totals kept", int(tm.tok_read) == 123456 and int(tm.tok_prod) == 65432, str(tm))
	check("llama metrics absent", not D.apply_llamacpp_metrics({}, "# nothing\n"))
	check("metrics line format", D.totals_line(tm) == "TOKENS READ 123.5K  OUT 65.4K", D.totals_line(tm))

	# vLLM prompt + generation totals
	var vt := {"prev": {}, "rate": -1.0, "last_rate": -1.0}
	D.apply_vllm_metrics(vt, "vllm:num_requests_running 1.0\nvllm:prompt_tokens_total 2000.0\nvllm:generation_tokens_total 800.0\n")
	check("vllm totals", int(vt.tok_read) == 2000 and int(vt.tok_prod) == 800, str(vt))

	check("normalize", D.normalize_url("127.0.0.1:1234/v1/") == "http://127.0.0.1:1234", D.normalize_url("127.0.0.1:1234/v1/"))
	print("RESULT failures=", fails)
	quit(1 if fails > 0 else 0)
