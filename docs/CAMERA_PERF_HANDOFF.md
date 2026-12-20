# Veyo Mobile 内置相机性能优化交接文档（给 Antigravity）

- **仓库路径**: `/Users/weiweng/Desktop/veyo-mobile`
- **当前基线 Commit**: `addb07a`（`main` 分支）
- **目标真机**: `Wei's 16 Pro Max`（iOS 18+，arm64；**禁止跑 Simulator**，通过 Xcode MCP / 真机实测与打点验证）
- **并发约束**: Swift 6.0 `SWIFT_STRICT_CONCURRENCY: complete`
- **核心目标**: 解决打开内置相机响应时间长、预览/切换不够跟手的问题，达到接近 **iOS 原生相机** 的秒开速度、超低取景延迟与长期运行稳定性。

---

## 1. 相关文件清单（只需读这 5 个文件）

1. `App/VeyoMobileApp/Camera/VeyoCameraController.swift` — `CameraSessionEngine`（AVFoundation 会话/设备控制/拍照）与 `VeyoCameraController`（`@MainActor @Observable` 状态与生命周期）
2. `App/VeyoMobileApp/Camera/VeyoCameraMetalView.swift` — `CameraMetalPreviewState`（独立 `CIContext` + `CAMetalLayer` 后台直出渲染）与 `VeyoCameraMetalView`
3. `App/VeyoMobileApp/Camera/VeyoCameraView.swift` — 苹果原生风格全幅预览 UI + 悬浮水印 HUD
4. `App/VeyoMobileApp/State/DarkroomViewModel.swift` — 持有持久化懒加载 `cameraController` 与 `prewarmCameraIfAuthorized()`
5. `App/VeyoMobileApp/Views/ProjectsHomeView.swift` — 首页空闲 0.6s 预热相机图 + 点击「相机」按钮抢跑 `prepareForImmediatePresentation()`

---

## 2. 已做过但真机体感仍不理想的优化（避免重复劳动）

在 `6f08a10` 和 `addb07a` 中已完成：
- 去掉了 `MTKView` 和主线程中转，改用 `CAMetalLayer` + 后台队列直出 + `YUV420f`（`kCVPixelFormatType_420YpCbCr8BiPlanarFullRange`）。
- 拆分了 `CameraSessionEngine` 两阶段启动（Phase 1 只挂视频输入/输出 + 默认拍照输出，Phase 2 首帧后再挂 ProRAW/Live/Audio/Depth/水平仪/默认相册）。
- 增加了独立无缓存 `CIContext`（`cacheIntermediates: false`）与 2x `contentsScale` 限幅。
- 增加了首页空闲预配置（不调 `startRunning()`）和点击按钮抢跑 `startRunning()`。
- 修复了快速滑色温/切换功能时的硬件队列积压（Last-Write-Wins 合并）。

**问题现状**：用户在真机上反馈打开相机依然有明显加载耗时/不够流畅，需要 Antigravity 在本地用真机打点直接定位真正的时间黑洞并重构预览管线。

---

## 3. 第一步：先在真机加耗时打点（不要盲猜）

建议在 `ProjectsHomeView` 点击按钮到首帧上屏的整条链路上加 `CFAbsoluteTimeGetCurrent()` / `os_signpost` 日志，精准测量每段毫秒数：

- `T0`: 点击「相机」按钮（`prepareForImmediatePresentation()` 入口）
- `T1`: `configureSessionFastLocked` 开始 → `discoverDevice` 耗时 → `session.commitConfiguration()` 完成
- `T2`: `session.startRunning()` 开始 → 返回（重点怀疑项：三摄虚拟设备 `.builtInTripleCamera` + `AVCapturePhotoOutput` 的冷启动耗时）
- `T3`: 收到第一帧 `captureOutput(_:didOutput:)`
- `T4`: `VeyoCameraMetalView.makeUIView` / `layoutSubviews` 完成挂载 `CAMetalLayer`
- `T5`: 首帧 `cameraCIContext.startTask` + `commandBuffer.commit()` 完成（重点怀疑项：CoreImage 首次编译 YUV→P3→RGBA16F Metal pipeline 的卡顿）

---

## 4. 高概率根因与推荐优化方案（按优先级排序）

### 方案 A（最核心）：双轨取景器——原片模式直走 `AVCaptureVideoPreviewLayer` 硬件零拷贝
- **根因**：当前无论是否套用滤镜，每一帧预览都经过 `AVCaptureVideoDataOutput` → `CIImage(cvPixelBuffer:)` → `CIContext.startTask` → `CAMetalLayer`。
  1. 首次调用 `CIContext.startTask` 会触发 CoreImage Metal shader 编译（真机冷启动常耗时 200–500ms）。
  2. 原生相机使用的是 `AVCaptureVideoPreviewLayer`，直接由 ISP → `IOSurface` → WindowServer 硬件合成，**0ms Shader 编译、0 GPU 负载、最低端到端延迟**。
- **做法**：
  1. 底层始终挂载 `AVCaptureVideoPreviewLayer`（`videoGravity = .resizeAspectFill`，绑定同一个 `session`）。
  2. **原片模式（`selectedPresetID == nil` 或长按对比原片）**：直接显示 `AVCaptureVideoPreviewLayer`，**跳过 `CIContext` 渲染**（甚至在无预设时暂停向 `CAMetalLayer` 提交帧，只保留极低开销的帧引用用于打开预设抽屉时生成缩略图）。
  3. **开启实时预设时**：将 `VeyoCameraMetalView` 叠在 `AVCaptureVideoPreviewLayer` 上方（`opacity(hasActivePreset ? 1 : 0)`）实时渲染调色结果。
  4. 这样用户打开相机瞬间（默认原片模式）就能获得 **100% 苹果原生相机级别的秒开和零延迟**。

### 方案 B（进阶超低延迟）：实时预设改用「单 Pass Metal Shader + 32³ 3D LUT」替代逐帧 `CIContext`
- **根因**：`photoEngine.applyGrade` 是一整套暗房级 CoreImage 滤镜链（HSL / 曲线 / 色温 / 点颜色 / 暗角等），在 30/60fps 实时相机流上逐帧跑 `CIContext` 仍然比原生单 Pass Metal 重得多。
- **做法**：
  - 选中某个 `PhotoPreset` 时，在后台一次性把 `PhotoPresetRecipe` 烘焙成一张 `32×32×32` 的 3D LUT `MTLTexture`（耗时 < 10ms，结果按 `presetID` 缓存）。
  - 预览渲染直接用 `CVMetalTextureCacheCreateTextureFromImage` 把 `YUV420f` 的 Y/CbCr 平面零拷贝绑定为两个 `MTLTexture`，在一个极简 Metal Fragment Shader 里完成 **YUV→RGB + 3D LUT 三线性插值 + 强度混合**，单帧 GPU 耗时可压到 **< 0.3ms**，彻底告别 CoreImage 卡顿与发热。

### 方案 C：拆解 `VeyoCameraView` 的 SwiftUI 状态重绘风暴
- **根因**：当前 `VeyoCameraView` 在主 `body` 的 `fullBleedViewfinder` 里直接读取了高频变化状态：
  - `controller.rollDegrees`（陀螺仪 20Hz 更新）
  - `controller.telemetry`（专业模式 4Hz 更新）
  - `controller.focusPointNormalized` / `controller.statusMessage` / `controller.shutterFlashOpacity`
  - 每次更新都会让 SwiftUI 重新求值整个 `fullBleedViewfinder` 和 `VeyoCameraMetalView.updateUIView`。
- **做法**：
  - 把 `HorizonLevelOverlayView`、`ProTelemetryBadgeView`、`FocusReticleOverlayView`、`ShutterFlashOverlayView` 拆成独立子 View（或独立的细粒度 `@Observable` 子模型），让高频更新严格局部化，绝不触发外层取景器与 `UIViewRepresentable` 重绘。

### 方案 D：检查 `AVCaptureSession` 冷启动与 `fullScreenCover` 阻塞
- **排查点 1（`fullScreenCover` 呈现时机）**：
  - 在 `ProjectsHomeView` 中，点击按钮时同时调用 `prepareForImmediatePresentation()` 和 `isShowingCamera = true`。如果 `session.startRunning()` 正在 `sessionQueue` 跑，而此时 `VeyoCameraView.task` 又紧接着跑 `start()`，检查是否触发了重复的 `configure` 或 `reconfigureOutputOptions()`（尤其是用户上次保存的 `captureFormat` 为 `.raw` 或 `.live` 时）。
- **排查点 2（`AVCapturePhotoOutput` 延迟挂载 vs 预挂载）**：
  - 真机实测对比：`prewarm` 时提前加入 `photoOutput`（且 `maxPhotoQualityPrioritization = .balanced`） vs 仅加 `videoOutput` 并在首帧后再加 `photoOutput`，看哪种 `T2 (startRunning)` 最快且无闪屏。
  - 注意：`AVCaptureSession` 的 `prewarm` 只有在权限已授且不在后台时执行；检查 `ProjectsHomeView` 的 `.task` 0.6s 预热是否真的在用户点击之前完成了（打日志确认 `isConfigured == true`）。
- **排查点 3（`VeyoCameraView` 首帧前不要做同步重活）**：
  - 确认 `VeyoCameraController.init`、`ProjectsHomeView` 按钮点击、`VeyoCameraView.body` 中没有任何同步磁盘 I/O（如 `ProjectStore.loadProjects()`）或主线程锁等待。

---

## 5. 验收标准

1. **冷启动打开相机（首次点开）**：从点击「相机」到实时画面可见 **< 350ms**（理想情况下伴随弹窗动画同步出图，无黑屏等待感）。
2. **热启动反复开关相机**：**< 150ms** 秒出画面，关闭后系统右上角绿点立即熄灭。
3. **取景流畅度 & 交互响应**：原片取景与苹果原生相机延迟体感一致；快速切焦段（`.5 / 1x / 2 / 5`）、切前后镜头、切普通/专业、滑色温/曝光、开关预设抽屉全程无卡顿掉帧。
4. **稳定性**：切后台/锁屏/来电打断后切回自动恢复预览，不黑屏、不崩溃、内存稳定不持续上涨。
5. **工程规范**：保持 Swift 6 严格并发零报错；完成后本地 `git commit`（不 push）。
