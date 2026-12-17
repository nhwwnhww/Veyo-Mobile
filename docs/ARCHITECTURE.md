# Veyo-Mobile 架构设计 & 复用清单

> 面向 **iPhone 16 Pro Max (A18 Pro / iOS 18.0+ / arm64 竖屏)** 的微影移动版视频暗房 MVP 架构文档。

---

## 1. 仓库 3 层模块结构

```text
veyo-mobile/
├── project.yml                                      # XcodeGen 工程描述（iOS 18.0+ arm64 iPhone-only）
├── README.md                                        # 编译与真机部署指南
├── docs/
│   └── ARCHITECTURE.md                              # 本文档：架构设计与复用清单
├── Packages/
│   ├── VeyoMobileCore/                              # Layer 1：纯 Swift 数据模型（零平台 UI 依赖）
│   │   ├── Package.swift
│   │   ├── Sources/VeyoMobileCore/
│   │   │   ├── BasicGradeSettings.swift             # 7 项基础调色参数（字段与范围对齐 Veyo）
│   │   │   ├── ColorInputProfile.swift              # C-Log3 / C-Log2 → Rec.709 / 原片 + ToneMapping
│   │   │   ├── VideoClipMetadata.swift              # 媒体容器、色度抽样、Log 启发式与时间码
│   │   │   └── ExportPreset.swift                   # MP4 导出编码（HEVC 8-bit / H.264）与分辨率预设
│   │   └── Tests/VeyoMobileCoreTests/
│   │       └── VeyoMobileCoreTests.swift
│   ├── VeyoVideoEngine/                             # Layer 2：色彩科学、Metal 管线、双轨解码与导出
│   │   ├── Package.swift
│   │   ├── Sources/CCRMBridge/                      # .CRM C/C++ ABI 桥接占位层（不链接 macOS 库）
│   │   │   ├── include/veyo_crm_bridge.h
│   │   │   └── veyo_crm_bridge_stub.c
│   │   ├── Sources/VeyoVideoEngine/
│   │   │   ├── Core/
│   │   │   │   ├── ColorScience.swift               # CIE 1931、C-Log3、C-Log2、Rec.709、Linear Grade
│   │   │   │   ├── VideoDisplayOrientation.swift    # 旋转/镜像/Aspect-Fit NDC 计算
│   │   │   │   └── VideoEngineError.swift           # 引擎错误定义
│   │   │   ├── Shaders/
│   │   │   │   ├── MobileGradingShaderSource.swift  # 精简版 Metal Compute + Display Shader
│   │   │   │   └── MobileShaderLibrary.swift        # 运行时编译与线程安全管线缓存
│   │   │   ├── Render/
│   │   │   │   ├── VideoPixelFormatDescriptor.swift # 10-bit 4:2:2/4:2:0 / 8-bit / BGRA / RGBA16F 映射
│   │   │   │   └── MobileVideoMetalRenderer.swift   # CVMetalTextureCache 零拷贝渲染器 + MTKView 驱动
│   │   │   ├── Decode/
│   │   │   │   ├── VideoFrameDecoder.swift          # 解码协议抽象（解耦 AVFoundation 与 .CRM）
│   │   │   │   ├── AVFoundationFrameDecoder.swift   # 路径 1：VideoToolbox 10-bit 硬件直解 + 元数据探测
│   │   │   │   ├── CRMContainerParser.swift         # 路径 2：纯 Swift 流式 ISOBMFF / Canon UUID 解析
│   │   │   │   ├── CRMDecoderBackend.swift          # CRMDecoderBackend 协议 + CCRMBridgeBackend 占位
│   │   │   │   ├── CRMProxyResolver.swift           # 同目录伴随代理（Proxy MP4）自动探测
│   │   │   │   └── ClipImportCoordinator.swift      # 统一素材导入路由（.mp4/.mov vs .crm）
│   │   │   └── Export/
│   │   │       └── MobileVideoExporter.swift        # 单片段硬件导出（autoreleasepool 防 Jetsam OOM）
│   │   └── Tests/VeyoVideoEngineTests/
│   │       ├── ColorScienceTests.swift
│   │       └── CRMContainerParserTests.swift
│   └── VeyoPhotoCore/                               # Phase 2 照片 RAW 引擎占位包（无 CLibRaw）
│       ├── Package.swift
│       └── Sources/VeyoPhotoCore/
│           └── VeyoPhotoCorePlaceholder.swift
└── App/
    └── VeyoMobileApp/                               # Layer 3：iOS 18+ SwiftUI 竖屏暗房应用
        ├── Info.plist
        ├── en.lproj/InfoPlist.strings               # App 显示名：Veyo Mobile
        ├── zh-Hans.lproj/InfoPlist.strings          # App 显示名：微影
        ├── VeyoMobileApp.swift
        ├── State/
        │   ├── SecurityScopedMediaResource.swift    # 外接 USB-C 读卡器原地安全作用域访问
        │   └── DarkroomViewModel.swift              # 60fps 播放/拖动/调色/导出/相册保存状态机
        └── Views/
            ├── DarkroomRootView.swift               # 竖屏暗房主界面（安全区避让灵动岛与底部条）
            ├── TopBarInfoView.swift                 # 顶部导入、素材规格徽章、导出按钮
            ├── MetalPreviewView.swift               # MTKView 实时预览 + 长按 Before/After 对比
            ├── CRMStatusCardView.swift              # .CRM 元数据与代理切换/无原生解码提示卡片
            ├── TimelineScrubberView.swift           # 播放/暂停 + 拖动进度条 + SMPTE 时间码
            ├── GradingControlsDeckView.swift        # CST 一键切换 + 7 参数横向图标 + 单滑块 + 重置
            ├── ExportSheetView.swift                # 编码/分辨率选择 + 进度条 + 保存相册/分享
            └── ShareSheetView.swift                 # UIActivityViewController 分享封装
```

---

## 2. `nhwwnhww/Veyo` macOS 仓库复用与精简对照清单

| macOS `Veyo` 源文件 | 移动端目标文件 | 保留（语义与色彩一致） | 精简 / 移动端适配 |
| :--- | :--- | :--- | :--- |
| `Sources/EditEngine/VideoGradeModels.swift` | `VeyoMobileCore/BasicGradeSettings.swift`<br>`VeyoMobileCore/ColorInputProfile.swift` | 保留 `exposure`（`-4.0...4.0` EV）、`contrast`、`highlights`、`shadows`、`temperature`、`tint`、`saturation`（均 `-100.0...100.0`）字段名、范围与 `VideoToneMapping`（`.none` / `.softRollOff`） | 剔除 `ColorWheelValue`（Lift/Gamma/Gain）、`VideoCurvesSettings`、`VideoHSLSettings`、`VideoLUTReference`、`VideoCropSettings`；新增 `ColorInputProfile.canonLog2ToRec709` |
| `Sources/VideoEngine/Core/ColorScience.swift` | `VeyoVideoEngine/Core/ColorScience.swift` | 完整复用 CIE 1931 色度坐标（`Rec.709`、`Rec.2020`、`Display P3`、`Canon Cinema Gamut`）、`rgbToXYZ`、`gamutMatrix`、`ycbcrToRGBMatrix`、`YCbCrQuantization`、`CanonLog3` 白皮书公式、`SoftHighlightRollOff`（0.75 knee）、`Rec709Transfer`、`SRGBTransfer` | 新增 `CanonLog2` 传递函数（`0.24136077 * log10(87.099375 * x + 1) + 0.092864125`，0.9 反射系数）；补充线性 `applyBasicGrade` CPU 参考函数以便单元测试校验 GPU 精度 |
| `Sources/VideoEngine/Shaders/VideoGradingShaderSource.swift`<br>& `VideoShaderLibrary.swift` | `VeyoVideoEngine/Shaders/MobileGradingShaderSource.swift`<br>& `MobileShaderLibrary.swift` | 保留 YCbCr→RGB 矩阵量化解码、`canonLog3Decode`、`rec709InverseOETF` / `rec709OETF`、`applyPrimaryGrade` 线性调色数学、`softRollOff`、Display P3 视口显示转换 | 剔除 3D LUT（四面体/三线性）、256 点 Curves 采样、8 段 HSL、Waveform/Vectorscope Shader；新增 `canonLog2Decode` 与 `FLAG_CLAMP_UNORM_OUTPUT`（适配 8-bit 导出） |
| `Sources/VideoEngine/Render/VideoMetalRenderer.swift` | `VeyoVideoEngine/Render/MobileVideoMetalRenderer.swift` | 保留 `CVMetalTextureCache` 零拷贝绑定、`rgba16Float` 中间调色纹理、3 帧飞行中信号量（`maxInFlightFrames = 3`）、`isBypassingGrading` 前后对比、`gradePixelBufferOffscreen` 离屏接口 | 剔除 `VideoWaveformEngine`、`CubeLUTTextureCache`、`VideoCropSettings`；新增 `MTKViewDelegate` 与 `CAMetalLayer`（`.rgba16Float` + `extendedLinearDisplayP3`）iOS OLED 适配 |
| `Sources/VideoEngine/Export/VideoTimelineExporter.swift` | `VeyoVideoEngine/Export/MobileVideoExporter.swift` | 保留 `AVAssetReader` + `VideoPixelFormatDescriptor` 10-bit 读入 + `MobileVideoMetalRenderer` 离屏渲染 + `AVAssetWriterInputPixelBufferAdaptor` 硬件编码架构与取消清理逻辑 | 精简为单片段导出；输出目标调整为微信/相册兼容的 **8-bit Rec.709 MP4（HEVC / H.264）**（复用 `kCVPixelFormatType_32BGRA` 缓冲池）；强化 iOS Jetsam 内存安全（每帧 `autoreleasepool`、同步消费复用池、每 4 帧 Flush 纹理缓存）；音频支持压缩直通（AAC）并在源为 LPCM 时自动转码为 AAC |

**明确排除项**：全仓库不引入 `AppKit`、`CLibRaw`、`RawCore`、`DevelopPanels`、`RawLabApp` 或任何 macOS Homebrew 路径依赖。

---

## 3. `.CRM`（Canon Cinema RAW Light）适配边界

Phase 1 对佳能 `.CRM` 采用**诚实分层适配**，不伪造不存在的 iOS 系统原生解码 API：

1. **流式 ISOBMFF 容器解析（`CRMContainerParser`）**
   - 基于 `FileHandle` 按 Box Header 跳转读取（跳过巨型 `mdat` 数据体，内存占用 < 1 MB，可安全解析数十 GB 的 USB-C 外置卡 `.CRM` 文件）。
   - 解析 `ftyp`（`crx ` / `crm `）、`moov` → `mvhd`、佳能私有 `uuid`（`85c0b687-820f-11e0-8111-f4ce462b6a48` 内含 `CNCV` 压缩版本与 `CMT1` TIFF IFD 相机型号/厂商）、以及 `trak` → `tkhd` / `mdhd` / `stsd`（`CRAW` 分辨率与位深）/ `stts`（帧率与时长）。
2. **协议与 C ABI 占位层（`CRMDecoderBackend` + `CCRMBridge`）**
   - `CRMDecoderBackend` 协议解耦帧解码实现；`CCRMBridge` 暴露标准 C ABI（`veyo_crm_backend_is_available` / `open` / `decode_rgba16h` / `close`），当前桩实现固定返回 `false`。
   - 未来接入佳能 Cinema RAW SDK（iOS static `.xcframework`）或伴随解算服务时，只需替换 `CCRMBridge` 实现即可无痛接入 `VideoFrameDecoder` 管线。
3. **同目录代理（Proxy）联动与 UI 状态呈现**
   - 导入 `.CRM` 时自动扫描同目录及 `Proxy/`、`SUB/` 子目录下的伴随代理命名（`<stem>_P.MP4`、`<stem>_PROXY.MP4`、`<stem>S03.MP4`、`<stem>.MP4`）。
   - 若发现可用代理，界面卡片一键提示「加载伴随代理进行实时调色」；若无代理且底层解码后端未就绪，明确展示已解析的 `.CRM` 元数据（如 `6K · 12-bit · 59.94fps · Canon EOS R6 V`）与当前解码状态说明。
