import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  DEFAULT_RELEASE,
  DOWNLOAD_MIRRORS,
  GITHUB_RELEASES_PAGE,
  ICON_THEMES,
  applyMemoryReclaim,
  buildSmoothPath,
  clamp,
  createInitialTelemetry,
  formatBytes,
  formatDateISO,
  formatPower,
  formatRuntime,
  formatSpeed,
  isTrustedReleaseAssetUrl,
  normalizeVersion,
  parseGithubRelease,
  resolveDownloadUrl,
  stepTelemetry,
} from "../web/lib/mactask-site.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");

test("normalizeVersion validates semver strings and strips v prefix", () => {
  assert.equal(normalizeVersion("v0.2.14"), "0.2.14");
  assert.equal(normalizeVersion("V1.10.3"), "1.10.3");
  assert.equal(normalizeVersion(" 0.3.0 "), "0.3.0");
  assert.equal(normalizeVersion("0.2"), null);
  assert.equal(normalizeVersion("v0.2.14-beta"), null);
  assert.equal(normalizeVersion(null), null);
});

test("isTrustedReleaseAssetUrl and resolveDownloadUrl enforce repo boundary and mirrors", () => {
  const valid = "https://github.com/yuhuotech/mactask/releases/download/v0.2.14/MacTask-universal-0.2.14.dmg";
  assert.equal(isTrustedReleaseAssetUrl(valid), true);
  assert.equal(isTrustedReleaseAssetUrl("http://github.com/yuhuotech/mactask/releases/download/v0.2.14/a.dmg"), false);
  assert.equal(isTrustedReleaseAssetUrl("https://evil.example/yuhuotech/mactask/releases/download/v0.2.14/a.dmg"), false);
  assert.equal(isTrustedReleaseAssetUrl("https://github.com/other/repo/releases/download/v1.0.0/a.dmg"), false);
  assert.equal(isTrustedReleaseAssetUrl("not-a-url"), false);
  assert.equal(isTrustedReleaseAssetUrl(""), false);

  assert.equal(resolveDownloadUrl(valid, "github"), valid);
  assert.equal(resolveDownloadUrl(valid, "gh-proxy"), `https://gh-proxy.com/${valid}`);
  assert.equal(resolveDownloadUrl(valid, "ghfast"), `https://ghfast.top/${valid}`);
  assert.equal(resolveDownloadUrl(valid, "cdn-gh-proxy"), `https://cdn.gh-proxy.com/${valid}`);
  assert.equal(resolveDownloadUrl(valid, "unknown-mirror"), valid);
  assert.equal(resolveDownloadUrl("https://evil.example/a.dmg", "gh-proxy"), GITHUB_RELEASES_PAGE);
  assert.equal(DOWNLOAD_MIRRORS.length, 4);
});

test("parseGithubRelease parses valid payload, rejects untrusted assets, and falls back cleanly", () => {
  assert.deepEqual(parseGithubRelease(null), DEFAULT_RELEASE);
  assert.deepEqual(parseGithubRelease({ tag_name: "invalid" }), DEFAULT_RELEASE);

  const live = parseGithubRelease({
    tag_name: "v0.3.0",
    published_at: "2026-12-22T09:30:00Z",
    html_url: "https://github.com/yuhuotech/mactask/releases/tag/v0.3.0",
    assets: [
      {
        name: "MacTask-universal-0.3.0.dmg",
        size: 5_400_000,
        browser_download_url: "https://github.com/yuhuotech/mactask/releases/download/v0.3.0/MacTask-universal-0.3.0.dmg",
      },
      {
        name: "MacTask-universal-0.3.0.zip",
        size: 4_800_000,
        browser_download_url: "https://github.com/yuhuotech/mactask/releases/download/v0.3.0/MacTask-universal-0.3.0.zip",
      },
    ],
  });
  assert.equal(live.tag, "v0.3.0");
  assert.equal(live.version, "0.3.0");
  assert.equal(live.publishedAt, "2026-12-22");
  assert.equal(live.dmgSize, 5_400_000);
  assert.equal(live.zipSize, 4_800_000);
  assert.equal(live.isLive, true);

  // Untrusted asset URLs and non-v tag fallback to canonical safe URLs
  const fallbackAssets = parseGithubRelease({
    tag_name: "0.4.1",
    published_at: "malformed",
    html_url: "https://evil.example/phish",
    assets: [
      { name: "evil.dmg", size: -1, browser_download_url: "https://evil.example/evil.dmg" },
    ],
  });
  assert.equal(fallbackAssets.tag, "v0.4.1");
  assert.equal(fallbackAssets.publishedAt, DEFAULT_RELEASE.publishedAt);
  assert.equal(fallbackAssets.dmgUrl, "https://github.com/yuhuotech/mactask/releases/download/v0.4.1/MacTask-universal-0.4.1.dmg");
  assert.equal(fallbackAssets.dmgSize, null);
  assert.equal(fallbackAssets.releaseUrl, "https://github.com/yuhuotech/mactask/releases/tag/v0.4.1");
});

test("formatters cover all units and boundary values", () => {
  assert.equal(formatDateISO("2026-12-21T10:00:00Z"), "2026-12-21");
  assert.equal(formatDateISO("short"), DEFAULT_RELEASE.publishedAt);

  assert.equal(formatBytes(-1), "—");
  assert.equal(formatBytes(0), "0 B");
  assert.equal(formatBytes(512), "512 B");
  assert.equal(formatBytes(1536), "1.5 KB");
  assert.equal(formatBytes(150 * 1024), "150 KB");
  assert.equal(formatBytes(5 * 1024 * 1024), "5.0 MB");

  assert.equal(formatSpeed(-5), "—");
  assert.equal(formatSpeed(0), "0 B/s");
  assert.equal(formatSpeed(1024), "1.0 K/s");
  assert.equal(formatSpeed(250 * 1024), "250 K/s");
  assert.equal(formatSpeed(2.5 * 1024 * 1024), "2.5 M/s");

  assert.equal(formatPower(-1), "—");
  assert.equal(formatPower(7.04), "7.0 W");
  assert.equal(formatPower(112.4), "112 W");

  assert.equal(formatRuntime(0), "—");
  assert.equal(formatRuntime(45), "45m");
  assert.equal(formatRuntime(120), "2h");
  assert.equal(formatRuntime(1150), "19h 10m");

  assert.equal(clamp(150, 0, 100), 100);
  assert.equal(clamp(-5, 0, 100), 0);
});

test("buildSmoothPath generates smooth SVG bezier paths and handles edge cases", () => {
  assert.deepEqual(buildSmoothPath([], 240, 36), { linePath: "", areaPath: "", points: [], lastPoint: null });
  assert.deepEqual(buildSmoothPath([10], 240, 36), { linePath: "", areaPath: "", points: [], lastPoint: null });
  assert.deepEqual(buildSmoothPath([10, 20], 240, 36, 0), { linePath: "", areaPath: "", points: [], lastPoint: null });

  const two = buildSmoothPath([0, 100], 200, 40, 100, 10, 5);
  assert.equal(two.points.length, 2);
  assert.ok(two.linePath.startsWith("M 10 35 L 190 5"));
  assert.ok(two.areaPath.endsWith("L 10 40 Z"));
  assert.deepEqual(two.lastPoint, { x: 190, y: 5 });

  const multi = buildSmoothPath([10, 40, 20, 80], 244, 36, 100, 6, 5);
  assert.equal(multi.points.length, 4);
  assert.ok(multi.linePath.includes(" Q "));
  assert.equal(multi.lastPoint.x, 238);
});

test("telemetry simulator and memory reclaim stay within realistic bounds", () => {
  const initial = createInitialTelemetry();
  assert.equal(initial.processes.length, 6);
  assert.equal(initial.storageCategories.length, 6);
  assert.equal(initial.watchdogRules.length, 2);

  const stepped = stepTelemetry(initial, () => 0.8);
  assert.equal(stepped.cpuHistory.length, initial.cpuHistory.length);
  assert.equal(stepped.energyHistory.length, initial.energyHistory.length);
  const selfProc = stepped.processes.find((p) => p.name === "MacTask");
  assert.ok(selfProc.cpu >= 0.6 && selfProc.cpu <= 1.2);
  assert.equal(selfProc.downBytes, 0);

  const reclaimed = applyMemoryReclaim(stepped, () => 0.5);
  assert.ok(reclaimed.memoryUsedGB < stepped.memoryUsedGB);
  assert.ok(reclaimed.memoryReclaimDeltaGB >= 1.2);

  // Near lower bound floor yields null delta cleanly
  const floorState = { ...initial, memoryUsedGB: 12.4 };
  const reclaimedFloor = applyMemoryReclaim(floorState, () => 0.5);
  assert.equal(reclaimedFloor.memoryUsedGB, 12.4);
  assert.equal(reclaimedFloor.memoryReclaimDeltaGB, null);
});

test("Vercel configs and static web assets are valid and consistent", () => {
  const rootVercel = JSON.parse(fs.readFileSync(path.join(repoRoot, "vercel.json"), "utf8"));
  const webVercel = JSON.parse(fs.readFileSync(path.join(repoRoot, "web/vercel.json"), "utf8"));
  assert.equal(rootVercel.outputDirectory, "web");
  assert.equal(rootVercel.cleanUrls, true);
  assert.equal(webVercel.cleanUrls, true);

  for (const theme of ICON_THEMES) {
    const absIcon = path.join(repoRoot, "web", theme.iconSrc.replace(/^\.\//, ""));
    assert.ok(fs.existsSync(absIcon), `Missing icon asset: ${absIcon}`);
  }
  assert.ok(fs.existsSync(path.join(repoRoot, "web/index.html")));
  assert.ok(fs.existsSync(path.join(repoRoot, "web/styles.css")));
  assert.ok(fs.existsSync(path.join(repoRoot, "web/main.js")));
});
