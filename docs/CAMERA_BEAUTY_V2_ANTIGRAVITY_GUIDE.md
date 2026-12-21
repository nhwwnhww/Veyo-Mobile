# Veyo Camera Beauty v2 — Architecture & Antigravity On-Device Fine-Tuning Guide

> **Target Device**: iPhone 16 Pro Max (A18 Pro, iOS 18+, Swift 6.0 `SWIFT_STRICT_CONCURRENCY: complete`)  
> **Baseline Commit**: Built directly on top of `33be691` (Antigravity's single-pass directional Metal `CIWarpKernel`, 0.5x beauty branch, and GPU/Vision profiling).  
> **Product Goal**: Make Veyo Camera's portrait beauty genuinely publishable for female users (social-ready out of the camera, comparable in aesthetic appeal to Douyin / 醒图 / 轻颜's flagship `清透感` / `白皙` / `氧气冷白` / `电影HD` looks) while preserving Veyo's clean, non-plastic optical identity and **0ms / 0% overhead** when disabled.

---

## 1. Aesthetic Benchmark Diagnosis (Why v1 Looked Amateur vs. Douyin Reference)

Side-by-side analysis of Douyin's `原图` vs. `白皙 (80)` / `清透感 (80)` / `电影HD (80)` reveals 4 decisive aesthetic pillars:

1. **De-Yellow & Cool-Fair Separation (去黄冷白 + 背景隔离)**
   - Indoor overhead lighting casts a yellow-olive muddiness on Asian skin tones.
   - v1 mistakenly shifted `CITemperatureAndTint` warmer (`6500K -> 6340K`) and boosted global saturation, making skin **more yellow and dull**.
   - **v2 Fix**: Shift skin tones **cooler and slightly rosy-pink** (`targetNeutral.x > 6500`, `targetNeutral.y < 0`), lift shadows cleanly, and keep background walls neutral via skin/face masking.
2. **Creamy Skin ≠ Blurry Eyes/Hair (保边磨皮，锁死五官与发丝锐度)**
   - Douyin's `清透感` and `电影HD` smooth skin blotchiness while keeping stray hairs, eyelashes, eyebrows, and teeth razor sharp.
   - **v2 Target**: Upgrade v2's current 0.5x `CINoiseReduction + CIGaussianBlur` branch to an **inline YCbCr skin-masked bilateral `CIColorKernel`** (see Section 3.1) so high-gradient edges (eyes, brows, lashes, hair) and non-skin pixels are mathematically untouched.
3. **Invisible Micro-Makeup ("伪素颜气色")**
   - The biggest "instant glow-up" in Douyin `白皙` & `清透感` comes from 3 subtle landmark-anchored layers:
     - **Water-gloss lip tint** (cherry-rose for `白皙`, fresh peach-coral for `清透感`) — transforms tired muted lips instantly.
     - **Diffused apple-of-cheek blush** — prevents cool-fair skin from looking flat or ghostly.
     - **Under-eye dark-circle lift + crisp eye catchlights** — makes the subject look rested and lively.
4. **One-Tap Emotional Looks + Single Master Slider**
   - Users don't want to tune raw filter math. Beauty v2 exposes 4 curated one-tap looks (`清透感`, `白皙`, `氧气冷白`, `电影HD`) driven by `CameraBeautyRecipe`, with one master intensity slider (`0–100%`, default `78%`) plus 3 quick modular toggles (`美颜磨皮`, `自然微妆`, `瘦脸微调`).

---

## 2. What Is Already Implemented in the Repo (v2 Scaffold)

| File | What's Live Now |
|---|---|
| `App/VeyoMobileApp/Camera/VeyoCameraModels.swift` | `CameraBeautyLook` (`clearGlow`, `porcelainFair`, `oxygenCool`, `cinemaHD`), `CameraBeautyRecipe` (12 tunable aesthetic coefficients), extended `CameraBeautySettings`, and 76-point `CameraTrackedFaceGeometry` (preserving `33be691`'s `yawRadians`, `pitchRadians`, `rollRadians`, `leftSideWeight`, `rightSideWeight` + adding `leftEyeCenter`, `rightEyeCenter`, `eyeRadius`, `leftBlushCenter`, `rightBlushCenter`, `mouthCenter`, `mouthWidth`, `mouthHeight`, `outerLipPoints`, `innerLipPoints`). |
| `App/VeyoMobileApp/Camera/VeyoCameraMetalView.swift` | `CameraFaceLandmarkTracker` extracts & EMA-smooths all 76-point anchors on its throttled 15Hz background queue. `CameraBeautyProcessor` runs: **(1)** Antigravity's single-pass Metal `CIWarpKernel` slimming (`FaceSlimWarpKernelCache`), **(2)** 0.5x fast de-yellow cool-fair skin pass, and **(3)** CoreImage micro-makeup baseline (`applyLandmarkMicroMakeup`: under-eye lift, apple blush, elliptical soft-light lip tint, still-capture eye crispness). |
| `App/VeyoMobileApp/Camera/VeyoCameraController.swift` | `selectBeautyLook(_:)`, `updateBeautyMasterIntensity(_:)`, `toggleOneTapMakeup()`, `updateMakeupIntensity(_:)`, plus full-res HEIF still baking and spec badge tagging. |
| `App/VeyoMobileApp/Camera/VeyoCameraView.swift` | Upgraded `CameraBeautyDrawerView` with horizontal 4-look card strip (`原图 \| 清透感 \| 白皙 \| 氧气冷白 \| 电影HD`), master intensity slider, 3 modular toggle pills, live `已锁定人脸` indicator, and long-press A/B original comparison on `CameraActiveBeautyBadgeView`. |

---

## 3. Antigravity On-Device Upgrade & Fine-Tuning Tasks

Use the same **inline Metal `MTLDevice.makeLibrary(source:options:)` + `CIKernel(functionName:fromMetalLibraryData:)`** pattern already proven in `FaceSlimWarpKernelCache` (zero `.xcodeproj` / `pbxproj` edits required!).

### Task 1 — Replace 0.5x Gaussian Beauty with YCbCr Skin-Masked Bilateral Metal `CIColorKernel`
- **Hook**: `CameraBeautyProcessor.applyPortraitBeauty` (`[Antigravity Upgrade Hook #1]`).
- **Why**: Eliminates any residual halo/softness on eyebrows, eyelashes, nostrils, and stray hair while giving true "奶油肌" porcelain skin smoothness.
- **Shader Spec**:
  1. Convert RGB -> YCbCr (`Cb`, `Cr`) and compute a smooth soft skin probability `skinMask` (`Cb in [77, 127]`, `Cr in [133, 173]` in 8-bit scale, feathered with `smoothstep`).
  2. Run a fast **9-tap or 13-tap edge-preserving bilateral filter** (spatial Gaussian × luminance-difference range weight `exp(-diff^2 / (2 * sigmaR^2))`) **only where `skinMask > 0.05`**.
  3. Inside the same single Metal pass, apply **skin-only de-yellowing & cool-fair luminance lift** (`skinMask`-weighted) so the background wall/clothing stays 100% color-accurate!

### Task 2 — Upgrade Lip Tint Mask from Ellipse to Exact Polygon / Teeth-Safe Mask
- **Hook**: `CameraBeautyProcessor.applyLandmarkMicroMakeup` (`[Antigravity Upgrade Hook #2]`).
- **Why**: An elliptical lip gradient can slightly tint the skin just outside the Cupid's bow or tint white teeth when smiling with an open mouth.
- **Upgrade Spec**:
  - Rasterize `face.outerLipPoints` (and subtract `face.innerLipPoints` when mouth aspect ratio `mouthHeight / mouthWidth > 0.35`, i.e., open-mouth smile) into a tiny `128×128` CoreGraphics alpha mask around `mouthCenter`, blur `2.5px`, and blend with `CISoftLightBlendMode` + subtle specular lip gloss highlight on the lower lip center!
  - Also add **subtle sclera brightening + pupil contrast** inside `leftEyeCenter` / `rightEyeCenter` in live preview if GPU budget allows (`< 0.5ms`).

### Task 3 — Extend `FaceSlimWarpKernelCache` with Optional Subtle Natural Eye Enlarge
- **Why**: `CameraBeautyRecipe.eyeEnlargeStrength` (`0.08`–`0.18`) is already wired in `CameraBeautyModels.swift`. Adding a tiny radial expansion term around `leftEyeCenter` / `rightEyeCenter` **inside the same single-pass `FaceSlimWarpKernelCache` Metal warp kernel** costs ~0ms extra and gives an immediate photogenic lift without a second warp pass.

### Task 4 — Ablation Study & On-Device Performance Profiling (iPhone 16 Pro Max)
Measure and log `[CameraPerf]` across front 1x and back 1x cameras under indoor warm light:

| Stage | Condition | Target GPU Submit (ms) | Target FPS |
|---|---|---|---|
| **A0 (Baseline)** | Beauty OFF, Preset OFF | **0.0 ms** (ISP hardware layer) | 60 fps |
| **A1** | `清透感` (78%) — Skin Bilateral + De-Yellow only | `< 3.5 ms` | 60 fps |
| **A2** | `清透感` (78%) + Micro-Makeup (Lip/Blush/Under-Eye) | `< 5.0 ms` | 60 fps |
| **A3** | `清透感` (78%) + Micro-Makeup + Single-Pass Slim/Eye Warp | `< 6.5 ms` | 60 fps |
| **A4 (Worst Case)** | `白皙` (80%) + Active Veyo Film Preset + HDR | `< 9.0 ms` | 60 fps |

### Task 5 — Visual QA Checklist on Real Face (Before Finalizing Coefficients)
Tune `CameraBeautyLook.recipe` values in `VeyoCameraModels.swift` while checking:
- [ ] **Indoor warm overhead light (Front 1x)**: Skin shifts cleanly out of yellow-olive into luminous porcelain without turning the grey/white wall blue or magenta.
- [ ] **Eye & hair sharpness**: Eyelashes, pupils, eyebrows, and flyaway hair remain crisp at 80% intensity.
- [ ] **Open-mouth smile**: Lip tint stays on the lips and does NOT stain teeth pink.
- [ ] **Side-profile / head tilt (`yaw` / `roll`)**: Jaw slimming attenuates smoothly and never bends doorframes/pegboards behind the head.
- [ ] **Captured HEIF parity**: Saved photo in Photos matches the live viewfinder look (orientation, mirror, color tone, and slimming strength).
- [ ] **Swift 6.0 Strict Concurrency**: Zero warnings/errors under `SWIFT_STRICT_CONCURRENCY: complete`; zero `MainActor` stalls.
