# 项目环境与工作树约定

- 当前宿主机已经是**原生 Linux ARM64 (`aarch64`)** 环境，产出的二进制可直接在本地运行验收。
- **禁止**直接运行 `npm install @bytedance/doubao-cli`（会触发架构拦截报错）。
- Orca 设置脚本已在 `./upstream/npm-package` 准备好官方最新解包源码（跨工作树共享缓存）：
  - 如需触发官方脚本下载 `linux-x64` 原始二进制，请用 `node ./upstream/run-as-x64.mjs <脚本路径>` 伪装 `x64` 拉取，并将原始 `x64` 载荷缓存至 `./upstream/linux-x64/` 供所有工作树复用。
  - 所有拆包、改写操作请在当前工作树独立的 `./work/` 下进行，最终 ARM64 可执行产物输出至 `./dist/`。
