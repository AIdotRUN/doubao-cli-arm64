#!/usr/bin/env bash
set -euo pipefail

# Build static ARM64 qemu-x86_64 (QEMU 10.0.13+ds with ARM64 compat patches)
# and assemble private x86_64 glibc/runtime sysroot from Debian amd64 .debs.
#
# Usage:
#   build_qemu_sysroot.sh <repo_root> <work_run_dir> <deps_cache_dir> <out_runtime_dir>

if [ "$#" -ne 4 ]; then
    echo "Usage: $0 <repo_root> <work_run_dir> <deps_cache_dir> <out_runtime_dir>" >&2
    exit 1
fi

REPO_ROOT="$1"
WORK_RUN="$2"
DEPS_CACHE="$3"
OUT_RUNTIME="$4"

QEMU_TARBALL_NAME="qemu_10.0.13+ds.orig.tar.xz"
QEMU_URL="https://deb.debian.org/debian/pool/main/q/qemu/${QEMU_TARBALL_NAME}"
QEMU_SHA256="6a0888e806c2ffc0c5f0733e974f9aea55491950d3c47c98669c8b236dde59ae"
PATCH_FILE="${REPO_ROOT}/scripts/patches/qemu-10.0.13-arm64.patch"

QEMU_CACHE_DIR="${DEPS_CACHE}/qemu"
BUILD_DEBS_DIR="${DEPS_CACHE}/qemu-build-debs"
SYSROOT_DEBS_DIR="${DEPS_CACHE}/sysroot-amd64-debs"

mkdir -p "${QEMU_CACHE_DIR}" "${BUILD_DEBS_DIR}" "${SYSROOT_DEBS_DIR}" \
         "${OUT_RUNTIME}/bin" "${OUT_RUNTIME}/x86_64-capsule/sysroot"

verify_sha256() {
    local file="$1"
    local expected="$2"
    local actual
    actual="$(sha256sum "$file" | awk '{print $1}')"
    [ "$actual" = "$expected" ]
}

# 1. Fetch & verify QEMU 10.0.13+ds source tarball
QEMU_TARBALL="${QEMU_CACHE_DIR}/${QEMU_TARBALL_NAME}"
if [ -f "${QEMU_TARBALL}" ] && verify_sha256 "${QEMU_TARBALL}" "${QEMU_SHA256}"; then
    echo "[qemu] Using cached ${QEMU_TARBALL}"
else
    echo "[qemu] Downloading ${QEMU_URL} ..."
    tmp_dl="${QEMU_TARBALL}.part.$$"
    curl -fL --retry 3 --retry-delay 2 -o "${tmp_dl}" "${QEMU_URL}"
    if ! verify_sha256 "${tmp_dl}" "${QEMU_SHA256}"; then
        rm -f "${tmp_dl}"
        echo "[qemu] ERROR: SHA-256 mismatch for ${QEMU_TARBALL_NAME}" >&2
        exit 1
    fi
    mv -f "${tmp_dl}" "${QEMU_TARBALL}"
fi

# 2. Fetch arm64 build-dep .debs into immutable cache (if missing)
QEMU_BUILD_PKGS=(
    "libffi-dev:arm64"
    "libgio-2.0-dev:arm64"
    "libglib2.0-0t64:arm64"
    "libglib2.0-bin:arm64"
    "libglib2.0-dev-bin:arm64"
    "libglib2.0-dev:arm64"
    "libpcre2-8-0:arm64"
    "libpcre2-dev:arm64"
    "libpkgconf3:arm64"
    "libsysprof-capture-4-dev:arm64"
    "meson:all"
    "ninja-build:arm64"
    "pkgconf-bin:arm64"
    "pkgconf:arm64"
    "python3-pip-whl:all"
    "python3-pycotap:all"
    "python3-setuptools-whl:all"
    "python3-venv:arm64"
)

fetch_deb_if_missing() {
    local cache_dir="$1"
    local pkg_spec="$2"
    local pkg_name="${pkg_spec%%:*}"
    local pkg_arch="${pkg_spec#*:}"
    local existing=""
    existing="$(find "${cache_dir}" -maxdepth 1 -type f -name "${pkg_name}_*_${pkg_arch}.deb" | head -n 1 || true)"
    if [ -n "${existing}" ] && dpkg-deb --info "${existing}" >/dev/null 2>&1; then
        return 0
    fi
    echo "[deb] Downloading ${pkg_spec} ..."
    local tmp_dir="${WORK_RUN}/dl-deb-${pkg_name}-$$"
    mkdir -p "${tmp_dir}"
    if [ "${pkg_arch}" = "all" ]; then
        (cd "${tmp_dir}" && apt-get download "${pkg_name}" >/dev/null)
    else
        (cd "${tmp_dir}" && apt-get download "${pkg_spec}" >/dev/null)
    fi
    local downloaded
    downloaded="$(find "${tmp_dir}" -maxdepth 1 -type f -name "*.deb" | head -n 1)"
    if [ -z "${downloaded}" ]; then
        rm -rf "${tmp_dir}"
        echo "[deb] ERROR: Failed to download ${pkg_spec}" >&2
        exit 1
    fi
    mv -f "${downloaded}" "${cache_dir}/$(basename "${downloaded}")"
    rm -rf "${tmp_dir}"
}

for spec in "${QEMU_BUILD_PKGS[@]}"; do
    fetch_deb_if_missing "${BUILD_DEBS_DIR}" "${spec}"
done

# 3. Extract build-deps, extract QEMU source, apply patches, compile static qemu-x86_64
QEMU_WORK="${WORK_RUN}/qemu-build"
QEMU_LOCAL="${QEMU_WORK}/local"
QEMU_SRC="${QEMU_WORK}/src"
QEMU_OBJ="${QEMU_WORK}/obj"

rm -rf "${QEMU_WORK}"
mkdir -p "${QEMU_LOCAL}" "${QEMU_SRC}" "${QEMU_OBJ}"

echo "[qemu] Extracting local arm64 build dependencies..."
for deb in "${BUILD_DEBS_DIR}"/*.deb; do
    dpkg-deb -x "${deb}" "${QEMU_LOCAL}"
done

# Fix pkg-config prefix paths to point inside QEMU_LOCAL
if compgen -G "${QEMU_LOCAL}/usr/lib/aarch64-linux-gnu/pkgconfig/*.pc" >/dev/null; then
    sed -i "s@^prefix=/usr@prefix=${QEMU_LOCAL}/usr@" "${QEMU_LOCAL}"/usr/lib/aarch64-linux-gnu/pkgconfig/*.pc
fi

echo "[qemu] Extracting QEMU 10.0.13+ds source..."
tar -xJf "${QEMU_TARBALL}" --strip-components=1 -C "${QEMU_SRC}"

echo "[qemu] Applying ARM64 compatibility patch (${PATCH_FILE})..."
patch -d "${QEMU_SRC}" -p1 --batch --forward < "${PATCH_FILE}"

echo "[qemu] Configuring & compiling static ARM64 qemu-x86_64..."
(
    export PATH="${QEMU_LOCAL}/usr/bin:${PATH}"
    export LD_LIBRARY_PATH="${QEMU_LOCAL}/usr/lib/aarch64-linux-gnu${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
    export PYTHONPATH="${QEMU_LOCAL}/usr/lib/python3/dist-packages${PYTHONPATH:+:${PYTHONPATH}}"
    export PKG_CONFIG_PATH="${QEMU_LOCAL}/usr/lib/aarch64-linux-gnu/pkgconfig"

    cd "${QEMU_OBJ}"
    ../src/configure \
        --disable-download \
        --disable-docs \
        --disable-install-blobs \
        --disable-system \
        --target-list=x86_64-linux-user \
        --disable-werror \
        --disable-tools \
        --disable-guest-agent \
        --disable-plugins \
        --disable-debug-info \
        --disable-capstone \
        --disable-gcrypt \
        --disable-gnutls \
        --disable-nettle \
        --disable-slirp \
        --disable-fdt \
        --extra-cflags="-ffile-prefix-map=${REPO_ROOT}=/src -ffile-prefix-map=${WORK_RUN}=/build" \
        --static > "${QEMU_WORK}/configure.log" 2>&1 || {
            echo "[qemu] Configure failed. Tail of configure.log:" >&2
            tail -n 30 "${QEMU_WORK}/configure.log" >&2
            exit 1
        }

    JOBS="$(nproc 2>/dev/null || echo 4)"
    ninja -j"${JOBS}" qemu-x86_64 > "${QEMU_WORK}/build.log" 2>&1 || {
        echo "[qemu] Ninja build failed. Tail of build.log:" >&2
        tail -n 30 "${QEMU_WORK}/build.log" >&2
        exit 1
    }
)

cp -f "${QEMU_OBJ}/qemu-x86_64" "${OUT_RUNTIME}/bin/qemu-x86_64"
chmod 0755 "${OUT_RUNTIME}/bin/qemu-x86_64"

# Verify built qemu-x86_64 is static ARM64 ELF
if ! readelf -h "${OUT_RUNTIME}/bin/qemu-x86_64" | grep -q "AArch64"; then
    echo "[qemu] ERROR: Built qemu-x86_64 is not AArch64!" >&2
    exit 1
fi
if readelf -l "${OUT_RUNTIME}/bin/qemu-x86_64" | grep -q "INTERP"; then
    echo "[qemu] ERROR: Built qemu-x86_64 is dynamically linked (has PT_INTERP)!" >&2
    exit 1
fi
if ! command -v strings >/dev/null 2>&1; then
    echo "[qemu] ERROR: Required 'strings' tool not found (install binutils, e.g. 'apt-get install binutils')." >&2
    exit 1
fi
LEAKED_BUILD_PATHS="$(strings "${OUT_RUNTIME}/bin/qemu-x86_64" | grep -Fc '/work/build/' || true)"
if [ "${LEAKED_BUILD_PATHS}" -ne 0 ]; then
    echo "[qemu] ERROR: Found ${LEAKED_BUILD_PATHS} '/work/build/' path string(s) embedded in qemu-x86_64!" >&2
    exit 1
fi
echo "[qemu] Built static ARM64 qemu-x86_64 successfully: $(sha256sum "${OUT_RUNTIME}/bin/qemu-x86_64")"

# 4. Fetch & assemble x86_64 sysroot from 25 Debian amd64 .debs
SYSROOT_PKGS=(
    "gcc-14-base:amd64"
    "libatomic1:amd64"
    "libblkid1:amd64"
    "libc6:amd64"
    "libffi8:amd64"
    "libgcc-s1:amd64"
    "libgcrypt20:amd64"
    "libglib2.0-0t64:amd64"
    "libgmp10:amd64"
    "libgnutls30t64:amd64"
    "libgpg-error0:amd64"
    "libhogweed6t64:amd64"
    "libidn2-0:amd64"
    "libmount1:amd64"
    "libnettle8t64:amd64"
    "libnspr4:amd64"
    "libnss3:amd64"
    "libp11-kit0:amd64"
    "libpcre2-8-0:amd64"
    "libselinux1:amd64"
    "libsqlite3-0:amd64"
    "libstdc++6:amd64"
    "libtasn1-6:amd64"
    "libunistring5:amd64"
    "zlib1g:amd64"
)

for spec in "${SYSROOT_PKGS[@]}"; do
    fetch_deb_if_missing "${SYSROOT_DEBS_DIR}" "${spec}"
done

SYSROOT_DIR="${OUT_RUNTIME}/x86_64-capsule/sysroot"
SYSROOT_STAGE="${WORK_RUN}/sysroot-stage"
rm -rf "${SYSROOT_STAGE}" "${SYSROOT_DIR}"
mkdir -p "${SYSROOT_STAGE}" "${SYSROOT_DIR}/lib/x86_64-linux-gnu" "${SYSROOT_DIR}/lib64" "${SYSROOT_DIR}/usr/lib"

echo "[sysroot] Extracting 25 Debian amd64 runtime packages..."
for deb in "${SYSROOT_DEBS_DIR}"/*.deb; do
    dpkg-deb -x "${deb}" "${SYSROOT_STAGE}"
done

# Merge usrmerge directories cleanly into sysroot/lib/x86_64-linux-gnu
if [ -d "${SYSROOT_STAGE}/lib/x86_64-linux-gnu" ]; then
    cp -a "${SYSROOT_STAGE}/lib/x86_64-linux-gnu/." "${SYSROOT_DIR}/lib/x86_64-linux-gnu/"
fi
if [ -d "${SYSROOT_STAGE}/usr/lib/x86_64-linux-gnu" ]; then
    cp -a "${SYSROOT_STAGE}/usr/lib/x86_64-linux-gnu/." "${SYSROOT_DIR}/lib/x86_64-linux-gnu/"
fi
ln -sfn "../../lib/x86_64-linux-gnu" "${SYSROOT_DIR}/usr/lib/x86_64-linux-gnu"

# Ensure relative dynamic linker symlink
ln -sfn "../lib/x86_64-linux-gnu/ld-linux-x86-64.so.2" "${SYSROOT_DIR}/lib64/ld-linux-x86-64.so.2"

# Preserve copyright/license notices from extracted amd64 packages
if [ -d "${SYSROOT_STAGE}/usr/share/doc" ]; then
    mkdir -p "${OUT_RUNTIME}/x86_64-capsule/notices"
    for cfile in "${SYSROOT_STAGE}"/usr/share/doc/*/copyright; do
        [ -f "${cfile}" ] || continue
        pkg_dir="$(basename "$(dirname "${cfile}")")"
        cp -f "${cfile}" "${OUT_RUNTIME}/x86_64-capsule/notices/${pkg_dir}.copyright"
    done
fi

# Record sysroot deb metadata for BUILD_MANIFEST.json
python3 - "${SYSROOT_DEBS_DIR}" "${WORK_RUN}/sysroot-debs.json" <<'PY'
import glob, hashlib, json, os, sys
debs_dir, out_json = sys.argv[1], sys.argv[2]
items = []
for p in sorted(glob.glob(os.path.join(debs_dir, "*.deb"))):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    items.append({"filename": os.path.basename(p), "size": os.path.getsize(p), "sha256": h.hexdigest()})
with open(out_json, "w") as f:
    json.dump(items, f, indent=2)
PY

echo "[sysroot] Assembled x86_64 sysroot at ${SYSROOT_DIR} ($(find "${SYSROOT_DIR}" -type f | wc -l) files)"
