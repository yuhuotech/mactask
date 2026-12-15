# MacTask 应用图标设计稿与切换指南

MacTask 采用低饱和度原生 macOS 视觉语言：标准 1024×1024 安全边距（824×824 圆角矩形，圆角半径 185pt）、78% 环形仪表弧与视觉居中的几何 `M` 脉冲波形。所有图标均由零依赖原生 CoreGraphics 脚本 [`scripts/generate-icon.swift`](../../scripts/generate-icon.swift) 实时矢量生成。

![MacTask 三套低饱和度图标对比](icon-candidates.png)

## 配色方案参数

当前线上默认采用 **方案 1（`slate` · 钛灰深空岩）**，同时完整保留方案 2 与方案 3 供随时切换：

| 方案 ID | 名称 | 背景渐变 | 顶部柔光 / 内高光描边 | 进度环渐变 | 底轨 | 脉冲 M 主色 / 投影 | 预览 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `slate`（当前） | 方案 1 · 钛灰深空岩 | `#323842` → `#1C2028` | `#88B0DC` 12% / `#FFFFFF` 16%→3% | `#88B0DC` → `#5B86B8` | `#FFFFFF` 9% | `#F0F4F8` / `#000000` 34% | [`icon-1-slate.png`](icon-1-slate.png) |
| `frost` | 方案 2 · 霜白瓷感 | `#FFFFFF` → `#E8EDF3` | `#FFFFFF` 22% / `#FFFFFF` 95% → `#000000` 8% | `#6D96C7` → `#4770A3` | `#1E293B` 8.5% | `#283241` / `#1E293B` 12% | [`icon-2-frost.png`](icon-2-frost.png) |
| `mist` | 方案 3 · 雾霭莫兰迪蓝灰 | `#41536B` → `#273548` | `#A6C4E0` 14% / `#FFFFFF` 20%→4% | `#B8D0E8` → `#88ABC9` | `#FFFFFF` 12% | `#F6F8FB` / `#0F172A` 30% | [`icon-3-mist.png`](icon-3-mist.png) |

## 统一矢量几何规范（1024×1024 坐标系）

- **安全边距与圆角底板**：`CGRect(x: 100, y: 100, width: 824, height: 824)`，圆角半径 `185pt`，外投影 `(0, -18)` / blur `34` / `#000000` 24%。
- **内高光描边**：内缩 `4pt`，线宽 `8pt`，自顶向下线性渐变。
- **环形仪表**：圆心 `(512, 512)`，半径 `264pt`，线宽 `42pt`，从 12 点方向顺时针绘制 `78%` 圆头进度弧。
- **M 脉冲波形（视觉居中）**：线宽 `40pt`（圆头圆拐），关键点 `(336,484) → (388,484) → (445,616) → (512,386) → (579,616) → (636,484) → (688,484)`。

## 一键切换图标

在仓库根目录执行以下命令即可直接重新生成 10 档全分辨率 `MacTask/AppIcon.icns`：

```bash
# 切换为方案 1 · 钛灰深空岩（默认）
swift scripts/generate-icon.swift slate

# 切换为方案 2 · 霜白瓷感
swift scripts/generate-icon.swift frost

# 切换为方案 3 · 雾霭莫兰迪蓝灰
swift scripts/generate-icon.swift mist

# 重新导出本目录下的三套高清预览图
swift scripts/generate-icon.swift preview docs/icons
```
