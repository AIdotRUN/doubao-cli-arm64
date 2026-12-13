#!/usr/bin/env bash
set -euo pipefail

# Parameterized, idempotent Linux ARM64 build pipeline for @bytedance/doubao-cli.
# Usage:
#   bash scripts/build-arm64.sh [version]
# Default version: latest

if [ "$#" -gt 1 ]; then
    echo "Usage: $0 [version]" >&2
    exit 1
fi

REQ_VERSION="${1:-latest}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_DIR="${REPO_ROOT}/upstream"
UPSTREAM_NPM="${UPSTREAM_DIR}/npm-package"
UPSTREAM_X64_CACHE="${UPSTREAM_DIR}/linux-x64"
DEPS_CACHE="${UPSTREAM_DIR}/arm64-deps"
WORK_BASE="${REPO_ROOT}/work/build"
DIST_DIR="${REPO_ROOT}/dist"

# Deterministic build environment
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1767225600}"
export TZ=UTC
export LC_ALL=C

# Ensure host is native Linux ARM64
HOST_ARCH="$(uname -m)"
if [ "${HOST_ARCH}" != "aarch64" ] && [ "${HOST_ARCH}" != "arm64" ]; then
    echo "[build] ERROR: This build script must run on Linux ARM64 (aarch64), detected: ${HOST_ARCH}" >&2
    exit 1
fi

# Validate requested version string
if [ "${REQ_VERSION}" != "latest" ]; then
    if ! printf '%s' "${REQ_VERSION}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$'; then
        echo "[build] ERROR: Invalid version '${REQ_VERSION}'. Expected 'latest' or exact SemVer (e.g. 2.40.2)." >&2
        exit 1
    fi
fi

# 1. Resolve target version
LOCAL_NPM_VER=""
if [ -f "${UPSTREAM_NPM}/package.json" ]; then
    LOCAL_NPM_VER="$(node -e "console.log(require('${UPSTREAM_NPM}/package.json').version)")"
fi

if [ "${REQ_VERSION}" = "latest" ]; then
    ONLINE_VER="$(npm view @bytedance/doubao-cli@latest version --prefer-online 2>/dev/null | tr -d '[:space:]' || true)"
    if [ -n "${ONLINE_VER}" ]; then
        TARGET_VERSION="${ONLINE_VER}"
        echo "[build] Resolved @bytedance/doubao-cli@latest -> ${TARGET_VERSION}"
    elif [ -n "${LOCAL_NPM_VER}" ]; then
        TARGET_VERSION="${LOCAL_NPM_VER}"
        echo "[build] Registry unreachable; falling back to cached local upstream version ${TARGET_VERSION}"
    else
        echo "[build] ERROR: Cannot resolve latest version online and no local upstream/npm-package cache exists." >&2
        exit 1
    fi
else
    TARGET_VERSION="${REQ_VERSION}"
    echo "[build] Building requested version: ${TARGET_VERSION}"
fi

mkdir -p "${REPO_ROOT}/work"
exec 8>"${REPO_ROOT}/work/.build.lock"
flock -x 8

WORK_RUN="${WORK_BASE}/${TARGET_VERSION}/stage"
rm -rf "${WORK_RUN}"
mkdir -p "${WORK_RUN}" "${UPSTREAM_X64_CACHE}" "${DEPS_CACHE}" "${DIST_DIR}"

# 2. Prepare npm package metadata for TARGET_VERSION
if [ -n "${LOCAL_NPM_VER}" ] && [ "${LOCAL_NPM_VER}" = "${TARGET_VERSION}" ]; then
    NPM_PKG_DIR="${UPSTREAM_NPM}"
    echo "[build] Reusing cached upstream npm package at ${NPM_PKG_DIR} (v${TARGET_VERSION})"
else
    echo "[build] Fetching @bytedance/doubao-cli@${TARGET_VERSION} metadata via npm pack --ignore-scripts ..."
    PACK_TMP="${WORK_RUN}/npm-upstream"
    mkdir -p "${PACK_TMP}"
    TGZ_NAME="$(cd "${PACK_TMP}" && npm pack "@bytedance/doubao-cli@${TARGET_VERSION}" --ignore-scripts | tail -n 1)"
    tar -xzf "${PACK_TMP}/${TGZ_NAME}" -C "${PACK_TMP}"
    NPM_PKG_DIR="${PACK_TMP}/package"
fi

# 3. Fetch & verify official linux-x64 tarball via run-as-x64.mjs
if [ -f "${UPSTREAM_DIR}/run-as-x64.mjs" ]; then
    RUN_AS_X64="./upstream/run-as-x64.mjs"
else
    RUN_AS_X64="./scripts/lib/run-as-x64.mjs"
fi
echo "[build] Verifying/fetching official linux-x64 archive via ${RUN_AS_X64} ..."
FETCH_JSON="$(cd "${REPO_ROOT}" && node "${RUN_AS_X64}" ./scripts/lib/fetch.cjs "${NPM_PKG_DIR}" "${UPSTREAM_X64_CACHE}" "${WORK_RUN}/fetch-tmp")"
echo "[build] Fetch result: ${FETCH_JSON}"

X64_TARBALL="$(printf '%s' "${FETCH_JSON}" | node -e "const d=JSON.parse(require('fs').readFileSync(0,'utf8')); console.log(d.path);")"
X64_SHA256="$(printf '%s' "${FETCH_JSON}" | node -e "const d=JSON.parse(require('fs').readFileSync(0,'utf8')); console.log(d.sha256);")"
X64_ROOT_NAME="$(printf '%s' "${FETCH_JSON}" | node -e "const d=JSON.parse(require('fs').readFileSync(0,'utf8')); console.log(d.root);")"

# 4. Extract official linux-x64 archive into WORK_RUN and populate isolated x86_64-capsule/guest/
X64_EXTRACT="${WORK_RUN}/x64-extract"
mkdir -p "${X64_EXTRACT}"
echo "[build] Extracting ${X64_TARBALL} ..."
tar -xzf "${X64_TARBALL}" -C "${X64_EXTRACT}"
X64_SRC_DIR="${X64_EXTRACT}/${X64_ROOT_NAME}"
if [ ! -d "${X64_SRC_DIR}" ]; then
    echo "[build] ERROR: Expected extracted root ${X64_SRC_DIR} not found." >&2
    exit 1
fi

PORTABLE_DIR="${WORK_RUN}/doubao-cli-${TARGET_VERSION}-linux-arm64"
RUNTIME_DIR="${PORTABLE_DIR}/runtime"
GUEST_DIR="${RUNTIME_DIR}/x86_64-capsule/guest"
mkdir -p "${PORTABLE_DIR}/bin" "${RUNTIME_DIR}/bin" "${GUEST_DIR}"

echo "[build] Populating isolated x86_64-capsule/guest/ (removing upstream updater & scripts)..."
cp -a "${X64_SRC_DIR}/." "${GUEST_DIR}/"
# Remove upstream updater binary and any upstream npm scripts
rm -f "${GUEST_DIR}/update"
rm -rf "${GUEST_DIR}/scripts"

# 5. Build static ARM64 qemu-x86_64 (with 3 patches) and assemble Debian amd64 sysroot
echo "[build] Building static ARM64 qemu-x86_64 and assembling x86_64 sysroot..."
bash "${REPO_ROOT}/scripts/lib/build_qemu_sysroot.sh" \
    "${REPO_ROOT}" \
    "${WORK_RUN}" \
    "${DEPS_CACHE}" \
    "${RUNTIME_DIR}"

# 6. Compile native ARM64 PIE launcher (bin/doubao) and DLC capsule stub
PREFIX_MAP_FLAGS=("-ffile-prefix-map=${REPO_ROOT}=/src" "-ffile-prefix-map=${WORK_RUN}=/build")

echo "[build] Compiling native ARM64 PIE bin/doubao launcher..."
gcc -O2 -Wall -Wextra -fPIE -pie -s \
    "${PREFIX_MAP_FLAGS[@]}" \
    -DDOUBAO_VERSION="\"${TARGET_VERSION}\"" \
    "${REPO_ROOT}/scripts/src/doubao_launcher.c" \
    -o "${PORTABLE_DIR}/bin/doubao"
chmod 0755 "${PORTABLE_DIR}/bin/doubao"

CAPSULE_STUB="${WORK_RUN}/elf_capsule_stub"
echo "[build] Compiling native ARM64 PIE DLC capsule stub..."
gcc -O2 -Wall -Wextra -fPIE -pie -s \
    "${PREFIX_MAP_FLAGS[@]}" \
    "${REPO_ROOT}/scripts/src/elf_capsule.c" \
    -o "${CAPSULE_STUB}"
chmod 0755 "${CAPSULE_STUB}"

# 7. Repack base-*.zip (100% native ARM64) & encapsulate 4 DLCs in dlc-*.zip
echo "[build] Repacking runtime-bundle (native ARM64 base + ARM64 ELF DLC capsules)..."
python3 "${REPO_ROOT}/scripts/lib/repack_runtime_bundle.py" \
    --repo-root "${REPO_ROOT}" \
    --guest-dir "${GUEST_DIR}" \
    --deps-cache "${DEPS_CACHE}" \
    --work-dir "${WORK_RUN}/repack" \
    --capsule-stub "${CAPSULE_STUB}" \
    --realpath-src "${REPO_ROOT}/scripts/src/realpath_arm64.c" \
    --report-json "${WORK_RUN}/repack-report.json"

# 8. Audit, generate manifests, and package dist/
echo "[build] Packaging final deliverables into ${DIST_DIR} ..."
DIST_STAGE="${WORK_RUN}/dist-stage"
mkdir -p "${DIST_STAGE}"

python3 "${REPO_ROOT}/scripts/lib/package_dist.py" \
    --version "${TARGET_VERSION}" \
    --portable-dir "${PORTABLE_DIR}" \
    --work-dir "${WORK_RUN}/pkg" \
    --dist-dir "${DIST_STAGE}" \
    --install-script "${REPO_ROOT}/scripts/install-arm64.sh" \
    --readme-arm64 "${REPO_ROOT}/scripts/README-ARM64.md" \
    --license-file "${NPM_PKG_DIR}/LICENSE" \
    --repack-report "${WORK_RUN}/repack-report.json" \
    --sysroot-debs "${WORK_RUN}/sysroot-debs.json" \
    --upstream-sha256 "${X64_SHA256}"

# Atomically publish staged dist artifacts into ./dist/
rm -f "${DIST_DIR}"/doubao-cli-*-linux-arm64.tgz \
      "${DIST_DIR}"/doubao-cli-*-linux-arm64-portable.tar.gz \
      "${DIST_DIR}/install-arm64.sh" \
      "${DIST_DIR}/BUILD_MANIFEST.json" \
      "${DIST_DIR}/SHA256SUMS"
mv -f "${DIST_STAGE}"/* "${DIST_DIR}/"

echo "[build] SUCCESS! Linux ARM64 build complete for @bytedance/doubao-cli@${TARGET_VERSION}."
ls -lh "${DIST_DIR}"
