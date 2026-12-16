class_name GpuPrefs
## GPU preference for the screensaver window, so a discrete GPU stays free for local AI.
##
## Linux: when the display is driven by an NVIDIA card and an integrated Mesa GPU
##   (amdgpu / i915 / xe) is also present, the screensaver is started with Mesa's
##   EGL/GLX vendor and DRI_PRIME=1, which renders on the integrated GPU. Otherwise the
##   default GPU is used. Set AISS_GPU=default to turn this off.
## Windows: writes the per-app "Power saving" GPU preference for this executable to
##   HKCU\Software\Microsoft\DirectX\UserGpuPreferences (same as Settings > Display >
##   Graphics; no admin rights needed). Removed again when the option is turned off.
## macOS: system default.

const WIN_KEY := "HKCU\\Software\\Microsoft\\DirectX\\UserGpuPreferences"
const WIN_VALUE := "GpuPreference=1;"
const MESA_EGL := [
	"/usr/share/glvnd/egl_vendor.d/50_mesa.json",
	"/usr/lib/x86_64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json",
	"/etc/glvnd/egl_vendor.d/50_mesa.json",
]


## Lists DRM GPUs as [{driver, pci_id, boot_vga}] (Linux only).
static func linux_gpus() -> Array:
	var out: Array = []
	var ls := []
	if OS.execute("ls", ["/sys/class/drm"], ls) != 0 or ls.is_empty():
		return out
	for name in str(ls[0]).split("\n", false):
		name = name.strip_edges()
		if not name.begins_with("card") or name.find("-") >= 0:
			continue
		var dev := "/sys/class/drm/%s/device" % name
		var ue := []
		if OS.execute("cat", [dev + "/uevent"], ue) != 0 or ue.is_empty():
			continue
		var drv := ""
		var pci := ""
		for l in str(ue[0]).split("\n", false):
			if l.begins_with("DRIVER="):
				drv = l.substr(7).strip_edges()
			elif l.begins_with("PCI_ID="):
				pci = l.substr(7).strip_edges()
		var bv := []
		OS.execute("cat", [dev + "/boot_vga"], bv)
		var boot := not bv.is_empty() and str(bv[0]).strip_edges() == "1"
		if drv != "":
			out.append({"driver": drv, "pci_id": pci, "boot_vga": boot})
	return out


## Returns [env_to_set: Dictionary, env_to_unset: Array, description: String].
static func linux_env(prefer_low_power: bool) -> Array:
	var gpus := linux_gpus()
	var boot := ""
	var integrated := ""
	for g in gpus:
		if g.boot_vga:
			boot = g.driver
		if g.driver in ["amdgpu", "i915", "xe", "radeon"] and integrated == "":
			integrated = g.driver
	var names := PackedStringArray()
	for g in gpus:
		names.append("%s%s" % [g.driver, " (display)" if g.boot_vga else ""])
	var desc := "GPUs: %s" % ", ".join(names)
	if not prefer_low_power or OS.get_environment("AISS_GPU") == "default":
		return [{}, [], desc + " -> default GPU (preference off)"]
	if boot == "nvidia" and integrated != "":
		var env := {"DRI_PRIME": "1", "__GLX_VENDOR_LIBRARY_NAME": "mesa"}
		for f in MESA_EGL:
			if FileAccess.file_exists(f):
				env["__EGL_VENDOR_LIBRARY_FILENAMES"] = f
				break
		return [env, ["__NV_PRIME_RENDER_OFFLOAD", "__VK_LAYER_NV_optimus"], desc + " -> integrated %s via DRI_PRIME=1" % integrated]
	return [{}, [], desc + " -> default GPU"]


static func apply_linux_env(prefer_low_power: bool) -> String:
	var r := linux_env(prefer_low_power)
	for k in r[0]:
		OS.set_environment(k, r[0][k])
	for k in r[1]:
		OS.unset_environment(k)
	return r[2]


static func apply_windows(prefer_low_power: bool) -> String:
	if OS.get_name() != "Windows":
		return ""
	var exe := OS.get_executable_path().replace("/", "\\")
	var out := []
	OS.execute("reg", ["query", WIN_KEY, "/v", exe], out, true)
	var current := str(out[0]) if not out.is_empty() else ""
	var has_ours := current.find(WIN_VALUE) >= 0
	if prefer_low_power and not has_ours:
		OS.execute("reg", ["add", WIN_KEY, "/v", exe, "/t", "REG_SZ", "/d", WIN_VALUE, "/f"], [], true)
		return "Windows GPU preference set to power saving"
	if not prefer_low_power and has_ours:
		OS.execute("reg", ["delete", WIN_KEY, "/v", exe, "/f"], [], true)
		return "Windows GPU preference removed"
	return "Windows GPU preference unchanged"
