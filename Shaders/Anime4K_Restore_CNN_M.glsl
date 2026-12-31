// RezkaGlass Anime4K Restore (Mode A) — Artifact & Compression Debanding + Line Restoration

//!HOOK MAIN
//!BIND HOOKED
//!DESC Anime4K Restore (Mode A)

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

    // Edge-aware bilateral restore to remove streaming macroblocking while preserving ink lines
    float lc = luma(c.rgb);
    float wn = exp(-abs(luma(n) - lc) * 14.0);
    float ws = exp(-abs(luma(s) - lc) * 14.0);
    float ww = exp(-abs(luma(w) - lc) * 14.0);
    float we = exp(-abs(luma(e) - lc) * 14.0);
    float wsum = 1.0 + wn + ws + ww + we;

    vec3 denoised = (c.rgb + n * wn + s * ws + w * ww + e * we) / wsum;
    vec3 detail = c.rgb - denoised;
    vec3 restored = denoised + detail * 1.25;

    return vec4(clamp(restored, 0.0, 1.0), c.a);
}
