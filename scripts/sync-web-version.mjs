#!/usr/bin/env node
// 构建期从 scripts/Info.plist 自动提取当前版本号，生成 web/version.json 作为离线兜底。
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");

export function extractPlistValue(xml, key) {
  const escaped = key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const pattern = new RegExp(`<key>${escaped}</key>\\s*<string>([^<]+)</string>`);
  const match = xml.match(pattern);
  return match ? match[1].trim() : null;
}

export function buildVersionFallback(plistPath, outputPath) {
  if (!fs.existsSync(plistPath)) {
    return null;
  }
  const xml = fs.readFileSync(plistPath, "utf8");
  const version = extractPlistValue(xml, "CFBundleShortVersionString");
  const build = extractPlistValue(xml, "CFBundleVersion");
  if (!version || !/^\d+\.\d+\.\d+$/.test(version)) {
    throw new Error(`Invalid CFBundleShortVersionString in ${plistPath}: ${version}`);
  }
  const tag = `v${version}`;
  const repo = "https://github.com/yuhuotech/mactask";
  const payload = {
    version,
    build: build || "",
    tag,
    archive: {
      name: `MacTask-universal-${version}.zip`,
      url: `${repo}/releases/download/${tag}/MacTask-universal-${version}.zip`,
      size: null,
    },
    releaseURL: `${repo}/releases/tag/${tag}`,
    source: "info-plist",
  };
  fs.mkdirSync(path.dirname(outputPath), { recursive: true });
  fs.writeFileSync(outputPath, `${JSON.stringify(payload, null, 2)}\n`, "utf8");
  return payload;
}

const isDirectRun =
  process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isDirectRun) {
  const plistPath = path.join(repoRoot, "scripts", "Info.plist");
  const outputPath = path.join(repoRoot, "web", "version.json");
  const result = buildVersionFallback(plistPath, outputPath);
  if (result) {
    console.log(`Synced web/version.json -> ${result.tag} (build ${result.build})`);
  }
}
