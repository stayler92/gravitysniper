#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform float u_time;
uniform float u_strength;
uniform float u_seed;
uniform float u_moving;

const float PI = 3.14159265;
const float TAU = 6.28318530;
// Quad half-extent expressed in exact core_radius units (r = 1.0 is the lethal event horizon).
const float QUAD_RADIUS_MULT = 3.0;

mat2 rot2(float a) {
    float c = cos(a);
    float s = sin(a);
    return mat2(c, -s, s, c);
}

// Crisp segmented angular arc mask with clean anti-aliased gaps.
float segmentedArc(float ang, float segCount, float duty, float spinOffset) {
    float a = fract((ang + spinOffset) / TAU * segCount);
    float edge = 0.045;
    float inDuty = smoothstep(0.0, edge, a) * (1.0 - smoothstep(duty - edge, duty, a));
    return inDuty;
}

void main() {
    // Centered coordinates in core_radius units: r == 1.0 is the exact event horizon.
    vec2 p = (fragTexCoord - 0.5) * (2.0 * QUAD_RADIUS_MULT);
    float r = length(p);
    if (r > QUAD_RADIUS_MULT) discard;

    // Typed per-well uniforms supplied by zrend's BlackHoleUniforms.
    float strength = clamp(u_strength, 0.0, 1.0);
    float seed = fract(u_seed);
    float isMoving = u_moving;

    float spin = (seed >= 0.5) ? 1.0 : -1.0;
    float phase = fract(seed * 7.13) * TAU;
    float t = u_time * (0.85 + strength * 0.55) + phase * 1.4;
    float ang = atan(p.y, p.x);

    // ------------------------------------------------------------------
    // 1. Cybernetic vortex: precision concentric circuit rings & data arcs
    // ------------------------------------------------------------------
    float outsideMask = smoothstep(0.96, 1.03, r);
    float outerFade = smoothstep(2.94, 1.85, r);

    // Inner segmented data rail (r ~ 1.26)
    float rail1Dist = r - 1.26;
    float rail1Line = exp(-(rail1Dist * rail1Dist) / 0.0022);
    float rail1Segs = segmentedArc(ang, 6.0, 0.72, -spin * t * 1.65 + phase);

    // Mid counter-rotating precision circuit rail (r ~ 1.62)
    float rail2Dist = r - 1.62;
    float rail2Line = exp(-(rail2Dist * rail2Dist) / 0.0026);
    float rail2Segs = segmentedArc(ang, 4.0, 0.64, spin * t * 1.15 - phase * 0.7);

    // Outer containment calibration ring (r ~ 2.08)
    float rail3Dist = r - 2.08;
    float rail3Line = exp(-(rail3Dist * rail3Dist) / 0.0032);
    float rail3Segs = segmentedArc(ang, 8.0, 0.44, -spin * t * 0.62 + phase * 1.3);

    // Fine 24-tick radial reticle band between r = 1.38 and r = 1.50
    float tickBand = smoothstep(1.36, 1.39, r) * (1.0 - smoothstep(1.48, 1.52, r));
    float tickWave = pow(max(0.0, cos(24.0 * (ang + spin * t * 0.25))), 14.0);
    float radialTicks = tickBand * tickWave;

    // Clean logarithmic energy conduit spirals (integer angular harmonics -> zero seam)
    float logR = log(max(r, 0.25));
    float spiralA = pow(0.5 + 0.5 * cos(3.0 * ang - spin * (7.2 * logR - t * 2.6) + phase), 5.0);
    float spiralB = pow(0.5 + 0.5 * cos(5.0 * ang - spin * (9.5 * logR - t * 3.4) - phase), 6.0);
    float spiralDecay = outsideMask * exp(-max(r - 1.0, 0.0) * (1.65 - strength * 0.25)) * outerFade;
    float spiralArcs = (spiralA * 0.68 + spiralB * 0.36) * spiralDecay;

    // Smooth atmospheric CLU crimson-orange corona around the singularity
    float corona = outsideMask * exp(-max(r - 1.0, 0.0) * (2.05 - strength * 0.35)) * outerFade;

    float ringsCombined =
        rail1Line * (0.20 + 0.85 * rail1Segs) * 0.95 +
        rail2Line * (0.14 + 0.80 * rail2Segs) * 0.78 +
        rail3Line * (0.08 + 0.72 * rail3Segs) * 0.56 +
        radialTicks * 0.45;

    // ------------------------------------------------------------------
    // 2. Razor-sharp segmented photon ring hugging exact r = 1.0
    // ------------------------------------------------------------------
    float pulse = 0.94 + 0.06 * sin(t * 3.8 + phase);
    float ringDist = r - 1.015;
    float photonCore = exp(-(ringDist * ringDist) / (0.0018 + strength * 0.0008));
    float photonHalo = exp(-(ringDist * ringDist) / (0.018 + strength * 0.008));
    float rimSegments = 0.72 + 0.28 * segmentedArc(ang, 12.0, 0.78, -spin * t * 2.8 + phase);
    float photon = (photonCore * 1.32 + photonHalo * 0.42) * rimSegments * pulse;

    // ------------------------------------------------------------------
    // 3. Tron CLU Orange-Red hazard palette (#FF4D00 -> white-hot amber)
    // ------------------------------------------------------------------
    vec3 colDeepCrimson = vec3(0.54, 0.06, 0.02);
    vec3 colCluOrange   = mix(vec3(1.00, 0.26, 0.04), vec3(1.00, 0.38, 0.06), strength);
    vec3 colHotAmber    = vec3(1.00, 0.64, 0.22);
    vec3 colWhiteHot    = vec3(1.00, 0.94, 0.84);

    float radialT = clamp((r - 1.0) / 1.6, 0.0, 1.0);
    vec3 arcCol = mix(colHotAmber, colCluOrange, smoothstep(0.0, 0.42, radialT));
    arcCol = mix(arcCol, colDeepCrimson, smoothstep(0.55, 1.0, radialT));

    vec3 photonCol = mix(colCluOrange, colHotAmber, smoothstep(0.18, 0.65, photon));
    photonCol = mix(photonCol, colWhiteHot, smoothstep(0.65, 1.25, photon));

    // ------------------------------------------------------------------
    // 4. Pitch-black event horizon void + sharp geometric moving-well reticle
    // ------------------------------------------------------------------
    float coreMask = 1.0 - smoothstep(0.96, 1.01, r);

    // Subtle dark obsidian interior grid-ring shimmer (nearly pitch black)
    float innerRing1 = exp(-pow(r - 0.68, 2.0) / 0.0012) * 0.14;
    float innerRing2 = exp(-pow(r - 0.42, 2.0) / 0.0010) * 0.10;
    vec3 voidCol = vec3(0.006, 0.009, 0.018)
        + colCluOrange * (innerRing1 + innerRing2);

    vec3 movingGlow = vec3(0.0);
    if (isMoving > 0.5) {
        // Rotating crisp geometric diamond + crosshair reticle inside core
        float mPulse = 0.88 + 0.12 * sin(u_time * 5.2 + phase);
        vec2 mp = rot2(spin * u_time * 1.4 + phase) * p;
        float diamondD = abs(mp.x) + abs(mp.y);
        float diamondRing = exp(-pow(diamondD - 0.42, 2.0) / 0.0018);
        float centerDiamond = 1.0 - smoothstep(0.08, 0.14, diamondD);

        // 4 razor crosshair ticks on rotated axes
        float axisTick = (smoothstep(0.18, 0.22, abs(mp.x)) * (1.0 - smoothstep(0.52, 0.56, abs(mp.x))) * exp(-pow(mp.y, 2.0) / 0.0014))
            + (smoothstep(0.18, 0.22, abs(mp.y)) * (1.0 - smoothstep(0.52, 0.56, abs(mp.y))) * exp(-pow(mp.x, 2.0) / 0.0014));

        vec3 indicatorCol = vec3(1.00, 0.78, 0.28);
        vec3 indicatorHot = vec3(1.00, 0.96, 0.85);
        float mVal = (diamondRing * 1.15 + centerDiamond * 0.95 + axisTick * 0.85) * mPulse;
        movingGlow = mix(indicatorCol, indicatorHot, clamp(centerDiamond + diamondRing * 0.4, 0.0, 1.0)) * mVal;
    }

    // ------------------------------------------------------------------
    // 5. Crisp compositing over the warped Tron Grid
    // ------------------------------------------------------------------
    vec3 outerEmission = arcCol * (ringsCombined * 1.15 + spiralArcs * 0.95)
        + colDeepCrimson * (corona * 0.55)
        + colCluOrange * (corona * 0.28)
        + photonCol * (photon * 1.18);

    float outerAlpha = clamp(ringsCombined * 0.92 + spiralArcs * 0.78 + corona * 0.46 + photon * 0.96, 0.0, 1.0);
    float alpha = clamp(max(coreMask, outerAlpha), 0.0, 1.0);
    if (alpha < 0.003) discard;

    vec3 outerRgb = outerEmission / max(outerAlpha, 0.08);
    vec3 coreRgb = voidCol + movingGlow;

    vec3 col = mix(outerRgb, coreRgb, coreMask);
    col += photonCol * photon * (0.50 + 0.50 * coreMask);
    col = clamp(col, 0.0, 1.0);

    finalColor = vec4(col * fragColor.rgb, alpha * fragColor.a);
}
