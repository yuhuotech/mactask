<div align="center">

<img src="docs/icons/icon-1-slate.png" alt="MacTask App Icon" width="112" height="112" />

# MacTask

**轻量、克制、零第三方依赖的 macOS 原生系统监控、能耗分析与进程守护控制台**

专为 macOS 14+ 打造 · Swift 6 原生编写 · Apple Silicon & Intel 通用包 · Apple 公证分发

<p>
  <a href="https://github.com/yuhuotech/mactask/releases/latest">
    <img src="https://img.shields.io/github/v/release/yuhuotech/mactask?style=flat-square&label=Release&color=3B82F6" alt="Latest Release" />
  </a>
  <a href="https://github.com/yuhuotech/mactask/actions/workflows/release.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/yuhuotech/mactask/release.yml?style=flat-square&label=macOS%20Release%20CI" alt="macOS Release CI" />
  </a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-1C2028?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-10B981?style=flat-square" alt="Zero Dependencies" />
</p>

<p>
  <a href="#核心特性">核心特性</a> ·
  <a href="#安装与使用">安装与使用</a> ·
  <a href="#快捷操作">快捷操作</a> ·
  <a href="#指标口径与安全说明">指标口径与安全说明</a> ·
  <a href="#应用图标主题">应用图标主题</a> ·
  <a href="#架构与开发">架构与开发</a>
</p>

</div>

---

## 为什么选择 MacTask

市面上许多系统监控工具要么常驻高 CPU 耗电、功能臃肿，要么依赖管理员守护进程和闭源黑盒。**MacTask** 坚持原生、透明、极致省电与低侵入的设计原则：

| 设计原则 | 具体实现 |
| :--- | :--- |
| **零第三方依赖** | 100% 基于 SwiftUI、AppKit、Darwin Mach / `sysctl` / `proc_pid_rusage`、IOKit / AppleSMC、CoreGraphics、`SMAppService` 与 `UserNotifications`，无任何外部包，体积小巧、冷启迅速。 |
| **极致常驻省电** | 闭窗后自动停止进程遍历与网速流式采集，仅保留轻量状态栏采样；**息屏自动暂停全部轮询（0 唤醒）**；后台任务下沉能效核（`.utility`）并放宽 Timer Coalescing 容差，低电量且无窗口时自动降频至 2 秒；切全屏空间保留 15 秒宽限不断流。 |
| **原生交互细节** | 打开主窗口时显示 Dock 图标，关闭主窗口后自动隐藏 Dock 图标转入状态栏常驻；下拉面板支持全屏 Space 悬浮、点击外部或 `Esc` 收起并归还焦点。 |
| **安全透明克制** | 非 root 运行、零埋点零上报；结束进程强校验微秒级启动时间戳并识别僵尸进程；内存释放接入内核压力分级与多重熔断；磁盘清理强拦截系统目录、苹果核心缓存与运行中应用；自动更新强制验签、系统版本与 SHA-256 校验。 |

---

## 核心特性

### 1. 精致状态栏与快速下拉面板
- **紧凑状态栏读数**：左侧环形实时展示整机 CPU 百分比，右侧双行等宽显示实时上传与下载速度。
- **左键下拉面板**：
  - 顶部三环卡片（CPU / 内存 / 存储）与双列实时卡片（**实时网速** + **实时能耗 / 渐进续航**，含电源与低电量状态）。
  - 支持在 **CPU Top 5** 与 **能耗 Top 5** 进程间一键切换，点击任意指标卡片或进程直达主窗口对应视图并定位。
  - 若启用了 CPU 守护规则或存在近期触发事件，自动在面板底部展示**守护状态摘要条**。
- **右键原生快捷菜单**：打开主窗口、检查更新（发现新版时直接显示「更新并重启」）、切换 `SMAppService` 开机自启动（需系统审批时一键跳转登录项设置）或退出应用。
- **动态 Dock 策略**：主窗口开启时在程序坞显示图标；关闭主窗口自动隐藏程序坞图标，仅保留顶部状态栏静默驻留。

### 2. 主窗口六维工作区
采用 macOS 原生半透明窄侧边栏 + 右侧专注工作区 + 紧凑标题工具栏（`.unifiedCompact`）：

#### CPU 监控
- 整机负载大字读数、近 60 秒平滑贝塞尔负载走势图，以及支持多列排序和实时搜索的原生 `NSTableView` 进程列表。

#### 内存监控 & 无弹窗一键释放（压力分级 + 温和整理）
- 实时展示物理内存占用、可用容量与进度条，按进程真实物理占用（`ri_phys_footprint`）排行。
- 内置无弹窗**「释放内存」**按钮：采用用户态渐进脉冲触发系统文件缓存回收与冷页压缩，回收期间播放进度条流光动效并冻结中间抖动，完成后原地平滑更新并展示净释放差值。
- 联合读取内核 `kern.memorystatus_level` 与系统内存压力档位：
  - `Normal` 档执行标准渐进回收；
  - `Warn` 档且可回收余量充足时自动启用**温和整理模式**（预算上限 85% 可回收余量、64 / 128 MB 细腻分块）；
  - 处于 `Critical` 档、可用裕量 `<= 15%`、SSD `swapouts` 增量超过 2048 页、超过 5 秒或主动取消时立即熔断并归还全部缓冲。

#### 能耗监控 & 渐进式电池续航估算
- **多源硬件功耗采集**：优先读取 AppleSMC 硬件传感器（整机功耗与电源适配器输入功率），不支持 SMC 键位时自动回退 IOKit 电源控制器遥测或电池实时放电功率；同步展示散热状态（`ProcessInfo.ThermalState`）、低电量模式、电池循环次数与健康度。
- **三阶段渐进式电池续航估算**：拔电使用电池时自动启用「初始参考系统原值 → 中位数抗脉冲 + 渐进 EMA 融合 → 稳态校准」三阶段估算，自动隔离休眠断层与瞬时尖峰；悬停可查看估算阶段、平滑均耗与系统芯片原值对比。
- **进程实时功率 & 近 1 小时累计能耗**：基于内核 `ri_energy_nj` / `ri_billed_energy` 与 `ri_pkg_idle_wkups`，展示进程实时功率（W / mW）、近 1 小时滑动窗口累计能耗（Wh / kJ）及每秒空闲唤醒次数，并配近 60 秒整机功率走势图。

#### 存储空间深度分析 & 安全空间清理
- 顶部按 APFS 口径拆解**实际占用 / 系统可清理缓存 / 严格可用空间**，提供三大模式：
  - **分类分布**：7 类常用目录聚合下钻（面包屑导航），支持**任选自定义目录深度分析**（含隐藏目录）；切换目录或重扫时取消信号实时传播至后台扫描任务。
  - **大文件排行**：Top 100 大文件与应用包排行，支持体积筛选（`≥ 50 MB` / `≥ 200 MB` / `≥ 1 GB`）与类型筛选（全部 / 安装包 / 影音 / 压缩与镜像 / 90 天未改）。
  - **安全空间清理**：按安全等级（`安全可清` / `开发缓存` / `按需确认`）自动扫描 6 大分组——**废纸篓**、**用户应用缓存**、**应用日志与崩溃报告**、**下载目录旧安装包**、**Xcode 与模拟器缓存**（DerivedData / 模拟器缓存 / DeviceSupport / Archives）、**开发包管理器缓存**（Homebrew / npm / pnpm / Yarn / Bun / pip / uv / Go / Gradle / Cargo / HuggingFace），并展示本地 Time Machine 快照摘要。
- **双模式删除 & 多重安全护栏**：
  - 支持「移入废纸篓（可恢复）」与「直接彻底删除（立即释放）」；废纸篓内文件自动走彻底清空释放空间。
  - 硬拦截核心系统路径（`/System`、`/usr`、`/bin`、`/sbin`、`/etc`、`/dev` 及系统根容器）、13 项苹果核心同步缓存（如 `CloudKit`、`com.apple.bird`、`Spotlight`、`Safari` 等，兼容 APFS 大小写不敏感路径与符号链接穿透检测），以及正在运行的 `.app` 应用包、其内部子路径与包含运行中应用的父目录。
  - 搜索过滤状态下勾选分类复选框仅作用于当前可见项；通过静默 POSIX 探测检测「完全磁盘访问权限」，零连环弹窗，前往系统设置授权切回应用后自动刷新解锁。

#### 应用级实时网速排行
- 切入视图时按需启动非 root 流式采集（通过 `/usr/bin/script` PTY 驱动 `/usr/bin/nettop`，首帧毫秒级返回、退出零孤儿进程残留），支持「仅外网 / 全部连接」范围切换。
- 兼容含逗号进程名的 CSV 解析；按 `ProcessID(pid, start)` 精确追踪会话累计流量防止 PID 复用串用；自动过滤本地回环 `lo0` 并兼容 VPN / 代理 TUN 虚拟网卡，对速率异常高于物理网卡总速率的进程自动标注 **「虚拟隧道」** 徽章。

#### CPU 守护（自动化进程防失控引擎）
- **显式名单制**：仅对用户手动添加的目标生效，绝不误伤未纳管进程。支持守护 **应用程序（`.app` / Bundle ID）** 与 **命令行 / 可执行文件**，支持从当前运行进程一键选取并自动回填路径。
- **灵活规则与动作**：可配置 CPU 阈值、检测周期、连续超标次数、统计口径（**单进程超标** / **同应用合计**）与 4 种处置动作——**仅发送提醒**、**结束（超时强杀）**、**直接强制结束**、**杀掉并重启**（支持后台拉起或自定义重启命令）。
- **稳健运行与防循环熔断**：
  - 主窗口打开时直接复用 `Monitor` 快照零重复采样；窗口关闭且有启用规则时自动切换低频轻量后台巡检（动态按规则最小周期拉长至最高 30 秒）。
  - 内置冷却期、**10 分钟滑动窗口重启熔断**（达到上限自动熔断并告警，支持手动重置）、在途动作防重入、系统休眠暂停与唤醒恢复、时钟回拨自愈，以及原生 macOS 系统通知与触发事件日志。

### 3. 统一底部详情抽屉、一键加守护与安全操作
- 点击 CPU、内存、能耗、存储或实时网速中的任意条目，底部平滑展开详情检查器（按 `Esc` 收起）：
  - **进程详情**：实时 CPU / 内存 / 能耗 / 网速、线程数、已运行时长、累计磁盘读写、所属用户、父进程、芯片架构（`Apple Silicon` / `Intel`）、可执行路径、`KERN_PROCARGS2` 完整命令行；支持访达定位、复制路径/PID、**一键加入 CPU 守护**与**安全结束进程**。
  - **存储详情**：实际磁盘分配大小、当前占比、直接子项数、创建/修改时间、路径复制、访达定位、目录进入，以及受 `StorageDeleteGuard` 保护的单条安全删除。
- **安全结束进程**：弹窗二次确认提供**正常退出**（常规桌面应用优先调用 `NSRunningApplication.terminate()` 保护未保存文档，后台/命令行进程发送 `SIGTERM`）与**强制结束**（`SIGKILL`）；自动屏蔽 `PID <= 1`、`MacTask` 自身与无权进程，发送信号前强校验微秒级启动时间戳并识别 `SZOMB` 僵尸态，防止 PID 复用误杀或超时误判。

### 4. 内置自动更新（国内加速 + 原生直连双通道）
- 自动优先通过国内 GitHub 加速通道拉取 `latest.json` 与发布包，失败无缝回退 GitHub 原生直连；应用启动延迟 8 秒后每 24 小时静默检查一次，也可随时手动触发。
- 安装前强制校验 `minimumSystemVersion` 系统版本要求、HTTPS 下载地址合法性（拒绝路径穿越与多余参数）、包体积上限、**SHA-256 摘要**、**Apple Developer ID 签名**与 **Team ID**，校验全部通过后原子替换应用包并自动重启。

---

## 安装与使用

### 方式一：下载官方公证版本（推荐）

前往 [GitHub Releases](https://github.com/yuhuotech/mactask/releases/latest) 下载最新的 `MacTask-universal-x.x.x.dmg`（或 `.zip`）：

1. 双击打开 DMG，将 **MacTask.app** 拖入「应用程序」文件夹。
2. 首次启动无需任何绕过操作（已通过 Apple Developer ID 签名与公证）。
3. 后续版本可直接在菜单栏面板、右键菜单或主窗口左下角点击 **「检查更新」** 自动升级重启。

> **系统要求**：macOS 14.0（Sonoma）及以上，原生支持 Apple Silicon（M 系列）与 Intel 芯片。

### 方式二：从源码本地构建

确保已安装 Xcode 16+（含 Swift 6 工具链）：

```bash
git clone https://github.com/yuhuotech/mactask.git
cd mactask
bash scripts/build.sh local
open build/MacTask.app
```

也可以直接用 Xcode 16+ 打开 `MacTask.xcodeproj`，选择 `MacTask` Scheme 运行调试。

---

## 快捷操作

| 操作 / 快捷键 | 行为说明 |
| :--- | :--- |
| `⌘F` | 立即聚焦右上角搜索框并全选已有关键词（跨所有工作区生效） |
| `Esc` | 搜索中清空并退出搜索；浏览列表时收起底部详情抽屉；下拉面板中关闭面板 |
| `⌘Q` | 完全退出 MacTask（含菜单栏常驻图标） |
| 关闭主窗口（`⌘W` / 红叉） | 自动隐藏程序坞图标，应用转入顶部状态栏静默驻留 |
| 左键点击状态栏 | 展开 / 收起监控下拉面板（支持全屏模式，点击外部自动收起） |
| 右键点击状态栏 | 打开原生快捷菜单（主窗口、检查/安装更新、开机自启动、退出） |
| 单击列表行 | 在底部展开对应进程 / 目录 / 大文件的详情抽屉 |
| 双击目录行 / 网速行 | 存储页下钻进入子目录；实时网速页跳转进程列表并高亮定位该 PID |
| 进程详情 →「加入 CPU 守护」 | 自动提取应用路径 / Bundle ID 预填规则编辑器，一键纳管防失控 |

---

## 指标口径与安全说明

| 指标 / 机制 | 口径与说明 |
| :--- | :--- |
| **CPU 占用率** | 整机 CPU 以全部逻辑核心为 `100%`；单进程 CPU 以单个逻辑核心为 `100%`，因此多线程进程可超过 `100%`。新启动进程需两次连续采样计算差值。 |
| **物理内存占用** | 整机内存按 `匿名页 - 可清除页 + 联动内存 + 压缩器占用` 计算（与「活动监视器」一致）；单进程内存取内核 `ri_phys_footprint`。 |
| **能耗与渐进续航** | 整机功耗按 AppleSMC → 电源控制器遥测 → 电池实时放电优先级融合；单进程功率与近 1 小时累计能耗源自内核 `ri_energy_nj` + `ri_billed_energy`；拔电续航采用三阶段平滑估算并隔离休眠断层。 |
| **存储统计与清理护栏** | 区分根卷总容量、严格可用容量与 APFS 可清理缓存；体积按实际磁盘分配字节数（allocated size）统计且不重复计入符号链接。删除前强制通过 `StorageDeleteGuard` 拦截系统路径、苹果核心同步缓存与运行中应用。 |
| **实时网速** | 顶部物理网速汇总活跃 Wi-Fi / 有线 / 蜂窝接口字节差（排除 `lo0`、VPN TUN 与点对点接口防重复统计）；应用级网速由非 root `/usr/bin/nettop` 流式增量采集并按进程唯一 `ProcessID` 隔离会话累计。 |
| **CPU 守护与权限隐私** | 全程以当前普通用户权限运行，不启用 App Sandbox 也不要求 root；CPU 守护仅作用于显式启用的名单规则并内置重启熔断；受保护系统进程仅展示基础信息且禁止越权结束；**零埋点、不上传任何本机数据**。 |

---

## 应用图标主题

MacTask 内置三套低饱和度原生 macOS 矢量图标设计稿，由零依赖 CoreGraphics 脚本 [`scripts/generate-icon.swift`](scripts/generate-icon.swift) 实时渲染生成完整 10 档分辨率 `.icns`。当前默认使用 **方案 1 · 钛灰深空岩（`slate`）**。

![MacTask 三套低饱和度图标方案对比](docs/icons/icon-candidates.png)

如需切换图标主题，可在仓库根目录一行命令重新生成（完整色值与几何规范见 [`docs/icons/README.md`](docs/icons/README.md)）：

```bash
swift scripts/generate-icon.swift slate   # 方案 1 · 钛灰深空岩（默认）
swift scripts/generate-icon.swift frost   # 方案 2 · 霜白瓷感
swift scripts/generate-icon.swift mist    # 方案 3 · 雾霭莫兰迪蓝灰
```

---

## 架构与开发

### 核心模块架构

```mermaid
flowchart LR
    UI["SwiftUI / AppKit 视图层 (Dashboard · MenuPanel · StatusBarController)"]
    State["@MainActor 状态编排 (Monitor · CPUWatchdogController · StorageAnalyzer · StorageCleaner · Updater)"]
    Core["原生采样与执行引擎"]

    UI --> State
    State --> Core

    subgraph Engines["零依赖系统引擎"]
        Sampler["SystemSampler & DarwinSysctl (Mach / sysctl / rusage)"]
        Energy["EnergyMonitor (AppleSMC / IOKit / 三阶段续航估算)"]
        Net["NetworkTraffic & ProcessNetworkMonitor (NET_RT_IFLIST2 / nettop PTY)"]
        Disk["StorageScanEngine & StorageDeleteGuard (APFS / 安全护栏 / FDA 探测)"]
        Watchdog["CPUWatchdogEngine & WatchdogExecutor (规则引擎 / 熔断 / 通知)"]
        Inspect["ProcessInspector & ProcessTerminator (proc_pidinfo / 僵尸识别 / POSIX kill)"]
        Reclaim["MemoryReclaimer (vm_allocate / 压力分级 / 温和整理熔断)"]
    end

    Core --> Sampler
    Core --> Energy
    Core --> Net
    Core --> Disk
    Core --> Watchdog
    Core --> Inspect
    Core --> Reclaim
```

### 目录结构

```text
mactask/
├── MacTask/                        # 应用源码（Swift 6 / SwiftUI / AppKit）
│   ├── MacTaskApp.swift            # 应用入口、窗口场景、动态 Dock 与菜单栏命令
│   ├── Dashboard.swift             # 主窗口侧边栏、六维工作区与紧凑工具栏搜索
│   ├── MenuPanel.swift             # 状态栏下拉监控面板（CPU/内存/存储/网速/能耗/守护）
│   ├── StatusBarController.swift   # 全屏兼容 NSPanel 控制器与右键快捷菜单
│   ├── StatusLabel.swift           # 顶部状态栏矢量环形与网速绘制
│   ├── Monitor.swift               # 共享采样调度、窗口可见性、熄屏/休眠电源管理
│   ├── SystemSampler.swift         # DarwinSysctl（ENOMEM 重试）与系统/进程底层采样
│   ├── Metrics.swift               # 进程快照模型、排序与格式化指标工具
│   ├── EnergyMonitor.swift         # AppleSMC / IOKit 功耗采集、1h 窗口与三阶段续航估算
│   ├── EnergyView.swift            # 能耗页与下拉面板能耗卡片视图
│   ├── MemoryReclaimer.swift       # 压力分级与温和整理模式用户态内存释放引擎
│   ├── StorageAnalyzer.swift       # APFS 容量拆解、自定义目录分析、大文件筛选与 FDA 探测
│   ├── StorageCleaner.swift        # 6 组安全空间清理引擎与 StorageDeleteGuard 防护护栏
│   ├── StorageView.swift           # 分类分布 / 大文件排行 / 空间清理视图
│   ├── NetworkTraffic.swift        # 物理网卡实时字节差采样
│   ├── ProcessNetworkMonitor.swift # 非 root nettop PTY 流式应用网速引擎
│   ├── NetworkView.swift           # 应用级实时网速排行视图
│   ├── CPUWatchdog.swift           # CPU 守护规则引擎、后台低频巡检、熔断与执行器
│   ├── WatchdogView.swift          # CPU 守护规则管理、进程选择器与事件历史视图
│   ├── ProcessInspector.swift      # 进程详情读取、僵尸进程检测与安全终止引擎
│   ├── ProcessTable.swift          # 原生 NSTableView 高性能进程列表
│   ├── ResourceViews.swift         # 环形图、贝塞尔走势图与通用卡片组件
│   ├── DetailInspectorView.swift   # 统一底部可折叠详情抽屉（进程 / 存储）
│   ├── Updater.swift               # 双通道自动更新、系统版本/地址/SHA-256/签名校验与原子替换
│   ├── UpdateViews.swift           # 更新状态横幅与交互组件
│   ├── LoginItemManager.swift      # SMAppService 开机自启动管理
│   └── Theme.swift                 # 浅色/深色主题色板与负载配色体系
├── MacTaskTests/                   # Swift Testing 单元测试套件（6 套件 / 55 项测试）
├── scripts/                        # 构建、签名、公证、DMG 打包、清单生成与图标脚本
├── tests/                          # 发布脚本 Python 单元测试（14 项测试）
├── docs/icons/                     # 应用图标设计规范与高清预览图
└── .github/workflows/release.yml   # GitHub Actions 自动测试、公证与发版流水线
```

### 本地验证

```bash
# 运行全部 Swift 单元测试并统计覆盖率（需在可读取本机进程的普通 macOS 会话中运行）
swift test --enable-code-coverage

# 严格代码格式化校验
swift format lint --strict -r MacTask MacTaskTests Package.swift

# 运行发布脚本 Python 单元测试
python3 -m unittest discover -s tests -v

# 本地构建并校验 MacTask.app 签名与包结构
bash scripts/build.sh local
```

<details>
<summary><strong>生产签名、公证与自动发版指南（维护者）</strong></summary>

应用以非沙盒方式直接分发，正式构建需要 **Developer ID Application** 证书与 **Apple 公证（Notarization）**。

1. **本机正式签名构建**（生成 `arm64 + x86_64` Universal 通用包，自动选择有效期最长的证书）：
   ```bash
   bash scripts/build.sh release
   ```
2. **首次初始化公证凭据与 GitHub Secrets**（通过标准输入写入 Secrets，凭据不落盘也不暴露于命令行参数）：
   ```bash
   bash scripts/setup-release-secrets.sh
   ```
3. **本机端到端发布**（构建、签名、公证、装订、生成 `.zip` / `.dmg` / `.sha256` / `latest.json` 并校验）：
   ```bash
   bash scripts/release.sh
   ```
4. **GitHub Actions 自动发版**：同步更新 `scripts/Info.plist` 和 `MacTask.xcodeproj/project.pbxproj` 中的版本号与构建号，提交并推送匹配附注标签（如 `git tag -a v0.2.13 -m "v0.2.13" && git push origin main v0.2.13`），`.github/workflows/release.yml` 将自动完成测试、公证、DMG/ZIP 校验并发布至 GitHub Releases。

</details>
