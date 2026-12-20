# Veyo Mobile 相机界面「画面流畅但全屏无法点击」真机调试交接文档（给 Antigravity）

- **仓库路径**: `/Users/weiweng/Desktop/veyo-mobile`
- **当前 `HEAD` Commit**: `ec45a1b`（`main` 分支）
- **引入回归的 Commit**: `289f4c3`（`perf(camera): add T0-T5 telemetry, dual-path hardware preview, and isolated HUD redraws`）
- **上一个按钮可正常点击的 Commit**: `addb07a`
- **目标真机**: `Wei's 16 Pro Max`（iOS 18+，arm64；**禁止跑 Simulator**，直接通过 Xcode 连接真机读取手机进程与调试器）
- **并发约束**: Swift 6.0 `SWIFT_STRICT_CONCURRENCY: complete`
- **工作流约定**: 留在 `main` 分支直接修复，完成后本地 `git commit`（不 push）。

---

## 1. 现象与时间线

1. `addb07a` 时，相机所有按钮均正常可点击，但冷启动偏慢。
2. `289f4c3` 引入了 T0–T5 埋点、双轨硬件预览（`AVCaptureVideoPreviewLayer` + 懒加载 `CameraMetalLayerView`）以及 `VeyoCameraView` 高频子视图拆分后：
   - **相机预览画面变得非常流畅**（60fps 级别）；
   - **但进入相机页面后，屏幕上几乎/完全没有任何按钮能点得动**（包括关闭按钮、快门、模式切换、底部栏等）。
3. `ec45a1b` 已尝试修复取景器 `UIView` 吞触摸的问题：
   - 给 `CameraDualPathViewfinderView` 加了 `isUserInteractionEnabled = false`、`clipsToBounds = true`、`override func hitTest(...) -> UIView? { nil }`；
   - 给 `VeyoCameraViewfinderView` 加了 `.allowsHitTesting(false)`，将手势移到独立的透明 `Color.clear` 层，并给取景器/HUD/底部栏分别设置了 `zIndex(0/10/20)`；
   - 将 `layoutSubviews()` 中的 `previewLayer.connection` 访问改为仅首次执行。
4. **真机实测 `ec45a1b` 后，问题依然存在（仍然什么都点不了）**。

> **关键线索**：`AVCaptureVideoPreviewLayer` 是由 ISP → `IOSurface` → WindowServer 直接硬件合成显示的，**完全不依赖 App 主线程 RunLoop**。因此即使 App 主线程完全死锁/卡死，或者 UIKit 窗口/过渡层卡住未释放，真机上的相机画面依然会保持丝滑流畅！

---

## 2. 第一步：直接挂载真机进程定位（不要盲改代码）

请在真机（`Wei's 16 Pro Max`）运行 App，点进相机确认「点不动」状态后，立即用 Xcode 调试器做以下 3 项检查（1 分钟内即可锁定根因）：

### 检查 1：暂停真机进程，抓取 Main Thread（Thread 1）调用栈
- 在相机界面点不动时，点击 Xcode 顶部 **Pause Program Execution**（或通过 LLDB `bt` / `thread backtrace all`）。
- **重点观察 Thread 1（Main Thread）**：
  - 如果 Thread 1 **停在 `mach_msg2_trap`（正常空闲）**：说明主线程没有死锁，问题出在 **视图层级 / `UIWindow` / `fullScreenCover` 过渡遮罩 / 手势冲突**（继续看检查 2）。
  - 如果 Thread 1 **卡在某个锁或函数里**（如 `AVCaptureSession` / `FigCaptureSession` 内部锁、`NSLock`、`DispatchQueue.sync`、SwiftUI `AttributeGraph` 无限布局死循环、`CATransaction`、`PHPhotoLibrary`、`CoreMotion` 等）：直接按调用栈修复主线程阻塞即可！

### 检查 2：Debug View Hierarchy（视图层级）+ UIWindow / Hit-Testing 审计
- 如果主线程是空闲的，在相机界面点击 Xcode **Debug View Hierarchy**，查看最顶层视图是谁：
  - 是否存在 `UITransitionView` / `_UIModalPresentationDimmingView` / `UIHostingView` 的 `isUserInteractionEnabled == false`（常见于 `fullScreenCover` 呈现动画期间主线程或 SwiftUI 状态异常导致转场未结束）？
  - 选中任意一个 HUD 按钮（如左上角 `xmark` 或底部 `普通/专业`），检查其父级链路的 `userInteractionEnabled`、`frame`、`bounds`、以及前方是否被某个透明全屏视图遮挡。
  - 在 LLDB 里打印 `po UIApplication.shared.connectedScenes` 下 keyWindow 的递归视图树（`recursiveDescription`）和手势识别器列表。

### 检查 3：查看 Console `[CameraPerf]` 日志与控制台警告
- 过滤 `[CameraPerf]`，确认 `T0`、`T1`、`T2`、`T3`、`T4`、`T5 SUMMARY` 是否全部正常打印，以及是否停在某一步没往下走。
- 同时检查控制台是否有以下 iOS 18 SwiftUI / AVFoundation 警告或异常：
  - `AttributeGraph: cycle detected` / `Modifying state during view update`（SwiftUI 渲染死循环会 100% 占满主线程让所有点击失效，但 `AVCaptureVideoPreviewLayer` 画面依然流畅！）
  - `Attempt to present ... while a presentation is in progress`
  - `AVCaptureSession` runtime error / lock warning

---

## 3. 重点怀疑方向（基于 `git diff addb07a..289f4c3`）

如果检查 1–3 指向代码层，重点排查以下 4 个 `289f4c3` 新增点：

1. **SwiftUI 无限重绘 / `AttributeGraph` 周期（极高嫌疑）**：
   - `289f4c3` 将 `VeyoCameraView` 拆分成了多个子视图并引入了 `onViewfinderMounted`、`hasLivePreviewFrame`、`isSessionStartInFlight`、`isDraggingEV`（从 `@State` 移到了 `@Observable` 的 `controller.isDraggingEV`）。
   - 检查是否有 `@Observable` 属性在 `body` 求值或 `layoutSubviews` → `onViewfinderMounted` → `updateUIView` 链路中被循环读写。
2. **`AVCaptureVideoPreviewLayer(session:)` 与 `sessionQueue` 竞态**：
   - `VeyoCameraController.init` 在主线程创建 `AVCaptureVideoPreviewLayer(session: sessionEngine.session)`，随后 `prewarmConfiguration` / `startFastPreview` 在 `sessionQueue` 上执行 `beginConfiguration()` / `commitConfiguration()` / `startRunning()`；同时 `applyCapabilities` 在主线程操作 `previewLayer.connection`。
   - 验证在真机上是否导致 `AVCaptureSession` 内部死锁或卡住主线程。
3. **`fullScreenCover` + `prepareForImmediatePresentation()` 时序冲突**：
   - 点击首页「相机」按钮时同时调用 `viewModel.cameraController.prepareForImmediatePresentation()`（触发 `@Observable` 状态修改：`isAuthorized` / `hasLivePreviewFrame` / `permissionDeniedMessage`）与 `isShowingCamera = true`。
   - 检查是否在 iOS 18 `fullScreenCover` 过渡动画期间触发了转场中断或手势禁用（`UIApplication.beginIgnoringInteractionEvents` 类似效果）。
4. **快速二分兜底**：
   - `git diff addb07a..289f4c3` 仅涉及 4 个文件（`VeyoCameraController.swift`、`VeyoCameraMetalView.swift`、`VeyoCameraView.swift`、`ProjectsHomeView.swift`）。如调试器信息不够直观，可直接对照 `addb07a` 分块回退验证，快速锁定精确触发行。

---

## 4. 验收标准

1. **所有交互 100% 恢复响应**：
   - 顶部 HUD：关闭 (`xmark`)、相册切换菜单、闪光灯、格式菜单（HEIF / ProRAW / LIVE）、HDR 开关、更多设置 (`ellipsis`)；
   - 取景器手势：点击对焦、对焦后上下滑调 EV、双指捏合变焦；
   - 下方 HUD：景深光圈 (`f`)、变焦焦段条 (`.5 / 1x / 2 / 5`)、快门拍照、实时预设抽屉（含切换预设与拖动强度条）、专业模式参数滑块；
   - 底部栏：左下角缩略图跳暗房、中间「普通 / 专业」切换、右下角翻转前后镜头。
2. **保持 `289f4c3` 的流畅度优势**：原片默认走 `AVCaptureVideoPreviewLayer` 硬件直出、快速秒开、无掉帧卡顿。
3. **反复进出相机稳定**：关闭相机后重新打开、切后台再切回均能正常出图且所有按钮可点击。
4. **Swift 6 严格并发零报错**，修复完成后在 `main` 本地 `git commit`（不 push），并在回复中写明真机调试定位到的确切根因。
