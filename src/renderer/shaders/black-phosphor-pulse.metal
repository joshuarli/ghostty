#pragma clang diagnostic ignored "-Wmissing-prototypes"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct Globals
{
    packed_float3 iResolution;
    float iTime;
    float iTimeDelta;
    float iFrameRate;
    int iFrame;
    float4 iChannelTime[4];
    float3 iChannelResolution[4];
    float4 iMouse;
    float4 iDate;
    float iSampleRate;
    float4 iCurrentCursor;
    float4 iPreviousCursor;
    float4 iCurrentCursorColor;
    float4 iPreviousCursorColor;
    int iCurrentCursorStyle;
    int iPreviousCursorStyle;
    int iCursorVisible;
    float iTimeCursorChange;
    float iTimeFocus;
    int iFocus;
    float3 iPalette[256];
    float3 iBackgroundColor;
    float3 iForegroundColor;
    float3 iCursorColor;
    float3 iCursorText;
    float3 iSelectionForegroundColor;
    float3 iSelectionBackgroundColor;
};

struct main0_out
{
    float4 _fragColor [[color(0)]];
};

static inline __attribute__((always_inline))
float maxChannelDelta(thread const float3& a, thread const float3& b)
{
    float3 d = abs(a - b);
    return fast::max(d.x, fast::max(d.y, d.z));
}

static inline __attribute__((always_inline))
float themeColorDistance(thread const float3& sampled, thread const float3& reference)
{
    float3 param = sampled;
    float3 param_1 = reference;
    float3 param_2 = sampled;
    float3 param_3 = reference * reference;
    return fast::min(maxChannelDelta(param, param_1), maxChannelDelta(param_2, param_3));
}

static inline __attribute__((always_inline))
void mainImage(thread float4& fragColor, thread const float2& fragCoord, constant Globals& _82, texture2d<float> iChannel0, sampler iChannel0Smplr)
{
    float2 uv = fragCoord / float2(_82.iResolution[0], _82.iResolution[1]);
    float2 p = uv - float2(0.5);
    float2 warped = uv + ((p * 0.048000000417232513427734375) * dot(p, p));
    float2 dx = float2(2.349999904632568359375 / _82.iResolution[0u], 0.0);
    float2 dy = float2(0.0, 2.349999904632568359375 / _82.iResolution[1u]);
    float4 center = iChannel0.sample(iChannel0Smplr, warped);
    float3 left = iChannel0.sample(iChannel0Smplr, (warped - dx)).xyz;
    float3 right = iChannel0.sample(iChannel0Smplr, (warped + dx)).xyz;
    float3 above = iChannel0.sample(iChannel0Smplr, (warped - dy)).xyz;
    float3 below = iChannel0.sample(iChannel0Smplr, (warped + dy)).xyz;
    float3 fringe = float3(fast::max(left.x - center.x, 0.0), 0.0, fast::max(right.z - center.z, 0.0));
    float3 color = center.xyz + (fringe * 0.104999996721744537353515625);
    float3 halo = (((left + right) + above) + below) * 0.25;
    color += (fast::max(halo - center.xyz, float3(0.0)) * 0.819999992847442626953125);
    float scan = 1.0 - abs((2.0 * fract((warped.y * _82.iResolution[1u]) / 6.0)) - 1.0);
    float slot = fract(fragCoord.x * 0.3333333432674407958984375);
    float afterRed = step(0.3333333432674407958984375, slot);
    float beforeBlue = 1.0 - step(0.666666686534881591796875, slot);
    float3 grilleLoss = float3(afterRed, (2.0 - afterRed) - beforeBlue, beforeBlue);
    color *= ((float3(1.0) - (grilleLoss * 0.0599999986588954925537109375)) * (1.0 - (0.180000007152557373046875 * scan)));
    float edge = fast::min(fast::min(warped.x, 1.0 - warped.x), fast::min(warped.y, 1.0 - warped.y));
    float glass = smoothstep(0.0, 0.006000000052154064178466796875, edge);
    float rim = smoothstep(0.439999997615814208984375, 0.5, fast::max(abs(p.x), abs(p.y)));
    color *= (((1.0 - (0.16500000655651092529296875 * dot(p, p))) - (0.0500000007450580596923828125 * rim)) * glass);
    color *= 1.17999994754791259765625;
    float2 probe = float2(7.0, 5.0) / float2(_82.iResolution[0], _82.iResolution[1]);
    float3 probeA = iChannel0.sample(iChannel0Smplr, (warped + probe)).xyz;
    float3 probeB = iChannel0.sample(iChannel0Smplr, (warped - probe)).xyz;
    float3 fill = (probeA + probeB) * 0.5;
    float3 param = probeA;
    float3 param_1 = probeB;
    float uniformity = 1.0 - smoothstep(0.070000000298023223876953125, 0.1599999964237213134765625, maxChannelDelta(param, param_1));
    float3 param_2 = fill;
    float3 param_3 = _82.iBackgroundColor;
    float colored = smoothstep(0.017999999225139617919921875, 0.0599999986588954925537109375, themeColorDistance(param_2, param_3));
    float3 param_4 = fill;
    float3 param_5 = _82.iSelectionBackgroundColor;
    float notSelected = smoothstep(0.02500000037252902984619140625, 0.07500000298023223876953125, maxChannelDelta(param_4, param_5));
    float highlighted = (uniformity * colored) * notSelected;
    if (highlighted > 0.0199999995529651641845703125)
    {
        float phase = fract((_82.iTime / 3.7999999523162841796875) - ((warped.x * _82.iResolution[0u]) * 0.00289999996311962604522705078125));
        float triangle = 1.0 - abs((2.0 * phase) - 1.0);
        float wave = smoothstep(0.0, 1.0, triangle);
        float amount = highlighted * wave;
        float3 contrast = center.xyz - fill;
        color = fast::clamp(color + ((((contrast * 0.319999992847442626953125) + (fill * 0.17000000178813934326171875)) + float3(0.039999999105930328369140625)) * amount), float3(0.0), float3(1.0));
    }
    fragColor = float4(fast::clamp(color, float3(0.0), float3(1.0)), center.w);
}

fragment main0_out main0(constant Globals& _82 [[buffer(1)]], texture2d<float> iChannel0 [[texture(0)]], sampler iChannel0Smplr [[sampler(0)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float2 param_1 = gl_FragCoord.xy;
    float4 param;
    mainImage(param, param_1, _82, iChannel0, iChannel0Smplr);
    out._fragColor = param;
    return out;
}

