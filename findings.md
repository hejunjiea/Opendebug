# 批次 9 发现与决定

- 重构方案 v3 对照：1a–1e 骨架/拆分/核心去重/1d MCP 试点/设置页换新已落地；批次 2–8 补齐 46 项工具、OCR、日志/安装/进程执行、上传下载、统一偏好、电脑端证据与 doctor。计划“核心只有 5 个文件”的目标只部分达成（`src/shared` 已有 8 组 .h/.m），`ODMCP.m` 791 行虽在 800 行红线内，仍远大于“协议入口 ≤200 行”的设想。
- 4321 控制台此前只有触摸手势，没有文本与按键输入；MCP 已有 `input_text`/`type_text`/`press_key`（`ODInputCapabilities.m`）。决定控制台只做解析与中文打印，经 `ODRouter` 以 `ODEntryConsole` 调用同名能力，与 MCP 共用 `ODCapabilities` 的同一处理函数，不直接调用 `ODHIDManager`，不产生第二套注入实现。
- `ODPermissionPolicy allowsRisk:entry:` 对 `ODEntryConsole` 直接放行（按令牌信任），因此控制台输入不受三档开关影响，与旧控制台触摸手势一致。
- `!text` 保留 `!text ` 前缀后的原文（含首尾空格）；`!type` 为别名；`!text` 无参数或纯空文本给用法提示。`!key` 对参数裁剪首尾空白后转 `press_key`。控制台协议按行发送，因此文本不能含换行；电脑端 `text` 在联网前拒绝 `\r`/`\n`/NUL。
- 插件侧 `tan_cmd_safe/ps/ls/cat/sys` 与 `tan_listProcesses` 已无任何调用方（`ODPluginForwardCanonicalCommand` 先转发到 4322），本批整段删除；`tests/test_debug_console_process_listing.py` 改为校验 daemon `ODDaemonCore.m` 的 `allProcs`（只读、KERN_PROC_ALL、过滤、400 条上限）以及转发链。
- 原生源码改动仅插件 dylib（新增 2 个导出函数、删除 6 个旧导出）；daemon/settings/worker/logreader 二进制大小与批次8一致。deb 仅因此变化。
- 未做：真机输入验收；多语言资源；日志导出/清理界面；FLEX（可选扩展）；把 `ODMCP.m` 与三个 >800 行动态调试文件继续拆分。
