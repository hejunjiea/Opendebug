# 任务计划：批次 10 证据导出可靠性加固

## 目标
在不改变现有 `odebug_mobile.py` 命令与输出兼容性的前提下，让离线证据包可防复用、可校验、可原子发布，并把证据写入失败如实反映到命令退出码；全量离线测试、文档、快照与提交推送。

## 步骤与状态
- [x] 审计 `tools/odebug_evidence.py` 与 `odebug_mobile.py`：现有实现直接写非空目录、封存后仍可追加、无内容哈希清单、`export_zip` 直接覆盖目标、`finalize` OSError 被 `main` 吞掉而返回命令自身的 0。
- [x] 目录防复用：只接受新目录或空目录；普通文件/非空目录直接报错且不写任何文件；封存后 `_require_open` 拒绝追加与重复封存。
- [x] 内容封存：`finalize()` 原子写 `integrity/checksums.json`（`results/`、`logs/`、`screenshots/` 全部文件的 bytes + SHA-256），`manifest.json` 的 `groups.integrity` 登记清单自身哈希与条目数；`token_included` 恒为 false。
- [x] 校验器：`verify_evidence_directory`、`verify_evidence_zip`、`verify_evidence` 与 CLI `verify <目录或 ZIP>`；检测内容/大小变化、缺失、未登记文件、符号链接、越界路径、清单/manifest 篡改。
- [x] ZIP：先校验源目录，写临时包并自检全部受管条目与元数据，通过后 `os.replace` 原子替换；失败清理临时并保留旧包。
- [x] `odebug_mobile.py`：`_finalize_evidence` 返回非零并传播到 `main` 退出码。
- [x] 测试：新增 `tests/test_evidence_integrity.py`（9 项）与 `tests/test_batch10_contract.py`（7 项）；更新 batch8/9 合同测试的台账状态断言。
- [x] 全量 `./test.sh`：Python 368 项 OK，27 个主机 shell 脚本通过，exit 0。
- [x] 文档：`README.md` 5.6、`tools/README.md`、`docs/merge/01-tool-ledger.md` 批次10说明与状态、`docs/merge/04-progress.md` 顶部批次10段、本计划与发现/进度。
- [x] 生成快照 `OpenDebug-10-src.tar.gz`（1770 项，36704900 字节，SHA-256 `ae2a1784…48e6`）、`OpenDebug-10-src-sha256.txt`（99 个 `src/` 文件全 OK）并更新 `docs/merge/snapshots/README.md`。
- [x] 提交本批变更并推送 `origin/main`：`1e5faf3dc61bbaa8bb3b1af777ddf8e1639799df`（feat: seal and verify exported evidence），远端 `refs/heads/main` 已核对一致。

## 约束
不连手机、不安装/重载、不动 FLEX、默认令牌保持 `opendebug`；本批原生源码不变，沿用批次9 deb。
