# 测试索引

测试分为三类，文件名与被测功能对应：

- `test_debug_console_*.py`、`test_hid_manager.py`、`test_odebug_mobile.py`：4321 控制台、HID 与主机客户端
- `test_odebugd_*.py`、`test_three_library_verify.py`、`test_component_verify.py`、`test_replication_plan.py`：4322 daemon、上传/安装/校验流程
- `test_re_*.py`、`test_hook_*.py`、`test_window_state_*.py`、`test_settings_*.py`、`test_f03_scenario.py`：动态取证、hook、窗口/设置证据与复刻工具
- `test_*_rescue.sh`、`test_safe_marker.sh`、`test_vc_dump_bounds.sh`、`test_window_state_evidence.sh` 等：主机编译与 shell 行为测试

运行 Python 测试：

```sh
python3 -m unittest discover -s tests -p 'test_*.py'
```

运行 shell 测试：

```sh
for t in tests/test_*.sh; do bash "$t" || exit 1; done
```

测试只依赖仓库内容与主机工具链；涉及 `iPhone16,2` 的验证步骤写在根 README，不会由单元测试自动连接手机。核心源码位于 `src/`，测试中的路径已同步到该目录。
