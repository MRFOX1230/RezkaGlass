// RezkaGlass Anime4K Highlight Clamping (prevents ringing on bright cel edges)

//!HOOK MAIN
//!BIND HOOKED
//!DESC Anime4K Clamp Highlights

vec4 hook() {
    vec2 pt = HOOKED_pt;
    vec4 c = HOOKED_tex(HOOKED_pos);
    vec3 maxNeigh = max(
        max(HOOKED_tex(HOOKED_pos + vec2(-pt.x, 0.0)).rgb, HOOKED_tex(HOOKED_pos + vec2(pt.x, 0.0)).rgb),
        max(HOOKED_tex(HOOKED_pos + vec2(0.0, -pt.y)).rgb, HOOKED_tex(HOOKED_pos + vec2(0.0, pt.y)).rgb)
    );
    vec3 clamped = min(c.rgb, max(maxNeigh, c.rgb * 0.92));
    return vec4(clamped, c.a);
}
