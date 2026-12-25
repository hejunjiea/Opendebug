# 批次 10 发现与决定

- 旧 `EvidenceRecorder.__init__` 对已存在目录直接 `mkdir(exist_ok=True)` 并清空/截断 `logs/*.log`、`commands.jsonl`，若用户误指向旧证据或任意非空目录会破坏已有记录；决定只接受新目录或空目录，非空即拒绝且在任何写入前抛出。
- 旧实现封存后 `_closed=True` 但只有 `finalize` 检查，`record_exchange`、`save_screenshot`、`add_check`、`set_identity` 仍可在事后追加，证据与 `results.json` 可能不一致；决定所有修改入口统一 `_require_open()`。
- 旧 `manifest.json` 只列文件名与条数，无法发现事后改动日志/截图/结果；决定封存时生成 `integrity/checksums.json`（逐文件 bytes+sha256）并把它自身的 SHA-256 与条目数写进 `manifest.json`，校验时双向比对清单与 manifest。
- 旧 `export_zip` 直接 `ZipFile(target, "w")` 且不校验源目录，被篡改的证据会被静默打包、写入中断还会留下半个新包；决定导出前校验目录、写同目录临时文件、`verify_evidence_zip` 自检通过后再 `os.replace`，任何失败清理临时并保持旧包不变。
- 校验拒绝符号链接、绝对路径/`..`、缺失或重复登记、未登记的受管文件、大小或哈希变化；清单算法/路径/schema 字段不符直接报错。该校验用于发现封存后改动，不是数字签名，也不替代对截图内容与脱敏范围的检查。
- 旧 `odebug_mobile.py` 在 `finally` 调用 `_finalize_evidence` 但丢弃失败，命令成功（0）时证据打包失败仍然返回 0；决定 `_finalize_evidence` 失败时返回 1 并在 `main` 用返回结果覆盖退出码。
- 保持主机端仅标准库；证据目录/压缩包文件结构兼容批次8，只新增 `integrity/checksums.json` 与 `manifest.json` 的 `groups.integrity`，原有 `identity/results/logs/screenshots` 分组不变。
- 台账中电脑工具与旧控制台行由 `进行中` 改为 `已实现待验证`，并同步更新 batch8/batch9 合同测试对状态的断言。
- 原生插件/daemon/settings 源码本批无改动，deb 沿用批次9的 `12f2044394ecbd63181a68a6128c577e17d11b518bedfdc29ffa797ead64b4d6`。
- 未做：真机 doctor/输入/证据包验收；多语言资源；日志导出/清理界面；FLEX（可选扩展）；`ODMCP.m` 与三个 >800 行动态调试文件继续拆分。
