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

float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float vnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);

    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
    const mat2 octRot = mat2(0.80, 0.60, -0.60, 0.80);
    float val = 0.0;
    float amp = 0.54;
    for (int i = 0; i < 3; i++) {
        val += amp * vnoise(p);
        p = octRot * p * 2.05 + vec2(11.3, 7.1);
        amp *= 0.5;
    }
    return val;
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
    float t = u_time * (0.78 + strength * 0.56) + phase * 1.6;
    float ang = atan(p.y, p.x);

    // ------------------------------------------------------------------
    // 1. Differential Keplerian swirl (seam-free rotated Cartesian FBM)
    // ------------------------------------------------------------------
    float rSafe = max(r, 0.16);
    float innerTwist = spin * (t * 1.45 + 3.35 / (rSafe + 0.28));
    vec2 qInner = rot2(innerTwist) * (p * (1.22 + 0.06 * sin(t * 0.7 + phase)));
    float nInner = fbm(qInner * 1.7 + vec2(phase * 1.3, -t * 0.20));

    float outerTwist = spin * (t * 0.62 + 1.95 / (rSafe + 0.55));
    vec2 qOuter = rot2(outerTwist) * p;
    float nOuter = fbm(qOuter * 1.15 - vec2(t * 0.11, phase * 0.9));

    // Periodic logarithmic spiral arms (integer angular harmonics -> zero seam).
    float logR = log(max(r, 0.22));
    float spiral2 = 0.5 + 0.5 * cos(2.0 * ang - spin * (4.8 * logR - t * 2.15) + phase);
    float spiral3 = 0.5 + 0.5 * cos(3.0 * ang - spin * (6.4 * logR - t * 2.90) + phase * 1.7);

    float filaments = mix(nInner, nOuter, smoothstep(1.08, 2.35, r));
    float wisps = smoothstep(0.20, 0.84, filaments * 0.68 + spiral2 * 0.26 + spiral3 * 0.15);

    // Subtle rotating Doppler brightening for 3D relativistic depth.
    float doppler = 0.80 + 0.26 * cos(ang - spin * t * 0.48 + phase);

    // ------------------------------------------------------------------
    // 2. Radial accretion disk & outer gravitational corona
    // ------------------------------------------------------------------
    float outsideMask = smoothstep(0.955, 1.055, r);
    float outerEdgeFade = smoothstep(2.92, 1.92, r);
    float radialDecay = exp(-max(r - 1.0, 0.0) * (1.58 - strength * 0.28));

    float diskDensity = outsideMask * radialDecay * outerEdgeFade * (0.34 + 0.86 * wisps) * doppler;
    float corona = outsideMask * exp(-max(r - 1.0, 0.0) * (2.25 - strength * 0.35)) * outerEdgeFade;

    // ------------------------------------------------------------------
    // 3. Razor-sharp cyan-white photon sphere hugging exact r = 1.0
    // ------------------------------------------------------------------
    float pulse = 0.94 + 0.06 * sin(t * 3.1 + phase);
    float ringDist = r - 1.01;
    float photonCore = exp(-(ringDist * ringDist) / (0.0028 + strength * 0.0014));
    float photonHalo = exp(-(ringDist * ringDist) / (0.022 + strength * 0.010));
    float rimSpark = 0.78
        + 0.20 * cos(4.0 * ang - spin * t * 4.2 + phase)
        + 0.12 * cos(7.0 * ang - spin * t * 6.5 + nInner * 3.8);
    float photon = (photonCore * 1.18 + photonHalo * 0.40) * rimSpark * pulse;

    // ------------------------------------------------------------------
    // 4. Deep space violet/indigo & cyan-white palette
    // ------------------------------------------------------------------
    vec3 colOuterIndigo = vec3(0.17, 0.14, 0.56);
    vec3 colMidViolet   = mix(vec3(0.45, 0.30, 0.96), vec3(0.68, 0.28, 1.00), strength);
    vec3 colHotOrchid   = mix(vec3(0.58, 0.50, 1.00), vec3(0.86, 0.45, 1.00), strength);
    vec3 colPhotonCyan  = vec3(0.54, 0.92, 1.00);
    vec3 colPhotonWhite = vec3(0.93, 0.98, 1.00);

    float radialT = clamp((r - 1.0) / 1.55, 0.0, 1.0);
    vec3 diskCol = mix(colHotOrchid, colMidViolet, smoothstep(0.0, 0.45, radialT));
    diskCol = mix(diskCol, colOuterIndigo, smoothstep(0.35, 1.0, radialT));

    float innerHeat = exp(-max(r - 1.0, 0.0) * 3.4) * wisps;
    diskCol = mix(diskCol, colPhotonCyan, clamp(innerHeat * 0.68, 0.0, 0.78));

    vec3 photonCol = mix(colMidViolet, colPhotonCyan, smoothstep(0.12, 0.62, photon));
    photonCol = mix(photonCol, colPhotonWhite, smoothstep(0.55, 1.15, photon));

    // ------------------------------------------------------------------
    // 5. Pitch-black event horizon void + moving-well amber core beacon
    // ------------------------------------------------------------------
    float coreMask = 1.0 - smoothstep(0.955, 1.015, r);
    float abyssNoise = fbm(rot2(spin * t * 0.45) * p * 2.3 + vec2(phase));
    vec3 voidCol = vec3(0.012, 0.010, 0.028)
        + vec3(0.032, 0.016, 0.072) * (1.0 - smoothstep(0.0, 0.85, r)) * abyssNoise;

    vec3 movingGlow = vec3(0.0);
    if (isMoving > 0.5) {
        float mPulse = 0.88 + 0.12 * sin(u_time * 4.6 + phase);
        float mDot = exp(-(r * r) / 0.030) * mPulse;
        float mRingDist = r - 0.36;
        float mArcs = 0.5 + 0.5 * cos(2.0 * (ang - spin * u_time * 1.9) + phase);
        float mRing = exp(-(mRingDist * mRingDist) / 0.0022) * (0.42 + 0.58 * smoothstep(0.25, 0.85, mArcs));
        vec3 amber = vec3(1.00, 0.77, 0.36);
        vec3 amberHot = vec3(1.00, 0.94, 0.78);
        movingGlow = mix(amber, amberHot, clamp(mDot * 0.8, 0.0, 1.0)) * (mDot * 0.95 + mRing * 0.75);
    }

    // ------------------------------------------------------------------
    // 6. Clean alpha compositing over the warped gravity grid
    // ------------------------------------------------------------------
    vec3 outerEmission = diskCol * (diskDensity * 1.25)
        + colOuterIndigo * (corona * 0.48)
        + photonCol * (photon * 1.12);
    float outerAlpha = clamp(diskDensity * 0.92 + corona * 0.42 + photon * 0.95, 0.0, 1.0);

    float alpha = clamp(max(coreMask, outerAlpha), 0.0, 1.0);
    if (alpha < 0.003) discard;

    vec3 outerRgb = outerEmission / max(outerAlpha, 0.08);
    vec3 coreRgb = voidCol + movingGlow;

    vec3 col = mix(outerRgb, coreRgb, coreMask);
    col += photonCol * photon * (0.52 + 0.48 * coreMask);
    col = clamp(col, 0.0, 1.0);

    finalColor = vec4(col * fragColor.rgb, alpha * fragColor.a);
}
