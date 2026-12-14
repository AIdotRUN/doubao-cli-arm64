#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_ROOT="${DOUBAO_INSTALL_ROOT:-${HOME}/.local/opt/doubao-cli-arm64}"
BIN_DIR="${DOUBAO_BIN_DIR:-${HOME}/.local/bin}"
ADD_TO_PATH=0
USE_NPM=0
NPM_PREFIX=""
SERVICE_START=0
ENABLE_AUTOSTART=0
WAS_SERVICE_RUNNING=0

usage() {
    cat <<'EOF'
Usage: install-arm64.sh [OPTIONS]

Options:
  --prefix <dir>       Install root directory (default: $HOME/.local/opt/doubao-cli-arm64,
                       or npm global prefix when combined with --npm)
  --bin-dir <dir>      Directory for the 'doubao' symlink (default: $HOME/.local/bin)
  --add-to-path        Idempotently add bin-dir to shell profile (~/.bashrc / ~/.zshrc / ~/.profile)
  --npm                Install offline via 'npm install -g --offline' using the local .tgz
  --service-start      Start background service ('doubao --service-start') after installation
                       so this host stays online in Doubao's Remote Control / Dispatch list
  --enable-autostart   Configure boot autostart (systemd user unit or root SysVinit /etc/init.d)
                       and start the service if already logged in
  -h, --help           Show this help message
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
        --service-start)
            SERVICE_START=1
            shift
            ;;
        --enable-autostart)
            ENABLE_AUTOSTART=1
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

is_service_running() {
    local bin="$1"
    [ -x "${bin}" ] || return 1
    local status_out=""
    if ! status_out="$(TMPDIR=/tmp "${bin}" --service-status 2>&1)"; then
        return 1
    fi
    if printf '%s\n' "${status_out}" | grep -Fq '已开启'; then
        return 0
    fi
    if printf '%s\n' "${status_out}" | grep -Eiq '(^|[^a-z])running([^a-z]|$)' && \
       ! printf '%s\n' "${status_out}" | grep -Eiq 'not running'; then
        return 0
    fi
    return 1
}

stop_existing_service_if_running() {
    local existing_bin="$1"
    if is_service_running "${existing_bin}"; then
        WAS_SERVICE_RUNNING=1
        echo "[install-arm64] Detected running background service via ${existing_bin}; stopping before upgrade..."
        TMPDIR=/tmp "${existing_bin}" --service-stop || true
        TMPDIR=/tmp "${existing_bin}" exit --yes >/dev/null 2>&1 || true
        sleep 2
    fi
}

start_background_service() {
    local bin="$1"
    local attempt=1
    local max_attempts=3
    echo "[install-arm64] Starting background service: TMPDIR=/tmp ${bin} --service-start"
    while [ "${attempt}" -le "${max_attempts}" ]; do
        if [ "${attempt}" -gt 1 ]; then
            echo "[install-arm64] Retrying --service-start (attempt ${attempt}/${max_attempts})..."
            sleep 2
        fi
        if TMPDIR=/tmp "${bin}" --service-start; then
            echo "[install-arm64] Background service started."
            return 0
        fi
        if is_service_running "${bin}"; then
            echo "[install-arm64] Background service is running."
            return 0
        fi
        attempt=$((attempt + 1))
    done
    echo "[install-arm64] WARNING: '${bin} --service-start' exited non-zero after ${max_attempts} attempts (if not logged in yet, run 'doubao login' first, then 'doubao --service-start')." >&2
}

configure_autostart() {
    local bin="$1"
    local bin_dir
    bin_dir="$(dirname "${bin}")"

    if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
        local unit_dir="${HOME}/.config/systemd/user"
        local unit_file="${unit_dir}/doubao-cli.service"
        mkdir -p "${unit_dir}"
        cat > "${unit_file}" <<EOF
[Unit]
Description=Doubao CLI Background Service (Remote Control / Dispatch)
After=network-online.target
Wants=network-online.target

[Service]
Type=forking
Environment=TMPDIR=/tmp
ExecStart=${bin} --service-start
ExecStop=${bin} --service-stop
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
        systemctl --user daemon-reload
        systemctl --user enable doubao-cli.service
        echo "[install-arm64] Configured and enabled systemd user service: ${unit_file}"
    elif [ "$(id -u)" -eq 0 ] && [ -d /etc/init.d ]; then
        local init_script="/etc/init.d/doubao-cli"
        cat > "${init_script}" <<EOF
#!/bin/sh
### BEGIN INIT INFO
# Provides:          doubao-cli
# Required-Start:    \$network \$local_fs \$remote_fs
# Required-Stop:     \$network \$local_fs \$remote_fs
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: Doubao CLI Background Service (Remote Control / Dispatch)
### END INIT INFO

PATH=${bin_dir}:/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
HOME=${HOME}
export HOME
TMPDIR=/tmp
export TMPDIR
if [ -r /etc/profile.d/proxy.sh ]; then
  . /etc/profile.d/proxy.sh
fi

DAEMON="${bin}"

start_with_retry() {
  attempt=1
  while [ "\$attempt" -le 3 ]; do
    if [ "\$attempt" -gt 1 ]; then
      sleep 2
    fi
    if "\$DAEMON" --service-start; then
      return 0
    fi
    if "\$DAEMON" --service-status 2>&1 | grep -Fq '已开启'; then
      return 0
    fi
    attempt=\$((attempt + 1))
  done
  return 1
}

case "\$1" in
  start)
    start_with_retry
    ;;
  stop)
    rc=0
    "\$DAEMON" --service-stop || rc=\$?
    "\$DAEMON" exit --yes >/dev/null 2>&1 || true
    exit "\$rc"
    ;;
  restart)
    "\$DAEMON" --service-stop || true
    "\$DAEMON" exit --yes >/dev/null 2>&1 || true
    sleep 2
    start_with_retry
    ;;
  status)
    exec "\$DAEMON" --service-status
    ;;
  *)
    echo "Usage: \$0 {start|stop|restart|status}"
    exit 1
    ;;
esac
EOF
        chmod 0755 "${init_script}"
        if command -v update-rc.d >/dev/null 2>&1; then
            update-rc.d doubao-cli defaults >/dev/null 2>&1 || true
        else
            local rl
            for rl in 2 3 4 5; do
                if [ -d "/etc/rc${rl}.d" ]; then
                    ln -sfn ../init.d/doubao-cli "/etc/rc${rl}.d/S02doubao-cli"
                fi
            done
        fi
        echo "[install-arm64] Configured SysVinit autostart script: ${init_script}"
    else
        echo "[install-arm64] WARNING: Neither active 'systemctl --user' nor root '/etc/init.d' is available; skipping boot autostart setup." >&2
        echo "[install-arm64] You can manually run '${bin} --service-start' at login or boot." >&2
    fi
}

finalize_service_setup() {
    local bin="$1"
    if [ "${ENABLE_AUTOSTART}" -eq 1 ]; then
        configure_autostart "${bin}"
    fi
    if [ "${SERVICE_START}" -eq 1 ] || [ "${WAS_SERVICE_RUNNING}" -eq 1 ]; then
        start_background_service "${bin}"
    elif [ "${ENABLE_AUTOSTART}" -eq 1 ]; then
        if TMPDIR=/tmp "${bin}" auth status >/dev/null 2>&1; then
            start_background_service "${bin}"
        else
            echo "[install-arm64] NOTE: Not logged in yet; skipping immediate --service-start. Run 'doubao login' and then 'doubao --service-start' to bring this host online."
        fi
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
    stop_existing_service_if_running "${TARGET_BIN_DIR}/doubao"
    echo "[install-arm64] Installing via npm: $(basename "${TGZ_FILE}")"
    npm "${NPM_ARGS[@]}" "${TGZ_FILE}"
    DOUBAO_BIN="${TARGET_BIN_DIR}/doubao"
    echo "[install-arm64] Running self-check: ${DOUBAO_BIN} --version"
    "${DOUBAO_BIN}" --version
    if [ "${ADD_TO_PATH}" -eq 1 ]; then
        add_bin_to_profile "${TARGET_BIN_DIR}"
    fi
    finalize_service_setup "${DOUBAO_BIN}"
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

stop_existing_service_if_running "${BIN_DIR}/doubao"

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

finalize_service_setup "${BIN_DIR}/doubao"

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
