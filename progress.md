# 批次 12 进度：运行日志导出与受管清理

- [x] 审计旧 Settings、daemon `!tailLog` 与共享模块边界；确定仅三个固定 daemon 日志，上一批批次 11 多语言不回归。
- [x] 新增 `ODLogExport`：512 KiB 尾读、UTF-8 回退、报告头、只读尾部兼容、非普通文件拒绝与清理整单预检、截断与 fsync。
- [x] daemon 接入 `!log export`／`!log clear`；保留旧查看行为；新增 `tests/test_log_export.m/.sh`，定向通过。
- [x] 新增 loopback `ODSettingsLogClient`、回环原生测试（分片认证/拒绝/错误/超时/超限），定向通过。
- [x] 新增 `ODSettingsLogsController`、Root 入口、三语 19 项（各243项）；后台读取、导出已加载文本、确认清理与防重入；本地化与状态测试通过。
- [x] 新增 `tests/test_batch12_contract.py` 7 项；全量 Python 386 项、30 个主机 shell 脚本通过。
- [x] `SKIP_TESTS=1 ./build.sh` exit 0；最终候选 deb 22,151,164 字节，SHA-256 `be2499572fb10e6081a0debcf13ac364651b9162b6733d27d53b6974d57935aa`。
- [x] 解包核验三个二进制均为 arm64 + arm64e、daemon 日志共享符号、Settings 新类、三语 243 项逐键一致，以及包内无 `Root.plist`／`.DS_Store`／AppleDouble。
- [x] 文档、干净源码快照与 101 个 `src/` 文件的 SHA-256 清单。
- [x] 本地提交并推送 `origin/main`，核对远端与工作区。
- 未做／保留：真机 daemon 权限、实际日志内容、清理持久效果、分享面板、外观与语言切换；未连手机、未安装或重载、未改 FLEX、默认令牌不变；超大调试文件与 `ODMCP.m` 拆分仍属后续。
