shader_type canvas_item;
// The backdrop of a window opened over the game (see scenes/shop_panel.tscn).
// TEXTURE is a picture of the screen taken once when the window opens and shrunk
// (see ShopPanel._blurred_screen), so stretched over the screen it is already blurry.
// This only smooths it, darkens it and makes the edges darker still, and it never
// reads the screen, so it costs almost nothing per frame.

// 0 = invisible (the live game shows), 1 = fully shown (animated when the window opens)
uniform float amount : hint_range(0.0, 1.0) = 1.0;
// The color the picture is darkened toward, and how much
uniform vec4 tint : source_color = vec4(0.06, 0.08, 0.22, 0.55);
// How much darker the corners get
uniform float vignette : hint_range(0.0, 1.0) = 0.45;

void fragment() {
	// A few taps one texel of the small picture apart hide its pixel grid
	vec2 d = TEXTURE_PIXEL_SIZE;
	vec3 c = texture(TEXTURE, UV).rgb * 0.36;
	c += texture(TEXTURE, UV + vec2(d.x, 0.0)).rgb * 0.16;
	c += texture(TEXTURE, UV - vec2(d.x, 0.0)).rgb * 0.16;
	c += texture(TEXTURE, UV + vec2(0.0, d.y)).rgb * 0.16;
	c += texture(TEXTURE, UV - vec2(0.0, d.y)).rgb * 0.16;
	c = mix(c, tint.rgb, tint.a);
	float edge = smoothstep(0.35, 1.0, length(UV - 0.5) * 1.6);
	c *= 1.0 - vignette * edge;
	COLOR = vec4(c, amount);
}
