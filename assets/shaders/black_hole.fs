#version 330

in vec2 fragTexCoord;
in vec4 fragColor;
out vec4 finalColor;

// Both polarities share the same clock and geometry. The CPU reverses travel for push.
uniform float u_progress;
uniform float u_push;
uniform float u_extent;

const float PI = 3.14159265;

float stroke(float d, float width, float px) {
    return 1.0 - smoothstep(0.5 * (width - px), 0.5 * (width + px), abs(d));
}

void main() {
    // The rim is fixed at one physical core radius, regardless of mass or phase.
    vec2 p = (fragTexCoord - 0.5) * (2.0 * u_extent);
    float px = max(length(dFdx(p)), 0.0001);
    float r = length(p);
    if (r >= u_extent) discard;

    vec3 tint = fragColor.rgb;
    vec3 glow = mix(vec3(1.0, 0.32, 0.0), vec3(0.16, 0.67, 1.0), u_push);
    float d = max(r - 1.0, 0.0);
    float halo = (0.58 * exp(-d * 18.0) + 0.23 * exp(-d * 3.5))
               * (1.0 - smoothstep(1.8, u_extent, r));
    vec3 dark = mix(vec3(0.004, 0.004, 0.012), glow * 0.20, pow(min(r, 1.0), 14.0));
    float light = length(p + vec2(0.28, 0.34) * (1.0 - min(r, 1.0)));
    vec3 pale = mix(vec3(0.79, 0.89, 0.96), vec3(0.29, 0.65, 0.89), light * light);
    vec3 face = mix(dark, pale, u_push);
    float body = 1.0 - smoothstep(1.0 - px * 0.5, 1.0 + px * 0.5, r);
    float alpha = mix(halo, 1.0, body);
    vec3 rgb = mix(glow * halo, face, body);

    float diagonal = abs(p.x + p.y) * 0.7071;
    vec3 highlight = mix(vec3(1.0, 0.91, 0.69), vec3(1.0), u_push);
    vec3 edge = mix(tint, highlight, smoothstep(0.12, 0.98, diagonal));
    float rim = stroke(r - 1.0, max(1.25 * px, 0.025), px);
    rgb = mix(rgb, edge, rim);
    alpha = mix(alpha, 1.0, rim);

    // Fold the angle every half turn to draw two opposite tapered spirals.
    if (r > 1.0 && r < 2.0) {
        float u = u_progress;
        float inner = 1.0 + 0.46 * (1.0 - u);
        float span = 0.4 * (1.0 - u * u);
        float f = mod(u * 1.65 - 0.94 - atan(p.y, p.x), PI) * 0.5;
        float taper = smoothstep(0.0, 0.31, f) * (1.0 - smoothstep(0.31, 1.0, f));
        float arc = stroke(r - inner - f * span, max(1.1 * px, 0.02), px)
                  * taper * 0.9 * pow(max(0.0, sin(PI * u)), 0.7);
        rgb = mix(rgb, mix(tint, highlight, 0.32), arc);
        alpha = mix(alpha, 1.0, arc);
    }
    finalColor = vec4(rgb / max(alpha, 0.0001), alpha * fragColor.a);
}
