# Doubao CLI 2.40.2 · Linux ARM64 红队终版验收报告

**发布判定　PASS**　2026-12-13，11FK 本机。首轮 5 项缺陷在本版验收范围内关闭，另有一项 P3 构建预检问题，不阻断本批发布。无参全量验收和同批复测均退出 **0**。五件发行文件重建前后 SHA-256 相同，另用 `cmp` 逐字节核验，五件均相同。两轮 12 个 PTY 用例未复现 `rc=3`。

| 亲自执行的命令 | 本地起止时间 | ① 架构与清单 | ② 依赖 | ③ 安装与 CLI | ④ PTY | ⑤ 重建 | A/B 失败位图 | rc |
|---|---|---|---|---|---|---|---|---:|
| `bash scripts/verify-arm64.sh` | 22:21:13–22:28:09 | PASS | PASS | PASS | PASS | PASS | 0 / 0 | 0 |
| `bash scripts/verify-arm64.sh --skip-rebuild` | 22:28:17–22:33:30 | PASS | PASS | PASS | PASS | SKIP | 0 / 0 | 0 |

两轮使用同一验收脚本，其 SHA-256 为 `97db6869459d7fca9c4f4d7ea18413465fb8941dd8465cb635830b885fac1f35`。没有在两轮间修改脚本或替换发行包。主运行每路观察到 30 次 QEMU 执行，复测每路 31 次，均来自包内审计树或本路安装树。每路实际业务触发直接 x86 执行拒绝 0 次。完整 stdout 与 stderr 合并日志、子命令退出码和清理结果见附录。

### [P3] 区分扫描工具失败与路径零命中 — scripts/lib/build_qemu_sysroot.sh:188

独立构建的预检使用 `strings … | grep -Fc '/work/build/' || true`。末尾的 `|| true` 也会消化 `strings` 执行失败。原样提取第 188–192 行对含一条路径的样本测试，正常工具链拒绝样本（rc=1），PATH 仅提供 grep 时报告找不到 strings，却返回 0。建议构建侧直接读取二进制，或只允许 grep 因无匹配返回 1，并单独检查 strings 的状态。

该问题限于单独构建的预检。11FK 提供 strings，本轮成品另由门禁 ① 直接读取，反例也验证了污染会被门禁拒绝。它没有改变本批文件的检测结果或业务退出码。按本次授权，保留构建脚本原状。

## 门禁 ④ 的 PTY 与服务切换

每次均使用新的 80×24 控制终端和 `TERM=xterm-256color`。表中时间为观测到退出或首次发信号的单调时长。独立中断另启一个前端，约 3 秒时检查其仍存活并发 SIGINT，4 秒后若未退出再发 SIGTERM。独立中断的 4 表示该进程最终报告未登录，不能据此断言由 SIGINT 直接终止。

| 验收 / 渠道 | 无参 `doubao` | 独立无参中断 | `doubao --list --json` |
|---|---|---|---|
| 全量 A | 4.76 s，自退 4 | 3.02 s，SIGINT，rc=4 | 5.81 s，rc=4 |
| 全量 B | 21.23 s，自退 4 | 3.09 s，SIGINT → SIGTERM，rc=4 | 8.63 s，rc=4 |
| 复测 A | 18.64 s，自退 4 | 3.01 s，SIGINT，rc=4 | 5.48 s，rc=4 |
| 复测 B | 23.69 s，自退 4 | 3.24 s，SIGINT → SIGTERM，rc=4 | 12.42 s，rc=4 |

12 次输出各 87 字节，均含 `login_required`。没有命中服务不可用、SIGSEGV、SIGABRT、SIGILL、ioctl errno 25 或格式错误。复测 A 的上一条命令在 22:29:20.084102 连到旧实例，裸 PTY 在 22:29:29.012728 开始发现，出现 `control_error=io` 和 `absent` 后，同一 PID 27682 在 22:29:35.000468 连到新实例。两轮共四路，每路回收 2 个后台进程，余下子进程数均为 0。

**附加切换实测**　指定两轮结束后，使用同一便携归档、独立临时 HOME 和验收脚本的命名空间、通知过滤、监督及 PTY 函数。每次单独运行一次 `--list --json`，从退出开始按单调时钟计时，分别等 3.090、4.235、7.562、8.300 秒，再单次启动无参 PTY。首组沿用原服务，后三组均切换至新实例，共观测到 4 个服务 ID。四次列表和四次 PTY 均给出未登录提示并返回 4。监督进程原始状态 16 对应失败位图 0，外层断言返回 0。附加测试和两轮主验收分开计数。

## 首轮缺陷及本轮处置

首轮记录只用于说明复现条件。首轮无参验收（20:31:51–20:39:55）因门禁 ⑤ 退出 1，五件产物仅安装器相同。同批复测（20:40:00–20:44:00）因门禁 ④ 的 A 渠道失败退出 1，位图为 8。下列复核和附录均使用本轮实测，未计入构建方自测次数。

### 1. [P1] 共享服务在 Hello 前空闲退出

首轮 A 在上一前端连入约 8.3 秒后开始发现服务。客户端在 `service_client.cc:385` 报错，下一前端发现端点消失，随后由新实例接管。首轮失败摘录如下。

```text
[A/4] FAIL PTY 80x24 doubao observe=1.13s alive=True signals=['SIGINT', 'SIGTERM'] rc=3 bytes=80 head='service_unavailable: 共享服务正在停止或拒绝连接，请稍后重试\r\n'
20:40:48.575101  Connected to shared service 21baa191-f7c0-4bcf-9960-1c1aaeb9128e
20:40:56.878780  [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
20:40:57.254326  [ServiceIPC] stage=failed connected=0 reason=共享服务正在停止或拒绝连接，请稍后重试
20:40:57.998663  [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29852
20:41:01.938274  Connected to shared service 3e4684ed-7dee-4d67-a7e2-8dbafad29c1f
```

**改动审查**　`scripts/patches/qemu-10.0.13-arm64.patch:155–166,189–248` 为指定 guest 服务设置了进程内状态。加载器同时限定参数恰为 `--type=service`、文件名后缀、ELF 入口、代码区范围和 SHA-256。TCG 在票据签发、空闲判断和 Hello 三处调用 `dcli_gate`。发票先完成时窗口至少延至本次时间加 5,000,000 微秒，窗口内阻止空闲关闭。空闲关闭先完成时以 `UINT64_MAX` 标记终态，此后拒绝发票。两者在同一 64 位状态上比较并交换。循环只在原子竞争失败后重新读取状态。

**错误传播**　`scripts/src/doubao_launcher.c:449–461` 最终单次 `execv` 交给 QEMU，启动失败返回 127。验收中的每组 PTY 各执行一次，累积失败位，独立信号用例无法覆盖先前失败。脚本现在同时拒绝输出含 `service_unavailable` 的结果。未发现启动器或验收脚本重跑失败命令、改写业务退出码。原 guest 有自己的发现流程。主运行 B 的 PID 26458 先记录端点缺失和一次连接警告，随后同一 PID 连入另一服务。该次无参 PTY 输出未登录提示并退出 4，未出现首轮的终止性失败。

**独立验证**　对上游与重建后的 `guest/doubao` 做字节比对，仅替换一处 base MD5 后完全相同。按 `readelf -lW` 的可执行段文件偏移和长度计算 SHA-256，得到补丁限定的 `ca937ddaf90ba8f40cfd4386726be2cee86e06d43dfd5695155b43f6d611b66c`。用 `nm` 定位符号，仅对 UID 65534 且可执行文件与本次安装树 QEMU 为同一文件的进程只读采样。A、B 的服务均有非零 `dcli_base` 和票据截止时间，A 服务同一 PID 的截止时间随请求更新。对照进程相应值为 0。

另从本次已打补丁的 `target/i386/tcg/translate.c` 原样提取状态和辅助函数，引用同一源码树的 `qemu/atomic.h`。用 `gcc -std=gnu11 -O2 -pthread` 编译临时驱动，检查窗口边界、延期、过期、关闭后拒签，再用屏障让两线程在同一时间值争用 10,000 次，断言只有一个操作获准且最终状态一致。初次编译缺少 QEMU 的编译期断言定义，补入等价的 `_Static_assert` 后编译和运行均退出 0。该项只验证辅助函数，整机行为另看 PTY 和服务切换实测。

### 2. [P1] QEMU 构建目录及 GNU Build ID 漂移

首轮两份 5,368,264 字节的 QEMU 含 22 处时间与 PID 组成的运行标识。统一标识后仅剩偏移 584–603 的 Build ID 不同。此次 `scripts/build-arm64.sh:67–72,127` 加构建锁、固定版本下的 `stage` 并清理旧树。`scripts/lib/build_qemu_sysroot.sh:161` 为源码和构建目录传入 `-ffile-prefix-map`。保留了真实 Build ID。重建前后 QEMU 的 SHA-256 均为 `07da2c8f62ab4a1dee20da8dea6736dd0a4e61e6c9c75c0283e4927cc345faeb`，`readelf -n` 均为 `c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d`。两轮双渠道复核构建路径命中均为 0。

### 3. [P1] base 冒烟测试写入本机 Python 字节码

首轮 7,041 个 ZIP 成员中有 18 个带构建路径的 `.pyc` 随运行标识变化，并影响 base MD5 和 guest 主程序。`scripts/lib/repack_runtime_bundle.py:405–425` 设置 `PYTHONDONTWRITEBYTECODE=1` 和 `-B`，冒烟后检查路径再打包。本轮 base 共 7,023 个成员，3 个 `.pyc` 与 ARM64 CPython 输入包中的名称、内容逐一相同，新增 0、变化 0。base MD5 前后均为 `662bdfddc4776b60ba8dc138dd599f7a`。两轮双渠道均检查 ZIP 成员解压后的数据、成员名、附加字段、注释及软链接内容，构建路径命中均为 0。

### 4. [P2] 实时时间戳和 npm 归档不确定

首轮 `built_at_utc` 从 12:19:24Z 变为 12:35:04Z，两个归档、构建清单及校验和文件均漂移。`scripts/lib/package_dist.py:195–220,242–244,289–341` 使用 `SOURCE_DATE_EPOCH` 派生清单时间和 tar 时间，按名称排序、统一属主，并用 `gzip -n` 生成便携包、嵌套运行时及 npm 的 `package/` 归档，检查 tar 与 gzip 退出码。本轮清单两次均为 `2026-01-01T00:00:00Z`，属于默认源时间。npm 外层 8 个成员的 mtime 均为 1767225600，UID/GID 为 0/0。三份 gzip 头的时间及标志均为 0。五件产物按原字节直接比较，详见门禁 ⑤。

### 5. [P2] guest 文件清单过期

首轮原清单有 35 项，删除更新器和替换 ZIP 后 6 项找不到，另有主程序及资源清单 2 项哈希错误。`scripts/lib/package_dist.py:130–192,253` 先将原件保留为 `runtime/PROVENANCE_UPSTREAM_MANIFEST.json`，再按当前 guest 普通文件重建文件表，排除根目录的清单自身、README 和符号链接。当前清单列出 34 项。两轮两个包均校验路径集合、重复条目、大小、SHA-256 和来源清单，结果为 34/34，原件与官方归档中对应文件逐字节一致。来源清单保留历史路径，仅供追溯。

## 门禁 ⑤ 的五件原始产物

无参模式先记录 `dist/`，临时移出 Orca 的六份 `work/.specs` 文档，再删除 `work/`、`dist/` 下全部内容并断言为空。随后执行 `bash ./scripts/build-arm64.sh </dev/null`，保留上游缓存。构建返回 0，解析版本为 2.40.2，上游 linux-x64 包的 SHA-256 为 `1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f`。门禁比较排序后的完整 SHA-256 列表，并核对本批的文件集合、构建清单和 `sha256sum -c SHA256SUMS`。

外层记录器另为每个旧文件保留只读句柄，脚本结束后以该句柄为标准输入执行 `cmp - dist/<文件>`。旧路径已被删除，比较的仍是删除前的字节。这里没有替换日期、路径、Build ID 或任何其他内容。两轮的五次 `cmp` 结果均见附录。

| 文件 | 字节数（重建前 → 后） | 重建前 SHA-256 | 重建后 SHA-256 | cmp rc |
|---|---:|---|---|---:|
| `BUILD_MANIFEST.json` | 10360 → 10360 | `e5ec589d7a5be942f226510036dd297100f983a2edfd0b36a4f76dc3a801e1f7` | `e5ec589d7a5be942f226510036dd297100f983a2edfd0b36a4f76dc3a801e1f7` | 0 |
| `SHA256SUMS` | 381 → 381 | `124bbf545ed5578cb5425be1abe47779299c2abf7f389150f2699b69a69c0b5d` | `124bbf545ed5578cb5425be1abe47779299c2abf7f389150f2699b69a69c0b5d` | 0 |
| `doubao-cli-2.40.2-linux-arm64-portable.tar.gz` | 242639868 → 242639868 | `23612b03419fcac2261a5a0809edf6423c16c07ca357441662a0db8d5e6dfaf0` | `23612b03419fcac2261a5a0809edf6423c16c07ca357441662a0db8d5e6dfaf0` | 0 |
| `doubao-cli-2.40.2-linux-arm64.tgz` | 242250178 → 242250178 | `2d6edbc5faf18132db4746cef0359919d485de69ae7062d9035d6c0964a84ba9` | `2d6edbc5faf18132db4746cef0359919d485de69ae7062d9035d6c0964a84ba9` | 0 |
| `install-arm64.sh` | 12471 → 12471 | `618b0d08c711456a82bbf526436c7c70d49e2936ed480f00081441c467773daf` | `618b0d08c711456a82bbf526436c7c70d49e2936ed480f00081441c467773daf` | 0 |

## 验收方法与门禁 ① 至 ③

- 11FK 原生 Linux `aarch64`，Debian 13.8，内核 `5.10.209-android12-9-00019-g4ea09a298bb4-ab12292661`，glibc 2.41，GCC 14.2.0，Python 3.13.5，Node 24.24.0，npm 11.21.3，file 5.46。时间采用 Asia/Shanghai，日志中的 `elapsed` 和 PTY 观察时间采用单调时钟，墙钟与单调时钟的差值可能不同。
- 每路创建独立挂载和网络命名空间，`dist` 只读，私有 `/tmp` 位于本工作树 `work/verify`。清空继承环境和附加组，切换为 `nobody`（UID 65534）。每路使用全新 HOME，A 通过 `bash ./dist/install-arm64.sh --add-to-path` 安装，B 通过 `npm install -g --offline --prefix "$HOME/.npm-global" ./dist/doubao-cli-2.40.2-linux-arm64.tgz` 安装本地包。
- 宿主 binfmt 注册的标志为 `OCF`，隐藏目录仍可能使用内核持有的解释器。脚本遮蔽宿主 amd64 库目录、`/lib64` 和 binfmt 目录，同时用 `seccomp_notify` 拒绝测试树直接执行 x86-64 ELF 及一切 `execveat`。每路只允许直接执行 x86 加载器的对照探针触发一次拒绝（errno 8），并检查实际 QEMU 可执行路径。该方案模拟缺少隐式翻译时的依赖条件，保留宿主注册，未验证物理卸载或针对恶意进程的隔离强度。

| 每轮每路的实测项目 | A 便携包 | B 本地 npm 包 |
|---|---:|---:|
| ① `find` 与 `file` 普通文件数 / rc | 6,140 / 0 | 6,143 / 0 |
| guest 文件表 / 胶囊 ELF 清单 | 34/34、327/327 | 34/34、327/327 |
| QEMU / 解压后 base 中的构建路径命中 | 0 / 0 | 0 / 0 |
| AArch64 ELF / ar 成员 / AArch64 LLVM 位码 | 18 / 2 / 1 | 18 / 2 / 1 |
| 胶囊外 x86-64 ELF、对象或静态库 / 上游更新器 | 0 / 0 | 0 / 0 |
| ② ARM `ldd` / 私有 loader `--list` / 缺失或错误 | 17 / 14 / 0 | 17 / 14 / 0 |
| ③ 安装树快照条目数 / 普通文件数 | 442 / 387 | 450 / 392 |
| 更新探针调用 / 安装树变化 | 0 / 0 | 0 / 0 |

**门禁 ①**　展开外层归档、B 的 `runtime.tar.gz`、1 个 base、4 个 DLC 及嵌套 pip wheel。比对 ZIP 清单路径与 MD5、ELF 机器码、ar 各成员和 `python.o` 的位码目标及已知 SHA-256。18 个 ARM ELF 含启动器、QEMU、12 个 base 文件及 4 个 DLC 外壳。封装内的 DLC 载荷仍为 x86-64。327 个胶囊 ELF 包括 14 个 guest 和 313 个 sysroot 文件。门禁 ② 另用 `readelf` 确认 ARM64 静态 PIE QEMU 无 `PT_INTERP` 和 `DT_NEEDED`。

**门禁 ③**　两次安装均核对入口、已安装 QEMU 和 5 个 ZIP。版本、100 行中文帮助、服务状态各返回 0。`auth status`、`--list --json` 和 `-p "update readme" --json` 均返回 4 并提示登录。对抗阶段将假 npm 置于 PATH 首位并注入上游安装及更新变量。六种更新命令均返回 2 且在 stderr 明确拦截。更新前后比较安装树内容、模式和链接目标。Node、Python（含 `_dbm` 和 `_tkinter`）、rg、realpath、lark、mediakit、meegle 冒烟均为 0。design-cli 对不支持的 `--version` 输出 `unknown flag: --version` 并返回预期的 2。

**永久回归断言**　`scripts/verify-arm64.sh:235–270` 增加独立文件集合和来源校验。来源 SHA-256 来自直接读取官方 2.40.2 归档中的顶层 `manifest.json`。路径检测按字节查找 `/work/build/` 和当前仓库绝对路径，不依赖 `strings` 的行格式。用临时副本调用相同的 `check_repack()`，先使正确样本通过，再分别引入摘要损坏、过期文件表、解压后才可见的字节码路径污染、QEMU 路径污染、来源文件缺失，五例均被拒绝，恢复正确样本后通过。反例驱动和 `bash -n scripts/verify-arm64.sh` 均返回 0。

## 判定范围与残留风险

- 本次发布判定仅覆盖 11FK 上的 2.40.2、现有工具链和相同上游缓存。没有变更构建根目录、清空共享依赖缓存或跨主机复现。`latest`、apt 包、工具链、权限掩码或 `SOURCE_DATE_EPOCH` 改变时要重新验收。无参验证会清空两目录，需确保已有用于比对的同版五件产物，并避免并发构建。
- `dcli_gate` 限于本版指定映像、服务启动参数和代码位置。上游变更时需重新核对。5 秒保护窗、有限次服务切换和信号观测不能证明任意负载、长时间挂起或所有并发调度都安全。
- 宿主 ARM64 glibc 仍参与原生动态程序执行。QEMU 链接日志有静态 glibc 名称和用户查询相关警告，以及已有局部变量 `envc` 遮蔽警告。离线测试不覆盖在线 DNS、异构 NSS 或其他发行版。
- npm 11.21.3 在隔离网络下安装本地包成功，但 npm 自身日志有访问 `https://registry.npmjs.org/npm` 的失败记录。假 npm 调用数仅统计安装后的更新对抗阶段。未覆盖真实账号、登录后的交互界面、模型调用、完整工具链业务、长期服务运行或沙箱安全性。

## 清理和文件状态

`ps` 中 UID 65534 或进程名匹配 QEMU、doubao、crashpad 的进程为 0。`work/verify`、临时驱动及其展开目录、测试用 `/tmp` 目录均已清理。检查并清除了测试前已存在的 `/tmp/doubao-audit-v35p4T` 空目录及两个零字节锁文件、空的 `/tmp/dcli-0` 和 `scripts/lib/__pycache__` 的两份本地构建脚本字节码。未修改其他进程或系统 binfmt 设置。

`git status --porcelain=1 -uall` 返回 0，仍列出既有未跟踪的计划、报告和脚本源码。相对起始文件列表只减少上述两个 `.pyc`，未纳入 `dist`、`work`、`upstream` 或大型产物。交付修改为 `scripts/verify-arm64.sh` 和 `TEST_REPORT.md`，未暂存或提交。两轮前后 12 个脚本及源码文件、6 份调度文档与五件产物的 SHA-256 复核均一致。

## 验收原始记录

下列折叠块保留两轮全部命令输出与返回值，仅去掉行尾空格。以 `$` 开头的首尾行和最后的 `cmp` 行来自外层记录器。监督进程使用 `16 + 失败位图` 区分用例与框架异常，位图为 0 时返回 16，顶层脚本返回 0。其余诊断分别列明命令或提取范围。

<details>
<summary>全量重建与双渠道验收，脚本及外层记录器 rc=0</summary>

```text
$ bash scripts/verify-arm64.sh 2026-12-13T22:21:13+0800
[5] Pre-build inventory
[before] 2026-12-13T22:21:13+08:00
BUILD_MANIFEST.json 7934 bytes mode=644
SHA256SUMS 381 bytes mode=644
doubao-cli-2.40.2-linux-arm64-portable.tar.gz 242641106 bytes mode=644
doubao-cli-2.40.2-linux-arm64.tgz 242249110 bytes mode=644
install-arm64.sh 6871 bytes mode=755
f366521d027ce95cd3504a4ffe5e70f4fd2d99f3e82e2e2f8bd3f22fd05d4754  BUILD_MANIFEST.json
a8fc1466431bfab2ce86da0c1f9831bf0da0101ed6480169c403a63d66547629  SHA256SUMS
9303aebba9f24dfe31afcfd59ce85329bdb48ef3618012b211dcceaaa115321b  doubao-cli-2.40.2-linux-arm64-portable.tar.gz
9f90c319f453bb688a5bc0954342c0531bf932c3a33e5788d049a0c87b077906  doubao-cli-2.40.2-linux-arm64.tgz
1dae3bd91199730e7e61cf07c4e3ed2232a5de59c90e882a8981d9d2c70b8a3e  install-arm64.sh
version 2.40.2
target_arch linux-arm64
built_at_utc 2026-01-01T00:00:00Z
upstream_linux_x64_sha256 1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f
launcher {'path': 'bin/doubao', 'arch': 'aarch64', 'sha256': 'a92a5efc45b9fe0855ad7cacdfd3439c2b26f2f3de6767294c67ddc144356934'}
qemu {'path': 'runtime/bin/qemu-x86_64', 'arch': 'aarch64-static', 'sha256': '07da2c8f62ab4a1dee20da8dea6736dd0a4e61e6c9c75c0283e4927cc345faeb'}
base MD5 662bdfddc4776b60ba8dc138dd599f7a
[5] work and dist empty. Running bash ./scripts/build-arm64.sh
[build] Resolved @bytedance/doubao-cli@latest -> 2.40.2
[build] Reusing cached upstream npm package at /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/npm-package (v2.40.2)
[build] Verifying/fetching official linux-x64 archive via upstream/run-as-x64.mjs ...
[build] Fetch result: {"status":"cached","path":"/root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz","version":"2.40.2","sha256":"1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f","root":"doubao-cli-2.40.2-linux-x64"}
[build] Extracting /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz ...
[build] Populating isolated x86_64-capsule/guest/ (removing upstream updater & scripts)...
[build] Building static ARM64 qemu-x86_64 and assembling x86_64 sysroot...
[qemu] Using cached /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/arm64-deps/qemu/qemu_10.0.13+ds.orig.tar.xz
[qemu] Extracting local arm64 build dependencies...
[qemu] Extracting QEMU 10.0.13+ds source...
[qemu] Applying ARM64 compatibility patch (/root/orca/workspaces/doubao-cli-arm64/port-arm64/scripts/patches/qemu-10.0.13-arm64.patch)...
patching file linux-user/signal.c
patching file linux-user/syscall.c
patching file linux-user/ioctls.h
patching file linux-user/elfload.c
patching file target/i386/helper.h
patching file target/i386/tcg/translate.c
[qemu] Configuring & compiling static ARM64 qemu-x86_64...
[qemu] Built static ARM64 qemu-x86_64 successfully: 07da2c8f62ab4a1dee20da8dea6736dd0a4e61e6c9c75c0283e4927cc345faeb  /root/orca/workspaces/doubao-cli-arm64/port-arm64/work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64
[sysroot] Extracting 25 Debian amd64 runtime packages...
[sysroot] Assembled x86_64 sysroot at /root/orca/workspaces/doubao-cli-arm64/port-arm64/work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot (320 files)
[build] Compiling native ARM64 PIE bin/doubao launcher...
[build] Compiling native ARM64 PIE DLC capsule stub...
[build] Repacking runtime-bundle (native ARM64 base + ARM64 ELF DLC capsules)...
v22.23.2
ripgrep 15.2.0 (rev e89fff89ac)

features:+pcre2
simd(compile):+NEON
simd(runtime):+NEON

PCRE2 10.45 is available (JIT is available)
/tmp
aarch64 OK
[deps] Using cached /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/arm64-deps/base-arm64/node-v22.23.2-linux-arm64.tar.xz
[deps] Using cached /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/arm64-deps/base-arm64/ripgrep-15.2.0-aarch64-unknown-linux-gnu.tar.gz
[deps] Using cached /root/orca/workspaces/doubao-cli-arm64/port-arm64/upstream/arm64-deps/base-arm64/cpython-3.14.7+20260901-aarch64-unknown-linux-gnu-install_only.tar.gz
[deps] Extracted native ARM64 realpath from coreutils_9.7-3_arm64.deb
[base] Extracting packages/base-c44f10a07250409a3a80bb34640098cb.zip (preserving symlinks & permissions)...
[base] Extracting standalone ARM64 CPython 3.14.7 + Tcl/Tk...
[base] Smoke-testing native ARM64 node, python3.14 (_dbm, _tkinter), rg, realpath...
[base] Repacking native ARM64 base zip...
[base] Patched base MD5 in guest/doubao (1 occurrence(s)): c44f10a07250409a3a80bb34640098cb -> 662bdfddc4776b60ba8dc138dd599f7a
[dlc] Encapsulated design-cli (design-cli): d69d28f79060f5613966664b04138e21 -> 437bc849fb7c5615c4385a8e79f54492
[dlc] Encapsulated lark-cli-linux-amd64 (lark-cli): 650226fce011347c707c1a9ed5211981 -> 33890781c0522c97dc40fe82175eea30
[dlc] Encapsulated mediakit-cli (mediakit-cli): e20ee8ae73ea9a1d840fb35410718102 -> 87d838e86a19bf68e465243a3a6f5991
[dlc] Encapsulated meegle-cli (meegle-cli): 41028621988e9514eec5e1fd69db7e89 -> ac68a7c7f23ad8a8ec5726c891ee2d77
[repack] Completed runtime-bundle native repack and DLC encapsulation.
[build] Packaging final deliverables into /root/orca/workspaces/doubao-cli-arm64/port-arm64/dist ...
[package] Saved upstream manifest to PROVENANCE_UPSTREAM_MANIFEST.json and refreshed guest/manifest.json (34 files).
[package] Verifying all guest x86-64 ELFs via bundled qemu-x86_64 + sysroot loader...
[package] Verified 14 guest ELFs (0 missing libs) and 313 sysroot ELFs.
[package] Verified 0 x86-64 ELFs outside runtime/x86_64-capsule/.
[package] Creating doubao-cli-2.40.2-linux-arm64-portable.tar.gz ...
[package] Creating embedded runtime.tar.gz for offline npm package...
[package] Creating deterministic npm tarball doubao-cli-2.40.2-linux-arm64.tgz ...
[package] All artifacts written to /root/orca/workspaces/doubao-cli-arm64/port-arm64/work/build/2.40.2/stage/dist-stage:
  f366521d027ce95cd3504a4ffe5e70f4fd2d99f3e82e2e2f8bd3f22fd05d4754  BUILD_MANIFEST.json
  9303aebba9f24dfe31afcfd59ce85329bdb48ef3618012b211dcceaaa115321b  doubao-cli-2.40.2-linux-arm64-portable.tar.gz
  9f90c319f453bb688a5bc0954342c0531bf932c3a33e5788d049a0c87b077906  doubao-cli-2.40.2-linux-arm64.tgz
  1dae3bd91199730e7e61cf07c4e3ed2232a5de59c90e882a8981d9d2c70b8a3e  install-arm64.sh
[build] SUCCESS! Linux ARM64 build complete for @bytedance/doubao-cli@2.40.2.
total 463M
-rw-r--r--. 1 root root 7.8K Dec 13 14:24 BUILD_MANIFEST.json
-rw-r--r--. 1 root root  381 Dec 13 14:24 SHA256SUMS
-rw-r--r--. 1 root root 232M Dec 13 14:24 doubao-cli-2.40.2-linux-arm64-portable.tar.gz
-rw-r--r--. 1 root root 232M Dec 13 14:24 doubao-cli-2.40.2-linux-arm64.tgz
-rwxr-xr-x. 1 root root 6.8K Dec 13 12:05 install-arm64.sh
[5] build rc=0
[after] 2026-12-13T22:24:33+08:00
BUILD_MANIFEST.json 7934 bytes mode=644
SHA256SUMS 381 bytes mode=644
doubao-cli-2.40.2-linux-arm64-portable.tar.gz 242641106 bytes mode=644
doubao-cli-2.40.2-linux-arm64.tgz 242249110 bytes mode=644
install-arm64.sh 6871 bytes mode=755
f366521d027ce95cd3504a4ffe5e70f4fd2d99f3e82e2e2f8bd3f22fd05d4754  BUILD_MANIFEST.json
a8fc1466431bfab2ce86da0c1f9831bf0da0101ed6480169c403a63d66547629  SHA256SUMS
9303aebba9f24dfe31afcfd59ce85329bdb48ef3618012b211dcceaaa115321b  doubao-cli-2.40.2-linux-arm64-portable.tar.gz
9f90c319f453bb688a5bc0954342c0531bf932c3a33e5788d049a0c87b077906  doubao-cli-2.40.2-linux-arm64.tgz
1dae3bd91199730e7e61cf07c4e3ed2232a5de59c90e882a8981d9d2c70b8a3e  install-arm64.sh
version 2.40.2
target_arch linux-arm64
built_at_utc 2026-01-01T00:00:00Z
upstream_linux_x64_sha256 1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f
launcher {'path': 'bin/doubao', 'arch': 'aarch64', 'sha256': 'a92a5efc45b9fe0855ad7cacdfd3439c2b26f2f3de6767294c67ddc144356934'}
qemu {'path': 'runtime/bin/qemu-x86_64', 'arch': 'aarch64-static', 'sha256': '07da2c8f62ab4a1dee20da8dea6736dd0a4e61e6c9c75c0283e4927cc345faeb'}
base MD5 662bdfddc4776b60ba8dc138dd599f7a
[5] identical SHA-256 inventory
BUILD_MANIFEST.json: OK
doubao-cli-2.40.2-linux-arm64-portable.tar.gz: OK
doubao-cli-2.40.2-linux-arm64.tgz: OK
install-arm64.sh: OK
[dist] inventory and sha256sum -c rc=0
======== channel A ========
[A] masked/absent /lib/x86_64-linux-gnu
[A] masked/absent /usr/lib/x86_64-linux-gnu
[A] masked/absent /lib64
[A] masked/absent /proc/sys/fs/binfmt_misc
[A] uid=65534 HOME=/tmp/home-A TERM=xterm-256color
[A/1] unzip base-662bdfddc4776b60ba8dc138dd599f7a.zip rc=0
[A/1] unzip dlc-33890781c0522c97dc40fe82175eea30.zip rc=0
[A/1] unzip dlc-437bc849fb7c5615c4385a8e79f54492.zip rc=0
[A/1] unzip dlc-87d838e86a19bf68e465243a3a6f5991.zip rc=0
[A/1] unzip dlc-ac68a7c7f23ad8a8ec5726c891ee2d77.zip rc=0
[A/1] unzip pip-26.2.1-py3-none-any.whl rc=0
[A] ENOEXEC audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2
[A] direct x86-64 loader exec errno=8 (expected ENOEXEC)
[A/1] guest manifest size/SHA=34/34 provenance SHA=OK
[A/1] build paths (/work/build/ or repo) qemu=0 base=0 members=7023 pyc=3
[A/1] find | xargs file rc=0 files=6140
[A/1] file doubao ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file qemu-x86_64 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file node ELF 64-bit LSB executable, ARM aarch64,
[A/1] file rg ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file python3.14 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file realpath ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file lark-cli-linux-amd64 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file mediakit-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file meegle-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file design-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] PASS ARM64=18 (base=12, DLC=4, ET_REL=0) ar=2 ARM64 members=2 LLVM-aarch64=1 outside x86 ELF/o/ar=0/0/0 capsule SHA=327/327 guest=14 upstream updater=0
[A/2] ldd node rc=0 not found=0
[A/2] ldd python3.14 rc=0 not found=0
[A/2] ldd realpath rc=0 not found=0
[A/2] ldd rg rc=0 not found=0
[A/2] ldd libtcl9itcl4.3.8.so rc=0 not found=0
[A/2] ldd libpython3.14.so.1.0 rc=0 not found=0
[A/2] ldd libpython3.so rc=0 not found=0
[A/2] ldd libtcl9.0.so rc=0 not found=0
[A/2] ldd libtcl9tk9.0.so rc=0 not found=0
[A/2] ldd _dbm.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[A/2] ldd _tkinter.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[A/2] ldd libtcl9thread3.0.6.so rc=0 not found=0
[A/2] ldd design-cli rc=0 not found=0
[A/2] ldd lark-cli-linux-amd64 rc=0 not found=0
[A/2] ldd mediakit-cli rc=0 not found=0
[A/2] ldd meegle-cli rc=0 not found=0
[A/2] ldd doubao rc=0 not found=0
[A/2] PASS audit/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64 readelf rc=0 ELF 64-bit LSB pie executable, ARM aarch64, version 1 (GNU/Linux), static-pie linked, BuildID[sha1]=c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d, for GNU/Linux 3.7.0, not stripped
[A/2] qemu --list doubao rc=0 not found=0
[A/2] qemu --list doubao_mcp_helper rc=0 not found=0
[A/2] qemu --list file_utils_host rc=0 not found=0
[A/2] qemu --list libagent_infra.so rc=0 not found=0
[A/2] qemu --list libaha_net.so rc=0 not found=0
[A/2] qemu --list libaha_v8_libm.so rc=0 not found=0
[A/2] qemu --list libdoubao_clipboard_native.so rc=0 not found=0
[A/2] qemu --list liblogifier_retrieval.so rc=0 not found=0
[A/2] qemu --list libmcp_helper.so rc=0 not found=0
[A/2] qemu --list libmetasecml.so rc=0 not found=0
[A/2] qemu --list libsscronet.so rc=0 not found=0
[A/2] qemu --list crashpad_handler rc=0 not found=0
[A/2] qemu --list sbox.so rc=0 not found=0
[A/2] qemu --list sbox_sdk.so rc=0 not found=0
[A/2] PASS ldd=17 guest --list=14 missing=0 errors=0
[A/3] PASS install --add-to-path rc=0 expected=0 bytes=687 ['[install-arm64] Verified SHA-256 for doubao-cli-2.40.2-linux-arm64-portable.tar.gz']
[A/3] PASS doubao --version rc=0 expected=0 bytes=14 ['doubao 2.40.2']
[A/3] PASS doubao --help rc=0 expected=0 bytes=5809 ['用法：doubao [选项]']
[A/3] PASS help lines=100 tail=['                默认确认；--yes 跳过确认。']
[A/3] PASS doubao --service-status rc=0 expected=0 bytes=140 ['服务任务状态：未开启']
[A/3] PASS doubao auth status rc=4 expected=4 bytes=66 ['login_required: 当前未登录，请运行 `doubao login` 登录']
[A/3] PASS doubao --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[A/3] install entries=442 files=387 tree SHA-256=dad1ecc706ff51be1a5e26ac2a9d08a3c6673c7afa461dece6596290df1d5a50
[A/3] PASS doubao update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao update --yes rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao upgrade rc=2 expected=2 bytes=553 ["[doubao-cli-arm64] 已拦截 'upgrade'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao -C /tmp update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao --internal-update foreground fake 0000 rc=2 expected=2 bytes=573 ["[doubao-cli-arm64] 已拦截 '--internal-update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao --internal-update-worker=fake rc=2 expected=2 bytes=597 ["[doubao-cli-arm64] 已拦截 '--internal-update-worker=fake'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao -p "update readme" --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[A/3] install entries=442 files=387 tree SHA-256=dad1ecc706ff51be1a5e26ac2a9d08a3c6673c7afa461dece6596290df1d5a50
[A/3] PASS npm calls=0 changed=0 []
[A/3] installed qemu + five ZIPs identical to audit tree
[A/3] PASS node -e console.log(process.arch, process.version) rc=0 expected=0 bytes=15 ['arm64 v22.23.2']
[A/3] PASS python3.14 -c import platform, _dbm, _tkinter; print(platform.machine()) rc=0 expected=0 bytes=8 ['aarch64']
[A/3] PASS rg --version rc=0 expected=0 bytes=134 ['ripgrep 15.2.0 (rev e89fff89ac)']
['simd(compile):+NEON', 'simd(runtime):+NEON']
[A/3] PASS realpath --version rc=0 expected=0 bytes=335 ['realpath (GNU coreutils) 9.7']
[A/3] PASS lark-cli-linux-amd64 --version rc=0 expected=0 bytes=34 ['lark-cli version v1.0.104+4e993e8']
[A/3] PASS mediakit-cli --version rc=0 expected=0 bytes=27 ['mediakit-cli version 0.2.2']
[A/3] PASS meegle-cli --version rc=0 expected=0 bytes=7 ['1.0.22']
[A/3] PASS design-cli --version rc=2 expected=2 bytes=424 ['unknown flag: --version']
[A/4] PASS PTY 80x24 doubao observe=4.76s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/4] PASS PTY 80x24 doubao observe=3.02s alive=True signals=['SIGINT'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/4] PASS PTY 80x24 doubao --list --json observe=5.81s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A] blocked execs=['audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2'] qemu execs=30 paths=[PosixPath('/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64'), PosixPath('/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64')]
[A] cleanup pid=25399 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=crashpad-handler\x00--no-periodic-tasks\x00--monitor-directory=/tmp/home-A/.local/share/doubao_cli/crash-monitor\x00--databas'
[A] cleanup pid=25421 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=service\x00'
[A] cleanup signalled=2 children remaining=0
[A] failed gate bitmask=0
======== channel B ========
[B] masked/absent /lib/x86_64-linux-gnu
[B] masked/absent /usr/lib/x86_64-linux-gnu
[B] masked/absent /lib64
[B] masked/absent /proc/sys/fs/binfmt_misc
[B] uid=65534 HOME=/tmp/home-B TERM=xterm-256color
[B/1] unzip base-662bdfddc4776b60ba8dc138dd599f7a.zip rc=0
[B/1] unzip dlc-33890781c0522c97dc40fe82175eea30.zip rc=0
[B/1] unzip dlc-437bc849fb7c5615c4385a8e79f54492.zip rc=0
[B/1] unzip dlc-87d838e86a19bf68e465243a3a6f5991.zip rc=0
[B/1] unzip dlc-ac68a7c7f23ad8a8ec5726c891ee2d77.zip rc=0
[B/1] unzip pip-26.2.1-py3-none-any.whl rc=0
[B] ENOEXEC audit/package/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2
[B] direct x86-64 loader exec errno=8 (expected ENOEXEC)
[B/1] guest manifest size/SHA=34/34 provenance SHA=OK
[B/1] build paths (/work/build/ or repo) qemu=0 base=0 members=7023 pyc=3
[B/1] find | xargs file rc=0 files=6143
[B/1] file doubao ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file qemu-x86_64 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file node ELF 64-bit LSB executable, ARM aarch64,
[B/1] file rg ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file python3.14 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file realpath ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file lark-cli-linux-amd64 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file mediakit-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file meegle-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file design-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] PASS ARM64=18 (base=12, DLC=4, ET_REL=0) ar=2 ARM64 members=2 LLVM-aarch64=1 outside x86 ELF/o/ar=0/0/0 capsule SHA=327/327 guest=14 upstream updater=0
[B/2] ldd node rc=0 not found=0
[B/2] ldd python3.14 rc=0 not found=0
[B/2] ldd realpath rc=0 not found=0
[B/2] ldd rg rc=0 not found=0
[B/2] ldd libtcl9itcl4.3.8.so rc=0 not found=0
[B/2] ldd libpython3.14.so.1.0 rc=0 not found=0
[B/2] ldd libpython3.so rc=0 not found=0
[B/2] ldd libtcl9.0.so rc=0 not found=0
[B/2] ldd libtcl9tk9.0.so rc=0 not found=0
[B/2] ldd _dbm.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[B/2] ldd _tkinter.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[B/2] ldd libtcl9thread3.0.6.so rc=0 not found=0
[B/2] ldd design-cli rc=0 not found=0
[B/2] ldd lark-cli-linux-amd64 rc=0 not found=0
[B/2] ldd mediakit-cli rc=0 not found=0
[B/2] ldd meegle-cli rc=0 not found=0
[B/2] ldd doubao rc=0 not found=0
[B/2] PASS audit/package/runtime/bin/qemu-x86_64 readelf rc=0 ELF 64-bit LSB pie executable, ARM aarch64, version 1 (GNU/Linux), static-pie linked, BuildID[sha1]=c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d, for GNU/Linux 3.7.0, not stripped
[B/2] qemu --list doubao rc=0 not found=0
[B/2] qemu --list doubao_mcp_helper rc=0 not found=0
[B/2] qemu --list file_utils_host rc=0 not found=0
[B/2] qemu --list libagent_infra.so rc=0 not found=0
[B/2] qemu --list libaha_net.so rc=0 not found=0
[B/2] qemu --list libaha_v8_libm.so rc=0 not found=0
[B/2] qemu --list libdoubao_clipboard_native.so rc=0 not found=0
[B/2] qemu --list liblogifier_retrieval.so rc=0 not found=0
[B/2] qemu --list libmcp_helper.so rc=0 not found=0
[B/2] qemu --list libmetasecml.so rc=0 not found=0
[B/2] qemu --list libsscronet.so rc=0 not found=0
[B/2] qemu --list crashpad_handler rc=0 not found=0
[B/2] qemu --list sbox.so rc=0 not found=0
[B/2] qemu --list sbox_sdk.so rc=0 not found=0
[B/2] PASS ldd=17 guest --list=14 missing=0 errors=0
[B/3] PASS npm install -g --offline rc=0 expected=0 bytes=24 ['added 1 package in 22s']
[B/3] PASS doubao --version rc=0 expected=0 bytes=14 ['doubao 2.40.2']
[B/3] PASS doubao --help rc=0 expected=0 bytes=5809 ['用法：doubao [选项]']
[B/3] PASS help lines=100 tail=['                默认确认；--yes 跳过确认。']
[B/3] PASS doubao --service-status rc=0 expected=0 bytes=140 ['服务任务状态：未开启']
[B/3] PASS doubao auth status rc=4 expected=4 bytes=66 ['login_required: 当前未登录，请运行 `doubao login` 登录']
[B/3] PASS doubao --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[B/3] install entries=450 files=392 tree SHA-256=f8404b8e6fa7799ff3bb021f2e2b2325d8b2932a71b3552702add9145394d901
[B/3] PASS doubao update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao update --yes rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao upgrade rc=2 expected=2 bytes=553 ["[doubao-cli-arm64] 已拦截 'upgrade'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao -C /tmp update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao --internal-update foreground fake 0000 rc=2 expected=2 bytes=573 ["[doubao-cli-arm64] 已拦截 '--internal-update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao --internal-update-worker=fake rc=2 expected=2 bytes=597 ["[doubao-cli-arm64] 已拦截 '--internal-update-worker=fake'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao -p "update readme" --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[B/3] install entries=450 files=392 tree SHA-256=f8404b8e6fa7799ff3bb021f2e2b2325d8b2932a71b3552702add9145394d901
[B/3] PASS npm calls=0 changed=0 []
[B/3] installed qemu + five ZIPs identical to audit tree
[B/3] PASS node -e console.log(process.arch, process.version) rc=0 expected=0 bytes=15 ['arm64 v22.23.2']
[B/3] PASS python3.14 -c import platform, _dbm, _tkinter; print(platform.machine()) rc=0 expected=0 bytes=8 ['aarch64']
[B/3] PASS rg --version rc=0 expected=0 bytes=134 ['ripgrep 15.2.0 (rev e89fff89ac)']
['simd(compile):+NEON', 'simd(runtime):+NEON']
[B/3] PASS realpath --version rc=0 expected=0 bytes=335 ['realpath (GNU coreutils) 9.7']
[B/3] PASS lark-cli-linux-amd64 --version rc=0 expected=0 bytes=34 ['lark-cli version v1.0.104+4e993e8']
[B/3] PASS mediakit-cli --version rc=0 expected=0 bytes=27 ['mediakit-cli version 0.2.2']
[B/3] PASS meegle-cli --version rc=0 expected=0 bytes=7 ['1.0.22']
[B/3] PASS design-cli --version rc=2 expected=2 bytes=424 ['unknown flag: --version']
[B/4] PASS PTY 80x24 doubao observe=21.23s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B/4] PASS PTY 80x24 doubao observe=3.09s alive=True signals=['SIGINT', 'SIGTERM'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B/4] PASS PTY 80x24 doubao --list --json observe=8.63s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B] blocked execs=['audit/package/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2'] qemu execs=30 paths=[PosixPath('/tmp/audit/package/runtime/bin/qemu-x86_64'), PosixPath('/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/bin/qemu-x86_64')]
[B] cleanup pid=26158 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00--type=crashpad-handler\x00--no-periodic-tasks\x00--monitor-directory=/tmp/home-B/.local/share/doubao_cli/crash-monitor\x00--database=/tmp/home-B/.l'
[B] cleanup pid=26467 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00--type=service\x00'
[B] cleanup signalled=2 children remaining=0
[B] failed gate bitmask=0
======== ARM64 verification ========
1  ELF / ar / manifests            PASS
2  ARM ldd / guest loader          PASS
3  install / CLI / update / tools  PASS
4  PTY                             PASS
5  clean rebuild / SHA-256         PASS
$ bash scripts/verify-arm64.sh rc=0 2026-12-13T22:28:09+0800 elapsed=363.55s
cmp before vs after dist/BUILD_MANIFEST.json rc=0
cmp before vs after dist/SHA256SUMS rc=0
cmp before vs after dist/doubao-cli-2.40.2-linux-arm64-portable.tar.gz rc=0
cmp before vs after dist/doubao-cli-2.40.2-linux-arm64.tgz rc=0
cmp before vs after dist/install-arm64.sh rc=0
```

</details>

<details>
<summary>同批复测，脚本及外层记录器 rc=0</summary>

```text
$ bash scripts/verify-arm64.sh --skip-rebuild 2026-12-13T22:28:17+0800
BUILD_MANIFEST.json: OK
doubao-cli-2.40.2-linux-arm64-portable.tar.gz: OK
doubao-cli-2.40.2-linux-arm64.tgz: OK
install-arm64.sh: OK
[dist] inventory and sha256sum -c rc=0
======== channel A ========
[A] masked/absent /lib/x86_64-linux-gnu
[A] masked/absent /usr/lib/x86_64-linux-gnu
[A] masked/absent /lib64
[A] masked/absent /proc/sys/fs/binfmt_misc
[A] uid=65534 HOME=/tmp/home-A TERM=xterm-256color
[A/1] unzip base-662bdfddc4776b60ba8dc138dd599f7a.zip rc=0
[A/1] unzip dlc-33890781c0522c97dc40fe82175eea30.zip rc=0
[A/1] unzip dlc-437bc849fb7c5615c4385a8e79f54492.zip rc=0
[A/1] unzip dlc-87d838e86a19bf68e465243a3a6f5991.zip rc=0
[A/1] unzip dlc-ac68a7c7f23ad8a8ec5726c891ee2d77.zip rc=0
[A/1] unzip pip-26.2.1-py3-none-any.whl rc=0
[A] ENOEXEC audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2
[A] direct x86-64 loader exec errno=8 (expected ENOEXEC)
[A/1] guest manifest size/SHA=34/34 provenance SHA=OK
[A/1] build paths (/work/build/ or repo) qemu=0 base=0 members=7023 pyc=3
[A/1] find | xargs file rc=0 files=6140
[A/1] file doubao ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file qemu-x86_64 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file node ELF 64-bit LSB executable, ARM aarch64,
[A/1] file rg ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file python3.14 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file realpath ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file lark-cli-linux-amd64 ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file mediakit-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file meegle-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] file design-cli ELF 64-bit LSB pie executable, ARM aarch64,
[A/1] PASS ARM64=18 (base=12, DLC=4, ET_REL=0) ar=2 ARM64 members=2 LLVM-aarch64=1 outside x86 ELF/o/ar=0/0/0 capsule SHA=327/327 guest=14 upstream updater=0
[A/2] ldd node rc=0 not found=0
[A/2] ldd python3.14 rc=0 not found=0
[A/2] ldd realpath rc=0 not found=0
[A/2] ldd rg rc=0 not found=0
[A/2] ldd libtcl9itcl4.3.8.so rc=0 not found=0
[A/2] ldd libpython3.14.so.1.0 rc=0 not found=0
[A/2] ldd libpython3.so rc=0 not found=0
[A/2] ldd libtcl9.0.so rc=0 not found=0
[A/2] ldd libtcl9tk9.0.so rc=0 not found=0
[A/2] ldd _dbm.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[A/2] ldd _tkinter.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[A/2] ldd libtcl9thread3.0.6.so rc=0 not found=0
[A/2] ldd design-cli rc=0 not found=0
[A/2] ldd lark-cli-linux-amd64 rc=0 not found=0
[A/2] ldd mediakit-cli rc=0 not found=0
[A/2] ldd meegle-cli rc=0 not found=0
[A/2] ldd doubao rc=0 not found=0
[A/2] PASS audit/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64 readelf rc=0 ELF 64-bit LSB pie executable, ARM aarch64, version 1 (GNU/Linux), static-pie linked, BuildID[sha1]=c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d, for GNU/Linux 3.7.0, not stripped
[A/2] qemu --list doubao rc=0 not found=0
[A/2] qemu --list doubao_mcp_helper rc=0 not found=0
[A/2] qemu --list file_utils_host rc=0 not found=0
[A/2] qemu --list libagent_infra.so rc=0 not found=0
[A/2] qemu --list libaha_net.so rc=0 not found=0
[A/2] qemu --list libaha_v8_libm.so rc=0 not found=0
[A/2] qemu --list libdoubao_clipboard_native.so rc=0 not found=0
[A/2] qemu --list liblogifier_retrieval.so rc=0 not found=0
[A/2] qemu --list libmcp_helper.so rc=0 not found=0
[A/2] qemu --list libmetasecml.so rc=0 not found=0
[A/2] qemu --list libsscronet.so rc=0 not found=0
[A/2] qemu --list crashpad_handler rc=0 not found=0
[A/2] qemu --list sbox.so rc=0 not found=0
[A/2] qemu --list sbox_sdk.so rc=0 not found=0
[A/2] PASS ldd=17 guest --list=14 missing=0 errors=0
[A/3] PASS install --add-to-path rc=0 expected=0 bytes=687 ['[install-arm64] Verified SHA-256 for doubao-cli-2.40.2-linux-arm64-portable.tar.gz']
[A/3] PASS doubao --version rc=0 expected=0 bytes=14 ['doubao 2.40.2']
[A/3] PASS doubao --help rc=0 expected=0 bytes=5809 ['用法：doubao [选项]']
[A/3] PASS help lines=100 tail=['                默认确认；--yes 跳过确认。']
[A/3] PASS doubao --service-status rc=0 expected=0 bytes=140 ['服务任务状态：未开启']
[A/3] PASS doubao auth status rc=4 expected=4 bytes=66 ['login_required: 当前未登录，请运行 `doubao login` 登录']
[A/3] PASS doubao --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[A/3] install entries=442 files=387 tree SHA-256=dad1ecc706ff51be1a5e26ac2a9d08a3c6673c7afa461dece6596290df1d5a50
[A/3] PASS doubao update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao update --yes rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao upgrade rc=2 expected=2 bytes=553 ["[doubao-cli-arm64] 已拦截 'upgrade'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao -C /tmp update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao --internal-update foreground fake 0000 rc=2 expected=2 bytes=573 ["[doubao-cli-arm64] 已拦截 '--internal-update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao --internal-update-worker=fake rc=2 expected=2 bytes=597 ["[doubao-cli-arm64] 已拦截 '--internal-update-worker=fake'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[A/3] PASS doubao -p "update readme" --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[A/3] install entries=442 files=387 tree SHA-256=dad1ecc706ff51be1a5e26ac2a9d08a3c6673c7afa461dece6596290df1d5a50
[A/3] PASS npm calls=0 changed=0 []
[A/3] installed qemu + five ZIPs identical to audit tree
[A/3] PASS node -e console.log(process.arch, process.version) rc=0 expected=0 bytes=15 ['arm64 v22.23.2']
[A/3] PASS python3.14 -c import platform, _dbm, _tkinter; print(platform.machine()) rc=0 expected=0 bytes=8 ['aarch64']
[A/3] PASS rg --version rc=0 expected=0 bytes=134 ['ripgrep 15.2.0 (rev e89fff89ac)']
['simd(compile):+NEON', 'simd(runtime):+NEON']
[A/3] PASS realpath --version rc=0 expected=0 bytes=335 ['realpath (GNU coreutils) 9.7']
[A/3] PASS lark-cli-linux-amd64 --version rc=0 expected=0 bytes=34 ['lark-cli version v1.0.104+4e993e8']
[A/3] PASS mediakit-cli --version rc=0 expected=0 bytes=27 ['mediakit-cli version 0.2.2']
[A/3] PASS meegle-cli --version rc=0 expected=0 bytes=7 ['1.0.22']
[A/3] PASS design-cli --version rc=2 expected=2 bytes=424 ['unknown flag: --version']
[A/4] PASS PTY 80x24 doubao observe=18.64s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/4] PASS PTY 80x24 doubao observe=3.01s alive=True signals=['SIGINT'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/4] PASS PTY 80x24 doubao --list --json observe=5.48s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A] blocked execs=['audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2'] qemu execs=31 paths=[PosixPath('/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64'), PosixPath('/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64')]
[A] cleanup pid=27383 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=crashpad-handler\x00--no-periodic-tasks\x00--monitor-directory=/tmp/home-A/.local/share/doubao_cli/crash-monitor\x00--databas'
[A] cleanup pid=27692 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/home-A/.local/opt/doubao-cli-arm64/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=service\x00'
[A] cleanup signalled=2 children remaining=0
[A] failed gate bitmask=0
======== channel B ========
[B] masked/absent /lib/x86_64-linux-gnu
[B] masked/absent /usr/lib/x86_64-linux-gnu
[B] masked/absent /lib64
[B] masked/absent /proc/sys/fs/binfmt_misc
[B] uid=65534 HOME=/tmp/home-B TERM=xterm-256color
[B/1] unzip base-662bdfddc4776b60ba8dc138dd599f7a.zip rc=0
[B/1] unzip dlc-33890781c0522c97dc40fe82175eea30.zip rc=0
[B/1] unzip dlc-437bc849fb7c5615c4385a8e79f54492.zip rc=0
[B/1] unzip dlc-87d838e86a19bf68e465243a3a6f5991.zip rc=0
[B/1] unzip dlc-ac68a7c7f23ad8a8ec5726c891ee2d77.zip rc=0
[B/1] unzip pip-26.2.1-py3-none-any.whl rc=0
[B] ENOEXEC audit/package/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2
[B] direct x86-64 loader exec errno=8 (expected ENOEXEC)
[B/1] guest manifest size/SHA=34/34 provenance SHA=OK
[B/1] build paths (/work/build/ or repo) qemu=0 base=0 members=7023 pyc=3
[B/1] find | xargs file rc=0 files=6143
[B/1] file doubao ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file qemu-x86_64 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file node ELF 64-bit LSB executable, ARM aarch64,
[B/1] file rg ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file python3.14 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file realpath ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file lark-cli-linux-amd64 ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file mediakit-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file meegle-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] file design-cli ELF 64-bit LSB pie executable, ARM aarch64,
[B/1] PASS ARM64=18 (base=12, DLC=4, ET_REL=0) ar=2 ARM64 members=2 LLVM-aarch64=1 outside x86 ELF/o/ar=0/0/0 capsule SHA=327/327 guest=14 upstream updater=0
[B/2] ldd node rc=0 not found=0
[B/2] ldd python3.14 rc=0 not found=0
[B/2] ldd realpath rc=0 not found=0
[B/2] ldd rg rc=0 not found=0
[B/2] ldd libtcl9itcl4.3.8.so rc=0 not found=0
[B/2] ldd libpython3.14.so.1.0 rc=0 not found=0
[B/2] ldd libpython3.so rc=0 not found=0
[B/2] ldd libtcl9.0.so rc=0 not found=0
[B/2] ldd libtcl9tk9.0.so rc=0 not found=0
[B/2] ldd _dbm.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[B/2] ldd _tkinter.cpython-314-aarch64-linux-gnu.so rc=0 not found=0
[B/2] ldd libtcl9thread3.0.6.so rc=0 not found=0
[B/2] ldd design-cli rc=0 not found=0
[B/2] ldd lark-cli-linux-amd64 rc=0 not found=0
[B/2] ldd mediakit-cli rc=0 not found=0
[B/2] ldd meegle-cli rc=0 not found=0
[B/2] ldd doubao rc=0 not found=0
[B/2] PASS audit/package/runtime/bin/qemu-x86_64 readelf rc=0 ELF 64-bit LSB pie executable, ARM aarch64, version 1 (GNU/Linux), static-pie linked, BuildID[sha1]=c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d, for GNU/Linux 3.7.0, not stripped
[B/2] qemu --list doubao rc=0 not found=0
[B/2] qemu --list doubao_mcp_helper rc=0 not found=0
[B/2] qemu --list file_utils_host rc=0 not found=0
[B/2] qemu --list libagent_infra.so rc=0 not found=0
[B/2] qemu --list libaha_net.so rc=0 not found=0
[B/2] qemu --list libaha_v8_libm.so rc=0 not found=0
[B/2] qemu --list libdoubao_clipboard_native.so rc=0 not found=0
[B/2] qemu --list liblogifier_retrieval.so rc=0 not found=0
[B/2] qemu --list libmcp_helper.so rc=0 not found=0
[B/2] qemu --list libmetasecml.so rc=0 not found=0
[B/2] qemu --list libsscronet.so rc=0 not found=0
[B/2] qemu --list crashpad_handler rc=0 not found=0
[B/2] qemu --list sbox.so rc=0 not found=0
[B/2] qemu --list sbox_sdk.so rc=0 not found=0
[B/2] PASS ldd=17 guest --list=14 missing=0 errors=0
[B/3] PASS npm install -g --offline rc=0 expected=0 bytes=24 ['added 1 package in 21s']
[B/3] PASS doubao --version rc=0 expected=0 bytes=14 ['doubao 2.40.2']
[B/3] PASS doubao --help rc=0 expected=0 bytes=5809 ['用法：doubao [选项]']
[B/3] PASS help lines=100 tail=['                默认确认；--yes 跳过确认。']
[B/3] PASS doubao --service-status rc=0 expected=0 bytes=140 ['服务任务状态：未开启']
[B/3] PASS doubao auth status rc=4 expected=4 bytes=66 ['login_required: 当前未登录，请运行 `doubao login` 登录']
[B/3] PASS doubao --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[B/3] install entries=450 files=392 tree SHA-256=f8404b8e6fa7799ff3bb021f2e2b2325d8b2932a71b3552702add9145394d901
[B/3] PASS doubao update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao update --yes rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao upgrade rc=2 expected=2 bytes=553 ["[doubao-cli-arm64] 已拦截 'upgrade'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao -C /tmp update rc=2 expected=2 bytes=551 ["[doubao-cli-arm64] 已拦截 'update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao --internal-update foreground fake 0000 rc=2 expected=2 bytes=573 ["[doubao-cli-arm64] 已拦截 '--internal-update'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao --internal-update-worker=fake rc=2 expected=2 bytes=597 ["[doubao-cli-arm64] 已拦截 '--internal-update-worker=fake'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。"]
[B/3] PASS doubao -p "update readme" --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
[B/3] install entries=450 files=392 tree SHA-256=f8404b8e6fa7799ff3bb021f2e2b2325d8b2932a71b3552702add9145394d901
[B/3] PASS npm calls=0 changed=0 []
[B/3] installed qemu + five ZIPs identical to audit tree
[B/3] PASS node -e console.log(process.arch, process.version) rc=0 expected=0 bytes=15 ['arm64 v22.23.2']
[B/3] PASS python3.14 -c import platform, _dbm, _tkinter; print(platform.machine()) rc=0 expected=0 bytes=8 ['aarch64']
[B/3] PASS rg --version rc=0 expected=0 bytes=134 ['ripgrep 15.2.0 (rev e89fff89ac)']
['simd(compile):+NEON', 'simd(runtime):+NEON']
[B/3] PASS realpath --version rc=0 expected=0 bytes=335 ['realpath (GNU coreutils) 9.7']
[B/3] PASS lark-cli-linux-amd64 --version rc=0 expected=0 bytes=34 ['lark-cli version v1.0.104+4e993e8']
[B/3] PASS mediakit-cli --version rc=0 expected=0 bytes=27 ['mediakit-cli version 0.2.2']
[B/3] PASS meegle-cli --version rc=0 expected=0 bytes=7 ['1.0.22']
[B/3] PASS design-cli --version rc=2 expected=2 bytes=424 ['unknown flag: --version']
[B/4] PASS PTY 80x24 doubao observe=23.69s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B/4] PASS PTY 80x24 doubao observe=3.24s alive=True signals=['SIGINT', 'SIGTERM'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B/4] PASS PTY 80x24 doubao --list --json observe=12.42s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[B] blocked execs=['audit/package/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2'] qemu execs=31 paths=[PosixPath('/tmp/audit/package/runtime/bin/qemu-x86_64'), PosixPath('/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/bin/qemu-x86_64')]
[B] cleanup pid=28962 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00--type=crashpad-handler\x00--no-periodic-tasks\x00--monitor-directory=/tmp/home-B/.local/share/doubao_cli/crash-monitor\x00--database=/tmp/home-B/.l'
[B] cleanup pid=28988 cmd=b'qemu-x86_64\x00-0\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00/tmp/home-B/.local/share/doubao-cli-arm64/runtime/2.40.2-a05fa68fc614/x86_64-capsule/guest/doubao\x00--type=service\x00'
[B] cleanup signalled=2 children remaining=0
[B] failed gate bitmask=0
======== ARM64 verification ========
1  ELF / ar / manifests            PASS
2  ARM ldd / guest loader          PASS
3  install / CLI / update / tools  PASS
4  PTY                             PASS
5  clean rebuild / SHA-256         SKIP
$ bash scripts/verify-arm64.sh --skip-rebuild rc=0 2026-12-13T22:33:30+0800 elapsed=227.85s
cmp before vs after dist/BUILD_MANIFEST.json rc=0
cmp before vs after dist/SHA256SUMS rc=0
cmp before vs after dist/doubao-cli-2.40.2-linux-arm64-portable.tar.gz rc=0
cmp before vs after dist/doubao-cli-2.40.2-linux-arm64.tgz rc=0
cmp before vs after dist/install-arm64.sh rc=0
```

</details>

<details>
<summary>四个空闲间隔，独立断言 rc=0</summary>

```text
2026-12-13T22:33:34+08:00
[A] masked/absent /lib/x86_64-linux-gnu
[A] masked/absent /usr/lib/x86_64-linux-gnu
[A] masked/absent /lib64
[A] masked/absent /proc/sys/fs/binfmt_misc
[A] ENOEXEC audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2
uid 65534 HOME /tmp/home-A TERM xterm-256color
[A/3] PASS warm --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
gap after list exit 3.090s
[A/4] PASS PTY 80x24 doubao observe=6.08s alive=True signals=['SIGINT'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/3] PASS warm --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
gap after list exit 4.235s
[A/4] PASS PTY 80x24 doubao observe=23.44s alive=True signals=['SIGINT'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/3] PASS warm --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
gap after list exit 7.562s
[A/4] PASS PTY 80x24 doubao observe=19.61s alive=False signals=[] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[A/3] PASS warm --list --json rc=4 expected=4 bytes=86 ['login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。']
gap after list exit 8.300s
[A/4] PASS PTY 80x24 doubao observe=21.67s alive=True signals=['SIGINT'] rc=4 bytes=87 head='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n' tail='login_required: 需要登录，请在终端运行 doubao login 后重新启动 CLI。\r\n'
[29721:29721:1213/223345.358937:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[29721:29721:1213/223352.793197:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service e3c8b8df-622c-4b91-8b1f-78587dce9ce8
[30057:30057:1213/223419.307251:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[30057:30057:1213/223420.024301:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service e3c8b8df-622c-4b91-8b1f-78587dce9ce8
[30183:30183:1213/223425.168357:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[30183:30183:1213/223425.872706:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service e3c8b8df-622c-4b91-8b1f-78587dce9ce8
[30337:30337:1213/223443.268948:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[30337:30337:1213/223459.659977:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 48ef84f6-6ffb-40b3-8101-6d24a41a5f9d
[30767:30767:1213/223534.585919:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[30767:30767:1213/223535.071104:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 48ef84f6-6ffb-40b3-8101-6d24a41a5f9d
[30946:30946:1213/223552.900088:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[30946:30946:1213/223600.400254:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 2319d6f4-04aa-4067-b4a6-68191e2dafcc
[31172:31172:1213/223614.620471:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[31172:31172:1213/223615.084095:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 2319d6f4-04aa-4067-b4a6-68191e2dafcc
[31423:31423:1213/223638.164368:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
[31423:31423:1213/223651.825833:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 7acc7b4d-ffe2-4d05-95f9-e7dc92d7d57c
distinct connected service ids 4
[A] blocked execs=['audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/sysroot/lib64/ld-linux-x86-64.so.2'] qemu execs=15 paths=[PosixPath('/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64')]
[A] cleanup pid=31432 cmd=b'qemu-x86_64\x00-0\x00/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=crashpad-handler\x00--no-periodic-tasks\x00--monitor-directory=/tmp/home-A/.local/share/doubao_cli/crash-monitor\x00--database=/tmp/home-A/.local/share/doubao_cli/crash-monitor/crashe'
[A] cleanup pid=31512 cmd=b'qemu-x86_64\x00-0\x00/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00/tmp/audit/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao\x00--type=service\x00'
[A] cleanup signalled=2 children remaining=0
supervisor rc=16 required=16
2026-12-13T22:37:27+08:00
```

</details>

<details>
<summary>主运行共享服务发现日志摘录，grep 管道 rc=0</summary>

```text
A [25395:25395:1213/222459.759560:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25395:25395:1213/222459.939423:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29817
A [25395:25395:1213/222502.238525:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
A [25395:25395:1213/222504.665583:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
A [25483:25483:1213/222513.544394:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25483:25483:1213/222513.675978:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
A [25554:25554:1213/222519.029480:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25554:25554:1213/222519.703693:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
A [25637:25637:1213/222528.196261:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25637:25637:1213/222528.363591:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
A [25665:25665:1213/222533.043714:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25665:25665:1213/222533.370942:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
A [25727:25727:1213/222538.937569:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [25727:25727:1213/222539.209797:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 0b476509-de18-4cf6-a386-62fe37fa4c5b
B [26154:26154:1213/222633.829193:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [26154:26154:1213/222633.861176:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29967
B [26154:26154:1213/222636.975431:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
B [26154:26154:1213/222638.440919:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 1521a5e7-f635-458b-88ab-d045e0490c9d
B [26301:26301:1213/222647.671356:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [26301:26301:1213/222648.291396:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 1521a5e7-f635-458b-88ab-d045e0490c9d
B [26332:26332:1213/222653.117659:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [26332:26332:1213/222653.422227:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 1521a5e7-f635-458b-88ab-d045e0490c9d
B [26458:26458:1213/222702.699873:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [26458:26458:1213/222702.727258:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29972
B [26458:26458:1213/222705.306932:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
B [26458:26458:1213/222708.771412:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 100a2364-11c4-42d9-9086-b456c6e1b131
B [26581:26581:1213/222727.745732:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [26581:26581:1213/222728.493066:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 100a2364-11c4-42d9-9086-b456c6e1b131
```

</details>

<details>
<summary>复测共享服务发现日志摘录，grep 管道 rc=0</summary>

```text
A [27379:27379:1213/222900.036568:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27379:27379:1213/222900.062932:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29973
A [27379:27379:1213/222902.438211:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
A [27379:27379:1213/222904.874816:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 5c589609-d9c8-425b-afaf-b1795ee5e08f
A [27447:27447:1213/222913.431592:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27447:27447:1213/222914.246303:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 5c589609-d9c8-425b-afaf-b1795ee5e08f
A [27598:27598:1213/222919.785794:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27598:27598:1213/222920.084102:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 5c589609-d9c8-425b-afaf-b1795ee5e08f
A [27682:27682:1213/222929.012728:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27682:27682:1213/222929.039875:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=io code=5 remaining_ms=29972
A [27682:27682:1213/222929.123433:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29888
A [27682:27682:1213/222932.072287:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
A [27682:27682:1213/222935.000468:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 7e8a1f47-826a-42df-9cb7-e44f6f125e1d
A [27802:27802:1213/222947.796516:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27802:27802:1213/222948.352466:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 7e8a1f47-826a-42df-9cb7-e44f6f125e1d
A [27829:27829:1213/222953.803777:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
A [27829:27829:1213/222954.145364:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 7e8a1f47-826a-42df-9cb7-e44f6f125e1d
B [28599:28599:1213/223047.510978:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [28599:28599:1213/223047.746816:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29762
B [28599:28599:1213/223050.361459:WARNING:aha/doubao_cli/ipc/service_client.cc:250] [ServiceIPC] stage=mojo.connect failed after discovery
B [28599:28599:1213/223053.719168:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 9f7a4fab-1a86-4547-b094-875434bd80af
B [28708:28708:1213/223103.508153:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [28708:28708:1213/223103.616855:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 9f7a4fab-1a86-4547-b094-875434bd80af
B [28779:28779:1213/223108.968563:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [28779:28779:1213/223109.265623:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service 9f7a4fab-1a86-4547-b094-875434bd80af
B [28958:28958:1213/223134.886882:INFO:aha/doubao_cli/ipc/service_client.cc:103] [ServiceIPC] stage=discovery.begin scope=js-service budget_ms=30000
B [28958:28958:1213/223134.967932:WARNING:aha/doubao_cli/ipc/service_client.cc:184] [ServiceIPC] stage=discovery.failed scope=js-service control_error=absent code=0 remaining_ms=29918
B [28958:28958:1213/223143.133195:INFO:aha/doubao_cli/ipc/service_client.cc:340] Connected to shared service ac3b7ee8-7ffe-4096-a202-42c3934d000d
```

</details>

<details>
<summary>主运行双渠道服务状态，nm 及 Python 只读采样 rc=0</summary>

```text
2026-12-13T22:25:04+0800 installed 1
A 25395 other dcli_base_nonzero False dcli_until 0 monotonic_us 36235613042
A 25399 other dcli_base_nonzero False dcli_until 0 monotonic_us 36235613477
A 25421 service dcli_base_nonzero True dcli_until 36238389300 monotonic_us 36235613976
2026-12-13T22:25:16+0800 installed 1
A 25399 other dcli_base_nonzero False dcli_until 0 monotonic_us 36247212778
A 25421 service dcli_base_nonzero True dcli_until 36249643907 monotonic_us 36247213261
A 25483 other dcli_base_nonzero False dcli_until 0 monotonic_us 36247213639
2026-12-13T22:25:28+0800 installed 1
A 25399 other dcli_base_nonzero False dcli_until 0 monotonic_us 36259905876
A 25421 service dcli_base_nonzero True dcli_until 36264296220 monotonic_us 36259906377
A 25637 other dcli_base_nonzero False dcli_until 0 monotonic_us 36259906765
2026-12-13T22:26:20+0800 installed 1
2026-12-13T22:26:38+0800 installed 2
B 26154 other dcli_base_nonzero False dcli_until 0 monotonic_us 36329461081
B 26158 other dcli_base_nonzero False dcli_until 0 monotonic_us 36329461411
B 26180 service dcli_base_nonzero True dcli_until 36333095292 monotonic_us 36329461842
2026-12-13T22:26:58+0800 installed 2
B 26158 other dcli_base_nonzero False dcli_until 0 monotonic_us 36349903178
B 26180 service dcli_base_nonzero True dcli_until 36349218624 monotonic_us 36349903658
```

</details>

<details>
<summary>原子互斥辅助函数与 pthread 驱动，gcc 及驱动 rc=0</summary>

```text
ticket first, grace, extension, expiry, terminal idle: OK
races=10000 ticket_first=4202 idle_first=5798 invalid=0
```

</details>

<details>
<summary>sha256sum、cmp、jq、readelf 与 Python 归档核对，整组 rc=0</summary>

```text
07da2c8f62ab4a1dee20da8dea6736dd0a4e61e6c9c75c0283e4927cc345faeb  work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/bin/qemu-x86_64
5b78515264a08182e19915a5b12689025bee98cca82dfbaadaef700b10f0c70c  work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/PROVENANCE_UPSTREAM_MANIFEST.json
51db213fdf128086a24ba30663a77c9edfde656f81674ebcb87c68926129ed22  work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/manifest.json
41598abf016474f068dd2980d810b380c3dd6ab65f38eb5aeca828a676af79d1  work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/doubao
12a834af0e720c858a49bacbab2c933f1d59211b943f10a6ed0e984532d711bd  work/build/2.40.2/stage/doubao-cli-2.40.2-linux-arm64/runtime/x86_64-capsule/guest/task-mode-resource/runtime-bundle/packages/base-662bdfddc4776b60ba8dc138dd599f7a.zip
cmp provenance rc=0
jq | sha256sum --quiet -c - rc=0
    Build ID: c28f42909ab4dbf0b2ffe3e03ea17fa5539c241d
guest entries 34 original 35
guest/doubao only base MD5 replaced, RX SHA-256 ca937ddaf90ba8f40cfd4386726be2cee86e06d43dfd5695155b43f6d611b66c
cpython input pyc=3 base pyc=3 additional=0 changed=0
56e12f01c56c031a9e479290cd94a382fe2b16a3684deaa9e2ae0a4e8cd26f94 lib/python3.14/encodings/__pycache__/__init__.cpython-314.pyc
a49fcf1520855fbabb4451066aa6641d6ab1fabdabf610552cb4990ac0ce988d lib/python3.14/encodings/__pycache__/aliases.cpython-314.pyc
7cf9660cf6822e97872dc90a564ce7d898138d90009a4c24499384a5ffc52f78 lib/python3.14/encodings/__pycache__/utf_8.cpython-314.pyc
npm members 8 mtime [1767225600] uid/gid [(0, 0)]
doubao-cli-2.40.2-linux-arm64.tgz gzip flags=0 mtime=0
doubao-cli-2.40.2-linux-arm64-portable.tar.gz gzip flags=0 mtime=0
runtime.tar.gz gzip flags=0 mtime=0
```

</details>

<details>
<summary>check_repack 正反例，Python 断言驱动 rc=0</summary>

```text
[test/1] guest manifest size/SHA=1/1 provenance SHA=OK
[test/1] build paths (/work/build/ or repo) qemu=0 base=0 members=1 pyc=1
rejected guest size/SHA /root/orca/workspaces/doubao-cli-arm64/port-arm64/work/tmp6onp_qh1/x86_64-capsule/guest/task-mode-resource/runtime-bundle/packages/base-test.zip
rejected guest manifest duplicates or inventory mismatch {'libagent_infra.so', 'libaha_net.so', 'libaha_v8_libm.so', 'task-mode-resource/runtime-bundle/packages/dlc-650226fce011347c707c1a9ed5211981.zip', 'task-mode-resource/runtime-bundle/packages/dlc-e20ee8ae73ea9a1d840fb35410718102.zip', 'task-mode-resource/runtime-bundle/packages/base-test.zip', 'libsscronet.so', 'sbox/crashpad_handler', 'resources/js_app/8485c99ecf006386.wasm', 'libdoubao_clipboard_native.so', 'clipboard-native-provenance.json', 'doubao_mcp_helper', 'file_utils_host', 'clipboard-native-licenses.txt', 'task-mode-resource/runtime-bundle/packages/dlc-41028621988e9514eec5e1fd69db7e89.zip', 'resources/js_app/entry-cli-chat/main.js', 'browser-use/deploy.py', 'doubao', 'task-mode-resource/runtime-bundle/packages/base-c44f10a07250409a3a80bb34640098cb.zip', 'resources/js_app/cli-help.txt', 'resources/js_app/entry-cli-chat/manifest.json', 'resources/js_app/entry-cli-router/main.js', 'libmcp_helper.so', 'resources/js_app/env.json', 'sbox/sbox_sdk.so', 'liblogifier_retrieval.so', 'resources/js_app/entry-moa/manifest.json', 'libmetasecml.so', 'browser-use/runtime.py', 'resources/js_app/cli-manifest.json', 'task-mode-resource/runtime-bundle/manifest.json', 'task-mode-resource/runtime-bundle/packages/dlc-d69d28f79060f5613966664b04138e21.zip', 'sbox/sbox.so', 'update', 'resources/js_app/entry-moa/main.js', 'resources/js_app/entry-cli-router/manifest.json'}
[test/1] guest manifest size/SHA=1/1 provenance SHA=OK
rejected build path in foo.pyc
[test/1] guest manifest size/SHA=1/1 provenance SHA=OK
rejected build path in /root/orca/workspaces/doubao-cli-arm64/port-arm64/work/tmp6onp_qh1/qemu
rejected missing or altered upstream provenance
[test/1] guest manifest size/SHA=1/1 provenance SHA=OK
[test/1] build paths (/work/build/ or repo) qemu=0 base=0 members=1 pyc=1
```

</details>

<details>
<summary>构建预检工具缺失反例，独立诊断 rc=0</summary>

```text
[qemu] ERROR: Found 1 '/work/build/' path string(s) embedded in qemu-x86_64!
fixture normal tools path check rc=1
/root/orca/workspaces/doubao-cli-arm64/port-arm64/work/qa3/preflight/check.sh: line 1: strings: command not found
fixture no strings path check rc=0
release qemu bytes 5435904 build path count 0
```

</details>

<details>
<summary>npm 主运行和复测日志摘录，分别 grep 返回 0</summary>

```text
12 http fetch GET https://registry.npmjs.org/npm attempt 1 failed with EAI_AGAIN
15 http fetch GET https://registry.npmjs.org/npm attempt 2 failed with EAI_AGAIN
24 verbose exit 0
12 http fetch GET https://registry.npmjs.org/npm attempt 1 failed with EAI_AGAIN
15 http fetch GET https://registry.npmjs.org/npm attempt 2 failed with EAI_AGAIN
24 verbose exit 0
```

</details>

<details>
<summary>环境、脚本、官方输入摘要与链接警告摘录，整组 rc=0</summary>

```text
13.8
Linux 5.10.209-android12-9-00019-g4ea09a298bb4-ab12292661 aarch64
glibc 2.41
14.2.0
Python 3.13.5
v24.24.0
11.21.3
file-5.46
magic file from /etc/magic:/usr/share/misc/magic
enabled
interpreter /usr/bin/qemu-x86_64-static
flags: OCF
/usr/bin/strings
bash -n scripts/verify-arm64.sh rc=0
755 scripts/verify-arm64.sh
97db6869459d7fca9c4f4d7ea18413465fb8941dd8465cb635830b885fac1f35  scripts/verify-arm64.sh
5f0051b31aa900ccfa1db52220e2bd7addc158cb739f12dbfab6ba2e07585959  scripts/patches/qemu-10.0.13-arm64.patch
1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f  upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz
30f1cc489be654477d895b441e196bb080738bf0456da82080ad4ab66a22d80f  upstream/arm64-deps/base-arm64/cpython-3.14.7+20260901-aarch64-unknown-linux-gnu-install_only.tar.gz
5b78515264a08182e19915a5b12689025bee98cca82dfbaadaef700b10f0c70c  -
tar -xOf original manifest | sha256sum rc=0
../src/linux-user/syscall.c:8945:13: warning: declaration of 'envc' shadows a previous local [-Wshadow=compatible-local]
qemu-sockets.c:(.text+0xf08): warning: Using 'getaddrinfo' in statically linked applications requires at runtime the shared libraries from the glibc version used for linking
(.text+0xf8): warning: Using 'getpwnam_r' in statically linked applications requires at runtime the shared libraries from the glibc version used for linking
/usr/bin/ld: (.text+0x2a0): warning: Using 'getpwuid' in statically linked applications requires at runtime the shared libraries from the glibc version used for linking
/usr/bin/ld: (.text+0x12c): warning: Using 'getpwuid_r' in statically linked applications requires at runtime the shared libraries from the glibc version used for linking
```

</details>

<details>
<summary>进程、临时目录、Git 与 SHA-256 终检，整组 rc=0</summary>

```text
bash -n rc=0
test processes=0
matching tmp entries=0
QA trees and scripts/lib/__pycache__ absent
work/build
dist/BUILD_MANIFEST.json
upstream
?? PLAN_ARM64.md
?? TEST_REPORT.md
?? scripts/README-ARM64.md
?? scripts/build-arm64.sh
?? scripts/install-arm64.sh
?? scripts/lib/build_qemu_sysroot.sh
?? scripts/lib/fetch.cjs
?? scripts/lib/package_dist.py
?? scripts/lib/repack_runtime_bundle.py
?? scripts/patches/qemu-10.0.13-arm64.patch
?? scripts/src/doubao_launcher.c
?? scripts/src/elf_capsule.c
?? scripts/src/realpath_arm64.c
?? scripts/verify-arm64.sh
git status rc=0
dist/BUILD_MANIFEST.json: OK
dist/SHA256SUMS: OK
dist/doubao-cli-2.40.2-linux-arm64-portable.tar.gz: OK
dist/doubao-cli-2.40.2-linux-arm64.tgz: OK
dist/install-arm64.sh: OK
scripts/README-ARM64.md: OK
scripts/build-arm64.sh: OK
scripts/install-arm64.sh: OK
scripts/lib/build_qemu_sysroot.sh: OK
scripts/lib/fetch.cjs: OK
scripts/lib/package_dist.py: OK
scripts/lib/repack_runtime_bundle.py: OK
scripts/patches/qemu-10.0.13-arm64.patch: OK
scripts/src/doubao_launcher.c: OK
scripts/src/elf_capsule.c: OK
scripts/src/realpath_arm64.c: OK
scripts/verify-arm64.sh: OK
work/.specs/stage1-recon.md: OK
work/.specs/stage2-build.md: OK
work/.specs/stage2b-ipc-diagnosis.md: OK
work/.specs/stage2c-remediation.md: OK
work/.specs/stage3-redteam.md: OK
work/.specs/stage3b-reverify.md: OK
all SHA-256 checks rc=0
```

</details>
