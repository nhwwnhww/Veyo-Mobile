<div align="center">
  <img src="App/VeyoMobileApp/Assets.xcassets/VeyoLogo.imageset/VeyoLogo.png" width="96" alt="Veyo Mobile Logo" />
  <h1>Veyo Mobile（微影移动版）</h1>
  <p>基于 macOS 原生端 <a href="https://github.com/nhwwnhww/Veyo">nhwwnhww/Veyo</a> 色彩科学与金属管线精简移植的 iOS 原生视频调色、RAW 摄影暗房与 AI 局部遮罩伴随应用</p>
  <p>
    <img src="https://img.shields.io/badge/version-v1.0.0-orange.svg" alt="v1.0.0" />
    <img src="https://img.shields.io/badge/platform-iOS%2018%2B%20%C2%B7%20iPhone%2016%20Pro%20Max-blue.svg" alt="iOS 18+ · iPhone 16 Pro Max" />
    <img src="https://img.shields.io/badge/Swift-6.0%20%C2%B7%20Metal%20%C2%B7%20Vision-lightgrey.svg" alt="Swift 6.0 · Metal · Vision" />
  </p>
</div>

---

## v1.0.0 核心特性

- **Project-First 纯索引零拷贝工作流**
  - 强制命名新建项目，轻量 JSON 索引持久化（不复制 GB 级原始素材进 App 沙盒）。
  - 支持 USB-C 读卡器文件夹／单文件原地直读（`Security-Scoped Bookmark`）与系统相册零拷贝关联（`PHAsset.localIdentifier`）。
  - 支持外接存储断线自动检测、恢复重连、一键目录 Relink 与 `Media Bin` 下拉刷新重验（Pull-to-Refresh）。

- **Media Bin 专业选片管理**
  - 支持 `[ 全部 | 照片 | 影片 ]` 媒体类型筛选与 `[ 全部 | 在线 | 离线 ]` 状态筛选。
  - 支持 `1列 / 2列 / 4列` 密度视图切换（偏好自动记忆）、日期／导入时间排序与 0–5 星级评分筛选。
  - 支持长按多选批量评分（1–5 星 / 清除）及双模式批量删除（「仅从项目移除（保留原档）」/「同时删除原始档案」）。

- **10-bit 影片调色与导出**
  - 针对 **iPhone 16 Pro Max（A18 Pro）** 优化的 VideoToolbox + `CVMetalTextureCache` 零拷贝管线，硬件直解佳能 EOS R6 V **4K 超采 10-bit 4:2:2 HEVC（C-Log 2 / C-Log 3）** 与常规 `.mp4` / `.mov`。
  - 一键色彩空间还原（`C-Log3 → Rec.709`、`C-Log2 → Rec.709`、`关闭`）、7 项基础调色参数与 60fps 实时预览。
  - 防 OOM 硬件导出引擎（`autoreleasepool` + `CVPixelBufferPool` 复用），输出标准 Rec.709 HEVC / H.264 MP4 与原音轨直通，支持一键存相册或系统分享。
  - 内建纯 Swift `.CRM`（Canon Cinema RAW Light）ISOBMFF / Canon UUID 容器元数据解析与伴随代理 MP4 加载适配层（预留 C ABI 原生解码扩展位）。

- **照片 RAW 修图与 AI 智慧遮罩**
  - 原生 GPU `CIRAWFilter` 解码 `.CR3` / `.CR2` / `.DNG` / `.ARW` / `.NEF` / `.RAF` 与 `HEIC` / `JPEG` / `PNG` / `TIFF`（新机身不支持时自动降级展示内嵌预览，防止黑屏或闪退）。
  - 6 项非破坏基础调色（曝光、对比度、高光、阴影、色温、饱和度）与三分线交互裁切（`自由 / 原图 / 1:1 / 4:5 / 3:2 / 16:9 / 9:16` + 90° 旋转）。
  - **Apple `Vision` + `CIGuidedFilter` AI 智慧遮罩**：支持**主体 / 人物 / 背景 / 天空**自动分割、边缘羽化、红色框选叠加预览、反选/开关及独立局部 6 项调色，实时同步作用于预览与全分辨率 JPEG / HEIC（保留 EXIF）导出。

- **流畅单手暗房体验**
  - 可上拉展开／下拉收折工具抽屉（收起后画布平滑放大），独立 `调色 | 裁切 | 遮罩 | 评分` 单手分栏。
  - 画布支持左右滑动切换上／下一个素材（同步 `Media Bin` 顺序与序号胶囊 `3 / 12`）、长按对比原图（Before / After），点击右下角进入**全屏自动横竖屏旋转预览**。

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
