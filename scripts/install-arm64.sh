#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_ROOT="${DOUBAO_INSTALL_ROOT:-${HOME}/.local/opt/doubao-cli-arm64}"
BIN_DIR="${DOUBAO_BIN_DIR:-${HOME}/.local/bin}"
ADD_TO_PATH=0
USE_NPM=0
NPM_PREFIX=""

usage() {
    cat <<'EOF'
Usage: install-arm64.sh [OPTIONS]

Options:
  --prefix <dir>     Install root directory (default: $HOME/.local/opt/doubao-cli-arm64,
                     or npm global prefix when combined with --npm)
  --bin-dir <dir>    Directory for the 'doubao' symlink (default: $HOME/.local/bin)
  --add-to-path      Idempotently add bin-dir to shell profile (~/.bashrc / ~/.zshrc / ~/.profile)
  --npm              Install offline via 'npm install -g --offline' using the local .tgz
  -h, --help         Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --prefix)
            [ "$#" -ge 2 ] || { echo "Missing value for --prefix" >&2; exit 1; }
            INSTALL_ROOT="$2"
            NPM_PREFIX="$2"
            shift 2
            ;;
        --bin-dir)
            [ "$#" -ge 2 ] || { echo "Missing value for --bin-dir" >&2; exit 1; }
            BIN_DIR="$2"
            shift 2
            ;;
        --add-to-path)
            ADD_TO_PATH=1
            shift
            ;;
        --npm)
            USE_NPM=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

ARCH="$(uname -m)"
if [ "${ARCH}" != "aarch64" ] && [ "${ARCH}" != "arm64" ]; then
    echo "[install-arm64] ERROR: Expected Linux ARM64 (aarch64), detected ${ARCH}" >&2
    exit 1
fi

verify_artifact_sha256() {
    local artifact_file="$1"
    local base_name
    base_name="$(basename "${artifact_file}")"
    local sums_file="${SCRIPT_DIR}/SHA256SUMS"
    if [ -f "${sums_file}" ]; then
        local expected
        expected="$(awk -v f="${base_name}" '$2 == f || $2 == ("*" f) { print $1; exit }' "${sums_file}")"
        if [ -z "${expected}" ]; then
            echo "[install-arm64] ERROR: ${base_name} not found in ${sums_file}" >&2
            exit 1
        fi
        local actual
        actual="$(sha256sum "${artifact_file}" | awk '{print $1}')"
        if [ "${actual}" != "${expected}" ]; then
            echo "[install-arm64] ERROR: SHA-256 mismatch for ${base_name}" >&2
            echo "  expected: ${expected}" >&2
            echo "  actual:   ${actual}" >&2
            exit 1
        fi
        echo "[install-arm64] Verified SHA-256 for ${base_name}"
    else
        echo "[install-arm64] WARNING: SHA256SUMS not found in ${SCRIPT_DIR}; skipping checksum verification." >&2
    fi
}

add_bin_to_profile() {
    local target_bin="$1"
    local marker_start="# >>> doubao-cli-arm64 PATH >>>"
    local marker_end="# <<< doubao-cli-arm64 PATH <<<"
    local profile=""
    if [ -n "${ZSH_VERSION:-}" ] || [ -f "${HOME}/.zshrc" ]; then
        profile="${HOME}/.zshrc"
    elif [ -f "${HOME}/.bashrc" ]; then
        profile="${HOME}/.bashrc"
    else
        profile="${HOME}/.profile"
    fi
    touch "${profile}"
    if grep -Fq "${marker_start}" "${profile}"; then
        echo "[install-arm64] PATH block already present in ${profile}"
    else
        {
            echo ""
            echo "${marker_start}"
            echo "export PATH=\"${target_bin}:\$PATH\""
            echo "${marker_end}"
        } >> "${profile}"
        echo "[install-arm64] Added ${target_bin} to ${profile}"
    fi
}

if [ "${USE_NPM}" -eq 1 ]; then
    TGZ_FILE="$(find "${SCRIPT_DIR}" -maxdepth 1 -type f -name 'doubao-cli-*-linux-arm64.tgz' | sort | tail -n 1 || true)"
    if [ -z "${TGZ_FILE}" ]; then
        echo "[install-arm64] ERROR: No doubao-cli-*-linux-arm64.tgz found in ${SCRIPT_DIR}" >&2
        exit 1
    fi
    verify_artifact_sha256 "${TGZ_FILE}"
    NPM_ARGS=(install -g --offline --ignore-scripts --no-audit --no-fund)
    if [ -n "${NPM_PREFIX}" ]; then
        NPM_ARGS+=(--prefix "${NPM_PREFIX}")
        TARGET_BIN_DIR="${NPM_PREFIX}/bin"
    else
        TARGET_BIN_DIR="$(npm prefix -g)/bin"
    fi
    echo "[install-arm64] Installing via npm: $(basename "${TGZ_FILE}")"
    npm "${NPM_ARGS[@]}" "${TGZ_FILE}"
    DOUBAO_BIN="${TARGET_BIN_DIR}/doubao"
    echo "[install-arm64] Running self-check: ${DOUBAO_BIN} --version"
    "${DOUBAO_BIN}" --version
    if [ "${ADD_TO_PATH}" -eq 1 ]; then
        add_bin_to_profile "${TARGET_BIN_DIR}"
    fi
    echo "[install-arm64] Installed successfully. Ensure ${TARGET_BIN_DIR} is in your PATH:"
    echo "  export PATH=\"${TARGET_BIN_DIR}:\$PATH\""
    exit 0
fi

PORTABLE_TAR="$(find "${SCRIPT_DIR}" -maxdepth 1 -type f -name 'doubao-cli-*-linux-arm64-portable.tar.gz' | sort | tail -n 1 || true)"
if [ -z "${PORTABLE_TAR}" ]; then
    echo "[install-arm64] ERROR: No doubao-cli-*-linux-arm64-portable.tar.gz found in ${SCRIPT_DIR}" >&2
    exit 1
fi
verify_artifact_sha256 "${PORTABLE_TAR}"

mkdir -p "${INSTALL_ROOT}" "${BIN_DIR}"
STAGING_DIR="${INSTALL_ROOT}/.staging-$$"
rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_DIR}"

echo "[install-arm64] Extracting $(basename "${PORTABLE_TAR}") ..."
tar -xzf "${PORTABLE_TAR}" -C "${STAGING_DIR}"

TOP_DIR="$(find "${STAGING_DIR}" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort | head -n 1)"
if [ -z "${TOP_DIR}" ]; then
    rm -rf "${STAGING_DIR}"
    echo "[install-arm64] ERROR: Failed to detect top-level directory in ${PORTABLE_TAR}" >&2
    exit 1
fi
echo "[install-arm64] Installing ${TOP_DIR} to ${INSTALL_ROOT}/${TOP_DIR} ..."

DEST_VER_DIR="${INSTALL_ROOT}/${TOP_DIR}"
if [ -d "${DEST_VER_DIR}" ]; then
    rm -rf "${DEST_VER_DIR}.old.$$"
    mv "${DEST_VER_DIR}" "${DEST_VER_DIR}.old.$$"
    mv "${STAGING_DIR}/${TOP_DIR}" "${DEST_VER_DIR}"
    rm -rf "${DEST_VER_DIR}.old.$$"
else
    mv "${STAGING_DIR}/${TOP_DIR}" "${DEST_VER_DIR}"
fi
rm -rf "${STAGING_DIR}"

# Atomically switch current symlink
ln -sfn "${TOP_DIR}" "${INSTALL_ROOT}/.current.tmp.$$"
mv -Tf "${INSTALL_ROOT}/.current.tmp.$$" "${INSTALL_ROOT}/current"

# Atomically create/update bin symlink
ln -sfn "${INSTALL_ROOT}/current/bin/doubao" "${BIN_DIR}/.doubao.tmp.$$"
mv -Tf "${BIN_DIR}/.doubao.tmp.$$" "${BIN_DIR}/doubao"

echo "[install-arm64] Running self-check: ${BIN_DIR}/doubao --version"
"${BIN_DIR}/doubao" --version

if [ "${ADD_TO_PATH}" -eq 1 ]; then
    add_bin_to_profile "${BIN_DIR}"
fi

echo ""
echo "[install-arm64] Installation complete!"
echo "  Binary: ${BIN_DIR}/doubao -> ${INSTALL_ROOT}/current/bin/doubao"
case ":${PATH}:" in
    *":${BIN_DIR}:"*)
        echo "  '${BIN_DIR}' is already in your PATH. Run 'doubao --help' to get started."
        ;;
    *)
        echo "  Add '${BIN_DIR}' to your PATH:"
        echo "    export PATH=\"${BIN_DIR}:\$PATH\""
        ;;
esac
