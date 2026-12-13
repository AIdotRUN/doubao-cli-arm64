# Doubao CLI 2.40.2 Linux ARM64 移植实施蓝图

> Stage 1 结论与 Stage 2 实施清单。后续实施可用 `superpowers:executing-plans` 按复选框推进。需求来自本次 Stage 1 派单（本机副本 `work/.specs/stage1-recon.md`）和根目录 `AGENTS.md`。

**目标**　确定官方载荷能否原生运行，给出有本机实验证据的 Linux ARM64 安装与更新方案。

**决策先行。使用现有官方包无法交付 100% 原生 Linux AArch64 豆包。** 官方 Linux 主程序、私有库和工具共 31 个 x86-64 可执行文件或共享库，另有两份静态库各含一个 x86-64 目标文件。入口 JS 可以无损复制，但依赖字节的 Aha 宿主、原生 IPC 和定制 Deno Core/V8。没有可替换的通用 Node、Bun 或 Deno 运行时。macOS ARM64 包的业务资源完全相同，宿主和动态库却是 Darwin 格式。纯原生路线需要厂商提供 Linux ARM64 整套构建或授权源码、依赖与构建参数。

**已经验证的可交付方向是 ARM64 主机兼容版。** 本机编译的 AArch64 静态 QEMU 10.0.13 加三处兼容补丁、私有 amd64 glibc 库目录、原版 x64 主程序和资源。在无网络、隐藏系统 amd64 库、UID 65534 下，版本、帮助、服务状态和带伪终端的业务入口均已运行，`auth status`、`--list --json`、`-p test --json` 到达未登录分支并返回 4。系统原装 QEMU 仅通过版本及帮助等浅层测试，业务入口可复现退出 139。

**需要产品决策。** 如果接受转译，按下文交付标为 `linux-arm64-compat` 的离线 npm 包和便携包，明确含 x86-64 代码。若必须全部原生，须先向厂商索取第 2 节列出的私有构件，取得后再验收。不能把 AArch64 启动器、npm 的 `cpu` 字段或翻译器的机器类型当作全原生证明。本阶段未签入构建脚本，未生成 `dist` 成品。

## 约束与证据范围

- **目标与工具**　Bash 编排，Node ≥18 读取官方 CJS，Python 3 或 Node 做清单与归档验证，GNU binutils、Meson、Ninja、C 编译器构建与检验 QEMU。测试机 11FK 为 Debian 13、aarch64、glibc 2.41、内核 5.10.209-android12，Node 24.24.0、npm 11.21.3。见 `env.log`、`syscalls.log`。
- **复查位置**　除特别标明，以下证据文件和复查命令均相对仓库的 `work/stage1/`。`x/`、`m/` 分别指向本目录的两份官方解包树。`inner/` 仅用于检查内部 ZIP，链接被保存为目标文本，不能用作发行树。偏移均为当前版本从 0 起算的**字节**偏移，另标 VA 的为 ELF 虚拟地址。换版本应识别结构和符号，不能按旧偏移改字节。
- **本次复核**　`verify.py` 对照本文件核验 npm 源码、双平台制品、ZIP、ELF 表、关键偏移、三段补丁和记录的退出码，并重新编译验证 WASM。结果见 `verify.log`。第 5.3 节列出独立重跑业务入口的命令。
- **可信输入**　`audit.log` 是官方 npm 包全部八个文件逐文件带行号的快照。`registry.log`、`npm-view.json`、`npm-pack.json` 显示 `npm view` 当时的 latest 为 2.40.2，`npm pack --ignore-scripts` 后逐文件比对八项全相同。共享源码未改，`sha256sum -c npm.sha256` 可复核。未执行官方 npm 安装。
- **覆盖边界**　`x/README.md:3,15–27,33–38,40–57` 将此件标为内部集成包，说明打包步骤本身不签名，首次使用沙箱可能联网。Linux 需要 glibc、NSS/NSPR、C++ 运行库和内核 openat2、pidfd、inotify 支持。保留 doubao、file_utils_host、sbox/crashpad_handler 的执行位。升级不能覆盖用户的 `~/.doubao-cli/keys` 或会话数据。本次未使用真实账号，未执行扫码、已登录会话、真实模型请求、云端 DLC 或浏览器下载。不能把未登录路径的追踪当作这些场景的验收。扫描结论覆盖收到的字节、可识别的嵌套流和实测释放文件，不能证明未来服务端下发物清单。`LICENSE` 与各附带 notices 必须保留，离线本地构建不等同已获对外再分发授权。

### 原始输入与复现

`get.cjs` 在 `run-as-x64.mjs` 下导入官方 `install.cjs` 的 `validateConfig → cachedArchive → verifyChecksum → extract → validateRuntime`。直接导入 `install.cjs` 不会触发第 238 行的 `require.main === module`。不要通过安装流程启动 x64 updater。`fetch.log` 和 `extract.log` 记录了验收。

| 输入 | 实测结果 |
|---|---|
| 仓库 `upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz` | 255945489 字节，SHA-256 `1266fa00c4dd03d70b78c112166616baf06a7dccfc7f217a02fd758c8f67997f`，与 `artifacts.json:4–8` 相同 |
| Linux 顶层目录 | `doubao-cli-2.40.2-linux-x64`，37 个文件。schema 1、target `linux-x64`、entrypoint `doubao`，`manifest.json` 中 35 项 size 和 SHA-256 全符，未列入的是 README 与清单本身 |
| Darwin 对照 | `mac.cjs`、`mac.log`、`mac-compare.log`，`artifacts.json:9–13` 的 SHA-256 已核，25 项全符。`m/doubao` 为 Mach-O arm64，附 .dylib 和不同 sbox 布局，未带 Linux 的 task-mode-resource、browser-use 或独立剪贴板库。`diff -rqs x/resources m/resources` 的 10 项均相同 |

从仓库根执行下列只读复核。已有缓存无需再次下载。

```bash
cd work/stage1
sha256sum -c npm.sha256
sha256sum ../../upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz
tar -tzf ../../upstream/linux-x64/doubao-cli-2.40.2-linux-x64-signed.tar.gz
readelf -WhSldn x/doubao
diff -rqs x/resources m/resources
cat extract.log abi.tsv wasm.log
```

## 一、宿主和 JS 的实际边界

1. `meta/abi/x_doubao.elf` 记录 ELF64 LE、ET_DYN PIE、EM_X86_64、`/lib64/ld-linux-x86-64.so.2`，Build ID `de81eef875e6c88f17fa16d4bc9ca94ec7d4a998`。入口 VA `0x20ab000`，.text 文件偏移 `0x20aa000`、长度 `0x2f19725`，.rodata 偏移 `0xc64000`、长度 `0x133be6e`。节头起点 85924664 加 36 × 64 正好是文件大小 85926968，无节表之后的附加载荷。`.comment` 包含 clang 23、Chromium rustc 1.95.0-dev、rustc 1.91.0 等多个编译单元标识。`x/manifest.json` 的 `configuration=release`，`source_revision=null`，只有 GN 参数和 runtime_deps 的哈希，不能还原编译参数。
2. `meta/more.log` 对主程序搜索 `/.bunfs/`、`NODE_SEA_BLOB`、`BAKERY`、`d3n0l4nd`、PyInstaller cookie 均无命中。更强的正证据是 `meta/doubao.str` 中 `0xd25062` 的 `aha/doubao_cli/main.cc`、`0xd26162` 的 `main_script_runtime.cc`、`0xd2618e` 的 `script_runtime.cc` 及 `meta/doubao.sym` 中 `aha_runtime_core::create_js_runtime`（VA `0x4472168`）、`create_js_runtime_snapshot`（VA `0x447254e`）、`deno_core`、`deno_fetch::aha_http`、`rusty_v8`。这是 Chromium 系 C++/Rust 定制宿主，内部包含 Deno 扩展、V8、内嵌 JS 和快照相关代码，不能按通用单文件打包器拆壳。
3. **运行时版本判定**　`meta/doubao.sym`、`meta/v8.asm` 给出了 `nm -DC`、`readelf -rW` 和 x86_64 objdump 的调用链。`v8::V8::get_version`（VA `0x4bb4d7a`）经槽 `0x51754a0` 到 `0x445e190`，跳转 `0x24356c0`，读取 `0x51daa68`，RELATIVE 指向 `0xd51836` 的 **14.7.173.29**。`0x18a0548` 也有该串。`0xc779a0` 的 `14.7.173.20-rusty` 并非上述 getter 返回值。不能由扩展源码路径推算标准 Deno CLI 版本，也没有可复用的 Linux ARM64 Aha 快照 ABI。`bin/node` 属于沙箱工具。
4. `resources/js_app/cli-manifest.json:1–10` 和 `env.json` 给出业务版本 `1.0.0.211`、commit `fc5a7380dfa08eb2320fde4755d3772e52d3d484`。主入口 `entry-cli-router/main.js`（1376558 字节），moa 服务 `entry-moa/main.js`（3456177），dispatch 服务 `entry-cli-chat/main.js`（409519），后两项各自的 manifest 设置 `automatic_start=true`。三者均是明文压缩 JS。`logs/help.trace` 打开 cli-manifest 和 cli-help.txt，`verify/finalPrompt/tmp/sys` 打开 router/main.js。读取帮助不能证明 JS 已启动。
5. 主 ELF 内 `0x1ad6bb8` 引入 `ext:js_runtime/global_aha.js`，`0x1ad6efa` 定义 `globalThis.Aha`，`0x1ad77fe` 至 `0x1ad78b0` 取 bootstrap 参数、设置 args、轮询 workerHost，`0x1ada400`、`0x1adb3d0`、`0x1adc0ea`、`0x1adc728` 调用私有 FFI、同步消息、取脚本和接收消息 op。`meta/js.host` 中 router 的 `0x81fe6` 读取 `Aha.args` 和 workerHost。用本机 ARM64 Node 分别执行三份 JS，`logs/entry-cli-router.node` 报“缺少 Aha 宿主”，chat 报 `bootstrap_failed / Invalid URL`，moa 报 `Automatic publicPath is not supported`。router 和 chat 即使报错也会返回 0，验收要看内容。重写这些接口、IPC、登录、网络、沙箱和服务端逻辑已超出重封装范围。

## 二、完整文件与 ABI 台账

`extract.py` 复核清单并逐项读取 ZIP 校验 CRC。`inventory.py` 以文件魔数分类，`files.tsv` 记录路径、类型、长度、完整 SHA-256。`abi.tsv` 对每个 ELF 列出架构、Build ID、最高符号版本、定义的动态符号数、RPATH/RUNPATH 和全部 DT_NEEDED。`meta/abi/<相对路径中斜杠换成下划线>.{elf,dyn,exports,imports}` 保存原始证据。表内“定义数”含弱符号、数据、绝对符号等，并非 API 个数。无独立 semver 的私有件用 **官方 2.40.2 + 表中 SHA-256 前 16 位** 标识，验证必须用完整散列。未从本次输入取得这些私有件的 Linux ARM64 ABI 实现，不给它们捏造 npm 对应包。

### 2.1 外层 15 个 ELF

均为 linux-x64。表中 GLIBC 列是该对象直接引用的最高 GLIBC 符号版本，不代表整个包的最低系统版本。除可移除的 updater，兼容版保留同版 x64 文件和相对布局，真原生版必须从厂商取得匹配 Linux ARM64 构件。用同名系统库替换私有库会破坏接口。

| 相对路径 | SHA 前缀 | GLIBC / 定义数 | 版本、接口与定位 |
|---|---|---|---|
| doubao | d0882339e2543f04 | 2.25 / 71680 | 2.40.2，前端、自派生 `--type=service` 和 `--type=crashpad-handler`，内含 Aha |
| doubao_mcp_helper | e144a4f369a6916f | 2.17 / 212 | 主程序 `0xcca708` 指名，MCP 独立进程。自身 `0x1358e`、`0x16b10`、`0x16b30` 指向相邻库和两入口 |
| file_utils_host | b15d447cc64782a1 | 2.25 / 3 | `libagent_infra.so:0x81c97` 指名，单独可执行文件，导出只有 __bss_start、_edata、_end |
| update | fdadde3f65a89294 | 2.17 / 212 | 独立事务 CLI，`0x16180` 为 updater/transaction.cc，兼容发行树删除 |
| libaha_v8_libm.so | e32e7350b3ecc66e | 2.16 / 23 | 主程序直接导入 `glibc_cos`、`glibc_sin` |
| libdoubao_clipboard_native.so | e5149942eb35ac1a | 2.25 / 4 | 直接导入 `doubao_clipboard_{is_busy,read_images,shutdown,write_text}`。provenance JSON 有源、清单、库和 notices 摘要，未提供源码 |
| libmetasecml.so | 617cd7659e8d6f1f | 2.17 / 4609 | 直接导入 `o0o0`，还导出 MSBridgeML、MSBridgeOV。`0x3912f2` 有 `v04.09.02-full` 字串，仅作为构建标记 |
| liblogifier_retrieval.so | 70eab9113c9c8fad | 2.17 / 7 | 直接导入 `logifier_{free,new_custom_async,response_callback,start_poll_retrieval_task,stop_poll_retrieval_task}` |
| libagent_infra.so | 57561988c635a248 | 2.25 / 47 | `agent_infra_version` 返回 `0.0.18`，另有 `agent_infra_create_object`、`agent_infra_async_invoke` 等。主 ELF `0xd96aa0`、`0xc8c788`，使用运行时解析 |
| libaha_net.so | 332da974f6166973 | 2.25 / 71 | 主 ELF `0xc88f61` 的 AhaNet_init，服务进程实际打开该库。直接依赖 libsscronet.so |
| libsscronet.so | 68aa2c4a7f813bd4 | 2.17 / 1429 | Cronet_Engine_GetVersionString、Cronet_*、FTX_*。`0x98c86` 有 `4.2.243.40-doubao` 字串，需 NSS、NSPR、GLib、GIO |
| libmcp_helper.so | 599612e68cfea483 | 2.25 / 2 | `saman_mcp_helper_abi_version()` 返回 1，另一符号 `saman_mcp_helper_run` |
| sbox/crashpad_handler | 57861a2191770426 | 2.17 / 1 | `--version` 报 Crashpad 0.8.0，导出 memfd_create。SDK 日志字符串 `0x24d620` 指向独立 handler，与主程序自派生角色分开 |
| sbox/sbox.so | e2c430f4a16cef44 | 2.17 / 106 | `.sbox.version` 标记 1.2.4-alpha.0，文件和进程操作接口如 open、execve 等以 exports 为准，需 GLIBCXX_3.4.21、CXXABI_1.3.9 |
| sbox/sbox_sdk.so | 0f3e4c1ab96e0e53 | 2.28 / 9 | 同版，`SBoxSDK_Init`、`SBoxSDK_CreateSandbox`、`SBoxSDK_Action` 等。agent_infra 中 `0x7b83e`、`0x89472` 指向 SDK 及 dlopen，`0x7f186`、`0x90298` 指向 sbox.so 和 handler |

复核版本看 `meta/abi-version.asm`、`meta/*.str`（`strings -a -n 5 -t x`）、`tooltest.log`。主程序 DT_RPATH 为四次 `$ORIGIN`，四个直接私有依赖以 `meta/abi/x_doubao.imports` 和 `deps.log` 为准。`cases/auth/sys` 能看到同目录 sscronet 和 aha_net 被打开。MCP、文件工具和沙箱的连接证据主要来自符号和路径字符串，未在已登录任务中调用。

### 2.2 沙箱归档内另有 16 个 ELF 和 2 个静态库

`x/task-mode-resource/runtime-bundle/manifest.json` 为 schema 1，bundle `20261111T080331Z`，platform `linux-x64`。五个 ZIP 的校验值与实际 MD5 一致，外层清单同时覆盖其 SHA-256。`packages/base-c44f10a07250409a3a80bb34640098cb.zip` 版本 0.10.0，7043 条记录中有 6335 个非目录项（含 1050 个符号链接），合计 544947590 字节。`ensurepip/_bundled/pip-26.2.1-py3-none-any.whl` 的 476 项也已检查。四个 `packages/dlc-<MD5>.zip` 各含一个工具。详见 `extract.log`、`base.list`、`wheel.list`、`*.list`。

`inner/base/activate.rc:11–22,46–68,83,103–106` 以 `CUA_BASE_PACK_DIR` 为根，Linux 设置 `LD_LIBRARY_PATH` 的首项为其 lib。隔离模式将 `CUA_DLC_DIR/override/bin`、`override` 放在 base 的 node_modules/.bin 和 bin 之前，非隔离模式还区分用户 PATH 的优先级。保持 ZIP 和链接原状，勿用分析目录重打 ZIP。`tooltest.log` 是各可执行文件的实跑结果。

| base 相对路径 | SHA 前缀 | GLIBC / 定义数 | 标识与 ABI |
|---|---|---|---|
| bin/node | 3517c2df0b2f8cd7 | 2.28 / 89601 | v22.23.2，GLIBCXX_3.4.21、CXXABI_1.3.9。`lib/node_modules/{npm,corepack}/package.json` 分别为 10.9.8、0.34.6 |
| bin/python3.14 | 850bfe4ac6a1f7ea | 2.17 / 1913 | CPython 3.14.7，搜索 `$ORIGIN/../lib`，未直接依赖 libpython |
| lib/libpython3.14.so.1.0 | baa9260e2d1efec2 | 2.17 / 1906 | 同版 Python C API，libpython3.14.so 链接见 base.list |
| lib/libpython3.so | 30ab8891c24b2934 | 2.2.5 / 2 | DT_NEEDED 包含 `$ORIGIN/../lib/libpython3.14.so.1.0` |
| lib/python3.14/lib-dynload/_dbm.cpython-314-x86_64-linux-gnu.so | 9f27a7f4aef0f9d4 | 2.17 / 3 | `PyInit__dbm` |
| 同目录 _tkinter.cpython-314-x86_64-linux-gnu.so | 9cbf927b608a0b7d | 2.2.5 / 3 | `PyInit__tkinter`，依赖下两项 |
| lib/libtcl9.0.so | 5f517c3a3eed58df | 2.14 / 842 | Tcl 9.0.4，见 lib/tcl9.0/init.tcl |
| lib/libtcl9tk9.0.so | f177b1c446832c93 | 2.15 / 444 | Tk 9.0.4，见 lib/tk9.0/pkgIndex.tcl |
| lib/itcl4.3.8/libtcl9itcl4.3.8.so | 66199cfa23868e31 | 2.14 / 4 | Itcl 4.3.8，Itcl_Init、Itcl_SafeInit |
| lib/thread3.0.6/libtcl9thread3.0.6.so | a18ee4e84a55363e | 2.14 / 3 | Thread 3.0.6，Thread_Init |
| bin/realpath | 8b19ea722c4d64ce | 2.34 / 0 | uutils coreutils 0.13.0，整个台账最高的直接 GLIBC 要求 |
| bin/rg | e62198eb19b136b8 | 静态 PIE / 0 | ripgrep 15.2.0，rev e89fff89ac，PCRE2 10.45、JIT |

另见 `itcl.log` 和 `meta/inline.log`。`lib/itcl4.3.8/libitclstub.a`、`libitclstub4.3.8.a` 的 SHA 前缀分别为 `9a480e75efc0d4dd`、`6e04b61b0391f7ec`，各自在 `0xbc` 包含同一份 2120 字节 x86-64 ET_REL `itclStubLib.o`，导出 Itcl_InitStubs、itclIntStubsPtr、itclStubsPtr，引用 tclStubsPtr。仅供链接，不计入 31 个可执行文件和共享库。没有独立 .node、pty.node、tree-sitter、sharp、keytar、SQLite addon 或 fd 可执行文件。系统依赖中的 libsqlite3 是另一层，见 `deps.log`。

**四个 DLC** 都是 linux/amd64、CGO_ENABLED=0、无动态导出和 DT_NEEDED 的 Go 程序，调用接口是命令行。`meta/more.log`、`meta/*.go` 给出 Go build info、模块和构建参数。不能按 DLC 版本猜内部 CLI 版本。

| ZIP MD5 / 内部文件 | SHA 前缀 | 清单版 / 实测 --version | Go 版本、入口、修订 |
|---|---|---|---|
| d69d28f79060f5613966664b04138e21 / design-cli | e740db0561dcbb44 | 1.0.2 / 不识别此选项，退出 2 | 1.24.13，design-cli/cmd/design-cli，97a294732afb + dirty |
| 650226fce011347c707c1a9ed5211981 / lark-cli-linux-amd64 | 518e47712f1eec8d | 1.2.98 / v1.0.104+4e993e8 | 1.25.8，code.byted.org/lark/larksuite-cli-server/cmd/lark-cli，4e993e8545f0 + dirty |
| e20ee8ae73ea9a1d840fb35410718102 / mediakit-cli | b6188ce4277bc10e | 1.0.14 / 0.2.2 | 1.24.5，mediakit-cli/cmd/mediakit，8d4e81d2b5b5 + dirty |
| 41028621988e9514eec5e1fd69db7e89 / meegle-cli | 9f27a45ba28c6e03 | 1.0.12 / 1.0.22 | 1.26.1，code.byted.org/dc/lark-project-cli/cmd/meegle，(devel)，未记录 VCS |

原生路线必须取得同版 ARM64 DLC 或相应源码（含三份未提交改动、第四份准确源码和各自 ldflags）。拿到后用对应工具链在各模块根执行 `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -mod=readonly -o <目标> <表中入口>`，补入厂商提供的构建参数，核验 `go version -m`、CLI 参数和真实沙箱调用。当前输入只能确定性复用这些 x64 字节。拿公开同名 CLI 替换无法证明行为一致。

**可独立取得的 ARM64 工具**。下列制品已在 `public/` 校验，Node、Python、rg 已在本机运行。`public/arm.log`、`public/py-verify.log`、`pins.log` 和 `itcl.log` 为证，Python 已实际导入 `_dbm` 和 `_tkinter`。若未来厂商给出原生宿主与沙箱清单，用相同版本作为候选，逐一跑工具和导入测试。当前兼容版保留原始 base，不单改平台名或包摘要。

- [Node 官方校验表](https://nodejs.org/dist/v22.23.2/SHASUMS256.txt) 同目录的 `node-v22.23.2-linux-arm64.tar.xz`，SHA-256 `fff4078c5def658577f92c88db7db3bc0072924bfb93fe52c1e744a54e94abb8`。取 bin/node，保留 npm 和 Corepack 的对应 JS。
- [ripgrep 15.2.0 发布页](https://github.com/BurntSushi/ripgrep/releases/tag/15.2.0) 的 `ripgrep-15.2.0-aarch64-unknown-linux-gnu.tar.gz`，SHA-256 `a740b91c82eaf9914cfedd353572f2791cbe0162c84101ee0951058f4dcbc90d`。取 rg，验证 NEON 和 PCRE2。
- [python-build-standalone 20260901](https://github.com/astral-sh/python-build-standalone/releases/tag/20260901) 的 `cpython-3.14.7+20260901-aarch64-unknown-linux-gnu-install_only.tar.gz`，SHA-256 `30f1cc489be654477d895b441e196bb080738bf0456da82080ad4ab66a22d80f`。以 python/ 为根整体迁移表中九项 Python、Tcl/Tk 构件与配套库、两个 .a、标准库、配置和软链接。扩展后缀变为 `cpython-314-aarch64-linux-gnu.so`。删除旧架构残留，验证 `import _dbm, _tkinter`。
- [uutils 固定提交](https://github.com/uutils/coreutils/commit/b54bd056b3a98f0333a08111b6deaf17dc42a739) 对应 0.13.0，`public/{uutils,uutils.toml,realpath.toml}` 确认包名、bin、Rust 版本下限 1.88.0。拟在 ARM64 checkout 此提交后运行 `cargo build --release --locked -p uu_realpath --bin realpath`，验证 `target/release/realpath --version` 及链接解析。此项只验证了源码和 manifest，未做 Rust 构建。

### 2.3 内嵌流、WASM 和落地文件

`deep.py` 对 `files.tsv` 逐文件搜索 ELF/WASM 头和压缩魔数，已展开的 ZIP 按成员扫描。`deep.log` 记录 7000 个路径（含早期运行现场）、139289 个连续标准或 URL-safe Base64 候选（至少 64 字符）以及 818 个递归流。`meta/hits.log` 保留原始命中，`meta/inline.log` 记录结构筛选结果，`meta/false.log` 记录未完整解码流。gzip、zlib、xz、bz2 的输入窗口为 8 MiB，输出上限 64 MiB，递归至四层。`more.py` 对 EOCD、tar、Zstd 复核，48 个 Zstd 魔数中 14 个能计算帧长，`zstd.log` 显示均未通过解压。Lark 文件 `0x1d5aa08` 的 ZIP 目录结束记录对应 598 份时区数据，见 `meta/zone.list`。没有发现额外可装载 ELF。这个结果不覆盖任意自定义加密、分段编码或未完整解码的流。

`node wasm.cjs` 用 WebAssembly.Module 验证独立文件、Base64 解码和截取后的模块。`wasm.log` 列出完整摘要及导入导出，`pins.log` 保存 Node 周边 JS 与 SWC、Yoga 源码路径字符串。共 **10 处、8 种内容**。保留其原始字节和加载位置。

| 位置（Base64 为编码起点） | 字节数 / SHA 前缀 | 识别依据 |
|---|---|---|
| x/doubao `0x184ec80`、`0x184eca0` | 17 / 0d7c20c734，16 / aed4768d84 | 两个仅有类型节的模块，导入、导出均 0。长度以截取后验证为准 |
| entry-cli-router/main.js `0x11d5d6` | 71736 / 7ba9c9483c | data URI，Yoga 布局，30 个导入、8 个导出 |
| resources/js_app/8485c99ecf006386.wasm | 36677 / 4ec0dabdbf | `meta/js.module` 中 moa `0x2f42b7` 的模块 33203 和 `0x317edd` 的 @larkwasm/crypto，导出 sm4crypto_*，见 `meta/wasm.txt` |
| base/bin/node `0x31256c1`、`0x3455a9d` | 2504689 / 2c8132e2c9，22164 / 261278e84d | SWC transform / transformSync、CJS 解析 |
| base/bin/node `0x3494bbe`、`0x34a49fb` | 48615 / b96063c7ce，48643 / 989f2025b2 | llhttp_*。同一对也在 `base/lib/node_modules/corepack/dist/lib/corepack.cjs` 的 `0x3db30`、`0x4da05` |

`runtime.py` 和 `runtime.log` 再扫 home、testhome、cases、verify、innerhome、recheck 下 611 个普通文件（含测试输出，排除跟踪日志、链接和套接字）。无新增 ELF、WASM、ZIP、gzip、ar 魔数或可解码的对应 Base64 命中。`verify/finalList/tmp/home/.local/share/doubao_cli/` 下可见日志、锁、aha_net/version 等，另查 `verify/finalList/tmp/sys` 中的临时控制目录和套接字。运行现场不得随包分发。

`x/browser-use/deploy.py:27–32,126–162,200–228` 另有按需下载。`platform.machine()` 的 x86_64 和 aarch64 分别选择 `chromium-browser-stable_146.0.7680.31-1_{amd64,arm64}.deb`，按相邻 SHASUMS256.txt 校验。还下载 `gac_runtime.whl`，校验固定 SHA-256 `dfba170bf9fbb2790bbf2427eb75dc28a83e66c3e4a3ff0fd8eaed9f6749e801` 并核验纯 Python 元数据。两者均未内置。`syscalls.log` 表明转译下 Python 报 x86_64。若要启用浏览器，需在真实工作流查明由哪个 Python 执行 deploy.py，并检验浏览器进程架构、依赖和沙箱。离线安装不承诺离线浏览器服务。
## 三、平台判断、校验与重写边界

脚本路径相对 `upstream/npm-package/`，行号可在 `audit.log` 或用 `nl -ba` 复核。兼容版用独立 manifest 同时声明 host 和 guest，原件在输入层逐字节验证。

| 位置 | 实际行为 | Stage 2 处理 |
|---|---|---|
| package.json:6–27、artifacts.json:2–19 | bin 指向 scripts/run.cjs，postinstall 调 install.cjs。os 和 cpu 是独立列表，已分别含 linux、arm64。制品只有 linux-x64、darwin-arm64、win32-x64 | 生成全新 package.json，固定 os 和 cpu，换入口，移除上游安装、发布、更新脚本及 publishConfig。禁止拷贝 x64 元数据冒充 linux-arm64 |
| scripts/runtime.cjs:7、install.cjs:10–26,130–139 | `process.platform` 与 `process.arch` 用连字符拼接。validateConfig 要求三个平台各有 HTTPS、安全单层目录及 64 位十六进制散列。--check 在 134 行提前返回，实际阻断在 138 行 `!platforms.includes(platform)` | 仅下载辅助进程使用 run-as-x64。新的 launcher 检查真实 Linux 和 aarch64。上游若新增 linux-arm64，进入原生完整性检查分支 |
| install.cjs:28–63,81–116,212 | 缓存名为小写 SHA-256。拒绝链接或多硬链的缓存，先复制私有快照，再验 SHA。缺失或校验失败可 HTTPS 重下，临时文件改名入缓存。解包前检查 tar 路径。安装成功尝试删除下载缓存 | 在官方 install 事务之外独立缓存。固定包版本、archive.root 和原始摘要，二次验每个成员以及 ZIP CRC、MD5。未知格式停止 |
| install.cjs:65–79,149–165 | schema、target、version、entrypoint、files、路径、存在性和可执行位。正式安装还要求 update、doubao 为单链接普通文件并复制 updater。validateRuntime 未逐个比较 size、sha256 | 在原件上验证，构造发行树时删除 update。另存上游原始 manifest 作来源记录，生成发行树自己的文件清单，不能再走原 checkCurrent |
| runtime.cjs:9–46,58–82 | Linux 默认 `$XDG_DATA_HOME/doubao_cli/app`，否则 `$HOME/.local/share/doubao_cli/app`。目录需绝对路径，directory 检查属主和写权限，checkCurrent 拒绝 current 为链接且按当前平台调用 validateRuntime | 新包从自身版本目录启动，不读写官方 app/current。应用数据和 IPC 另做隔离测试，保证普通用户独占目录 |

**实测区分三种校验。**

1. `integrity.log` 中测试副本 `isolated/probe` 修改 cli-help.txt，SHA 从 ea5bdee6… 变为 6086a921…。对 x64 调 validateRuntime 仍通过，对 ARM64 则拒绝。将根 manifest 改名、移走 update 后直接运行主程序，帮助显示 `STAGE1_HELP_SENTINEL`。`plain.sh`、`plain.log` 的同副本 --list 和 -p 仍到达登录提示。说明这些启动路径不要求原始帮助摘要、根清单或 updater，不能推及所有业务资源。
2. `txn/log`、`txn/sys` 在独立空目录以真实 updater 运行 `--app-root=<临时目录>/app --staging=.staging-123456 --from-version= --to-version=2.40.2 --operation=install`。测试 payload 仅有 probe，仍得到 current/probe 和 install-results.json，退出 0。这个提交事务不能替代上游下载校验。
3. `update.cjs:92–103` 的 SHA-256 对象是 npm 包目录真实路径，用于定位安装实例。`meta/js.hash` 中 router `0x4c155` 校验内容字节与 content_hash，`0xa6335` 是 PNG 头，moa `0x19a100` 检查上传结果。未观察到这些路径校验主 ELF 自身 MD5、SHA、长度或签名的证据。文件名里的 signed 不足以证明启动时验签。保留全部可验证摘要、签名和业务内容校验，遇到未来新增验证要按新规范处理。

**内部架构引用。** `markets.py`、`meta/all-arch`、`meta/all-hash`、`meta/js.arch`、`meta/more.log` 及 `meta/doubao.str` 可逐项定位。

- 主程序 `linux-x64` 正好三处，`0xd538e8` 为字符串，`0xd97762` 是下载地址中的部分，`0xd97789` 是平台值。后两处位于 `0xd976be` 的 `sandbox_env_package_v3`，`0xd977c2` 含 base 的 MD5。另有 `0xd5445c` 的 x86_64、`0xd884d0` 的 X11 User-Agent。无 `linux-arm64`、`process.arch`、`os.arch(` 命中。主 ELF 导入 uname，来宾看到 x86_64。保留 x64 来宾语义。原生重建时要求厂商同步变更宿主内置配置和 bundle，不能只替换 ZIP 或全局替换等长字符串。
- 三个 JS 入口的 `os_arch` 取设备信息，chat `0x40316`、router `0x6d102`、moa `0x2a63b3`。moa `0xee4e` 与 `0x6d2ec` 的 x86_64 在解析 ChromeOS UA。未发现 JS 对 Linux ARM64 的启动白名单。base 内 npm、Corepack、node-gyp 等依赖自身也有架构选择，保留与其 Node 一致的语义。browser-use 的平台分支见 2.3。

## 四、显式、交互式和后台更新

### 4.1 官方控制流与可复核观察

`upstream/npm-package/README.md:36–44` 说明了同版跳过、交互确认和检查例外。以下按照实际代码分支区分更新通知、显式请求和后台工作进程。

1. **显式命令**　`scripts/run.cjs:9–12` 在检查 current 前匹配首参数 `update`。`update.cjs:325–373` 只接受不重复的 `--yes` 和 `--service-start`。`distribution:16–27` 取包名、registry、tag，`latest:182–189` 通过本机 Node 调 npm view 取版本，`planUpdate:191–212` 校验全局 prefix、已装版本和远端是否更高。`upgrade` 无对应 wrapper 分支。
2. **普通启动**　`run.cjs:13–35,57–61` 对 --version、-v、--help、-h、exit、--service-stop 及 auth/login/logout 的帮助跳过通知。`update.cjs:440–448` 还要求三个标准流全是 TTY、无 CI、`DOUBAO_CLI_NO_UPDATE_CHECK` 不为 1。满足时查询 latest，超时 3000 ms。发现新版会询问，确认后 `update.cjs:214–247` 检查运行实例、按原 prefix 调 npm 全局安装指定版本、复核新 current。`notifier.cjs` 用替身模拟 2.40.3，`notifier.log` 证明设置 opt-out 能关通知，显式 update 仍会分派。未见普通启动无条件静默安装。
3. **后台交接**　`update.cjs:251–258,333–438,454–460` 创建 UUID，在 logs/update 使用 .ready、.go、.result、.install-result 和日志文件。可交互时选择 foreground，否则 background。经原生 `--internal-update <mode> <uuid> <installation>`，派生 `--internal-update-worker`，再交给 Node 的 update.cjs worker，按运行锁和参数处理旧实例、安装、可选服务重启。`install.cjs:166–210` 写 npm-installation.json（包目录、Node、npm CLI、路径摘要），以 .staging-* 和 .updater-* 调用独立 update 事务。后台模式是明确发起更新的一条路径。
4. **二进制交叉验证**　`meta/all-update` 中 `0xcb67b1` 为 update.cjs，`0xccecf5` 为 --internal-update-worker，`0xcd8bef` 为 npm-installation.json，`0xd32164`、`0xd3915d`、`0xd39201` 是 DOUBAO_CLI_NPM_INSTALLATION、PACKAGE、NODE。`meta/doubao.str` 中 `0xd25a85` 为 ipc/update_handoff.cc。`static-tests.log` 中裸 ELF 的 update、upgrade 均报非法参数并返回 2，两个内部选项缺有效参数时均返回 1。`verify/tty-internal/out` 及 `verify/tty-internal/tmp/sys` 记录了交接缺失匹配 npm 安装而失败。没有在真实用户 npm 前缀执行更新。
5. **其余命中**　`meta/js.update` 的 moa `0xee58c` 定义 GetLatestVersion 调用 `/samantha/desktop/get_latest_version`，未找到其接入 CLI 替换链的调用证据。`meta/more.log` 未在主 ELF 找到 auto-update、self-update 及下划线和连写变体。`meta/all-update` 在 Lark DLC 另找到 `0x14466b1` 的 CanAutoUpdate、`0x1459788` 的 selfupdate.Updater 和 `0x14a6cac` 附近的 cli/cmd/update。须单独隔离并审计其可写区。没有实证说明 Lark 会更新豆包本体或默认自动执行。任务包和浏览器拉取也应与主程序更新分开监测。

### 4.2 两个发行形式共用一个入口

- 只交付新 launcher。发行树不带上游 run、install、runtime、update 四份 CJS、原生 update、npm-installation.json 及其 .updater-* 临时副本。用白名单从校验后的原件复制。保留 cli-manifest.json，另存原厂根清单在 provenance/。启动前清除 `DOUBAO_CLI_NPM_{INSTALLATION,PACKAGE,NODE}`、`DOUBAO_CLI_{INSTALL_OPERATION,UPDATE_JOB,UPDATE_YES,WAIT_FOR_RUNTIME}` 和 `npm_execpath`，设置 `DOUBAO_CLI_NO_UPDATE_CHECK=1`。不注入官方安装标识。
- 仅对首个命令位的 `update`、`upgrade` 及其参数输出到 stderr，退出 2。例如“此 Linux ARM64 兼容版不支持内置更新。请在构建仓库执行 scripts/build-arm64.sh latest，再安装新生成的 ARM64 包。”内部选项 `--internal-update` 和 `--internal-update-worker`（含等号形式）在选项位直接拒绝。保留 `-p update`、提示词、双横线后的文本和正常 help。不能按任意子串过滤。
- 让旧包、版本目录、用户数据和可写 DLC 缓存相互分离。入口不写官方 current、不调用 npm，不让工具的安装目标解析到发行目录。用独立 XDG 数据根做实测，另检查 `/tmp/dcli-<uid>` 及服务锁。HOME 隔离不足以证明 IPC 隔离。若与同 UID 已有官方服务冲突，报错退出，不替用户终止服务。发行目录默认只读，更新只能由显式本地安装流程切换版本。权限位本身无法防止同一 UID 主动改写文件。
- 用模拟有新版的 npm、伪终端、无 TTY、CI、伪造旧环境变量覆盖三条控制流。监测子进程、registry 访问和安装目录前后全量摘要，显式及启动测试均要求无安装、无更新交接、无覆盖。普通业务有自己的网络路径，不能把任意联网命中都认作更新。
## 五、已在 11FK 验证的转译 PoC

### 5.1 对照组与三处改动

- `smoke.log`、`cases/{list,qemu,cpu,newer,orig,compat}/` 中的 sys 和 rc 记录了执行路径和结果。机器已注册 x86-64 binfmt（`binfmt.log`），直接运行 x64 成功不能说明其原生可执行。系统 QEMU 10.0.13、显式指定 qemu64 CPU、Debian backports 11.1.3 和自行编译的未改 10.0.13 均复现 `--list --json` 退出 139。`cases/box` 的 Box64 缺 libgcrypt，补 ARM 库后 `cases/box2list` 仍退出 134，其 home 下原生日志记录 peer.pidfd_open errno=22。没有选 Box64。
- `testhome/auth/home/.local/share/doubao_cli/logs/native/` 记录 Socket name too long。使用深层工作目录作 TMPDIR 会引入额外故障。测试用独立挂载命名空间将工作树临时目录映射成短 `/tmp`。`syscalls.log` 的独立探针在此内核上验证 openat2、pidfd_open、inotify_init1 均可用。
- 以下是本次 `qsrc/{signal,self,tty}.diff` 的全部新增代码，面向 **10.0.13+ds 原始源码**。用原文上下文定位，定位失败停止构建。仅供本项目私有转译器，不能改变系统 binfmt 或放宽来宾沙箱。

**A. `linux-user/signal.c`，原第 975 行，host_sigsegv_handler 内、既有写翻译块保护页的判断前。** `dbg/2732.log` 记录来宾在 `0x7de0000000` 请求 512 MiB 的匿名映射并设置 RWX。`cases/debug/sys` 记录宿主先 RW，再将 `0x7de0001000` 的 4096 字节设为只读。线程 2761 收到 `SEGV_MAPERR`，地址 `0x7de00012f0`，对应 `dbg/2761.log`。原 QEMU 此分支只处理 ACCERR。仅在写入有效、原可写、可执行、匿名、当前被撤掉写位的页时归一化错误码，交回原保护页逻辑。未改来宾 ELF。独立 A/B 中 `cases/orig/rc` 为 139，`cases/compat/rc` 为 4。还需回归真实未映射和只读页故障，禁止吞掉普通 SIGSEGV。

```c
    if (is_write && is_valid && info->si_code == SEGV_MAPERR) {
        const int want = PAGE_VALID | PAGE_WRITE_ORG | PAGE_EXEC | PAGE_ANON;
        int flags = page_get_flags(guest_addr);
        if ((flags & (want | PAGE_WRITE)) == want) {
            info->si_code = SEGV_ACCERR;
        }
    }
```

**B. `linux-user/syscall.c`，原第 8914 行后，do_execv 内解析 `is_proc_myself(p, "exe")` 后、safe_execveat 分支前。** 只处理普通 execve、目标和 argv[0] 都等于当前来宾真实文件的自派生。由宿主 `/proc/self/exe` 再执行同一份私有 QEMU，保留环境和 `QEMU_LD_PREFIX`。若直接交给宿主，会依赖系统 binfmt 或遇到 Exec format error。`verify/finalPrompt/tmp/sys` 已观测两个 execve，分别是 crashpad-handler 和 service，另有 router JS 的实际 openat。

```c
    if (!is_execveat && argc && !strcmp(exe, real_exec_path) &&
        !strcmp(argp[0], real_exec_path) && access(exe, X_OK) == 0) {
        char **self = g_new0(char *, (size_t)argc + 2);
        self[0] = (char *)"qemu-x86_64";
        memcpy(self + 1, argp, (size_t)argc * sizeof(char *));
        ret = get_errno(safe_execve("/proc/self/exe", self, envp));
        g_free(self);
        unlock_user(p, pathname, 0);
        goto execve_end;
    }
```

**C. `linux-user/ioctls.h`，原第 47 行 TIOCGPTN 后。** `tty.log` 的交互路径报 errno 25，`verify/ttyio/tmp/guest.log` 指向 `ioctl(18,0x80045432,...)`。`syscalls.log` 证实是 TIOCGDEV。加入整型读取映射，`verify/ttyfinal/tmp/sys` 的两次 ioctl 均成功。

```c
#if defined(TARGET_TIOCGDEV) && defined(TIOCGDEV)
     IOCTL(TIOCGDEV, IOC_R, MK_PTR(TYPE_INT))
#endif
```

### 5.2 构建参数、依赖锁和复核

[Debian QEMU 原始源码](https://deb.debian.org/debian/pool/main/q/qemu/qemu_10.0.13+ds.orig.tar.xz) 的 SHA-256 为 `6a0888e806c2ffc0c5f0733e974f9aea55491950d3c47c98669c8b236dde59ae`（`qsrc/source.dsc`、`pins.log`）。PoC 在 qsrc 内下载 .deb 并用 dpkg-deb -x 解出本地构建依赖。`qsrc/envstat`、`qsrc/makestat`、`qsrc/statconfig.log`、`qsrc/statbuild.log`、`qsrc/ttybuild.log` 对应 GCC 14.2.0、GLib 2.84.4、Meson 1.7.0、Ninja 1.12.1、pkgconf、libffi、PCRE2、python3-venv 和 pycotap。构建目录与 src 同级。

```bash
../src/configure --disable-download --disable-docs --disable-install-blobs \
  --disable-system --target-list=x86_64-linux-user --disable-werror \
  --disable-tools --disable-guest-agent --disable-plugins --disable-debug-info \
  --disable-capstone --disable-gcrypt --disable-gnutls --disable-nettle \
  --disable-slirp --disable-fdt --static
ninja -j6 qemu-x86_64
```

本机最终 `isolated/qemu` 为 AArch64 静态 PIE、无 PT_INTERP，TCG native (aarch64)，SHA-256 `eb9b86780c03183c541217d32e2e144f1f9d607acb6b478bafaf93ba961cf64d`。这是一次构建的身份记录。重建结果需另行验收。静态 glibc 链接器对 getaddrinfo、getpw* 的运行库发出警告，跨系统 DNS、用户查询和真实 TLS 不能只凭静态标志宣告兼容。

**来宾依赖**　PoC 将本机 `/lib/x86_64-linux-gnu` 复制至 `isolated/sysroot/lib/x86_64-linux-gnu`，`lib64/ld-linux-x86-64.so.2` 相对链接到 `../lib/x86_64-linux-gnu/ld-linux-x86-64.so.2`。`deps.log` 记录了这台机器的 amd64 包版本和 loader --list 检查。Stage 2 应从可信的 Debian 13 快照或经校验的本地缓存取以下版本，记录实际 .deb SHA-256。它们是实验环境的起始集合，未声称已经最小化。

```text
gcc-14-base=14.2.0-19
libatomic1=14.2.0-19
libblkid1=2.41.5-0+deb13u1
libc6=2.41-12+deb13u6
libffi8=3.4.8-2
libgcc-s1=14.2.0-19
libgcrypt20=1.11.0-7+deb13u1
libglib2.0-0t64=2.84.4-3~deb13u5
libgmp10=2:6.3.0+dfsg-3
libgnutls30t64=3.8.9-3+deb13u4
libgpg-error0=1.51-4
libhogweed6t64=3.10.1-1
libidn2-0=2.3.8-2
libmount1=2.41.5-0+deb13u1
libnettle8t64=3.10.1-1
libnspr4=2:4.36-1
libnss3=2:3.110-1+deb13u5
libp11-kit0=0.25.5-3
libpcre2-8-0=10.46-1~deb13u3
libselinux1=3.8.1-1
libsqlite3-0=3.46.1-7+deb13u2
libstdc++6=14.2.0-19
libtasn1-6=4.20.0-2+deb13u1
libunistring5=1.3-2
zlib1g=1:1.3.dfsg+really1.3.1-1+deb13u1
```

按 `apt-get download <包名>:amd64=<版本>` 的语义从独立 amd64 APT 索引取件，用 `dpkg-deb -x` 到私有目录。无须修改用户机器的 dpkg 架构。处理 usrmerge、相对链接、NSS/NSPR 模块与 notices，不能只筛 DT_NEEDED。按每个动态 ELF 运行 `QEMU_LD_PREFIX="$root/sysroot" "$root/qemu" "$root/sysroot/lib64/ld-linux-x86-64.so.2" --list "$file"`，再查实际打开的库和运行时 dlopen。不能把来宾 LD_LIBRARY_PATH 全局导出给宿主。版本下架或签名、摘要不符时停止，不能随意换 libc。

### 5.3 测试矩阵与剩余边界

`priv.sh`、`ttyhost.sh` 仅供本机隔离复测。命名空间准备需要挂载权限，实际 CLI 在空环境、UID/GID 65534、无附加组、no-new-privs、无外网、系统 amd64 库和加载器被空目录遮蔽的条件下运行。每次用新的测试目录，**只在私有挂载命名空间中执行这些测试脚本**。`clean.py` 在记录前台退出码后清理同一测试命名空间的残留 QEMU 子进程，尾部由此产生的终止信号不代表前台崩溃。安装和运行本身不依赖这些测试挂载命令。

```bash
# 从 work/stage1 开始。以下仅使用固定测试参数
readelf -hW isolated/qemu
readelf -lW isolated/qemu
sha256sum isolated/qemu
unshare -mn --propagation private bash priv.sh "check-$$" --list --json
unshare -mn --propagation private bash ttyhost.sh "ttycheck-$$" --list --json
```

| 用例 | 预期与实测 | 证据 |
|---|---|---|
| --version、--help、login --help、--service-status | 0，版本 2.40.2、有中文帮助、服务未开启 | final-tests.log 和 verify/final*/tmp/rc |
| auth status、--list --json、-p test --json | 4，stderr 含 login_required，无 139 或 ELF 加载失败 | 同上，verify/finalPrompt/tmp/sys |
| 带伪终端的 --list --json | 4，login_required，无 errno 25 | ttyfinal.log、verify/ttyfinal/tmp/sys |
| 移除 updater 和根清单的非跟踪副本 | --list、-p 均 4 | plain.log、plain.sh |

完稿复测的 `recheck/tty.log` 和 `recheck/probe.log` 分别复现带伪终端的 --list、去除更新器和根清单的 -p，两个独立 HOME 均得到 4 和 login_required。

保留一次失败记录。`ttyfixed.log` 中打开额外来宾跟踪时一次得到 3 和 service_unavailable。之后关闭该跟踪的 ttyplain、ttyfinal 均为 4。性能与服务时序仍须重复测试。**验收止于未登录业务入口。** 当前 B 只覆盖自启动，未覆盖其他文件、execveat、通过宿主 shell 间接启动的 x64 工具。分别运行 --version 也不能证明真实 MCP、沙箱、浏览器、剪贴板、联网登录和服务常驻可用。真机阶段应在没有全局 binfmt 的独立 ARM64 环境验证，不要修改此机全局设置。
## 六、Stage 2 实施计划

以下为计划新增的仓库相对路径，**不是本阶段产物**。入口统一为 `scripts/build-arm64.sh [version]`。产品先选择是否接受兼容版。建议脚本用 `DOUBAO_BUILD_MODE=native|compat` 明确交付语义，缺省策略由该决定固定。native 模式缺上游产物应明确报错，禁止自动降级后仍标“原生”。

### 交付布局与接口

```text
dist/
  doubao-cli-linux-arm64-compat-<v>.tgz
  doubao-cli-linux-arm64-compat-<v>.tar.gz
  install-arm64.sh
  SHA256SUMS
  provenance.json
  notices/
便携版展开后/
  bin/doubao
  runtime/qemu-x86_64
  runtime/sysroot/lib64/ld-linux-x86-64.so.2
  runtime/sysroot/lib/x86_64-linux-gnu/...
  runtime/guest/{doubao,doubao_mcp_helper,file_utils_host,lib*.so,...}
  runtime/guest/{sbox,resources,task-mode-resource,browser-use}/...
  provenance/{upstream-manifest.json,inputs.json}
  runtime-manifest.json
  LICENSE
  notices/
```

兼容 npm 包建议使用以下最小元数据，版本从已验证包生成。`runtime.tar.gz` 和便携版来自同一份装配树。外层 bin 是小型本地引导，按内嵌归档的摘要解包到用户私有版本目录后进入同一个 `bin/doubao`。不把依赖符号链接交给 npm 直接打包，避免 npm pack 的文件过滤和链接行为影响 sysroot。

```json
{
  "name": "doubao-cli-linux-arm64-compat",
  "version": "2.40.2",
  "private": true,
  "os": ["linux"],
  "cpu": ["arm64"],
  "bin": {"doubao": "bin/doubao"},
  "files": ["bin/doubao", "runtime.tar.gz", "runtime.sha256", "LICENSE", "notices", "README.md"]
}
```

原生分支若通过验收，则两个包名移除 `-compat`，用 `runtime/native/` 取代 qemu、sysroot 和 guest，直接 exec Linux ARM64 主 ELF。`runtime-manifest.json` 至少含 schema、mode、host、payloadTarget、upstreamVersion、entrypoint、每项路径/类型/权限/链接目标/大小/散列。compat 模式分别填写 linux-arm64 与 linux-x64。`inputs.json` 固定 npm integrity、归档 URL 和 SHA-256、QEMU 源与补丁摘要、.deb 版本及摘要、构建器版本。生成文件清单时不含清单自身，由外层归档摘要覆盖。保留厂商 LICENSE、clipboard-native-licenses.txt、依赖 notices 和 QEMU 对应源码及补丁的获取说明，公开发布前核实各自的分发条件。

### 审查重点

| 高风险输入或状态 | 期望行为 | 测试归属 |
|---|---|---|
| 新版本变更脚本导出、清单、二进制或签名 | 拒绝未知结构，不猜平台或版本 | A |
| 并发缓存写、坏包、ZIP 链接或路径越界 | 不读半成品，不越出私有目录 | A、D |
| 系统无 binfmt 和 amd64 库，TTY 或后台子进程重启 | 主进程和每个受支持的 x64 子进程均走私有运行时 | B、E |
| 启动遇新版、伪造更新参数、同 UID 旧服务 | 不覆盖、不误杀、不串接旧实例 | C、E |
| 带空格和中文的目录、npm 链接、无 root、离线及断电 | 两种安装可用，更新失败保留旧版本 | D、E |

### A. 版本解析、可信输入与资源提取

新增 `scripts/build-arm64.sh`、`scripts/lib/fetch.cjs`、`scripts/lib/inspect.py`、`tests/input.sh`。只写 `work/build/<版本>/<唯一运行目录>/`、指定共享缓存和通过验收后的 dist。

- [ ] 先写 `bash tests/input.sh`。用 2.40.2 缓存及微型损坏样本验证固定版本命中不联网、latest 解析、缓存冲突、摘要不符、清单缺项、重复路径和出界链接均能得到预期结果。
- [ ] 入口用 `set -euo pipefail`、固定脚本真实目录、校验参数个数。仅接受 latest 或合法精确 SemVer（含预发布），拒绝路径、选项、范围和任意 npm spec。将 TMPDIR、npm 缓存、下载和解压目录限制在本次工作目录。显式版本先读共享 package.json、artifacts.json、缓存，核版本与摘要。
- [ ] 缺省 latest 在线执行 `npm view @bytedance/doubao-cli@latest version --json --prefer-online`，验证得到唯一精确版本。若 registry 不可达且已验证本地版本和归档齐全，可显式打印“离线使用已缓存版本 v，未确认 latest”及实际版本。指定版本不允许悄悄替换。只有缺少匹配源码时才执行 `npm view "@bytedance/doubao-cli@$v" dist.integrity --json` 和 `npm pack "@bytedance/doubao-cli@$v" --json --ignore-scripts --pack-destination "$run"`。按 JSON 结果取文件名并核 SRI，再安全解出 package/，避免改共享 npm-package。
- [ ] 兼容模式用 `node ./upstream/run-as-x64.mjs ./scripts/lib/fetch.cjs`。传入绝对包路径、版本、私有临时目录和共享缓存路径，注意 argv[2] 是导入文件名。复用 `get.cjs` 已验证的函数调用，确认导出契约后再执行。新版本先审计安装代码变化，禁止执行完整 install。若缓存命中，复制单链接普通文件至私有快照，重算 SHA。若缺失，用 cachedArchive 拉取，校验后在 `upstream/linux-x64/` 以官方 basename 和唯一 .part 临时名加锁、同目录原子提交。遇同名不同散列保留旧件并明确报错。
- [ ] 只接受指定顶层目录的普通文件和目录，拒绝越界、链接和设备。验证原始 manifest 及每个成员的 size、SHA、文件类型、执行位，再核内部 ZIP 的 MD5、CRC、路径和软链接目标。对 ZIP 的合法链接按成员父目录解析，禁止穿越，扫描时无需实际落链接。用魔数递归清点 ELF、ET_REL、.a、WASM 和新增压缩层。输出 `input.json`、`inventory.tsv` 及干净的 `payload/`。复跑 tests/input.sh，2.40.2 应命中本文两张主表及四个 DLC。
- [ ] 若未来存在经验证的 linux-arm64 元数据，原生分支按真实平台提取，要求所有 ELF/归档成员均为 AArch64 且运行接口匹配，检查内置平台、浏览器和 DLC 选择。无厂商支持时输出缺件列表和非零码。新增版本的未知 ABI 不能仅凭改名通过。

### B. 生成独立运行时

新增 `scripts/lib/runtime.sh`、`scripts/runtime/debian.lock`、`scripts/runtime/qemu-10.0.13.patch`、`tests/runtime.sh`。输入为第 5 节的源码、补丁和锁，输出为私有暂存树 `runtime/{qemu-x86_64,sysroot}` 对应的文件或目录，以及 `runtime-inputs.json`。

- [ ] 先跑 `bash tests/runtime.sh`，覆盖 unpatched 返回 139 的已知基线、伪终端、服务自派生、非法访存应正常报错、缺库和库路径泄漏。基线仅在可复现的 11FK 使用。
- [ ] 钉住 QEMU 源码 SHA，逐段校验并应用第 5 节三处改动，按列出的选项构建。生成私有 sysroot，记录各包 URL、摘要和版权文件。复核 `readelf -Whl`、DT_NEEDED、loader --list、`/proc/<pid>/exe` 与子进程跟踪。重跑测试，要求所有支持路径没有调用系统 qemu 或宿主 amd64 库。
- [ ] 对从 x64 进程直接拉起的 helper，仅在真实路径、散列、ELF 类型及许可范围均匹配发行清单时分派给私有 QEMU，保持 argv[0]、cwd、文件描述符和环境。测试 MCP、file_utils_host、独立 crashpad_handler 及沙箱内的 Node、Python、rg、realpath、四个 DLC。宿主 shell 间接启动需按实际激活脚本提供专用入口，不能假定 B 补丁已覆盖。不得把 x64 sbox.so 预加载到 ARM64 shell，不得关闭隔离来换取测试通过。若无法维持沙箱语义，应阻止对应能力发布，记录未通过的验收项。

### C. 启动与更新隔离

新增 `scripts/package/launcher.sh`、`tests/update.sh`。以 `bin/doubao` 的真实路径定位相邻 runtime，路径全程加引号。

- [ ] 先写 `bash tests/update.sh`，覆盖显式 update、upgrade、带 --yes 和 --service-start、内部参数及等号形式、TTY 通知、伪造 npm 变量、普通 `-p update` 和带空格提示词。用假 npm 和进程跟踪验证无真实安装行为。
- [ ] 实现第 4.2 节。独立数据根和短临时路径须属于该 UID，禁止不安全链接。清理会注入来宾加载路径的环境，按绝对路径设置 `QEMU_LD_PREFIX="$root/runtime/sysroot"`。最后 `exec "$root/runtime/qemu-x86_64" "$root/runtime/guest/doubao" "$@"`。保留终端、退出码和信号。原生模式使用相同更新策略。
- [ ] 对启动前后的摘要、更新日志、npm 调用数和现存服务 PID 做断言。重复运行 tests/update.sh，要求更新被拒且状态码 2，普通请求按原参数透传，不依赖 Node 的更新器。

### D. 装配、离线 npm 与便携安装

新增 `scripts/lib/package.sh`、`scripts/package/npm-bootstrap.sh`、`scripts/package/install-arm64.sh`、`tests/package.sh`。从 A 的 payload 和 B 的 runtime 按清单装配，复用 C 的入口。

- [ ] 先写 `bash tests/package.sh`，覆盖压缩前后权限与链接、路径含空格、一次损坏载荷、并发首次启动、旧版本回滚、PATH 重复配置以及同名用户文件保护。
- [ ] 复制已验文件，应用更新组件排除表，生成 runtime-manifest 和 provenance。tar 固定排序、时间、属主和相对链接，gzip 用 -n，生成便携 .tar.gz 与 npm 内嵌归档。外层使用 `npm pack --ignore-scripts --json`，无 dependencies、安装钩子或下载。核对 npm tar 列表、bin 0755、包名和平台字段。
- [ ] npm 引导程序按真实安装路径读取内嵌归档并复核 SHA，首次启动在 `$HOME/.local/opt/doubao-cli-arm64/<版本>-<摘要>/` 的同级临时目录离线展开，核文件清单再原子改名。使用锁和完成标识，已解包时不重复解压。明确目标机本地工具需求（Bash、tar、gzip、sha256sum、readlink、flock）。选择全局 npm 安装形式时另需 npm 和 Node。
- [ ] `dist/install-arm64.sh` 从脚本相邻目录读取归档和 SHA256SUMS，验证后按同一协议安装。用相对软链接原子切换 `$HOME/.local/bin/doubao`，只替换本项目拥有的入口，保留上一版本。支持 `--prefix` 和 `--add-to-path`，后者向用户指定或适用的启动文件幂等写入带标记的 PATH 配置，默认打印当前 shell 可执行的 export 命令。无需 sudo，不改系统 binfmt、APT 或全局 Node。
- [ ] 重跑 tests/package.sh。两个渠道解开后逐项比较清单和摘要，禁止打入工作树路径、用户令牌、日志、临时文件和上游更新器。

### E. 验收和发布门

新增 `tests/e2e-arm64.sh`。在没有预注册 binfmt、没有 amd64 多架构库的 ARM64 测试环境，使用隔离 HOME、空 npm cache、无外网和普通 UID。对两个安装目标分别运行，不能复用首次安装留下的运行时。

- [ ] 执行 `bash scripts/build-arm64.sh 2.40.2` 两次，第二次断网并使用齐备的输入锁缓存。核对下载计数、真实版本和产物清单。再以在线 latest 和一个未缓存的精确版本验证分流。若新版本契约变化，预期给出具体差异且不污染旧 dist。
- [ ] 在独立 HOME 运行 `npm install -g --offline --ignore-scripts --no-audit --no-fund --prefix "$HOME/prefix" ./dist/doubao-cli-linux-arm64-compat-2.40.2.tgz`，验证 `"$HOME/prefix/bin/doubao" --version`。另一个 HOME 运行 `bash ./dist/install-arm64.sh --add-to-path`，在新登录 shell 验证 `command -v doubao`。原生版本相应更换文件名。
- [ ] 重跑第 5.3 节矩阵，至少三轮冷启动、热启动和带伪终端测试。检查 Ctrl-C、SIGTERM、长路径、现存服务冲突、网络不可用时的退出、显式更新与沙箱子进程。核对每个子进程的实际解释器和日志，禁止只看 --version。
- [ ] 获得测试账号及网络条件后另测实际登录、会话、模型请求、服务重启、剪贴板、MCP、浏览器和沙箱工具。记录测试版本、机器、命令、退出码与能力边界。未通过不得标为全功能。纯原生成品还须递归扫描所有本地载荷，确认零 x86 ELF、零 x86 目标文件且无翻译器。
- [ ] 验收后再将同一批归档、安装器、校验表、证明文件和 notices 原子发布到 dist。不将缓存、构建依赖或输出纳入源码提交。

**分工建议**　A 与 B 在约定输入输出后可以并行，C 独立编写入口和更新测试。D、E 由一名集成人负责，共用一份装配清单与发布门。保持一个 Bash 总入口，避免多个模块同时改写共享原件、同一棵暂存树或 dist。
