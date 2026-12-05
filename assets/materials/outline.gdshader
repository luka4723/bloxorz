shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_draw_never, depth_test_disabled, shadows_disabled;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec4 outline_color : source_color = vec4(0.15294118, 0.19215687, 0.41960785, 1.0);
uniform float outline_width : hint_range(0.0, 12.0, 0.25) = 3.0;
float foreground_mask(vec2 uv) {
	// Forward+ clears reversed-Z depth to zero wherever there is no foreground.
	return textureLod(depth_texture, uv, 0.0).r > 0.0 ? 1.0 : 0.0;
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	float foreground = foreground_mask(SCREEN_UV);
	float expanded = foreground;
	// Grow the combined cutout behind itself, never between foreground surfaces.
	if (foreground == 0.0 && outline_width > 0.0) {
		int radius = int(ceil(outline_width));
		for (int y = -radius; y <= radius; y++) {
			for (int x = -radius; x <= radius; x++) {
				vec2 offset = vec2(float(x), float(y));
				if (dot(offset, offset) <= outline_width * outline_width) {
					expanded = foreground_mask(SCREEN_UV + offset / VIEWPORT_SIZE);
					if (expanded > 0.0) {
						break;
					}
				}
			}
			if (expanded > 0.0) {
				break;
			}
		}
	}
	ALBEDO = outline_color.rgb;
	ALPHA = outline_color.a * (expanded - foreground);
}
