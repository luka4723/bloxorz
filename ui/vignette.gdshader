shader_type canvas_item;
// Darkens the edges of the screen toward a deep blue, so the eye goes to the middle.
// Drawn over the 3D view and under the HUD. Plain blending, no screen texture, so it
// costs next to nothing.
uniform vec4 tint : source_color = vec4(0.04, 0.05, 0.16, 1.0);
// How dark the corners get, 0 is no vignette
uniform float strength : hint_range(0.0, 1.0) = 0.55;
// Distance from the middle (1 is the middle of a screen edge) where darkening starts and is full
uniform float inner : hint_range(0.0, 2.0) = 0.55;
uniform float outer : hint_range(0.0, 2.0) = 1.35;

void fragment() {
	// A little rounder than the screen, so the long sides darken less than the corners
	vec2 p = (UV - 0.5) * 2.0 * vec2(1.0, 0.9);
	float d = length(p);
	float a = smoothstep(inner, outer, d) * strength;
	COLOR = vec4(tint.rgb, a);
}
