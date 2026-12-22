<p align="center">
  <img src="App/VeyoMobileApp/Assets.xcassets/VeyoLogo.imageset/VeyoLogo.png" width="96" height="96" alt="Veyo Mobile (微影移动端) Logo" />
</p>

<h1 align="center">Veyo (微影) — Mobile (iOS)</h1>

<p align="center">
  面向 iPhone 的轻量化零拷贝 10-bit 视频调色与 RAW 暗房伴侣应用
</p>

<p align="center">
  <img src="https://img.shields.io/badge/version-v1.3.0-0ABAB5.svg?style=flat-square" alt="v1.3.0" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%2F%20SwiftUI-0ABAB5?style=flat-square" alt="Swift 6.0 / SwiftUI" />
  <img src="https://img.shields.io/badge/Metal-10--bit-0ABAB5?style=flat-square" alt="Metal / 10-bit" />
  <img src="https://img.shields.io/badge/Platform-iOS%2018%2B%20(arm64)-24292D?style=flat-square" alt="Platform iOS 18+ (arm64)" />
</p>

---

## v1.3.0 核心特性

- **微影内置相机与人像美颜 v2**：普通/专业双模式、HEIF / Apple ProRAW / Live Photo、HDR、自动/手动景深光圈、实时胶片预设；Metal 实时人像美颜 v2（清透感 / 白皙 / 氧气冷白 / 电影HD、YCbCr 双边保边磨皮去黄、76 点 Vision 人脸追踪、护牙多边形唇釉与单 Pass 瘦脸微大眼）、抖音风右侧大热区工具栏、两阶段极速冷启动与双通道硬件直出预览。
- **Project-First 相册主页**：照片暗房 / 视频工作流双模式筛选、零拷贝 USB-C 外置盘 / 读卡器（`Security-Scoped Bookmark`）与系统相册（`PHAsset`）直读、快速评星、新建相册一键插入今日日期与封面缩略图缓存（`ProjectStore`）。
- **RAW 照片暗房与自定义预设**：基于原生 `CIRAWFilter` 与 `Vision`，支持基础光影（白平衡 / 色调 / 偏好）、白平衡吸管、4 通道 Tone Curve、8 色相 HSL 混色器、Point Color、AI 蒙版与双模式画笔、自动镜头畸变/色差校正、可拖拽缩放实时 RGB 直方图与溢出警告、人像智能增强及自定义预设库（`PhotoPresetStore`）。
- **10-bit 视频实时调色**：Metal 实时管线（`MobileVideoMetalRenderer`）、Canon C-Log3 / C-Log2 / Apple Log 色彩空间转换、3D `.cube` LUT 与内置电影 Look、单片段裁剪与多片段缩略图缩放时间线（`Workspace`）、20 套 GPU 实时转场预览、`.CRM` 容器元数据与伴随代理适配及 Rec.709 硬件导出（`MobileVideoExporter`）。
- **多端局域网协同同步（VSP v3 / `_veyo-sync._tcp`）**：与 macOS Veyo、Windows Veyo 字节级互通的多设备同步中心（静默 Bonjour 发现、持久化流式传输与字段级合并、一键推送 `.veyopack` 编辑包——含非破坏性液化 `liquify` 参数双向同步、向桌面端直传原片、从桌面端拉取 2048px 轻量预览图及自定义预设双向合并）。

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

### v1.3.0
*Built-In Pro Camera, Metal Beauty v2 & Multi-Device Sync*

- **全新微影内置相机（Veyo Built-In Camera）**：普通/专业双模式、HEIF / Apple ProRAW / Live Photo、HDR、自动与手动景深光圈（新增「自动」+ f/1.4–f/8.0）、实时胶片预设、自动同步微影相册。
- **人像美颜 v2（Metal 实时管线）**：四大定制风格（清透感 / 白皙 / 氧气冷白 / 电影HD）、YCbCr 双边滤波保纹理磨皮与去黄冷白、76 点 Vision 人脸追踪、护牙多边形唇釉/腮红/亮眼自然微妆、单 Pass Metal 融合瘦脸+微大眼。
- **全新相机交互与极速启动**：抖音风右侧悬浮工具栏（大热区、可折叠）、超薄底部单滑条美颜坞 + 长按原图对比、两阶段冷启动与空闲预热、双通道硬件直出预览、专属 `VEYO / 微影` 机械光圈载入画面。
- **照片暗房与视频工作台升级**：可拖拽缩放实时 RGB 直方图与高光/阴影溢出警告、自动镜头畸变/色差校正、白平衡吸管、人像智能增强、视频多片段缩略图缩放时间轴、20 套 GPU 实时转场预览。
- **多端局域网协同同步（VSP v3）**：支持 macOS / Windows 静默发现、持久化流式传输与字段级合并、`.veyopack` 导出。
