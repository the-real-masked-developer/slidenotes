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
