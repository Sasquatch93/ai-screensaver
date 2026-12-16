shader_type canvas_item;
render_mode unshaded;

// Calm drifting starfield + soft nebula gradient. Cheap: a few hashes per pixel.
uniform float drift_speed = 1.0;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float star_layer(vec2 uv, float scale, float t, float speed, float threshold) {
	vec2 p = uv * scale + vec2(t * speed, t * speed * 0.35);
	vec2 cell = floor(p);
	vec2 f = fract(p) - 0.5;
	float h = hash21(cell);
	if (h < threshold) {
		return 0.0;
	}
	vec2 off = vec2(hash21(cell + 1.7), hash21(cell + 9.2)) - 0.5;
	float d = length(f - off * 0.7);
	float twinkle = 0.65 + 0.35 * sin(t * (0.6 + h * 1.8) + h * 40.0);
	float size = 0.035 + 0.05 * (h - threshold) / max(1.0 - threshold, 0.001);
	float s = smoothstep(size, 0.0, d);
	return s * twinkle;
}

void fragment() {
	vec2 uv = UV;
	float aspect = 1.7778;
	if (SCREEN_PIXEL_SIZE.y > 0.0) {
		aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
	}
	vec2 auv = vec2(uv.x * aspect, uv.y);
	float t = TIME * drift_speed;

	// Slow background gradient drift
	vec3 deep = vec3(0.012, 0.016, 0.035);
	vec3 blue = vec3(0.03, 0.05, 0.11);
	vec3 violet = vec3(0.06, 0.035, 0.09);
	float g1 = 0.5 + 0.5 * sin(auv.x * 2.2 + t * 0.05);
	float g2 = 0.5 + 0.5 * sin(auv.y * 2.6 - t * 0.037 + 1.3);
	float neb = smoothstep(0.25, 0.95, 0.5 * g1 + 0.5 * g2);
	vec3 col = mix(deep, blue, g1 * 0.7);
	col = mix(col, violet, neb * 0.55);

	float stars = 0.0;
	stars += 0.55 * star_layer(auv, 38.0, t, 0.004, 0.965);
	stars += 0.80 * star_layer(auv + vec2(3.1, 1.7), 20.0, t, 0.009, 0.972);
	stars += 1.00 * star_layer(auv + vec2(7.7, 4.3), 11.0, t, 0.016, 0.982);
	col += vec3(0.85, 0.9, 1.0) * stars;

	// Gentle vignette
	float v = distance(uv, vec2(0.5));
	col *= 1.0 - smoothstep(0.45, 0.95, v) * 0.45;

	COLOR = vec4(col, 1.0);
}
