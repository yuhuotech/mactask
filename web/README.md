# MacTask 官网 (`web/`)

MacTask 官方宣传与下载站点，采用零第三方依赖的原生 HTML / CSS / ES Module 构建，内置高还原度交互式 macOS 状态栏下拉面板与六维主窗口工作台，并自动对接 GitHub Latest Release 与国内加速下载通道。

## 动态版本号机制（零人工维护）

官网**不写死任何版本号**，每次发布新 tag 后会自动同步显示最新版本号与安装包体积：

1. **运行期实时同步**：优先请求同源 [`/api/latest-release`](../api/latest-release.js)（Vercel 边缘 CDN 缓存 5 分钟，国内直连免限流），并按序自动回退到 GitHub Releases API 与国内加速通道的 `latest.json`。
2. **构建期自动兜底**：Vercel 部署时通过 `node scripts/sync-web-version.mjs` 自动从 `scripts/Info.plist` 生成 `web/version.json`，即便全网离线仍与代码版本一致。

## 本地预览

```bash
python3 -m http.server 4173 --directory web
# 打开 http://127.0.0.1:4173
```

## Vercel 自动部署

仓库已同时提供根目录 [`vercel.json`](../vercel.json) 与 [`web/vercel.json`](./vercel.json)，支持两种导入方式零配置自动部署：

1. **推荐（默认根目录）**：在 Vercel 中点击 **Add New Project** 导入 `yuhuotech/mactask`，无需修改 Root Directory / Build Command，根目录 `vercel.json` 已自动将输出目录指向 `web/`。
2. **指定子目录**：也可在 Vercel Project Settings → **Root Directory** 设为 `web`，将自动读取 `web/vercel.json`。

此后每次推送至 `main` 分支都会触发 Vercel 自动生产部署，PR 自动生成 Preview 预览链接。

## 运行前端逻辑单元测试

```bash
node --test --experimental-test-coverage tests/test_web_site.mjs
```
