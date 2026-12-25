# 工具索引

`tools/` 保持扁平结构，现有测试和文档直接按文件名引用；按用途查找时参考下表。

## 主机操作与通信

- `odebug_mobile.py`：统一的 4321/4322 主机客户端（中文帮助、`doctor` 只读连接检查、open、screen、hid-status、shot/get、HID 手势与 `text`/`key` 文本按键输入、smoke、前后截图校验、`--evidence-dir/--evidence-zip` 分组证据导出）
- `odebug_evidence.py`：主机客户端的分组证据记录、封存校验与原子 zip 打包（仅标准库；新目录/空目录防复用；自动脱敏 AUTH 与令牌；`integrity/checksums.json` 登记受管文件 SHA-256；`python3 tools/odebug_evidence.py verify <目录或 zip>` 可事后校验内容、缺失与未登记文件）
- `odebug_wire_client.py`：最小的 `AUTH ...` 文本协议客户端，供其他脚本复用
- `usb_rescue_status.py`：USB 救援状态查询
- `safemode_frida.py`：安全模式下的 Frida 辅助工具

## 构建与打包

- `finalize_deb_control.py`：重排 Debian control 字段顺序、校验 Changelog 长度并重打 deb
- `ios_package_preflight.py`：iOS deb 包结构与权限预检

## IDA / 反向工程

- `odebug_ida.py`、`odebug_ida_diff.py`、`odebug_ida_name_audit.py`
- `ida_export_pseudocode.py`、`ida_odebug_import.py`、`ida_re_export.py`、`ida_mcp_http.py`
- `odbg_recon_index.py`、`odebug_source_scan.py`、`odebug_source_callgraph.py`
- `odebug_component_verify.py`、`odebug_three_library_verify.py`

## 动态取证与复刻

- `odebug_trace_probe.py`、`odebug_ctrace_probe.py`
- `odebug_evidence_lint.py`、`odebug_evidence_patch.py`
- `odebug_re_compare.py`、`odebug_re_coverage.py`、`odebug_re_image_diff.py`、`odebug_re_run.py`、`odebug_re_settings_audit.py`
- `odebug_replica_guard.py`、`odebug_replication_plan.py`、`odebug_skeleton.py`
- `odebug_settings_image_identity.py`、`odebug_settings_roundtrip_validate.py`
- `odebug_springboard_image_capture.py`、`odebug_springboard_image_identity.py`
- `odebug_window_state_capture.py`

`scenarios/` 存放 `odebug_re_run.py` 使用的命令场景模板。完整用法见根目录 `README.md`，对应测试在 `tests/`。
