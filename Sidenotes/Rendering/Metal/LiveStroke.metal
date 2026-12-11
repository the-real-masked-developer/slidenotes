#include <metal_stdlib>
using namespace metal;

// ABI LiveStrokeSegment (Swift) : deux float4 alignés à 16 octets.
struct SidenotesLiveSegment { float4 start; float4 end; };
struct SidenotesLiveHeader {
    uint4 geometry; // origine pixel x/y, nombre de segments stables, queue
    uint4 flags;    // base valide, écrire le préfixe, écrire l'aperçu, réservé
};

// Distance signée à l'enveloppe d'un segment de disques à rayons variables.
// Si la croissance du rayon couvre le déplacement, le plus grand disque
// contient tous les autres. Sinon minimiser |p-c(t)|-r(t) sur [0,1].
static float sidenotes_live_distance(float2 p, SidenotesLiveSegment segment) {
    float2 a = segment.start.xy;
    float2 b = segment.end.xy;
    float ra = segment.start.z;
    float rb = segment.end.z;
    float2 d = b - a;
    float lengthD = length(d);
    float dr = rb - ra;
    if (lengthD < 1e-5f || abs(dr) >= lengthD) {
        return rb >= ra ? length(p - b) - rb : length(p - a) - ra;
    }
    float2 axis = d / lengthD;
    float2 q = p - a;
    float u = dot(q, axis);
    float h = length(q - u * axis);
    float denominator = sqrt(max(lengthD * lengthD - dr * dr, 1e-8f));
    float s = clamp(u + h * dr / denominator, 0.0f, lengthD);
    return length(q - s * axis) - (ra + dr * s / lengthD);
}

static float sidenotes_live_coverage(float2 p, SidenotesLiveSegment segment) {
    // Rejet conservateur avant les racines carrées : la majorité d'une
    // tuile ne touche pas le segment. Les pixels pleins/vides sont rapides.
    float2 lower = min(segment.start.xy - segment.start.z, segment.end.xy - segment.end.z) - 1.0f;
    float2 upper = max(segment.start.xy + segment.start.z, segment.end.xy + segment.end.z) + 1.0f;
    if (any(p < lower) || any(p > upper)) return 0.0f;
    float distance = sidenotes_live_distance(p, segment);
    if (distance <= -0.75f) return 1.0f;
    if (distance >= 0.75f) return 0.0f;
    // Quatre sous-échantillons tournés, filtrés analytiquement sur une
    // demi-largeur de pixel. Pas de texture MSAA ni sur-résolution globale.
    // Approximation de couverture, pas une intégration exacte de l'union.
    constexpr float2 offsets[] = {float2(-0.375f, -0.125f),
                                  float2(0.125f, -0.375f),
                                  float2(0.375f, 0.125f),
                                  float2(-0.125f, 0.375f)};
    float coverage = 0.0f;
    for (uint j = 0; j < 4; ++j) {
        coverage += clamp(0.5f - 2.0f * sidenotes_live_distance(p + offsets[j], segment), 0.0f, 1.0f);
    }
    return coverage * 0.25f;
}

// Une seule passe par tuile sale ; maximum de couverture, pas source-over
// répété. Le préfixe ne lit jamais la queue précédente. Les textures
// factices de 1 px ne sont jamais lues/écrites si leur flag est nul.
kernel void sidenotes_live_stroke(
    texture2d<float, access::read> previous [[texture(0)]],
    texture2d<float, access::write> settled [[texture(1)]],
    texture2d<float, access::write> preview [[texture(2)]],
    constant SidenotesLiveHeader &header [[buffer(0)]],
    device const SidenotesLiveSegment *segments [[buffer(1)]],
    uint2 pixel [[thread_position_in_grid]]) {
    float2 p = float2(header.geometry.xy + pixel) + 0.5f;
    float stable = header.flags.x != 0 ? previous.read(pixel).r : 0.0f;
    for (uint i = 0; i < header.geometry.z && stable < 1.0f; ++i) {
        stable = max(stable, sidenotes_live_coverage(p, segments[i]));
    }
    if (header.flags.y != 0) settled.write(float4(stable), pixel);
    if (header.flags.z != 0) {
        float coverage = stable;
        for (uint i = 0; i < header.geometry.w && coverage < 1.0f; ++i) {
            coverage = max(coverage, sidenotes_live_coverage(p, segments[header.geometry.z + i]));
        }
        preview.write(float4(coverage), pixel);
    }
}
