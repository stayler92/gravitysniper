#version 330

in vec2 fragTexCoord;
in vec4 fragColor;
out vec4 finalColor;

uniform vec2 u_world_size;
uniform float u_grid_step;
uniform int u_cols;
uniform int u_rows;
uniform int u_major_stride;
uniform float u_line_width_px;
uniform float u_softening_sq;
uniform int u_well_count;
// Per-well packed `(world_x, world_y, mass * field_scale, 0.0)`.
uniform vec4 u_wells[8];

uniform vec4 u_flat_minor;
uniform vec4 u_flat_major;
uniform vec4 u_bh_mild;
uniform vec4 u_bh_mid;
uniform vec4 u_bh_deep;
uniform vec4 u_wh_mild;
uniform vec4 u_wh_mid;
uniform vec4 u_wh_peak;

const float GRID_EDGE_MARGIN = 72.0;
const float GRID_MAX_SINK_DEPTH = 340.0;
const float GRID_DEPTH_KNEE = 0.72;
const float GRID_COLOR_REF_DEPTH = 210.0;
const float GRID_MAX_PINCH_FRAC = 0.95;
const float GRID_PINCH_KNEE = 0.39;
const float GRID_RANGE_MAX_SQ = 320.0 * 320.0;

float edgeTaper(vec2 p) {
    float tx = smoothstep(0.0, GRID_EDGE_MARGIN, min(p.x, u_world_size.x - p.x));
    float ty = smoothstep(0.0, GRID_EDGE_MARGIN, min(p.y, u_world_size.y - p.y));
    return tx * ty;
}

vec2 forwardWarp(vec2 p) {
    float taper = edgeTaper(p);
    if (u_well_count <= 0 || taper <= 0.0) {
        return p;
    }

    vec2 pinch = vec2(0.0);
    for (int i = 0; i < 8; i++) {
        if (i >= u_well_count) break;
        vec4 w = u_wells[i];
        vec2 d = w.xy - p;
        float r2 = dot(d, d);
        if (r2 < GRID_RANGE_MAX_SQ) {
            float signed_mass = w.z;
            float sign_m = (signed_mass < 0.0) ? -1.0 : 1.0;
            float mag = abs(signed_mass) / (r2 + u_softening_sq);
            float range = 1.0 - smoothstep(100.0, 320.0, sqrt(r2));
            float pull_frac = GRID_MAX_PINCH_FRAC * (mag / (mag + GRID_PINCH_KNEE)) * taper * range * sign_m;
            pinch += d * pull_frac;
        }
    }
    return p + pinch;
}

float evalDepth(vec2 p) {
    float taper = edgeTaper(p);
    if (u_well_count <= 0 || taper <= 0.0) {
        return 0.0;
    }
    float signed_intensity = 0.0;
    for (int i = 0; i < 8; i++) {
        if (i >= u_well_count) break;
        vec4 w = u_wells[i];
        vec2 d = w.xy - p;
        float r2 = dot(d, d);
        float signed_mass = w.z;
        float sign_m = (signed_mass < 0.0) ? -1.0 : 1.0;
        signed_intensity += sign_m * (abs(signed_mass) / (r2 + u_softening_sq));
    }
    float abs_i = abs(signed_intensity);
    float depth_sign = (signed_intensity < 0.0) ? -1.0 : 1.0;
    return depth_sign * taper * GRID_MAX_SINK_DEPTH * (abs_i / (abs_i + GRID_DEPTH_KNEE));
}

vec4 depthColor(float depth, bool is_major) {
    vec4 flat_col = is_major ? u_flat_major : u_flat_minor;
    float alpha_scale = is_major ? 1.0 : 0.78;

    if (depth < 0.0) {
        float t = clamp((-depth) / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
        vec4 col;
        if (t < 0.34) {
            col = mix(flat_col, u_wh_mild, t / 0.34);
        } else if (t < 0.70) {
            col = mix(u_wh_mild, u_wh_mid, (t - 0.34) / 0.36);
        } else {
            col = mix(u_wh_mid, u_wh_peak, (t - 0.70) / 0.30);
        }
        if (!is_major) col.a *= (alpha_scale + 0.22 * t);
        return col;
    }

    float t = clamp(depth / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
    vec4 col;
    if (t < 0.34) {
        col = mix(flat_col, u_bh_mild, t / 0.34);
    } else if (t < 0.70) {
        col = mix(u_bh_mild, u_bh_mid, (t - 0.34) / 0.36);
    } else {
        col = mix(u_bh_mid, u_bh_deep, (t - 0.70) / 0.30);
    }
    if (!is_major) col.a *= (alpha_scale + 0.22 * t);
    return col;
}

void blendOver(inout vec3 dst_premul, inout float dst_a, vec4 src, float cov) {
    float sa = src.a * cov;
    if (sa <= 0.0) return;
    dst_premul = src.rgb * sa + dst_premul * (1.0 - sa);
    dst_a = sa + dst_a * (1.0 - sa);
}

void main() {
    vec2 p = fragTexCoord * u_world_size;

    // Invert forward warp `F(p0) = p0 + pinch(p0) = p` via 2x2 Newton-Raphson.
    // Flat regions outside every well's 320px influence radius exit on iteration 0.
    vec2 p0 = p;
    if (u_well_count > 0) {
        const float eps = 0.5;
        for (int iter = 0; iter < 5; iter++) {
            vec2 f0 = forwardWarp(p0);
            vec2 err = f0 - p;
            if (dot(err, err) < 1e-4) break;
            vec2 jx = (forwardWarp(p0 + vec2(eps, 0.0)) - f0) / eps;
            vec2 jy = (forwardWarp(p0 + vec2(0.0, eps)) - f0) / eps;
            float det = jx.x * jy.y - jy.x * jx.y;
            vec2 step_v;
            if (abs(det) > 0.05) {
                step_v = vec2(jy.y * err.x - jy.x * err.y, -jx.y * err.x + jx.x * err.y) / det;
            } else {
                step_v = err * 0.5;
            }
            float step_len = length(step_v);
            if (step_len > 48.0) step_v *= (48.0 / step_len);
            p0 = clamp(p0 - step_v, vec2(0.0), u_world_size);
        }
    }
    float depth = evalDepth(p0);

    vec2 cell = p0 / max(u_grid_step, 1.0);
    vec2 idx = floor(cell + 0.5);
    int ix = int(idx.x + 0.5);
    int iy = int(idx.y + 0.5);

    // Isotropic Euclidean screen-space distance to nearest vertical and horizontal grid lines.
    float grad_x = max(length(vec2(dFdx(cell.x), dFdy(cell.x))), 1e-5);
    float grad_y = max(length(vec2(dFdx(cell.y), dFdy(cell.y))), 1e-5);
    float dist_px_x = abs(cell.x - idx.x) / grad_x;
    float dist_px_y = abs(cell.y - idx.y) / grad_y;

    float half_w = 0.5 * max(u_line_width_px, 1.0);
    float lo = max(half_w - 0.5, 0.0);
    float hi = half_w + 0.5;

    float cov_x = (ix >= 1 && ix < u_cols) ? (1.0 - smoothstep(lo, hi, dist_px_x)) : 0.0;
    float cov_y = (iy >= 1 && iy < u_rows) ? (1.0 - smoothstep(lo, hi, dist_px_y)) : 0.0;

    if (cov_x <= 0.0005 && cov_y <= 0.0005) discard;

    int stride = max(u_major_stride, 1);
    bool major_x = (ix % stride) == 0;
    bool major_y = (iy % stride) == 0;

    vec4 col_minor = depthColor(depth, false);
    vec4 col_major = depthColor(depth, true);

    // Composite minor lines first, then major lines on top (matching original layer order).
    vec3 out_premul = vec3(0.0);
    float out_a = 0.0;
    if (!major_x) blendOver(out_premul, out_a, col_minor, cov_x);
    if (!major_y) blendOver(out_premul, out_a, col_minor, cov_y);
    if (major_x) blendOver(out_premul, out_a, col_major, cov_x);
    if (major_y) blendOver(out_premul, out_a, col_major, cov_y);

    if (out_a <= 0.0005) discard;
    finalColor = vec4((out_premul / out_a) * fragColor.rgb, out_a * fragColor.a);
}
