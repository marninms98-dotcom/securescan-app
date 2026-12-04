/* Portable loader for Playwright, sharp, and Chromium across local dev, CI, and legacy containers. */
'use strict';
const fs = require('fs');
const path = require('path');

function loadModule(name) {
  try {
    return require(name);
  } catch (_) {
    const legacy = path.join('/opt/npm-tools/node_modules', name);
    if (fs.existsSync(legacy)) return require(legacy);
    throw new Error(
      `Missing Node dependency "${name}". Run "cd web && npm install" first.`
    );
  }
}

const playwright = loadModule('playwright');
const sharp = loadModule('sharp');

function chromeExecutablePath() {
  if (process.env.CHROME_PATH && fs.existsSync(process.env.CHROME_PATH)) {
    return process.env.CHROME_PATH;
  }
  const candidates = [
    '/usr/bin/google-chrome',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ];
  for (const p of candidates) {
    if (fs.existsSync(p)) return p;
  }
  return undefined;
}

function launchChromium(extra = {}) {
  const executablePath = chromeExecutablePath();
  const opts = { ...extra };
  if (executablePath && !opts.executablePath) {
    opts.executablePath = executablePath;
  }
  // Container / CI Linux environments commonly need --no-sandbox when running system Chrome.
  const baseArgs = Array.isArray(opts.args) ? opts.args.slice() : [];
  if (process.platform === 'linux' && !baseArgs.includes('--no-sandbox')) {
    baseArgs.push('--no-sandbox');
  }
  if (baseArgs.length) opts.args = baseArgs;
  return playwright.chromium.launch(opts);
}

/* Deterministic synthetic JPEG fallback when owner-private reference/ photos are absent. */
const syntheticCache = new Map();
async function loadReferencePhoto(rootDir, name, maxEdge = 1280) {
  const realPath = path.join(rootDir, 'reference', name);
  if (fs.existsSync(realPath)) {
    return sharp(realPath)
      .rotate()
      .resize(maxEdge, maxEdge, { fit: 'inside' })
      .jpeg({ quality: 70 })
      .toBuffer();
  }
  const key = `${name}:${maxEdge}`;
  if (!syntheticCache.has(key)) {
    // Mix portrait and landscape ratios deterministically by filename so layout tests exercise both.
    let hash = 2166136261;
    for (let i = 0; i < name.length; i++) {
      hash ^= name.charCodeAt(i);
      hash = Math.imul(hash, 16777619) >>> 0;
    }
    const portrait = (hash & 1) === 1;
    const w = portrait ? Math.min(900, maxEdge) : Math.min(1200, maxEdge);
    const h = portrait ? Math.min(1200, maxEdge) : Math.min(900, maxEdge);
    const baseR = 110 + (hash % 80);
    const baseG = 105 + ((hash >> 8) % 80);
    const baseB = 100 + ((hash >> 16) % 80);
    // Deterministic textured RGB pixels (4x4 grain blocks) so JPEG compression yields realistic ~260 KB site-photo sizes.
    const raw = Buffer.allocUnsafe(w * h * 3);
    let rng = (hash || 0x9e3779b9) >>> 0;
    const horizon = Math.round(h * 0.72);
    const cols = Math.ceil(w / 2);
    const blockNoise = new Int8Array(cols);
    for (let y = 0; y < h; y++) {
      if ((y & 1) === 0) {
        for (let bx = 0; bx < cols; bx++) {
          rng = (Math.imul(rng, 1664525) + 1013904223) >>> 0;
          blockNoise[bx] = ((rng >>> 24) & 31) - 16;
        }
      }
      const floor = y >= horizon;
      const bandR = floor ? Math.max(40, baseR - 35) : baseR;
      const bandG = floor ? Math.max(40, baseG - 35) : baseG;
      const bandB = floor ? Math.max(40, baseB - 35) : baseB;
      let rowOff = y * w * 3;
      for (let x = 0; x < w; x++) {
        const n = blockNoise[x >> 1];
        const tile = (((x & 31) === 0) || ((y & 31) === 0)) ? 14 : 0;
        raw[rowOff] = Math.max(0, Math.min(255, bandR + n + tile));
        raw[rowOff + 1] = Math.max(0, Math.min(255, bandG + n + (tile >> 1)));
        raw[rowOff + 2] = Math.max(0, Math.min(255, bandB + n));
        rowOff += 3;
      }
    }
    const buf = await sharp(raw, { raw: { width: w, height: h, channels: 3 } })
      .jpeg({ quality: 74 })
      .toBuffer();
    syntheticCache.set(key, buf);
  }
  return syntheticCache.get(key);
}

module.exports = {
  playwright,
  chromium: playwright.chromium,
  sharp,
  chromeExecutablePath,
  launchChromium,
  loadReferencePhoto,
};
