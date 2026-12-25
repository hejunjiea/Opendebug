# 批次 10 进度

- [x] 审计 `tools/odebug_evidence.py` 与 `tools/odebug_mobile.py` 的复用、封存、打包与退出码缺口
- [x] 目录防复用（新目录或空目录；非空/文件拒绝且不写）
- [x] 封存后拒绝追加、修改身份、写截图与重复封存
- [x] `integrity/checksums.json` 逐文件 bytes+SHA-256，manifest 登记清单哈希与条目数
- [x] `verify_evidence_directory` / `verify_evidence_zip` / `verify_evidence` 与 CLI `verify`
- [x] ZIP 源校验、自检、临时文件、`os.replace` 原子发布与失败清理
- [x] `odebug_mobile.py` 证据写入失败返回非零
- [x] `tests/test_evidence_integrity.py` 9 项 + `tests/test_batch10_contract.py` 7 项；定向 54 项通过
- [x] 全量 `./test.sh` exit 0：Python 368 项通过，27 个主机 shell 脚本全部通过
- [x] 文档：README 5.6、tools/README、台账批次10说明与状态、04-progress 顶部批次10段、planning 三文件
- [x] 快照 `OpenDebug-10-src.tar.gz`（1770 项，36704900 字节，SHA-256 `ae2a17848cae9c9fb063ff07e75bcf247e8eebe816e412dfcca18c8016d948e6`）、`OpenDebug-10-src-sha256.txt`（99 个 `src/` 文件全 OK）与 snapshots/README 索引
- [x] 提交并推送 origin/main：`1e5faf3dc61bbaa8bb3b1af777ddf8e1639799df`，远端已同步
- 约束：未连手机、未安装/重载、未动 FLEX、默认令牌 opendebug；原生源码未变，deb 沿用批次9 `12f20443…64b4d6`
