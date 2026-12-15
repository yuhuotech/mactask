# MacTask

适用于 macOS 14 及以上的只读任务控制台。主窗口采用左侧半透明原生导航栏（CPU、内存、存储、实时网速）与右侧专注工作区：支持按 CPU/内存排序的进程列表、存储空间分类下钻与大文件排行（含零弹窗完全磁盘访问权限引导）、应用级实时网速动态排行，以及可折叠的底部详情检查器；菜单栏面板显示概览与 CPU 占用最高的 5 个可读进程。使用 Swift 6、SwiftUI 和 AppKit，无第三方依赖。应用标识符为 `com.yuhuo.mactask`。

## 本地运行

在项目根目录使用带 macOS SDK 的 Swift 6 工具链构建当前架构的应用包。

```sh
bash scripts/build.sh
open build/MacTask.app
```

默认构建使用本地临时签名，仅供本机开发试用。也可以用 Xcode 16 或更高版本打开 `MacTask.xcodeproj`，选择 MacTask 方案运行。

## 生产构建与发布

应用以非沙盒方式直接分发，需要 **Developer ID Application** 证书签名和 **Apple 公证（Notarization）**。

1. **仅在本机执行正式签名构建**（生成 `arm64 + x86_64` Universal 通用包，自动选择有效期最长的 `Developer ID Application` 证书）：

```sh
bash scripts/build.sh release
```

2. **首次初始化公证凭据与 GitHub Secrets**（交互式写入本机 `notarytool` Profile 与仓库 Secrets，凭据不落盘）：

```sh
bash scripts/setup-release-secrets.sh
```

3. **本机完整发布**（构建、Developer ID 签名、公证、装订、生成 `.zip`/`.dmg`/`.sha256` 并端到端验收）：

```sh
bash scripts/release.sh
```

4. **GitHub Actions 自动发布**：先同步更新 `scripts/Info.plist` 和 `MacTask.xcodeproj/project.pbxproj` 中的版本号，提交后推送匹配标签（如 `git tag v0.2.0 && git push origin v0.2.0`），`.github/workflows/release.yml` 会自动测试、签名、公证并发布到 GitHub Release。

## 使用

- 默认按 CPU 降序。在左侧导航栏切换 CPU、内存、存储或实时网速视图；点击进程列表列名可切换排序方向，点击任意进程、目录或大文件可在底部展开详情检查器（支持定位、复制路径/PID，按 Esc 收起）。
- 按 ⌘F 搜索进程名或 PID，按 Esc 清空。点击菜单栏面板中的进程可在主窗口定位。
- 关闭主窗口后自动隐藏程序坞图标，仅保留顶部菜单栏常驻入口；从菜单栏重新打开主窗口时自动恢复程序坞图标并在当前桌面弹出。左键点击状态栏展开监控面板（兼容全屏模式、点击外部自动收起并归还焦点），右键状态栏打开快捷菜单（含开机自动启动、检查更新与退出）。按 ⌘Q 或选择「退出 MacTask」完全退出。
- 菜单栏每秒更新一次。圆环中的数字是整机 CPU 占用率，右侧上排显示上传、下排显示下载。主窗口和下拉面板的「实时网速」同步显示上行和下行速度，单位为字节每秒，每 1024 进一级。
- 主窗口或面板可见时每 2 秒刷新进程和系统概览，存储容量每 30 秒刷新。两处都隐藏时只采集菜单栏所需的 CPU 和网速。存储目录分析与应用网速流式采集仅在切入对应视图时按需启动，切走或关闭窗口立即停止。睡眠时暂停采集，唤醒后重新计算。
- 内置自动更新：优先通过国内 GitHub 加速源检查 `latest.json` 并下载更新包，失败自动回退到 GitHub 原生直连；下载后强制校验 SHA-256 与 Apple Developer ID 签名及 Team ID，校验通过后自动替换应用并重启。

## 如何解读数值

整机 CPU 以所有逻辑核心为 100%，进程 CPU 以单个逻辑核心为 100%，因此多线程进程可超过 100%。新进程需要两次连续采样才能计算 CPU。

网速按活跃 Wi-Fi、有线及蜂窝网络接口的收发字节差计算，包含局域网流量。排除回环、VPN 虚拟隧道和点对点接口，避免重复计算。首次采样或读取失败时显示「—」。

整机内存按匿名页扣除可清除页，再加联动内存与压缩器实际占用估算。进程内存使用系统提供的 physical footprint。存储按根卷总容量、严格可用容量和系统可清理缓存拆解展示，分类与大文件统计采用实际磁盘分配字节数（allocated size），并在未授予「完全磁盘访问权限」时自动跳过受保护目录以避免系统连续弹窗。应用级实时网速在视图激活时通过系统自带 `/usr/bin/nettop` 非 root 流式增量采集（自动过滤本地 `lo0` 回环并兼容代理虚拟隧道，对虚拟隧道进程标注「虚拟隧道」徽章）。应用图标设计规范与备选低饱和度方案保存在 [`docs/icons/README.md`](docs/icons/README.md)。

应用在当前用户权限下运行，未启用 App Sandbox，不要求管理员权限。受系统保护的进程仍可能只显示名称和 PID，缺失的指标显示为「—」。应用不上传进程信息，不提供结束进程或清理磁盘操作。

## 验证

```sh
swift test
swift format lint --strict -r MacTask MacTaskTests Package.swift
```

测试包含本机真实采集，需在能读取其他进程的普通 macOS 用户会话中运行。
