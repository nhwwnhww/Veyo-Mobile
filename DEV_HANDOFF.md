# Veyo Mobile 开发交接备忘（DEV_HANDOFF）

> **当前版本状态：`v1.2.0`（准备发布 GitHub Release）**

> **永久目标装置红线（强约束）**
> - **唯一目标装置**：真机 **`Wei's 16 Pro Max`**（UDID `00008140-000E418C3A98801C`，iOS 18+ `arm64`）。
> - **严禁**任何操作切换、建置或执行于 `iPhone 18 Pro` 模拟器或其他任何 Simulator。

## 1. 核心模块路径与关键文件
- `project.yml`：XcodeGen 工程定义（iOS 18.0+ / arm64 / `VeyoMobile` + `VeyoMobileDeviceTests`）。
- `Packages/VeyoMobileCore/Sources/VeyoMobileCore/`：纯 Swift 数据模型
  - `VeyoProject.swift`（纯索引零拷贝项目 + `photoGrade` 非破坏存储 + `isEdited`）、`MediaBinModels.swift`（含 `WorkspaceTab` 三栏、`ExportEditFilter`、`MediaTypeFilter` 与统一 `isEdited`）、`PhotoGradeSettings.swift`（含 `PhotoMaskLayer` + `PhotoMaskStroke` 精细/智能画笔 + `bloom`/`grain`/`isMonochrome` 氛围字段 + `isEdited` + `JPEG/HEIC/PNG` 导出格式）、`PhotoPreset.swift`（`PhotoPresetRecipe` + 6 套内置胶片预设 + `PhotoPresetStore`）、`PhotoColorToolsModels.swift`（`ToneCurveSettings`、`PhotoColorMixerSettings`、`PhotoPointColorSettings`）、`BasicGradeSettings.swift`、`ColorInputProfile.swift`（含 `C-Log3` / `C-Log2` / `Apple Log → Rec.709` / `关闭`、`MobileGradeConfiguration` / `VideoGradeSettings` 新增 `lookPresetID`、`lutIntensity` 与复用的 `toneCurve` / `colorMixer` / `pointColor` 向后兼容存储并纳入 `isEdited`）、`VideoLUTModels.swift`（5 套内置电影 Look `VideoBuiltInLook` + `ImportedVideoLUT` + `VideoLUTStore`）、`VideoClipMetadata.swift`（含 `appleLogProbable`）、`ExportPreset.swift`（含 `ExportConfiguration`、`ExportPresetKind` 快捷导出预设、`PhotoExportDimensionLimit`、`PhotoExportColorSpace`、`ExportVideoQuality` 与 `UserDefaults` 持久化）。
- `Packages/VeyoVideoEngine/Sources/`：核心视频引擎与 C ABI 占位层
  - `Core/ColorScience.swift`（含 `AppleLog` 传输曲线、Rec.2020 → Rec.709 色域矩阵与内置 Look 参考管线）、`Shaders/MobileGradingShaderSource.swift`（`Apple Log` 解码、硬件 `texture3d<float, access::sample>` + `constexpr sampler` 3D LUT 三线性插值、5 套黑位锚定电影 Look、256×1 `toneCurveTex` 查表 + `refineSaturation` 补偿、解析式 8 色 HSL 与点颜色 + 范围可视化遮罩）、`Render/MobileVideoMetalRenderer.swift`（零拷贝 Metal 管线 + 256×1 `.rgba32Float` 曲线纹理缓存 + 吸管当前帧抓图 + `enableSetNeedsDisplay = true` / `setNeedsDisplay()` 暂停态重绘与 3D LUT 绑定）、`LUT/CubeLUTParser.swift` & `LUT/MetalLUTTextureCache.swift`（纯 Swift `.cube` 3D LUT 解析与 `.type3D` `.rgba16Float` Metal 纹理缓存）。
  - `Decode/`：`AVFoundationFrameDecoder.swift`（含 Apple Log 自动检测）、`MediaBinScanner.swift`（照片+视频统一扫描）、`CRMContainerParser.swift` & `CRMProxyResolver.swift`。
  - `Export/MobileVideoExporter.swift`（Rec.709 MP4 导出，复用 `MobileVideoMetalRenderer` 完整 CST + 3D LUT + Basic + 曲线 + HSL + 点颜色管线，支持 H.264/HEVC、分辨率、目标码率、帧率限帧与音频直通/静音开关）与 `CCRMBridge/`（`.CRM` C ABI 占位）。
- `Packages/VeyoPhotoEngine/Sources/VeyoPhotoEngine/`：Phase 2 独立照片引擎（零 `CLibRaw` / `AppKit` 依赖）
  - `PhotoSupportedFormats.swift`、`PhotoColorLUTProcessor.swift`（预览 17³ / 导出 33³ Color Cube LUT、单调三次样条曲线、8 色 HSL、点颜色与直方图）、`PhotoMaskBrushProcessor.swift`（精细抠柔边圆笔刷 + 智能抠同源 sRGB 采样/边缘止步与 `CIGuidedFilter`）、`PhotoAutoEnhancer.swift`（基于亮度直方图的智能自动优化初版）、`PhotoEngine.swift`（复用统一 `applyColorPipeline` 管线处理全局与遮罩局部调色、Bloom/颗粒/单色氛围管线、Latest-Wins 预览渲染、预设小图渲染与全分辨率导出）。
- `Packages/VeyoPhotoCore/`：历史占位包。
- `App/VeyoMobileApp/`：`VeyoMobileApp.swift`（绑定 `VeyoAppDelegate`、注入全局 `VeyoTheme.accent` 并于冷启动叠加单次 `LaunchSplashView`）、`Info.plist`（启用横竖屏能力与 `LaunchBackground` `#181B1D` 无缝启动底色）、`State/`（`ProjectStore.swift` 含异步保存、`DarkroomViewModel.swift` 含 300ms 防抖、Latest-Wins 合并渲染与串行内存安全批量导出、`SecurityScopedMediaResource.swift`、`OrientationManager.swift`）与 `Views/`（`VeyoTheme.swift` 集中式 VEYO 微影专业深色设计系统色板、浅色预留与 `VeyoPrecisionSlider`、`LaunchSplashView` 冷启动加载页、`ProjectsHomeView`、`TopBarInfoView`、`MediaBinView`、`DarkroomRootView`、`PhotoDevelopView`、`PhotoColorToolsView`、`ExportSheetView` 含 `ExportHubView`、`PhotoExportSheetView`、`FullscreenPreviewView`、`MetalPreviewView`）。

## 2. 已完成功能与适配状态
- **Phase 1 & 2 已就绪**：**强制命名零拷贝项目** → **`Media Bin`**（全部/照片/影片、在線/離線、下拉刷新、1/2/4 列切换、长按多选批量评分与双选项删除）→ **`Develop`**（类 Apple 相簿 3 槽位 1:1 跟手水平切图 + 首尾橡皮筋阻尼 + 3 槽位相邻预览后台预载 `3 / 12`、右下角独立圆形对比原图按钮、自动横竖屏全屏预览、可收折抽屉 + 统一 120Hz `.spring(duration: 0.30, bounce: 0.06)` 与 `matchedGeometryEffect` 滑动高亮胶囊 + 视频 `LUT | 调色 | 评分` 三分页〔`C-Log3 / C-Log2 / Apple Log / 关闭` 一键技术还原 + 5 套内置电影 Look + 自定义 `.cube` 3D LUT 导入/长按删除 + `0%–100%` 强度滑杆〕+ 独立 `评分`）→ **`Export`**（`已修改 | 全部` + 完整多维筛选、类 Apple 相簿 `选择 / 取消 / 全选` 流程、底部快捷导出预设 `原图高画质 | 社交直出 | 快速分享 | 自定义` + 弹出式 `导出设置` Sheet〔JPEG/HEIC/PNG · 画质 · 尺寸限制 · P3/sRGB · 去 EXIF · 视频编码/分辨率/画质档位〕与串行 `autoreleasepool` 逐个批量导出至系统相册/分享）：视频 10-bit 实时 CST + 3D LUT 调色导出与 `.CRM` 代理；照片 RAW/HEIC/JPG 解码、60fps Latest-Wins 预览队列与 300ms 后台防抖存档、`基础 | 曲线 | 混色器（8色HSL + 放大镜点颜色）`、三分线裁切、**AI 智慧遮罩 + 矢量画笔（`+ 添加 / − 擦除`、`精细抠 / 智能抠`、`Undo` 与双指缩放涂抹）+ 遮罩局部完整 `基础 | 曲线 | 混色器` 调色**、**`预设` 分页（`原图` + `智能优化` + 6 套内置胶片/复古/黑柔/黑白预设 + 0%–100% 强度滑块 + 实时微缩预览 + 自定义预设保存/删除）**及全分辨率/限边 JPEG/HEIC/PNG 导出。
- **冷启动体验**：`LaunchBackground`（`#181B1D`）衔接纯 SwiftUI `LaunchSplashView`（`VeyoLogo` 雾面容器 + `VEYO / 微影` 字标 + Tiffany Blue 发光细进度条 0.85s 推满并平滑消散，与下层 `DarkroomRootView` 索引初始化并行）。
- **`.CRM` 当前状态**：ISOBMFF/Canon UUID 解析与伴随代理 MP4 已打通；未链接原生 `.CRM` SDK（`veyo_crm_backend_is_available() == false`）。
- **视频调色补齐 `基础 | 曲线 | 混色器（8 色 HSL + 点颜色）`（已纳入 `v1.1.0` 稳定版）**：`MobileGradeConfiguration` 直接复用 `ToneCurveSettings` / `PhotoColorMixerSettings` / `PhotoPointColorSettings`；`MobileVideoMetalRenderer` + `MobileGradingShaderSource` 在 `mobile_video_grade_kernel` 中零延迟集成 256×1 `.rgba32Float` 曲线纹理（`[[texture(4)]]`）、8 色 HSL 与点颜色 Uniform 数组（`624` 字节 16 字节对齐，含 fast-path flags 与可视化范围遮罩）；`GradingControlsDeckView` + `DarkroomRootView` 直接复用 `PhotoToneCurvePanelView`、`PhotoColorMixerPanelView` 与 `PointColorLoupeOverlay` 实现视频端完整二级调色与吸管取色。
- **视频导出升级「快捷预设 + 完整自定义参数」（已纳入 `v1.1.0` 稳定版）**：`ExportPreset.swift` 新增 `ExportVideoFrameRate`（`原帧率 / 30 fps / 24 fps`）、`videoIncludeAudio` 与 4K/1080p 分档码率计算及大小预估；`MobileVideoExporter.swift` 真实落地编码、等比分辨率、目标码率、限帧与静音跳过音轨；`ExportSheetView.swift` 与 `ExportSettingsSheetView` 统一提供 `原片高画质 | 社交直出 | 快速分享` 快捷预设、完整参数面板及实时预估输出大小。
- **全站 UI 视觉主题（VEYO 微影专业深色主题）**：已抽取统一 `VeyoTheme` 集中式设计系统（深空石墨 `#181B1D` 画布、雾面炭灰 `#24292D` 抽屉卡片、深邃板岩 `#32393F` 控制项与滑轨、Tiffany Blue `#0ABAB5` 主操作强调色、轻霧薄荷 `#D9F2F0` 激活胶囊、柔和云白 `#F8FAFA` / 雾面鋁灰 `#D8DFE2` / 理性岩灰 `#4E5D66` 文字层级，以及独立琥珀金评分星 `#F5B731`、琥珀黄离线提示、珊瑚红 `#E55353` 危险操作与洋红遮罩高亮），全面替换旧橙色与纯黑背景（仅全屏预览保留 `#000000`），并统一 `VeyoPrecisionSlider` 精密刻度滑桿与 `.monospacedDigit()` 数值排版（预留 `VeyoColorPalette.light` 浅色扩展结构）。

## 3. AI 协作与开发约束（强规则）
- **目标装置与模拟器红线**：唯一目标装置为真机 **`Wei's 16 Pro Max`**（iOS 18+ `arm64`）；**严禁**启动任何 Simulator，**严禁**自动执行真机安装或启动命令。
- **低 Token 自动验证闭环（`check.sh`）**：
  - 每次改完代码**必须**运行 `./scripts/check.sh`（默认以 `generic/platform=iOS` + `CODE_SIGNING_ALLOWED=NO` 纯编译校验，只输出最多 25 行去重 `error:`，绝不启动模拟器；若环境受限可退回 `./scripts/check.sh --parse-only`）。
  - **严禁**直接裸跑未过滤的 `xcodebuild` 打印全量日志。
  - 若 `check.sh` 报错，**最多自动修复 2 轮**；超过 2 轮仍未通过必须立即停下来汇报根因与卡点，由用户拍板，防止死循环烧 Token。
- **最小改动与可审阅交付**：
  - 每次迭代仅做最小范围、单模块的精准改动；通过 `check.sh` 后，输出 **3 行核心改动逻辑摘要**（方便用户理解并把关）以及 **1 行规范 `git commit` 建议**（`feat(scope): ...` / `fix(scope): ...` / `task(scope): ...`，便于后续查看历史与自动生成更新日志），再由用户自己在 Xcode 按 **`⌘R`** 真机体验。
- **0-Token 发版规范**：
  - 版本号更新、README 同步、打 tag 与推送统一由 `./scripts/release.sh <version> [--note "..."] [--push]` 完成，AI 不必手改多处版本字符串或生成跨窗口 push 指令。
- **产品方向护栏（防跑偏）**：
  - 保持 Project-First 零拷贝与轻量化定位，优先保证管线稳定、手感流畅与未来批量 AI 修图/剪辑接口的可扩展性，不盲目堆砌重型传统 UI。

## 4. Mac → Mobile 无限投喂同步工作流（Parity Loop）
- **看板与扫描脚本**：同步状态统一记录在根目录 `PARITY_BACKLOG.md`，增量扫描脚本为 `./scripts/sync_diff.sh`（对比 `../veyo`）。
- **每轮标准闭环**：
  1. **增量扫描**：执行 `./scripts/sync_diff.sh` 拉取 macOS 端自上次基准后的新增提交与协议模型变更预警。
  2. **手机端产品分诊**：AI 结合小屏单手触屏特征对新功能给出见解，归入四类处理之一：
     - `完整同步 + 触屏交互重构`（算法与参数严格对齐，交互改造成手机顺手形态）
     - `先同步数据模型，UI 待收纳`（手机能跑但小屏暂放不下，先在 `VeyoMobileCore` 补齐 JSON 字段防局域网同步丢参数，条目记入 `暂缓 / 小屏待收纳` 供后期塞入二级菜单/浮层）
     - `排队实现`（纳入 `Ready`）
     - `仅桌面端跳过`（键鼠/多窗格形态专属，归入 `Desktop-Only`）
  3. **单点拍板实现**：用户选定 1 项并确认交互后实施，完成后本地 `git commit` 并更新 `PARITY_BACKLOG.md`。
  4. **真机验收 → 滚动下一条**：用户 Xcode `⌘R` 实测并微调后，运行 `./scripts/sync_diff.sh --mark-synced` 更新基准，进入下一轮。


