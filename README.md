<div align="center">

<img src="docs/icons/icon-1-slate.png" alt="MacTask App Icon" width="112" height="112" />

# MacTask

**轻量、克制、零第三方依赖的 macOS 原生系统监控与任务控制台**

专为 macOS 14+ 打造 · Swift 6 原生编写 · Apple Silicon & Intel 通用包 · Apple 公证分发

<p>
  <a href="https://github.com/yuhuotech/mactask/releases/latest">
    <img src="https://img.shields.io/github/v/release/yuhuotech/mactask?style=flat-square&label=Release&color=3B82F6" alt="Latest Release" />
  </a>
  <a href="https://github.com/yuhuotech/mactask/actions/workflows/release.yml">
    <img src="https://github.com/yuhuotech/mactask/actions/workflows/release.yml/badge.svg" alt="macOS Release CI" />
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

市面上许多系统监控工具要么功能臃肿、常驻高 CPU，要么依赖管理员守护进程和闭源黑盒。**MacTask** 坚持原生、透明、低侵入的设计原则：

| 设计原则 | 具体实现 |
| :--- | :--- |
| **零第三方依赖** | 100% 基于 SwiftUI、AppKit、Darwin Mach、CoreGraphics 与 `SMAppService`，无任何外部包，体积小巧、冷启迅速。 |
| **极低后台开销** | 关闭主窗口与面板后自动停止进程遍历与网速流式采集，仅保留轻量级状态栏 CPU / 网卡读写；切屏至全屏空间内置 15 秒宽限，短时切回无缝不断流。 |
| **原生交互细节** | 关闭主窗口自动隐藏程序坞图标，仅保留菜单栏常驻；下拉面板支持全屏 Space 悬浮、点击外部/Esc 自动收起并归还焦点。 |
| **安全透明克制** | 非 root 运行、零数据上报；结束进程强校验启动时间戳与二次确认；无弹窗一键释放内存内置五重安全熔断；自动更新强制验签与 SHA-256 校验。 |

---

## 核心特性

### 1. 精致状态栏与快速下拉面板
- **紧凑状态栏读数**：左侧环形实时展示整机 CPU 百分比，右侧双行等宽显示实时上传与下载速度。
- **左键下拉面板**：三环卡片（CPU / 内存 / 存储）、实时网速与 CPU 占用 Top 5 进程一览无余；点击任意指标卡片或进程即可直达主窗口对应视图或高亮定位。
- **右键原生快捷菜单**：快速打开主窗口、切换 `SMAppService` 开机自启动、手动检查更新或退出应用。
- **动态 Dock 策略**：打开主窗口时在程序坞显示图标；关闭主窗口后自动隐藏程序坞图标，仅保留顶部状态栏常驻。

### 2. 主窗口四维工作区
采用 macOS 原生半透明窄侧边栏 + 右侧专注工作区 + 紧凑标题工具栏（`.unifiedCompact`）：

- **CPU 监控**：整机负载大字读数、近 60 秒平滑贝塞尔负载走势图，以及支持多列排序和实时搜索的原生 `NSTableView` 进程列表。
- **内存监控 & 无弹窗一键释放**：
  - 实时展示物理内存占用、可用容量与进度条，按进程真实物理占用（`physical footprint`）排行。
  - 内置无弹窗**「释放内存」**按钮：采用用户态渐进式安全压力脉冲触发系统缓存清理与冷页压缩，回收期间播放进度条流光动效并冻结中间抖动，完成后原地平滑更新数字并展示实测释放差值（内置内核 `WARN` 压力、SSD `swapouts` 增量、动态预算、5 秒超时与随时取消五重熔断）。
- **存储空间分析**：
  - 按 APFS 口径拆解**实际占用 / 系统可清理缓存 / 严格可用空间**。
  - 支持 7 类常用目录聚合下钻（面包屑导航）与 **Top 100 大文件/应用包排行（≥ 50 MB）**，自动跳过符号链接避免重复统计。
  - **零弹窗权限引导**：通过静默 POSIX 探测检测「完全磁盘访问权限」，未授权时自动跳过受保护目录，避免系统弹出连环 TCC 授权弹窗，并在页面内提供一键直达系统设置引导。
- **应用级实时网速排行**：
  - 切入视图时按需启动非 root 流式采集（封装 `/usr/bin/script` PTY 驱动 `/usr/bin/nettop`，无管道阻塞延迟、退出零孤儿进程残留）。
  - 自动过滤本地回环 `lo0` 并兼容 VPN / 代理 TUN 虚拟网卡，对速率异常高于物理网卡总速率的进程自动标注 **「虚拟隧道」** 徽章。

### 3. 统一底部详情抽屉 & 安全结束进程
- 点击 CPU、内存、存储或实时网速中的任意条目，底部平滑展开详情检查器（按 `Esc` 收起）：
  - **进程详情**：实时 CPU / 内存 / 网速、线程数、已运行时长、累计磁盘读写、所属用户、父进程、芯片架构（`Apple Silicon` / `Intel`）、可执行路径、`KERN_PROCARGS2` 完整命令行，支持一键访达定位与复制路径/PID。
  - **存储详情**：实际磁盘分配大小、当前占比、直接子项数、创建/修改时间、路径复制与下钻/访达定位。
- **安全结束进程**：
  - 抽屉右上角内置「结束进程」按钮，弹出原生二次确认框提供 **正常退出**（常规桌面应用优先调用 `NSRunningApplication.terminate()` 保护未保存文档，后台与命令行进程发送 `SIGTERM`）与 **强制结束**（`SIGKILL`）。
  - 自动屏蔽系统核心进程（`PID <= 1`）、`MacTask` 自身及其他用户 / 系统受保护进程；发送信号前校验微秒级启动时间戳（`startMicros`）防止 PID 复用误杀。

### 4. 内置自动更新（国内加速 + 原生直连双通道）
- 自动优先通过国内 GitHub 加速源拉取 `latest.json` 与安装包，失败时无缝回退 GitHub 原生直连。
- 安装前强制校验 **SHA-256 摘要**、**Apple Developer ID 签名**与 **Team ID**，校验通过后原子替换应用包并自动重启。

---

## 安装与使用

### 方式一：下载官方公证版本（推荐）

前往 [GitHub Releases](https://github.com/yuhuotech/mactask/releases/latest) 下载最新的 `MacTask-universal-x.x.x.dmg`（或 `.zip`）：

1. 双击打开 DMG，将 **MacTask.app** 拖入「应用程序」文件夹。
2. 首次启动无需任何绕过操作（已通过 Apple Developer ID 签名与公证）。
3. 后续版本可直接在菜单栏面板或主窗口左下角点击 **「检查更新」** 自动升级重启。

> **系统要求**：macOS 14.0（Sonoma）及以上，原生支持 Apple Silicon（M 系列）与 Intel 芯片。

### 方式二：从源码本地构建

确保已安装 Xcode 16+（含 Swift 6 工具链）：

```bash
git clone https://github.com/yuhuotech/mactask.git
cd mactask
bash scripts/build.sh
open build/MacTask.app
```

也可以直接用 Xcode 16+ 打开 `MacTask.xcodeproj`，选择 `MacTask` Scheme 运行调试。

---

## 快捷操作

| 操作 / 快捷键 | 行为说明 |
| :--- | :--- |
| `⌘F` | 立即聚焦右上角搜索框并全选已有关键词（跨所有标签页生效） |
| `Esc` | 搜索中清空并退出搜索；浏览列表时收起底部详情抽屉；下拉面板中关闭面板 |
| `⌘Q` | 完全退出 MacTask（含菜单栏常驻图标） |
| 关闭主窗口（`⌘W` / 红叉） | 自动隐藏程序坞图标，应用转入顶部状态栏静默驻留 |
| 左键点击状态栏 | 展开 / 收起监控下拉面板（支持全屏模式，点击外部自动收起） |
| 右键点击状态栏 | 打开原生快捷菜单（主窗口、开机自启动、检查更新、退出） |
| 单击列表行 | 在底部展开对应进程 / 目录 / 大文件的详情抽屉 |
| 双击网速页应用行 | 自动跳转至进程列表并高亮定位该 PID |

---

## 指标口径与安全说明

| 指标 / 机制 | 口径与说明 |
| :--- | :--- |
| **CPU 占用率** | 整机 CPU 以全部逻辑核心为 `100%`；单进程 CPU 以单个逻辑核心为 `100%`，因此多线程进程可超过 `100%`。新启动进程需两次连续采样计算差值。 |
| **物理内存占用** | 整机内存按 `匿名页 - 可清除页 + 联动内存 + 压缩器占用` 计算（与「活动监视器」一致）；单进程内存取内核 `ri_phys_footprint`。 |
| **存储容量统计** | 区分根卷总容量、严格可用容量与 APFS 可清理缓存；目录与大文件体积统一按实际磁盘分配字节数（allocated size）统计，不重复计算符号链接。 |
| **实时网速** | 顶部物理网速汇总活跃 Wi-Fi / 有线 / 蜂窝接口字节差（排除 `lo0`、VPN TUN 与点对点接口防重复统计）；应用级网速由非 root `/usr/bin/nettop` 流式增量采集。 |
| **权限与隐私** | 以当前普通用户权限运行，不启用 App Sandbox 也不要求 root；受系统保护的进程仅展示公开基础信息且禁止越权结束；**零埋点、不上传任何本机数据**。 |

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
    State["@MainActor 状态编排 (Monitor · Updater · LoginItemManager)"]
    Core["原生采样与执行引擎"]

    UI --> State
    State --> Core

    subgraph Engines["零依赖系统引擎"]
        Sampler["SystemSampler (Mach / sysctl / rusage)"]
        Net["NetworkTraffic & ProcessNetworkMonitor (ifaddrs / nettop)"]
        Disk["StorageAnalyzer (APFS / FileManager / FDA Probe)"]
        Inspect["ProcessInspector & ProcessTerminator (proc_pidinfo / POSIX kill)"]
        Reclaim["MemoryReclaimer (vm_allocate / Pressure & Swap Guards)"]
    end

    Core --> Sampler
    Core --> Net
    Core --> Disk
    Core --> Inspect
    Core --> Reclaim
```

### 目录结构

```text
mactask/
├── MacTask/                     # 应用源码（Swift 6 / SwiftUI / AppKit）
│   ├── MacTaskApp.swift         # 应用入口、窗口场景与菜单栏命令
│   ├── Dashboard.swift          # 主窗口侧边栏、四维工作区与紧凑工具栏搜索
│   ├── MenuPanel.swift          # 状态栏下拉监控面板
│   ├── StatusBarController.swift# 全屏兼容 NSPanel 控制器与右键快捷菜单
│   ├── StatusLabel.swift        # 顶部状态栏矢量绘制
│   ├── Monitor.swift            # 共享采样调度、窗口可见性与宽限管理
│   ├── SystemSampler.swift      # CPU / 内存 / 磁盘 / 进程底层采集
│   ├── MemoryReclaimer.swift    # 五重熔断用户态内存释放引擎
│   ├── StorageAnalyzer.swift    # APFS 容量拆解、目录扫描与静默 FDA 探测
│   ├── ProcessNetworkMonitor.swift # 非 root nettop PTY 流式应用网速引擎
│   ├── ProcessInspector.swift   # 进程详情读取与安全终止引擎
│   ├── DetailInspectorView.swift# 统一底部可折叠详情抽屉
│   ├── Updater.swift            # 双通道自动更新、验签与原子替换引擎
│   ├── LoginItemManager.swift   # SMAppService 开机自启动管理
│   └── Theme.swift              # 浅色/深色主题色板与曲线数学工具
├── MacTaskTests/                # Swift Testing 单元测试套件
├── scripts/                     # 构建、签名、公证、DMG 打包与图标生成脚本
├── tests/                       # 发布脚本 Python 单元测试
├── docs/icons/                  # 应用图标设计规范与高清预览图
└── .github/workflows/release.yml# GitHub Actions 自动测试、公证与发版流水线
```

### 本地验证

```bash
# 运行全部 Swift 单元测试（需在可读取本机进程的普通 macOS 会话中运行）
swift test

# 严格代码格式化校验
swift format lint --strict -r MacTask MacTaskTests Package.swift

# 运行发布脚本单元测试
python3 -m unittest discover -s tests -v
```

<details>
<summary><strong>生产签名、公证与自动发版指南（维护者）</strong></summary>

应用以非沙盒方式直接分发，正式构建需要 **Developer ID Application** 证书与 **Apple 公证（Notarization）**。

1. **本机正式签名构建**（生成 `arm64 + x86_64` Universal 通用包，自动选择有效期最长的证书）：
   ```bash
   bash scripts/build.sh release
   ```
2. **首次初始化公证凭据与 GitHub Secrets**（交互式写入本机钥匙串与仓库 Secrets，凭据不落盘）：
   ```bash
   bash scripts/setup-release-secrets.sh
   ```
3. **本机端到端发布**（构建、签名、公证、装订、生成 `.zip` / `.dmg` / `.sha256` / `latest.json` 并校验）：
   ```bash
   bash scripts/release.sh
   ```
4. **GitHub Actions 自动发版**：同步更新 `scripts/Info.plist` 和 `MacTask.xcodeproj/project.pbxproj` 中的版本号，提交并推送匹配标签（如 `git tag v0.2.8 && git push origin main v0.2.8`），`.github/workflows/release.yml` 将自动完成测试、公证并发布至 GitHub Releases。

</details>
