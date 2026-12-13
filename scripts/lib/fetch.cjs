'use strict';

// Fetch and verify the official linux-x64 tarball using upstream install.cjs
// Must be invoked via run-as-x64.mjs (./upstream/run-as-x64.mjs or ./scripts/lib/run-as-x64.mjs):
//   node ./scripts/lib/run-as-x64.mjs ./scripts/lib/fetch.cjs <npm_pkg_dir> <cache_dir> <tmp_dir>

const fs = require('fs');
const path = require('path');

const pkgDir = process.argv[3];
const cacheDir = process.argv[4];
const tmpDir = process.argv[5];

if (!pkgDir || !cacheDir || !tmpDir) {
  console.error('Usage: node ./scripts/lib/run-as-x64.mjs ./scripts/lib/fetch.cjs <npm_pkg_dir> <cache_dir> <tmp_dir>');
  process.exit(1);
}

const absPkg = path.resolve(pkgDir);
const absCache = path.resolve(cacheDir);
const absTmp = path.resolve(tmpDir);

const installMod = require(path.join(absPkg, 'scripts', 'install.cjs'));
const runtimeMod = require(path.join(absPkg, 'scripts', 'runtime.cjs'));
const artifacts = require(path.join(absPkg, 'artifacts.json'));
const pkgJson = require(path.join(absPkg, 'package.json'));

const platform = runtimeMod.platform;
const version = pkgJson.version;

if (platform !== 'linux-x64') {
  console.error(`[fetch] Expected spoofed platform linux-x64, got ${platform}`);
  process.exit(1);
}

installMod.validateConfig(artifacts, version);
const spec = artifacts.platforms[platform];
if (!spec || !spec.url || !spec.sha256 || !spec.root) {
  console.error(`[fetch] Missing linux-x64 spec in artifacts.json for ${version}`);
  process.exit(1);
}

fs.mkdirSync(absCache, { recursive: true });
fs.mkdirSync(absTmp, { recursive: true });

const targetPath = path.join(absCache, path.basename(spec.url));

(async () => {
  if (fs.existsSync(targetPath)) {
    try {
      await installMod.verifyChecksum(targetPath, spec.sha256);
      console.log(JSON.stringify({ status: 'cached', path: targetPath, version, sha256: spec.sha256, root: spec.root }));
      return;
    } catch (err) {
      console.error(`[fetch] Existing cached file failed checksum, will re-download: ${err.message}`);
    }
  }

  const stageTmp = fs.mkdtempSync(path.join(absTmp, 'fetch-'));
  const dlArchive = await installMod.cachedArchive(absTmp, stageTmp, spec);
  const partPath = `${targetPath}.part.${process.pid}`;
  fs.copyFileSync(dlArchive, partPath);
  await installMod.verifyChecksum(partPath, spec.sha256);
  fs.renameSync(partPath, targetPath);
  console.log(JSON.stringify({ status: 'downloaded', path: targetPath, version, sha256: spec.sha256, root: spec.root }));
})().catch((err) => {
  console.error(`[fetch] ERROR: ${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
