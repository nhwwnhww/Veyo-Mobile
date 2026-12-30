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
    constant uint FLAG_INPUT_IS_APPLE_LOG  = 1u << 7;
    constant uint FLAG_HAS_CUSTOM_LUT                = 1u << 8;
    constant uint FLAG_HAS_BUILTIN_LOOK              = 1u << 9;
    constant uint FLAG_HAS_TONE_CURVE                = 1u << 10;
    constant uint FLAG_HAS_COLOR_MIXER               = 1u << 11;
    constant uint FLAG_HAS_POINT_COLOR               = 1u << 12;
    constant uint FLAG_VISUALIZE_POINT_COLOR_RANGE   = 1u << 13;
    constant uint FLAG_HAS_EFFECTS                   = 1u << 14;
    constant uint FLAG_HAS_DENOISE                   = 1u << 15;
    constant uint FLAG_HAS_PREV_FRAME                = 1u << 16;
    constant uint FLAG_HAS_VIDEO_MASK                = 1u << 17;
    constant uint FLAG_VISUALIZE_VIDEO_MASK          = 1u << 18;
    constant uint FLAG_INPUT_IS_DJI_DLOG_M           = 1u << 19;
    constant uint FLAG_INPUT_IS_DJI_HLG              = 1u << 20;

    struct MobileGradingUniforms {
        float3x3 ycbcrToRGB;
        float3x3 gamutMatrix;
        float4 ycbcrParams0;        // (codeScale, lumaOffset, lumaRange, chromaOffset)
        float4 ycbcrParams1;        // (chromaRange, legalToCodeScale, legalToCodeOffset, unused)
        float4 primaryBasic0;       // (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
        float4 primaryBasic1;       // (tempNorm, tintNorm, saturationScale, vibranceNorm)
        float4 primaryBasic2;       // (whitesNorm, blacksNorm, dehazeNorm, textureNorm)
        float4 primaryBasic3;       // (clarityNorm, bloomNorm[0..1], grainNorm[0..1], vignetteNorm[-1..1])
        float4 lutDomainMin;        // (minR, minG, minB, lutIntensity)
        float4 lutDomainMax;        // (maxR, maxG, maxB, unused)
        float4 denoiseParams;       // (strengthNorm, temporalNorm, chromaNorm, detailNorm)
        uint flags;
        uint rotationQuarterTurns;
        uint isMirrored;
        uint bypassGrading;
        uint builtInLookIndex;
        uint lutSize;
        float lutIntensity;
        float toneCurveRefineSat;
        uint pointColorCount;
        int selectedPointColorIndex;
        uint reserved0;
        uint reserved1;
        float4 hslBands[8];             // (hueNorm[-1..1], satNorm[-1..1], lumNorm[-1..1], 0)
        float4 pointColorSamples[8];    // (h[0..360], s[0..1], l[0..1], range[0..1])
        float4 pointColorShifts[8];     // (hueShiftNorm[-1..1], satShiftNorm[-1..1], lumShiftNorm[-1..1], 0)
        float4 maskTransform0;          // (curCenterX, curCenterY, invScaleX, invScaleY)
        float4 maskTransform1;          // (anchorCenterX, anchorCenterY, feather, opacity)
        float4 maskBoxBounds;           // (minX, minY, maxX, maxY)
        float4 maskBasic0;              // (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
        float4 maskBasic1;              // (tempNorm, tintNorm, satNorm, modeBits: bit0=useTex, bit1=invert)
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

    inline float appleLogDecodeScalar(float p) {
        constexpr float r0 = -0.05641088f;
        constexpr float c = 47.28711236f;
        constexpr float beta = 0.00964052f;
        constexpr float gamma = 0.08550479f;
        constexpr float delta = 0.69336945f;
        constexpr float pt = 0.20855532f; // c * (0.01 - r0)^2
        if (p >= pt) {
            return exp2((p - delta) / gamma) - beta;
        } else if (p >= 0.0f) {
            return sqrt(p / c) + r0;
        }
        return r0;
    }

    inline float3 appleLogDecode(float3 p) {
        return float3(
            appleLogDecodeScalar(p.r),
            appleLogDecodeScalar(p.g),
            appleLogDecodeScalar(p.b)
        );
    }

    inline float djiDLogMDecodeScalar(float x) {
        float v = max(x, 0.0f);
        constexpr float toe = 0.092f;
        if (v <= toe) {
            return (v / toe) * 0.012f;
        }
        float normalized = (v - toe) / (1.0f - toe);
        return 0.012f + (pow(10.0f, normalized * 1.95f) - 1.0f) / (pow(10.0f, 1.95f) - 1.0f) * 1.45f;
    }

    inline float3 djiDLogMDecode(float3 p) {
        return float3(
            djiDLogMDecodeScalar(p.r),
            djiDLogMDecodeScalar(p.g),
            djiDLogMDecodeScalar(p.b)
        );
    }

    inline float hlgInverseOETFScalar(float x) {
        float e = max(x, 0.0f);
        if (e <= 0.5f) {
            return (e * e) / 3.0f;
        }
        constexpr float a = 0.17883277f;
        constexpr float b = 0.28466892f;
        constexpr float c = 0.55991073f;
        return (exp((e - c) / a) + b) / 12.0f;
    }

    inline float3 hlgDecode(float3 p) {
        return float3(
            hlgInverseOETFScalar(p.r),
            hlgInverseOETFScalar(p.g),
            hlgInverseOETFScalar(p.b)
        );
    }

    inline float3 sampleLUT3DTrilinear(
        texture3d<float, access::sample> lutTex,
        uint lutSize,
        float3 coord
    ) {
        constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float n = float(max(lutSize, 2u));
        float3 clamped = clamp(coord, 0.0f, 1.0f);
        float3 sampleCoord = clamped * ((n - 1.0f) / n) + (0.5f / n);
        return lutTex.sample(lutSampler, sampleCoord).rgb;
    }

    inline float3 filmicSCurve(float3 v, float strength) {
        float3 s = v * v * (3.0f - 2.0f * v);
        return mix(v, s, strength);
    }

    inline float3 applyBuiltInLook(float3 rgb, uint lookIndex) {
        constexpr float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);
        float3 c = clamp(rgb, 0.0f, 1.0f);
        float luma = dot(c, lumaW);
        float blackAnchor = smoothstep(0.0f, 0.08f, luma);
        float shadowW = blackAnchor * (1.0f - smoothstep(0.04f, 0.46f, luma));
        float highW = smoothstep(0.40f, 1.0f, luma);

        if (lookIndex == 1u) {
            // Kodak 2383: classic print toe, rich color matrix, warm creamy highlights, cool cyan shadows
            const float3x3 kodakMatrix = float3x3(
                float3( 0.96f,  0.05f, -0.01f),
                float3(-0.02f,  1.03f, -0.01f),
                float3( 0.00f,  0.04f,  0.96f)
            );
            c = pow(max(c, 0.0f), float3(1.08f));
            c = filmicSCurve(c, 0.52f);
            c = clamp(kodakMatrix * c, 0.0f, 1.0f);
            float3 warmHi = mix(float3(1.0f), float3(1.09f, 1.02f, 0.86f), highW);
            float3 coolSh = mix(float3(1.0f), float3(0.88f, 0.97f, 1.10f), shadowW);
            c *= warmHi * coolSh;
            float outLuma = dot(c, lumaW);
            c = mix(float3(outLuma), c, 1.14f - 0.16f * highW);
        } else if (lookIndex == 2u) {
            // 电影青橙: strong teal lower-shadows + warm amber-orange highlights & midtone separation
            const float3x3 tealOrangeMatrix = float3x3(
                float3( 1.08f, -0.04f, -0.04f),
                float3(-0.02f,  1.02f,  0.00f),
                float3(-0.05f,  0.04f,  1.01f)
            );
            c = filmicSCurve(c, 0.40f);
            c = clamp(tealOrangeMatrix * c, 0.0f, 1.0f);
            float3 tealSh = mix(float3(1.0f), float3(0.72f, 1.05f, 1.18f), shadowW);
            float3 orangeHi = mix(float3(1.0f), float3(1.18f, 0.98f, 0.74f), highW);
            c *= tealSh * orangeHi;
            float outLuma = dot(c, lumaW);
            c = mix(float3(outLuma), c, 1.15f);
        } else if (lookIndex == 3u) {
            // 清透日常: airy lifted midtones, crisp cool-neutral whites, fresh bright contrast
            c = filmicSCurve(c, 0.20f);
            float3 liftedMid = pow(max(c, 0.0f), float3(0.80f));
            c = mix(c, liftedMid, blackAnchor * (1.0f - highW * 0.45f));
            c += float3(0.018f) * shadowW;
            float3 freshHi = mix(float3(1.0f), float3(0.97f, 1.01f, 1.06f), highW);
            c *= freshHi;
            float outLuma = dot(c, lumaW);
            c = mix(float3(outLuma), c, 1.12f);
        } else if (lookIndex == 4u) {
            // 舞台夜景: deep moody blacks, cool indigo shadow tint, early highlight roll-off + warm stage glow
            c = pow(max(c, 0.0f), float3(1.14f));
            float3 hiCompressed = 0.58f + 0.42f * tanh(min(max(c - 0.58f, 0.0f) / 0.42f, 20.0f));
            c = select(c, hiCompressed, c > 0.58f);
            float3 nightSh = mix(float3(1.0f), float3(0.82f, 0.91f, 1.16f), shadowW);
            float3 stageHi = mix(float3(1.0f), float3(1.08f, 1.00f, 0.88f), highW);
            c *= nightSh * stageHi;
            float outLuma = dot(c, lumaW);
            c = mix(c, float3(outLuma), highW * 0.22f);
        } else if (lookIndex == 5u) {
            // 电影黑白: panchromatic silver-halide monochrome + high-contrast ink S-curve
            float mono = clamp(dot(c, float3(0.299f, 0.587f, 0.114f)), 0.0f, 1.0f);
            mono = pow(mono, 1.08f);
            float monoCurve = mono * mono * (3.0f - 2.0f * mono);
            mono = mix(mono, monoCurve, 0.58f);
            c = float3(mono);
        }
        return clamp(c, 0.0f, 1.0f);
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

        // 1. Exposure
        c *= exp2(u.primaryBasic0.x);

        // 2. White Balance (Temperature & Tint)
        float temp = u.primaryBasic1.x;
        float tint = u.primaryBasic1.y;
        float3 wb = float3(
            exp2(temp * 0.45f + tint * 0.20f),
            exp2(-tint * 0.25f),
            exp2(-temp * 0.45f + tint * 0.20f)
        );
        wb /= max(dot(wb, lumaW), 1e-4f);
        c *= wb;

        // 3. Contrast
        float contrast = u.primaryBasic0.y;
        if (abs(contrast) > 1e-5f) {
            float p = exp2(contrast * 0.9f);
            c = 0.18f * pow(max(c, float3(0.0f)) / 0.18f, float3(p));
        }

        // 4. Highlights & Shadows
        float luma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
        float shadowW = exp(-luma / 0.18f);
        float highW = smoothstep(0.18f, 1.0f, luma);
        c *= exp2(u.primaryBasic0.w * 1.15f * shadowW + u.primaryBasic0.z * 1.15f * highW);

        // 5. Whites & Blacks
        float whites = u.primaryBasic2.x;
        float blacks = u.primaryBasic2.y;
        if (abs(whites) > 1e-5f || abs(blacks) > 1e-5f) {
            float wbLuma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
            float whiteW = smoothstep(0.42f, 1.0f, wbLuma);
            float blackW = 1.0f - smoothstep(0.0f, 0.24f, wbLuma);
            c += c * (whites * 0.45f * whiteW) + float3(whites * 0.035f * whiteW * whiteW);
            c = max(c + float3(blacks * 0.055f * blackW), float3(0.0f));
        }

        // 6. Dehaze (atmospheric transmission + midtone contrast + chroma restore)
        float dehaze = u.primaryBasic2.z;
        if (abs(dehaze) > 1e-5f) {
            if (dehaze > 0.0f) {
                float minCh = min(c.r, min(c.g, c.b));
                float veil = minCh * dehaze * 0.26f;
                float denom = max(1.0f - dehaze * 0.24f, 0.55f);
                c = max((c - float3(veil)) / denom, float3(0.0f));
                float p = exp2(dehaze * 0.26f);
                c = 0.18f * pow(max(c, float3(0.0f)) / 0.18f, float3(p));
                float dhLuma = dot(c, lumaW);
                c = mix(float3(dhLuma), c, 1.0f + dehaze * 0.18f);
            } else {
                float mist = -dehaze;
                float dhLuma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
                float mistW = mist * 0.18f * (1.0f - smoothstep(0.20f, 1.0f, dhLuma) * 0.45f);
                c = mix(c, float3(0.45f), mistW);
            }
        }

        // 7. Vibrance (chroma-weighted saturation with gentle skin-tone protection)
        float vibrance = u.primaryBasic1.w;
        if (abs(vibrance) > 1e-5f) {
            float maxC = max(c.r, max(c.g, c.b));
            float minC = min(c.r, min(c.g, c.b));
            float satProxy = (maxC > 1e-4f) ? clamp((maxC - minC) / maxC, 0.0f, 1.0f) : 0.0f;
            float skinMask = (c.r > c.g && c.g > c.b) ? smoothstep(0.02f, 0.25f, c.r - c.b) : 0.0f;
            float vibW = (1.0f - satProxy * 0.85f) * (1.0f - (vibrance > 0.0f ? 0.35f * skinMask : 0.0f));
            float vibScale = max(0.0f, 1.0f + vibrance * 0.85f * vibW);
            float vLuma = dot(c, lumaW);
            c = mix(float3(vLuma), c, vibScale);
        }

        // 8. Saturation
        float sat = max(u.primaryBasic1.z, 0.0f);
        float outLuma = dot(c, lumaW);
        c = mix(float3(outLuma), c, sat);
        return max(c, float3(0.0f));
    }

    inline float sampleSourceLuma(
        texture2d<float, access::read> lumaTex,
        int2 coord,
        int2 maxCoord,
        constant MobileGradingUniforms& u
    ) {
        uint2 c = uint2(clamp(coord, int2(0), maxCoord));
        if ((u.flags & FLAG_INPUT_IS_RGBA) != 0u) {
            float3 p = lumaTex.read(c).rgb;
            return dot(p, float3(0.2126f, 0.7152f, 0.0722f));
        } else {
            float sY = lumaTex.read(c).r;
            float codeScale = u.ycbcrParams0.x;
            float lumaOffset = u.ycbcrParams0.y;
            float lumaRange = max(u.ycbcrParams0.z, 1e-6f);
            return clamp((sY * codeScale - lumaOffset) / lumaRange, 0.0f, 1.0f);
        }
    }

    inline float3 rgbToHSL(float3 rgb) {
        float3 c = clamp(rgb, 0.0f, 1.0f);
        float maxV = max(c.r, max(c.g, c.b));
        float minV = min(c.r, min(c.g, c.b));
        float delta = maxV - minV;
        float l = 0.5f * (maxV + minV);
        float h = 0.0f;
        float s = 0.0f;
        if (delta > 1e-6f) {
            s = (l < 0.5f)
                ? (delta / max(maxV + minV, 1e-6f))
                : (delta / max(2.0f - maxV - minV, 1e-6f));
            if (maxV == c.r) {
                h = fmod((c.g - c.b) / delta, 6.0f);
                if (h < 0.0f) { h += 6.0f; }
            } else if (maxV == c.g) {
                h = ((c.b - c.r) / delta) + 2.0f;
            } else {
                h = ((c.r - c.g) / delta) + 4.0f;
            }
            h *= 60.0f;
            if (h < 0.0f) { h += 360.0f; }
        }
        return float3(h, clamp(s, 0.0f, 1.0f), clamp(l, 0.0f, 1.0f));
    }

    inline float3 hslToRGB(float3 hsl) {
        float h = fmod(hsl.x, 360.0f);
        if (h < 0.0f) { h += 360.0f; }
        float s = clamp(hsl.y, 0.0f, 1.0f);
        float l = clamp(hsl.z, 0.0f, 1.0f);
        if (s <= 1e-6f) {
            return float3(l);
        }
        float c = (1.0f - abs(2.0f * l - 1.0f)) * s;
        float hp = h / 60.0f;
        float x = c * (1.0f - abs(fmod(hp, 2.0f) - 1.0f));
        float3 rgb1;
        if (hp < 1.0f)      { rgb1 = float3(c, x, 0.0f); }
        else if (hp < 2.0f) { rgb1 = float3(x, c, 0.0f); }
        else if (hp < 3.0f) { rgb1 = float3(0.0f, c, x); }
        else if (hp < 4.0f) { rgb1 = float3(0.0f, x, c); }
        else if (hp < 5.0f) { rgb1 = float3(x, 0.0f, c); }
        else                { rgb1 = float3(c, 0.0f, x); }
        float m = l - 0.5f * c;
        return clamp(rgb1 + float3(m), 0.0f, 1.0f);
    }

    inline float circularHueDelta(float h, float center) {
        float d = fmod(h - center + 540.0f, 360.0f) - 180.0f;
        return d;
    }

    inline float3 applyToneCurve(
        float3 rgb,
        texture2d<float, access::sample> curveTex,
        float refineSat
    ) {
        constexpr sampler curveSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr float scale = 255.0f / 256.0f;
        constexpr float offset = 0.5f / 256.0f;
        float3 c = clamp(rgb, 0.0f, 1.0f);

        float rMaster = curveTex.sample(curveSampler, float2(c.r * scale + offset, 0.5f)).a;
        float gMaster = curveTex.sample(curveSampler, float2(c.g * scale + offset, 0.5f)).a;
        float bMaster = curveTex.sample(curveSampler, float2(c.b * scale + offset, 0.5f)).a;

        float rOut = curveTex.sample(curveSampler, float2(clamp(rMaster, 0.0f, 1.0f) * scale + offset, 0.5f)).r;
        float gOut = curveTex.sample(curveSampler, float2(clamp(gMaster, 0.0f, 1.0f) * scale + offset, 0.5f)).g;
        float bOut = curveTex.sample(curveSampler, float2(clamp(bMaster, 0.0f, 1.0f) * scale + offset, 0.5f)).b;
        float3 curved = clamp(float3(rOut, gOut, bOut), 0.0f, 1.0f);

        float satComp = clamp(refineSat, 0.0f, 1.0f);
        if (satComp > 1e-4f) {
            constexpr float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);
            float inLuma = dot(c, lumaW);
            float outLuma = dot(curved, lumaW);
            float3 inChroma = c - float3(inLuma);
            float lumaRatio = clamp(outLuma / max(inLuma, 1e-3f), 0.5f, 1.5f);
            float3 balanced = clamp(float3(outLuma) + inChroma * lumaRatio, 0.0f, 1.0f);
            curved = mix(curved, balanced, satComp);
        }
        return curved;
    }

    inline float3 applyColorMixerHSL(float3 rgb, constant MobileGradingUniforms& u) {
        constexpr float bandCenters[8] = { 0.0f, 30.0f, 60.0f, 120.0f, 180.0f, 240.0f, 275.0f, 315.0f };
        constexpr float leftSpans[8]   = { 45.0f, 30.0f, 30.0f, 60.0f, 60.0f, 60.0f, 35.0f, 40.0f };
        constexpr float rightSpans[8]  = { 30.0f, 30.0f, 60.0f, 60.0f, 60.0f, 35.0f, 40.0f, 45.0f };
        constexpr float kPi = 3.14159265f;

        float3 hsl = rgbToHSL(rgb);
        float satMask = smoothstep(0.015f, 0.10f, hsl.y);
        if (satMask <= 1e-5f) {
            return rgb;
        }

        float dHue = 0.0f;
        float dSat = 0.0f;
        float dLum = 0.0f;
        for (uint i = 0u; i < 8u; ++i) {
            float4 band = u.hslBands[i];
            if (abs(band.x) <= 1e-5f && abs(band.y) <= 1e-5f && abs(band.z) <= 1e-5f) {
                continue;
            }
            float delta = circularHueDelta(hsl.x, bandCenters[i]);
            float span = (delta < 0.0f) ? leftSpans[i] : rightSpans[i];
            float t = clamp(abs(delta) / span, 0.0f, 1.0f);
            float w = 0.5f * (1.0f + cos(t * kPi));
            dHue += w * band.x;
            dSat += w * band.y;
            dLum += w * band.z;
        }

        hsl.x += dHue * 30.0f * satMask;
        float satShift = clamp(dSat, -1.0f, 1.0f) * satMask;
        hsl.y = (satShift >= 0.0f)
            ? (hsl.y + (1.0f - hsl.y) * satShift * 0.78f)
            : (hsl.y * (1.0f + satShift));
        float lumShift = clamp(dLum, -1.0f, 1.0f) * satMask;
        hsl.z = clamp(hsl.z + lumShift * 0.28f * (1.0f - abs(2.0f * hsl.z - 1.0f) * 0.5f), 0.0f, 1.0f);
        return hslToRGB(hsl);
    }

    inline float pointColorWeight(float3 hsl, float4 sampleHSLRange) {
        float rangeNorm = clamp(sampleHSLRange.w, 0.0f, 1.0f);
        float hRadius = mix(10.0f, 55.0f, rangeNorm);
        float sRadius = mix(0.12f, 0.55f, rangeNorm);
        float lRadius = mix(0.14f, 0.65f, rangeNorm);

        float dh = abs(circularHueDelta(hsl.x, sampleHSLRange.x)) / hRadius;
        float ds = abs(hsl.y - sampleHSLRange.y) / sRadius;
        float dl = abs(hsl.z - sampleHSLRange.z) / lRadius;
        float dist = sqrt(dh * dh + ds * ds * 0.65f + dl * dl * 0.45f);
        float satGate = smoothstep(0.015f, 0.08f, hsl.y);
        return (1.0f - smoothstep(0.25f, 1.15f, dist)) * satGate;
    }

    inline float3 applyPointColor(float3 rgb, constant MobileGradingUniforms& u) {
        uint count = min(u.pointColorCount, 8u);
        if (count == 0u) {
            return rgb;
        }
        float3 hsl = rgbToHSL(rgb);
        float totalH = 0.0f;
        float totalS = 0.0f;
        float totalL = 0.0f;
        for (uint i = 0u; i < count; ++i) {
            float4 shifts = u.pointColorShifts[i];
            if (abs(shifts.x) <= 1e-5f && abs(shifts.y) <= 1e-5f && abs(shifts.z) <= 1e-5f) {
                continue;
            }
            float w = pointColorWeight(hsl, u.pointColorSamples[i]);
            totalH += shifts.x * w;
            totalS += shifts.y * w;
            totalL += shifts.z * w;
        }
        hsl.x += clamp(totalH, -1.5f, 1.5f) * 45.0f;
        float sShift = clamp(totalS, -1.0f, 1.0f);
        hsl.y = (sShift >= 0.0f)
            ? (hsl.y + (1.0f - hsl.y) * sShift * 0.80f)
            : (hsl.y * (1.0f + sShift));
        float lShift = clamp(totalL, -1.0f, 1.0f);
        hsl.z = clamp(hsl.z + lShift * 0.30f * (1.0f - abs(2.0f * hsl.z - 1.0f) * 0.45f), 0.0f, 1.0f);
        return hslToRGB(hsl);
    }

    inline float3 visualizePointColorMask(float3 rgb, constant MobileGradingUniforms& u) {
        uint count = min(u.pointColorCount, 8u);
        if (count == 0u) {
            return rgb;
        }
        float3 hsl = rgbToHSL(rgb);
        float w = 0.0f;
        if (u.selectedPointColorIndex >= 0 && uint(u.selectedPointColorIndex) < count) {
            w = pointColorWeight(hsl, u.pointColorSamples[u.selectedPointColorIndex]);
        } else {
            for (uint i = 0u; i < count; ++i) {
                w = max(w, pointColorWeight(hsl, u.pointColorSamples[i]));
            }
        }
        constexpr float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);
        float gray = dot(rgb, lumaW) * 0.72f;
        return mix(float3(gray), rgb, clamp(w, 0.0f, 1.0f));
    }

    inline float3 sampleSourceRGBAtCoord(
        texture2d<float, access::read> lumaTex,
        texture2d<float, access::sample> chromaTex,
        int2 coord,
        int2 maxCoord,
        float2 srcDim,
        float2 chromaDim,
        constant MobileGradingUniforms& u
    ) {
        uint2 c = uint2(clamp(coord, int2(0), maxCoord));
        if ((u.flags & FLAG_INPUT_IS_RGBA) != 0u) {
            return lumaTex.read(c).rgb;
        }
        float sY = lumaTex.read(c).r;
        constexpr sampler chromaSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(c) + 0.5f) / max(srcDim, float2(1.0f));
        float2 lumaPos = uv * srcDim - 0.5f;
        float chromaU = (chromaDim.x < srcDim.x)
            ? ((lumaPos.x * 0.5f + 0.5f) / max(chromaDim.x, 1.0f))
            : uv.x;
        float chromaV = (chromaDim.y < srcDim.y)
            ? ((lumaPos.y * 0.5f + 0.5f) / max(chromaDim.y, 1.0f))
            : uv.y;
        float2 sCbCr = chromaTex.sample(chromaSampler, float2(chromaU, chromaV)).rg;

        float codeScale = u.ycbcrParams0.x;
        float lumaOffset = u.ycbcrParams0.y;
        float lumaRange = max(u.ycbcrParams0.z, 1e-6f);
        float chromaOffset = u.ycbcrParams0.w;
        float chromaRange = max(u.ycbcrParams1.x, 1e-6f);

        float yNorm = (sY * codeScale - lumaOffset) / lumaRange;
        float cbNorm = (sCbCr.x * codeScale - chromaOffset) / chromaRange;
        float crNorm = (sCbCr.y * codeScale - chromaOffset) / chromaRange;
        return u.ycbcrToRGB * float3(yNorm, cbNorm, crNorm);
    }

    inline float3 rgbToYCbCr709(float3 rgb) {
        float y = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float cb = (rgb.b - y) * 0.5389f;
        float cr = (rgb.r - y) * 0.6350f;
        return float3(y, cb, cr);
    }

    inline float3 ycbcr709ToRGB(float3 ycc) {
        float r = ycc.x + 1.5748f * ycc.z;
        float g = ycc.x - 0.1873f * ycc.y - 0.4681f * ycc.z;
        float b = ycc.x + 1.8556f * ycc.y;
        return float3(r, g, b);
    }

    inline float3 applySpatialBilateralDenoise(
        float3 centerRGB,
        texture2d<float, access::read> lumaTex,
        texture2d<float, access::sample> chromaTex,
        int2 centerCoord,
        int2 maxCoord,
        float2 srcDim,
        float2 chromaDim,
        constant MobileGradingUniforms& u
    ) {
        float strength = clamp(u.denoiseParams.x, 0.0f, 1.0f);
        float chromaAmt = clamp(u.denoiseParams.z, 0.0f, 1.0f);
        float detail = clamp(u.denoiseParams.w, 0.0f, 1.0f);
        if (strength <= 1e-4f && chromaAmt <= 1e-4f) {
            return centerRGB;
        }

        float3 centerYCC = rgbToYCbCr709(centerRGB);
        float shadowBoost = 1.0f + (1.0f - smoothstep(0.05f, 0.42f, centerYCC.x)) * 0.45f;
        float sigmaY = mix(0.018f, 0.095f, strength * (1.0f - detail * 0.55f)) * shadowBoost;
        float sigmaC = mix(0.035f, 0.180f, chromaAmt) * shadowBoost;
        float inv2SigmaY2 = 1.0f / max(2.0f * sigmaY * sigmaY, 1e-6f);
        float inv2SigmaC2 = 1.0f / max(2.0f * sigmaC * sigmaC, 1e-6f);
        int stepPx = (strength > 0.55f || chromaAmt > 0.65f) ? 2 : 1;

        float yAcc = centerYCC.x;
        float yWAcc = 1.0f;
        float2 cAcc = centerYCC.yz;
        float cWAcc = 1.0f;

        for (int dy = -1; dy <= 1; ++dy) {
            for (int dx = -1; dx <= 1; ++dx) {
                if (dx == 0 && dy == 0) { continue; }
                float spatialW = (dx == 0 || dy == 0) ? 0.72f : 0.45f;
                float3 nRGB = sampleSourceRGBAtCoord(
                    lumaTex, chromaTex,
                    centerCoord + int2(dx * stepPx, dy * stepPx),
                    maxCoord, srcDim, chromaDim, u
                );
                float3 nYCC = rgbToYCbCr709(nRGB);
                float dY = nYCC.x - centerYCC.x;
                float2 dC = nYCC.yz - centerYCC.yz;
                float wY = spatialW * exp(-(dY * dY) * inv2SigmaY2);
                float wC = spatialW * exp(-(dot(dC, dC) + dY * dY * 0.35f) * inv2SigmaC2);
                yAcc += nYCC.x * wY;
                yWAcc += wY;
                cAcc += nYCC.yz * wC;
                cWAcc += wC;
            }
        }

        float outY = mix(centerYCC.x, yAcc / max(yWAcc, 1e-5f), strength * 0.92f);
        float2 outC = mix(centerYCC.yz, cAcc / max(cWAcc, 1e-5f), chromaAmt * 0.95f);
        return ycbcr709ToRGB(float3(outY, outC.x, outC.y));
    }

    inline float evaluateVideoMaskWeight(
        float2 uv,
        texture2d<float, access::sample> maskTex,
        constant MobileGradingUniforms& u
    ) {
        uint modeBits = uint(u.maskBasic1.w + 0.5f);
        bool useTex = (modeBits & 1u) != 0u;
        bool inverted = (modeBits & 2u) != 0u;
        float feather = clamp(u.maskTransform1.z, 0.0f, 1.0f);
        float opacity = clamp(u.maskTransform1.w, 0.0f, 1.0f);

        float rawMask = 0.0f;
        if (useTex) {
            float2 curCenter = u.maskTransform0.xy;
            float2 invScale = u.maskTransform0.zw;
            float2 anchorCenter = u.maskTransform1.xy;
            float2 warpedUV = anchorCenter + (uv - curCenter) * invScale;
            if (warpedUV.x >= 0.0f && warpedUV.x <= 1.0f && warpedUV.y >= 0.0f && warpedUV.y <= 1.0f) {
                constexpr sampler maskSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                float m = maskTex.sample(maskSampler, warpedUV).r;
                if (feather > 0.01f) {
                    float r = feather * 0.022f;
                    float mL = maskTex.sample(maskSampler, clamp(warpedUV + float2(-r, 0.0f), 0.0f, 1.0f)).r;
                    float mR = maskTex.sample(maskSampler, clamp(warpedUV + float2( r, 0.0f), 0.0f, 1.0f)).r;
                    float mU = maskTex.sample(maskSampler, clamp(warpedUV + float2(0.0f, -r), 0.0f, 1.0f)).r;
                    float mD = maskTex.sample(maskSampler, clamp(warpedUV + float2(0.0f,  r), 0.0f, 1.0f)).r;
                    m = m * 0.40f + (mL + mR + mU + mD) * 0.15f;
                }
                rawMask = clamp(m, 0.0f, 1.0f);
            }
        } else {
            float2 bMin = u.maskBoxBounds.xy;
            float2 bMax = u.maskBoxBounds.zw;
            float2 center = 0.5f * (bMin + bMax);
            float2 halfExt = max(0.5f * (bMax - bMin), float2(0.01f));
            float2 d = abs(uv - center) / halfExt;
            float2 q = max(d - float2(0.72f), float2(0.0f));
            float dist = length(q) / 0.28f;
            float edgeLow = mix(0.88f, 0.28f, feather);
            float edgeHigh = mix(1.02f, 1.32f, feather);
            rawMask = 1.0f - smoothstep(edgeLow, edgeHigh, dist);
        }

        if (inverted) {
            rawMask = 1.0f - rawMask;
        }
        return clamp(rawMask * opacity, 0.0f, 1.0f);
    }

    inline float3 applyVideoMaskLocalGrade(float3 rgb, float maskW, constant MobileGradingUniforms& u) {
        if (maskW <= 1e-4f) {
            return rgb;
        }
        const float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);
        float3 lin = rec709InverseOETF(max(rgb, float3(0.0f)));

        // 1. Exposure
        lin *= exp2(u.maskBasic0.x);

        // 2. White Balance
        float temp = u.maskBasic1.x;
        float tint = u.maskBasic1.y;
        if (abs(temp) > 1e-5f || abs(tint) > 1e-5f) {
            float3 wb = float3(
                exp2(temp * 0.42f + tint * 0.18f),
                exp2(-tint * 0.22f),
                exp2(-temp * 0.42f + tint * 0.18f)
            );
            wb /= max(dot(wb, lumaW), 1e-4f);
            lin *= wb;
        }

        // 3. Contrast
        float contrast = u.maskBasic0.y;
        if (abs(contrast) > 1e-5f) {
            float p = exp2(contrast * 0.85f);
            lin = 0.18f * pow(max(lin, float3(0.0f)) / 0.18f, float3(p));
        }

        // 4. Highlights & Shadows
        float hi = u.maskBasic0.z;
        float sh = u.maskBasic0.w;
        if (abs(hi) > 1e-5f || abs(sh) > 1e-5f) {
            float luma = max(dot(max(lin, float3(0.0f)), lumaW), 0.0f);
            float shadowW = exp(-luma / 0.18f);
            float highW = smoothstep(0.18f, 1.0f, luma);
            lin *= exp2(sh * 1.10f * shadowW + hi * 1.10f * highW);
        }

        // 5. Saturation
        float satShift = u.maskBasic1.z;
        if (abs(satShift) > 1e-5f) {
            float satScale = max(0.0f, 1.0f + satShift);
            float outLuma = dot(lin, lumaW);
            lin = mix(float3(outLuma), lin, satScale);
        }

        float3 graded = rec709OETF(max(lin, float3(0.0f)));
        return clamp(mix(rgb, graded, maskW), 0.0f, 1.0f);
    }

    kernel void mobile_video_grade_kernel(
        texture2d<float, access::read> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        texture3d<float, access::sample> lutTex [[texture(3)]],
        texture2d<float, access::sample> toneCurveTex [[texture(4)]],
        texture2d<float, access::read> prevGradedTex [[texture(5)]],
        texture2d<float, access::sample> maskTex [[texture(6)]],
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
        float2 srcDim = float2(float(srcW), float(srcH));
        float2 chromaDim = float2(float(chromaTex.get_width()), float(chromaTex.get_height()));
        int2 maxSrcInt = int2(max(int(srcW) - 1, 0), max(int(srcH) - 1, 0));
        float2 srcMaxCoord = float2(float(maxSrcInt.x), float(maxSrcInt.y));
        uint2 srcCoord = uint2(clamp(floor(float2(su, sv) * srcDim), float2(0.0f), srcMaxCoord));

        float3 rgb = sampleSourceRGBAtCoord(lumaTex, chromaTex, int2(srcCoord), maxSrcInt, srcDim, chromaDim, u);

        bool bypassAll = (u.bypassGrading != 0u);
        if (!bypassAll && ((u.flags & FLAG_HAS_DENOISE) != 0u)) {
            rgb = applySpatialBilateralDenoise(
                rgb, lumaTex, chromaTex, int2(srcCoord), maxSrcInt, srcDim, chromaDim, u
            );
        }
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
            } else if ((u.flags & FLAG_INPUT_IS_APPLE_LOG) != 0u) {
                linearInput = appleLogDecode(rgb);
                isLog = true;
            } else if ((u.flags & FLAG_INPUT_IS_DJI_DLOG_M) != 0u) {
                linearInput = djiDLogMDecode(rgb);
                isLog = true;
            } else if ((u.flags & FLAG_INPUT_IS_DJI_HLG) != 0u) {
                linearInput = hlgDecode(rgb);
                isLog = true;
            } else {
                linearInput = rec709InverseOETF(rgb);
            }

            float lookIntensity = clamp(u.lutIntensity, 0.0f, 1.0f);
            bool hasCustomLUT = ((u.flags & FLAG_HAS_CUSTOM_LUT) != 0u) && (u.lutSize >= 2u);
            bool hasBuiltInLook = ((u.flags & FLAG_HAS_BUILTIN_LOOK) != 0u) && (u.builtInLookIndex != 0u);
            bool hasLook = (hasCustomLUT || hasBuiltInLook) && (lookIntensity > 1e-4f);

            if (hasLook) {
                // 1. Technical CST first (to Rec.709 display-referred [0, 1])
                if (isLog) {
                    float3 linearCST = max(u.gamutMatrix * linearInput, float3(0.0f));
                    if ((u.flags & FLAG_SOFT_ROLLOFF) != 0u) {
                        linearCST = softRollOff(linearCST);
                    }
                    rgb = rec709OETF(linearCST);
                } else {
                    rgb = clamp(rgb, 0.0f, 1.0f);
                }

                // 2. Style Look or Custom 3D .cube LUT (trilinear hardware sampling)
                float3 baseColor = rgb;
                float3 lookColor = baseColor;
                if (hasCustomLUT) {
                    float3 span = max(u.lutDomainMax.xyz - u.lutDomainMin.xyz, float3(1e-5f));
                    float3 lutCoord = (baseColor - u.lutDomainMin.xyz) / span;
                    lookColor = sampleLUT3DTrilinear(lutTex, u.lutSize, lutCoord);
                } else if (hasBuiltInLook) {
                    lookColor = applyBuiltInLook(baseColor, u.builtInLookIndex);
                }
                rgb = mix(baseColor, lookColor, lookIntensity);

                // 3. Basic grading adjustments in linear light
                if ((u.flags & FLAG_HAS_BASIC_GRADE) != 0u) {
                    float3 postLinear = rec709InverseOETF(max(rgb, float3(0.0f)));
                    postLinear = applyBasicGrade(postLinear, u);
                    rgb = rec709OETF(postLinear);
                }
            } else {
                float3 linearOutput = max(u.gamutMatrix * linearInput, float3(0.0f));
                if ((u.flags & FLAG_HAS_BASIC_GRADE) != 0u) {
                    linearOutput = applyBasicGrade(linearOutput, u);
                }
                if (isLog && ((u.flags & FLAG_SOFT_ROLLOFF) != 0u)) {
                    linearOutput = softRollOff(linearOutput);
                }
                rgb = rec709OETF(linearOutput);
            }

            // Texture (fine local detail) & Clarity (broad midtone local contrast) in single pass
            float textureAmt = u.primaryBasic2.w;
            float clarityAmt = u.primaryBasic3.x;
            if ((u.flags & FLAG_HAS_BASIC_GRADE) != 0u && (abs(textureAmt) > 1e-4f || abs(clarityAmt) > 1e-4f)) {
                int2 sc = int2(srcCoord);
                int2 maxSC = int2(max(int(srcW) - 1, 0), max(int(srcH) - 1, 0));
                float centerY = sampleSourceLuma(lumaTex, sc, maxSC, u);
                float curLuma = clamp(dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)), 0.0f, 1.0f);
                float detailDelta = 0.0f;

                if (abs(textureAmt) > 1e-4f) {
                    float yL = sampleSourceLuma(lumaTex, sc + int2(-2, 0), maxSC, u);
                    float yR = sampleSourceLuma(lumaTex, sc + int2( 2, 0), maxSC, u);
                    float yU = sampleSourceLuma(lumaTex, sc + int2(0, -2), maxSC, u);
                    float yD = sampleSourceLuma(lumaTex, sc + int2(0,  2), maxSC, u);
                    float fineAvg = 0.25f * (yL + yR + yU + yD);
                    float fineWeight = smoothstep(0.02f, 0.14f, curLuma) * (1.0f - smoothstep(0.86f, 0.99f, curLuma));
                    detailDelta += (centerY - fineAvg) * textureAmt * 1.15f * fineWeight;
                }

                if (abs(clarityAmt) > 1e-4f) {
                    int r = max(4, int(max(srcW, srcH) / 220u));
                    float yL = sampleSourceLuma(lumaTex, sc + int2(-r, 0), maxSC, u);
                    float yR = sampleSourceLuma(lumaTex, sc + int2( r, 0), maxSC, u);
                    float yU = sampleSourceLuma(lumaTex, sc + int2(0, -r), maxSC, u);
                    float yD = sampleSourceLuma(lumaTex, sc + int2(0,  r), maxSC, u);
                    float yUL = sampleSourceLuma(lumaTex, sc + int2(-r, -r), maxSC, u);
                    float yDR = sampleSourceLuma(lumaTex, sc + int2( r,  r), maxSC, u);
                    float broadAvg = (yL + yR + yU + yD + yUL + yDR) / 6.0f;
                    float midWeight = smoothstep(0.05f, 0.26f, curLuma) * (1.0f - smoothstep(0.74f, 0.97f, curLuma));
                    detailDelta += (centerY - broadAvg) * clarityAmt * 0.85f * midWeight;
                }

                rgb = clamp(rgb + float3(detailDelta), 0.0f, 1.0f);
            }

            if ((u.flags & FLAG_HAS_TONE_CURVE) != 0u) {
                rgb = applyToneCurve(rgb, toneCurveTex, u.toneCurveRefineSat);
            }
            if ((u.flags & FLAG_HAS_COLOR_MIXER) != 0u) {
                rgb = applyColorMixerHSL(rgb, u);
            }
            if ((u.flags & FLAG_VISUALIZE_POINT_COLOR_RANGE) != 0u) {
                rgb = visualizePointColorMask(rgb, u);
            } else if ((u.flags & FLAG_HAS_POINT_COLOR) != 0u) {
                rgb = applyPointColor(rgb, u);
            }

            if ((u.flags & FLAG_HAS_VIDEO_MASK) != 0u) {
                float maskW = evaluateVideoMaskWeight(ou, maskTex, u);
                rgb = applyVideoMaskLocalGrade(rgb, maskW, u);
                if ((u.flags & FLAG_VISUALIZE_VIDEO_MASK) != 0u) {
                    rgb = mix(rgb, float3(0.08f, 0.86f, 0.92f), maskW * 0.42f);
                }
            }

            // Motion-Adaptive Temporal Anti-Flicker (applied before creative film grain/bloom/vignette)
            if (((u.flags & FLAG_HAS_DENOISE) != 0u) && ((u.flags & FLAG_HAS_PREV_FRAME) != 0u)) {
                float temporalAmt = clamp(u.denoiseParams.y, 0.0f, 1.0f);
                if (temporalAmt > 1e-4f) {
                    uint2 prevMax = uint2(max(int(prevGradedTex.get_width()) - 1, 0), max(int(prevGradedTex.get_height()) - 1, 0));
                    float3 prevRGB = prevGradedTex.read(min(gid, prevMax)).rgb;
                    float3 diffVec = rgb - prevRGB;
                    float diffLen = length(diffVec);
                    float lumaDiff = abs(dot(diffVec, float3(0.2126f, 0.7152f, 0.0722f)));
                    float detail = clamp(u.denoiseParams.w, 0.0f, 1.0f);
                    float motionThresh = mix(0.032f, 0.105f, temporalAmt * (1.0f - detail * 0.45f));
                    float motionGate = exp(-(diffLen * diffLen + lumaDiff * lumaDiff * 2.0f) / max(motionThresh * motionThresh, 1e-5f));
                    float blendW = clamp(temporalAmt * 0.60f * motionGate, 0.0f, 0.60f);
                    rgb = mix(rgb, prevRGB, blendW);
                }
            }

            if ((u.flags & FLAG_HAS_EFFECTS) != 0u) {
                constexpr float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);

                // 1. Black Mist / Highlight Diffusion Bloom
                float bloomAmt = clamp(u.primaryBasic3.y, 0.0f, 1.0f);
                if (bloomAmt > 1e-4f) {
                    int2 sc = int2(srcCoord);
                    int2 maxSC = int2(max(int(srcW) - 1, 0), max(int(srcH) - 1, 0));
                    int r1 = max(6, int(max(srcW, srcH) / 140u));
                    int r2 = r1 * 2;
                    float hiAcc = 0.0f;
                    float y0 = sampleSourceLuma(lumaTex, sc + int2(-r1, 0), maxSC, u);
                    float y1 = sampleSourceLuma(lumaTex, sc + int2( r1, 0), maxSC, u);
                    float y2 = sampleSourceLuma(lumaTex, sc + int2(0, -r1), maxSC, u);
                    float y3 = sampleSourceLuma(lumaTex, sc + int2(0,  r1), maxSC, u);
                    float y4 = sampleSourceLuma(lumaTex, sc + int2(-r2, -r2), maxSC, u);
                    float y5 = sampleSourceLuma(lumaTex, sc + int2( r2, -r2), maxSC, u);
                    float y6 = sampleSourceLuma(lumaTex, sc + int2(-r2,  r2), maxSC, u);
                    float y7 = sampleSourceLuma(lumaTex, sc + int2( r2,  r2), maxSC, u);
                    hiAcc += max(0.0f, y0 - 0.60f) + max(0.0f, y1 - 0.60f)
                           + max(0.0f, y2 - 0.60f) + max(0.0f, y3 - 0.60f);
                    hiAcc += 0.65f * (max(0.0f, y4 - 0.60f) + max(0.0f, y5 - 0.60f)
                                    + max(0.0f, y6 - 0.60f) + max(0.0f, y7 - 0.60f));
                    float halo = (hiAcc / 6.6f) / 0.40f;
                    float3 halationTint = float3(1.03f, 1.00f, 0.96f);
                    rgb = rgb + halationTint * (halo * bloomAmt * 0.44f);
                    // Subtle black-mist shadow veil lift
                    float curLuma = dot(max(rgb, float3(0.0f)), lumaW);
                    float mistVeil = (1.0f - smoothstep(0.0f, 0.42f, curLuma)) * bloomAmt * 0.022f;
                    rgb = clamp(rgb + float3(mistVeil), 0.0f, 1.0f);
                }

                // 2. Bidirectional Vignette (negative = darken corners, positive = lift/de-vignette)
                float vignetteAmt = clamp(u.primaryBasic3.w, -1.0f, 1.0f);
                if (abs(vignetteAmt) > 1e-4f) {
                    float aspect = float(outW) / max(float(outH), 1.0f);
                    float2 centered = (ou - float2(0.5f)) * float2(min(aspect, 1.78f), 1.0f);
                    float d = length(centered) * 1.41421356f;
                    float vMask = smoothstep(0.32f, 1.08f, d);
                    if (vignetteAmt < 0.0f) {
                        float gain = max(0.12f, 1.0f + vignetteAmt * 0.78f * vMask);
                        rgb *= gain;
                    } else {
                        float lift = 1.0f + vignetteAmt * 0.48f * vMask;
                        float3 lifted = rgb * lift;
                        rgb = mix(lifted, min(lifted, float3(1.0f)), smoothstep(0.75f, 1.0f, max(lifted.r, max(lifted.g, lifted.b))));
                    }
                }

                // 3. Temporal Organic Film Grain
                float grainAmt = clamp(u.primaryBasic3.z, 0.0f, 1.0f);
                if (grainAmt > 1e-4f) {
                    uint seed = (gid.x * 374761393u) ^ (gid.y * 668265263u) ^ (u.reserved0 * 2147483647u);
                    seed = (seed ^ (seed >> 13u)) * 1274126177u;
                    seed = seed ^ (seed >> 16u);
                    float n1 = float(seed & 0xFFFFu) / 65535.0f;
                    float n2 = float((seed >> 16u) & 0xFFFFu) / 65535.0f;
                    float noise = (n1 + n2 - 1.0f);
                    float gLuma = clamp(dot(rgb, lumaW), 0.0f, 1.0f);
                    float midMask = smoothstep(0.04f, 0.24f, gLuma) * (1.0f - smoothstep(0.76f, 0.98f, gLuma));
                    rgb = clamp(rgb + float3(noise * grainAmt * 0.13f * midMask), 0.0f, 1.0f);
                }
            }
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
