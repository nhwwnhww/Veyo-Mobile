import Foundation

/// Runtime-compiled MSL source for mobile 10-bit+ video grading (CST + Basic) and Display P3 presentation.
public enum MobileGradingShaderSource {
    public static let gradeKernelName = "mobile_video_grade_kernel"
    public static let displayVertexName = "mobile_video_display_vertex"
    public static let displayFragmentName = "mobile_video_display_fragment"

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    constant uint FLAG_INPUT_IS_RGBA       = 1u << 0;
    constant uint FLAG_BYPASS_CST          = 1u << 1;
    constant uint FLAG_INPUT_IS_CLOG3      = 1u << 2;
    constant uint FLAG_INPUT_IS_CLOG2      = 1u << 3;
    constant uint FLAG_SOFT_ROLLOFF        = 1u << 4;
    constant uint FLAG_HAS_BASIC_GRADE     = 1u << 5;
    constant uint FLAG_CLAMP_UNORM_OUTPUT  = 1u << 6;

    struct MobileGradingUniforms {
        float3x3 ycbcrToRGB;
        float3x3 gamutMatrix;
        float4 ycbcrParams0;        // (codeScale, lumaOffset, lumaRange, chromaOffset)
        float4 ycbcrParams1;        // (chromaRange, legalToCodeScale, legalToCodeOffset, unused)
        float4 primaryBasic0;       // (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
        float4 primaryBasic1;       // (tempNorm, tintNorm, saturationScale, unused)
        uint flags;
        uint rotationQuarterTurns;
        uint isMirrored;
        uint bypassGrading;
    };

    struct MobileViewportDisplayUniforms {
        float3x3 displayMatrix;
        float4 rectTransform;       // (scaleX, scaleY, offsetX, offsetY) in NDC
        float4 backgroundColor;     // linear Display P3 (r, g, b, a)
    };

    inline float canonLog3DecodeScalar(float t) {
        float x;
        if (t < 0.097465473f) {
            x = -(pow(10.0f, (0.12783901f - t) / 0.36726845f) - 1.0f) / 14.98325f;
        } else if (t <= 0.152778907f) {
            x = (t - 0.12512219f) / 1.9754798f;
        } else {
            x = (pow(10.0f, (t - 0.12240537f) / 0.36726845f) - 1.0f) / 14.98325f;
        }
        return x * 0.9f;
    }

    inline float3 canonLog3Decode(float3 t) {
        return float3(
            canonLog3DecodeScalar(t.r),
            canonLog3DecodeScalar(t.g),
            canonLog3DecodeScalar(t.b)
        );
    }

    inline float canonLog2DecodeScalar(float t) {
        float x;
        if (t < 0.092864125f) {
            x = -(pow(10.0f, (0.092864125f - t) / 0.24136077f) - 1.0f) / 87.099375f;
        } else {
            x = (pow(10.0f, (t - 0.092864125f) / 0.24136077f) - 1.0f) / 87.099375f;
        }
        return x * 0.9f;
    }

    inline float3 canonLog2Decode(float3 t) {
        return float3(
            canonLog2DecodeScalar(t.r),
            canonLog2DecodeScalar(t.g),
            canonLog2DecodeScalar(t.b)
        );
    }

    inline float rec709InverseOETFScalar(float encoded) {
        float e = max(encoded, 0.0f);
        return (e < 0.081f) ? (e / 4.5f) : pow((e + 0.099f) / 1.099f, 1.0f / 0.45f);
    }

    inline float3 rec709InverseOETF(float3 encoded) {
        return float3(
            rec709InverseOETFScalar(encoded.r),
            rec709InverseOETFScalar(encoded.g),
            rec709InverseOETFScalar(encoded.b)
        );
    }

    inline float rec709OETFScalar(float linear) {
        float l = max(linear, 0.0f);
        return (l < 0.018f) ? (4.5f * l) : (1.099f * pow(l, 0.45f) - 0.099f);
    }

    inline float3 rec709OETF(float3 linear) {
        return float3(
            rec709OETFScalar(linear.r),
            rec709OETFScalar(linear.g),
            rec709OETFScalar(linear.b)
        );
    }

    inline float softRollOffScalar(float linear) {
        float c = max(linear, 0.0f);
        if (c <= 0.75f) {
            return c;
        }
        float scaled = min((c - 0.75f) / 0.25f, 20.0f);
        return 0.75f + 0.25f * tanh(scaled);
    }

    inline float3 softRollOff(float3 linear) {
        return float3(
            softRollOffScalar(linear.r),
            softRollOffScalar(linear.g),
            softRollOffScalar(linear.b)
        );
    }

    inline float3 applyBasicGrade(float3 c, constant MobileGradingUniforms& u) {
        const float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);

        c *= exp2(u.primaryBasic0.x);

        float temp = u.primaryBasic1.x;
        float tint = u.primaryBasic1.y;
        float3 wb = float3(
            exp2(temp * 0.45f + tint * 0.20f),
            exp2(-tint * 0.25f),
            exp2(-temp * 0.45f + tint * 0.20f)
        );
        wb /= max(dot(wb, lumaW), 1e-4f);
        c *= wb;

        float contrast = u.primaryBasic0.y;
        if (abs(contrast) > 1e-5f) {
            float p = exp2(contrast * 0.9f);
            c = 0.18f * pow(max(c, float3(0.0f)) / 0.18f, float3(p));
        }

        float luma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
        float shadowW = exp(-luma / 0.18f);
        float highW = smoothstep(0.18f, 1.0f, luma);
        c *= exp2(u.primaryBasic0.w * 1.15f * shadowW + u.primaryBasic0.z * 1.15f * highW);

        float sat = max(u.primaryBasic1.z, 0.0f);
        float outLuma = dot(c, lumaW);
        c = mix(float3(outLuma), c, sat);
        return max(c, float3(0.0f));
    }

    kernel void mobile_video_grade_kernel(
        texture2d<float, access::read> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        constant MobileGradingUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        float2 ou = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
        uint turns = u.rotationQuarterTurns & 3u;
        float u1 = ou.x;
        float v1 = ou.y;
        if (turns == 1u) {
            u1 = ou.y;
            v1 = 1.0f - ou.x;
        } else if (turns == 2u) {
            u1 = 1.0f - ou.x;
            v1 = 1.0f - ou.y;
        } else if (turns == 3u) {
            u1 = 1.0f - ou.y;
            v1 = ou.x;
        }
        float su = (u.isMirrored != 0u) ? (1.0f - u1) : u1;
        float sv = v1;

        uint srcW = lumaTex.get_width();
        uint srcH = lumaTex.get_height();
        float2 srcMaxCoord = float2(float(max(int(srcW) - 1, 0)), float(max(int(srcH) - 1, 0)));
        uint2 srcCoord = uint2(clamp(floor(float2(su, sv) * float2(float(srcW), float(srcH))), float2(0.0f), srcMaxCoord));

        float3 rgb;
        if ((u.flags & FLAG_INPUT_IS_RGBA) != 0u) {
            rgb = lumaTex.read(srcCoord).rgb;
        } else {
            float sY = lumaTex.read(srcCoord).r;
            constexpr sampler chromaSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 srcDim = float2(float(srcW), float(srcH));
            float2 chromaDim = float2(float(chromaTex.get_width()), float(chromaTex.get_height()));
            float2 lumaPos = float2(su, sv) * srcDim - 0.5f;
            float chromaU = (chromaDim.x < srcDim.x)
                ? ((lumaPos.x * 0.5f + 0.5f) / max(chromaDim.x, 1.0f))
                : su;
            float chromaV = (chromaDim.y < srcDim.y)
                ? ((lumaPos.y * 0.5f + 0.5f) / max(chromaDim.y, 1.0f))
                : sv;
            float2 sCbCr = chromaTex.sample(chromaSampler, float2(chromaU, chromaV)).rg;

            float codeScale = u.ycbcrParams0.x;
            float lumaOffset = u.ycbcrParams0.y;
            float lumaRange = max(u.ycbcrParams0.z, 1e-6f);
            float chromaOffset = u.ycbcrParams0.w;
            float chromaRange = max(u.ycbcrParams1.x, 1e-6f);

            float yNorm = (sY * codeScale - lumaOffset) / lumaRange;
            float cbNorm = (sCbCr.x * codeScale - chromaOffset) / chromaRange;
            float crNorm = (sCbCr.y * codeScale - chromaOffset) / chromaRange;
            rgb = u.ycbcrToRGB * float3(yNorm, cbNorm, crNorm);
        }

        bool bypassAll = (u.bypassGrading != 0u);
        if (!bypassAll && ((u.flags & FLAG_BYPASS_CST) == 0u)) {
            float3 linearInput;
            bool isLog = false;
            if ((u.flags & FLAG_INPUT_IS_CLOG3) != 0u) {
                float3 t = rgb * u.ycbcrParams1.y + float3(u.ycbcrParams1.z);
                linearInput = canonLog3Decode(t);
                isLog = true;
            } else if ((u.flags & FLAG_INPUT_IS_CLOG2) != 0u) {
                float3 t = rgb * u.ycbcrParams1.y + float3(u.ycbcrParams1.z);
                linearInput = canonLog2Decode(t);
                isLog = true;
            } else {
                linearInput = rec709InverseOETF(rgb);
            }

            float3 linearOutput = max(u.gamutMatrix * linearInput, float3(0.0f));
            if ((u.flags & FLAG_HAS_BASIC_GRADE) != 0u) {
                linearOutput = applyBasicGrade(linearOutput, u);
            }
            if (isLog && ((u.flags & FLAG_SOFT_ROLLOFF) != 0u)) {
                linearOutput = softRollOff(linearOutput);
            }
            rgb = rec709OETF(linearOutput);
        }

        if ((u.flags & FLAG_CLAMP_UNORM_OUTPUT) != 0u) {
            rgb = clamp(rgb, 0.0f, 1.0f);
        }

        outTex.write(float4(rgb, 1.0f), gid);
    }

    struct DisplayVertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex DisplayVertexOut mobile_video_display_vertex(
        uint vid [[vertex_id]],
        constant MobileViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        float2 positions[3] = {
            float2(-1.0f, -1.0f),
            float2(3.0f, -1.0f),
            float2(-1.0f, 3.0f)
        };
        float2 ndc = positions[vid];
        float2 scale = max(u.rectTransform.xy, float2(1e-5f));
        float2 offset = u.rectTransform.zw;
        float2 norm = (ndc - offset) / scale;
        DisplayVertexOut out;
        out.position = float4(ndc, 0.0f, 1.0f);
        out.texCoord = float2(norm.x * 0.5f + 0.5f, 0.5f - norm.y * 0.5f);
        return out;
    }

    fragment half4 mobile_video_display_fragment(
        DisplayVertexOut in [[stage_in]],
        texture2d<float, access::sample> gradedTex [[texture(0)]],
        constant MobileViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        if (in.texCoord.x < 0.0f || in.texCoord.x > 1.0f ||
            in.texCoord.y < 0.0f || in.texCoord.y > 1.0f) {
            return half4(u.backgroundColor);
        }
        constexpr sampler dispSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 color = gradedTex.sample(dispSampler, in.texCoord);
        float3 linearSource = rec709InverseOETF(color.rgb);
        float3 linearDisplayP3 = clamp(u.displayMatrix * linearSource, float3(0.0f), float3(1.0f));
        return half4(half3(linearDisplayP3), 1.0h);
    }
    """
}
