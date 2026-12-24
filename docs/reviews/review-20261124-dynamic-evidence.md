# OpenDebug 动态采证稳定性审查（2026-11-24）

## 范围

检查当前未提交改动中的动态采证执行器、F03 trace 场景、证据 lint/patch 及关联自动化测试。未安装软件、未操作设备。本记录与修复只涉及 OpenDebug 自有的 `tools/`、`tests/`、`docs/` 文件。

## 发现与修复

- `tools/odebug_re_run.py` 原先只验证 evidence begin/end、路径及文件读取；设备对任一场景命令返回 `❌` 时，执行器仍会继续到 evidence end，并可能产出看似成功的采证结果。现已在记录回复后识别拒绝标记并中止场景，避免将失败的 hook/trace 注册当作有效采证。
- `tests/test_re_run.py` 增加回归：模拟 trace 注册被设备拒绝，确认执行器返回失败并在调用 evidence end 前停止。

## 验证

- 目标测试：`python3 -m unittest tests.test_re_run tests.test_f03_scenario tests.test_evidence_lint tests.test_evidence_patch tests.test_re_coverage tests.test_source_scan tests.test_source_callgraph tests.test_hook_abi_templates -v`：16 项通过。
- `git diff --check -- tools/odebug_re_run.py tests/test_re_run.py`：通过。
- F03 场景测试确认仅登记三个指定 selector 且 TTL 为 20 秒；coverage 测试确认 hook 注册本身不算观察证据。

## Package build 状态

- 首次检查时发现 `THEOS=/opt/theos make package THEOS_PACKAGE_SCHEME=roothide FINALPACKAGE=0 DEBUG=1 -j10` 进程链仍在运行，已运行约 3 小时 53 分。
- 后续检查时该进程链已退出。当前没有遗留进程可查，也没有可读取的退出码或完整构建日志，因此无法证明该次构建成功或失败。
- 已有 `packages/com.tanyou.odebug_1.0.181-4+debug_iphoneos-arm64e.deb`，时间为 2026-11-24 02:30:54，大小 294190 字节；`dpkg-deb --info` 可正常读取，包版本为 `1.0.181-4+debug`。这只能确认现有 deb 结构可读，不能确认刚才的 build 以成功状态结束。
- 未执行安装。

## 其他审查结论

工作树另含多个与动态采证无关的 rescue、hook、打包和文档改动；本次未修改这些文件，也未据此判断整个工作树可发布。
