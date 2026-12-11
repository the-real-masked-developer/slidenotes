#include <metal_stdlib>
using namespace metal;

// Les entrées sont des facteurs RGB opaques dans l'espace numérique de
// composition, pas des couleurs prémultipliées de traits. Clair : Multiply.
// Sombre : complément de Screen ; le complément inverse est appliqué
// seulement au moment de la présentation. Le produit est associatif avant
// quantification. Le format half réduit les erreurs d'arrondi successives.
kernel void sidenotes_combine_marker_factors(
    texture2d<half, access::read> committed [[texture(0)]],
    texture2d<half, access::read> delta [[texture(1)]],
    texture2d<half, access::write> result [[texture(2)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= result.get_width() || p.y >= result.get_height()) return;
    float3 a = float3(committed.read(p).rgb);
    float3 b = float3(delta.read(p).rgb);
    result.write(half4(half3(clamp(a * b, 0.0f, 1.0f)), half(1)), p);
}

// Facteur Screen direct sur noir. Même ordre de composition que le Canvas
// natif, sans conversion CPU vers le complément pour la présentation.
kernel void sidenotes_combine_screen_factors(
    texture2d<half, access::read> committed [[texture(0)]],
    texture2d<half, access::read> delta [[texture(1)]],
    texture2d<half, access::write> result [[texture(2)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= result.get_width() || p.y >= result.get_height()) return;
    float3 a = float3(committed.read(p).rgb);
    float3 b = float3(delta.read(p).rgb);
    result.write(half4(half3(clamp(a + b - a * b, 0.0f, 1.0f)), half(1)), p);
}

// Quad sans buffer de sommets : le viewport fournit le rectangle logique.
// Le pixel format est non-sRGB pour conserver les facteurs non linéaires.
struct SidenotesPlaneVertex {
    float4 position [[position]];
    float2 uv;
};

vertex SidenotesPlaneVertex sidenotes_plane_vertex(uint id [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, 1), float2(-1, -1), float2(1, 1), float2(1, -1)};
    constexpr float2 uv[] = {float2(0, 0), float2(0, 1), float2(1, 0), float2(1, 1)};
    return {float4(corners[id], 0, 1), uv[id]};
}

fragment half4 sidenotes_plane_fragment(SidenotesPlaneVertex in [[stage_in]],
                                       texture2d<half> source [[texture(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    return source.sample(filtering, in.uv);
}


// RTI-03 : coloriser la couverture stabilisée R8 dans la même passe que
// l'encre BGRA8. La couleur d'entrée est non prémultipliée en sRGB.
fragment half4 sidenotes_coverage_fragment(SidenotesPlaneVertex in [[stage_in]],
                                           texture2d<half> coverage [[texture(0)]],
                                           constant float4 &color [[buffer(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    float alpha = float(coverage.sample(filtering, in.uv).r) * color.a;
    return half4(half3(color.rgb * alpha), half(alpha));
}

// RTI-05 : couverture mono-canal R8. Le blend destination-out utilise
// l'alpha retourné, pas l'alpha implicite (1) d'une texture R8.
fragment half4 sidenotes_mask_fragment(SidenotesPlaneVertex in [[stage_in]],
                                      texture2d<half> source [[texture(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    return half4(0, 0, 0, source.sample(filtering, in.uv).r);
}
