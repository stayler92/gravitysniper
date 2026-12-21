#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform sampler2D texture0;
uniform vec2 u_texel_step;

// 9-tap separable Gaussian blur implemented with 5 bilinearly-offset texture taps.
// Clamps UVs strictly inside [0.001, 0.999] so neon borders never wrap-bleed across edges.
void main() {
    vec2 uv = clamp(fragTexCoord, vec2(0.001), vec2(0.999));
    vec2 step = u_texel_step * 1.35;
    vec2 off1 = step * 1.38461538;
    vec2 off2 = step * 3.23076923;

    vec3 col = texture(texture0, uv).rgb * 0.22702703;
    col += texture(texture0, clamp(uv + off1, vec2(0.001), vec2(0.999))).rgb * 0.31621622;
    col += texture(texture0, clamp(uv - off1, vec2(0.001), vec2(0.999))).rgb * 0.31621622;
    col += texture(texture0, clamp(uv + off2, vec2(0.001), vec2(0.999))).rgb * 0.07027027;
    col += texture(texture0, clamp(uv - off2, vec2(0.001), vec2(0.999))).rgb * 0.07027027;

    finalColor = vec4(col, 1.0);
}
