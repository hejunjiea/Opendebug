# 迁移台账：46 个 MCP 工具与附属能力

> 日期：2026-12-25。第 0 批产物，唯一台账。状态列统一用：`未开始` / `进行中` / `已实现待验证` / `已通过` / `受限` / `阻塞`。
> 初始登记全部为 `未开始`（已登记去向与验收口径）；1d 试点后 `tap_screen`、`screenshot` 与 `/health` 已实现待验证，`/mcp` 为进行中（仅试点子集）。批次 2 的 30 项基础操作已完成离线实现与合同测试（插件 `ODControl/Gesture/Input/Clipboard/App` 模块 + daemon 系统控制），状态统一改为 `已实现待验证`；真机音量/亮度/剪贴板与 8090 全链路验收另行确认。批次 3 的 5 项 AX 工具已完成离线实现与合同测试（`ODAXRuntime/Session/Tools/Capabilities`，按需激活、空闲恢复、协作取消与有界树查询），状态统一改为 `已实现待验证`；真机 AX 命中/点击、空闲恢复与 8090 全链路验收另行确认。批次 4 的 2 项工具 `ocr_screen`、`describe_screen`（OCR/屏幕描述）已完成离线实现与合同测试（独立 worker 进程承载 Vision 与 PaddleOCR，插件仅做编排与降级标记），状态统一改为 `已实现待验证`；真机两引擎识别、坐标映射、ROI 与 8090 全链路验收另行确认。 批次 5 的 9 项系统工具（命令执行/安装卸载/文件读写/系统日志/崩溃日志）已完成离线实现与合同测试（`ODDaemonSystemCapabilities` 接入 `ODDaemonProcessRunner/FileService/InstallService/LogService`，独立 `odebug-logreader` 辅助件，MCP `structuredContent` 门控），状态统一改为 `已实现待验证`；真机命令/安装/卸载/文件/日志/崩溃与 8090 全链路验收另行确认。
> 工具来源：ios-mcp `src/core/MCPServer.m` 注册与分发（注册段 `2324-2867`，分发段 `2934-3056`）。OpenDebug 行号指 `src/TANDebugConsole.m`（插件 4321）或 `src/odebugd.m`（4322）。

## 1. 46 个工具逐项台账

| # | 工具 | ios-mcp 来源 | OpenDebug 现状 | 去重结论（唯一实现） | 批次 | 验收口径 | 状态 |
|---:|---|---|---|---|---:|---|---|
| 1 | press_volume_up | `MCPServer.m:2324` ▸ executeButtonPress | `ODControlCapabilities` → `ODHIDManager` 音量加键 | 迁入插件 `ODHIDManager` 硬件按键 | 2 | 真机音量实测变化；超时不重发 | 已实现待验证 |
| 2 | press_volume_down | `:2334` | `ODControlCapabilities` → `ODHIDManager` 音量减键 | 同上 | 2 | 同上 | 已实现待验证 |
| 3 | press_power | `:2344` | `ODControlCapabilities` → `ODHIDManager` 电源键 | 同上 | 2 | 锁屏/唤醒行为符合系统；不绕过密码锁 | 已实现待验证 |
| 4 | press_home | `:2354` | `ODControlCapabilities` → `ODHIDManager` Home 键 | 同上 | 2 | 回主屏后截图确认 | 已实现待验证 |
| 5 | wake_and_home | `:2364` | `ODControlCapabilities` 显式唤醒序列 + `ODHIDManager` | 插件显式唤醒指令 | 2 | 仅显式调用；失败不自动重试 | 已实现待验证 |
| 6 | toggle_mute | `:2376` | `ODControlCapabilities` → `ODHIDManager` 静音键 | `ODHIDManager` | 2 | 静音状态实测变化 | 已实现待验证 |
| 7 | tap_screen | `:2386` ▸ executeTap | `!tap` `TANDebugConsole.m:1203` | **复用** `!tap` + `ODHIDManager`，不迁 ios-mcp HID | 2 | 固定点坐标合同不变；点中目标控件 | 已实现待验证 |
| 8 | tap_element | `:2398` ▸ executeTapElement | `ODAXCapabilities` → `ODAXTools` → `ODAXSession` + `ODHIDManager` | 迁入 AX 定位 + 复用 `ODHIDManager` 点击 | 3 | 元素命中后实际点击生效 | 已实现待验证 |
| 9 | wait_for_element | `:2412` | `ODAXCapabilities` → `ODAXTools` → `ODAXSession` | 迁入 AX 等待模块（可取消） | 3 | 出现/超时/取消三路返回正确 | 已实现待验证 |
| 10 | wait_for_disappear | `:2427` | `ODAXCapabilities` → `ODAXTools` → `ODAXSession` | 同上 | 3 | 消失/超时/取消三路返回正确 | 已实现待验证 |
| 11 | swipe_screen | `:2442` ▸ executeSwipe | `ODGestureCapabilities` → `ODHIDManager` 滑动 | **复用** `!swipe` | 2 | 页面实际滚动；参数与旧合同一致 | 已实现待验证 |
| 12 | get_screen_info | `:2458` | `!screen` `:1133` | **复用** `!screen`（`ODScreenManager`） | 2 | 方向/尺寸/locked/screen_on 与实机一致 | 已实现待验证 |
| 13 | screenshot | `:2463` ▸ executeScreenshot | `!shot` `:1161` | **复用** 截图实现；取回并入统一文件通道 | 2 | 图像可解码、尺寸方向正确；>4MiB 样本可完整取回 | 已实现待验证 |
| 14 | get_clipboard | `:2474` | `ODClipboardCapabilities`（直接读取 + 缓存回退） | 迁入插件剪贴板模块 | 2 | 读写闭环；内容不写普通日志 | 已实现待验证 |
| 15 | set_clipboard | `:2479` | `ODClipboardCapabilities`（5 秒超时写入） | 同上 | 2 | 同上 | 已实现待验证 |
| 16 | launch_app | `:2491` ▸ executeLaunchApp | `ODAppCapabilities`（`LSApplicationWorkspace` + 前台复核） | **复用** `!open` | 2 | 启动到前台并截图确认 | 已实现待验证 |
| 17 | kill_app | `:2502` | `ODAppCapabilities`（`FBSSystemService`） | 插件 App 控制模块（与 launch 同一模块） | 2 | 仅终止测试 App；结果可核对 | 已实现待验证 |
| 18 | list_apps | `:2513` | `ODAppCapabilities`（`LSApplicationProxy`，支持 user/system/all） | **复用** `!apps` | 2 | 数量/标识与设置页一致 | 已实现待验证 |
| 19 | list_running_apps | `:2523` | `ODAppCapabilities`（SpringBoard `SBApplicationController`） | **复用** `!ps`（收敛为 odebugd 唯一进程列表） | 2 | 字段与系统进程一致 | 已实现待验证 |
| 20 | get_frontmost_app | `:2528` | `ODAppCapabilities`（`tan_frontmostBundleId`） | **复用** `!front` | 2 | 切换 App 后返回正确 | 已实现待验证 |
| 21 | get_ui_elements | `:2539` | `ODAXCapabilities` → `ODAXTools` → `ODAXSession` + `ODAXRuntime` | 迁入 AX 模块（按需激活 + 空闲恢复） | 3 | 元素树与被测页面一致；空闲后原状态恢复 | 已实现待验证 |
| 22 | get_element_at_point | `:2553` | `ODAXCapabilities` → `ODAXTools` → `ODAXSession` + `ODAXRuntime` | 同上 | 3 | 命中元素与截图位置一致 | 已实现待验证 |
| 23 | ocr_screen | `:2566` | 无 | 迁入独立 OCR worker（Vision + Paddle） | 4 | 两引擎可显式调用；失败不冒充成功 | 真机两引擎及快/精确路径通过，见批次20 |
| 24 | describe_screen | `:2589` | 无 | 组合 AX + OCR，不新建识别引擎 | 4 | 描述含来源与降级标记 | 真机 AX+Vision 组合通过，见批次20 |
| 25 | input_text | `:2603` | `ODInputCapabilities` + `ODHIDManager` Unicode 注入 | 迁入插件文字输入模块 | 2 | 中文/英文/换行输入到测试输入框 | 已实现待验证 |
| 26 | type_text | `:2614` | `ODInputCapabilities` + `ODHIDManager` 逐字注入 | 与 `input_text` 合并为同一内部函数 | 2 | 同上 | 已实现待验证 |
| 27 | press_key | `:2626` | `ODInputCapabilities` + `ODHIDManager` 特殊按键 | 同一文字输入模块 | 2 | 回车/退格/组合按键实测 | 已实现待验证 |
| 28 | long_press | `:2638` | `ODGestureCapabilities` → `ODHIDManager` 长按 | **复用** `!long` | 2 | 长按触发实测 | 已实现待验证 |
| 29 | double_tap | `:2651` | `ODGestureCapabilities` → `ODHIDManager` 双击 | 补齐到 `ODHIDManager`（双击） | 2 | 双击缩放/命中实测 | 已实现待验证 |
| 30 | drag_and_drop | `:2664` | `ODGestureCapabilities` 路径拖拽 + `ODHIDManager` | **复用** `!drag`，参数对齐旧合同 | 2 | 拖拽路径/落点实测 | 已实现待验证 |
| 31 | open_url | `:2698` | `ODAppCapabilities`（`LSApplicationWorkspace`） | **复用** `!open`（URL 分支） | 2 | scheme 打开结果可核对 | 已实现待验证 |
| 32 | get_device_info | `:2710` | `ODDaemonCapabilities`（`!sys` + 结构化字段） | **复用** `!sys`（odebugd 唯一实现，补字段） | 2 | 型号/iOS/越狱类型等与实机一致 | 已实现待验证 |
| 33 | run_command | `ODDaemonSystemCapabilities` → `ODDaemonProcessRunner`（`/bin/sh -lc`，30 s 上限，512 KiB 截断） | `!run` `odebugd.m:2638` | **复用** `!run`，明确 shell 语义差异 | 5 | 标准输出/退出码/超时正确；不自动提权 | 已实现待验证 |
| 34 | get_brightness | `:2734` | `ODDaemonCapabilities`（BKS 当前背光） | 迁入 `odebugd` 系统设置模块 | 2 | 读值与设置页一致 | 已实现待验证 |
| 35 | set_brightness | `:2739` | `ODDaemonCapabilities`（BKS 设置 0.0-1.0） | 同上 | 2 | 设值生效并恢复原值 | 已实现待验证 |
| 36 | get_volume | `:2751` | `ODDaemonCapabilities`（AVSystemController 媒体音量） | 同上 | 2 | 读值正确 | 已实现待验证 |
| 37 | set_volume | `:2756` | `ODDaemonCapabilities`（AVSystemController 设置 0.0-1.0） | 同上 | 2 | 设值生效并恢复原值 | 已实现待验证 |
| 38 | install_app | `ODDaemonSystemCapabilities` → `ODDaemonInstallService`（DEB/IPA/TIPA；系统 `appinst`/`LSApplicationWorkspace`） | `!dpkg` `odebugd.m:2758`（仅 deb） | **复用** `odebugd` 安装通道；IPA 在同一通道扩展，绕过签名校验部分不迁 | 5 | 授权窗口内安装测试包；卸载可回退 | 已实现待验证 |
| 39 | uninstall_app | `ODDaemonSystemCapabilities` → `ODDaemonInstallService`（bundle_id 走 `LSApplicationWorkspace`，package_id 走 `dpkg -r`） | 无 | 迁入 `odebugd` 安装/卸载通道 | 5 | 只卸测试包；用户数据不误删 | 已实现待验证 |
| 40 | get_app_info | `:2795` | `ODAppCapabilities`（`LSApplicationProxy` + entitlements） | **复用** `!bundle`，补容器路径/entitlements 字段 | 2 | 路径/版本/权限与实机一致 | 已实现待验证 |
| 41 | list_dir | `ODDaemonSystemCapabilities` → `ODDaemonFileService`（类型/大小/mode/mtime/软链目标） | `!ls` `:1651` / `odebugd.m:369` | **复用** `odebugd` `!ls`（唯一实现） | 5 | 属主/权限/大小/软链正确 | 已实现待验证 |
| 42 | read_file | `ODDaemonSystemCapabilities` → `ODDaemonFileService`（文本/二进制自动 base64，默认 512 KiB、上限 4 MiB） | `!cat` `:1668` / `!get` `odebugd.m:2707` | **复用** 统一文件读通道（流式，突破 4MiB） | 5 | 字节级一致；大文件不整块进 SpringBoard | 已实现待验证 |
| 43 | write_file | `ODDaemonSystemCapabilities` → `ODDaemonFileService`（UTF-8 或 base64，原子写入） | `!putb` `:2679` / `!pute` `:2696` | **复用** 统一上传通道（流式） | 5 | 字节级一致；权限语义明确 | 已实现待验证 |
| 44 | get_syslog | `ODDaemonSystemCapabilities` → `ODDaemonLogService` + 独立辅助件 `odebug-logreader`（真实活捕获） | 无（`!log` 仅 daemon 自身日志） | 迁入 `odebugd` + `mcp-logreader` 辅助件 | 5 | 活捕获/退出/超时正确，有界 | 已实现待验证 |
| 45 | get_crash_logs | `ODDaemonSystemCapabilities` → `ODDaemonLogService`（CrashReporter 目录扫描、bundle 前缀过滤、inode 去重） | 无 | 迁入 `odebugd` 崩溃日志模块 | 5 | 列表按 bundle 过滤正确 | 已实现待验证 |
| 46 | read_crash_log | `ODDaemonSystemCapabilities` → `ODDaemonLogService`（按列表返回路径读取） | 无 | 同上 | 5 | 读取有界、路径校验、内容完整 | 已实现待验证 |

批次汇总：批次 2 = 30 项；批次 3 = 5 项；批次 4 = 2 项；批次 5 = 9 项；合计 46。

## 2. HTTP 端点

| 端点 | ios-mcp 来源 | 合并去向 | 验收 | 状态 |
|---|---|---|---|---|
| `GET /health` | `MCPServer.m:1662` | `odebugd` MCP 适配器；携带认证状态、版本、镜像 SHA-256、能力状态 | 无认证/有认证两种状态返回正确 | 已实现待验证 |
| `POST/GET /mcp` | `MCPServer.m:1595-1650` | 同一适配器；工具名/参数合同不变 | 46 项工具列表与调用可经会话完成 | 进行中 |
| `POST /upload_file` | `MCPServer.m:1648-1657`（`X-Filename`） | `odebugd` MCP 适配器 `ODMCPTransfer.m`：头读完即交 leftover，64 KiB 分块边收边写 `<uuid>-<文件名>`，500 MiB 上限，失败删除半成品 | 大文件上传字节一致、有大小限制 | 已实现待验证 |
| `GET /download_file?path=` | `MCPServer.m:1658-1661` | `ODMCPTransfer.m`：越狱根解析 + 仅普通文件，64 KiB 分块流式写出，文件名清洗防头注入 | 大文件下载完整、路径受控 | 已实现待验证 |

> 1d 试点说明（2026-12-25）：`ODMCP` 已接入 `ODRouter`，`/health`、`/mcp` 的 `initialize`、`tools/list`、`tools/call` 中 `screenshot`/`tap_screen` 已通过宿主离线 mock 验证；46 项全量实现、`/upload_file`、`/download_file` 与真机验收留待后续批次。
>
> 批次6 说明（2026-12-26）：`/upload_file`、`/download_file` 已迁入 `ODMCPTransfer.m` 并完成宿主离线验证（含 5 MiB 上传、6 MiB 下载、100-continue、半成品清理、非普通文件与头注入防护）；两行状态改 `已实现待验证`，真机验收留待后续。旧下载的锁屏 403 守卫在新架构暂无对应接口，本批未加。

## 3. 设置、辅助件、模型与许可证

| 迁移项 | 来源 | 去向 | 状态 |
|---|---|---|---|
| 偏好键 `enabled`、`port`、`debugLoggingEnabled`、`authToken`、`localOnly` | ios-mcp `IOSMCPPreferences.h:6-16` | 批次7：`src/shared/ODPreferences.*` 统一解析并并入 `com.tanyou.opendebug.settings`——`mcpEnabled`（默认开）、`mcpPort`（默认 8090，1024–65535）、令牌沿用 `debugAuthToken`（默认 opendebug，不改值）、WLAN 访问沿用 `debugBindAll`（等价旧 `localOnly` 取反）；`odebugd` 启动时应用开关与端口，设置页新增「MCP 服务」页；`debugLoggingEnabled` 未迁入（OpenDebug 日志常开，证据链依赖） | 已实现待验证 |
| 多语言资源（en / zh-Hans / zh-Hant） | ios-mcp `prefs/Resources/*.lproj` | 批次11：并入 OpenDebug Settings 的 `en.lproj`、`zh-Hans.lproj`、`zh-Hant.lproj`；批次12 新增运行日志导出与清理文案 19 项，三表现各 243 个同键条目；`ODSettingsLocalization` 按系统首选语言/受支持语言覆盖加载并缓存，缺资源与缺键回退原文；状态卡片、46 项能力目录、帮助、MCP/令牌页、运行日志页、告警与 VoiceOver 文案接入，格式占位符三语一致；宿主测试覆盖映射、加载、回退、格式化和语言切换后的动态目录。真机设置页外观验收另行确认 | 已实现待验证 |
| 模型/引擎：PaddleOCR（PP-OCRv5 mobile、ONNX Runtime 1.20.1、OpenCV 4.10.0、Clipper 6.4.2） | ios-mcp `third_party/paddleocr/` | 独立 OCR worker 依赖已随仓落地（`third_party/paddleocr/` 模型/运行时/许可；`ocr-worker/` 构建为 `/usr/libexec/odebug-ocr-worker`；批次4完成） | 已实现待验证 |
| `mcp-ocr-worker` | ios-mcp 根目录 | 独立 worker 已落地为 `ocr-worker/`（安装名 `odebug-ocr-worker`，批次4完成） | 已实现待验证 |
| `mcp-logreader` | ios-mcp 根目录 | 日志辅助件已落地为 `logreader/`（安装名 `odebug-logreader`，批次5完成） | 已实现待验证 |
| `mcp-root` / `mcp-roothelper` | ios-mcp 根目录 | 仅保留合并后仍需要的提权辅助；未验证能力不默认启用 | 未开始 |
| `mcp-ldid` / ldid（AGPL-3.0） | ios-mcp `third_party/ldid/` | 仅在与签名校验绕过无关、确需的授权流程中保留；否则不随合并包分发 | 未开始 |
| AppSync / appinst / `mcp-appinst`（GPL-3.0-or-later） | ios-mcp `AppSync/` | 签名校验绕过路径不迁入；对应辅助件不随合并包分发 | 受限（范围差异） |
| 电脑工具 `odebug_mobile.py` | OpenDebug `tools/` | 批次8：全部子命令中文帮助；新增只读 `doctor` 连接检查（4321 `!screen`/`!hid status`、4322 `!ps odebugd`，中文通过/失败结论）；全局 `--evidence-dir`/`--evidence-zip` 经 `tools/odebug_evidence.py` 导出分组证据包（身份/结果/日志/截图，AUTH 与令牌自动脱敏，`token_included=false`）；批次9：新增 `text`/`key` 电脑端子命令；批次10：证据目录防复用、`integrity/checksums.json` SHA-256 封存、ZIP 自检与原子发布、证据失败返回非零、`verify` 目录/ZIP 事后校验；截图/点击/滑动等原有命令与输出格式保持不变。真机 `doctor` 与证据包验收另行确认 | 已实现待验证 |
| 旧控制台 `odebug.sh` | OpenDebug 根目录 | 保留，作为高级入口；批次9：4321 控制台补 `!text`/`!type`/`!key` 输入命令（经 `ODRouter` 调用 `input_text`/`press_key`）；插件侧重复的 `!ps/!ls/!cat/!sys/!safe` 旧实现已删除，统一转发 4322；真机输入验收另行确认 | 已实现待验证 |
| 许可证与归属 | ios-mcp `THIRD_PARTY_NOTICES.md`、`LICENSE`、`NOTICE`；OpenDebug 无顶层 LICENSE | 已产出 `docs/merge/02-licenses.md`；OCR 模型/运行时许可随包 stage（`tools/stage_ocr_worker.sh`），不把整个仓库称为统一许可 | 已实现待验证 |

## 4. 去重记号

- 本台账中 18 项标为“**复用**”：ios-mcp 对应实现不迁入，只补协议适配。
- 28 项标为“迁入”：落到 `docs/merge/02-dedup-matrix.md` 指定的唯一模块，不产生第二份实现。
- OpenDebug 内部重复命令（`!ps/!ls/!cat/!get/!sys/!plist/!safe/!notify/!mem/!hook` 等）的收敛见去重矩阵第 3 节。

## 5. 批次8 说明（2026-12-26）

- `odebug_mobile.py` 保持只依赖 Python 3 标准库；新增 `tools/odebug_evidence.py` 同为标准库。
- `doctor` 只读，不点击、不注入、不改手机状态；证据目录固定为 `manifest.json`、`results/results.json`、`results/commands.jsonl`、`logs/console.log`、`logs/daemon.log`、`screenshots/NNN-<标签>.jpg`。
- 离线测试使用回环假设备验证命令编排、脱敏与 zip 打包；真机 `doctor` 与证据包验收留待后续确认。

## 6. 批次9 说明（2026-12-26）

- 4321 控制台新增 `!text <文本>`（别名 `!type`）与 `!key <按键名>`：只做参数解析与旧式中文打印，注入动作经 `ODRouter` 调用 `input_text` / `press_key`（`ODEntryConsole` 按令牌信任，不受三档开关影响），与 MCP 共用同一处理函数，不新增第二套注入实现。
- 电脑端 `tools/odebug_mobile.py` 新增 `text` / `key` 子命令：`text` 保留原文空格与中文、拒绝换行/回车/NUL；`key` 拒绝空白；成功以 `✅` 开头返回 0，否则返回 1。
- 删除插件侧已收敛的重复实现：`tan_cmd_safe/ps/ls/cat/sys` 与 `tan_listProcesses`；进程列表唯一实现为 odebugd `allProcs`，控制台 `!ps` 经 `ODPluginForwardCanonicalCommand` 原样转发 4322（`!ls/!cat/!sys/!plist/!safe` 同路径）。
- 离线合同测试与主机工具测试覆盖；真机中文/emoji 输入、特殊按键与焦点输入验收留待后续确认。

## 7. 批次10 说明（2026-12-26）

- `tools/odebug_evidence.py` 仍只依赖 Python 标准库：证据目录必须是新目录或空目录，非空目录直接拒绝且不改写其中文件；封存后拒绝继续追加、修改身份或重复 `finalize`。
- 封存写出 `integrity/checksums.json`，逐文件登记 `results/`、`logs/`、`screenshots/` 的字节数与 SHA-256；`manifest.json` 的 `groups.integrity` 登记清单自身哈希与条目数。事后可用 `python3 tools/odebug_evidence.py verify <目录或 ZIP>` 校验内容变化、缺失、未登记受管文件、符号链接、越界路径与清单篡改。
- `--evidence-zip` 先校验源目录，再写入临时文件并自检全部受管条目，通过后原子替换目标文件；源目录被改动、自检失败或磁盘写入失败时返回非零，已有旧压缩包保持不变，临时文件清理。该机制用于发现封存后改动，不是数字签名。

## 8. 批次11 说明（2026-12-26）

- 批次11 补齐重构方案 v3 一直遗留的 Settings 多语言资源：`Settings/Resources` 新增 `en.lproj`、`zh-Hans.lproj`、`zh-Hant.lproj`；三表各 224 项，键集合相同，简体表保留源中文，繁体和英文为独立译文。`Settings/Makefile` 将 `.lproj` 复制进 `OpenDebugSettings.bundle`，未新增第三方运行时或依赖。
- `ODSettingsLocalization.h/.m` 仅依赖 Foundation：`currentLanguage` 解析 `en`、`zh-Hans`、`zh-Hant` 及常见地区／下划线写法，`stringsForLanguage:` 读取对应本地化表并缓存，`ODSettingsLocalized`/`ODSettingsLocalizedFormat` 在缺资源、缺键或空键时回退 key；表损坏或不是字典时等同无资源。测试专用 `ODEBUG_SETTINGS_LANG`、`ODEBUG_SETTINGS_RESOURCES` 与 `reset` 不改变正常安装路径。
- 设置界面所有可见静态与动态文案经共享层或单元格本地化；`ODSettingsCapabilityInfo`／`ODSettingsGroupInfo` 保存原文、getter 动态查表，组名匹配也使用解析后的名称，帮助正文在本地化后量高。工具标识、协议关键字、数值、默认令牌和偏好域保持原值；`debugAuthToken` 默认仍为 `opendebug`，没有改偏好、新增联网或安装动作。
- 验证与限制：新增 `tests/test_settings_localization.m/.sh` 和 `tests/test_batch11_contract.py`；离线原生测试及全量测试结果记录于 `docs/merge/04-progress.md`。本批不连手机、不安装／重载，iOS 设置页在真实设备上的外观、字号、深浅色与切换行为保留为待验收项；FLEX 仍未接入。

## 9. 批次12 说明（2026-12-26）

- `src/shared/ODLogExport.h/.m` 是 daemon 与宿主机测试共用的日志导出实现；管理名称固定为 `odebugd.log`、`odebugd.out`、`odebugd.err`，默认每个文件只取末尾 512 KiB，不读取其他进程、崩溃报告、设备日志或证据包。`!log export` 保留旧协议线和 UTF-8／非 UTF-8 回退，并附上说明截断上限的文本报告头。导出与清理均拒绝符号链接、硬链接和 FIFO，打开后以 `fstat` 再核对设备、inode、文件类型与单链接状态。
- `src/daemon/ODDaemonIO.m` 在原有 `!log` 清空日志语义上接入 `export` 与 `clear`：打开时拒绝符号链接、FIFO 等非普通文件并核对设备号／inode；清理先整单预检全部受管路径，再逐项 `ftruncate` 与 `fsync`，保留路径本身，失败时回传已清理数量、释放字节与原因。并发写入可能让一次快照包含多一步输出；这不是对日志内容的不可变备份。
- `Settings/ODSettingsLogClient.h/.m` 只连接设备回环 `127.0.0.1:4322`，严格发送单行 `AUTH <令牌> !log export` 或 `AUTH <令牌> !log clear`，有超时、8 MiB 响应上限、拒绝/无效帧/截断检测，不记录或返回认证行。`Settings/ODSettingsLogsController.h/.m` 提供运行日志页：进入后在后台读取，显示只读等宽可选择文本；导出只写当前已加载文本到临时 UTF-8 文件并打开系统分享面板；清理先二次确认，成功后重新读取。Root 仅新增“运行日志”入口，Cells 和共享诊断路径未改动。
- 三张 `Localizable.strings` 同步新增 19 项，共各 243 项，英文、简体与繁体保持同键；新增 `tests/test_log_export.m/.sh`、`tests/test_settings_log_client.m/.sh` 和 `tests/test_batch12_contract.py`。本批止于宿主、静态合同、双架构交叉编译与隔离包核验；状态为已实现待验证，未连接手机、未安装或重载、未验证真机权限/分享面板/动态语言外观，FLEX 未接入。

## 10. 批次13 说明（2026-12-26，真机验收进行中）

- 在用户指定的真机上完成首轮升级与回退备份后，发现批次12的 Settings 三个自定义入口存在真实导航缺陷：仅设置 `target = self` 仍停留在根页。最终在 `ODSettingsRootController.m` 中把链接 specifier 标为 `PSLinkCell` 并显式按 `detailControllerClass` 实例化、通过当前 `navigationController` 推入详情页；无详情类时交还父类处理。
- 采用 `PSLinkCell` 后 Preferences 会在自定义 `ODSettingsLinkCell` 上再装一个系统 chevron，真机出现双箭头。该单元格的 `refreshCellContentsWithSpecifier:` 在父类刷新之后清空原生 `accessoryType`／`accessoryView`，仅保留自绘 chevron 与可用点击区域。新增 `tests/test_batch13_contract.py` 锁定显式导航、空详情回退、全部链接注册与去重 accessory；最终候选在重新加载后的真实 Preferences 进程中确认单箭头、入口可打开和日志页显示。
- 2026-12-26 的设备结果与尚待验收项目以 `docs/merge/04-progress.md` 及 `13-device-acceptance.md` 为准。台账中的全量真机验收状态保持“已实现待验证”；本次局部 UI、真实文件清理和分享面板结果不替代其余工具、权限、外观与配置写入的验收。

## 11. 批次14 说明：状态发布与设置页刷新（2026-12-26，真机链路已验、矩阵继续）

- 批次13首轮设备日志里的“0/46 可用、未知操作员”不是单纯外观问题。`ODByteLineBuffer` 改为累积原始字节并按 LF 分帧后才校验 UTF-8；控制台逐帧处理、拒绝非法超长帧并保留后续帧，发送端按实际长度写出并启用 `SO_NOSIGPIPE`。这修复了按 4096 字节 `read` 就直接 UTF-8 解码、中文跨分片时丢弃整片和换行的丢命令问题；RPC 内部回复不再写入普通控制台输出或 grep 缓存。
- `ODDaemonRPC` 维护唯一的运行快照缓存，每 5 秒接受插件确认后更新；`status.read` 只读返回或给出未就绪原因。`ODPluginRPC` 只合并本进程的紧凑能力并返回确认，不碰跨进程偏好；`ODStatusStore` 已删除，旧状态 plist 与实时状态解耦。
- 后续在最终候选真机实测 MCP 8090：无认证 401、认证健康检查 200、`ping`/`initialize`/`tools/list` 与 46 项 object schema 正常；经 `tools/call` 完成屏幕信息、前台 App、设备信息、剪贴板、截图五个只读调用，并经 `tap_screen` 实际退出 OpenDebug 设置根页返回插件列表。其余旧内部调用点、全部工具与写入/重启矩阵未由此扩展为已验。
- `ODSettingsLogClient` 扩展带认证、请求 ID 与结构校验的只读快照请求；设置根页和能力页后台查询、主线程应用，generation 丢弃过期回调，沿用三档权限映射。实机根页显示运行中、40/46 可用、手机操作员已加载；等待超过 15 秒再进入仍正确，能力分组显示 14/14 可用。设备内环发布的 98 个唯一能力不等于设置页 46 项目录，不混用口径。
- 最终真机候选 22,152,628 字节，SHA-256 `032d6a0adf3b58ddabbc5743e9864550382d185d7554a7ca32b9bfb636071f47`。全量离线回归和最终交付范围以 `04-progress.md`、`13-device-acceptance.md` 为准；不提交原始日志、令牌、备份、构建产物或 baseline。

## 12. 批次15 说明：英文真机适配（2026-12-26，英文与简中已验、矩阵继续）

- 实际将系统首选语言临时设为 English 后，确认自定义状态卡英文副标题与指标 caption 截断，开关/链接两行说明区仅在字号较大时显示一行。`ODSettingsCells.m` 为单行状态副标题、三列指标说明启用 `adjustsFontSizeToFitWidth`，保留可读最小比例；开关和链接的两行说明区32→42点，`ODSettingsRootController.m` 两类本地化行高66/64→76点。英文副标题和WLAN说明改成完整且更紧凑的译文，未改中文或控制合同。
- `tests/test_batch13_contract.py` 同步锁住两行布局、适配属性及这两条英文文案。全量 `./test.sh` exit0：Python **397**、30 shell；最终候选 22,151,908 字节，SHA-256 `7dc5d201a7fe9482392e504fd49c515d70a80864ffde51c31bdc408927984af1`，MD5 `a0bdb942c4089107be8efefc6bc2e6be`，已装真机；仅重开 Preferences 后英文根页上下两屏与实时 Runtime Logs 完整显示。通过设置恢复简体为唯一首选并重新打开 OpenDebug，状态运行中、40/46、已加载、WLAN，odebugd87435仍存活且状态持续刷新。
- 真机证据只留本机忽略目录；繁体界面、其他字号/深浅色/VoiceOver/配置与全工具矩阵仍未验收，不把本轮英文抽样外推为全矩阵完成。
- 同日追加繁體真机验收（同一最终候选，无源码或包变更）：根页上下两屏与繁体“執行日誌”完整显示，长说明在 76 点行高内换行，无省略；验收后恢复唯一简体首选并删除临时繁體。三语默认深色外观已实机查看，其他字号/浅色/VoiceOver、配置及全工具矩阵仍待验。

## 13. 批次16 说明：实际回滚故障与最终候选恢复（2026-12-26，回滚自动恢复未通过）

- 实际安装备份回滚包使新 daemon 不再运行，旧插件只能本地截图、触摸与读取，无法提供完整新版控制面；未以安装命令退出码代替健康验收。
- 恢复使用 Filza root 重装已核验最终候选 `7dc5d201…`，随后一次 `!safe respring` 更新 SpringBoard 插件。恢复后 `status.read`、98 项聚合、MCP 46=14+32、`doctor` 与真实截屏均通过；默认令牌未改，未整机重启。
- 安全回滚后处理仍待修复和重测，不能把此次有中断且需人工恢复的往返列为通过；其余验收矩阵继续。

## 14. 批次17 说明：修复回滚可执行权限并实测往返（2026-12-26，自动恢复已通过）

- 根因是原回滚归档内四个工具成员为 `0644`，安装后无法由 launchd 执行。`layout/DEBIAN/postinst` 增加可执行位恢复；`tools/odebug_rollback_repack.py` 用不修改源树的方式修正并回读验证归档，原坏备份保留仅作证据。两项新增回归和全量 Python **399**、31 shell 通过；加固最终候选 SHA-256 `184682146f9e9e674dd84e4c126cc30b6a008d9aa0fae53cfa54326101e3c847`，22,152,984 字节。
- 真机修正回滚包安装后旧 daemon 自动恢复监听 4322，权限为 `755`、三份载荷哈希与原始备份一致；原先需要 Filza 人工介入的缺口已修复。再用恢复后的旧 daemon 升级回加固候选，最终 4321/4322/8090 与 doctor、status.read、认证 health 46 工具均通过。原版无 MCP/新 RPC 属版本边界；完整细节与未完成矩阵见批次17执行进度和验收报告。

## 15. 批次18 说明：辅助功能真机查询、音量读取与最终候选（2026-12-26，矩阵继续）

- 修复 AX 私有运行时加载，保留框架句柄并从同一镜像绑定核心传输与握手；最终实际设备上 `get_ui_elements` 返回完整元素树，`get_element_at_point`、`wait_for_element`、`tap_element`、`ocr_screen` 已返回真实结果，元素点击完成了设置根页到插件列表的实际导航。边界：首次启用后服务预热前有明确错误，文本节点类型分类偏保守；不是所有动作工具都已逐项验收。
- `get_volume` 返回设备音量 0.5，对应 daemon 延迟加载音量 API 的修复；还实测只读亮度、目录、运行应用、应用信息与屏幕信息。系统管理关闭时 `run_command` 拒绝是实际门控，未改权限开关；本轮未访问或修改其他应用隐私数据。
- 最终重建包 22,159,012 字节、SHA-256 `3cff818807431a56735136a9efb098e0a97cc329689d768f6ec404b3aa17f539`，已安装复验；同一最终源码全量离线回归 Python **402**＋30 shell（一次瞬态大包失败经孤立和全量复跑通过）。验证范围和未完成矩阵见批次18进度与验收报告；不把抽样、旧候选或静态声明计为全量通过。

## 16. 批次19 说明：AX 语义分类与按角色操作（2026-12-26，部分工具真机通过、矩阵继续）

- **工具实测补充**：`get_ui_elements` 真机稳态只读可点击节点 28 个，均为 `control/clickable=true`，包括设置行、原生开关和 cell accessory；`get_element_at_point` 命中“插件”真实行；`tap_element(role="control",text="插件")` 仅匹配一次并进入插件列表；`wait_for_element(role="control",text="AppData")` 在根页反向为未找到、在列表正向约 78ms 找到。只修改工具语义与离线测试，不改默认开关、不测其他应用隐私数据。
- **边界**：表内总状态仍保留保守值，不将一次页面样本声明为所有界面与全部 46 项已通过；表格列并非逐次真机验收矩阵。自动化和宿主归一化共用可执行类型规则，普通标签与容器不提升；冷启动首个即时查询的 AX 标签仍有延迟，后续稳定完整。最终候选 SHA-256 `d325544aead8cfd5ca07f27ad3b4aaa26185ea54bbe1b0d160cfab845abdfff2`、22,160,724 字节，已真机安装并由 MCP 复验；最终源码全量 `./test.sh` exit 0（Python 402、31 个主机 shell，AX 宿主 192 断言）。结果、未完成矩阵见批次19进度与验收报告。

## 17. 批次20 说明：MCP 核心交互与 Vision OCR 权限修复（2026-12-26，部分矩阵已真机通过）

- **核心交互实测**：`swipe_screen`、`drag_and_drop` 在设置列表产生真实滚动并可反向恢复；`tap_screen` 清除计算器旧值，`double_tap(interval=120)` 从 0 输入为 55，`long_press` 使主屏图标进入编辑态并由 `press_home` 退出；`press_key` 的退格删除已追加的 X，Escape 清空搜索并收起键盘；`input_text` 可写入中文并刷新系统设置搜索结果，`type_text` 按字符追加。`set_clipboard` 写入中文后 `get_clipboard` 读出同值，已恢复原剪贴板；`open_url` 定位到系统“关于本机”；`launch_app`、`kill_app`、`get_frontmost_app`、`press_home` 均有实际前台切换证据。`wait_for_disappear` 覆盖元素存在时超时与离开页面后命中两种结果。仅验证这些明确测试点，不表示所有应用、坐标或异常输入。
- **OCR 根因与修复**：设备实时 syslog 表明 Vision 的 IOSurface 分配被内核拒绝，明确列出缺少 `IOSurfaceRootUserClient`、`AGXDeviceUserClient`、`AppleJPEGDriverUserClient` 三个 IOKit user-client；仅在子进程关闭沙箱或传显式 BGRA 均不足以修复。`ocr-worker/entitlements.plist` 保留原 entitlement 并新增这三项的精确 allowlist；`VisionOCR.mm` 用可检查的 BGRA `CVPixelBuffer` 直接交给 Vision，统一释放失败路径。`tools/stage_ocr_worker.sh` 跟踪授权文件 SHA-256，变更时强制重链重签，避免增量构建保留旧权限。
- **真机验收**：最终包 **22,161,356 字节**，SHA-256 `21962c491112b5a5d818485c2ebeae39320d7140ad426c63a301dbea923a9c82`、MD5 `b518ede988503de1aa4fa6c72e9c2a1f`。认证 `!dpkg` exit 0，`doctor` 三项通过；设备内 worker 为 `0755`，`ldid -e` 显示三项授权。最终包 MCP Vision fast 303ms 返回 14 段、accurate 546ms 返回 25 段、PaddleOCR 1365ms 返回 34 段，`describe_screen(accessibility+ocr)` 432ms 返回 28 个元素。同功能前序授权修订版还测得显式真实 worker 请求返回 `texts`/`recognition`，以及崩溃日志真实结构。未新 respring、未更换默认令牌、未整机重启；设备上本轮创建的诊断临时文件已删除。
- **离线与边界**：新增 `tests/test_vision_ocr_contract.py` 3 项，覆盖显式像素缓冲及失败释放、增量构建/独立 Theos 目录/授权哈希重签、权限精确集合。全量 `./test.sh` exit 0：Python **405** 项通过，主机 shell 脚本继续通过。深浅色全页、其他字号、VoiceOver、配置写入、令牌/端口变更、安全模式、WLAN 反例及其余工具异常分支仍在后续矩阵中。
