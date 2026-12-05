shader_type spatial;
render_mode unshaded, shadows_disabled, fog_disabled;

uniform vec4 top_color : source_color = vec4(0.23137, 0.30588, 0.67059, 1.0);
uniform vec4 side_color : source_color = vec4(0.20784, 0.27843, 0.58824, 1.0);
uniform vec4 shadow_color : source_color = vec4(0.14902, 0.2, 0.43529, 1.0);
uniform vec4 air_light : source_color = vec4(0.2902, 0.39216, 0.81961, 1.0);
uniform vec4 air_dark : source_color = vec4(0.18824, 0.24706, 0.52941, 1.0);
uniform float fog_start : hint_range(0.0, 1.0, 0.01) = 0.3;
uniform float fog_end : hint_range(0.0, 1.0, 0.01) = 0.95;
instance uniform float haze = 0.0;

varying vec3 world_normal;

void vertex() {
	world_normal = MODEL_NORMAL_MATRIX * NORMAL;
}

void fragment() {
	vec3 normal = normalize(world_normal);
	vec3 face = mix(side_color.rgb, shadow_color.rgb, abs(normal.z));
	face = mix(face, top_color.rgb, max(normal.y, 0.0));
	vec3 air = mix(air_light.rgb, air_dark.rgb, (SCREEN_UV.x + SCREEN_UV.y) * 0.5);
	// Screen-space fog stays still while the blocks move through it.
	float fog = smoothstep(fog_start, max(fog_end, fog_start + 0.001), SCREEN_UV.y);
	float mist = mix(haze, 1.0, fog);
	ALBEDO = mix(face, air, mist);
}
