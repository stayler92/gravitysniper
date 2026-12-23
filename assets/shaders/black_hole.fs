#version 330

in vec2 fragTexCoord;
in vec4 fragColor;

out vec4 finalColor;

uniform float u_time;
uniform float u_strength;
uniform float u_seed;
uniform float u_moving;
uniform vec2  u_tilt;

const float PI = 3.14159265;
const float TAU = 6.28318530;
// Quad half-extent expressed in exact core_radius units (r = 1.0 is the lethal event horizon).
// Must match `BLACK_HOLE_QUAD_RADIUS_MULT` in `src/game_render/world_pass.zig`.
const float QUAD_RADIUS_MULT = 3.8;

// Smooth 3D overhead-camera parallax shift along normalized radius collapse `s` in [0, 1].
// Bounded so `length(d(shift)/ds) < mouthR - floorR`, guaranteeing a unique monotonic root.
vec2 funnelShift(float s, vec2 tilt) {
    return tilt * s * (0.45 + 0.55 * s);
}

// Tron thermal depth ramp for the 3D hyperbolic throat:
// electric grid blue at the mouth -> CLU orange-red -> hot amber at horizon -> deep ember abyss.
vec3 throatDepthColor(float u, float strength) {
    vec3 colMouthBlue = vec3(0.08, 0.40, 0.66);
    vec3 colCluOrange = mix(vec3(0.90, 0.27, 0.06), vec3(1.00, 0.34, 0.06), strength);
    vec3 colHotAmber  = vec3(1.00, 0.84, 0.58);
    vec3 colDeepEmber = vec3(0.38, 0.06, 0.03);

    if (u < 0.30) {
        return mix(colMouthBlue, colCluOrange, u / 0.30);
    } else if (u < 0.56) {
        return mix(colCluOrange, colHotAmber, (u - 0.30) / 0.26);
    } else {
        return mix(colCluOrange * 1.05, colDeepEmber, (u - 0.56) / 0.44);
    }
}

void main() {
    // Centered coordinates in exact core_radius units: |p| == 1.0 is the lethal event horizon.
    vec2 p = (fragTexCoord - 0.5) * (2.0 * QUAD_RADIUS_MULT);
    float r = length(p);
    if (r > QUAD_RADIUS_MULT) discard;

    float pxW = max(max(abs(dFdx(p.x)), abs(dFdy(p.y))), 0.004);
    float strength = clamp(u_strength, 0.0, 1.0);
    float seed = fract(u_seed);
    float phase = fract(seed * 7.13);
    float isMoving = u_moving;

    // Defensively clamp parallax tilt so the 3D funnel solver stays strictly monotonic.
    vec2 tilt = u_tilt;
    float tiltLen = length(tilt);
    if (tiltLen > 0.85) tilt *= (0.85 / tiltLen);

    float mouthR = 3.25 + strength * 0.42;
    float floorR = 0.05;
    float radPow = 1.85;

    // ------------------------------------------------------------------
    // 1. Dark obsidian pit depression dimming the background grid & stars
    // ------------------------------------------------------------------
    float mouthFrac = clamp(r / mouthR, 0.0, 1.0);
    float bowlOuter = 1.0 - smoothstep(0.38, 0.98, mouthFrac);
    float bowlInner = 1.0 - smoothstep(0.88, 1.24, r);
    float bowlAlpha = clamp(bowlOuter * 0.62 + bowlInner * 0.42, 0.0, 0.95);
    // Warm deep crimson-obsidian floor tint at mid-wall, pitch black inside the throat.
    vec3 voidCol = mix(vec3(0.055, 0.012, 0.008), vec3(0.008, 0.014, 0.030), smoothstep(0.55, 0.25, mouthFrac));

    // ------------------------------------------------------------------
    // 2. Analytic 3D Hyperbolic Throat (Variant 3D: Infinite Pinpoint)
    //    Solve |p - funnelShift(s)| = mix(mouthR, floorR, s) for s in [0, 1].
    // ------------------------------------------------------------------
    vec3 throatEmission = vec3(0.0);
    float g0 = r - mouthR;
    if (g0 < 0.0) {
        float g1 = length(p - tilt) - floorR;
        float s = 1.0;
        if (g1 > 0.0) {
            float lo = 0.0;
            float hi = 1.0;
            for (int i = 0; i < 10; i++) {
                float mid = 0.5 * (lo + hi);
                float gMid = length(p - funnelShift(mid, tilt)) - mix(mouthR, floorR, mid);
                if (gMid < 0.0) {
                    lo = mid;
                } else {
                    hi = mid;
                }
            }
            s = 0.5 * (lo + hi);
        }

        // Hyperbolic depth coordinate u in [0 = flat grid mouth, 1 = distant singularity floor]
        float u = 1.0 - pow(max(1.0 - s, 0.0), 1.0 / radPow);
        float persp = 1.0 / (1.0 + 1.45 * u * u);

        vec2 local = p - funnelShift(s, tilt);
        float localR = max(length(local), 0.001);
        float ang = atan(local.y, local.x);

        // 16 static longitudinal ribs plunging straight down (4 major cardinal + 12 minor, zero spin)
        float dRib16 = localR * abs(sin(8.0 * ang)) / 8.0;
        float dRib4  = localR * abs(sin(2.0 * ang)) / 2.0;

        float minorHalfW = max(pxW * 0.62, 0.011 * persp);
        float majorHalfW = max(pxW * 1.05, 0.022 * persp);
        float minorRib = 1.0 - smoothstep(minorHalfW * 0.45, minorHalfW * 1.50, dRib16);
        float majorRib = 1.0 - smoothstep(majorHalfW * 0.45, majorHalfW * 1.50, dRib4);

        float ribEnv = smoothstep(0.0, 0.14, u) * (1.0 - smoothstep(0.84, 0.99, u));
        float ribMask = max(majorRib * 0.86, minorRib * 0.46) * ribEnv;

        // 12 continuously falling latitudinal depth rings accelerating straight into the pit
        float fallSpeed = 0.27 + strength * 0.20;
        float ringCount = 12.0;
        float ringPhase = u * ringCount - (u_time * fallSpeed + phase) * ringCount;
        float du = abs(fract(ringPhase + 0.5) - 0.5) / ringCount;
        float duPerPx = max(fwidth(u), 0.0012);
        float ringPx = du / duPerPx;
        float ringHalfPx = mix(1.05, 0.65, u) * (0.85 + 0.35 * sin(u * PI));
        float ringMask = 1.0 - smoothstep(ringHalfPx * 0.40, ringHalfPx * 1.35 + 0.55, ringPx);
        float ringEnv = smoothstep(0.0, 0.12, u) * (1.0 - smoothstep(0.85, 0.99, u))
            * (0.24 + 0.76 * sin(u * PI));
        float rings = ringMask * ringEnv;

        // Subtle interior abyss dimming inside r < 1.0 while keeping the deep shaft clearly visible
        float insideHorizon = 1.0 - smoothstep(0.92, 1.02, r);
        float peekAtten = mix(1.0, 0.74, insideHorizon * (1.0 - smoothstep(0.10, 0.92, r)));

        vec3 depthCol = throatDepthColor(u, strength);
        throatEmission = depthCol * (ribMask * 0.92 + rings * 1.08) * peekAtten;
    }

    // ------------------------------------------------------------------
    // 3. Distant glowing ember pinpoint at the bottom of the 3D shaft
    // ------------------------------------------------------------------
    float dFloor = length(p - tilt);
    float pinCore = exp(-(dFloor * dFloor) / 0.014);
    float pinHalo = exp(-(dFloor * dFloor) / 0.075);
    vec3 pinCol = mix(vec3(0.64, 0.10, 0.03), vec3(1.00, 0.62, 0.28), pinCore);
    vec3 pinpointEmission = pinCol * (pinCore * 0.44 + pinHalo * 0.18);

    // ------------------------------------------------------------------
    // 4. Laser-thin crisp Event Horizon kill ring at exact physical r = 1.0
    // ------------------------------------------------------------------
    float pulse = 0.94 + 0.06 * sin(u_time * 3.6 + phase * TAU);
    float ringDist = r - 1.0;
    float outerWidth = max(0.042, pxW * 1.45);
    float innerWidth = max(0.017, pxW * 0.68);
    float rimOrange = exp(-(ringDist * ringDist) / (outerWidth * outerWidth));
    float rimHot    = exp(-(ringDist * ringDist) / (innerWidth * innerWidth));
    float rimHalo   = smoothstep(0.88, 1.00, r) * exp(-max(r - 1.0, 0.0) * 3.8) * 0.46;

    vec3 colCluOrange = mix(vec3(1.00, 0.30, 0.06), vec3(1.00, 0.40, 0.08), strength);
    vec3 colWhiteHot  = vec3(1.00, 0.92, 0.78);
    vec3 horizonEmission = (colCluOrange * (rimOrange * 1.12 + rimHalo)
        + colWhiteHot * (rimHot * 1.05)) * pulse;

    // ------------------------------------------------------------------
    // 5. Non-spinning Moving Well indicator inside the horizon
    // ------------------------------------------------------------------
    vec3 movingEmission = vec3(0.0);
    if (isMoving > 0.5) {
        float mPulse = 0.80 + 0.20 * sin(u_time * 5.2 + phase * TAU);
        float shrink = 1.0 - fract(u_time * 0.90 + phase);
        float diamondD = abs(p.x) + abs(p.y);

        float dWidth = max(0.022, pxW * 1.0);
        float dRing1 = exp(-pow(diamondD - (0.42 + 0.03 * mPulse), 2.0) / (dWidth * dWidth));
        float dEchoR = 0.12 + 0.56 * shrink;
        float dEcho  = exp(-pow(diamondD - dEchoR, 2.0) / (dWidth * dWidth * 0.75)) * sin(shrink * PI) * 0.65;
        float dSeed  = 1.0 - smoothstep(0.08, 0.14, diamondD);

        // 4 static cardinal inward ticks (zero rotation)
        float tickW = max(0.018, pxW * 0.85);
        float axisTick = (smoothstep(0.54, 0.58, abs(p.x)) * (1.0 - smoothstep(0.76, 0.80, abs(p.x)))
                * exp(-pow(p.y, 2.0) / (tickW * tickW)))
            + (smoothstep(0.54, 0.58, abs(p.y)) * (1.0 - smoothstep(0.76, 0.80, abs(p.y)))
                * exp(-pow(p.x, 2.0) / (tickW * tickW)));

        vec3 indAmber = vec3(1.00, 0.80, 0.36);
        vec3 indHot   = vec3(1.00, 0.96, 0.86);
        movingEmission = (indAmber * (dRing1 * 0.95 + axisTick * 0.72)
            + indHot * (dSeed * 1.05 + dEcho * 0.85)) * mPulse;
    }

    // ------------------------------------------------------------------
    // 6. Clean Porter-Duff emissive-over-shadow compositing
    // ------------------------------------------------------------------
    vec3 emissive = throatEmission + pinpointEmission + horizonEmission + movingEmission;
    float emAlpha = clamp(max(emissive.r, max(emissive.g, emissive.b)), 0.0, 1.0);
    float outAlpha = clamp(max(bowlAlpha, emAlpha), 0.0, 1.0);
    if (outAlpha < 0.003) discard;

    vec3 outRgb = clamp((voidCol * bowlAlpha + emissive) / max(outAlpha, 0.001), 0.0, 1.0);
    finalColor = vec4(outRgb * fragColor.rgb, outAlpha * fragColor.a);
}
