# Doubao CLI for Linux ARM64 (`aarch64`)

This package is a self-contained Linux ARM64 (`aarch64`) port of `@bytedance/doubao-cli`.

## Architecture

- **Native ARM64 Entrypoint (`bin/doubao`)**: Native `ARM aarch64` PIE ELF launcher with self-update protection, environment sanitization, and automatic runtime mounting.
- **Native ARM64 Sandbox Base Tools**: `node`, `python3.14` (including Tcl/Tk/Itcl/Thread and `_dbm`/`_tkinter`), `rg`, and `realpath` inside `runtime-bundle/packages/base-*.zip` are 100% native `ARM aarch64` binaries.
- **Native ARM64 DLC Capsules**: The 4 sandbox DLC tools (`design-cli`, `lark-cli-linux-amd64`, `mediakit-cli`, `meegle-cli`) are encapsulated as standalone `ARM aarch64` PIE ELF capsules that run via the bundled static QEMU without requiring host `binfmt_misc`.
- **Isolated Private Translation Capsule (`runtime/x86_64-capsule/`)**: Closed-source C++/Rust host components (`doubao`, `doubao_mcp_helper`, `file_utils_host`, private shared libraries, and `sbox`) run via a custom-patched static `ARM aarch64` `qemu-x86_64` (`runtime/bin/qemu-x86_64`) with a private Debian `amd64` glibc sysroot (`runtime/x86_64-capsule/sysroot/`), zero host `binfmt_misc` or multiarch dependency.

## Installation

### Option 1: Portable One-Click Installer (Recommended, no root required)

```bash
bash ./install-arm64.sh
# Or add ~/.local/bin to PATH automatically:
bash ./install-arm64.sh --add-to-path
# Or also start Remote Dispatch background service & enable boot autostart:
bash ./install-arm64.sh --add-to-path --service-start --enable-autostart
```

### Option 2: Offline npm Global Install

```bash
npm install -g --offline ./doubao-cli-<version>-linux-arm64.tgz
```

## 3. 豆包「工作电脑」常驻在线与开机自启（Remote Dispatch）

`postinstall` 仅负责安装二进制，不会自动拉起后台守护进程；维持「在 `<主机名>` 运行」在线蓝点的是 `doubao --service-start`（执行 `doubao logout` 换绑账号后需重新执行 `doubao --service-start`）。

```bash
doubao --service-start    # 启动后台常驻服务
doubao --service-status   # 查看后台服务运行状态
doubao --service-stop     # 停止后台常驻服务
```

一键安装并开启常驻与开机自启（自动适配 systemd 用户态服务或 root SysVinit `/etc/init.d/doubao-cli`，升级重装时若原服务在运行会自动停旧启新）：

```bash
bash ./dist/install-arm64.sh --add-to-path --service-start --enable-autostart
```

## Upgrading

Built-in online self-update (`doubao update` / `doubao upgrade`) is intentionally disabled to prevent official x86-64 updates from overwriting the ARM64 runtime. To upgrade, rebuild with:

```bash
bash scripts/build-arm64.sh [version]
bash ./dist/install-arm64.sh
```
