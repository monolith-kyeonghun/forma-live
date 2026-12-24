#include <metal_stdlib>
using namespace metal;

struct Pose {
    float4x4 rotation;
    float4x4 view;
    float4 projection;  // clip scales, vertex count, number of active morphs
    float4 gaze;        // anatomical left XY, right XY
    float4 color;       // linear RGB, wire mode
    float4 translation;
};

struct Active { uint index; float amount; };

// Transfer the difference between ARKit's reference and measured geometries
// once per fit. The zero-expression reference preserves vertex correspondence.
kernel void personalize(device const float4 *base [[buffer(0)]],
                        device const float4 *refs [[buffer(1)]],
                        device const float4 *differences [[buffer(2)]],
                        device float4 *rest [[buffer(3)]],
                        constant uint2 &counts [[buffer(4)]],
                        uint i [[thread_position_in_grid]]) {
    if (i >= counts.x) return;
    float3 p = base[i].xyz;
    float mask = smoothstep(155.f,207.f,p.y) * (1.f-smoothstep(338.f,392.f,p.y))
               * smoothstep(18.f,88.f,p.z);
    float3 move = 0;
    float total = 0.002;
    if (mask > 0.01) {
        for (uint j=0; j<counts.y; ++j) {
            float3 separation = p - refs[j].xyz;
            float d = dot(separation,separation);
            float weight = max(0.f,1.f-d/1444.f);
            weight *= weight;
            move += differences[j].xyz * weight;
            total += weight;
        }
    }
    rest[i] = float4(p + clamp(move/total,-12.f,12.f)*mask,base[i].w);
}

kernel void deform(device const float4 *rest [[buffer(0)]],
                   device const half4 *joints [[buffer(1)]],
                   device const half4 *deltas [[buffer(2)]],
                   device float4 *positions [[buffer(3)]],
                   constant Active *active [[buffer(4)]],
                   constant Pose &pose [[buffer(5)]],
                   uint i [[thread_position_in_grid]]) {
    uint count = uint(pose.projection.z);
    if (i >= count) return;
    float3 p = rest[i].xyz;
    float3 bone = float3(joints[i].xyz);
    if (bone.y+bone.z > .5) {
        float3 origin = float3(bone.y > .5 ? 30.84f : -30.87f,303.14f,98.93f);
        float2 angles = bone.y > .5 ? pose.gaze.xy : pose.gaze.zw;
        float2 s=sin(angles),c=cos(angles);
        p-=origin;
        p.xz=float2(c.x*p.x+s.x*p.z, c.x*p.z-s.x*p.x);
        p.yz=float2(c.y*p.y+s.y*p.z, c.y*p.z-s.y*p.y);
        p+=origin;
    }
    for (uint k=0; k<uint(pose.projection.w); ++k)
        p += float3(deltas[active[k].index*count+i].xyz)*active[k].amount;
    float3 pivot = float3(0,210,17.55);
    float3 turned = (pose.rotation * float4(p-pivot,0)).xyz+pivot;
    p = mix(p, turned, bone.x);
    positions[i] = float4(p,rest[i].w);
}

struct Vertex {
    float4 position [[position]];
    float3 normal;
    float ao;
    float3 uv;
};

vertex Vertex surface(uint i [[vertex_id]], device const float4 *points [[buffer(0)]],
                      device const uint *offset [[buffer(1)]],
                      device const ushort2 *pairs [[buffer(2)]],
                      constant Pose &pose [[buffer(3)]],
                      device const float4 *uv [[buffer(4)]]) {
    float3 p=points[i].xyz;
    float3 n=0;
    for(uint k=offset[i]; k<offset[i+1]; ++k){
        ushort2 pair=pairs[k];
        n+=cross(points[pair.x].xyz-p,points[pair.y].xyz-p);
    }
    float3 point = (pose.view*float4(p-float3(0,237,26),0)).xyz+pose.translation.xyz;
    float4 clip = float4(point.xy * pose.projection.xy,.5-point.z/900.,1);
    float3 normal = normalize((pose.view*float4(n,0)).xyz);
    return {clip, normal, points[i].w, uv[i].xyz};
}

float soft(float x, float w){return (x+sqrt(x*x+w*w))*.5;}
fragment half4 clay(Vertex v [[stage_in]], constant Pose &pose [[buffer(0)]],
                    texture2d<float> photo [[texture(0)]]) {
    float3 N=normalize(v.normal);
    float3 L=normalize(float3(-.66,.84,.63));
    float3 H=normalize(L+float3(0,0,1));
    float key=soft(dot(N,L),.23);
    float fill=soft(dot(N,normalize(float3(.9,.28,.22))),.4);
    float edge=pow(max(0.f,dot(N,normalize(float3(.86,.51,-.46)))),3.f);
    float rim=pow(1.f-saturate(N.z),3.f);
    float3 ambient=mix(float3(.082,.064,.061),float3(.25,.26,.32),N.y*.5+.5);
    float3 light=ambient+float3(.92,.875,.825)*key+float3(.18,.205,.30)*fill;
    light+=edge*float3(.65,.73,1.)+rim*float3(.11,.13,.19);
    float spec=.072*pow(max(0.f,dot(N,H)),24.f);
    float3 color=(pose.color.rgb*light+spec)*pow(max(.01f,v.ao),1.7f);
    if (pose.color.a < -0.5) {
        constexpr sampler sample(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 source = photo.sample(sample, v.uv.xy);
        float3 skin = mix(pose.color.rgb, source.rgb, saturate(v.uv.z)*source.a);
        if (v.uv.z < -1.5) skin = float3(.78,.73,.65);
        else if (v.uv.z < -.5) skin = float3(.18,.038,.032);
        float mixLight = v.uv.z < 0 ? .8 : mix(.55,.18,saturate(v.uv.z));
        color = skin * mix(float3(1),light,mixLight)*pow(max(.01f,v.ao),.55f)+spec*.22;
    }
    if(pose.color.a>0.5) color=float3(.061,.052,.115)*light*v.ao;
    return half4(half3(color),1);
}
fragment half4 lattice(Vertex v [[stage_in]]) {
    return half4(.48h,.42h,.95h,1.h);
}

// Rigid accessories share the head pivot, mirrored camera and depth buffer.
// Expression blend shapes never stretch a hinge or make the hairline blink.
struct StyleVertex {
    float4 point;
    float4 normal;
    float4 color;
    float4 detail;
};

struct StyleVarying {
    float4 clip [[position]];
    float3 normal;
    float3 pigment;
    float4 detail;
    float material;
};

vertex StyleVarying ornaments(uint id [[vertex_id]],
                              device const StyleVertex *mesh [[buffer(0)]],
                              constant Pose &pose [[buffer(3)]]) {
    StyleVertex s = mesh[id];
    float3 pivot = float3(0,210,17.55);
    float3 world = (pose.rotation*float4(s.point.xyz-pivot,0)).xyz + pivot;
    float3 p = (pose.view*float4(world-float3(0,237,26),0)).xyz + pose.translation.xyz;
    float3 normal = (pose.view * pose.rotation * s.normal).xyz;
    return {float4(p.xy*pose.projection.xy, .5-p.z/900.,1), normal, s.color.rgb, s.detail, s.point.w};
}

fragment half4 finishStyle(StyleVarying v [[stage_in]]) {
    float3 n = normalize(v.normal);
    float3 light = normalize(float3(-.58,.82,.67));
    float3 halfDir = normalize(light+float3(0,0,1));
    float diffuse = soft(dot(n,light),.25);
    float rim = pow(1-saturate(n.z),3.f);
    float3 color = v.pigment;
    if (v.material < .5) {
        if (n.z < -.08) return half4(half3(color*.39),1);
        float u = v.detail.x, t = v.detail.y;
        float strand = u*59 + sin(t*11+u)*.64;
        float stripe = 1+.12*sin(strand)+.072*cos(strand*2.71);
        float sheen = pow(saturate(dot(n,halfDir)),12.f)*.046;
        float back = pow(saturate(dot(n,normalize(float3(.8,.72,-.6)))),3.f)*.10;
        color = color*(.43+.83*diffuse)*stripe;
        color += (sheen*stripe+back+.027*rim)*float3(.94,.92,1);
        color *= (1-.28*v.detail.z*v.detail.z);
        return half4(half3(color),1);
    }
    if (v.material < 1.5) {
        float spec = pow(saturate(dot(halfDir,n)),50.f)*.42;
        color = color*(.51+.95*diffuse) + spec + rim*.043;
        return half4(half3(color),1);
    }
    float glint = smoothstep(.06,.13,n.y)*.11 + rim*.4;
    bool dark = v.material>2.5;
    return half4(half3(dark ? color*.64+glint : float3(.62,.74,.91)),half(dark ? .89 : .035+glint));
}
