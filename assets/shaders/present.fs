#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform sampler2D texture0;
uniform sampler2D u_bloom_tex;
uniform vec2 u_resolution;
uniform float u_bloom_strength;
uniform float u_scanline_strength;
uniform float u_vignette_strength;

void main() {
    vec2 uv = clamp(fragTexCoord, vec2(0.0), vec2(1.0));
    vec3 sceneCol = texture(texture0, uv).rgb;
    vec3 bloomCol = texture(u_bloom_tex, uv).rgb;

    // Gentle additive neon glow with soft-shoulder highlight protection so saturated
    // neon cyan/orange/emerald stays vivid and never blows out to flat white.
    vec3 glow = bloomCol * u_bloom_strength;
    vec3 col = sceneCol + glow * (vec3(1.0) - sceneCol * 0.35);

    // Subtle crisp grid-glass micro-scanlines (keeps thin vector lines & HUD razor sharp).
    float scanWave = 0.5 + 0.5 * sin(uv.y * u_resolution.y * 3.14159265);
    col *= (1.0 - u_scanline_strength * scanWave);

    // Clean obsidian edge vignette framing the playfield glass.
    vec2 centered = (uv - 0.5) * 2.0;
    float edgeDistSq = dot(centered, centered);
    float vig = 1.0 - u_vignette_strength * smoothstep(0.45, 1.85, edgeDistSq);
    col *= vig;

    finalColor = vec4(clamp(col, 0.0, 1.0) * fragColor.rgb, fragColor.a);
}
