// Vercel Serverless Function: 边缘缓存聚合 MacTask 最新 GitHub Release，兼顾国内访问与防限流。
const REPO = "yuhuotech/mactask";
const GITHUB_API_URL = `https://api.github.com/repos/${REPO}/releases/latest`;
const LATEST_MANIFEST_URL = `https://github.com/${REPO}/releases/latest/download/latest.json`;

async function fetchJsonWithTimeout(url, headers = {}, timeoutMs = 6000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, { headers, signal: controller.signal });
    if (!response.ok) return null;
    return await response.json();
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function normalizeFromGithubApi(payload) {
  if (!payload || typeof payload.tag_name !== "string") return null;
  const tag = payload.tag_name.trim();
  const version = tag.replace(/^[vV]/, "");
  if (!/^\d+\.\d+\.\d+$/.test(version)) return null;
  const assets = Array.isArray(payload.assets) ? payload.assets : [];
  const dmg = assets.find((a) => a && typeof a.name === "string" && a.name.endsWith(".dmg"));
  const zip = assets.find((a) => a && typeof a.name === "string" && a.name.endsWith(".zip"));
  const canonicalTag = `v${version}`;
  return {
    tag: canonicalTag,
    version,
    publishedAt: typeof payload.published_at === "string" ? payload.published_at.slice(0, 10) : null,
    dmgName: dmg ? dmg.name : `MacTask-universal-${version}.dmg`,
    dmgUrl: dmg
      ? dmg.browser_download_url
      : `https://github.com/${REPO}/releases/download/${canonicalTag}/MacTask-universal-${version}.dmg`,
    dmgSize: dmg && Number.isFinite(dmg.size) ? dmg.size : null,
    zipName: zip ? zip.name : `MacTask-universal-${version}.zip`,
    zipUrl: zip
      ? zip.browser_download_url
      : `https://github.com/${REPO}/releases/download/${canonicalTag}/MacTask-universal-${version}.zip`,
    zipSize: zip && Number.isFinite(zip.size) ? zip.size : null,
    releaseUrl:
      typeof payload.html_url === "string"
        ? payload.html_url
        : `https://github.com/${REPO}/releases/tag/${canonicalTag}`,
    source: "github-api",
  };
}

function normalizeFromManifest(payload) {
  if (!payload || typeof payload.version !== "string") return null;
  const version = payload.version.trim().replace(/^[vV]/, "");
  if (!/^\d+\.\d+\.\d+$/.test(version)) return null;
  const tag = `v${version}`;
  const archive = payload.archive && typeof payload.archive === "object" ? payload.archive : null;
  const zipName =
    archive && typeof archive.name === "string" ? archive.name : `MacTask-universal-${version}.zip`;
  const zipUrl =
    archive && typeof archive.url === "string"
      ? archive.url
      : `https://github.com/${REPO}/releases/download/${tag}/${zipName}`;
  const dmgName = `MacTask-universal-${version}.dmg`;
  const dmgUrl = `https://github.com/${REPO}/releases/download/${tag}/${dmgName}`;
  return {
    tag,
    version,
    publishedAt: typeof payload.publishedAt === "string" ? payload.publishedAt.slice(0, 10) : null,
    dmgName,
    dmgUrl,
    dmgSize: null,
    zipName,
    zipUrl,
    zipSize: archive && Number.isFinite(archive.size) ? archive.size : null,
    releaseUrl:
      typeof payload.releaseURL === "string"
        ? payload.releaseURL
        : `https://github.com/${REPO}/releases/tag/${tag}`,
    source: "latest-manifest",
  };
}

async function resolveLatestRelease(fetcher = fetchJsonWithTimeout) {
  const apiHeaders = {
    Accept: "application/vnd.github+json",
    "User-Agent": "MacTask-Web/1.0",
  };
  const apiPayload = await fetcher(GITHUB_API_URL, apiHeaders, 5000);
  const fromApi = normalizeFromGithubApi(apiPayload);
  if (fromApi) return fromApi;

  const manifestPayload = await fetcher(
    LATEST_MANIFEST_URL,
    { Accept: "application/json", "User-Agent": "MacTask-Web/1.0" },
    5000
  );
  return normalizeFromManifest(manifestPayload);
}

module.exports = async function handler(_req, res) {
  const release = await resolveLatestRelease();
  if (!release) {
    res.setHeader("Cache-Control", "no-store");
    return res.status(502).json({ error: "upstream_release_unavailable" });
  }
  res.setHeader("Cache-Control", "public, s-maxage=300, stale-while-revalidate=3600");
  return res.status(200).json(release);
};

module.exports.normalizeFromGithubApi = normalizeFromGithubApi;
module.exports.normalizeFromManifest = normalizeFromManifest;
module.exports.resolveLatestRelease = resolveLatestRelease;
