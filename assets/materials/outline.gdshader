shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_draw_never, depth_test_disabled, shadows_disabled;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec4 outline_color : source_color = vec4(0.15294118, 0.19215687, 0.41960785, 1.0);
uniform float outline_width : hint_range(0.0, 12.0, 0.25) = 3.0;
uniform float depth_threshold : hint_range(0.01, 1.0, 0.01) = 0.15;

float view_depth(vec2 uv, mat4 inverse_projection) {
	float depth = textureLod(depth_texture, uv, 0.0).r;
	vec4 position = inverse_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
	return -position.z / position.w;
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	vec2 offset = outline_width / VIEWPORT_SIZE;
	float center_depth = view_depth(SCREEN_UV, INV_PROJECTION_MATRIX);
	float nearest_depth = center_depth;
	// Only depth boundaries, not lighting or normal changes, should form ink lines.
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			if (x != 0 || y != 0) {
				vec2 direction = normalize(vec2(float(x), float(y)));
				nearest_depth = min(nearest_depth, view_depth(SCREEN_UV + direction * offset, INV_PROJECTION_MATRIX));
			}
		}
	}
	ALBEDO = outline_color.rgb;
	ALPHA = outline_color.a * smoothstep(depth_threshold, depth_threshold * 1.5, center_depth - nearest_depth);
}
