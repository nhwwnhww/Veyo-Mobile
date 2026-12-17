<div align="center">
  <img src="App/VeyoMobileApp/Assets.xcassets/VeyoLogo.imageset/VeyoLogo.png" width="96" alt="Veyo Mobile Logo" />
  <h1>Veyo Mobile（微影移动版）</h1>
  <p>基于 macOS 原生端 <a href="https://github.com/nhwwnhww/Veyo">nhwwnhww/Veyo</a> 色彩科学与金属管线精简移植的 iOS 原生视频调色、多片段时间线剪辑、RAW 摄影暗房与 AI 局部遮罩伴随应用</p>
  <p>
    <img src="https://img.shields.io/badge/version-v1.2.0-0ABAB5.svg" alt="v1.2.0" />
    <img src="https://img.shields.io/badge/platform-iOS%2018%2B%20%C2%B7%20iPhone%2016%20Pro%20Max-blue.svg" alt="iOS 18+ · iPhone 16 Pro Max" />
    <img src="https://img.shields.io/badge/Swift-6.0%20%C2%B7%20Metal%20%C2%B7%20Vision-lightgrey.svg" alt="Swift 6.0 · Metal · Vision" />
  </p>
</div>

---

## v1.2.0 核心特性

- **双工作流主页与动态界面架构（照片暗房 vs 视频工作流）**
  - 主页支持 **`全部 | 照片暗房 | 视频工作流`** 模式筛选、双卡片式新建项目向导、整卡点击进入、模式徽章标识，以及 `···` 菜单一键无损切换工作流模式（向后兼容旧版 `.veyoproj.json` 自动识别归类）。
  - **照片暗房模式**：顶部精简为 **`Media Bin | Develop | Export`**，聚焦纯粹的 RAW 摄影修图、AI 局部遮罩与批量出图。
  - **视频工作流模式**：顶部开启完整 **`Media Bin | Develop | Workspace | Export`** 四段式管线，打通单片段调色裁剪、多片段混剪合成与成品监看交付。

- **竖屏多片段时间线工作区（`Workspace`）**
  - 上下分屏专业竖屏剪辑布局：上方为实时 Metal 调色渲染的成品预览监看器，下方为基于原生 120Hz ProMotion 惯性 `ScrollView` 与防积压最新帧（Latest-Wins）队列的丝滑时间轴。
  - **视频 + 静态照片混合时间线**：支持从项目素材库自由加入已调色或未调色的视频与照片；静态图片自动以静态画面参与时间线渲染与成片导出，并支持自定义显示时长（`0.5s – 30s`）。
  - 完整非破坏性剪辑工具链：片段头尾修剪、分割、复制、排序移位、变速、音量调节、转场设置、一键直达调色面板，以及 30 步撤销／重做（Undo / Redo）。

- **视频工作流专属成品交付页（Final Deliver `Export`）**
  - 视频工作流的 `Export` 栏目升级为专属成品交付界面：顶部提供带时间轴拖拽播放的 Final 成片预览监看器，导出前所见即所得。
  - 提供 **`原片高质` / `社交直出` / `轻量分享` / `自定义`** 快捷预设，支持自定义分辨率（原分辨率 / 4K / 1080p）、帧率、编码格式（HEVC / H.264）、画质档位、AAC 音轨开关、自定义 `.mp4` 文件名与实时预估文件体积。
  - 底部三态悬浮交付栏支持启动导出、实时进度与取消，以及完成后一键保存到系统相册、系统分享或重新导出；底层由 `MobileVideoExporter.exportTimeline` 驱动，支持视频与静态图片混合硬件编码。

- **10-bit 影片调色、单片段裁剪与专业三模块基础调色**
  - 针对 **iPhone 16 Pro Max（A18 Pro）** 优化的 VideoToolbox + `CVMetalTextureCache` 零拷贝管线，硬件直解佳能 EOS R6 V **4K 超采 10-bit 4:2:2 HEVC（C-Log 2 / C-Log 3）**、**Apple Log** 与常规 `.mp4` / `.mov`。
  - 视频 `Develop` 底部模式栏集成 **`LUT | 调色 | 剪辑 | 评分`**：支持 Input CST（`Apple Log → Rec.709`、`C-Log3 → Rec.709`、`C-Log2 → Rec.709`、`关闭`）、自定义 `.cube` 3D LUT 导入、5 套内置电影 Look，以及类 Apple 相册风格的单片段非破坏性头尾裁剪（`VideoTrimRange`）。
  - 照片与视频 **`基础`** 调色面板统一升级为 **3 模块 13 项专业参数**：**`白平衡`**（色温 / 色调）、**`色调`**（曝光 / 对比度 / 高光 / 阴影 / 白色色阶 / 黑色色阶）与 **`偏好`**（纹理 / 清晰度 / 去朦胧 / 自然饱和度 / 饱和度），并与 **`曲线`**（4 通道点曲线）、**`混色器`**（8 色 HSL + 放大镜点颜色）完整对齐。
  - 内建纯 Swift `.CRM`（Canon Cinema RAW Light）ISOBMFF / Canon UUID 容器元数据解析与伴随代理 MP4 加载适配层。

- **照片 RAW 专业修图、AI 框选／画笔遮罩与胶片预设**
  - 原生 GPU `CIRAWFilter` 解码 `.CR3` / `.CR2` / `.DNG` / `.ARW` / `.NEF` / `.RAF` 与 `HEIC` / `JPEG` / `PNG` / `TIFF`。
  - **AI 遮罩 + 智慧框选 + 手动双模式画笔（`遮罩`）**：支持 Apple `Vision` + `CIGuidedFilter` 主体／人物／背景／天空分割、新增轮廓感知「**框选**」智能选区与边缘清理，以及手动「`+ 添加 / − 擦除`」与「`精细抠 / 智能抠`（Auto Mask 边缘吸附）」双模式画笔；每个遮罩均支持完整局部 `基础 | 曲线 | 混色器` 调色。
  - **RAW 胶片预设系统（`预设`）**：内置高光保护型「智能优化」、6 套黑位扎实预设（`日系空气`、`富士经典 NC`、`柯达人像 Portra`、`怀旧琥珀 NN`、`黑柔朦胧` 局部高光 Bloom、`胶片黑白`）、0%–100% 强度滑块与保存自定义预设。
  - 后台 Latest-Wins 渲染队列与防抖后台存档，提供 60fps 流畅交互；照片暗房 `Export` 栏目继续保留类 Apple 相册批量选择与串行防 OOM 批量出图。

- **Project-First 纯索引零拷贝工作流与 VEYO 微影视觉系统**
  - 轻量 JSON 索引持久化（不复制 GB 级原始素材进 App 沙盒），支持 USB-C 读卡器文件夹／单文件原地直读（`Security-Scoped Bookmark`）与系统相册零拷贝关联（`PHAsset.localIdentifier`），支持断线检测、一键目录 Relink 与下拉刷新重连读卡器。
  - `VeyoTheme` 中性低反光专业暗房配色（深空石墨 `#181B1D`、雾面炭灰 `#24292D`、Tiffany Blue `#0ABAB5`）、零闪屏启动载入页、类 Apple 相册跟手 3-Slot 切图、右下角独立对比／全屏按钮与可上拉／下拉工具抽屉。

---

## 更新日志 (Changelog)

### v1.2.0
- **双工作流主页**：新增 **`照片暗房`** 与 **`视频工作流`** 双模式体系，主页加入模式筛选栏、双卡片式新建项目弹窗、模式徽章、整卡点击交互与 `···` 一键切换工作流，顶部导航栏按项目类型动态切换（照片 3 栏 / 视频 4 栏），并向后兼容旧项目索引。
- **竖屏多片段时间线（`Workspace`）**：全新上线多片段合成工作区，采用原生 120Hz ProMotion 惯性 `ScrollView` 与防积压 Metal 拖拽渲染队列；支持**视频与静态照片混剪**（已调色或原素材均可添加，照片支持 `0.5s – 30s` 自定义时长），涵盖片段裁切、分割、复制、排序、变速、音量、转场与 30 步 Undo/Redo。
- **视频工作流成品交付页（Final Deliver `Export`）**：为视频工作流打造独立成片导出页面，内置可拖拽预览的 Final 成片监看器、4 套交付预设（`原片高质` / `社交直出` / `轻量分享` / `自定义`）、分辨率／帧率／编码／画质／AAC 音轨／自定义文件名与实时预估体积，以及三态悬浮交付栏与混合视频+照片硬件 MP4 导出管线（`MobileVideoExporter.exportTimeline`）。
- **专业三模块基础调色对齐**：照片与视频 `基础` 面板统一升级为 **`白平衡 | 色调 | 偏好`** 3 模块共 13 项专业参数，Metal Shader 与 CoreImage 渲染结果全面对齐。
- **单片段视频裁剪与智能框选遮罩**：视频 `Develop` 新增类 Apple 相册风格非破坏性单片段头尾裁剪（`剪辑` 标签）；照片 `遮罩` 新增「**框选**」轮廓感知智能选区与边缘清理算法。

### v1.1.0
- **视觉与动效**：推出 `VeyoTheme` 中性低反光专业暗房视觉系统、冷启动 `LaunchSplashView` 与 120Hz ProMotion 弹簧及胶囊滑动动效。
- **照片专业进阶**：新增 `基础 | 曲线 | 混色器` 三合一调色（4 通道点曲线、8 色 HSL、放大镜吸管点颜色）、手动双模式遮罩画笔（精细抠／智能抠 + 局部全套调色）、RAW 胶片预设系统（智能优化 + 6 套预设 + 自定义预设）与 Latest-Wins 60fps 性能优化。
- **视频专业对齐**：重构 `LUT | 调色 | 评分` 模式栏，新增 `Apple Log → Rec.709`、`.cube` 3D LUT 导入、5 套内置电影 Look 与纯 Metal `基础 | 曲线 | 混色器` 管线，修复首次加载首帧黑屏、切 LUT 晃动与暂停态重绘问题。
- **批量导出升级**：新增顶部 `Export` 栏目、类 Apple 相册批量选择、串行防 OOM 队列，以及照片／视频快捷预设与弹出式专业导出参数面板。
- **交互效率打磨**：升级 3-Slot 跟手切图与右下角独立对比／全屏按钮、工具抽屉上拉／下拉手势、`Media Bin` `1 / 2 / 4 列` 切换与下拉刷新重连读卡器。

### v1.0.0
- 首个公开版本：确立 Project-First 纯索引零拷贝工作流、`Media Bin` 基础选片、10-bit 视频 C-Log 还原与硬件导出、照片 RAW 基础调色及 AI 智慧遮罩初版。

---

## 仓库模块结构

- `Packages/VeyoMobileCore`：纯 Swift 数据模型（项目索引、`ProjectWorkflowMode`、`MediaBinModels`、`WorkspaceTimelineSequence`、视频与照片 13 项基础调色/曲线/混色器/裁剪/遮罩模型、导出配置与预设）。
- `Packages/VeyoVideoEngine`：色彩科学（`ColorScience`）、Metal Shader、零拷贝渲染管线、双轨解码器、`.CRM` 解析器与硬件 MP4 导出器（含单片段与多片段视频+照片混合时间线导出 `MobileVideoExporter.exportTimeline`）。
- `Packages/VeyoPhotoEngine`：零第三方依赖的原生照片引擎（`CIRAWFilter`、`ImageIO`、`Vision` + `CIGuidedFilter` 遮罩生成、框选轮廓清理与全分辨率 EXIF 保留导出）。
- `App/VeyoMobileApp`：iOS 18+ SwiftUI 暗房与视频工作流应用（双模式主页、`Media Bin`、`Develop`、`Workspace` 时间线与双模式 `Export` 交付界面）、动态方向管理与权限配置。
- `DEV_HANDOFF.md`：核心模块与后续迭代交接备忘。

---

## 快速开始（本机建置与真机部署）

> 最低环境：macOS + Xcode 16+、iPhone 16 Pro Max（iOS 18.0+）。

1. **安装 XcodeGen（如未安装）**
   ```bash
   brew install xcodegen
   ```

2. **生成 Xcode 工程**
   ```bash
   xcodegen generate
   ```

3. **配置个人 Signing Team 与 Bundle ID**
   - 打开 `VeyoMobile.xcodeproj`（或提前修改 [project.yml](project.yml)）：
   - 在 Target `VeyoMobile` → **Signing & Capabilities** 中选择你自己的 Apple Developer **Team**。
   - 如有需要，将 `PRODUCT_BUNDLE_IDENTIFIER`（当前为 `com.weiweng.veyomobile`）修改为你自己的唯一标识符。

4. **真机部署**
   - 通过 USB-C 数据线连接 **iPhone 16 Pro Max**，在 Xcode 顶部设备栏选择真机后按 **`⌘R`** 编译安装即可使用。
