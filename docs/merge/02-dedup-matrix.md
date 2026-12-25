# 去重矩阵：一个能力只有一个实现

> 日期：2026-12-25。第 0 批产物。硬约束：**凡 OpenDebug 已有的等价功能，迁移时一律复用 OpenDebug 实现并删除 ios-mcp 侧的第二份逻辑；只做协议/参数适配，不做双实现并存。**

## 1. 去重规则

1. **一个能力一个 owner 函数**。MCP、4321 控制台、4322 控制台、电脑客户端、设置页都只是入口；除参数校验与格式转换外，入口内不放第二份业务逻辑。
2. **ios-mcp 源码只作为来源与回退，不整文件复制进 OpenDebug**。需要的行为改写进 OpenDebug 既有模块；OpenDebug 已有等价实现的，ios-mcp 对应类不迁入。
3. **唯一入口归属**：插件负责进程内/界面执行；`odebugd` 负责系统级操作；统一调度与幂等账本放 `odebugd`（SpringBoard 重启不丢账本，正好支撑“结果未知、不重放”）；MCP 8090 作为薄适配器，不承载业务。
4. **迁移期单操控者**：旧 ios-mcp 服务（SpringBoard 插件，8090）与新入口不允许同时在线操控；检测到另一操控者在线时，新入口直接拒绝并报明原因。
5. 旧控制台命令名保持可用；重复命令收敛为一个实现后，其余名字作为别名转发。

## 2. 跨项目去重结果（46 个 ios-mcp 工具）

- **18 项直接复用 OpenDebug 现有实现**（唯一实现留在 OpenDebug，ios-mcp 对应代码不迁入）：
  `tap_screen`、`swipe_screen`、`long_press`、`drag_and_drop`、`get_screen_info`、`screenshot`、`launch_app`、`list_apps`、`list_running_apps`、`get_frontmost_app`、`open_url`、`get_device_info`、`run_command`、`install_app`、`get_app_info`、`list_dir`、`read_file`、`write_file`
- **28 项为 OpenDebug 目前没有的能力，需要迁入但必须落到唯一新模块**：
  硬件按键 6 项（`press_volume_up/down`、`press_power`、`press_home`、`wake_and_home`、`toggle_mute`）、`double_tap`、文字输入 3 项（`input_text`、`type_text`、`press_key`）、剪贴板 2 项、`kill_app`、AX 5 项（`get_ui_elements`、`get_element_at_point`、`tap_element`、`wait_for_element`、`wait_for_disappear`）、OCR 2 项（`ocr_screen`、`describe_screen`）、亮度音量 4 项、`uninstall_app`、日志/崩溃 3 项（`get_syslog`、`get_crash_logs`、`read_crash_log`）

逐项映射与验收口径见 `docs/merge/01-tool-ledger.md`。

### 明确“不迁入”的 ios-mcp 文件（避免第二套实现）

| ios-mcp 文件 | 重复的能力 | 处理 |
|---|---|---|
| `src/input/HIDManager.m` | 触控注入 | 不整文件迁入；双击、硬件按键逻辑改写进 OpenDebug `ODHIDManager`，保持唯一触控实现 |
| `src/screen/ScreenManager.m` | 截图、屏幕状态 | 不迁入；复用 `ODScreenManager`，只补截图取回通道 |
| `src/apps/AppManager.m` | 打开/枚举/前台/信息/安装卸载 | 打开、枚举、前台、App 信息复用插件现有 `!open/!apps/!front/!bundle`；安装卸载只把所需逻辑改写进 `odebugd` 安装通道；签名校验绕过部分不迁入 |
| `src/filesystem/FileSystemManager.m` | 列目录/读/写 | 不迁入；复用 `odebugd` 的 `!ls/!cat/!get/!putb/!pute`，统一成一条文件通道后删除重复读写 |

### 需要迁入且只能有一份的新模块

| 能力 | 唯一实现归属（进程） | 说明 |
|---|---|---|
| 硬件按键 6 项、`double_tap` | 插件 `ODHIDManager` | 与现有 tap/swipe/long/drag 同一实现、同一把输入锁 |
| `input_text` / `type_text` / `press_key` | 插件文字输入模块（新的唯一输入实现） | `input_text` 与 `type_text` 在 ios-mcp 本就是同一能力双入口，迁入后合并为一个内部函数 |
| 剪贴板 2 项 | 插件剪贴板模块 | OpenDebug 无现有实现 |
| `kill_app` | 插件（SpringBoard 应用控制） | 与 `launch_app` 同一 App 控制模块 |
| AX 5 项 | 插件 AX 模块（迁入 ios-mcp `accessibility/` 全套，含按需激活与空闲恢复） | batch 3；`tap_element` 复用 `ODHIDManager` 点击，不新建触控路径 |
| OCR 2 项 | 独立 `ocr worker` 进程 + 插件内薄调用层 | batch 4；引擎/模型来自 ios-mcp，不在 SpringBoard 内推理 |
| 亮度/音量 4 项 | `odebugd`（系统级设置） | 不依赖 SpringBoard 存活 |
| `uninstall_app` | `odebugd` 安装/卸载通道 | 与 `install_app` 同一通道 |
| 系统日志、崩溃日志 3 项 | `odebugd` + 迁入的 `mcp-logreader` 辅助件 | `!log` 是 daemon 自身日志，不算系统日志，保留原义 |
| `get_app_info` 缺的字段 | 复用插件 `!bundle`，缺的容器路径/entitlements 由同一模块补齐 | 不新建第二个 App 信息实现 |
| 安装包（IPA）扩展 | `odebugd` 安装通道 | `!dpkg` 仍走同一通道；绕过签名校验的实现不迁入 |

## 3. OpenDebug 内部已有的重复命令（合并时一并收敛）

这些是 OpenDebug 现有两套入口里已经重复的实现，迁移时不能把重复继续带进新架构：

| 重复能力 | 现有位置 | 收敛决策 |
|---|---|---|
| 进程列表 `!ps` | 插件 `TANDebugConsole.m:1005` 与 `odebugd.m:345`（`allProcs`） | `odebugd` 为唯一实现；插件侧同名命令转发 |
| 列目录 `!ls` | 插件 `:1651` 与 `odebugd.m:369`（`listDir`） | `odebugd` 唯一实现；插件侧转发 |
| 读文件 `!cat` / `!get` | 插件 `:1668`、`odebugd.m:283`（尾部读）/`:2707`（base64 读） | 收敛为 `odebugd` 一条文件读通道（文本视图 + 二进制流），其余为别名 |
| 系统信息 `!sys` | 插件 `:1693` 与 `odebugd.m:2891`（`systemInfo`） | `odebugd` 唯一实现，返回统一字段；插件进程自报字段作为补充字段 |
| plist 读写 `!plist` | 插件帮助 `TANDebugConsole.m:725-726` 与 `odebugd` 分发 | 文件型 plist 由 `odebugd` 唯一实现 |
| 安全模式/重启 `!safe` | 插件 `:783-787` 与 `odebugd.m:566`（`cmdSafe`） | `odebugd` 唯一实现；插件命令转发，避免两套标记/重启逻辑 |
| Darwin 通知 `!notify` | 插件 `:1322` 与 `odebugd` | `odebugd` 唯一发送实现 |
| 内存补丁 `!mem` 与 `!re mem` | 插件 `!mem` 与 `TANReverseEvidence.m` 的 `!re mem` | 保留一套可逆内存补丁引擎（撤销账本只有一份），另一名称为别名 |
| Hook `!hook` 与 `!re hook/intercept` | 插件 `!hook`、`TANHookConsole.m`、`TANReverseEvidence.m` | 保留一套 Hook 注册与清理表（`TANHookConsole`），两个名字指向同一实现 |
| 视图树回传 | 插件 `!vcapp` 导出 + `odebugd` `!vclog` 环形缓冲 + `!re vc` | 导出只有 `TANDebugVCDump.m` 一份，回传只有 `odebugd` 一个缓冲；`!re vc` 复用同一导出函数 |

保留不走 daemon 的部分（属于进程内环境，不能转发）：`!vc`、`!class`、`!inheritance`、`!ivars`、`!hook`、`!mem`（执行侧）、`!re`、`!idx`、`!eval`、`!dump`、`!sys` 的进程内字段。

## 4. 调度归属（批次 1 落地）

- `odebugd`：统一调度器、权限分类、请求编号账本、去重与审计、MCP HTTP 适配器、文件通道、系统级能力。
- 插件：UI 执行器（触控/截图/文字/剪贴板/AX/App 控制）与原有进程内调试；不保存跨请求状态。
- OCR：独立 worker，按请求拉起，空闲退出。
- 兼容入口：4321 旧控制台保留；4322 保留；8090 继续提供 MCP，但业务逻辑只在调度器与各 owner 模块里有一份。
- 若批次 3 验证发现 AX 只能由 SpringBoard 侧直接承接 HTTP，只把 HTTP 薄适配挪回插件，调度与账本仍留在 `odebugd`。
