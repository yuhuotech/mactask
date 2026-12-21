import {
  DOWNLOAD_MIRRORS,
  EMPTY_RELEASE,
  ICON_THEMES,
  RELEASE_FETCH_ENDPOINTS,
  applyMemoryReclaim,
  buildSmoothPath,
  clamp,
  createInitialTelemetry,
  formatBytes,
  formatPower,
  formatRuntime,
  formatSpeed,
  parseReleasePayload,
  resolveDownloadUrl,
  stepTelemetry,
} from "./lib/mactask-site.js";

const RELEASE_CACHE_KEY = "mactask-web-latest-release-v1";

const RING_CIRCUMFERENCE = 2 * Math.PI * 21;
const MINI_RING_CIRCUMFERENCE = 2 * Math.PI * 7.6;

const SECTION_LABELS = {
  cpu: "CPU 监控",
  memory: "物理内存与释放",
  energy: "能耗与渐进续航",
  storage: "存储分析与安全清理",
  network: "应用级实时网速",
  watchdog: "CPU 守护规则",
};

function loadCachedRelease() {
  try {
    const raw = localStorage.getItem(RELEASE_CACHE_KEY);
    if (!raw) return null;
    const parsed = parseReleasePayload(JSON.parse(raw), false);
    return parsed;
  } catch {
    return null;
  }
}

const appState = {
  release: loadCachedRelease() || { ...EMPTY_RELEASE },
  mirrorId: "github",
  iconThemeId: "slate",
  popoverMode: "cpu",
  activeSection: "cpu",
  selectedPid: 4128,
  searchQuery: "",
  reclaiming: false,
  telemetry: createInitialTelemetry(),
};

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === null || value === undefined || value === false) continue;
    if (key === "className") node.className = value;
    else if (key === "text") node.textContent = value;
    else if (key === "style") node.setAttribute("style", value);
    else if (key.startsWith("on") && typeof value === "function") {
      node.addEventListener(key.slice(2).toLowerCase(), value);
    } else {
      node.setAttribute(key, String(value));
    }
  }
  for (const child of children) {
    if (child === null || child === undefined) continue;
    node.append(typeof child === "string" ? document.createTextNode(child) : child);
  }
  return node;
}

function createSparklineSvg(values, maxValue, startColor, endColor, gradientId) {
  const width = 244;
  const height = 36;
  const { linePath, areaPath, lastPoint } = buildSmoothPath(values, width, height, maxValue, 6, 5);
  const svgNS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(svgNS, "svg");
  svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
  svg.setAttribute("width", String(width));
  svg.setAttribute("height", String(height));
  svg.setAttribute("aria-hidden", "true");

  const defs = document.createElementNS(svgNS, "defs");
  const areaGrad = document.createElementNS(svgNS, "linearGradient");
  areaGrad.setAttribute("id", gradientId);
  areaGrad.setAttribute("x1", "0");
  areaGrad.setAttribute("y1", "0");
  areaGrad.setAttribute("x2", "0");
  areaGrad.setAttribute("y2", "1");

  const stop1 = document.createElementNS(svgNS, "stop");
  stop1.setAttribute("offset", "0%");
  stop1.setAttribute("stop-color", startColor);
  stop1.setAttribute("stop-opacity", "0.34");
  const stop2 = document.createElementNS(svgNS, "stop");
  stop2.setAttribute("offset", "100%");
  stop2.setAttribute("stop-color", endColor);
  stop2.setAttribute("stop-opacity", "0.02");
  areaGrad.append(stop1, stop2);
  defs.append(areaGrad);
  svg.append(defs);

  const midLine = document.createElementNS(svgNS, "line");
  midLine.setAttribute("x1", "4");
  midLine.setAttribute("y1", String(height / 2));
  midLine.setAttribute("x2", String(width - 4));
  midLine.setAttribute("y2", String(height / 2));
  midLine.setAttribute("stroke", "currentColor");
  midLine.setAttribute("stroke-opacity", "0.12");
  midLine.setAttribute("stroke-dasharray", "3 3");
  svg.append(midLine);

  if (areaPath) {
    const area = document.createElementNS(svgNS, "path");
    area.setAttribute("d", areaPath);
    area.setAttribute("fill", `url(#${gradientId})`);
    svg.append(area);
  }
  if (linePath) {
    const line = document.createElementNS(svgNS, "path");
    line.setAttribute("d", linePath);
    line.setAttribute("fill", "none");
    line.setAttribute("stroke", startColor);
    line.setAttribute("stroke-width", "1.9");
    line.setAttribute("stroke-linecap", "round");
    line.setAttribute("stroke-linejoin", "round");
    svg.append(line);
  }
  if (lastPoint) {
    const halo = document.createElementNS(svgNS, "circle");
    halo.setAttribute("cx", String(lastPoint.x));
    halo.setAttribute("cy", String(lastPoint.y));
    halo.setAttribute("r", "4.5");
    halo.setAttribute("fill", startColor);
    halo.setAttribute("fill-opacity", "0.26");
    const dot = document.createElementNS(svgNS, "circle");
    dot.setAttribute("cx", String(lastPoint.x));
    dot.setAttribute("cy", String(lastPoint.y));
    dot.setAttribute("r", "2.3");
    dot.setAttribute("fill", startColor);
    svg.append(halo, dot);
  }
  return svg;
}

// Theme toggle (dark titanium / light frost)
function initTheme() {
  const html = document.documentElement;
  const toggleBtn = document.getElementById("theme-toggle");
  const sunIcon = document.getElementById("theme-icon-sun");
  const moonIcon = document.getElementById("theme-icon-moon");
  const saved = localStorage.getItem("mactask-web-theme");
  const initial = saved === "light" || saved === "dark" ? saved : "dark";

  function applyTheme(theme) {
    html.setAttribute("data-theme", theme);
    if (sunIcon) sunIcon.style.display = theme === "dark" ? "block" : "none";
    if (moonIcon) moonIcon.style.display = theme === "dark" ? "none" : "block";
    const metaTheme = document.querySelector('meta[name="theme-color"]');
    if (metaTheme) metaTheme.setAttribute("content", theme === "dark" ? "#080a0f" : "#f3f5f9");
  }

  applyTheme(initial);
  toggleBtn?.addEventListener("click", () => {
    const next = html.getAttribute("data-theme") === "dark" ? "light" : "dark";
    localStorage.setItem("mactask-web-theme", next);
    applyTheme(next);
  });
}

// Clock in simulated macOS menu bar
function updateClock() {
  const clockEl = document.getElementById("menubar-clock");
  if (!clockEl) return;
  const now = new Date();
  const hh = String(now.getHours()).padStart(2, "0");
  const mm = String(now.getMinutes()).padStart(2, "0");
  clockEl.textContent = `${hh}:${mm}`;
}

// Render Hero menu bar + popover panel
function renderPopover() {
  const t = appState.telemetry;
  const cpuPct = Math.round(t.cpu);
  const memRatio = t.memoryUsedGB / t.memoryTotalGB;
  const memPct = Math.round(memRatio * 100);
  const diskRatio = t.diskUsedGB / t.diskTotalGB;
  const diskPct = Math.round(diskRatio * 100);
  const diskFreeGB = Math.max(0, t.diskTotalGB - t.diskUsedGB);

  const mbCpu = document.getElementById("menubar-cpu-text");
  const mbArc = document.getElementById("menubar-ring-arc");
  const mbUp = document.getElementById("menubar-up-text");
  const mbDown = document.getElementById("menubar-down-text");
  if (mbCpu) mbCpu.textContent = String(cpuPct).padStart(2, "0");
  if (mbArc) {
    mbArc.setAttribute(
      "stroke-dashoffset",
      String((MINI_RING_CIRCUMFERENCE * (1 - clamp(t.cpu / 100, 0, 1))).toFixed(2))
    );
  }
  if (mbUp) mbUp.textContent = `↑ ${formatSpeed(t.uploadBytes)}`;
  if (mbDown) mbDown.textContent = `↓ ${formatSpeed(t.downloadBytes)}`;

  const setRing = (id, ratio) => {
    const circle = document.getElementById(id);
    if (!circle) return;
    circle.setAttribute(
      "stroke-dashoffset",
      String((RING_CIRCUMFERENCE * (1 - clamp(ratio, 0, 1))).toFixed(2))
    );
  };
  setRing("pop-ring-cpu", cpuPct / 100);
  setRing("pop-ring-mem", memPct / 100);
  setRing("pop-ring-disk", diskPct / 100);

  document.getElementById("pop-val-cpu").textContent = `${cpuPct}%`;
  document.getElementById("pop-sub-cpu").textContent = `${t.cpu.toFixed(1)}%`;
  document.getElementById("pop-val-mem").textContent = `${memPct}%`;
  document.getElementById("pop-sub-mem").textContent = `${t.memoryUsedGB.toFixed(1)} GB`;
  document.getElementById("pop-val-disk").textContent = `${diskPct}%`;
  document.getElementById("pop-sub-disk").textContent = `剩 ${diskFreeGB} GB`;

  document.getElementById("pop-net-up").textContent = formatSpeed(t.uploadBytes);
  document.getElementById("pop-net-down").textContent = formatSpeed(t.downloadBytes);
  document.getElementById("pop-battery").textContent = `${t.batteryPercent}%`;
  document.getElementById("pop-watts").textContent = formatPower(t.systemWatts);
  document.getElementById("pop-runtime").textContent = formatRuntime(t.runtimeMinutes);

  const isEnergy = appState.popoverMode === "energy";
  document.getElementById("pop-top-title").textContent = isEnergy ? "1h 能耗最高" : "CPU 占用最高";
  const topIcon = document.getElementById("pop-top-icon");
  if (topIcon) {
    topIcon.textContent = isEnergy ? "⚡" : "●";
    topIcon.style.color = isEnergy ? "var(--energy)" : "var(--cpu)";
    topIcon.style.background = isEnergy
      ? "color-mix(in srgb, var(--energy) 18%, transparent)"
      : "color-mix(in srgb, var(--cpu) 18%, transparent)";
  }

  const sorted = [...t.processes]
    .sort((a, b) => (isEnergy ? b.energy1hWh - a.energy1hWh : b.cpu - a.cpu))
    .slice(0, 5);

  const list = document.getElementById("pop-proc-list");
  list.replaceChildren();
  for (const proc of sorted) {
    const ratio = isEnergy ? clamp(proc.energy1hWh / 2.2, 0.04, 1) : clamp(proc.cpu / 40, 0.04, 1);
    const valText = isEnergy ? `${proc.energy1hWh.toFixed(2)} Wh` : `${proc.cpu.toFixed(1)}%`;
    const isWarm = !isEnergy && proc.cpu >= 8;
    const barBg = isEnergy ? "var(--energy)" : "var(--cpu)";
    const rowBtn = el(
      "button",
      {
        className: "mt-proc-row",
        type: "button",
        title: `点击在主窗口定位 ${proc.name} (PID ${proc.pid})`,
        onClick: () => jumpToWorkbench(isEnergy ? "energy" : "cpu", proc.pid),
      },
      [
        el("span", { className: "proc-avatar", text: proc.badge, style: `background: ${proc.color};` }),
        el("span", { className: "mt-proc-name", text: proc.name }),
        el("span", { className: "mini-meter" }, [
          el("span", {
            className: "mini-meter__bar",
            style: `display: block; width: ${Math.round(ratio * 100)}%; background: ${barBg};`,
          }),
        ]),
        el("span", {
          className: `mt-proc-pill tabular ${isEnergy ? "is-energy" : isWarm ? "is-warm" : ""}`,
          text: valText,
        }),
      ]
    );
    list.append(rowBtn);
  }
}

// Render 6D Interactive Main Window
function renderWorkbench() {
  const t = appState.telemetry;
  const memRatio = t.memoryUsedGB / t.memoryTotalGB;
  const memPct = Math.round(memRatio * 100);
  const totalNet = t.uploadBytes + t.downloadBytes;

  // Update sidebar live readouts
  document.getElementById("sb-cpu").textContent = `${t.cpu.toFixed(1)}%`;
  document.getElementById("sb-cpu-bar").style.width = `${Math.round(clamp(t.cpu, 4, 100))}%`;
  document.getElementById("sb-mem").textContent = `${memPct}%`;
  document.getElementById("sb-mem-bar").style.width = `${memPct}%`;
  document.getElementById("sb-mem-sub").textContent = `${t.memoryUsedGB.toFixed(1)} GB / ${t.memoryTotalGB.toFixed(1)} GB`;
  document.getElementById("sb-energy").textContent = formatPower(t.systemWatts);
  document.getElementById("sb-energy-bar").style.width = `${Math.round(clamp((t.systemWatts / 45) * 100, 6, 100))}%`;
  document.getElementById("sb-energy-sub").textContent = `电池 ${t.batteryPercent}% · 剩 ${formatRuntime(t.runtimeMinutes)}`;
  document.getElementById("sb-net").textContent = formatSpeed(totalNet);
  document.getElementById("sb-net-sub").textContent = `↓ ${formatSpeed(t.downloadBytes)} · ↑ ${formatSpeed(t.uploadBytes)}`;

  document.getElementById("win-section-crumb").textContent = SECTION_LABELS[appState.activeSection] || "CPU 监控";

  for (const btn of document.querySelectorAll("#win-sidebar .sidebar-tab")) {
    btn.classList.toggle("is-active", btn.dataset.section === appState.activeSection);
  }

  const header = document.getElementById("win-header");
  const content = document.getElementById("win-content");
  const inspector = document.getElementById("win-inspector");
  const footerLeft = document.getElementById("win-footer-left");
  header.replaceChildren();
  content.replaceChildren();

  const query = appState.searchQuery.trim().toLowerCase();
  const filteredProcs = t.processes.filter(
    (p) => !query || p.name.toLowerCase().includes(query) || String(p.pid).includes(query)
  );

  if (appState.activeSection === "cpu") {
    const spark = el("div", { className: "sparkline-box" }, [
      createSparklineSvg(t.cpuHistory, 50, "var(--cpu)", "var(--cpu-end)", "wb-cpu-grad"),
    ]);
    header.append(
      el("div", { className: "win-header__left" }, [
        el("span", {
          className: "icon-badge icon-badge--lg",
          text: "C",
          style: "color: var(--cpu); background: color-mix(in srgb, var(--cpu) 18%, transparent); font-size: 14px; font-weight: 700;",
        }),
        el("div", {}, [
          el("div", { className: "win-header__kicker", text: "CPU 总占用" }),
          el("div", { className: "win-header__value" }, [
            el("span", { className: "win-header__big tabular", text: `${t.cpu.toFixed(1)}%` }),
            el("span", { className: "win-header__meta", text: `${filteredProcs.length} 个活跃进程 · 按 CPU ↓` }),
          ]),
        ]),
      ]),
      el("div", { className: "win-header__right" }, [
        spark,
        el("span", { className: "sparkline-caption", text: "近 60 秒平滑贝塞尔负载走势" }),
      ])
    );

    const rows = [...filteredProcs].sort((a, b) => b.cpu - a.cpu);
    content.append(
      buildProcessTable(
        ["进程名称", "CPU %", "物理内存", "PID"],
        rows,
        (proc) => [
          procNameCell(proc),
          el("td", { className: "tabular" }, [
            el("span", {
              className: proc.cpu >= 8 ? "heat-pill heat-pill--blue" : "",
              text: `${proc.cpu.toFixed(1)}%`,
            }),
          ]),
          el("td", { className: "tabular", text: `${proc.memoryGB.toFixed(2)} GB` }),
          el("td", { className: "tabular", style: "color: var(--text-tertiary);", text: String(proc.pid) }),
        ]
      )
    );
    footerLeft.textContent = `${rows.length} 个进程 · MacTask 自身稳态占 ${t.processes.find((p) => p.name === "MacTask").cpu.toFixed(1)}%`;
    renderInspector(inspector, rows);
    return;
  }

  if (appState.activeSection === "memory") {
    const freeGB = (t.memoryTotalGB - t.memoryUsedGB).toFixed(1);
    const reclaimBtn = el("button", {
      className: "reclaim-btn",
      type: "button",
      disabled: appState.reclaiming,
      text: appState.reclaiming ? "正在温和整理缓存…" : "✦ 释放内存",
      onClick: triggerDemoMemoryReclaim,
    });

    const kickerChildren = [el("span", { text: "物理内存占用" })];
    if (t.memoryReclaimDeltaGB && !appState.reclaiming) {
      kickerChildren.push(
        el("span", { className: "reclaim-badge tabular", text: `已净释放 ${t.memoryReclaimDeltaGB.toFixed(1)} GB` })
      );
    }

    header.append(
      el("div", { className: "win-header__left" }, [
        el("span", {
          className: "icon-badge icon-badge--lg",
          text: "M",
          style: "color: var(--memory); background: color-mix(in srgb, var(--memory) 18%, transparent); font-size: 14px; font-weight: 700;",
        }),
        el("div", {}, [
          el("div", { className: "win-header__kicker" }, kickerChildren),
          el("div", { className: "win-header__value" }, [
            el("span", { className: "win-header__big tabular", text: `${t.memoryUsedGB.toFixed(1)} GB` }),
            el("span", { className: "win-header__meta tabular", text: `/ ${t.memoryTotalGB.toFixed(1)} GB` }),
            reclaimBtn,
          ]),
        ]),
      ]),
      el("div", { className: "win-header__right" }, [
        el("span", { className: "win-header__meta tabular", text: `可用 ${freeGB} GB · 已用 ${memPct}%` }),
        el("div", { className: "mem-bar-lg" }, [
          el("div", {
            className: `mem-bar-lg__fill ${appState.reclaiming ? "is-shimmer" : ""}`,
            style: `width: ${memPct}%;`,
          }),
        ]),
      ])
    );

    const rows = [...filteredProcs].sort((a, b) => b.memoryGB - a.memoryGB);
    content.append(
      buildProcessTable(
        ["进程名称", "物理内存 (footprint)", "CPU %", "PID"],
        rows,
        (proc) => [
          procNameCell(proc),
          el("td", { className: "tabular", style: "font-weight: 600;", text: `${proc.memoryGB.toFixed(2)} GB` }),
          el("td", { className: "tabular", text: `${proc.cpu.toFixed(1)}%` }),
          el("td", { className: "tabular", style: "color: var(--text-tertiary);", text: String(proc.pid) }),
        ]
      )
    );
    footerLeft.textContent = "压力分级 + 温和整理模式 · 超时或高交换自动熔断保护";
    renderInspector(inspector, rows);
    return;
  }

  if (appState.activeSection === "energy") {
    const spark = el("div", { className: "sparkline-box" }, [
      createSparklineSvg(t.energyHistory, 25, "var(--energy)", "var(--energy-end)", "wb-energy-grad"),
    ]);
    header.append(
      el("div", { className: "win-header__left" }, [
        el("span", {
          className: "icon-badge icon-badge--lg",
          text: "⚡",
          style: "color: var(--energy); background: color-mix(in srgb, var(--energy) 18%, transparent); font-size: 14px;",
        }),
        el("div", {}, [
          el("div", { className: "win-header__kicker", text: "整机实时功耗 · AppleSMC 硬件传感器" }),
          el("div", { className: "win-header__value" }, [
            el("span", { className: "win-header__big tabular", text: formatPower(t.systemWatts) }),
            el("span", {
              className: "win-header__meta tabular",
              text: `电池供电 ${t.batteryPercent}% · 渐进续航 ${formatRuntime(t.runtimeMinutes)} · ${t.thermalState}`,
            }),
          ]),
        ]),
      ]),
      el("div", { className: "win-header__right" }, [
        spark,
        el("span", { className: "sparkline-caption", text: "三阶段渐进融合 · 自动隔离休眠断层" }),
      ])
    );

    const rows = [...filteredProcs].sort((a, b) => b.energy1hWh - a.energy1hWh);
    content.append(
      buildProcessTable(
        ["进程名称", "1h 累计能耗", "实时功耗", "空闲唤醒", "PID"],
        rows,
        (proc) => [
          procNameCell(proc),
          el("td", { className: "tabular" }, [
            el("span", {
              className: proc.energy1hWh >= 0.7 ? "heat-pill heat-pill--green" : "",
              text: `${proc.energy1hWh.toFixed(2)} Wh`,
            }),
          ]),
          el("td", { className: "tabular", text: `${proc.energyWatts.toFixed(2)} W` }),
          el("td", { className: "tabular", text: `${proc.wakeups} /s` }),
          el("td", { className: "tabular", style: "color: var(--text-tertiary);", text: String(proc.pid) }),
        ]
      )
    );
    footerLeft.textContent = "基于内核 PMU ri_energy_nj + ri_billed_energy 1 小时滑动窗口";
    renderInspector(inspector, rows);
    return;
  }

  if (appState.activeSection === "storage") {
    const freeGB = t.diskTotalGB - t.diskUsedGB;
    header.append(
      el("div", { className: "win-header__left" }, [
        el("span", {
          className: "icon-badge icon-badge--lg",
          text: "D",
          style: "color: var(--disk); background: color-mix(in srgb, var(--disk) 18%, transparent); font-size: 14px; font-weight: 700;",
        }),
        el("div", {}, [
          el("div", { className: "win-header__kicker", text: `存储空间深度分析 · 可用 ${freeGB} GB · 可清理缓存 ${t.diskPurgeableGB} GB` }),
          el("div", { className: "win-header__value" }, [
            el("span", { className: "win-header__big tabular", text: `${t.diskUsedGB} GB` }),
            el("span", { className: "win-header__meta tabular", text: `/ ${t.diskTotalGB} GB (APFS 实际分配口径)` }),
          ]),
        ]),
      ]),
      el("div", { className: "win-header__right" }, [
        el("span", { className: "safe-tag", text: "StorageDeleteGuard 防护开启" }),
      ])
    );

    const apfsBar = el("div", { className: "apfs-bar" }, [
      el("div", { style: "width: 57.2%; background: var(--disk);" }),
      el("div", { style: "width: 4.6%; background: var(--warn);" }),
    ]);
    const apfsLegend = el("div", { className: "apfs-legend tabular" }, [
      el("span", {}, [el("span", { className: "apfs-dot", style: "background: var(--disk);" }), `实际占用 ${t.diskUsedGB - t.diskPurgeableGB} GB`]),
      el("span", {}, [el("span", { className: "apfs-dot", style: "background: var(--warn);" }), `APFS 可清理缓存 ${t.diskPurgeableGB} GB`]),
      el("span", {}, [el("span", { className: "apfs-dot", style: "background: var(--bg-hover);" }), `严格可用 ${freeGB} GB`]),
    ]);

    const list = el("div", { className: "storage-list" });
    for (const cat of t.storageCategories) {
      if (query && !cat.name.toLowerCase().includes(query) && !cat.path.toLowerCase().includes(query)) {
        continue;
      }
      const pct = Math.round(clamp((cat.sizeGB / 220) * 100, 6, 100));
      list.append(
        el("div", { className: "storage-item" }, [
          el("span", { className: "apfs-dot", style: `background: ${cat.color};` }),
          el("div", {}, [
            el("strong", { text: cat.name }),
            el("span", { className: "storage-item__path mono", text: cat.path }),
          ]),
          el("span", { className: "safe-tag", text: cat.safeTag }),
          el("div", { className: "mini-meter" }, [
            el("div", { className: "mini-meter__bar", style: `width: ${pct}%; background: ${cat.color};` }),
          ]),
          el("span", { className: "tabular", style: "text-align: right; font-weight: 700;", text: `${cat.sizeGB.toFixed(1)} GB` }),
        ])
      );
    }

    const guard = el("div", {
      className: "guard-banner",
      text: "安全护栏已启用：自动硬拦截 /System 等核心路径、13 项苹果核心同步缓存（CloudKit / Spotlight / Safari 等）与运行中 .app 应用包。",
    });
    content.append(apfsBar, apfsLegend, list, guard);
    footerLeft.textContent = "支持 7 类目录递归下钻、Top 100 大文件筛选与 6 组开发/系统缓存安全清理";
    inspector.hidden = true;
    return;
  }

  if (appState.activeSection === "network") {
    header.append(
      el("div", { className: "win-header__left" }, [
        el("span", {
          className: "icon-badge icon-badge--lg",
          text: "⇅",
          style: "color: var(--download); background: color-mix(in srgb, var(--download) 18%, transparent); font-size: 14px;",
        }),
        el("div", {}, [
          el("div", { className: "win-header__kicker", text: "非 root 应用级实时网速 · 排除 lo0 本地回环" }),
          el("div", { className: "win-header__value tabular" }, [
            el("span", { className: "win-header__big", style: "color: var(--download);", text: `↓ ${formatSpeed(t.downloadBytes)}` }),
            el("span", { className: "win-header__meta", style: "color: var(--upload); font-weight: 700;", text: `↑ ${formatSpeed(t.uploadBytes)}` }),
          ]),
        ]),
      ]),
      el("div", { className: "win-header__right" }, [
        el("span", { className: "sparkline-caption", text: "nettop PTY 流式增量采集 · 退出零孤儿进程" }),
      ])
    );

    const rows = [...filteredProcs].sort((a, b) => b.downBytes + b.upBytes - (a.downBytes + a.upBytes));
    content.append(
      buildProcessTable(
        ["应用名称", "实时下载", "实时上传", "本次累计", "PID"],
        rows,
        (proc) => [
          el("td", {}, [
            el("span", { className: "proc-name-cell" }, [
              el("span", { className: "proc-avatar", text: proc.badge, style: `background: ${proc.color};` }),
              el("span", { text: proc.name }),
              proc.virtualTunnel ? el("span", { className: "tunnel-tag", text: "虚拟隧道" }) : null,
            ]),
          ]),
          el("td", { className: "tabular", style: "color: var(--download); font-weight: 600;", text: formatSpeed(proc.downBytes) }),
          el("td", { className: "tabular", style: "color: var(--upload);", text: formatSpeed(proc.upBytes) }),
          el("td", { className: "tabular", text: formatBytes(proc.sessionBytes) }),
          el("td", { className: "tabular", style: "color: var(--text-tertiary);", text: String(proc.pid) }),
        ]
      )
    );
    footerLeft.textContent = "按 ProcessID(pid, start) 隔离会话累计流量，自动识别 VPN/代理 TUN 虚拟隧道";
    renderInspector(inspector, rows);
    return;
  }

  // Watchdog section
  header.append(
    el("div", { className: "win-header__left" }, [
      el("span", {
        className: "icon-badge icon-badge--lg",
        text: "◆",
        style: "color: var(--watchdog); background: color-mix(in srgb, var(--watchdog) 18%, transparent); font-size: 14px;",
      }),
      el("div", {}, [
        el("div", { className: "win-header__kicker", text: "CPU 监控守护 · 显式白名单制（绝不误伤未纳管进程）" }),
        el("div", { className: "win-header__value" }, [
          el("span", { className: "win-header__big", text: "2 条运行中" }),
          el("span", { className: "win-header__meta", text: "10 分钟滑动窗口重启熔断 · 休眠自动暂停恢复" }),
        ]),
      ]),
    ]),
    el("div", { className: "win-header__right" }, [
      el("span", { className: "reclaim-badge", text: "实时守护中" }),
    ])
  );

  const wdList = el("div", { className: "watchdog-list" });
  for (const rule of t.watchdogRules) {
    if (query && !rule.name.toLowerCase().includes(query) && !rule.target.toLowerCase().includes(query)) {
      continue;
    }
    wdList.append(
      el("div", { className: "watchdog-card" }, [
        el("div", { className: "watchdog-card__top" }, [
          el("div", { className: "watchdog-card__name" }, [
            el("span", { text: rule.name }),
            el("span", { className: "reclaim-badge", text: rule.status }),
          ]),
          el("span", { className: "heat-pill heat-pill--blue tabular", text: `当前 ${rule.currentCPU.toFixed(1)}%` }),
        ]),
        el("div", { className: "watchdog-card__meta mono", text: rule.target }),
        el("div", { className: "watchdog-card__meta", text: rule.condition }),
        el("div", { className: "watchdog-card__tags" }, [
          el("span", { text: `动作：${rule.action}` }),
          el("span", { className: "tabular", text: `连续命中：${rule.hits} / ${rule.maxHits}` }),
          el("span", { text: `熔断保护：${rule.restarts}` }),
        ]),
      ])
    );
  }
  content.append(wdList);
  footerLeft.textContent = "UI 打开时零重复采样，窗口关闭自动切换低频后台巡检";
  inspector.hidden = true;
}

function procNameCell(proc) {
  return el("td", {}, [
    el("span", { className: "proc-name-cell" }, [
      el("span", { className: "proc-avatar", text: proc.badge, style: `background: ${proc.color};` }),
      el("span", { text: proc.name }),
    ]),
  ]);
}

function buildProcessTable(headers, rows, rowMapper) {
  const table = el("table", { className: "proc-table" });
  const thead = el("thead", {}, [
    el(
      "tr",
      {},
      headers.map((h) => el("th", { text: h }))
    ),
  ]);
  const tbody = el("tbody");
  for (const proc of rows) {
    const tr = el(
      "tr",
      {
        className: proc.pid === appState.selectedPid ? "is-selected" : "",
        onClick: () => {
          appState.selectedPid = proc.pid;
          renderWorkbench();
        },
      },
      rowMapper(proc)
    );
    tbody.append(tr);
  }
  table.append(thead, tbody);
  return table;
}

function renderInspector(container, rows) {
  const proc = rows.find((item) => item.pid === appState.selectedPid) || rows[0];
  if (!proc) {
    container.hidden = true;
    return;
  }
  appState.selectedPid = proc.pid;
  container.hidden = false;
  container.replaceChildren(
    el("div", { className: "win-inspector__info" }, [
      el("strong", { text: `${proc.name} (PID ${proc.pid})` }),
      el("span", { text: `架构：${proc.arch}` }),
      el("span", { className: "tabular", text: `线程：${proc.threads}` }),
      el("span", { text: `运行：${proc.uptime}` }),
      el("span", { className: "mono", text: proc.path }),
    ]),
    el("span", { className: "safe-tag", text: "微秒时间戳校验 · 安全结束 / 一键加守护" })
  );
}

function triggerDemoMemoryReclaim() {
  if (appState.reclaiming) return;
  appState.reclaiming = true;
  renderWorkbench();
  window.setTimeout(() => {
    appState.telemetry = applyMemoryReclaim(appState.telemetry);
    appState.reclaiming = false;
    renderPopover();
    renderWorkbench();
  }, 1150);
}

function jumpToWorkbench(section, pid = null) {
  appState.activeSection = section;
  if (pid) appState.selectedPid = pid;
  renderWorkbench();
  const target = document.getElementById("workbench");
  if (target) {
    target.scrollIntoView({ behavior: "smooth", block: "start" });
  }
}

// Icon themes interactive showcase
function renderIconGallery() {
  const gallery = document.getElementById("icon-gallery");
  const cmdText = document.getElementById("icon-command-text");
  if (!gallery) return;
  gallery.replaceChildren();

  for (const theme of ICON_THEMES) {
    const selected = theme.id === appState.iconThemeId;
    const card = el(
      "button",
      {
        className: `icon-card ${selected ? "is-selected" : ""}`,
        type: "button",
        "aria-pressed": selected,
        onClick: () => {
          appState.iconThemeId = theme.id;
          for (const img of document.querySelectorAll(".js-brand-icon")) {
            img.src = theme.iconSrc;
          }
          renderIconGallery();
        },
      },
      [
        el("div", { className: `icon-card__stage ${theme.surfaceTone === "light" ? "icon-card__stage--light" : ""}` }, [
          el("img", { src: theme.iconSrc, alt: `${theme.name} 图标预览`, width: "102", height: "102" }),
        ]),
        el("div", { className: "icon-card__title-row" }, [
          el("span", { className: "icon-card__title", text: theme.name }),
          el("span", { className: "icon-card__badge", text: theme.badge }),
        ]),
        el("p", { className: "icon-card__desc", text: theme.description }),
        el(
          "div",
          { className: "swatches" },
          theme.swatches.map((hex) => el("span", { className: "swatch", style: `background: ${hex};`, title: hex }))
        ),
      ]
    );
    gallery.append(card);
  }

  const active = ICON_THEMES.find((t) => t.id === appState.iconThemeId) || ICON_THEMES[0];
  if (cmdText) cmdText.textContent = active.command;
}

// Release download links & mirror switcher
function renderDownloadSection() {
  const rel = appState.release;
  const hasVersion = Boolean(rel.tag);
  const dmgHref = hasVersion ? resolveDownloadUrl(rel.dmgUrl, appState.mirrorId) : rel.releaseUrl;
  const zipHref = hasVersion ? resolveDownloadUrl(rel.zipUrl, appState.mirrorId) : rel.releaseUrl;
  const activeMirror = DOWNLOAD_MIRRORS.find((m) => m.id === appState.mirrorId) || DOWNLOAD_MIRRORS[0];

  for (const tagNode of document.querySelectorAll(".js-version-tag")) {
    tagNode.textContent = rel.tag || "最新版";
  }
  for (const labelNode of document.querySelectorAll(".js-dmg-btn-label")) {
    labelNode.textContent = rel.tag ? `下载 MacTask ${rel.tag}` : "下载 MacTask 最新版";
  }
  for (const link of document.querySelectorAll(".js-dmg-link")) {
    link.setAttribute("href", dmgHref);
  }
  for (const link of document.querySelectorAll(".js-zip-link")) {
    link.setAttribute("href", zipHref);
  }
  for (const link of document.querySelectorAll(".js-release-link")) {
    link.setAttribute("href", rel.releaseUrl);
  }

  const dmgText = document.getElementById("download-dmg-text");
  const zipText = document.getElementById("download-zip-text");
  if (dmgText) {
    dmgText.textContent = rel.dmgSize
      ? `下载 DMG（${formatBytes(rel.dmgSize)}）`
      : hasVersion
        ? `下载 ${rel.dmgName}`
        : "前往下载最新 DMG";
  }
  if (zipText) {
    zipText.textContent = rel.zipSize ? `下载 ZIP（${formatBytes(rel.zipSize)}）` : "下载 ZIP 压缩包";
  }

  const dateNode = document.getElementById("release-date-text");
  if (dateNode) {
    if (rel.publishedAt) {
      dateNode.textContent = `发布日期：${rel.publishedAt}${rel.isLive ? "（实时同步）" : ""}`;
    } else if (rel.tag) {
      dateNode.textContent = `当前版本：${rel.tag}`;
    } else {
      dateNode.textContent = "自动同步 GitHub 最新正式版";
    }
  }
  const mirrorHint = document.getElementById("release-mirror-hint");
  if (mirrorHint) {
    mirrorHint.textContent = `当前通道：${activeMirror.label}`;
  }

  const switcher = document.getElementById("mirror-switcher");
  if (switcher) {
    switcher.replaceChildren();
    for (const mirror of DOWNLOAD_MIRRORS) {
      switcher.append(
        el("button", {
          className: `mirror-btn ${mirror.id === appState.mirrorId ? "is-active" : ""}`,
          type: "button",
          title: mirror.hint,
          text: mirror.label,
          onClick: () => {
            appState.mirrorId = mirror.id;
            renderDownloadSection();
          },
        })
      );
    }
  }
}

async function fetchLatestRelease() {
  for (const endpoint of RELEASE_FETCH_ENDPOINTS) {
    try {
      const controller = new AbortController();
      const timer = window.setTimeout(() => controller.abort(), 5000);
      const res = await fetch(endpoint.url, {
        headers: endpoint.headers,
        signal: controller.signal,
      });
      window.clearTimeout(timer);
      if (!res.ok) continue;
      const payload = await res.json();
      const parsed = parseReleasePayload(payload, endpoint.live);
      if (!parsed) continue;
      appState.release = parsed;
      renderDownloadSection();
      if (endpoint.live) {
        try {
          localStorage.setItem(RELEASE_CACHE_KEY, JSON.stringify(parsed));
        } catch {
          // 隐私模式可能禁用 localStorage
        }
      }
      return;
    } catch {
      // 顺位切换下一个实时或兜底数据源
    }
  }
}

function bindCopyButton(btnId, getText, defaultLabel) {
  const btn = document.getElementById(btnId);
  if (!btn) return;
  btn.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(getText());
      btn.classList.add("is-copied");
      btn.textContent = "已复制 ✓";
      window.setTimeout(() => {
        btn.classList.remove("is-copied");
        btn.textContent = defaultLabel;
      }, 1600);
    } catch {
      btn.textContent = "请手动复制";
    }
  });
}

function initInteractions() {
  // Menu bar popover toggle
  const toggleBtn = document.getElementById("menubar-toggle");
  const collapseBtn = document.getElementById("pop-collapse-btn");
  const popover = document.getElementById("mt-popover");
  const setPopoverOpen = (open) => {
    popover?.classList.toggle("is-collapsed", !open);
    toggleBtn?.setAttribute("aria-expanded", String(open));
  };
  toggleBtn?.addEventListener("click", () => {
    const isCollapsed = popover?.classList.contains("is-collapsed");
    setPopoverOpen(Boolean(isCollapsed));
  });
  collapseBtn?.addEventListener("click", () => setPopoverOpen(false));

  // Popover Top 5 mode toggle
  for (const segBtn of document.querySelectorAll(".mt-seg button")) {
    segBtn.addEventListener("click", () => {
      appState.popoverMode = segBtn.dataset.mode === "energy" ? "energy" : "cpu";
      for (const sibling of document.querySelectorAll(".mt-seg button")) {
        const active = sibling === segBtn;
        sibling.classList.toggle("is-active", active);
        sibling.setAttribute("aria-selected", String(active));
      }
      renderPopover();
    });
  }

  // Popover quick jump to 6D workbench
  for (const btn of document.querySelectorAll("[data-jump-section]")) {
    btn.addEventListener("click", () => jumpToWorkbench(btn.dataset.jumpSection));
  }

  // Workbench sidebar switching
  for (const btn of document.querySelectorAll("#win-sidebar .sidebar-tab")) {
    btn.addEventListener("click", () => {
      appState.activeSection = btn.dataset.section || "cpu";
      renderWorkbench();
    });
  }

  // Workbench search filter & Cmd+F shortcut hint
  const searchInput = document.getElementById("win-search");
  searchInput?.addEventListener("input", (event) => {
    appState.searchQuery = event.target.value;
    renderWorkbench();
  });

  // Bento card cursor spotlight
  for (const card of document.querySelectorAll(".bento-card")) {
    card.addEventListener("pointermove", (event) => {
      const rect = card.getBoundingClientRect();
      card.style.setProperty("--mx", `${event.clientX - rect.left}px`);
      card.style.setProperty("--my", `${event.clientY - rect.top}px`);
    });
  }

  // Scroll reveal
  const revealNodes = document.querySelectorAll(".reveal");
  if ("IntersectionObserver" in window) {
    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            entry.target.classList.add("is-visible");
            observer.unobserve(entry.target);
          }
        }
      },
      { threshold: 0.04, rootMargin: "0px 0px 80px 0px" }
    );
    revealNodes.forEach((node) => observer.observe(node));
  } else {
    revealNodes.forEach((node) => node.classList.add("is-visible"));
  }

  // Copy buttons
  bindCopyButton(
    "copy-icon-cmd",
    () => document.getElementById("icon-command-text")?.textContent || "",
    "复制切换命令"
  );
  bindCopyButton(
    "copy-build-cmd",
    () => document.getElementById("build-cmd-code")?.textContent || "",
    "复制命令"
  );
}

// Boot
initTheme();
updateClock();
renderPopover();
renderWorkbench();
renderIconGallery();
renderDownloadSection();
initInteractions();
fetchLatestRelease();

// Live gentle telemetry tick (paused automatically when tab is hidden)
window.setInterval(() => {
  if (document.hidden || appState.reclaiming) return;
  appState.telemetry = stepTelemetry(appState.telemetry);
  renderPopover();
  renderWorkbench();
}, 2200);

window.setInterval(updateClock, 30000);
