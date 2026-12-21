// MacTask 官网核心纯逻辑模块（Release 解析、国内加速通道、格式化、贝塞尔曲线与交互遥测模拟）

export const REPO_SLUG = "yuhuotech/mactask";
export const GITHUB_REPO_URL = `https://github.com/${REPO_SLUG}`;
export const GITHUB_RELEASES_API = `https://api.github.com/repos/${REPO_SLUG}/releases/latest`;
export const GITHUB_RELEASES_PAGE = `${GITHUB_REPO_URL}/releases/latest`;
export const LATEST_MANIFEST_URL = `${GITHUB_REPO_URL}/releases/latest/download/latest.json`;

// 不写死具体版本号；未拉取到前默认指向 GitHub Releases 最新页，避免版本滞后或遗忘更新。
export const EMPTY_RELEASE = Object.freeze({
  tag: null,
  version: null,
  publishedAt: null,
  dmgName: "MacTask.dmg",
  dmgUrl: GITHUB_RELEASES_PAGE,
  dmgSize: null,
  zipName: "MacTask.zip",
  zipUrl: GITHUB_RELEASES_PAGE,
  zipSize: null,
  releaseUrl: GITHUB_RELEASES_PAGE,
  isLive: false,
});

// 运行期多源自动探测顺序：Vercel 边缘缓存接口 -> GitHub API -> 国内加速 latest.json -> 构建期 Info.plist 兜底
export const RELEASE_FETCH_ENDPOINTS = Object.freeze([
  Object.freeze({ url: "/api/latest-release", headers: { Accept: "application/json" }, live: true }),
  Object.freeze({
    url: GITHUB_RELEASES_API,
    headers: { Accept: "application/vnd.github+json" },
    live: true,
  }),
  Object.freeze({
    url: `https://gh-proxy.com/${LATEST_MANIFEST_URL}`,
    headers: { Accept: "application/json" },
    live: true,
  }),
  Object.freeze({
    url: `https://ghfast.top/${LATEST_MANIFEST_URL}`,
    headers: { Accept: "application/json" },
    live: true,
  }),
  Object.freeze({ url: "./version.json", headers: { Accept: "application/json" }, live: false }),
]);

// 与 MacTask/Updater.swift 内置下载源保持一致
export const DOWNLOAD_MIRRORS = Object.freeze([
  Object.freeze({
    id: "github",
    label: "GitHub 直连",
    hint: "海外网络与直连推荐",
    prefix: "",
  }),
  Object.freeze({
    id: "gh-proxy",
    label: "国内加速源 1",
    hint: "gh-proxy.com 加速通道",
    prefix: "https://gh-proxy.com/",
  }),
  Object.freeze({
    id: "ghfast",
    label: "国内加速源 2",
    hint: "ghfast.top 加速通道",
    prefix: "https://ghfast.top/",
  }),
  Object.freeze({
    id: "cdn-gh-proxy",
    label: "国内加速源 3",
    hint: "cdn.gh-proxy.com 加速通道",
    prefix: "https://cdn.gh-proxy.com/",
  }),
]);

export const ICON_THEMES = Object.freeze([
  Object.freeze({
    id: "slate",
    badge: "默认主题",
    name: "钛灰深空岩",
    subtitle: "Slate Obsidian",
    description: "深邃钛灰磨砂底板配晴空蓝环形脉冲，与 macOS 深色菜单栏及 Pro 硬件质感浑然一体。",
    iconSrc: "./assets/icons/icon-1-slate.png",
    command: "swift scripts/generate-icon.swift slate",
    swatches: ["#1C2028", "#4F9CF9", "#E8EEF7"],
    surfaceTone: "dark",
  }),
  Object.freeze({
    id: "frost",
    badge: "浅色适配",
    name: "霜白瓷感",
    subtitle: "Frost Porcelain",
    description: "温和低反射霜白陶釉质感，深靛脉冲折线配冷蓝刻度环，在浅色桌面上清透克制。",
    iconSrc: "./assets/icons/icon-2-frost.png",
    command: "swift scripts/generate-icon.swift frost",
    swatches: ["#F1F4F8", "#4873AD", "#1D2838"],
    surfaceTone: "light",
  }),
  Object.freeze({
    id: "mist",
    badge: "低饱和度",
    name: "雾霭莫兰迪蓝灰",
    subtitle: "Mist Morandi",
    description: "冷静雾蓝灰底调叠加柔和天青环弧，长久驻留程序坞与访达依旧视觉零疲劳。",
    iconSrc: "./assets/icons/icon-3-mist.png",
    command: "swift scripts/generate-icon.swift mist",
    swatches: ["#253244", "#8DB4DB", "#EDF3FA"],
    surfaceTone: "dark",
  }),
]);

export function normalizeVersion(raw) {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim().replace(/^[vV]/, "");
  return /^\d+\.\d+\.\d+$/.test(trimmed) ? trimmed : null;
}

export function isTrustedReleaseAssetUrl(rawUrl) {
  if (typeof rawUrl !== "string" || !rawUrl) return false;
  try {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== "https:") return false;
    if (parsed.hostname !== "github.com") return false;
    return parsed.pathname.startsWith(`/${REPO_SLUG}/releases/download/`);
  } catch {
    return false;
  }
}

export function resolveDownloadUrl(rawUrl, mirrorId = "github") {
  if (!isTrustedReleaseAssetUrl(rawUrl)) {
    return GITHUB_RELEASES_PAGE;
  }
  const mirror = DOWNLOAD_MIRRORS.find((item) => item.id === mirrorId);
  if (!mirror || !mirror.prefix) return rawUrl;
  return `${mirror.prefix}${rawUrl}`;
}

export function formatDateISO(rawDate) {
  if (typeof rawDate !== "string" || rawDate.length < 10) return null;
  const matched = rawDate.match(/^(\d{4}-\d{2}-\d{2})/);
  return matched ? matched[1] : null;
}

export function parseGithubRelease(payload) {
  if (!payload || typeof payload !== "object") {
    return null;
  }
  const tag = typeof payload.tag_name === "string" ? payload.tag_name.trim() : "";
  const version = normalizeVersion(tag);
  if (!version) {
    return null;
  }

  const assets = Array.isArray(payload.assets) ? payload.assets : [];
  const dmgAsset = assets.find(
    (item) =>
      item &&
      typeof item.name === "string" &&
      item.name.endsWith(".dmg") &&
      isTrustedReleaseAssetUrl(item.browser_download_url)
  );
  const zipAsset = assets.find(
    (item) =>
      item &&
      typeof item.name === "string" &&
      item.name.endsWith(".zip") &&
      isTrustedReleaseAssetUrl(item.browser_download_url)
  );

  const canonicalTag = `v${version}`;
  const fallbackDmgName = `MacTask-universal-${version}.dmg`;
  const fallbackZipName = `MacTask-universal-${version}.zip`;

  return {
    tag: canonicalTag,
    version,
    publishedAt: formatDateISO(payload.published_at),
    dmgName: dmgAsset ? dmgAsset.name : fallbackDmgName,
    dmgUrl: dmgAsset
      ? dmgAsset.browser_download_url
      : `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackDmgName}`,
    dmgSize: dmgAsset && Number.isFinite(dmgAsset.size) && dmgAsset.size > 0 ? dmgAsset.size : null,
    zipName: zipAsset ? zipAsset.name : fallbackZipName,
    zipUrl: zipAsset
      ? zipAsset.browser_download_url
      : `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackZipName}`,
    zipSize: zipAsset && Number.isFinite(zipAsset.size) && zipAsset.size > 0 ? zipAsset.size : null,
    releaseUrl:
      typeof payload.html_url === "string" && payload.html_url.startsWith(GITHUB_REPO_URL)
        ? payload.html_url
        : `${GITHUB_REPO_URL}/releases/tag/${canonicalTag}`,
    isLive: true,
  };
}

export function parseLatestManifest(payload, isLive = true) {
  if (!payload || typeof payload !== "object") {
    return null;
  }
  const version = normalizeVersion(payload.version ?? payload.tag);
  if (!version) {
    return null;
  }
  const canonicalTag = `v${version}`;
  const archive = payload.archive && typeof payload.archive === "object" ? payload.archive : null;
  const fallbackDmgName = `MacTask-universal-${version}.dmg`;
  const fallbackZipName = `MacTask-universal-${version}.zip`;
  const zipUrl =
    archive && isTrustedReleaseAssetUrl(archive.url)
      ? archive.url
      : `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackZipName}`;
  const zipName =
    archive && typeof archive.name === "string" && archive.name.endsWith(".zip")
      ? archive.name
      : fallbackZipName;
  const zipSize =
    archive && Number.isFinite(archive.size) && archive.size > 0 ? archive.size : null;

  return {
    tag: canonicalTag,
    version,
    publishedAt: formatDateISO(payload.publishedAt),
    dmgName: fallbackDmgName,
    dmgUrl: `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackDmgName}`,
    dmgSize: null,
    zipName,
    zipUrl,
    zipSize,
    releaseUrl:
      typeof payload.releaseURL === "string" && payload.releaseURL.startsWith(GITHUB_REPO_URL)
        ? payload.releaseURL
        : `${GITHUB_REPO_URL}/releases/tag/${canonicalTag}`,
    isLive: isLive && payload.source !== "info-plist",
  };
}

// 统一解析 GitHub Releases API、/api/latest-release、latest.json 与构建期 version.json
export function parseReleasePayload(payload, isLive = true) {
  if (!payload || typeof payload !== "object") return null;
  if (typeof payload.tag_name === "string") {
    return parseGithubRelease(payload);
  }
  if (typeof payload.dmgUrl === "string" && typeof payload.version === "string") {
    const version = normalizeVersion(payload.version);
    if (!version) return null;
    const canonicalTag = `v${version}`;
    const fallbackDmgName = `MacTask-universal-${version}.dmg`;
    const fallbackZipName = `MacTask-universal-${version}.zip`;
    return {
      tag: canonicalTag,
      version,
      publishedAt: formatDateISO(payload.publishedAt),
      dmgName:
        typeof payload.dmgName === "string" && payload.dmgName.endsWith(".dmg")
          ? payload.dmgName
          : fallbackDmgName,
      dmgUrl: isTrustedReleaseAssetUrl(payload.dmgUrl)
        ? payload.dmgUrl
        : `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackDmgName}`,
      dmgSize: Number.isFinite(payload.dmgSize) && payload.dmgSize > 0 ? payload.dmgSize : null,
      zipName:
        typeof payload.zipName === "string" && payload.zipName.endsWith(".zip")
          ? payload.zipName
          : fallbackZipName,
      zipUrl: isTrustedReleaseAssetUrl(payload.zipUrl)
        ? payload.zipUrl
        : `${GITHUB_REPO_URL}/releases/download/${canonicalTag}/${fallbackZipName}`,
      zipSize: Number.isFinite(payload.zipSize) && payload.zipSize > 0 ? payload.zipSize : null,
      releaseUrl:
        typeof payload.releaseUrl === "string" && payload.releaseUrl.startsWith(GITHUB_REPO_URL)
          ? payload.releaseUrl
          : `${GITHUB_REPO_URL}/releases/tag/${canonicalTag}`,
      isLive,
    };
  }
  return parseLatestManifest(payload, isLive);
}

export function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes < 0) return "—";
  if (bytes === 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  const digits = unit === 0 || value >= 100 ? 0 : 1;
  return `${value.toFixed(digits)} ${units[unit]}`;
}

export function formatSpeed(bytesPerSec) {
  if (!Number.isFinite(bytesPerSec) || bytesPerSec < 0) return "—";
  const units = ["B/s", "K/s", "M/s", "G/s"];
  let value = bytesPerSec;
  let unit = 0;
  while (Math.round(value) >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  const digits = unit === 0 || value >= 100 ? 0 : 1;
  return `${value.toFixed(digits)} ${units[unit]}`;
}

export function formatPower(watts) {
  if (!Number.isFinite(watts) || watts < 0) return "—";
  if (watts >= 100) return `${Math.round(watts)} W`;
  return `${watts.toFixed(1)} W`;
}

export function formatRuntime(minutes) {
  if (!Number.isFinite(minutes) || minutes <= 0) return "—";
  const total = Math.round(minutes);
  const h = Math.floor(total / 60);
  const m = total % 60;
  if (h <= 0) return `${m}m`;
  return m > 0 ? `${h}h ${m}m` : `${h}h`;
}

export function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

// 与 MacTask/Theme.swift 的 SparklineMath.smoothPath 一致：中点二次贝塞尔平滑折线
export function buildSmoothPath(values, width, height, maxValue = 100, insetX = 6, insetY = 6) {
  if (!Array.isArray(values) || values.length < 2 || maxValue <= 0) {
    return { linePath: "", areaPath: "", points: [], lastPoint: null };
  }
  const usableW = Math.max(1, width - insetX * 2);
  const usableH = Math.max(1, height - insetY * 2);
  const points = values.map((val, idx) => {
    const xRatio = idx / (values.length - 1);
    const yRatio = clamp(val / maxValue, 0, 1);
    return {
      x: Number((insetX + usableW * xRatio).toFixed(2)),
      y: Number((insetY + usableH * (1 - yRatio)).toFixed(2)),
    };
  });

  let linePath = `M ${points[0].x} ${points[0].y}`;
  if (points.length === 2) {
    linePath += ` L ${points[1].x} ${points[1].y}`;
  } else {
    for (let i = 1; i < points.length - 1; i += 1) {
      const curr = points[i];
      const next = points[i + 1];
      const midX = Number(((curr.x + next.x) / 2).toFixed(2));
      const midY = Number(((curr.y + next.y) / 2).toFixed(2));
      linePath += ` Q ${curr.x} ${curr.y} ${midX} ${midY}`;
    }
    const last = points[points.length - 1];
    linePath += ` L ${last.x} ${last.y}`;
  }

  const first = points[0];
  const last = points[points.length - 1];
  const areaPath = `${linePath} L ${last.x} ${height} L ${first.x} ${height} Z`;
  return { linePath, areaPath, points, lastPoint: last };
}

export function createInitialTelemetry() {
  return {
    cpu: 11.4,
    cpuHistory: [
      8.2, 9.5, 10.1, 12.6, 11.2, 13.8, 15.4, 14.1, 12.0, 10.4, 9.8, 11.6, 14.2, 16.0, 13.9,
      12.4, 11.1, 10.6, 12.8, 13.4, 11.9, 10.2, 11.0, 11.4,
    ],
    memoryUsedGB: 21.8,
    memoryTotalGB: 36.0,
    memoryReclaimDeltaGB: null,
    diskUsedGB: 618,
    diskTotalGB: 1000,
    diskPurgeableGB: 46,
    uploadBytes: 18400,
    downloadBytes: 248600,
    systemWatts: 8.4,
    energyHistory: [
      7.2, 7.6, 8.1, 9.4, 8.8, 10.2, 11.1, 9.9, 8.6, 7.8, 7.5, 8.2, 9.3, 10.5, 9.4, 8.5, 8.1,
      7.9, 8.9, 9.2, 8.7, 8.0, 8.3, 8.4,
    ],
    batteryPercent: 86,
    runtimeMinutes: 1010,
    thermalState: "散热正常",
    processes: [
      {
        pid: 4128,
        name: "Xcode",
        category: "app",
        badge: "XC",
        color: "#4F9CF9",
        cpu: 18.4,
        memoryGB: 4.8,
        energy1hWh: 1.84,
        energyWatts: 2.15,
        wakeups: 42,
        downBytes: 84200,
        upBytes: 9100,
        sessionBytes: 412 * 1024 * 1024,
        virtualTunnel: false,
        path: "/Applications/Xcode.app",
        arch: "Apple Silicon",
        threads: 48,
        uptime: "3 小时 24 分",
      },
      {
        pid: 2041,
        name: "Cursor Helper",
        category: "app",
        badge: "CR",
        color: "#9B82FF",
        cpu: 9.6,
        memoryGB: 3.1,
        energy1hWh: 1.12,
        energyWatts: 1.08,
        wakeups: 28,
        downBytes: 126400,
        upBytes: 6800,
        sessionBytes: 684 * 1024 * 1024,
        virtualTunnel: true,
        path: "/Applications/Cursor.app",
        arch: "Apple Silicon",
        threads: 31,
        uptime: "5 小时 12 分",
      },
      {
        pid: 1894,
        name: "Safari",
        category: "app",
        badge: "SF",
        color: "#38BDF8",
        cpu: 6.2,
        memoryGB: 2.6,
        energy1hWh: 0.78,
        energyWatts: 0.64,
        wakeups: 19,
        downBytes: 34200,
        upBytes: 2100,
        sessionBytes: 1.24 * 1024 * 1024 * 1024,
        virtualTunnel: false,
        path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
        arch: "Apple Silicon",
        threads: 24,
        uptime: "6 小时 08 分",
      },
      {
        pid: 928,
        name: "Ghostty",
        category: "cli",
        badge: "GT",
        color: "#2DD4BF",
        cpu: 3.1,
        memoryGB: 0.62,
        energy1hWh: 0.31,
        energyWatts: 0.24,
        wakeups: 11,
        downBytes: 3800,
        upBytes: 420,
        sessionBytes: 18 * 1024 * 1024,
        virtualTunnel: false,
        path: "/Applications/Ghostty.app",
        arch: "Apple Silicon",
        threads: 12,
        uptime: "8 小时 45 分",
      },
      {
        pid: 5120,
        name: "Figma",
        category: "app",
        badge: "FG",
        color: "#FB923C",
        cpu: 2.7,
        memoryGB: 1.9,
        energy1hWh: 0.54,
        energyWatts: 0.42,
        wakeups: 15,
        downBytes: 21400,
        upBytes: 1300,
        sessionBytes: 256 * 1024 * 1024,
        virtualTunnel: false,
        path: "/Applications/Figma.app",
        arch: "Apple Silicon",
        threads: 22,
        uptime: "2 小时 16 分",
      },
      {
        pid: 7829,
        name: "MacTask",
        category: "app",
        badge: "MT",
        color: "#34D399",
        cpu: 0.9,
        memoryGB: 0.04,
        energy1hWh: 0.04,
        energyWatts: 0.02,
        wakeups: 1.2,
        downBytes: 0,
        upBytes: 0,
        sessionBytes: 24 * 1024,
        virtualTunnel: false,
        path: "/Applications/MacTask.app",
        arch: "Apple Silicon",
        threads: 6,
        uptime: "12 小时 04 分",
      },
    ],
    storageCategories: [
      { name: "应用程序与组件", path: "/Applications", sizeGB: 128.4, color: "#4F9CF9", safeTag: "系统托管" },
      { name: "开发构建与模拟器", path: "~/Library/Developer", sizeGB: 104.2, color: "#9B82FF", safeTag: "开发缓存" },
      { name: "文稿与媒体资料库", path: "~/Documents", sizeGB: 186.8, color: "#2DD4BF", safeTag: "用户数据" },
      { name: "用户应用缓存与日志", path: "~/Library/Caches", sizeGB: 24.6, color: "#34D399", safeTag: "安全可清" },
      { name: "下载目录旧安装包", path: "~/Downloads", sizeGB: 18.2, color: "#FB923C", safeTag: "按需确认" },
      { name: "废纸篓", path: "~/.Trash", sizeGB: 6.4, color: "#F87171", safeTag: "安全可清" },
    ],
    watchdogRules: [
      {
        name: "Cursor Helper",
        target: "/Applications/Cursor.app",
        condition: "CPU ≥ 120% · 每 1 分钟 · 连续 30 次 · 单进程",
        action: "杀掉并重启（后台拉起）",
        status: "监控中",
        currentCPU: 9.6,
        hits: 0,
        maxHits: 30,
        restarts: "0 / 3（10m 熔断）",
        enabled: true,
      },
      {
        name: "mds_stores 索引失控提醒",
        target: "/System/Library/Frameworks/CoreServices.framework/.../mds_stores",
        condition: "CPU ≥ 180% · 每 30 秒 · 连续 20 次 · 单进程",
        action: "仅发送系统通知提醒",
        status: "监控中",
        currentCPU: 1.2,
        hits: 0,
        maxHits: 20,
        restarts: "仅提醒模式",
        enabled: true,
      },
    ],
  };
}

export function stepTelemetry(state, rng = Math.random) {
  const jitter = (scale) => (rng() - 0.5) * 2 * scale;
  const nextCpu = Number(clamp(state.cpu + jitter(2.4), 5.2, 34.0).toFixed(1));
  const nextWatts = Number(clamp(state.systemWatts + jitter(1.1), 5.8, 18.6).toFixed(1));
  const nextMem = Number(
    clamp(state.memoryUsedGB + jitter(0.18), 14.5, state.memoryTotalGB - 4.0).toFixed(1)
  );
  const nextUp = Math.max(800, Math.round(state.uploadBytes + jitter(11000)));
  const nextDown = Math.max(4200, Math.round(state.downloadBytes + jitter(165000)));
  const nextRuntime = Math.round(clamp(1060 - (nextWatts - 7.0) * 32, 620, 1220));

  const nextProcesses = state.processes.map((proc) => {
    const isSelf = proc.name === "MacTask";
    const cpuDelta = isSelf ? jitter(0.15) : jitter(proc.cpu * 0.18 + 0.6);
    const cpu = Number(clamp(proc.cpu + cpuDelta, isSelf ? 0.6 : 0.4, isSelf ? 1.2 : 68.0).toFixed(1));
    const energyWatts = Number(clamp(proc.energyWatts + jitter(isSelf ? 0.005 : 0.12), 0.01, 6.0).toFixed(2));
    const downBytes = isSelf ? 0 : Math.max(0, Math.round(proc.downBytes + jitter(proc.downBytes * 0.35 + 1500)));
    const upBytes = isSelf ? 0 : Math.max(0, Math.round(proc.upBytes + jitter(proc.upBytes * 0.35 + 400)));
    return {
      ...proc,
      cpu,
      energyWatts,
      downBytes,
      upBytes,
      sessionBytes: proc.sessionBytes + downBytes + upBytes,
    };
  });

  const cursorProc = nextProcesses.find((p) => p.name === "Cursor Helper");
  const nextWatchdogRules = state.watchdogRules.map((rule, idx) =>
    idx === 0 && cursorProc ? { ...rule, currentCPU: cursorProc.cpu } : rule
  );

  return {
    ...state,
    cpu: nextCpu,
    cpuHistory: [...state.cpuHistory.slice(1), nextCpu],
    memoryUsedGB: nextMem,
    uploadBytes: nextUp,
    downloadBytes: nextDown,
    systemWatts: nextWatts,
    energyHistory: [...state.energyHistory.slice(1), nextWatts],
    runtimeMinutes: nextRuntime,
    processes: nextProcesses,
    watchdogRules: nextWatchdogRules,
  };
}

export function applyMemoryReclaim(state, rng = Math.random) {
  const reclaimable = clamp(Number((1.8 + rng() * 1.4).toFixed(1)), 1.2, 3.6);
  const nextUsed = Number(Math.max(12.4, state.memoryUsedGB - reclaimable).toFixed(1));
  const actualDelta = Number((state.memoryUsedGB - nextUsed).toFixed(1));
  return {
    ...state,
    memoryUsedGB: nextUsed,
    memoryReclaimDeltaGB: actualDelta > 0 ? actualDelta : null,
  };
}
