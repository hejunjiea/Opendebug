# 批次 9 进度

- [x] v3 完成度审计（结构、核心、设置页、控制台重复命令、本地化、行数）
- [x] `ODConsoleInput.m`：`tan_cmd_text`（`!text`/`!type`）与 `tan_cmd_key`（`!key`），经 `ODRouter` 调 `input_text`/`press_key`
- [x] 头文件声明、`TANDebugConsole.m` 分派与帮助、`ODConsoleCapabilities.m` 三条 `OD_LEGACY`
- [x] 删除插件侧 `tan_cmd_safe/ps/ls/cat/sys`、`tan_listProcesses`
- [x] `tools/odebug_mobile.py` 新增 `text`/`key` 子命令与中文帮助
- [x] 测试：`tests/test_batch9_contract.py` 8 项；`tests/test_odebug_mobile.py` +2；更新两处既有测试
- [x] 全量 `./test.sh`：Python 350 项 OK + 27 个主机脚本通过
- [x] `SKIP_TESTS=1 ./build.sh`：deb 22123984 字节 SHA-256 12f20443…64b4d6；旧 Root.plist 已从包内移除
- [x] 文档：README、tools/README、台账批次9说明、04-progress 顶部批次9段
- [x] 快照 `OpenDebug-9-src.tar.gz` 与 README 索引（哈希见 snapshots/README.md）
- 约束：未连手机、未安装/重载、未动 FLEX、默认令牌 opendebug、未提交推送
