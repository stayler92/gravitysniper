#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform sampler2D texture0;
uniform vec2 u_texel_size;
uniform float u_threshold;
uniform float u_soft_knee;
uniform float u_gain;

// Soft-knee bloom extraction with 4-tap box downsample to keep thin neon lines flicker-free.
vec3 extractBright(vec3 c) {
    // Use max-channel + luminance blend so saturated pure neon hues (cyan, orange-red,
    // magenta, emerald) radiate cleanly while dark obsidian floor stays strictly zero.
    float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
    float peak = max(c.r, max(c.g, c.b));
    float br = mix(lum, peak, 0.65);

    float knee = max(u_soft_knee, 0.001);
    float soft = clamp(br - u_threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / (4.0 * knee);
    float contrib = max(soft, br - u_threshold) / max(br, 0.0001);
    return c * contrib * u_gain;
}

void main() {
    vec2 h = u_texel_size * 0.5;
    vec2 uv0 = clamp(fragTexCoord + vec2(-h.x, -h.y), vec2(0.001), vec2(0.999));
    vec2 uv1 = clamp(fragTexCoord + vec2( h.x, -h.y), vec2(0.001), vec2(0.999));
    vec2 uv2 = clamp(fragTexCoord + vec2(-h.x,  h.y), vec2(0.001), vec2(0.999));
    vec2 uv3 = clamp(fragTexCoord + vec2( h.x,  h.y), vec2(0.001), vec2(0.999));

    vec3 sum = extractBright(texture(texture0, uv0).rgb)
             + extractBright(texture(texture0, uv1).rgb)
             + extractBright(texture(texture0, uv2).rgb)
             + extractBright(texture(texture0, uv3).rgb);

    finalColor = vec4(clamp(sum * 0.25, 0.0, 1.0), 1.0);
}
