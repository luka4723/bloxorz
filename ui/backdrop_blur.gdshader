shader_type canvas_item;
// Blurs and darkens everything already drawn under this rect, for a window
// opened over the game (see scenes/shop_panel.tscn). The edges get darker still.
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
// 0 = sharp, 1 = fully blurred and darkened (animated when the window opens)
uniform float amount : hint_range(0.0, 1.0) = 1.0;
// How much the picture is blurred at amount = 1, in mipmap levels
uniform float blur : hint_range(0.0, 6.0) = 3.5;
// The color the picture is darkened toward, and how much
uniform vec4 tint : source_color = vec4(0.06, 0.08, 0.22, 0.55);
// How much darker the corners get
uniform float vignette : hint_range(0.0, 1.0) = 0.45;

void fragment() {
	float lod = blur * amount;
	// A mipmap alone gives blocky blur, a few taps around it smooth it out
	vec2 step = SCREEN_PIXEL_SIZE * exp2(lod);
	vec3 c = textureLod(screen_tex, SCREEN_UV, lod).rgb * 0.36;
	c += textureLod(screen_tex, SCREEN_UV + vec2(step.x, 0.0), lod).rgb * 0.16;
	c += textureLod(screen_tex, SCREEN_UV - vec2(step.x, 0.0), lod).rgb * 0.16;
	c += textureLod(screen_tex, SCREEN_UV + vec2(0.0, step.y), lod).rgb * 0.16;
	c += textureLod(screen_tex, SCREEN_UV - vec2(0.0, step.y), lod).rgb * 0.16;
	c = mix(c, tint.rgb, tint.a * amount);
	float edge = smoothstep(0.35, 1.0, length(SCREEN_UV - 0.5) * 1.6);
	c *= 1.0 - vignette * edge * amount;
	COLOR = vec4(c, 1.0);
}
