// RezkaGlass Anime4K Fast Lite — M1 Base Safe Cel-Line Thinning & Edge Push
// Single-pass directional gradient sharpening tailored for 1080p->4K anime on Apple M1.

//!HOOK MAIN
//!BIND HOOKED
//!DESC Anime4K Fast Lite (M1 Base)

float luma(vec3 rgb) {
    return dot(rgb, vec3(0.299, 0.587, 0.114));
}

vec4 hook() {
    vec2 pt = HOOKED_pt;
    vec4 center = HOOKED_tex(HOOKED_pos);

    vec3 tl = HOOKED_tex(HOOKED_pos + vec2(-pt.x, -pt.y)).rgb;
    vec3 tc = HOOKED_tex(HOOKED_pos + vec2( 0.0,  -pt.y)).rgb;
    vec3 tr = HOOKED_tex(HOOKED_pos + vec2( pt.x, -pt.y)).rgb;
    vec3 ml = HOOKED_tex(HOOKED_pos + vec2(-pt.x,  0.0 )).rgb;
    vec3 mr = HOOKED_tex(HOOKED_pos + vec2( pt.x,  0.0 )).rgb;
    vec3 bl = HOOKED_tex(HOOKED_pos + vec2(-pt.x,  pt.y)).rgb;
    vec3 bc = HOOKED_tex(HOOKED_pos + vec2( 0.0,   pt.y)).rgb;
    vec3 br = HOOKED_tex(HOOKED_pos + vec2( pt.x,  pt.y)).rgb;

    float gx = -luma(tl) - 2.0 * luma(ml) - luma(bl) + luma(tr) + 2.0 * luma(mr) + luma(br);
    float gy = -luma(tl) - 2.0 * luma(tc) - luma(tr) + luma(bl) + 2.0 * luma(bc) + luma(br);
    float edge = clamp(length(vec2(gx, gy)), 0.0, 1.0);

    vec3 avg = (tc + bc + ml + mr) * 0.25;
    vec3 minLine = min(center.rgb, min(min(tc, bc), min(ml, mr)));
    vec3 sharpened = center.rgb + (center.rgb - avg) * (0.45 * edge);
    vec3 thinned = mix(sharpened, minLine, 0.14 * edge);

    return vec4(clamp(thinned, 0.0, 1.0), center.a);
}
