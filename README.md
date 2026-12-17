<div align="center">
  <img src="App/VeyoMobileApp/Assets.xcassets/VeyoLogo.imageset/VeyoLogo.png" width="96" alt="Veyo Mobile Logo" />
  <h1>Veyo Mobile（微影移动版）</h1>
  <p>基于 macOS 原生端 <a href="https://github.com/nhwwnhww/Veyo">nhwwnhww/Veyo</a> 色彩科学与金属管线精简移植的 iOS 原生视频调色、RAW 摄影暗房与 AI 局部遮罩伴随应用</p>
  <p>
    <img src="https://img.shields.io/badge/version-v1.1.0-0ABAB5.svg" alt="v1.1.0" />
    <img src="https://img.shields.io/badge/platform-iOS%2018%2B%20%C2%B7%20iPhone%2016%20Pro%20Max-blue.svg" alt="iOS 18+ · iPhone 16 Pro Max" />
    <img src="https://img.shields.io/badge/Swift-6.0%20%C2%B7%20Metal%20%C2%B7%20Vision-lightgrey.svg" alt="Swift 6.0 · Metal · Vision" />
  </p>
</div>

---

## v1.1.0 核心特性

- **全新 VEYO 微影视觉系统（`VeyoTheme`）与冷启动体验**
  - 中性低反光专业暗房配色：深空石墨 `#181B1D`、雾面炭灰 `#24292D`、深邃板岩 `#32393F`、Tiffany Blue `#0ABAB5` 与轻雾薄荷 `#D9F2F0`，配合等宽参数数字与精密刻度滑轨。
  - 零闪屏启动载入页（`Ve` 官方 Logo + `V E Y O / 微 影` + 发光 Tiffany Blue 细进度条）与全局 120Hz ProMotion 弹簧切换动效、平滑高亮胶囊滑动。

- **Project-First 纯索引零拷贝工作流与 Media Bin**
  - 强制命名新建项目，轻量 JSON 索引持久化（不复制 GB 级原始素材进 App 沙盒）。
  - 支持 USB-C 读卡器文件夹／单文件原地直读（`Security-Scoped Bookmark`）与系统相册零拷贝关联（`PHAsset.localIdentifier`），支持断线检测、一键目录 Relink 与下拉刷新重连读卡器。
  - 支持 `[ 全部 | 照片 | 影片 ]`、`[ 全部 | 在线 | 离线 ]` 与 0–5 星级筛选，`1 / 2 / 4 列` 网格切换，长按多选批量评分及双模式批量删除（仅移出项目／同时删除原档）。

- **10-bit 影片调色与专业 LUT 工作流**
  - 针对 **iPhone 16 Pro Max（A18 Pro）** 优化的 VideoToolbox + `CVMetalTextureCache` 零拷贝管线，硬件直解佳能 EOS R6 V **4K 超采 10-bit 4:2:2 HEVC（C-Log 2 / C-Log 3）**、**Apple Log** 与常规 `.mp4` / `.mov`。
  - 底部模式栏升级为 **`LUT | 调色 | 评分`**：独立管理 Input CST（`Apple Log → Rec.709`、`C-Log3 → Rec.709`、`C-Log2 → Rec.709`、`关闭`）、自定义 `.cube` 3D LUT 导入、5 套内置电影 Look 与强度滑块。
  - 视频 `调色` 对齐照片级纯 Metal GPU 管线，完整支持 **`基础 | 曲线 | 混色器（8 色 HSL + 放大镜点颜色）`**。
  - 内建纯 Swift `.CRM`（Canon Cinema RAW Light）ISOBMFF / Canon UUID 容器元数据解析与伴随代理 MP4 加载适配层。

- **照片 RAW 专业修图、AI 智慧遮罩与胶片预设**
  - 原生 GPU `CIRAWFilter` 解码 `.CR3` / `.CR2` / `.DNG` / `.ARW` / `.NEF` / `.RAF` 与 `HEIC` / `JPEG` / `PNG` / `TIFF`。
  - **调色三合一（`基础 | 曲线 | 混色器`）**：支持 4 通道点曲线（`RGB/红/绿/蓝`、预设、双击删点、优化饱和度）、8 色 HSL 混色器，以及带放大镜准星吸管与「可视化范围」的点颜色（Point Color）。
  - **AI 遮罩 + 手动双模式画笔（`遮罩`）**：支持 Apple `Vision` + `CIGuidedFilter` 主体/人物/背景/天空分割，以及手动「`+ 添加 / − 擦除`」与「`精细抠 / 智能抠`（Auto Mask 边缘吸附）」双模式画笔；每个遮罩均支持完整局部 `基础 | 曲线 | 混色器` 调色。
  - **RAW 胶片预设系统（`预设`）**：内置高光保护型「智能优化」、6 套黑位扎实预设（`日系空气`、`富士经典 NC`、`柯达人像 Portra`、`怀旧琥珀 NN`、`黑柔朦胧` 局部高光 Bloom、`胶片黑白`）、0%–100% 强度滑块与保存自定义预设。
  - 后台 Latest-Wins 渲染队列与防抖后台存档，提供 60fps 流畅交互。

- **全新三段式 `Export` 栏目与单手暗房交互**
  - 顶部升级为 **`Media Bin | Develop | Export`**：`Export` 栏目保留完整筛选与排序，支持类 Apple 相册 `选择 → 取消 + 全选 → 导出所选` 批量出片（串行 `autoreleasepool` 队列防 OOM）。
  - 照片与视频均支持快捷场景预设（`原图/原片高画质`、`社交直出`、`快速分享`、`自定义`）与弹出式导出设置：照片支持 JPEG/HEIC/PNG、画质、长边分辨率、P3/sRGB 与 EXIF 开关；视频支持 H.264/HEVC、原分辨率/4K/1080p、码率档位、帧率、音轨开关与实时预估文件大小。
  - 升级类 Apple 相册跟手 3-Slot 左右滑动切图（16pt 黑边、首尾橡皮筋、相邻预载）、右下角独立圆形对比／全屏按钮，以及可上拉展开／下拉收起的底部工具抽屉。

---

## 更新日志 (Changelog)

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

- `Packages/VeyoMobileCore`：纯 Swift 数据模型（项目索引、`MediaBinModels`、视频与照片调色/裁切/遮罩模型、导出预设）。
- `Packages/VeyoVideoEngine`：色彩科学（`ColorScience`）、Metal Shader、零拷贝渲染管线、双轨解码器、`.CRM` 解析器与硬件 MP4 导出器。
- `Packages/VeyoPhotoEngine`：零第三方依赖的原生照片引擎（`CIRAWFilter`、`ImageIO`、`Vision` + `CIGuidedFilter` 遮罩生成与全分辨率 EXIF 保留导出）。
- `App/VeyoMobileApp`：iOS 18+ SwiftUI 暗房应用、动态方向管理与权限配置。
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
