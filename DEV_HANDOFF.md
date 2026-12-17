# Veyo Mobile 开发交接备忘（DEV_HANDOFF）

## 1. 核心模块路径与关键文件
- `project.yml`：XcodeGen 工程定义（iOS 18.0+ / arm64 / `VeyoMobile` + `VeyoMobileDeviceTests`）。
- `Packages/VeyoMobileCore/Sources/VeyoMobileCore/`：纯 Swift 数据模型
  - `VeyoProject.swift`（纯索引零拷贝项目 + `photoGrade` 非破坏存储）、`MediaBinModels.swift`（含 `MediaTypeFilter`）、`PhotoGradeSettings.swift`（含 `PhotoMaskKind` / `PhotoMaskLayer` 局部遮罩参数）、`BasicGradeSettings.swift`、`ColorInputProfile.swift`、`VideoClipMetadata.swift`、`ExportPreset.swift`。
- `Packages/VeyoVideoEngine/Sources/`：核心视频引擎与 C ABI 占位层
  - `ColorScience.swift`、`MobileGradingShaderSource.swift`、`MobileVideoMetalRenderer.swift`（零拷贝 Metal 管线）。
  - `Decode/`：`AVFoundationFrameDecoder.swift`、`MediaBinScanner.swift`（照片+视频统一扫描）、`CRMContainerParser.swift` & `CRMProxyResolver.swift`。
  - `Export/MobileVideoExporter.swift`（Rec.709 MP4 导出）与 `CCRMBridge/`（`.CRM` C ABI 占位）。
- `Packages/VeyoPhotoEngine/Sources/VeyoPhotoEngine/`：Phase 2 独立照片引擎（零 `CLibRaw` / `AppKit` 依赖）
  - `PhotoSupportedFormats.swift`、`PhotoEngine.swift`（共用 `MTLDevice` + `CIContext`，`CIRAWFilter` + `CGImageSource` 内嵌预览降级、~2048px 代理缓存、Basic 调色、旋转裁切及 EXIF 保留 JPEG/HEIC 全分辨率导出）。
- `Packages/VeyoPhotoCore/`：历史占位包。
- `App/VeyoMobileApp/`：`VeyoMobileApp.swift`（绑定 `VeyoAppDelegate`）、`Info.plist`（启用横竖屏能力）、`State/`（`ProjectStore.swift`、`DarkroomViewModel.swift`、`SecurityScopedMediaResource.swift`、`OrientationManager.swift`）与 `Views/`（`ProjectsHomeView`、`TopBarInfoView`、`MediaBinView`、`DarkroomRootView`、`PhotoDevelopView`、`PhotoExportSheetView`、`FullscreenPreviewView`、`MetalPreviewView`）。

## 2. 已完成功能与适配状态
- **Phase 1 & 2 已就绪**：**强制命名零拷贝项目**（`文件夹 / 照片与影片 (USB-C 原地直读)` 与 `系统相册 (零拷贝关联)`）→ **`Media Bin`**（`[ 全部 | 照片 | 影片 ]`、在線/離線筛选、下拉刷新重连 `.refreshable`、`1列/2列/4列` 密度切换、长按多选批量评分与双选项删除、星级/日期排序、断线重连/Relink）→ **`Develop`**（画布左右滑切换与序号 `3 / 12`、自动横竖屏全屏预览 `FullscreenPreviewView`、可上拉展开/下拉收起的底部抽屉 + 独立 `评分` 五星面板）：视频 10-bit 实时播放/调色/Rec.709 MP4 导出，照片 RAW/`HEIC`/`JPG` 解码/Basic 6 项修图/三分线交互裁切/全分辨率 JPEG & HEIC 导出，以及 **AI 智慧遮罩局部调色（`遮罩` 模式）**（Vision `VNGenerateForegroundInstanceMaskRequest` 主体/背景、`VNGeneratePersonSegmentationRequest` 人物、CoreImage 天空检测 + 可选 CoreML `skySegmentationModel` 挂载、`CIGuidedFilter` 边缘羽化、受限 `NSCache` 按需重算与 `CIBlendWithMask` 预览/导出合成）。
- **`.CRM` 当前状态**：ISOBMFF/Canon UUID 解析与伴随代理 MP4 已打通；未链接原生 `.CRM` SDK（`veyo_crm_backend_is_available() == false`）。

## 3. 后续开发约束（强规则）
- **禁止**自动运行任何 `xcodebuild`、Simulator 或真机安装/启动命令。
- 每次迭代**仅做最小范围代码修改**，由用户自行用 Xcode **`⌘R`** 在 **Wei's 16 Pro Max** 验证。
