#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform sampler2D texture0;
uniform int u_well_count;
uniform vec4 u_arena_uv;
uniform float u_aspect;
uniform float u_time;
uniform float u_softening_uv;
uniform float u_lens_strength;
uniform float u_chromatic_strength;
uniform float u_einstein_glow;
uniform vec4 u_wells[8];

void main() {
    vec2 uv = clamp(fragTexCoord, vec2(0.0), vec2(1.0));
    if (u_well_count <= 0 || u_lens_strength <= 0.0001) {
        finalColor = texture(texture0, uv) * fragColor;
        return;
    }

    // Arena UV bounds (handles letterbox/pillarbox cleanly and keeps outer frame unwarped).
    vec2 arenaMin = min(u_arena_uv.xy, u_arena_uv.zw);
    vec2 arenaMax = max(u_arena_uv.xy, u_arena_uv.zw);
    vec2 arenaSize = max(arenaMax - arenaMin, vec2(0.001));
    vec2 rel = (uv - arenaMin) / arenaSize;
    float edgeX = min(rel.x, 1.0 - rel.x);
    float edgeY = min(rel.y, 1.0 - rel.y);
    float arenaTaper = smoothstep(0.0, 0.045, edgeX) * smoothstep(0.0, 0.055, edgeY);

    if (arenaTaper <= 0.0001) {
        finalColor = texture(texture0, uv) * fragColor;
        return;
    }

    float aspect = max(u_aspect, 0.1);
    vec2 totalOffset = vec2(0.0);
    float maxCaustic = 0.0;
    float totalChrom = 0.0;

    for (int i = 0; i < 8; i++) {
        if (i >= u_well_count) break;
        vec4 w = u_wells[i];
        vec2 center = w.xy;
        float rCore = max(w.z, 0.002);
        float signedMass = w.w;
        float absMass = abs(signedMass);
        if (absMass < 0.01) continue;

        vec2 delta = uv - center;
        vec2 p = vec2(delta.x * aspect, delta.y);
        float r = length(p);
        vec2 dir = (r > 1e-5) ? (p / r) : vec2(1.0, 0.0);
        float rn = r / rCore;

        float mScale = clamp(pow(absMass, 0.55), 0.35, 2.2) * u_lens_strength;
        float outerR = clamp(5.8 * sqrt(mScale + 0.25), 4.0, 9.5);
        float env = 1.0 - smoothstep(1.25, outerR, rn);
        env *= env;
        if (env <= 0.0001) continue;

        if (signedMass > 0.0) {
            // Black Hole (converging gravitational lens): pulls sample inward toward the
            // singularity so background stars, grid, and grazing projectiles bend outward
            // into curved Einstein arcs around the photon sphere.
            float softN = clamp((u_softening_uv / rCore) * 0.14, 0.04, 0.65);
            float rawDeflect = (3.6 * mScale) / (pow(max(rn, 0.55), 2.15) + softN) * env;
            float maxDeflect = 0.86 * rn;
            float deflectN = (rawDeflect * maxDeflect) / (rawDeflect + maxDeflect + 1e-4);

            vec2 offP = -dir * (deflectN * rCore);
            totalOffset += vec2(offP.x / aspect, offP.y);

            // Einstein-ring gravitational focusing near the photon sphere (rn ~ 1.05..1.55).
            float ringBand = exp(-pow((rn - 1.18) / 0.38, 2.0));
            maxCaustic = max(maxCaustic, ringBand * clamp(mScale, 0.0, 1.6));
            totalChrom += deflectN * env;
        } else {
            // White Hole (diverging anti-gravity lens): pushes sample radially outward,
            // refracting starlight and passing projectiles away from the crystalline dome.
            float softN = clamp((u_softening_uv / rCore) * 0.16, 0.06, 0.65);
            float rawPush = (1.75 * mScale) / (pow(max(rn, 0.85), 2.2) + softN) * env;
            float pushN = min(rawPush, 0.65);

            vec2 offP = dir * (pushN * rCore);
            totalOffset += vec2(offP.x / aspect, offP.y);

            float whBand = exp(-pow((rn - 1.24) / 0.36, 2.0));
            maxCaustic = max(maxCaustic, whBand * 0.55 * clamp(mScale, 0.0, 1.5));
            totalChrom += pushN * env * 0.85;
        }
    }

    totalOffset *= arenaTaper;
    float offSq = dot(totalOffset, totalOffset);
    if (offSq < 1e-10) {
        finalColor = texture(texture0, uv) * fragColor;
        return;
    }

    vec2 uvMin = arenaMin + vec2(0.001);
    vec2 uvMax = arenaMax - vec2(0.001);
    float chrom = clamp(u_chromatic_strength * totalChrom * arenaTaper, 0.0, 0.24);

    vec3 col;
    if (chrom > 0.002) {
        vec2 uvR = clamp(uv + totalOffset * (1.0 + chrom), uvMin, uvMax);
        vec2 uvG = clamp(uv + totalOffset, uvMin, uvMax);
        vec2 uvB = clamp(uv + totalOffset * (1.0 - chrom), uvMin, uvMax);
        col = vec3(
            texture(texture0, uvR).r,
            texture(texture0, uvG).g,
            texture(texture0, uvB).b
        );
    } else {
        col = texture(texture0, clamp(uv + totalOffset, uvMin, uvMax)).rgb;
    }

    // Multiplicative Einstein-ring caustic brightening: empty void stays obsidian black while
    // lensed star arcs and grazing projectile trails shimmer brighter around the photon sphere.
    col *= (1.0 + maxCaustic * u_einstein_glow * arenaTaper);
    col = clamp(col, 0.0, 1.0);

    finalColor = vec4(col * fragColor.rgb, fragColor.a);
}
