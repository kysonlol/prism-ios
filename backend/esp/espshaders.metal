#include <metal_stdlib>
using namespace metal;


struct GeoVertex {
    float2 pos   [[attribute(0)]];
    float4 color [[attribute(1)]];
};

struct GeoOut {
    float4 pos   [[position]];
    float4 color;
};

vertex GeoOut geo_vert(GeoVertex in [[stage_in]]) {
    GeoOut o;
    o.pos   = float4(in.pos, 0.0, 1.0);
    o.color = in.color;
    return o;
}

fragment float4 geo_frag(GeoOut in [[stage_in]]) {
    return in.color;
}


struct TextVertex {
    float2 pos [[attribute(0)]];
    float2 uv  [[attribute(1)]];
    float4 color [[attribute(2)]];
};

struct TextOut {
    float4 pos   [[position]];
    float2 uv;
    float4 color;
};

vertex TextOut text_vert(TextVertex in [[stage_in]]) {
    TextOut o;
    o.pos   = float4(in.pos, 0.0, 1.0);
    o.uv    = in.uv;
    o.color = in.color;
    return o;
}

fragment float4 text_frag(TextOut           in  [[stage_in]],
                          texture2d<float>  tex [[texture(0)]],
                          sampler           smp [[sampler(0)]]) {
    float a = tex.sample(smp, in.uv).r;
    return float4(in.color.rgb, in.color.a * a);
}
