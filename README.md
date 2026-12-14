# Doubao CLI for Linux ARM64 (`aarch64`)

字节跳动官方 [`@bytedance/doubao-cli`](https://www.npmjs.com/package/@bytedance/doubao-cli) 的 **Linux ARM64 (`aarch64`) 一键可复现移植构建与离线分发流水线**。

支持一行命令拉取官方指定版本（默认 `latest`），在原生 Linux ARM64 主机上**逐字节确定性（Bit-for-Bit Reproducible）**产出离线 `.tgz` npm 安装包、独立便携版 `.tar.gz` 归档及一键本地安装脚本 `install-arm64.sh`，无需目标机器配置内核 `binfmt_misc` 或系统多架构 `amd64` 运行库即可开箱即用。

![Doubao CLI Linux ARM64 扫码登录运行实况](docs/assets/doubao-arm64-qr-login.png)

---

## 核心特性

- **参数化一键可复现构建**：运行 `bash scripts/build-arm64.sh [version]`（默认自动解析官方 `latest`），基于固定 `SOURCE_DATE_EPOCH` 与 `-ffile-prefix-map` 实现跨次清空重建 **5 件发行产物 SHA-256 100% 逐字节恒定一致**。
- **混合真原生替换 + 显式私有转译胶囊架构**：
  - **沙箱开放工具链 100% 真原生 `ARM aarch64` 化**：将 `base-*.zip` 内全部 12 个二进制/共享库及 2 个静态库（`Node.js v22.23.2`、`CPython 3.14.7 + Tcl/Tk 9.0.4` 含 `_dbm`/`_tkinter`、`ripgrep 15.2.0 +NEON`、`realpath`）全量替换为官方 `linux-arm64` 原生版本，动态同步资源清单与宿主内置校验值。
  - **闭源静态 Go 工具单文件 `ARM aarch64` 胶囊化**：将 4 个闭源静态 Go DLC（`design-cli`、`lark-cli-linux-amd64`、`mediakit-cli`、`meegle-cli`）编译封装为单文件原生 `ARM aarch64` PIE 可执行胶囊（运行时通过 `memfd_create` 无落盘驱动内置转译器）。
  - **闭源 C++/Rust 宿主四重定制补丁与私有胶囊隔离**：针对官方私有 Chromium/Aha C++/Rust + 定制 Deno Core/V8 `14.7.173.29` 宿主及 13 个私有 `.so`/辅助进程，封装于 `runtime/x86_64-capsule/`（自带 25 个基础包的私有 `sysroot`），由静态编译的 `ARM aarch64` `qemu-x86_64`（10.0.13+ds）驱动，合入四项关键兼容补丁：
    1. **V8 JIT/Wasm 保护页信号归一化**（`linux-user/signal.c`）：修复匿名 RWX 页转 RO 保护页触发 `SEGV_MAPERR` 导致业务入口退出 `139` 的崩溃；
    2. **全量 `EM_X86_64` 子进程自路由与非 x64 环境净化**（`linux-user/syscall.c`）：内部派生的 `--type=service`、`crashpad-handler`、`doubao_mcp_helper`、`file_utils_host` 自动经内置转译器接管，原生 `aarch64` `/bin/bash` 子进程自动剥离跨架构 `LD_PRELOAD`，**彻底摆脱宿主机 `binfmt_misc` 依赖**；
    3. **PTY 伪终端 `TIOCGDEV` 映射**（`linux-user/ioctls.h`）：消除交互式 TUI 启动时的 `ioctl errno 25` 报错；
    4. **共享服务票据签发与空闲关闭原子互斥**（`dcli_gate` TCG 同步补丁）：彻底根治 `js-service` 5 秒空闲退出临界期 `Hello` 握手前断开（`rc=3 service_unavailable`）的并发竞态。
- **防自杀与自更新保护**：原生 `ARM aarch64` PIE 启动器 `bin/doubao` 彻底移除上游 `update` 实体与更新脚本，安全拦截 `doubao update` / `upgrade` / `--internal-update*` 并输出双语升级指引，防止在线自更新拉取 `x86-64` 二进制覆盖损坏 ARM64 环境。

---

## 快速开始

### 1. 一键构建 ARM64 发行包

在原生 Linux ARM64（Debian 13 / Ubuntu ARM64，具备 `gcc`、`binutils`（`readelf`/`strings`）、`python3`、`node`、`npm`、`curl`、`apt-get`、`dpkg-deb`）主机上执行：

```bash
# 默认拉取官方 latest 版本构建
bash scripts/build-arm64.sh

# 或指定精确版本号构建
bash scripts/build-arm64.sh 2.40.2
```

构建完成后，`./dist/` 产出以下全部文件：
- `dist/doubao-cli-<version>-linux-arm64.tgz`：离线可安装 npm 包（已移除 `postinstall` 联网钩子）
- `dist/doubao-cli-<version>-linux-arm64-portable.tar.gz`：独立便携版完整归档（无需 Node.js / npm）
- `dist/install-arm64.sh`：一键本地安装与自检脚本
- `dist/BUILD_MANIFEST.json` & `dist/SHA256SUMS`：构建溯源台账与 SHA-256 校验表

### 2. 安装与使用

#### 方式 A：一键便携安装（推荐，无需 root、无需 Node/npm）

```bash
bash ./dist/install-arm64.sh --add-to-path
```

默认安装至 `~/.local/opt/doubao-cli-arm64` 并软链接至 `~/.local/bin/doubao`（支持 `--prefix <dir>` 与 `--bin-dir <dir>` 自定义路径）。

#### 方式 B：离线 npm 全局安装

```bash
npm install -g --offline ./dist/doubao-cli-2.40.2-linux-arm64.tgz
```

#### 登录与日常命令

```bash
doubao --version          # 查看版本
doubao login              # 扫码登录/绑定豆包账号（支持 --qr=small|full|png）
doubao auth status        # 验证当前在线登录与设备状态
doubao                    # 启动交互式终端 TUI
doubao -p "你好"           # 单次非交互式对话或管道任务
doubao model list         # 查看当前账号可用模型与推理强度
```

### 3. 豆包「工作电脑」常驻在线与开机自启（Remote Dispatch）

上游 `postinstall` 仅负责下载与安装二进制，不会自动拉起后台守护进程；维持豆包 App/Web 端「工作电脑列表」中「在 `<主机名>` 运行」在线蓝点的是后台远程控制服务 `doubao --service-start`（注意：执行 `doubao logout` 退出或换绑账号会停止该服务，重新 `doubao login` 后需再次执行 `doubao --service-start`）。

#### 日常服务管理命令

```bash
doubao --service-start    # 启动后台常驻服务（保持工作电脑在线）
doubao --service-status   # 查看后台服务运行状态
doubao --service-stop     # 停止后台常驻服务
```

#### 一键开启常驻与开机自启

```bash
bash ./dist/install-arm64.sh --add-to-path --service-start --enable-autostart
```

- `--service-start`：安装完成后自动以干净的 `TMPDIR=/tmp` 启动 `doubao --service-start`。
- `--enable-autostart`：自动配置开机自启（支持 systemd 用户态 `~/.config/systemd/user/doubao-cli.service`，或在无 systemd 的 root 服务器/容器环境中安装 SysVinit `/etc/init.d/doubao-cli`）；若本机已登录则立即拉起服务。
- 升级重装自动保活：覆盖升级已有安装时，若检测到原后台服务处于运行状态，安装脚本会自动先优雅停止再在新版本安装后自动重启。
- 休眠免疫与断线自愈：Dispatch 心跳与启动超时全面改用单调时钟（`performance.now()`）避免 Linux/Android ARM64 设备 Suspend-to-RAM 唤醒后墙钟跳变误判超时，并内置进程内自动退避重连机制以防后台连接瞬断后永久掉线。

---

## 红队自动化验收流水线

仓库内置零信任五门禁红队验收脚本 [`scripts/verify-arm64.sh`](scripts/verify-arm64.sh)（在 `unshare` 私有挂载+网络隔离命名空间、无特权 `nobody` 用户、遮蔽宿主 `amd64` 库并通过 `libseccomp` `SCMP_ACT_NOTIFY` 强制阻断裸 `x86-64` 执行的纯净条件下运行）：

```bash
# 完整执行五大门禁（含清空 ./work 与 ./dist 从零重建 + cmp 逐字节一致性核验 + 双渠道隔离实测）
bash scripts/verify-arm64.sh

# 仅对当前 ./dist 产物快速执行门禁 ①~④
bash scripts/verify-arm64.sh --skip-rebuild
```

五大门禁覆盖：
1. **门禁 ①**：全目录及嵌套 `base`/`dlc`/wheel 归档递归 `file` 与魔数审计（胶囊外 `0` 个 `x86-64` ELF/`.o`/`.a`，`0` 构建路径泄漏）；
2. **门禁 ②**：全量 `ARM aarch64` `ldd` 与胶囊内私有 `sysroot` 动态加载器解析审计（`0` 缺失依赖）；
3. **门禁 ③**：双渠道全新 `$HOME` 离线安装、防自毁更新对抗拦截（假 `npm` 探针 `0` 调用，目录树哈希 `0` 变化）及全量附属工具实跑；
4. **门禁 ④**：80×24 真 PTY 伪终端交互式入口、信号中断与业务路由无崩溃测试；
5. **门禁 ⑤**：清空 `./work` 与 `./dist` 后从零一键重建的 **100% 逐字节 SHA-256 幂等复现验证**。

---

## 目录与工程文档

- [`PLAN_ARM64.md`](PLAN_ARM64.md)：阶段 1 深度逆向拆包、31 个 ELF / ABI 台账与移植架构蓝图
- [`TEST_REPORT.md`](TEST_REPORT.md)：阶段 3 红队对抗审计、IPC 竞态修复验证与逐字节复现终审报告
- [`scripts/build-arm64.sh`](scripts/build-arm64.sh)：参数化一键构建总入口
- [`scripts/install-arm64.sh`](scripts/install-arm64.sh)：一键本地安装器模板
- [`scripts/verify-arm64.sh`](scripts/verify-arm64.sh)：红队五门禁自动化验收脚本
- [`scripts/src/`](scripts/src/)：原生 `ARM aarch64` C 启动器（`doubao_launcher.c`）与单文件胶囊（`elf_capsule.c`）
- [`scripts/patches/qemu-10.0.13-arm64.patch`](scripts/patches/qemu-10.0.13-arm64.patch)：私有静态 QEMU 10.0.13 四重兼容补丁
- [`scripts/lib/`](scripts/lib/)：上游拉取、QEMU/sysroot 构建、附属包原生化重打包与确定性归档模块

## 声明

本项目仅提供面向 Linux ARM64 环境的本地构建脚本、兼容补丁与封装工具链，仓库不包含字节跳动官方闭源二进制载荷。上游 `@bytedance/doubao-cli` 软件本体及其附属组件的权利与许可归原权利人所有。
