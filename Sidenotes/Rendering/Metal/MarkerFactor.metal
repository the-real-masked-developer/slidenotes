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

 
// RTI-05 : winding orienté des contours visibles, dans le repère pixel
// de la tuile. Les courbes ont été subdivisées à 1/8 px. Le masque
// multiplie la source prémultipliée AVANT le blend source-over.
static int sidenotes_winding(float2 p, device const uint4 *packet) {
    int w = 0;
    for (uint i = 0; i < packet[0].x; ++i) {
        float4 edge = as_type<float4>(packet[i+1]);
        float2 a = edge.xy, b = edge.zw;
        if ((a.y > p.y) != (b.y > p.y)) {
            float x = a.x + (b.x-a.x)*(p.y-a.y)/(b.y-a.y);
            if (x > p.x) w += b.y > a.y ? 1 : -1;
        }
    }
    return w;
}

static float sidenotes_path_coverage(float2 p, device const uint4 *packet) {
    bool near = false;
    for (uint i=0; i<packet[0].x; ++i) {
        float4 e = as_type<float4>(packet[i+1]);
        if (all(p >= min(e.xy,e.zw)-0.625f) && all(p <= max(e.xy,e.zw)+0.625f)) { near=true; break; }
    }
    if (!near) return sidenotes_winding(p,packet) != 0 ? 1.0f : 0.0f;
    uint visible = 0;
    for (uint y=0;y<4;++y) for (uint x=0;x<4;++x) {
        float2 q = p + (float2(x,y)+0.5f)*0.25f-0.5f;
        visible += sidenotes_winding(q,packet) != 0 ? 1u : 0u;
    }
    return float(visible)/16.0f;
}

fragment half4 sidenotes_persistent_mask_fragment(SidenotesPlaneVertex in [[stage_in]],
        texture2d<half> source [[texture(0)]], device const uint4 *packet [[buffer(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    half4 color = source.sample(filtering,in.uv);
    if (color.a == 0) return half4(0);
    float2 p = in.uv * float2(source.get_width(),source.get_height());
    return color * half(sidenotes_path_coverage(p,packet));
}

// Destination-out direct : pas de texture de couverture intermédiaire.
fragment half4 sidenotes_path_erase_fragment(SidenotesPlaneVertex in [[stage_in]],
        device const uint4 *packet [[buffer(0)]]) {
    float2 p = in.uv * float2(packet[0].y,packet[0].z);
    return half4(0,0,0,half(sidenotes_path_coverage(p,packet)));
}


// RTI-05 : contact de segments à rayon variable avec un polygone
// (parité even-odd du lasso, distincte du winding du masque). 0 miss,
// 1 hit, 2 ambigu -> calcul CGFloat de référence. Marges conservatrices
// pour les très faibles distances, intersections quasi parallèles.
struct SidenotesLassoSegment { float4 a; float4 b; };
static float sidenotes_cross(float2 a,float2 b) { return a.x*b.y-a.y*b.x; }
static float sidenotes_point_segment(float2 p,float2 a,float2 b) {
    float2 v=b-a; float len2=dot(v,v);
    if (len2 <= 0.0000001f) return length(p-a);
    return length(p-a-clamp(dot(p-a,v)/len2,0.0f,1.0f)*v);
}
kernel void sidenotes_lasso_contact(device const float4 *poly [[buffer(0)]],
    device const SidenotesLassoSegment *segments [[buffer(1)]],
    constant uint4 &count [[buffer(2)]], device uint *out [[buffer(3)]],
    uint i [[thread_position_in_grid]]) {
    if (i>=count.y) return;
    float2 a=segments[i].a.xy,b=segments[i].b.xy;
    float r=max(segments[i].a.z,segments[i].b.z)+0.0001f;
    // Large marge en unités de page, ne pas classer les contacts
    // tangents avec la précision Float seule.
    constexpr float eps=0.0625f;
    bool inside=false, uncertain=false;
    for (uint j=0;j<count.x;++j) {
        float2 c=poly[j].xy,d=poly[(j+1)%count.x].xy;
        float da=sidenotes_point_segment(a,c,d);
        if (da<=eps) uncertain=true;
        if ((abs(c.y-a.y)<=eps || abs(d.y-a.y)<=eps) && max(c.x,d.x)>=a.x-eps) uncertain=true;
        if ((c.y>a.y)!=(d.y>a.y)) {
            float x=c.x+(d.x-c.x)*(a.y-c.y)/(d.y-c.y);
            if (abs(x-a.x)<=eps || abs(c.y-a.y)<=eps || abs(d.y-a.y)<=eps) uncertain=true;
            if (a.x<x) inside=!inside;
        }
        // AABB conservatrice pour éviter la distance sur les arêtes lointaines.
        if (any(max(a,b)+r+eps<min(c,d)) || any(max(c,d)+r+eps<min(a,b))) continue;
        float2 u=b-a,v=d-c,w=c-a;
        float den=sidenotes_cross(u,v);
        float denError=eps*(length(u)+length(v)+eps);
        if (abs(den)>denError) {
            float t=sidenotes_cross(w,v)/den, s=sidenotes_cross(w,u)/den;
            float margin= (eps*(length(w)+length(u)+length(v)+1.0f)+denError)/(abs(den)-denError);
            if (t>margin && t<1.0f-margin && s>margin && s<1.0f-margin) { out[i]=1; return; }
            if (t>=-margin && t<=1.0f+margin && s>=-margin && s<=1.0f+margin) uncertain=true;
        } else { uncertain=true; }
        float dist=min(min(da,sidenotes_point_segment(b,c,d)),
                       min(sidenotes_point_segment(c,a,b),sidenotes_point_segment(d,a,b)));
        if (dist<r-eps) { out[i]=1; return; }
        if (dist<=r+eps) uncertain=true;
    }
    out[i]=uncertain ? 2u : (inside ? 1u : 0u);
}


// RTI-07 : réduction exacte par bloc entier du BGRA8 prémultiplié.
// Les tuiles sont alignées sur la grille miniature. Chaque thread écrit
// un seul pixel dans le buffer partagé du CGDataProvider.
kernel void sidenotes_ink_thumbnail_reduce(texture2d<float, access::read> source [[texture(0)]],
    device uchar4 *output [[buffer(0)]], constant uint4 &layout [[buffer(1)]],
    uint2 p [[thread_position_in_grid]]) {
    uint factor=layout.w;
    if (p.x>=source.get_width()/factor || p.y>=source.get_height()/factor) return;
    float4 sum=0;
    for (uint y=0;y<factor;++y) for (uint x=0;x<factor;++x) {
        sum += source.read(p*factor+uint2(x,y));
    }
    float4 c=clamp(sum/float(factor*factor),0.0f,1.0f);
    output[(p.y+layout.y)*layout.z+p.x+layout.x]=uchar4(round(c.bgra*255.0f));
}


// Couverture de chaque geste exactement une fois. Le facteur reste
// en float32 dans le kernel jusqu'au stockage RGBA16F existant.
static float3 sidenotes_vector_apply(float3 factor,float2 p,device const uint4 *packet) {
    bool dark=packet[0].y!=0;
    uint cursor=1;
    for (uint i=0;i<packet[0].x;++i) {
        float4 color=as_type<float4>(packet[cursor]);
        device const uint4 *path=packet+cursor+1;
        float alpha=sidenotes_path_coverage(p,path)*color.a;
        factor=dark ? factor+(1.0f-factor)*color.rgb*alpha
                    : factor*(1.0f-alpha+color.rgb*alpha);
        cursor+=2+path[0].x;
    }
    return clamp(factor,0.0f,1.0f);
}
kernel void sidenotes_vector_factor(texture2d<half,access::write> output [[texture(2)]],
        device const uint4 *packet [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x>=output.get_width() || p.y>=output.get_height()) return;
    float3 neutral=packet[0].y!=0 ? float3(0) : float3(1);
    output.write(half4(half3(sidenotes_vector_apply(neutral,float2(p)+0.5f,packet)),half(1)),p);
}
kernel void sidenotes_vector_factor_append(texture2d<half,access::read> base [[texture(0)]],
        texture2d<half,access::write> output [[texture(2)]],
        device const uint4 *packet [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x>=output.get_width() || p.y>=output.get_height()) return;
    output.write(half4(half3(sidenotes_vector_apply(float3(base.read(p).rgb),float2(p)+0.5f,packet)),half(1)),p);
}


// RTI-04 : la couverture finale immuable est consommée directement.
// Un seul produit (ou Screen) par geste, aucune texture delta.
struct SidenotesR8FactorParameters { float4 color; uint4 flags; };
static float3 sidenotes_r8_factor_value(float3 base, float alpha, float3 color, bool dark) {
    return dark ? base + (1.0f-base)*color*alpha : base*(1.0f-alpha+color*alpha);
}
kernel void sidenotes_r8_factor(
    texture2d<float, access::read> coverage [[texture(1)]],
    texture2d<half, access::write> output [[texture(2)]],
    constant SidenotesR8FactorParameters &params [[buffer(0)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x>=output.get_width() || p.y>=output.get_height()) return;
    bool dark=params.flags.x!=0;
    float a=coverage.read(p).r*params.color.a;
    float3 result=sidenotes_r8_factor_value(float3(dark ? 0.0f : 1.0f),a,params.color.rgb,dark);
    output.write(half4(half3(clamp(result,0.0f,1.0f)),half(1)),p);
}
kernel void sidenotes_r8_factor_append(
    texture2d<half, access::read> base [[texture(0)]],
    texture2d<float, access::read> coverage [[texture(1)]],
    texture2d<half, access::write> output [[texture(2)]],
    constant SidenotesR8FactorParameters &params [[buffer(0)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x>=output.get_width() || p.y>=output.get_height()) return;
    float a=coverage.read(p).r*params.color.a;
    float3 result=sidenotes_r8_factor_value(float3(base.read(p).rgb),a,params.color.rgb,params.flags.x!=0);
    output.write(half4(half3(clamp(result,0.0f,1.0f)),half(1)),p);
}
