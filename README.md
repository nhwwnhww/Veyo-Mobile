<p align="center">
  <img src="App/VeyoMobileApp/Assets.xcassets/VeyoLogo.imageset/VeyoLogo.png" width="96" height="96" alt="Veyo Mobile (微影移动端) Logo" />
</p>

<h1 align="center">Veyo (微影) — Mobile (iOS)</h1>

<p align="center">
  面向 iPhone 的轻量化零拷贝 10-bit 视频调色与 RAW 暗房伴侣应用
</p>

<p align="center">
  <img src="https://img.shields.io/badge/version-v1.5.0-0ABAB5.svg?style=flat-square" alt="v1.5.0" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%2F%20SwiftUI-0ABAB5?style=flat-square" alt="Swift 6.0 / SwiftUI" />
  <img src="https://img.shields.io/badge/Metal-10--bit-0ABAB5?style=flat-square" alt="Metal / 10-bit" />
  <img src="https://img.shields.io/badge/Platform-iOS%2018%2B%20(arm64)-24292D?style=flat-square" alt="Platform iOS 18+ (arm64)" />
</p>

---

## 核心特性

- **微影内置相机、人像美颜 v2 与冷启动体验**：普通/专业双模式、HEIF / Apple ProRAW / Live Photo、HDR、自动/手动景深光圈、实时胶片预设；Metal 实时人像美颜 v2（清透感 / 白皙 / 氧气冷白 / 电影HD、YCbCr 双边保边磨皮去黄、76 点 Vision 人脸追踪、护牙多边形唇釉与单 Pass 瘦脸微大眼）、抖音风右侧大热区工具栏、双通道硬件直出预览及全屏电影感冷启动动画（支持轻点即跳）。
- **佳能相机无线监看与蓝牙遥控（Field Monitor）**：支持 **Canon CCAPI**（HTTPS 自签名 TLS、动态端点发现）与 **PTP/IP 双 Socket**（`en0` 直连、子网自动探测、ImageIO 极速渲染、`0x9153` DIGIC X AF 对焦框解析与实时合焦锁定 + 触感反馈、横竖屏自适应布局）；集成 Camera Connect BLE 握手唤醒与静默重连、**BR-E1 GATT 蓝牙遥控**（快门/AF/2s 定时/录像/变焦），并内置实时 LUT、峰值对焦、斑马纹、直方图与 SD 卡导入。
- **RAW 照片暗房与 GPU Metal 液化工作台**：基于原生 `CIRAWFilter` 与 `Vision`，支持基础光影、白平衡吸管、4 通道 Tone Curve、8 色相 HSL、Point Color、AI 蒙版与双模式画笔、自动镜头校正、可拖拽缩放实时 RGB 直方图与溢出警告、人像智能增强、自定义预设库及 **单张/批量复制粘贴调色**（保留各自裁切与旋转）；内嵌 **非破坏性 GPU Metal 液化工作台**（高达 `512×512` 自适应网格、手动推拉/收缩/膨胀/还原画笔、多人脸 AI 美颜、Phase 3 3-signal 人体识别与骨骼对齐瘦腿/护背景拉长腿/小头、聚焦放大微调，以及 **美颜 ↔ 瘦身双向人物锁定与画布聚焦自动跟随**）。
- **智能选片（Smart Photo Filter）**：Leica 风格 1:1 人脸检视、3 档对焦锐度快筛、路人忽略、闭眼检测、端侧场景标签与光学特征徽章（支持两阶段极速预打标）、手势滑动快筛与本机人物注册。
- **10-bit 视频暗房、横屏专业工作台、端侧音乐卡点与统一资源中心（Asset Hub）**：Metal 实时管线将 **LUT（还原/技术 `.cube`）与滤镜（12 款创意电影滤镜 + 实时视频帧缩略图 + 自定义视频预设）彻底解耦**，新增 GPU **氛围特效**（黑柔高光 Bloom、胶片颗粒、双向暗角/防暗角）、可拖拽缩放实时视频直方图、单段/批量复制粘贴视频调色（保留各自剪辑入出点）；提供 **横屏专业工作台（Landscape Studio）**（左上角四点式工作区快速切换、Develop/Workspace/Export 全流程横屏自适应与可拖拽分栏导出）；多片段缩放时间线支持 **独立 `T1` 文字/字幕轨（画布实时预览 + CoreText 导出烧录）**、20 套 GPU 实时转场、GPU `Canvas` 零卡顿音频渲染与连续硬解回放；内置 **端侧 `Accelerate/vDSP` 按需音乐卡点引擎**（仅在开启卡点时分析节拍/重拍/高潮点，支持按节拍每 1/2/4/8 拍、高潮点每 1/2/3 个高潮、前松后紧、高潮切点自动转场、手剪尾端磁吸节拍，以及 **音乐驱动的 Smart Templates 动态卡点分镜生成**）、`.CRM` 伴随代理适配与 Rec.709 硬件导出。
- **视频蒙版与轻量实时追踪（Phase 4）**：面向手机性能优先的视频局部调色蒙版系统，支持 **快速框选**、**魔术笔圈选** 及 **语义自动识别**（人物 / 主体 / 天空 / 海面·湖面 / 山川 / 特写物品），并支持 **反选**、**叠加预览** 与多图层切换；采用 **锚点帧轻量 R8 纹理 + 稀疏关键帧 `VNTrackObjectRequest(.fast)` 追踪（按省电模式/温控自适应 12~28 关键帧预算）+ Metal 60fps 实时仿射插值**，支持局部曝光、对比度、高光、阴影、色温、色调、饱和度、羽化与不透明度实时调节，并可无缝衔接 Phase 5 云端精准追踪模型。
- **云端分级模型库与相机格式补丁包（Phase 5）**：在「AI 与模型中心」集成 **Small / Medium / Large 三档云端模型库**（涵盖个性化调色基座、视频精准追踪、AI 智能降噪及未来摄影大师付费滤镜包预留），自动基于本机内存、剩余空间与温控给出 **本机适配评级**，支持一键 **端侧跑分测速（实测单帧 ms / 估算 fps / 内存增量）**、按需安装与卸载释放空间，且所有云盘拉取严格受 `local_policy.json` 显式授权控制；同时提供 **相机与手机格式适配中心**——默认原生内置 **佳能（CR2/CR3/CRM）**、**Apple iOS（HEIF/Live Photo/ProRAW）** 与 **主流安卓手机（OPPO/vivo/华为/小米 UltraHDR/DNG）**，并支持按需下载或导入 `.veyoadapter.json` 补丁包（富士 RAF/F-Log2、尼康 NEF/N-Log、索尼 ARW/S-Log3、飞思 IIQ、哈苏 3FR/FFF）。
- **端侧照片与视频 AI 降噪（GPU 自适应 + CoreML 模型插槽）**：零模型体积内置，开箱即用。**照片 AI 降噪**支持一键「AI 噪点评估」（基于 Laplacian/MAD 亮暗部与彩噪方差分析）及端侧 GPU 多阶段自适应降噪（亮度降噪、彩噪抑制、边缘与主体细节保留、暗部加强），并预留 `PhotoAIDenoiseModelProvider` 本地 CoreML 模型插槽；**视频 AI 降噪**在 Metal 10-bit 管线中集成实时 3×3 YCbCr 保边双边空域降噪 + 运动自适应时域防闪烁（仅在连续帧递增时启用，零鬼影），支持一键「AI 帧噪点评估」、空域/时域防闪烁/彩噪抑制/细节保留独立微调及 `VideoAIDenoiseModelProvider` 预留插槽。
- **Project-First 相册主页、批量 AI 修图闭环与多端局域网协同同步（VSP v3+ / `_veyo-sync._tcp`）**：零拷贝 USB-C 外置盘 / 读卡器与系统相册直读、底部居中相机导航；支持 **Screening 选片 → 一键批量个人 AI 修图（自动匹配或指定个人风格模型、温控保护、保留裁切/旋转）→ 高速批量 RAW 导出** 完整闭环；与 macOS Veyo、Windows Veyo 字节级互通的多设备同步中心（静默 Bonjour 发现、持久化流式传输与字段级合并、`.veyopack` v3 编辑包含 `aiStyleModelID` / 非破坏性液化 `liquify` / 照片与视频 AI 降噪 / 视频氛围特效双向无损同步、`.veyomodel.json` v2 权重包互通，以及 **LAN Sync v3+ 个人风格模型自动/手动跨端合并同步**）。

## Veyo 三端生态

| 平台 | 仓库 | 定位 | 核心技术栈 |
| :--- | :--- | :--- | :--- |
| **macOS** | [nhwwnhww/Veyo](https://github.com/nhwwnhww/Veyo) | macOS 原生专业桌面暗房与 10-bit 视频调色工作站 | Swift / SwiftUI / Metal / AppKit |
| **iOS** | **[nhwwnhww/Veyo-Mobile](https://github.com/nhwwnhww/Veyo-Mobile)**（当前仓库） | 面向 iPhone 的轻量化零拷贝暗房、10-bit 调色与随身伴侣 | Swift 6.0 / SwiftUI / Metal / Vision |
| **Windows** | [nhwwnhww/Veyo-windows](https://github.com/nhwwnhww/Veyo-windows) | 原生 Windows 桌面端暗房、多轨时间线与跨端同步伴侣 | C++20 / Qt 6 / OpenGL / LibRaw / FFmpeg |

## 工程目录

```text
Veyo-Mobile/
├── project.yml                           # XcodeGen 工程配置（iOS 18+ / arm64 / Swift 6.0）
├── AGENTS.md / DEV_HANDOFF.md            # 开发约束、真机红线与交接文档
├── docs/ARCHITECTURE.md                  # 架构设计说明
├── scripts/
│   ├── check.sh                          # 低 Token 编译 / 语法解析校验（不启动 Simulator）
│   ├── lint.sh                           # 架构解耦与 Info.plist 静态检查
│   ├── fix_local_packages.py             # XcodeGen 后置本地 Package 链接修复
│   └── release.sh                        # 一键版本发布脚本
├── App/
│   └── VeyoMobileApp/
│       ├── VeyoMobileApp.swift           # 应用入口与启动页挂载
│       ├── Assets.xcassets/              # 官方 VeyoLogo、AppIcon 与启动背景色
│       ├── Camera/                       # 内置相机、双通道硬件/Metal 预览、美颜 v2 与 Vision 人脸追踪
│       ├── State/                        # DarkroomViewModel、ProjectStore、LANSyncManager、权限与方向管理
│       └── Views/                        # ProjectsHomeView、MediaBinView、DarkroomRootView、PhotoDevelopView、LANSyncSheetView、ExportSheetView、VeyoTheme
├── Packages/
│   ├── VeyoMobileCore/                   # 纯 Swift 6 数据模型、VeyoProject、PhotoPresetStore、VeyoHandoffPack、VeyoLANSyncProtocol 及单元测试
│   ├── VeyoPhotoEngine/                  # 原生 RAW 解码、3D LUT、AI 遮罩画笔、镜头校正、白平衡逆解与智能风格分析
│   ├── VeyoVideoEngine/                  # ColorScience、Metal 10-bit 着色器与渲染器、.cube LUT、.CRM 解析及硬件导出
│   └── VeyoPhotoCore/                    # 历史兼容占位模块
└── Tests/
    └── VeyoMobileDeviceTests/            # 真机管线集成测试
```

## 构建与真机调试

### 环境要求

- macOS + **Xcode 16+**
- **iOS 18+ 真机（`arm64`）**（仅支持真机编译与调试，严禁使用 iOS Simulator）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

### 生成工程与静态校验

```bash
# 1. 根据 project.yml 生成 Xcode 工程
xcodegen generate

# 2. 运行架构检查与快速语法校验（不启动 Simulator）
./scripts/check.sh --parse-only
```

### 真机签名与运行

1. 打开 `VeyoMobile.xcodeproj`（或按需修改 [project.yml](project.yml) 中的 `DEVELOPMENT_TEAM` 与 `PRODUCT_BUNDLE_IDENTIFIER`）。
2. 在 Target `VeyoMobile` → **Signing & Capabilities** 选择个人 Apple Developer **Team**。
3. 通过 USB-C 连接 iOS 18+ 真机，在 Xcode 顶部设备栏选中真机后按 **`⌘R`** 编译安装。

## 核心设计原则

1. **零拷贝 USB-C 随身工作流**：采用轻量 `.veyoproj.json` 纯索引与有界缩略图缓存，原地直读外接 SSD / 读卡器与系统相册，绝不复制或改动用户原始 RAW / 视频文件；删除相册仅移除索引。
2. **Swift 6 严格并发安全**：全工程启用 Swift 6.0 与 `SWIFT_STRICT_CONCURRENCY = complete`，配合 Latest-Wins 渲染队列与防抖后台持久化，保证高刷交互流畅且无数据竞争。
3. **跨端协议与暗房视觉一致**：与 macOS / Windows 共享 `_veyo-sync._tcp` 同步帧协议及 `.veyopack` 数据模型，并统一采用 `VeyoTheme` 中性低反光专业暗房配色（画布 `#181B1D` / 面板 `#24292D` / 边框 `#32393F` / Tiffany Blue `#0ABAB5` / 主文字 `#F8FAFA`）。

## 更新日志 (Changelog)

### v1.5.0
*Portrait Quick-Pick (人像特挑), Bulk Import & Face Recognition Feedback Loop, Dual Experience Modes (调色师/萌新), DJI Osmo Action 5 Pro D1–D3, Album Fullscreen Preview & ±15s Highlight Slimming, P1–P9 On-Device Personal AI / Screening / Video Masking / Cloud Model Hub & On-Device AI Denoise*

- **相册一键「人像特挑」（Portrait Quick-Pick）+ 优先出图与全阶段导入条**：在 `PhotoFocusCullingEngine` 新增极速端侧人像检测接口 `quickDetectPortrait`（仅跑 Neural Engine `VNDetectFaceRectanglesRequest` 并过滤远景微小路人，可选开启 `VNDetectHumanRectanglesRequest` 覆盖背影人像）；在 `MediaBinView` 顶栏新增 **「人像特挑」** 按钮，复用内存缩略图与 4 路并发 `PHCachingImageManager` / `ImageIO` 640px 极速扫描并实时流式刷新网格；**检测到人像时零二次解码立即生成并落盘缩略图，同时自动抢占后台 `enqueueMetadataAndThumbnails` 队列优先加载所有人像图片**；开启后展示专属状态横幅与 **附加导入条**，完整覆盖 **已导入（实时计数）+ 正在导入（状态指示）+ 未来导入（内置「+ 相册 / + 读卡器」入口且新导入照片自动进入人像特挑）**，支持 **「含背影」** 切换与 **「仅修人像」**（带过滤直达暗房）。
- **大批量照片导入/链接性能优化与 AI 人脸识别纠错闭环 + 按人物快筛修图**：将 `DarkroomViewModel` 中相册/文件夹大批量导入与书签构建移出 `@MainActor` 至 `Task.detached`，通过哈希表将 $O(N^2)$ 去重降为 $O(N)$ 并改为单次 `mediaItems.append(contentsOf:)` 批量写入；`checkMediaAvailability` 合并为单次批量 `PHAsset.fetchAssets` 查询；`enqueueMetadataAndThumbnails` 升级为 `PHCachingImageManager` 预热 + 最大并发 4 的 `TaskGroup` 与每 12 张批量刷新 UI；重构 `FaceIdentityMatcher` 与 `PhotoSmartFilterView`，收紧默认匹配阈值（`0.64 → 0.50`）并加入 Top-1/Top-2 间距校验、`confirmedFaceKeys`、`rejectedFaceKeys` 与 `negativeFeaturePrints`（向后兼容旧人物库），在人脸注册弹窗新增 **「✓ 是 TA（确认）」/「✕ 不是 TA（误判）」** 反馈与独立 **「注册为新人物」** 入口（改名收进二级折叠区，彻底杜绝注册第二个人时覆盖原人物）；选中人物后新增 **「仅修 TA（暗房）」「相册看 TA」「批量修 TA（AI 批修 / 粘贴调色 / 标 5★）」** 快捷操作条，并在 `MediaBinView` 联动显示人物筛选横幅。
- **相册长按多选、全屏左右滑动/双指缩放预览与高光 ±15s 无损存新片段（Save as New Clip）**：升级 **仿 Mimo 本地相册（`DJIMediaAlbumView`）** 交互——**长按进入多选**（含震动反馈）、**点击任意照片/视频直接进入全屏放大预览（`AlbumMediaPreviewSheet`）**，支持 **左右滑动切换上下项**、**双指捏合缩放（照片 1x–6x / 视频 1x–5x）与双击放大/还原**、预览内直接勾选导入，并修复方格角标居中错位问题；视频预览页一键直达 **`QuickVideoHighlightTrimSheet`**（同样在项目 Media Bin 视频卡片「快剪」入口可用），内置实帧缩略图时间轴、`-5s/+5s` 快进退、**「一键高光 ±5s」** 与「设入点 / 设出点」及选中手柄微调，实时可视化 **高光本体 + 前后各 15 秒安全缓冲** 与预计节省空间比例；点击 **「保留高光存为新片段（±15s）」** 通过 `AVAssetExportPresetPassthrough` 零转码无损保存为新视频（系统相册来源同步保留拍摄时间与 GPS 写入系统「照片」），待全部新片段校验写入完成后再弹出明确体积对比弹窗，仅在用户点击 **「同意并删除原视频」** 后才清理原长视频以释放储存空间。
- **后期双模式工作区（调色师 / 萌新）**：在 `VeyoMobileCore` 新增全局持久化模式枚举 `DevelopExperienceMode`（`colorist` 调色师 / `beginner` 萌新），两套模式共享同一份 `PhotoGradeSettings` 与 `MobileGradeConfiguration` 数据模型，随时切换零参数丢失；主页顶栏采用 **方案 B**（紧贴左上角「微影」标题的紧凑模式胶囊），并在照片/视频后期顶栏内置原地快捷切换胶囊；**萌新·照片模式**提供超大画布与 4 个大图标场景 Tab（`一键出片` / `微调` / `人像` / `裁切`），自动隐藏直方图/曲线/HSL/遮罩等专业控件；**萌新·视频模式**在打开或切换至 Log/HLG 灰片时静默自动还原为 Rec.709，提供精简播控条与 4 个场景 Tab（`智能调色` / `滤镜` / `微调` / `剪辑`）；**调色师模式**保持原有全部专业暗房能力 100% 不受影响。
- **DJI Osmo Action 5 Pro 深度接入（D1–D3 全链路）**：实现纯 Swift `DJIRSDKCodec` 与 `DJIDUMLCodec`，挂载全局 `DJIBluetoothService` 与 `DJIWiFiMediaService`（`HotspotConfiguration`、`en0` `192.168.2.x` 子网检测与个人热点冲突诊断、强制 `.wifi` 路由绑定、持久化 TCP `:7001` 保活 + UDP `:9004` 媒体列表查询、`SD 卡 / 机内 47G` 切换、1 Hz 手机 GPS 实时写入）；已配对过的 Action 5 Pro 靠近开机时自动弹出 **Apple AirPods 风格毛玻璃连接卡片**；新增 **仿 DJI Mimo 相册导片页（`DJIMediaAlbumView`）** 与 **10-bit DJI D-Log M & BT.2100 HLG** 自动识别及 GPU 实时还原。
- **批量一键存照片（下载到系统「照片」并可选删除/保留原文件）**：在 `Media Bin` 与 `Screening` 选片批量操作栏新增 **「存照片」** 按钮，支持将外接读卡器/本地照片无损写入系统「照片」，提供「保留原文件」与「逐张校验成功后删除原文件」两档选择。
- **P1–P9 端侧个人 AI、Screening 选片、视频蒙版追踪、云端分级模型库与批量 AI 修图闭环**：
  - **P1–P2**：`local_policy.json` 默认拒绝隐私授权体系、`ComputeBudgetGuard` 算力/温控保护、`style_samples.jsonl` 风格样本库、`PersonalStyleTrainer` 多风格分叉增量训练与 `.veyomodel.json` 权重导出导入。
  - **P3 Screening 选片工作区**：照片全屏滑选/横屏适配与右侧批选栏、视频可缩放实帧胶片条时间轴与拖拽手柄 `±15s` 无损高光瘦身。
  - **P4 视频蒙版与轻量实时追踪**：快速框选/魔术笔/语义识别（人物/主体/天空/水面/山川/特写），锚点帧轻量 R8 纹理 + 稀疏关键帧 `VNTrackObjectRequest(.fast)` 追踪 + Metal 60fps 实时仿射插值。
  - **P5 云端分级模型库与相机格式补丁包**：Small/Medium/Large 三档模型适配评级与端侧跑分测速，内置佳能/iOS/主流安卓格式并支持富士/尼康/索尼/飞思/哈苏 `.veyoadapter.json` 补丁包。
  - **P7–P9 与导出提速**：跨端个人风格互通、批量 AI 修图闭环、LAN Sync v3+ 模型合并同步、批量 RAW 导出 GPU 直出流水线提速，以及端侧照片/视频 **AI 降噪（GPU 自适应 + CoreML 模型插槽）**。

### v1.4.0
*Landscape Studio (Develop / Workspace / Export), On-Device Accelerate Beat-Sync, Music-First Smart Templates, Video Grading Overhaul, Canon Field Monitor & GPU Liquify*

- **端侧 `Accelerate/vDSP` 按需音乐卡点与音乐驱动智慧模板**：采用 `AVAssetReader` + `Accelerate/vDSP` 512 点 FFT 频谱通量、自相关 BPM 与 RMS 高潮点检测，严格按需分析（仅在开启卡点时识别）；支持按节拍（每 `1/2/4/8` 拍）、高潮点（每 `1/2/3` 个高潮）、前松后紧与仅打点模式、一键智能进曲点、高潮切点自动叠加转场（闪白光晕/缩放模糊/叠化/黑场）、素材偏短自动微调慢放（最低 0.65x）及时间线手剪尾端磁吸节拍（`±0.10s` + 触感反馈）；**Smart Templates** 升级为「先选音乐 → 按需识别节拍自动算出分镜数量 → 按顺序选素材一键卡点成片」。
- **全流程横屏专业工作台（Landscape Studio）与播放性能重构**：覆盖 **Develop / Workspace / Export** 三大工作区，配备左上角四点式悬浮毛玻璃 HUD、可单指拖拽调节比例并持久化记忆的分割线（支持磁吸与双击复原）、Workspace 底部集成播控栏与可拖拽分栏导出页；音频波形与节拍标记升级为单次绘制 GPU `Canvas`，叠加连续硬解回放、预热缓存与 640px 快速转场预览，彻底消除时间线播放卡顿。
- **视频暗房全面重构（LUT/滤镜分离 + GPU 氛围特效 + `T1` 字幕轨）**：5-Tab 独立解耦 `LUT` 与 `滤镜`（12 款创意电影滤镜 + 实时视频帧缩略图 + 自定义视频预设保存/管理）；新增 GPU 氛围特效（黑柔高光 Bloom、胶片颗粒、暗角/防暗角）、可拖拽缩放实时直方图、照片/视频批量复制粘贴调色，以及独立 `T1` 文字/字幕轨（画布实时预览 + CoreText 硬件烧录），并与 macOS Veyo 完成 `bloom`/`grain`/`vignette` 全链路双向同步。
- **佳能无线监看与蓝牙遥控（Field Monitor）**：新增 CCAPI + PTP/IP 双协议无线图传、DIGIC X `0x9153` 实时 AF 对焦框与合焦锁定、Camera Connect BLE 握手与静默自动重连、BR-E1 GATT 蓝牙遥控、横竖屏自适应监看、实时 LUT / 峰值 / 斑马纹 / 直方图与可点击跳过电影感启动片头。
- **GPU Metal 液化工作台（Phase 1–3）**：新增 `512×512` 非破坏性液化引擎、手动四笔刷、多人脸 AI 美颜、3-signal 人体识别 + 骨骼对齐胶囊瘦腿/人物蒙版护背景拉长腿/背景防畸变保护，以及「美颜 ↔ 瘦身」双向人物锁定与聚焦跟随，并打通 `.veyopack` 跨端液化同步。
- **智能选片与统一资源中心（Asset Hub）**：新增 Leica 风格 1:1 人脸检视、3 档对焦快筛、闭眼检测、路人忽略、本机人物注册、手势滑动快筛与两阶段端侧场景标签预打标；内置音乐库与统一资源中心（音乐 / LUTs / 照片与视频自定义预设）。

### v1.3.0
*Built-In Pro Camera, Metal Beauty v2 & Multi-Device Sync*

- **全新微影内置相机（Veyo Built-In Camera）**：普通/专业双模式、HEIF / Apple ProRAW / Live Photo、HDR、自动与手动景深光圈（新增「自动」+ f/1.4–f/8.0）、实时胶片预设、自动同步微影相册。
- **人像美颜 v2（Metal 实时管线）**：四大定制风格（清透感 / 白皙 / 氧气冷白 / 电影HD）、YCbCr 双边滤波保纹理磨皮与去黄冷白、76 点 Vision 人脸追踪、护牙多边形唇釉/腮红/亮眼自然微妆、单 Pass Metal 融合瘦脸+微大眼。
- **全新相机交互与极速启动**：抖音风右侧悬浮工具栏（大热区、可折叠）、超薄底部单滑条美颜坞 + 长按原图对比、两阶段冷启动与空闲预热、双通道硬件直出预览、专属 `VEYO / 微影` 机械光圈载入画面。
- **照片暗房与视频工作台升级**：可拖拽缩放实时 RGB 直方图与高光/阴影溢出警告、自动镜头畸变/色差校正、白平衡吸管、人像智能增强、视频多片段缩略图缩放时间轴、20 套 GPU 实时转场预览。
- **多端局域网协同同步（VSP v3）**：支持 macOS / Windows 静默发现、持久化流式传输与字段级合并、`.veyopack` 导出。
