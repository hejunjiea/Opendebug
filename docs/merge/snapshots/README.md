# 源码快照索引

每个批次结束后在这里留一份工作区快照（排除 `.git`、`.theos`、`packages`、`.DS_Store`、`*.deb`、`docs/merge/baseline` 与 `docs/merge/snapshots`）。基线原件在 `docs/merge/baseline/`，不覆盖。

| 批次 | 文件 | 内容 | SHA-256 |
|---|---|---|---|
| 10 | `OpenDebug-10-src.tar.gz` | 批次 10 证据导出可靠性加固（`tools/odebug_evidence.py` 目录防复用、封存后拒绝修改、`integrity/checksums.json` 逐文件 bytes+SHA-256、ZIP 自检与原子发布、`verify` 目录/ZIP 校验；`tools/odebug_mobile.py` 证据失败返回非零；`tests/test_evidence_integrity.py` 9 项、`tests/test_batch10_contract.py` 7 项、README 5.6 与台账批次 10 说明；1770 项，约 35 MB）；逐文件源码哈希见 `OpenDebug-10-src-sha256.txt`（`src/` 99 个文件未变，本批仅主机工具、测试与文档） | `ae2a17848cae9c9fb063ff07e75bcf247e8eebe816e412dfcca18c8016d948e6` |
| 9 | `OpenDebug-9-src.tar.gz` | 批次 9 旧控制台输入命令与重复实现清理（4321 新增 `!text`/`!type`/`!key` 经 `ODRouter` 调用 `input_text`/`press_key`，删除插件侧 `tan_cmd_safe/ps/ls/cat/sys` 与 `tan_listProcesses`，电脑端 `odebug_mobile.py` 新增 `text`/`key` 子命令；1767 项，约 35 MB）；逐文件源码哈希见 `OpenDebug-9-src-sha256.txt`（99 个文件） | `071441a98a60328bdda5f410c1df9238f087ac3e7acad5deda6fc3875bec4e4b` |
| 8 | `OpenDebug-8-src.tar.gz` | 批次 8 电脑端中文帮助、只读 `doctor` 连接检查与分组证据导出（`tools/odebug_evidence.py` 标准库证据记录/脱敏/zip 打包、`tools/odebug_mobile.py` 中文帮助与 `--evidence-dir/--evidence-zip` 接线、`tests/test_odebug_evidence.py` 13 项、`tests/test_batch8_contract.py` 9 项、README 5.6 与台账批次 8 说明）；1766 项，36.7 MB，`src/` 99 文件未变（本批仅主机工具与文档） | `db50df2c423213bce6274c448aaf4e4b980fae23d9a35e41b4c26523560603f1` |
| 7 | `OpenDebug-7-src.tar.gz` | 批次 7 统一偏好与 MCP 服务配置（`ODPreferences` 开关/端口解析与边界、`ODDaemonMCP.m` 启动读取 `mcpEnabled/mcpPort`、4321 插件默认令牌下拒绝 WLAN、设置页「MCP 服务」页与端口输入格、帮助与合同测试、台账/进度）完成时的工作区源码/文档/测试/模型（1763 项，36.7 MB）；逐文件源码哈希见 `OpenDebug-7-src-sha256.txt`（`src/` 99 个文件） | `aa944bf9fd1441dd1e7fcd618deab4c297cfe9e7b561d76814c7b42e85fbd40f` |
| 6 | `OpenDebug-6-src.tar.gz` | 批次 6 MCP 大文件上传/下载流式端点（`ODMCPTransfer.h/.m` 64 KiB 分块边收边写、500 MiB 上限、越狱根解析与响应头清洗、`ODMCP.m` 接线与优雅关闭、真实 TCP 回环宿主测试与合同测试、台账/进度）完成时的工作区源码/文档/测试/模型（1756 项，36.7 MB）；逐文件源码哈希见 `OpenDebug-6-src-sha256.txt`（`src/` 97 个文件） | `f0a149cb272a217b77533217f8217c7e16d510a96db992fbcbe70a04c9ecdd1e` |
| 5 | `OpenDebug-5-src.tar.gz` | 批次 5 系统命令、文件、安装卸载与日志（`ODDaemonProcessRunner/FileService/InstallService/LogService/ODDaemonSystemCapabilities`、独立 `odebug-logreader`、MCP `structuredContent` 门控、签名产物打包修复、四组宿主测试与合同测试、账本/许可）完成时的工作区源码/文档/测试/模型（1751 项，36.6 MB）；逐文件源码哈希见 `OpenDebug-5-src-sha256.txt`（`src/` 95 个文件） | `8a0eddfd5ba25d7ac2f0faa5a9a3f632ffea32c0b2d1858e77c360a81ffa1d5d` |
| 4 | `OpenDebug-4-src.tar.gz` | 批次 4 OCR 屏幕识字与屏幕描述（独立 `odebug-ocr-worker` + Vision/PaddleOCR 双引擎、`ODOCRService/ODOCRWorkerClient/ODOCRCapabilities`、屏幕捕获扩展、第三方模型与许可、测试/账本）完成时的工作区源码/文档/测试/模型（1797 项，37 MB）；逐文件源码哈希见 `OpenDebug-4-src-sha256.txt`（`src/` 86 个文件） | `f8faec799d4e5f80070a5aad55cbc583156e261ec6d892d01590fe9b090eb21d` |
| 3 | `OpenDebug-3-src.tar.gz` | 批次 3 AX 元素定位与等待（运行时适配/会话/五工具/测试/账本）完成时的工作区源码/文档/测试（1516 项）；逐文件源码哈希见 `OpenDebug-3-src-sha256.txt` | `d9735ced640a2e6571295ad2cb7e595f7e901e9ce7bc3341f9e720c78957ece5` |
| 2 | `OpenDebug-2-src.tar.gz` | 批次 2 基础操作（30 项 HID 按键/手势/文本/剪贴板/App/系统控制）完成时的工作区源码/文档/测试（1501 项）；逐文件源码哈希见 `OpenDebug-2-src-sha256.txt` | `e2346d8a360c2332372251cdecd5fd40f0a97e0be0a5a23afed64aaf417f9f71` |
| 1e | `OpenDebug-1e-src.tar.gz` | 1e 设置页换新、三态能力列表、三开关与帮助/令牌子页完成时的工作区源码/文档/测试（1491 项）；逐文件源码哈希见 `OpenDebug-1e-src-sha256.txt` | `6b728d934ff305342d5698b9f232463e98d6fb6b47fe4f148b264b222f4f159f` |
| 1d | `OpenDebug-1d-src.tar.gz` | 1d MCP 8090 薄适配、daemon/plugin 内部通道接线与离线 mock 测试完成时的工作区源码/文档/测试（1476 项）；逐文件源码哈希见 `OpenDebug-1d-src-sha256.txt` | `1d0aa436fb7655a1e1deffe67fd7b02b0b9d223ff621c9f42aad0371aadfd5ce` |
| 1c | `OpenDebug-1c-src.tar.gz` | 1c 统一底座、内部通道、状态快照与重复命令转发完成时的工作区源码/文档/测试（1468 项）；逐文件源码哈希见 `OpenDebug-1c-src-sha256.txt` | `07654f294927729f19866871d17ab16f5b1c5997a81e6abf3a35620e22c1839b` |
| 1b | `OpenDebug-1b-src.tar.gz` | 1b 拆分与控制台/管家能力登记完成时的工作区源码/文档/测试（1450 项）；逐文件源码哈希见 `OpenDebug-1b-src-sha256.txt` | `5fc036a2806a3f729627ab37639b193629db4a5efcdc122cb8178af089a4ceb2` |
| 1a | `OpenDebug-1a-src.tar.gz` | 1a 骨架完成时的工作区源码/文档/测试（1426 项，6.8 MB）；逐文件源码哈希见 `OpenDebug-1a-src-sha256.txt` | `ac27dfea7176d3533ae9736e4d6a80dc9a46c78f439e4c102e7d5d370d1a9ea4` |

回退方法：在空目录执行 `tar xzf OpenDebug-1a-src.tar.gz -C <空目录>`，按 `OpenDebug-1a-src-sha256.txt` 校验 `src/`。更早的基线在 `docs/merge/baseline/OpenDebug-d3059ea-src.tar.gz`。
