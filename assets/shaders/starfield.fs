#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform float u_time;
uniform vec2 u_resolution;
uniform float u_aspect;
uniform float u_seed;
uniform vec2 u_parallax;
uniform vec2 u_drift;
uniform float u_star_brightness;
uniform float u_nebula_strength;

const float TAU = 6.28318530;

// Fast deterministic 2D -> 3D hash (no trig artifacts, stable across large coordinates).
vec3 hash32(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yzz) * p3.zyx);
}

float hash21(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float valueNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Crisp multi-octave wispy nebula noise (6 octaves so it stays detailed even at 4K).
float fbmDetail(vec2 p) {
    float v = 0.0;
    float amp = 0.5;
    mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
    for (int i = 0; i < 6; i++) {
        v += amp * valueNoise(p);
        p = rot * p * 2.04 + vec2(13.7, 9.2);
        amp *= 0.5;
    }
    return v;
}

// Natural stellar tint harmonized with Gravity Sniper's obsidian-and-neon aesthetic.
vec3 starColor(float temp) {
    vec3 iceBlue   = vec3(0.58, 0.86, 1.00);
    vec3 pureWhite = vec3(0.94, 0.98, 1.00);
    vec3 cyanTint  = vec3(0.42, 0.94, 1.00);
    vec3 warmGold  = vec3(1.00, 0.85, 0.64);
    if (temp < 0.42) return mix(iceBlue, pureWhite, temp / 0.42);
    if (temp < 0.78) return mix(pureWhite, cyanTint, (temp - 0.42) / 0.36);
    return mix(pureWhite, warmGold, (temp - 0.78) / 0.22);
}

// Pixel-exact anti-aliased pinpoint star layer.
// Star radii are evaluated in physical screen pixels (`dPx`) so stars remain tack-sharp
// 1-3px pinpoints from 720p up through native 4K instead of scaling up into blurry blobs.
vec3 starLayer(
    vec2 coord,
    float scale,
    float layerSeed,
    float density,
    float minRadiusPx,
    float maxRadiusPx,
    float flareWeight,
    float resY,
    float time
) {
    vec2 p = coord * scale + vec2(layerSeed * 37.3, layerSeed * 19.7);
    vec2 gv = fract(p) - 0.5;
    vec2 id = floor(p);

    // Exact conversion from cell-space distance to physical screen pixels.
    float cellToPx = resY / scale;
    // Gentle resolution compensation so 4K stars stay readable yet razor-sharp.
    float dpiScale = clamp(pow(resY / 900.0, 0.45), 0.90, 1.55);

    vec3 acc = vec3(0.0);
    for (int oy = -1; oy <= 1; oy++) {
        for (int ox = -1; ox <= 1; ox++) {
            vec2 offs = vec2(float(ox), float(oy));
            vec2 cellId = id + offs;
            vec3 h = hash32(cellId + vec2(layerSeed * 11.1, layerSeed * 23.4));
            if (h.z > density) continue;

            // Jittered star center inside the cell.
            vec2 starPos = offs + (h.xy - 0.5) * 0.78;
            vec2 diffPx = (gv - starPos) * cellToPx;
            float dPx = length(diffPx);

            float sizeHash = fract(h.x * 17.3 + h.y * 31.7);
            float sizeCurve = sizeHash * sizeHash;
            float rPx = mix(minRadiusPx, maxRadiusPx, sizeCurve) * dpiScale;
            float lum = mix(0.28, 1.0, sizeCurve);

            // Tack-sharp anti-aliased pinpoint star disk (1-pixel AA edge, zero blurry puff).
            float core = 1.0 - smoothstep(max(rPx - 0.55, 0.0), rPx + 0.65, dPx);

            // Tight micro-glint tightly hugging the core (only ~1.5-2.5px).
            float glint = exp(-dPx / (rPx * 1.15 + 0.65)) * 0.16;

            // Razor-thin 1px 4-point diffraction cross only on the brightest near stars.
            float flare = 0.0;
            if (flareWeight > 0.0 && sizeHash > 0.78) {
                float spikeLen = (4.5 + 5.5 * sizeCurve) * dpiScale;
                float spikeThick = 0.85 * dpiScale;
                float spikeH = (1.0 - smoothstep(0.0, spikeThick, abs(diffPx.y))) * exp(-abs(diffPx.x) / spikeLen);
                float spikeV = (1.0 - smoothstep(0.0, spikeThick, abs(diffPx.x))) * exp(-abs(diffPx.y) / spikeLen);
                flare = (spikeH + spikeV) * flareWeight * smoothstep(0.78, 1.0, sizeHash);
            }

            // Gentle asynchronous scintillation.
            float twinklePhase = fract(h.z * 91.7) * TAU;
            float twinkleSpeed = mix(1.2, 3.4, fract(h.x * 43.1));
            float twinkle = 0.82 + 0.18 * sin(time * twinkleSpeed + twinklePhase);

            vec3 tint = starColor(fract(h.y * 53.9 + h.z * 19.1));
            // White-hot center core fading into subtle stellar tint on the rim/glint.
            vec3 coreCol = mix(tint, vec3(1.0), 0.55 * core);
            acc += (coreCol * core + tint * (glint + flare)) * lum * twinkle;
        }
    }
    return acc;
}

void main() {
    float aspect = max(u_aspect, 0.1);
    float resY = max(u_resolution.y, 1.0);
    vec2 centered = (fragTexCoord - 0.5) * vec2(aspect, 1.0);
    vec2 seedOff = vec2(u_seed * 13.37, u_seed * 7.91);

    // ------------------------------------------------------------------
    // 1. Deep crisp obsidian void + ultra-subtle detailed space dust
    // ------------------------------------------------------------------
    float radial = length(centered);
    vec3 col = mix(vec3(0.009, 0.021, 0.048), vec3(0.003, 0.008, 0.020), smoothstep(0.0, 1.15, radial));

    if (u_nebula_strength > 0.001) {
        vec2 nebCoordA = centered * 2.4 + (u_parallax * 0.06 + u_drift * 0.04) + seedOff;
        vec2 nebCoordB = centered * 3.8 + (u_parallax * 0.11 + u_drift * 0.08) - seedOff * 0.6;
        float nA = fbmDetail(nebCoordA);
        float nB = fbmDetail(nebCoordB + vec2(nA * 0.75, -nA * 0.55));

        float wispCyan = smoothstep(0.48, 0.82, nA) * smoothstep(0.36, 0.78, nB);
        float wispIndigo = smoothstep(0.44, 0.80, nB) * (1.0 - smoothstep(0.54, 0.88, nA));

        col += vec3(0.014, 0.105, 0.195) * wispCyan * u_nebula_strength;
        col += vec3(0.048, 0.026, 0.130) * wispIndigo * (u_nebula_strength * 0.85);
    }

    // ------------------------------------------------------------------
    // 2. Three tack-sharp pixel-space parallax star layers (far -> mid -> near)
    // ------------------------------------------------------------------
    // Layer 1: Distant deep-field pinpoint star dust (slowest parallax)
    vec2 uvFar = centered + u_parallax * 0.14 + u_drift * 0.12 + seedOff * 0.25;
    vec3 starsFar = starLayer(uvFar, 42.0, 1.0 + u_seed, 0.66, 0.40, 0.90, 0.0, resY, u_time) * 0.58;

    // Layer 2: Mid-field crisp pinpoint stars (medium parallax)
    vec2 uvMid = centered + u_parallax * 0.38 + u_drift * 0.34 + seedOff * 0.55;
    vec3 starsMid = starLayer(uvMid, 24.0, 2.0 + u_seed, 0.56, 0.55, 1.25, 0.16, resY, u_time) * 0.88;

    // Layer 3: Near foreground bright stars with 1px diffraction spikes (fastest parallax)
    vec2 uvNear = centered + u_parallax * 0.82 + u_drift * 0.72 + seedOff * 0.95;
    vec3 starsNear = starLayer(uvNear, 13.0, 3.0 + u_seed, 0.46, 0.75, 1.65, 0.42, resY, u_time) * 1.12;

    col += (starsFar + starsMid + starsNear) * u_star_brightness;
    col = clamp(col, 0.0, 1.0);

    finalColor = vec4(col * fragColor.rgb, fragColor.a);
}
