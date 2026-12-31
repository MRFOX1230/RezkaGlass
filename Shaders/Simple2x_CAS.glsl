// RezkaGlass Simple 2x — Lightweight Contrast Adaptive Sharpening (CAS)
// Optimized for Apple Silicon (M1 / M1 Pro) with minimal ALU & bandwidth overhead.

//!HOOK MAIN
//!BIND HOOKED
//!DESC RezkaGlass Simple 2x CAS Sharpen

#define SHARPNESS 0.45

vec4 hook() {
    vec2 pt = HOOKED_pt;
    vec3 c  = HOOKED_tex(HOOKED_pos).rgb;
    vec3 n  = HOOKED_tex(HOOKED_pos + vec2(0.0, -pt.y)).rgb;
    vec3 s  = HOOKED_tex(HOOKED_pos + vec2(0.0,  pt.y)).rgb;
    vec3 w  = HOOKED_tex(HOOKED_pos + vec2(-pt.x, 0.0)).rgb;
    vec3 e  = HOOKED_tex(HOOKED_pos + vec2( pt.x, 0.0)).rgb;

    vec3 mn = min(min(min(n, s), min(w, e)), c);
    vec3 mx = max(max(max(n, s), max(w, e)), c);

    vec3 amp = clamp(min(mn, 1.0 - mx) / max(mx, vec3(1e-5)), 0.0, 1.0);
    amp = sqrt(amp);

    vec3 weight = amp * (-mix(0.125, 0.2, SHARPNESS));
    vec3 outColor = (c + (n + s + w + e) * weight) / (1.0 + 4.0 * weight);

    return vec4(clamp(outColor, 0.0, 1.0), 1.0);
}
