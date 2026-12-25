# 任务计划：批次 9 旧控制台输入命令与重复实现清理

## 目标
对照重构方案 v3 的完成标准，补齐 4321 控制台缺失的文本/按键输入（与 MCP 共用 `input_text`/`press_key`），删除插件侧已收敛的重复命令实现，并给出 v3 完成度评估；离线测试、构建与快照交付。

## 步骤与状态
- [x] 审计 v3 现状：结构与模板/构建脚本齐全；设置页七文件 + AltList；控制台缺 `!text/!key`；插件侧残留 `tan_cmd_safe/ps/ls/cat/sys` 与 `tan_listProcesses` 死实现；`Settings` 无本地化资源；`ODMCP.m` 791 行；3 个动态调试文件超过 800 行。
- [x] `ODConsoleInput.m`：新增 `ODConsoleRunInputCapability`（经 `ODRouter sharedRouter` 同步执行、`ODEntryConsole`、15s 超时）与 `tan_cmd_text`（`!text`/`!type`，保留文本原空格，不自动回车）、`tan_cmd_key`（`!key`，裁剪首尾空白）。
- [x] `ODConsoleInternal.h` 声明；`TANDebugConsole.m` 分派与帮助两行；`ODConsoleCapabilities.m` 三条 `OD_LEGACY`（`!text`/`!type`/`!key`）。
- [x] 删除 `ODConsoleInspect.m` 的 `tan_cmd_safe/ps/ls/cat/sys` 与 `ODConsoleRuntime.m` 的 `tan_listProcesses`（含头文件声明），进程列表唯一实现留在 odebugd `allProcs`，`!ps` 经 `ODPluginForwardCanonicalCommand` 转发 4322。
- [x] `tools/odebug_mobile.py`：新增 `text`/`key` 子命令（中文帮助；`text` 拒绝 `\r`/`\n`/NUL；`key` 拒绝空白；`✅` 开头返回 0）。
- [x] 测试：新增 `tests/test_batch9_contract.py`（8 项）；`tests/test_odebug_mobile.py` 增 2 项；更新 `tests/test_debug_console_process_listing.py`（改为校验 daemon `allProcs` 与转发）与 `tests/test_odebug_evidence.py`（子命令清单与 text/key 帮助）。
- [x] 全量 `./test.sh`：Python 350 项 OK、27 个主机 shell 脚本全部通过。
- [x] `SKIP_TESTS=1 ./build.sh`：成功；核对 deb 大小/SHA-256、包内符号/字面量/权限、确认重复符号已消失。
- [x] 文档：README 命令表与 5.6 客户端表、tools/README、台账旧控制台行与批次9说明、04-progress 顶部批次9段、planning 三文件。
- [x] 快照 `OpenDebug-9-src.tar.gz`、`OpenDebug-9-src-sha256.txt` 与 snapshots/README 索引；中文交付（含 v3 完成度评估）。

## 约束
不连手机、不安装/重载、不动 FLEX、默认令牌保持 `opendebug`、不提交/推送。
