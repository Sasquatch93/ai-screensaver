shader_type canvas_item;
render_mode unshaded;

// Subtle CRT scanlines + vignette, drawn over the rain.
void fragment() {
	float line = mod(FRAGCOORD.y, 3.0);
	float scan = line < 1.0 ? 0.22 : 0.0;
	vec2 uv = UV - 0.5;
	float vig = smoothstep(0.35, 0.85, length(uv)) * 0.45;
	COLOR = vec4(0.0, 0.0, 0.0, clamp(scan + vig, 0.0, 0.8));
}
