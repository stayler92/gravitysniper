#version 330

in vec2 fragTexCoord;
in vec4 fragColor;
out vec4 finalColor;

uniform vec2 u_resolution;
uniform float u_aspect;
uniform float u_seed;
uniform vec2 u_parallax;
uniform vec2 u_drift;
uniform float u_star_brightness;

vec3 hash32(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yzz) * p3.zyx);
}

void main() {
    vec2 centered = (fragTexCoord - 0.5) * vec2(u_aspect, 1.0);
    vec3 sky = mix(vec3(19, 35, 58), vec3(7, 12, 20),
                   smoothstep(0.0, 1.04, length(centered))) / 255.0;

    // One sparse, stable field. Keep the stars inside their cells even at half scale.
    vec2 cell = (centered + u_parallax + u_drift) * 22.0;
    vec3 h = hash32(floor(cell) + vec2(13.37, 7.91) * u_seed);
    float distancePx = length(fract(cell) - (0.1 + h.xy * 0.8)) * u_resolution.y / 22.0;
    float size = fract(h.x * 17.3 + h.y * 31.7);
    float radius = (0.24 + 0.58 * size * size) * clamp(u_resolution.y / 800.0, 0.9, 2.0);
    float star = (1.0 - smoothstep(radius - 0.48, radius + 0.48, distancePx))
               * step(h.z, 0.46) * (0.35 + 0.65 * size);
    finalColor = vec4((sky + vec3(0.70, 0.83, 1.0) * star * u_star_brightness) * fragColor.rgb, fragColor.a);
}
