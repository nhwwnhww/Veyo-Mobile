# Veyo Mac → Mobile 功能同步看板（Parity Backlog）

> **同步原则**：算法与数据模型严格对齐 macOS（确保 Mac ↔ iPhone 局域网同步不丢参数），交互按 iPhone 竖屏单手触屏重新设计。对于手机算力能跑但小屏暂时放不下的功能，归入「暂缓 / 小屏待收纳」，优先对齐数据模型，后期再考虑折叠进二级菜单、长按菜单或浮层入口。

- **macOS 基准路径**: `../veyo`
- **上次已扫描 macOS Commit**: `HEAD (P7–P9)`
- **上次扫描日期**: `2026-12-29`
- **当前同步轮次**: `Round 3（P7–P9 跨端风格模型互通、批量 AI 修图闭环与 LAN Sync v3+ 已双端齐平）`

---

## 1. 待评审（Inbox）
<!-- 每轮由 ./scripts/sync_diff.sh 扫描 macOS 新增提交后填入，附带手机端产品见解，等你拍板 -->

_Round 2 待评审条目已全部分流并完成同步。下次桌面端推送新提交后，运行 `./scripts/sync_diff.sh` 生成 Round 3。_

---

## 2. 排队实现（Ready）
<!-- 你拍板要做的条目，按优先级排序；每轮严格只做 Top 1，真机 ⌘R 验收后再滚下一条 -->

_当前队列为空。_

---

## 3. 已同步（Synced）
### Round 3（2026-12-29，P7–P9 双端齐平 + Windows 协议预留）
- [x] **[P7] 跨端参数与个人风格权重互通（`VeyoHandoffPack` v3 + `.veyomodel.json` v2）** — 双端升级 `VeyoHandoffPack` 至 v3（兼容 v1/v2），`HandoffPhotoGrade` 新增 `aiStyleModelID` 并在 iOS `activePresetID = "personal-ai:<id>"` 与 macOS `EditSettings.aiStyleModelID` 之间无损双向映射；`PersonalStyleWeightPack` 升级至 v2（新增 `sourcePlatform` / `featureSchemaVersion`，兼容 v1），补齐确定性合并 `PersonalStyleModel.mergePersonalModels(local:incoming:)` 与 `PersonalStyleModelStore.mergeAndSave(remote:)`。
- [x] **[P8] Imagen 风格批量 AI 修图闭环（Screening → 批量个人 AI 修图 → 批量 RAW 导出）** — 双端在 Screening 选片批量操作栏新增「AI修图 / 批量 AI 修图」入口与参数面板（自动匹配或指定个人风格模型、强度滑块、保留裁切与旋转、可选美颜美体偏好）、缩略图「AI已修 / AI」角标，以及完成后一键跳转批量导出（iOS 衔接高速 RAW 导出队列，macOS 衔接批量导出或进入精修微调）。
- [x] **[P9] LAN Sync v3+ 个人风格模型自动/手动跨端同步** — 双端 `VeyoLANSyncProtocol` 新增 `"personalModels"` 能力声明、`.syncPersonalModels` 帧类型与 `personalModels: [PersonalStyleModel]?` 载荷；`LANSyncManager` 握手后自动静默合并个人风格模型，并在 `LANSyncSheetView` / `LANSyncSheet` 新增手动「同步风格模型」按钮。

### Round 2（2026-12-23，对齐至 macOS `680ce2b`）
- [x] **[P-005] GPU Metal 非破坏性液化引擎 + 512 高分辨率合照网格 + AI 美颜曲线对齐 + 聚焦跟随切换** — Mobile `232882e` → `fe36918` → `b3149cd`（对齐 macOS `26a3798` / `87a5d07` / `ba85f12` / `680ce2b`；两端采用同一套 `LiquifyMetalUniforms`、自适应 `512×512` 小人脸网格与新版美颜力度曲线，确保局域网同步参数后出图 1:1 一致，并支持聚焦微调时切换人物自动跟随）
- [x] **[P-006] 局域网同步协议 VSP v3（持久化流 + UDP 信标 + 分块传输）** — Mobile `77dd356`（对齐 macOS `d744528`）
- [x] **[P-007] 智能选片（1:1 人脸裁切 / 三档对焦筛选 / 路人忽略 / 闭眼检测 / 人脸注册）** — Mobile `4b291f0` / `e83d46b`（对齐 macOS `1a379aa`）
- [x] **[P-008] 端侧诚实场景标签 + 光学特征徽章 + 两阶段快速预打标接口** — Mobile `e419bad` / `c17d91c` + Round 2 `PhotoFocusCullingEngine(includeForegroundMask:)`（对齐 macOS `19824ae` / `b291cb5`）
- [x] **[P-009] 视频音乐库 + Google Drive 公共曲库 + 一键原声静音** — Mobile `2a9abd7` / `650ccb6` / `931fffa`（对齐 macOS `46ff7b8`）
- [x] **[P-010] 视频智能调色流程与手动场景覆盖** — Mobile 已有 `VideoSmartGradeModels` 与底部智能调色抽屉（对齐 macOS `181d6b0`）

### Round 1（2026-12-20，对齐至 macOS `c0a8a5d`）
- [x] **[P-001] 局域网同步协议 v2（字段级合并 + 自动相册统一）** — Mobile `f58132b` / `1582958`（对齐 macOS `a56ebf8` / `a8e5e89`，支持字段级参数合并与跨端相册自动统一）
- [x] **[P-002] 视频智能自动调色分析 + 现代胶片 Look 预设** — Mobile `b33ba2d`（对齐 macOS `c0a8a5d` / `057b7a1`，新增 6 款参数化现代胶片 Look 预设、强度混合、保留曝光/白平衡开关，以及端侧关键帧 + Vision 场景分析与底部推荐 Sheet）
- [x] **[P-004] 媒体库多选批量插入时间轴（视频工作区）** — Mobile `1de64b4`（对齐 macOS `d820e26`，在 Media Bin 多选底部操作栏新增「加入时间轴」一键批量插入）
- [x] **照片浮窗直方图 + 高光/阴影溢出警告** — Mobile `fd9f226`（对齐 macOS 三角开关与红蓝溢出叠加，手机端集成进可拖动/点击缩放浮窗）
- [x] **镜头矫正（配置文件 + 去色差）** — Mobile 已接入 `镜头` 工具栏，自动识别镜头元数据并套用配置
- [x] **白平衡吸管 + 相机白平衡预设** — Mobile `395dd70` / `4e374c9`（对齐 macOS `f12e38f` 反推与预设，手机端重构为触控板式相对位移拖动）
- [x] **照片底部工具栏重排与收起态工具条** — Mobile `897698a`（顺序统一为 `调色 → 预设 → 评分 → 裁切 → 遮罩 → 镜头`）
- [x] **照片智能风格分析与推荐 Sheet** — 对齐 macOS `feb7f44` / `ad54028`（Mobile 已有 `SmartEnhanceSheetView`）
- [x] **新建相册光标处快捷插入今日日期 & 相册术语统一** — 对齐 macOS `918996f` / `da37141`

---

## 4. 暂缓 / 小屏待收纳（Deferred / Compact-Later）
<!-- 手机算力能跑、并非不能实现，只是当前竖屏展示空间有限；后期考虑塞进二级菜单 / 折叠面板 / 浮层入口。若涉及调色/工程参数，优先在 VeyoMobileCore 补齐字段兼容局域网同步 -->

- **[P-003] 浮窗直方图下方 EXIF 拍摄信息条**（macOS `354bab1`）— 按你的确认本轮跳过，后续如需展示可收纳进直方图放大态底部或信息弹窗。
- **[D-001] 视频时间轴转场系统 + Metal 实时预览导出**（macOS `303476d` / `0ba10c9`）— 手机 Metal 管线完全能跑，但竖屏时间轴片段较窄，直接放转场节点容易误触；后期可收纳进「片段接缝点击弹出底部转场抽屉」入口。
- **[D-002] 视频独立 T1 文字轨道（字幕/花字 + 画布拖拽）**（macOS `d2e2e42` / `e1cbdfa` / `d774f40`）— 手机端可运行，但多轨时间轴 + 字体属性面板较占竖屏空间；后期可作为 Workspace 底部独立「文字」分页按需展开。
- **[D-003] 云端特效库（Google Drive OAuth + LRU 缓存）**（macOS `dd5b7d0` / `b1ba38a`）— 涉及 OAuth 回调与较大资产缓存，等转场/文字模块上手机端后再统一收纳进「设置 / 资源管理」入口。

---

## 5. 仅单端专属（Platform-Specific）
<!-- 纯硬件/屏幕形态专属功能，后续扫描不再重复评估 -->
- **仅桌面端（Desktop-Only）**
  - DaVinci 风格宽屏三栏视频调色工作台与独立 `NSPanel` 示波器窗口（移动端以精简浮窗与分页抽屉承接核心调色能力）
  - 桌面端 Develop 右侧内联液化面板（macOS `1cccd0f` / `a2e65a6`，手机端由全屏触控 `PhotoLiquifyView` 承接）
  - 桌面端左侧 Metadata 边栏快速切图防抖刷新（手机端无常驻左侧 Metadata 边栏，场景标签在智能选片内批量计算）
  - 桌面端双击打开相册 + Shift/Cmd 键盘多选（macOS `cd9b7b6`，手机端已用单点进入 + 长按多选替代）
  - 桌面端可折叠左侧 Develop 边栏（macOS `354bab1`，手机端已由底部可收起抽屉承接）
- **仅手机端（Mobile-Only）**
  - Canon R6 V 外拍无线监看（Camera Connect BLE 握手、自动重连、Wi-Fi AP 唤醒、POSIX `en0` 绑定 PTP/IP 双通道与 EVF 实时取景，Mobile `0e2f001` → `8966eae`）
