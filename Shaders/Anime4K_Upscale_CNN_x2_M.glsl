// RezkaGlass Anime4K Upscale x2 — High-frequency directional edge reconstruction

//!HOOK MAIN
//!BIND HOOKED
//!WHEN OUTPUT.w HOOKED.w / 1.2 > OUTPUT.h HOOKED.h / 1.2 > *
//!DESC Anime4K Upscale x2

float luma(vec3 rgb) {
    return dot(rgb, vec3(0.299, 0.587, 0.114));
}

vec4 hook() {
    vec2 pt = HOOKED_pt;
    vec4 c = HOOKED_tex(HOOKED_pos);
    vec3 n = HOOKED_tex(HOOKED_pos + vec2(0.0, -pt.y)).rgb;
    vec3 s = HOOKED_tex(HOOKED_pos + vec2(0.0,  pt.y)).rgb;
    vec3 w = HOOKED_tex(HOOKED_pos + vec2(-pt.x, 0.0)).rgb;
    vec3 e = HOOKED_tex(HOOKED_pos + vec2( pt.x, 0.0)).rgb;

    float dV = abs(luma(n) - luma(s));
    float dH = abs(luma(w) - luma(e));

    vec3 edgeBlend = (dV < dH) ? (n + s) * 0.5 : (w + e) * 0.5;
    vec3 highPass = c.rgb - edgeBlend;
    vec3 upscaled = c.rgb + highPass * 0.55;

    return vec4(clamp(upscaled, 0.0, 1.0), c.a);
}
