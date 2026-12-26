# 执行进度

## 20 真机验收续：MCP 核心交互与 Vision OCR 权限修复（2026-12-26）

- **交互工具**：在设置与系统计算器上完成真实操作并查看截图复核。`swipe_screen` 将设置列表向上滚动并再向下恢复；`drag_and_drop` 按住后分步从下拖到上实现滚动，再反向恢复。清空计算器后实际 `double_tap(x=163,y=610,interval=120)`，显示从 0 变为 55；`long_press` 设置图标进入主屏编辑态，`press_home` 退出且未移动或删除图标。`input_text` 向设置搜索框写入“蓝牙”并出现对应结果；`type_text("X")` 追加后结果清空，`press_key("backspace")` 删去 X 后结果恢复，`press_key("escape")` 清空并收起键盘。`set_clipboard` 写入中文测试串后由 `get_clipboard` 读取同值，再恢复原剪贴板并重读。`open_url("prefs:root=General&path=About")` 实际打开系统“关于本机”；`launch_app`、`kill_app`、`get_frontmost_app`、`press_home` 经前台切换、截图及重新启动确认，计算器测试值已清空。`wait_for_disappear` 的正向和超时反例均实际执行。仅报告上述用例，不外推所有界面、输入或错误分支。
- **根因证据**：此前 Vision 请求返回 `-6662`。首轮尝试显式 BGRA `CVPixelBuffer` 后真机仍失败；实时 `get_syslog(level=all)` 的 `structuredContent` 保留到关键内核记录：`odebug-ocr-worker` 的 IOSurface 创建失败，`AGXDeviceUserClient`、`AppleJPEGDriverUserClient`、`IOSurfaceRootUserClient` 被拒绝，日志明确提示需写入 `com.apple.security.iokit-user-client-class`。因此根因是 worker 的签名权限，不是 Vision 调用传错图片格式；BGRA 转换仍保留为确定性实现。
- **修复**：`ocr-worker/entitlements.plist` 新增只含上述三类的 IOKit allowlist，原 `platform-application` 与 `com.apple.private.security.no-sandbox` 保留。`VisionOCR.mm` 显式创建、锁定、绘制、解锁与释放 BGRA buffer，任何失败路径不泄漏。`ocr-worker/Makefile` 改用 CoreVideo；`tools/stage_ocr_worker.sh` 每次调用增量 make，并覆盖 Theos 子构建目录，再以授权文件 SHA-256 stamp 在权限改变时强制重链重签，从而避免只复用旧 worker 或只重编对象未更新签名的打包陷阱。新增 `tests/test_vision_ocr_contract.py` 三项锁定这些行为。
- **真机结果**：经认证上传并安装最终包，`doctor` 三项通过。设备 worker `0755`、宿主签名二进制 MD5 `84771bd3057cba34d29945dd69e71f86`，设备 `ldid -e` 显示三项 IOKit 客户端。最终包 MCP：Vision fast 303ms 识别 14 段、accurate 546ms 识别 25 段、PaddleOCR 1365ms 识别 34 段，`describe_screen` 带 OCR 432ms 返回 28 元素；同功能前序授权修订版测得 `get_device_info` 25ms、`get_crash_logs` 399ms 真实结构。旧错误、根上下文诊断和修复后真机响应分开保存在忽略证据目录；未将旧失败候选当作通过。最终包 22,161,356 字节，SHA-256 `21962c491112b5a5d818485c2ebeae39320d7140ad426c63a301dbea923a9c82`、MD5 `b518ede988503de1aa4fa6c72e9c2a1f`。设备本轮创建的诊断文件已清理；默认令牌未改、未整机重启。
- **离线**：`SKIP_TESTS=1 ./build.sh` exit 0，日志确认重新编译 Vision、链接并签名 worker；全量 `./test.sh` exit 0，Python **405** 项通过，主机 shell 脚本继续通过。测试只锁定静态行为，真实授权、OCR 和上述交互由设备结果单独证明；其余浅深全页、字号、VoiceOver、配置写入、安全模式与全工具矩阵未完成。

## 19 真机验收续：AX 语义分类与按角色操作闭环（2026-12-26）

- **语义缺陷**：上一候选虽能查询和点按，但 88 个节点的 `type` 均为 `element`、`clickable=false`；原因是运行时只在旧数值类型表中查 @5003，而 iOS 17 真机实际返回 `PSTableCell`、`PSSwitchTableCell`、`UISwitch`、`_UITableCellAccessoryButton` 等类名。仅增加别名会误把全屏根节点和文本当按钮，不能解决可操作性和安全选点。
- **实现与合同**：`ODAXSession.h/.m` 集中实现数值兼容、常见 AX 前缀归一及类名精确/后缀识别，覆盖 button、cell、switch、textField/secureTextField、slider、picker、segmentedControl、radioButton、checkBox；`ODAXRuntime.m` 在构造节点时用同一分类设置可点击性，宿主紧凑归一化识别旧客户端给出的 `control` 或缓存布尔值。普通容器、分隔线、图像、静态标签及显式 `clickable=false` 不被提升；标签后缀只描述候选语义，不等同于已启用或点击必有反应。新增纯宿主回归覆盖 iOS 类名、优先级、文本/容器反例、旧数值类型和显式布尔，扩展 AX 运行时合同。
- **真机实测**：`SKIP_TESTS=1 ./build.sh` exit 0；最终候选 22,160,724 字节，SHA-256 `d325544aead8cfd5ca07f27ad3b4aaa26185ea54bbe1b0d160cfab845abdfff2`，MD5 `a8f18a7de82ab3405ca5954ce204b366`。经认证上传和安装后 daemon 93957，一次 `!safe respring` 后 SpringBoard 94076，`doctor` 三项通过。MCP `launch_app com.apple.Preferences` 确认为前台；预热后 `get_ui_elements(clickable_only=true)` 返回 28 个全部 `control/clickable=true` 的节点：14 个表格/账户行、1 个原生 `UISwitch`、13 个 cell accessory；不再混入全屏根节点、UILabel、窗口或分隔线。`get_element_at_point(215,276.83)` 命中的是 390×49“插件”行；`wait_for_element("AppData",role="control")` 在根页正确报未找到，`tap_element("插件",role="control",index=0)` 仅匹配 1 项并点行中心进入插件列表，随后同角色等待“AppData”约 78ms 命中；截图确认列表并恢复设置根页，未改任何开关。
- **证据边界**：启动 Preferences 后首个立即查询曾返回 91 个节点，其中 12 个 `PSTableCell` 的标签为空（账户行仍为 `APPLE_ACCOUNT`），后续稳定查询返回完整标签（约 28 个可操作控件），表明 AX 服务元数据仍可能冷启动延迟；该次证据不被算作完整标签验收。`get_volume` 等上轮实测保留，本轮没有新验配置文件写入、深浅色全页、字号、VoiceOver、安全模式和剩余工具。
- **离线交付**：全量 `./test.sh` exit 0：Python **402**、31 个主机 shell；其中 AX 宿主测试 192 个断言，新增原生类型/显式布尔/角色过滤用例。真机候选由同一最终源码重建，文档同步不改写二进制；未提交原始设备响应、截图或现场令牌。

## 18 真机验收续：AX 自动绑定、音量读取与最终候选复验（2026-12-26）

- **AX 修复**：`ODAXRuntime` 加载时保留可用的辅助功能框架句柄，从同一镜像绑定核心传输及私有自动化握手；补充静态合同覆盖 Mach-O/dyld 扫描与回退。真机证明 `get_ui_elements`、`get_element_at_point`、`wait_for_element`、`tap_element` 与 `ocr_screen` 都经 MCP 实际返回有效结果，其中元素点击确实从设置根页进入插件列表，另以远程触摸恢复根页。
- **边界与观察**：辅助功能首次启用后的即时查询可能返回明确的 -25215；最终重装、安全 respring、启动 Preferences 后首次查询已成功。SpringBoard 身份不可知时返回明确错误，不返回推测的树。当前类型分类偏保守（文本节点仍为 `element`、`clickable=false`），触控可按可见标签工作；未把目录存在当作全部交互工具实机验收。
- **只读与拒绝路径**：真实调用还覆盖屏幕信息、运行 App、App 信息、目录、亮度和音量读取；`get_volume` 返回 0.5，验证前轮延迟加载音量的修复。系统管理关闭时 `run_command` 明确被权限开关拒绝，这是预期门控，不改开关。其余写入、隐私、OCR 以外的输入与全量工具矩阵仍未逐项验收。
- **交付与回归**：最终源码重建 `SKIP_TESTS=1 ./build.sh` exit 0；包 22,159,012 字节，SHA-256 `3cff818807431a56735136a9efb098e0a97cc329689d768f6ec404b3aa17f539`，MD5 `677b785a2913cd0765760d8e684fe36f`。全量 `./test.sh` 最终 exit 0：Python **402**、30 个主机 shell；首次全量仅回环大包压力用例瞬态失败，孤立及全量复跑通过。最终包已实装再次真机确认AX与音量；未改默认令牌、未整机重启，截图与原始响应保留在本机忽略目录。

## 17 安全回滚加固与真机往返（2026-12-26，自动恢复旧服务及最终候选均已实测）

- **根因与修复**：原实际回滚包的 `odebugd`、救援启动器及两个辅助工具归档权限为 `0644`，`dpkg` 解包保留该权限，`ldid` 不改文件 mode，launchd 因而不能执行旧 daemon。`layout/DEBIAN/postinst` 新增 `ensure_executable()`，在探测与签名前把包内可执行位恢复为 `0755`；查找实际 `.jbroot` 也改用 `-f` 而非 `-x`。新增 `tools/odebug_rollback_repack.py` 在临时副本上修正并回读校验修复后的回滚包，不覆盖或改写原始备份。
- **离线交付**：新增 `tests/test_odebug_rollback_repack.py` 两项，覆盖后处理调用顺序与合成 `0644` 归档实际重打包后的权限、哈希、符号链接、控制脚本和拒绝覆盖。全量 `./test.sh` exit 0：Python **399**、31 个主机 shell。`SKIP_TESTS=1 ./build.sh` exit 0，最终加固候选 22,152,984 字节，SHA-256 `184682146f9e9e674dd84e4c126cc30b6a008d9aa0fae53cfa54326101e3c847`，MD5 `9f79b33044974778ecab21f03cded52b`；包内五个可执行成员为 `0755`，iOS 包预检全部通过。
- **真实往返**：将上述工具生成的修正回滚包 `920ac03e…`（366,884 字节）上传，宿/设备 MD5 一致，经认证 daemon `!dpkg` 实装。**无需 Filza 或手动 respring**，旧 daemon 自动启动（PID 90132），4322 恢复监听；实际文件模式 `755`，daemon、dylib、Settings 三个 MD5 均与原始备份清单一致，`doctor` 三项通过。该原版没有 MCP 8090 和 `status.read`，这是旧版能力边界，不把旧版缺新接口误记为恢复失败。
- **再次升级与最终验证**：通过已自动恢复的旧 daemon 安装上级最终候选并升级至加固候选；最终 daemon 90474、SpringBoard 90283，4321/4322/8090 开放。`status.read ok=true`，内部 98 能力、操作员已加载、v1.0.203、年龄 3.08 秒；认证 health ok、46 工具＝14 local＋32 remote；`doctor` 三项通过，`dpkg-query` 报告 `com.tanyou.odebug 1.0.203`，真实截图正常。未整机重启、本阶段未手动 respring，默认令牌未改。原始证据在忽略的 `acceptance/rollback-repair/`，不提交。
- **范围**：自动恢复原版服务及随后恢复最终完整服务已经实测通过；未把旧版本来没有的新接口列作回滚目标。深浅色、其他字号、VoiceOver、配置写入、安全模式、WLAN 反例与全工具矩阵仍待验。

## 16 真机验收续：实际回滚故障、恢复最终候选（2026-12-26）

- **实际回滚暴露未通过项**：最终候选与备份回滚包已先暂存到设备并核对 MD5；经认证 daemon `!dpkg` 安装回滚包后控制台失联，4322/8090 拒绝连接，旧插件命令转发不可用，等待后 daemon 仍不存在。SpringBoard 自然重建载入旧插件；确认旧插件只有本地只读及触摸/截图等能力。没有把这次操作记成安全回滚通过。
- **恢复最终候选**：用本地截图、触摸和 Filza URL 在设备定位准确的最终 `.deb`，Filza root 终端 `dpkg -i` 安装成功；odebugd 89707 重启，4321/4322/8090 恢复监听。首次状态读取仍失败、MCP remote=0，说明旧 SpringBoard 插件未更新；经一次 `!safe respring` 后 SpringBoard 89833，`status.read ok=true`、98 内部能力、operator_loaded、v1.0.203、age0.93 秒；认证 health ok、46=14+32、doctor 三项通过，截图显示正常主屏幕。
- **后续**：修回滚包的后处理/兼容性并重新实际验证自动恢复；继续深浅色、其他字号、VoiceOver、配置写入、安全模式及全工具矩阵。恢复不改源码或默认令牌；证据脱敏记录，原始截图与现场抓取仅保留忽略目录。

## 15 真机验收续：三语界面与语言恢复（2026-12-26，英文/繁体/简中已实机查看，矩阵继续）

- **发现与修复**：实际切到 English 后，根页英文副标题、`Available Features` 以及开关/链接说明发生截断。`ODSettingsCells.m` 为状态副标题及三列 caption 启用宽度自适应；开关与链接两行说明区 32→42 点，行高分别 66/64→76 点。`Settings/Resources/en.lproj/Localizable.strings` 将副标题精简为 `Debugging & phone control`、WLAN 说明精简为 `LAN ports 4321/4322/8090; token required`。只改英文显示，不动权限、默认令牌、协议或中文文案。
- **最终设备实测**：候选 SHA-256 `7dc5d201a7fe9482392e504fd49c515d70a80864ffde51c31bdc408927984af1`、22,151,908 字节，已装；仅结束/重开 Preferences 进程加载新 bundle。英文上下屏所有根页标题、指标、说明完整，无省略号；打开真实 `Runtime Logs` 页见 `Export`、实时报告正文和 `Clear Logs`。恢复简体中文为唯一首选后再次打开设置，运行中、40/46、已加载、WLAN 显示与较大行距均正常；odebugd 87435、SpringBoard 87823、Preferences 88055 存活，`status.read ok=true`。原始图存于忽略的 `acceptance/language/`，不入库。
- **繁体真机续验**：临时启用繁體中文首选，从“設定→插件”打开最终候选。上下两屏“動態除錯 · 操控手機／執行中／40/46／已載入”、各权限和所有链接说明完整，长句正常换行。点“執行日誌”见繁体标题、“匯出”“清理日誌”及实时报告；未触发导出/清理。恢复为唯一简体首选并删除临时繁體后，截图确认仅剩简体中文；odebugd87435、SpringBoard88659存活，`status.read ok=true`、98项、operator_loaded、v1.0.203、age2.56s。其他字号/深浅色/VoiceOver/配置与全工具矩阵仍待验，不宣告目标全部完成。
- **回归与余项**：`test_batch13_contract.py` 6 项定向及全量 `./test.sh` exit0（Python **397**、30 shell）。繁体验收仅追加脱敏文档，不改源码或真机包。

## 14 真机验收续：修复运行状态发布、分帧与设置页刷新（2026-12-26，真机链路已验，矩阵继续）

状态：继续批次13真机验收时，守护日志反复报告“内部响应缺少结束标记”，设置根页此前长期显示“0/46 可用／未知操作员”。已定位并修复跨进程状态发布与分帧问题，最终包重新安装并在真实设备上验证；日志、导航、旧实验备份保持有效，不宣告所有工具或外观已验完。

### 已完成

- **原始分帧先于 UTF-8 校验**：新增 `src/shared/ODByteLineBuffer.h/.m`，保留跨 `read` 的未完成字节，以 LF 切出完整帧后才解码；64 KiB 行上限、非法或超长帧单独诊断并继续处理后续帧。`TANDebugConsole` 用该缓冲处理命令，应答按实际长度写 UTF-8 并启用 `SO_NOSIGPIPE`；内部 `!__rpc` 回复只写线协议，不写普通控制台输出和 grep 缓存。旧实现对每次 4096 字节读取单独严格解码，中文跨分片时会丢掉整片及其换行，单线程监听器最终等不到完整命令；daemon 真机每轮只收到 88 字节欢迎语，手动重放有效请求立即得到完整回包，证实不是令牌或请求体无效。
- **SpringBoard 不再写运行状态偏好**：旧状态发布在监听线程调用 `CFPreferencesAppSynchronize`，真机虽落下文件却无应答，随后 4321 不再给新连接发欢迎语；不把后台异步写偏好或 `cfprefsd` 延迟恢复当修复。最终 `ODStatusSnapshot` 只保留模型和三态计算，删除 `ODStatusStore`；插件 `status.publish` 只补本进程紧凑能力 `{name,risk,available}` 并回传确认，不访问状态偏好。旧 plist 不再为运行依赖。
- **daemon 确认后发布内存快照**：`src/daemon/ODDaemonRPC.m` 每 5 秒用受互斥保护的本进程注册表向插件发布；只有 `ok=true` 且带合法 `payload.snapshot` 的确认才替换缓存，并记录最近失败原因。`status.read` 返回同一受锁保护快照，未就绪返回明确原因。插件确认快照时刷新 `updated_at`、`operator_loaded=true`、版本和合并后的能力。
- **Settings 异步读取并渲染**：`ODSettingsLogClient` 增加认证、请求 ID 关联与结构校验的 `status.read`；根页和能力页在后台队列取数，回主线程回填，generation 丢弃过期回调，下拉刷新仍可用。`ODSettingsStatus` 新增按传入快照与当前时间计算的接口，权限仍由设置自身三档开关映射到状态；没有业务开关改动。
- **真实设备闭环**：最终包安装后仅执行一次 `!safe respring`（05:38:28 +08），daemon PID 86575 持续存活，SpringBoard 85607→86694，Preferences 后为 86725。对 4322 的只读 `status.read` 在 05:38:42、48、54、05:40:16、05:41:14 全返回 `ok=true`；内部快照 98 个唯一能力条目（不是设置页 46 项目录）、`operator_loaded=true`、版本 `1.0.203`，观察到的 `updated_at` 连续推进；最后核对时快照年龄约 4.75 秒，低于 15 秒阈值。简中根页真实显示绿色“运行中”、40/46 可用、“已加载”手机操作员；查看/操作开启、系统关闭，读数与权限相符。等待超过 15 秒返回仍为运行中与 40/46；“全部功能”显示“屏幕与界面（14/14 可用）”与逐项“可用”。结束后 `doctor` 三项通过、4321/4322 正常、三个进程存活。
- **MCP 真机续验**：最终候选的 8090 实际响应未鉴权 401、鉴权 `/health` 200（OpenDebug 1.0.203，46 工具＝14 local＋32 remote）；JSON-RPC `ping`、`initialize`、`tools/list` 成功且 schema 为 object。经 `tools/call` 实际完成屏幕信息、前台 App、设备信息、剪贴板、截图五个只读调用（截图为可解码 430×932 JPEG）；再经 `tap_screen` 点击 `(62,78)` 返回成功，随后 MCP 截图可见设置从 OpenDebug 根页返回插件列表，odebugd 86575 存活。未改默认配置，其余工具与写入/重启矩阵保持未完成。
- **交付与测试**：新增 `tests/test_status_pipeline_contract.py` 5 项、`tests/test_byte_line_buffer.m/.sh` 原始字节分帧原生用例，并扩充 Settings 回环客户端与旧合同。最终全量 `./test.sh` exit 0：Python **396** 项、30 个主机 shell 脚本通过。未在本轮源码完成后重建测试后改写二进制；真机候选保持 22,152,628 字节，SHA-256 `032d6a0adf3b58ddabbc5743e9864550382d185d7554a7ca32b9bfb636071f47`，MD5 `510ebafd990864366eb31d0350dd4f18`。设备上传副本 MD5 相同，包内插件 SHA-256 `6830f88fbfaf269b14a4a8641707d20910a989f61e0c2181d58c47dbc404af07` 与活文件一致；Settings 与 daemon 经设备本地签名，哈希不等同包内成员，按新符号／字面量及真实 UI 核对加载内容。详细根因、范围和未完成矩阵见 [批次13真机验收报告](13-device-acceptance.md) 第 3 节。

### 未完成与继续

- 英文／繁体真机外观、系统语言切换、深浅色、动态字号、VoiceOver、iPad 分享 popover；其余配置写入、令牌/端口变更、重启后的监听、安全模式、WLAN 鉴权反例仍需逐项验收。
- 本轮验证状态聚合、根页和目录显示、发布持续刷新，以及 MCP 默认路径的目录、抽样调用和远程点击，不等同于 46 项工具逐一调用成功；其他旧内部调用点、写入配置、端口切换及重启行为未由此轮全部真机通过。FLEX 未接入，默认令牌未改，未整机重启。
- 后续继续选择尚未验收的链路做证据化检查；每项修复补离线回归、真机复验、文档与提交。本机原始日志与截图只在忽略目录，不提交。

## 13 真机验收首轮：修复 Settings 链接导航与重复箭头（2026-12-26，已被后续状态修复续接）

状态：用户明确要求“开始真机验收、继续”。批次 13 已完成原安装保护与回滚包准备，在指定设备上安装、检查并实测最终候选；首轮发现的两处界面问题已修复、重新构建安装并真机复验。其余语言／外观、配置写入及全量工具矩阵仍在后续验收中，不把本轮标为全部完成。

### 已完成

- **保护与安装**：改动前备份原设备安装文件并生成回滚包；升级后的 `dpkg-query` 为 `1.0.203_install ok installed`，最终安装的 Settings 二进制 MD5 与候选包成员一致。验收时的其他设备控制活动与旧悬浮诊断栏干扰已通过 PID、守护日志和截图区分；没有把它们归为候选崩溃。
- **根因一：链接无响应**：`Settings/ODSettingsRootController.m` 的自定义链接除设置 `target = self` 外还必须使用 `PSLinkCell`，并在 `tableView:didSelectRowAtIndexPath:` 中显式按 `detailControllerClass` 创建详情控制器、取消行选中并推入当前 `navigationController`；无详情类交回父类。仅添加 `target` 的第一轮中间包在真机仍不跳转，未当作通过。
- **根因二：双 chevron**：使用原生链接语义后 Preferences 也会添加 accessory。`Settings/ODSettingsCells.m` 的 `ODSettingsLinkCell` 在 `super` 刷新、配置自绘箭头后设置 `accessoryType = UITableViewCellAccessoryNone`、`accessoryView = nil`；最终包真机根页每个自绘链接只有一个箭头，返回和详情跳转正常。
- **日志页面真机实测**：最终安装包上实际打开简体中文根页、运行日志页并加载 daemon 日志尾部；点导出出现系统分享面板，最终包附件约 635 KB（路由修复中间包上约 1.1 MB）。在路由修复包上验证了清理确认、取消保持约 392 MB 不变、确认后自动刷新报告并弹“日志已清理”；随后 `wc -c` 为 log 2,854／out 0／err 2,638 字节，odebugd 与 Preferences 均存活。最终包保留相同日志模块，仅进一步去除原生 accessory。
- **测试与候选**：新增 `tests/test_batch13_contract.py` 4 项回归断言，更新旧批次合同以保留历史章节并允许当前顶部新批次。首轮导航修复候选 `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（已被批次14取代）：22,150,380 字节，SHA-256 `4cfc3d8cef170580303d36a2e879a5e5e10f2ae556f2ec8121b66934a649655a`，MD5 `dbced8a4bd3d6fcfac123505b3549f7d`；arm64 + arm64e。该包安装后守护进程正常重启，4321 `!screen`／HID 自检、4322 `!ps` 与 `doctor` 均通过；后续状态链路发现与最终候选见批次14。详细记录见 [批次13真机验收](13-device-acceptance.md)。

### 验证结果

- 定向：`python3 -m unittest tests.test_batch13_contract tests.test_batch12_contract tests.test_batch11_contract tests.test_batch7_contract` 通过。
- 全量：`./test.sh` exit 0，Python 391 项、30 个主机 shell 脚本通过（包含本轮文档与新合同）；`SKIP_TESTS=1 ./build.sh` exit 0，最终候选校验值与真机安装副本一致。
- 最终设备状态：已安装最终候选，odebugd 与 Preferences 存活，保留运行日志页打开；未实际执行整机回滚，保留已验收的新版本。

### 尚未做 / 下一批

- 英文／繁体中文真机外观、系统语言切换、深浅色、动态字号、VoiceOver、iPad 分享 popover 尚未完整验收。
- 令牌与端口修改、MCP 开关重启后的监听、调试目标选择、安全模式恢复、WLAN 鉴权正反例、46 项工具逐项验证尚未完整验收；首轮记录的 `0/46` 状态来源随后已在批次14定位并修复，实时显示与刷新已有真机证据。未接入 FLEX、未改默认令牌。后续重构仍在。

## 12 运行日志查看、导出与受管清理（2026-12-26，离线完成）

状态：离线测试通过；新增共享日志导出模块、daemon 协议扩展、设置页运行日志页、客户端、三语资源和宿主／合同测试，双架构安装包已构建并核验；未连接手机、未安装、未重载；FLEX 未接入，默认令牌仍为 `opendebug`。

### 已完成

- **共享导出层**：新增 `src/shared/ODLogExport.h/.m`。只管理同目录的 `odebugd.log`、`odebugd.out`、`odebugd.err`；每文件最多导出末尾 512 KiB，优先按 UTF-8 解码，整块解码失败时采用 Latin-1 回退以保留单字节文本，不抛异常；输出含 UTC 生成时间、上限与范围说明。读取使用 `lstat`、`O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC`、`fstat` 设备号／inode／普通文件复核，拒绝符号链接、硬链接（`st_nlink != 1`）、FIFO、目录及读取前换对象；上限校验避免超大或零上限。清理先整单预检全部受管路径，全部为单链接普通文件才逐项重新打开核对、`ftruncate(fd, 0)`、`fsync(fd)`，保留目录项，失败报告已处理数量与释放字节。
- **daemon 协议**：`src/daemon/ODDaemonIO.m` 的 `!log export` 经共享层生成报告并以既有结束标记回传；`!log clear` 经共享层清理后返回 `OK:` 清理数量、释放字节；原尾部查看与清空处理保持兼容，失败文本不冒充成功。根 Makefile 的 daemon 共享源通配已自动编入新模块，不需要第二套实现。
- **Settings 客户端**：新增 `Settings/ODSettingsLogClient.h/.m`，只连接 loopback `127.0.0.1:4322`；校验端口、正有限超时和令牌字符，发送精确的单行 `AUTH <令牌> !log export` 或 `AUTH <令牌> !log clear` 请求，8 MiB 响应上限、结束标记、拒绝／无效响应／超时分类，不泄露 AUTH 行。阻塞等待按截止时间计算，超长但有限的超时按 `poll(2)` 可表示的毫秒范围分段；分片到期后复核真实截止时间，避免把单次等待上限误判为总超时。
- **运行日志页**：新增 `Settings/ODSettingsLogsController.h/.m`，并接入 `ODSettingsRootController.m`。UIViewController 提供只读可选择等宽文本、导出按钮和破坏性确认的清理按钮；忙时防重入，网络在后台队列、UI 回主线并弱引用防悬挂；导出仅写已加载文本到 `NSTemporaryDirectory/OpenDebugLogExports` 的 UTF-8 文件并打开 `UIActivityViewController`；清理成功后重新读取；错误与状态文案使用本地化 API。
- **资源与测试**：三份 `Localizable.strings` 各补 19 项，现为各 243 个同键条目，英文无汉字且简繁有区分；新增 `tests/test_log_export.m/.sh`、`tests/test_settings_log_client.m/.sh`（真实 TCP loopback、分片 UTF-8、超时、拒绝、畸形响应等）与 `tests/test_batch12_contract.py`。Settings 编译与设备包内三语言资源需同时检查，宿主测试不能替代真机权限与实际分享面板验收。

### 验证结果

- 定向离线测试：`bash tests/test_log_export.sh` → `LOG_EXPORT_OK`；`bash tests/test_settings_log_client.sh` → `SETTINGS_LOG_CLIENT_OK`；`bash tests/test_settings_localization.sh` 与 `bash tests/test_settings_state.sh` 均通过。
- 全量 `./test.sh`：Python 386 项通过，30 个主机 shell 脚本全部通过；回环客户端测试额外覆盖 `DBL_MAX` 这类合法但超出单次 `poll` 毫秒范围的有限超时。
- `SKIP_TESTS=1 ./build.sh` exit 0；实际 deb 22,151,164 字节，SHA-256 `be2499572fb10e6081a0debcf13ac364651b9162b6733d27d53b6974d57935aa`；解包核验 `odebugd`、`OpenDebugSettings`、`ODebug.dylib` 均为 arm64 + arm64e，daemon 导出日志清理/导出共享符号，Settings 二进制保留新客户端与控制器类名，包内三语表各 243 项且与源表逐键一致，不含 `Root.plist`、`.DS_Store` 或 AppleDouble 文件。
- 文档：README、台账多语言行与批次12节、本进度文件、planning 三文件和快照索引；仅提交源码/资源/测试/文档，不提交本地产物。
- 未做／保留：未连接手机、未安装/重载，未做真机 daemon 文件权限、实际日志内容、清理持久效果、分享面板、外观与语言切换验收；未改 FLEX、默认令牌或凭据；超大动态调试文件与 `ODMCP.m` 继续拆分仍属后续。

## 11 Settings 多语言：英文、简体中文、繁体中文（2026-12-26，离线完成）

状态：离线测试通过；Settings 原生源码与资源、宿主测试、文档已变更并生成 `arm64 + arm64e` 安装包；未连接手机、未安装、未重载；FLEX 未接入，默认令牌仍为 `opendebug`。

### 已完成

- **三套完整资源**：新增 `Settings/Resources/en.lproj/Localizable.strings`、`Settings/Resources/zh-Hans.lproj/Localizable.strings`、`Settings/Resources/zh-Hant.lproj/Localizable.strings`。三表均为 UTF-8 OpenStep 字符串表，各 224 个同键条目，无重复键；简体保留设置页原始中文，繁体使用台湾／香港常见术语并保留命令示例，英文使用完整译文且除 `·`、`–`、`→` 外不含非 ASCII 字符。`%@`、`%ld`、`%lu` 等格式占位符逐键跨语言一致。
- **共享本地化加载器**：新增只依赖 Foundation 的 `Settings/ODSettingsLocalization.h/.m`，提供 `ODSettingsLocalized`、`ODSettingsLocalizedFormat`、`ODSettingsLocalization` 的 `supportedLanguages`、`currentLanguage`、`stringsForLanguage:`、`localizedStringForKey:`、`reset`。语言按明确覆盖或系统首选语言链解析，支持 `zh-Hans`、`zh-Hant`、`zh-TW`、`zh-HK`、`zh-MO` 及 `zh_CN`/`zh_TW` 等下划线形式；台湾、香港、澳门或显式 Hant 选繁体，其他中文选简体，非中文及未知语言回退英文。读取设置包资源目录并缓存；资源目录缺失、表缺失或损坏、缺键、空键时回退原字符串，保留无 `.lproj` 的既有宿主测试语义。
- **设置界面全面接线**：`ODSettingsCells` 统一本地化标题／副标题／值／状态／占位符、令牌显隐提示、端口标签、无障碍描述与可访问性格式；`ODSettingsRootController` 本地化分组标题与页脚、链接文案、WLAN 风险说明及确认／消息告警按钮；`ODSettingsCapabilitiesController` 本地化标题、搜索占位符、分组统计与空结果；`ODSettingsMCPController`、`ODSettingsTokenController` 本地化标题、保存按钮、多行说明、错误与成功告警；`ODSettingsHelpController` 本地化页面标题、所有章节、版本与关于正文，并在翻译后用实际文字量高；`ODSettingsStatus` 保存能力标题／摘要／组名原文，getter 动态查表，状态词、可用性、操作员、连接方式、MCP 摘要、令牌遮罩与应用注入摘要一并本地化。工具名、协议关键字、端口、偏好键和令牌值不翻译。
- **打包与资源生命周期**：`Settings/Makefile` 把本地化模块加入双语构建，并在 stage 后将 `Resources/*.lproj` 复制进 `OpenDebugSettings.bundle`；既有退役 `Root.plist` 清理和 `.DS_Store` 清理保持。Theos 打包将三张表转成 Apple 二进制属性列表，三张均逐键语义等于源表。`tests/test_settings_state.sh` 同步链接本地化模块。
- **测试与合同**：新增 `tests/test_settings_localization.m/.sh`，真实编译并运行设置页源码，验证三语加载与动态状态、下划线地区映射、首选语言链、缺失/损坏资源与空键回退、格式化占位符、切回默认及缓存重置；新增 `tests/test_batch11_contract.py`（11 项），验证三表键集合、简繁差异、英文无中文与格式一致、Foundation-only 实现、各界面接线、帮助先翻译后量高、动态目录 getter、Makefile/staging 及文档状态。宿主合同还发现能力统计格式调用缺失右括号，已修复并通过完整 Theos 双架构编译。

### 验证结果

- `bash tests/test_settings_localization.sh`：设置页多语言加载、回退、格式化与动态状态测试通过；`bash tests/test_settings_state.sh`：既有设置页状态/目录/三态测试通过。
- 全量 `./test.sh` exit 0：Python 379 项通过（新增 11 项）；28 个主机 shell 脚本全部通过（新增本地化原生测试），既有 MCP、偏好、AX、OCR、进程、文件、日志、安装与设置测试无回归。
- `SKIP_TESTS=1 ./build.sh` exit 0：离线生成 `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`，实测 22,135,356 字节，SHA-256 `75cec86909fed4730a203bdf36b8ca28401ad52efb6d347f86e1809208543448`。
- `dpkg-deb -c` 与解包核验：`OpenDebugSettings.bundle` 含 `en.lproj/Localizable.strings`、`zh-Hans.lproj/Localizable.strings`、`zh-Hant.lproj/Localizable.strings`，解包后的二进制表以 `plistlib` 读取分别与源表 224 项完全一致；设置二进制 `lipo -archs` 为 `arm64 arm64e`；包内 `OpenDebugSettings.bundle/Root.plist` 与 `.DS_Store` 条目数均为 0。未安装到任何手机。

### 尚未做 / 下一批

- 真机验收：在 iOS 设置中检查三套语言、区域回退、英文长文换行、动态类型字号、浅深色、VoiceOver、切换系统语言及辅助功能；本轮无设备连接、安装或重载。
- 重构方案 v3 主干剩余：真机回归与验收、日志导出/清理界面、`ODMCP.m`（791 行）进一步拆分为薄协议入口、三个动态调试文件超过 800 行；FLEX 为可选扩展未接入。本批完成的是设置界面的静态／动态文案本地化，不把真机外观验收或其余剩余项标为完成。

## 10 证据导出可靠性加固：防复用、SHA-256 封存、ZIP 自检与原子发布（2026-12-26，离线完成）

状态：离线测试通过；仅主机端 Python 标准库工具与测试、文档变更（`src/` 与原生二进制无变化，沿用批次9的 deb 产物 `12f20443…64b4d6`）；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **证据目录防复用**：`EvidenceRecorder` 初始化时只接受不存在的目录（创建）或空目录；目的路径为非空目录或普通文件时直接报错，不写入、不覆盖任何已有证据。封存后拒绝继续追加命令、添加检查、修改身份、写截图或重复封存。
- **内容封存清单**：`finalize()` 在写完 `results/results.json` 与日志后，计算 `results/`、`logs/`、`screenshots/` 下全部受管文件的字节数与 SHA-256，原子写出 `integrity/checksums.json`，并在 `manifest.json` 的 `groups.integrity` 登记清单自身哈希与条目数；校验时同时比对目录内清单与 manifest 登记值，可发现清单或 manifest 的篡改。
- **事后校验**：新增 `verify_evidence_directory`、`verify_evidence_zip`、`verify_evidence` 与 CLI `python3 tools/odebug_evidence.py verify <证据目录或 ZIP>`；校验列出缺失文件、未登记文件、大小/哈希变化、符号链接、越界路径与清单不一致，通过时打印“证据完整性校验通过”返回 0，发现问题以非零退出。
- **ZIP 自检与原子发布**：`export_zip` 先校验已封存目录，再写入同目录临时 ZIP 并调用 `verify_evidence_zip` 自检全部受管条目，通过后 `os.replace` 原子替换目标文件；源目录被改动、自检失败或磁盘写入失败时清理临时文件并返回非零，已有旧压缩包不受影响。
- **客户端退出码**：`odebug_mobile.py` 的 `_finalize_evidence` 在证据写入或打包失败时返回非零并将错误透传到进程退出码，不再被命令成功结果掩盖。
- **文档与合同**：更新 `README.md` 5.6 节、`tools/README.md`、`docs/merge/01-tool-ledger.md` 批次8/9 行状态与 `## 7. 批次10 说明`；新增 `tests/test_evidence_integrity.py`（9 项：非空目录拒绝、封存后拒绝修改、内容/缺失/多文件/符号链接/清单篡改、归档条目篡改、源目录被改动保留旧包、替换失败清理临时文件、CLI 非零传播）与 `tests/test_batch10_contract.py`（7 项）；更新 `tests/test_batch8_contract.py`、`tests/test_batch9_contract.py` 状态断言。

### 验证结果

- 定向 `python3 -m unittest tests.test_evidence_integrity tests.test_batch10_contract tests.test_batch8_contract tests.test_batch9_contract tests.test_odebug_evidence tests.test_odebug_mobile`：54 项通过。
- 全量 `./test.sh` exit 0：Python 368 项通过；27 个主机 shell 测试全部通过（含 `MCP_ADAPTER_OK`、`MCP_TRANSFER_OK`、`PREFERENCES_OK`、AX 155、OCR 115/34、daemon process 49/file 56/log 81/install 111）。
- `python3 tools/odebug_mobile.py doctor --help` 输出中文分组帮助。`python3 tools/odebug_evidence.py verify` 无参数时输出用法并以状态 2 退出（符合合同测试）。
- 本批只改 `tools/odebug_evidence.py`、`tools/odebug_mobile.py`、测试与文档；已提交的原生 deb（批次9）保持不变。

### 尚未做 / 下一批

- 真机验收：`doctor`、`text`/`key` 输入、证据包采集与事后 `verify` 实机走查；留待后续确认。
- 重构方案 v3 主干剩余：真机回归与验收、多语言资源（en/zh-Hans/zh-Hant）、日志导出/清理界面、`ODMCP.m`（791 行）进一步拆分为薄协议入口、三个动态调试文件超过 800 行；FLEX 为可选扩展未接入。

## 9 旧控制台输入命令与重复实现清理（2026-12-26，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。本批是重构方案 v3 的收尾补强：补齐 4321 控制台缺失的文本/按键输入，并删掉插件侧已收敛的重复命令实现。

### 已完成

- **4321 控制台输入命令**：`src/plugin/ODConsoleInput.m` 新增 `tan_cmd_text`（`!text <文本>`，别名 `!type`）与 `tan_cmd_key`（`!key <按键名>`）。只做前缀解析、空参数用法提示和旧式中文结果打印；注入动作经 `ODConsoleRunInputCapability` 构造 `ODRequest`（`entry:ODEntryConsole`、timeout 15s）交给 `ODRouter` 的 `input_text` / `press_key` 能力处理函数，与 MCP 共用同一实现，不直接调用 HID 管理器，不新增注入路径。`ODEntryConsole` 按令牌信任，不受三档开关影响。
- **帮助与登记**：`ODConsoleInternal.h` 声明两个处理函数；`TANDebugConsole.m` 在 `ODPluginForwardCanonicalCommand` 之后、`tan_cmd_notify` 之前分派，并在 `tan_helpText` 增加两行中文说明；`ODConsoleCapabilities.m` 为 `!text`/`!type`/`!key` 各加一条 `OD_LEGACY` 薄壳（名字唯一）。
- **删除重复实现**：`ODConsoleInspect.m` 中已无调用方的 `tan_cmd_safe/ps/ls/cat/sys`，`ODConsoleRuntime.m` 的 `tan_listProcesses` 及头文件声明一并删除（`ODConsoleRuntime.m` 286→245 行）。进程列表唯一实现为 odebugd `allProcs`；4321 的 `!ps/!ls/!cat/!sys/!plist/!safe` 继续由 `ODPluginForwardCanonicalCommand` → `ODPluginRPC.m` → 4322 原样转发，观察类命令 `tan_cmd_vc/front/vcapp/class/inheritance/ivars/process` 保留。
- **电脑端**：`tools/odebug_mobile.py` 新增 `text <文本>` 与 `key <按键名>` 子命令：`text` 保留首尾空格与中文、拒绝 `\r`/`\n`/NUL；`key` 复用 `require_line_value` 拒绝空白；两者输出 4321 中文响应，`✅` 开头返回 0，否则返回 1。docstring 与 `--help` 均为中文。
- **文档**：`README.md` 控制台命令表与 5.6 客户端子命令表各加两行；`tools/README.md` 同步；`docs/merge/01-tool-ledger.md` 旧控制台行改为 `进行中` 并追加“## 6. 批次9 说明（2026-12-26）”。

### 验证结果

- `python3 -m unittest tests.test_batch9_contract tests.test_odebug_mobile tests.test_batch8_contract tests.test_debug_console_process_listing tests.test_refactor_contract_1c`：34 项通过。
- 全量 `./test.sh` exit 0：Python 350 项通过（新增 `tests/test_batch9_contract.py` 8 项、`tests/test_odebug_mobile.py` 新增 2 项），27 个主机 shell 脚本全部通过（含 `MCP_ADAPTER_OK`、`MCP_TRANSFER_OK`、`PREFERENCES_OK`、AX 155、OCR 115/34、daemon process 49/file 56/log 81/install 111）。
- `SKIP_TESTS=1 ./build.sh` exit 0：deb 22123984 字节，SHA-256 `12f2044394ecbd63181a68a6128c577e17d11b518bedfdc29ffa797ead64b4d6`；已移除 staging 中退役的 `OpenDebugSettings.bundle/Root.plist`。包内 `ODebug.dylib` 1237520 字节 arm64+arm64e，`nm -gU` 含 `_tan_cmd_text`/`_tan_cmd_key` 且不再含 `_tan_cmd_safe/_tan_cmd_ps/_tan_cmd_ls/_tan_cmd_cat/_tan_cmd_sys/_tan_listProcesses`，UTF-16LE 字面量含新中文提示；`odebugd` 921616 双架构、`OpenDebugSettings` 463312 双架构、`odebug-logreader` 70912 含 `com.apple.private.logging.stream`、`odebug-ocr-worker` 13633856 含 `odebug.ocr-worker`；无 `.DS_Store` 与旧 `Root.plist`。

### 尚未做 / 下一批

- 真机验证 `!text`（中文/emoji/空格）、`!key`（home/enter/delete/volumeUp 等按键名）与焦点输入，以及 `odebug_mobile.py text/key` 在 4321 的实测；留待后续确认。
- 重构方案 v3 主干剩余：真机回归与验收（安装/升级/回退、浅深色与设备尺寸）、多语言资源（en/zh-Hans/zh-Hant，`Settings/Resources` 目前仅英文 Info.plist、无 `.lproj`）、日志导出/清理界面、`ODMCP.m`（791 行）进一步拆分为薄协议入口、三个动态调试文件（`TANReverseEvidence.m` 1450、`TANHookConsole.m` 1226、`TANFunctionTrace.m` 871）超过 800 行；FLEX 为可选扩展未接入。

## 8 电脑端中文帮助、连接检查与分组证据导出（2026-12-26，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。电脑端工具只在仓库 `tools/` 中，不随 deb 安装，本批未改原生源码，deb 内二进制与批次 7 相同。

### 已完成

- **分组证据模块**：新增 `tools/odebug_evidence.py`（仅 Python 3 标准库）。`EvidenceRecorder` 在 `--evidence-dir` 下固定写入 `manifest.json`（`groups.identity/results/logs/screenshots`）、`results/results.json`（退出码、检查项、命令列表）、`results/commands.jsonl`、`logs/console.log`、`logs/daemon.log`、`screenshots/NNN-<标签>.jpg`；`export_zip()` 在本轮 `finalize()` 后打包整个目录。`scrub_text()` 把 `AUTH <令牌>` 前缀与独立出现的令牌串替换为 `***`（不误伤 `security` 这类含令牌子串的单词），`manifest.json` 的 `token_included` 恒为 `false`。
- **主机客户端接入**：`tools/odebug_mobile.py` 的 `MobileClient` 接受可选 `recorder`；每次 4321/4322 交换在 `finally` 中记录（通道、命令、脱敏响应、耗时、成功/失败与错误）；`screenshot(device_path, label=None)` 把取回的截图同时存入证据目录；`--verify` 的前后两张截图分别标为 `before`/`after`，并写入 `screen_changed` 检查项；HID 命令未被接受时记录失败检查并跳过对比。
- **新增 `doctor` 只读连接检查**：顺序探测 4321 `!screen`（`interactionAllowed=`）、4321 `!hid status`（`touchscreenService=` 与 `senderID=`）、4322 `!ps odebugd`（`odebugd`）；逐项输出中文 `[通过]/[失败]` 与结论，全部通过返回 0，否则返回 1。只读，不点击、不注入、不修改手机状态；有证据目录时把三项检查与屏幕/HID 契约行、守护进程在线状态写入证据包。
- **全局证据选项**：`--evidence-dir <目录>` 与 `--evidence-zip <文件.zip>`（后者必须同时给出前者）；无论命令成功、失败或抛错，`main` 都在 `finally` 中 `finalize` 并打印证据目录/压缩包路径。
- **全中文帮助**：`build_parser()` 改为中文描述、子命令说明、参数说明、中文分组标题与“用法：”前缀（自定义 `_ChineseArgumentParser`），新增 `--help` 中文提示与常用示例；子命令名称、参数顺序与默认值不变。
- **兼容性**：`smoke` 输出、`before:`/`after:`/`verify: screen changed=`、`OK: screenshot saved`、`OK: saved` 等旧格式与退出码语义保持不变，旧脚本可继续解析。
- 文档：`README.md` 5.6 节新增 `doctor` 行、中文帮助说明、分组证据表与脱敏说明；`tools/README.md` 增列 `odebug_evidence.py` 与新增功能；`docs/merge/01-tool-ledger.md` 第 3 节电脑工具行改为 `进行中` 并新增“批次8 说明”。

### 验证结果

- `python3 -m unittest tests.test_odebug_evidence tests.test_odebug_mobile` → 19 项通过（证据模块 13 项：脱敏边界、证据目录与 zip 内容、无令牌扫描、导出自身排除、doctor 成功/失败、tap `--verify` 画面变化与未变化、`--evidence-zip` 缺目录报错、中文帮助；原有 mobile 6 项全部保持通过）。
- `python3 -m unittest tests.test_batch8_contract` → 9 项通过：仅标准库、脱敏与 `token_included=false`、客户端接线、`main` 的 `finally` 收尾、`doctor` 只读与中文输出、中文帮助与兼容输出、README/tools/README 文档、台账状态与批次8说明、宿主测试覆盖。
- 离线测试用回环 `ScriptedDevice` 假设备（不连真机）验证了 AUTH 前缀、命令编排、截图 base64 解码、证据落盘与 zip 打包；对证据目录与 zip 内每个文件做了令牌字节扫描，均无命中。
- 全量 `./test.sh` exit 0：Python **340 项全部通过**；27 个 `tests/test_*.sh` 主机脚本全部通过（含 `MCP_ADAPTER_OK`、`MCP_TRANSFER_OK`、`PREFERENCES_OK` 等）。
- `SKIP_TESTS=1 ./build.sh` exit 0：`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` 22120544 字节，SHA-256 `afd125c2247b4195ca5e324c8a0c4e78244f408719885c4cc454ec1e4d06e47c`；包内 `odebugd` 921616、`ODebug.dylib` 1254224、`OpenDebugSettings` 463312、`odebug-ocr-worker` 13633856、`odebug-logreader` 70912（均与批次7一致）；电脑端工具不在 deb 内。

### 尚未做

- 真机 `doctor`、`--verify` 与证据包验收留待后续确认。
- 控制台暂无独立 HID 文本输入命令，电脑端“输入”子命令待插件侧接入后补。
- 多语言 `.lproj` 资源（en/zh-Hans/zh-Hant）尚未迁移；旧控制台 `odebug.sh` 保留为高级入口。

## 7 统一偏好与 MCP 服务配置（2026-12-26，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **统一偏好解析**：新增 `src/shared/ODPreferences.h/.m`（daemon 自动编入、设置页共用）。偏好域沿用 `com.tanyou.opendebug.settings`；`mcpEnabled`（缺失/无法识别默认开启，保持升级前行为）、`mcpPort`（默认 8090，允许 1024–65535 的整数，NSNumber 须整值，NSString 须纯十进制数字；非法值标记 invalid 并回退 8090）。令牌沿用既有 `debugAuthToken`（默认 `opendebug` 不改、不读不写）；WLAN 访问沿用既有 `debugBindAll`（等价旧 `localOnly` 取反）。`debugLoggingEnabled` 未迁入：OpenDebug 日志常开，是排错与证据链的基础。
- **守护进程读取偏好**：`src/daemon/ODDaemonMCP.m` 的 `ODDaemonMCPPreferences()` 依次读取 jbroot 前缀与真实路径下的偏好 plist；`ODDaemonStartMCP()` 先看 `mcpEnabled`，关闭时记录“MCP 服务已按设置关闭”并直接返回 NO（不建监听）；端口由 `ODPreferencesMCPServicePort` 解析，非法值写日志“已回退默认端口 8090”，再写入 `ODMCPConfiguration.port`；启动/失败日志显示实际端口。绑定地址仍由 `gBindAny` 决定（默认仅回环）。
- **端口错误信息不再写死**：`src/daemon/ODMCP.m` 的绑定失败文案改为 `绑定端口 %u 失败 (errno=%d)`（使用配置端口）。
- **4321 与守护进程同一道 WLAN 边界**：`src/plugin/TANDebugConsole.m` 在 `debugBindAll=1` 时检查令牌，若仍是出厂默认 `opendebug` 则强制 `bindAll = NO` 并记录“4321 已降级为仅回环”。此前只有 odebugd 4322/MCP 做此降级，插件 4321 仍会对外监听。
- **设置页「MCP 服务」页**：新增 `Settings/ODSettingsMCPController.h/.m`（PSListController）：开关“启用 MCP 服务”（默认开，写 `mcpEnabled`）；端口输入格 + 导航栏“保存”，校验 1024–65535 后写 `mcpPort`，非法输入提示“端口无效”且不改动；页脚说明需重启 odebugd 生效、不影响 4321/4322。`Settings/ODSettingsCells.h/.m` 新增 `ODSettingsPortCell`（右对齐数字键盘输入框）。`Settings/ODSettingsRootController.m` 在“连接与调试”组新增“MCP 服务”链接（值 `mcpServiceSummary`：`开启 · 8090` / `已关闭`），WLAN 副标题改为 4321/4322/8090，开启确认在默认令牌下追加“WLAN 直连不会生效”的提示。`Settings/ODSettingsStatus.h/.m` 增加 MCP 键宏（与 `ODPreferences` 同一定义）、`integerValueForKey:defaultValue:`、`setIntegerValue:forKey:`、`mcpPort`、`mcpServiceSummary`。
- **帮助页**：`Settings/ODSettingsHelpController.m` 的“脚本与 MCP”“8090 · MCP”“8090 提示端口被占用”三条更新为可在「MCP 服务」页改端口/关闭、重启 odebugd 生效、默认令牌下不会监听局域网。
- `Settings/Makefile` 与 `tests/test_settings_state.sh` 加入 `ODSettingsMCPController.m`、`src/shared/ODPreferences.m`。无新增第三方代码、无新权限声明；默认令牌仍为 `opendebug`。

### 验证结果

- `bash tests/test_preferences.sh` → `PREFERENCES_OK`：默认值、布尔/字符串开关、数字与字符串端口、边界 1024/65535、非法值（越界/小数/布尔/非数字/负数/字典/数组）回退 8090 并置 invalid、NULL 指针安全。
- `tests/test_batch7_contract.py`（6 项）：共享键与边界常量、daemon 启动读取/关闭/回退文案、插件默认令牌降级顺序、设置页 MCP 页与端口格、帮助/状态辅助方法、台账偏好键行。
- `tests/test_refactor_contract_1d.py` 更新：端口断言由“写死 8090”改为“读取 `ODPreferencesMCPServicePort` 并赋给配置”。
- 全量 `./test.sh`：Python **318 项全部通过**；27 个主机脚本全部通过（含 `PREFERENCES_OK`、`MCP_ADAPTER_OK`、`MCP_TRANSFER_OK`、设置页状态测试）。
- `SKIP_TESTS=1 ./build.sh` 成功：`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` **22120868 字节**，SHA-256 `1018b8eb493e699d8ec92d41cd8c7803c01d805b6272a220ab263a58daae041b`。包内核对：`odebugd` 921616 字节 arm64+arm64e，含 `_ODPreferencesMCPServiceEnabled/_ODPreferencesMCPServicePort/_ODPreferencesPortIsValid` 与“MCP 服务已按设置关闭”“已回退默认端口”“绑定端口 %u 失败”文案；`ODebug.dylib` 1254224 字节 arm64+arm64e，含“4321 已降级为仅回环”；`OpenDebugSettings` 463312 字节 arm64+arm64e，含 `ODSettingsMCPController`、`ODSettingsPortCell` 与“MCP 服务”“端口无效”“重启 odebugd 后 MCP 将使用新端口”文案。
- 仅生成构建产物，未安装到手机。

### 尚未做 / 下一批

- 真机验收：设置页改端口/关闭后重启 odebugd，确认新端口监听、关闭后不监听、非法值回退 8090、端口占用日志；WLAN 自定义令牌下 4321/4322/8090 监听局域网，默认令牌下三者均仅回环。
- 偏好/开关/端口修改目前需重启 odebugd 生效（设置页已写明），运行时热重载未做。
- `debugLoggingEnabled` 未迁入；多语言资源（en/zh-Hans/zh-Hant）、电脑工具中文帮助与分组证据导出、日志导出/清理、FLEX 接入仍未做。

## 6 MCP 大文件上传/下载流式端点（2026-12-26，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **两个 HTTP 端点（台账批次 6）**：`POST /upload_file`、`GET /download_file?path=` 由 `odebugd` 的 MCP 适配器处理，线协议与旧 ios-mcp 对齐，仍走同一 Bearer 令牌鉴权与连接级 `Connection: close`。
- `src/daemon/ODMCPTransfer.h/.m`：新增独立传输模块，全程流式、不把文件读入内存。上传：头解析完成后立即把已读到的多余字节作为 `leftover` 交给传输层，先写入再以 64 KiB 分块 `recv` 边收边写，`Content-Length` 必填且上限 500 MiB，支持 `Expect: 100-continue`，写 `<上传目录>/<uuid>-<清洗后文件名>`（`O_CREAT|O_EXCL`，0644），任何失败删除半成品；上传目录默认 `/var/mobile/Library/Caches/com.tanyou.opendebug/uploads`，可用 `ODEBUG_MCP_UPLOAD_DIR` 覆盖；返回 `{path,filename,size}`。下载：`path` 必填且须绝对路径、不含 NUL，按越狱根前缀解析，仅允许普通文件（先 `stat` 预检防 FIFO 阻塞，再 `O_RDONLY|O_NONBLOCK` 打开并 `fstat` 复核），64 KiB 分块边读边写 socket，文件名经清洗后写入 `Content-Disposition` 防响应头注入，附 `Content-Length`、`Cache-Control: no-store`。方法不符返回 405 + `Allow`；`multipart/form-data` 返回 415 并提示用 `curl --data-binary @file`；`Transfer-Encoding: chunked` 返回 400。
- `src/daemon/ODMCP.m`（791 行，仍 ≤800）：`ODMCPReadRequest` 为上传请求提前返回并输出 `leftover`，避免把大请求体读入 4 MiB 缓冲；`/upload_file`、`/download_file` 在鉴权后交给 `ODMCPHandleTransfer`；原 HTTP 回复辅助函数 `ODMCPWriteResponse`/`ODMCPReplyText`/`ODMCPReplyJSON` 迁入 `ODMCPTransfer.m` 并在头文件声明。连接线程在关闭前先 `shutdown(SHUT_WR)` 并短暂丢弃未读请求体，避免带未读数据 `close` 触发 RST 导致客户端丢失错误响应体。
- 无新增第三方代码、无新权限声明、无新偏好键；许可文档不变。

### 验证结果

- `tests/test_mcp_transfer.sh`（宿主离线、回环端口 + 真实 TCP）：`MCP_TRANSFER_OK`。覆盖：鉴权 401 不留文件、405+Allow、multipart 415、chunked 400、缺/零/非法 `Content-Length` 400/411、超 500 MiB 413；小文件含 NUL 字节一致；`?filename=` 百分号解码与 `X-Filename` 优先、路径穿越清洗与默认名；5 MiB+123 字节大文件上传一致；头与 1 MiB 请求体一次到达的 leftover 路径；`Expect: 100-continue` 握手；声明 4096 只发 100 字节的截断上传返回 400 且无残留文件；2 MiB+321 与 6 MiB+7 下载逐字节一致、响应头与 UTF-8 文件名；缺失/空/相对路径 400、不存在/目录/FIFO/不可读 404 且 FIFO 不阻塞；恶意文件名不产生额外响应头；`gJbroot` 前缀解析命中与回落。
- `tests/test_mcp_adapter.sh`：`MCP_ADAPTER_OK`（回归，编译链加入 `ODMCPTransfer.m`）。
- `tests/test_batch6_contract.py`（10 项）：模块与测试存在、`ODMCP.m` ≤800、接线、回复函数迁移、流式不变量（禁整文件读取 API、64 KiB 分块、500 MiB 上限）、上传安全与错误文案、下载路径与头控制、宿主测试场景 marker、台账状态、daemon 构建收录。
- 全量 `./test.sh`：Python 312 项全部通过；26 个主机脚本全部通过。
- `SKIP_TESTS=1 ./build.sh`：成功；`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` 22120540 字节，SHA-256 `540062c563b424a62d3b40ba6cb42f9fb3e134d460f55d2588153b29476f551d`。解包核对：`/usr/bin/odebugd` 904384 字节（arm64 + arm64e，含 `_ODMCPHandleTransfer`、`_ODMCPWriteResponse` 符号及上传错误文案）、`ODebug.dylib` 1237008 字节（arm64 + arm64e）、`/usr/libexec/odebug-ocr-worker` 13633856 字节（arm64）、`/usr/bin/odebug-logreader` 70912 字节（arm64）。
- 仅生成构建产物，未安装到手机。

### 尚未做 / 下一批

- 真机验收：经 8090 用真实大文件（≥100 MiB）验证上传/下载字节一致、内存占用稳定、超时与取消、认证失败不留文件、`Expect: 100-continue` 客户端行为、越狱根路径解析；需另行确认。
- 旧实现中锁屏/无交互时对安装、卸载、上传、下载的 403 守卫，新架构暂无对应接口，本批未加。
- 其余批次 5 真机验收项、偏好键合并、FLEX 接入保持未动；默认令牌保持 `opendebug`。

## 5 系统命令、文件、安装与日志（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **9 项工具（台账批次 5）**：`run_command`、`install_app`、`uninstall_app`、`list_dir`、`read_file`、`write_file`、`get_syslog`、`get_crash_logs`、`read_crash_log` 全部由 daemon 侧 `ODDaemonSystemCapabilities` 注册（风险档位：run_command/install_app/uninstall_app/write_file 为 `system`，其余为 `view`），参数 schema 与旧 MCP 对齐；旧 `ODDaemonCapabilities.m` 中的占位/重复注册已移除，46 项工具无重名。
- `src/daemon/ODDaemonProcessRunner.h/.m`：`posix_spawn` 直启（不经 shell，stdin `/dev/null`、stdout/stderr 合并单管道、`CLOEXEC`），按越狱前缀解析可执行文件并构造 `PATH`/`DYLD_*` 环境；非阻塞 `poll` 边读边判超时/取消，超时或取消 `SIGKILL` 并 `waitpid`；输出硬上限 512 KiB（截断标记），退出码/信号/耗时/超时/取消状态结构化返回；`ODResolvedJailbreakPath` 与 `ODJailbreakEnvironment` 供各服务复用。
- `src/daemon/ODDaemonFileService.h/.m`：`listDirectoryAtPath` 返回类型/大小/mode/mtime/软链目标（按名称排序）；`readFileAtPath:maxBytes:binary:` 文本/二进制自动判定与 base64 回退，默认 512 KiB、硬上限 4 MiB（超限截断并置 `truncated`），UTF-8 截断不拆多字节字符；`writeFileAtPath:content:encoding:` 支持 UTF-8/base64（忽略空白）与原子写入，返回字节数。
- `src/daemon/ODDaemonLogService.h/.m`：`syslogWithProcess:level:lastSeconds:maxLines:error:` 以子进程调用 `odebug-logreader`，逐行解析 NDJSON 条目/`_summary`/`_error`，上限 60 s、5000 行、4 MiB 输出；`crashLogsForBundleId:limit:error:` 扫描 `CrashReporter`/`Retired` 目录（越狱前缀解析），`.ips/.crash` 大小写不敏感、bundle 前缀过滤、inode 去重、按时间倒序、limit 截断并报告 `total_matched`/`directory_status`/`file_errors`/`partial`；`crashLogContentAtPath:error:` 读取 UTF-8 文本。
- `src/daemon/ODDaemonInstallService.h/.m`：DEB 走 `dpkg -i/-r/-s`（暂存到私有目录、权限与包名白名单校验 `ODInstallPackageIDIsSafe`、180 s 超时、512 KiB 输出），安装/卸载成功后经 `killall -9 SpringBoard` 延迟 0.8 s 调度重启（可关闭）；IPA/TIPA 走系统 `appinst`，回退 `LSApplicationWorkspace installApplication:withOptions:error:`（`PackageType=Customer`）；`uninstallBundleIdentifier` 走 `LSApplicationWorkspace uninstallApplication:withOptions:` 并轮询确认，未安装时回退 `dpkg -r`；不包含 fakesign/ldid/codesign/AMFI 绕过逻辑。
- `logreader/`：迁入并改名 `odebug-logreader`（arm64，`/usr/bin`，entitlements 含 `com.apple.private.logging.stream`/`com.apple.diagnosticd.stream`/`com.apple.private.logging.diagnostic` 等）；`tools/stage_logreader.sh` 按需构建并安装。
- `src/daemon/ODMCP.m`：七个结构化工具（除 `install_app`/`uninstall_app` 保持纯文本）在 MCP `structuredContent` 协议门控下返回 `content` 文本镜像 + `structuredContent` 对象；`2025-03-26` 旧协议只回文本；大于 16 KiB 的响应省略文本镜像并提示结构化结果字节数；`isError` 透传。
- 打包修复：`tools/stage_ocr_worker.sh` 与 `tools/stage_logreader.sh` 改为安装 Theos 签名后的最终产物 `.theos/obj/<name>`，不再复制 `.theos/obj/arm64/` 下未签名中间文件；批次 4 的 OCR worker entitlements 因此也首次正确进入 deb。

### 验证结果

- `tests/test_daemon_process_runner.sh`：49 checks passed（echo/合并 stderr/退出码/信号/超时/取消/预取消/截断/非 UTF-8 字节/环境覆盖/缺失可执行文件/jbroot 解析）。
- `tests/test_daemon_file_service.sh`：56 checks passed（list/read/write、二进制与 UTF-8 截断、4 MiB 上限、base64、错误路径）。
- `tests/test_daemon_log_service.sh`：81 checks passed（假 helper NDJSON 与错误/截断/超时/退出码、crash 扫描/去重/排序/limit/目录状态/jbroot 解析）。
- `tests/test_daemon_install_service.sh`：111 checks passed（包名白名单、DEB 安装/卸载/状态核验、IPA appinst 与 LSApplicationWorkspace 回退、SpringBoard 重启调度、错误透传）。
- `tests/test_batch5_contract.py`（10 项）：批次 5 九项唯一注册且仅在 daemon、旧注册移除、schema 对照、handlers 接线与错误文案、MCP structuredContent 门控、runner/file/log/install 安全不变量、宿主测试无设备依赖。
- 全量 `./test.sh`：Python 303 项全部通过；25 个主机脚本全部通过，结束输出“离线测试全部通过”。
- `SKIP_TESTS=1 ./build.sh`：arm64/arm64e `ODebug.dylib`（1237008 字节）与 `odebugd`（903936 字节，含批次 5 符号与文案）构建成功；`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（22115052 字节，SHA-256 `2eafa4b99ea76d81af557ed9a08308b7e5266e8d5f1a5809b1a27960e3c55d37`）。解包核对：`/usr/bin/odebug-logreader` arm64 70912 字节、`/usr/libexec/odebug-ocr-worker` arm64 13633856 字节，两者 `ldid -e` 均含预期 entitlements；包内无 `.DS_Store`。
- 仅生成构建产物，未安装到手机。

### 尚未做 / 下一批

- 真机验收：命令执行/超时/取消、DEB 与 IPA 安装卸载、文件读写、`odebug-logreader` 活日志采集（需诊断权限生效）、崩溃日志扫描、MCP `structuredContent` 与 8090 全链路；需另行确认。
- `/upload_file`、`/download_file` 流式端点与偏好键合并尚未开始。
- FLEX 未接入；默认令牌保持 `opendebug`。

## 4 OCR 屏幕识字与屏幕描述（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **2 项工具（台账批次 4）**：`ocr_screen`、`describe_screen` 注册到统一能力表，风险档位均为 `view`，参数 schema 与旧 MCP 合同对齐（`ocr_screen`: engine/languages/min_confidence/region/fast；`describe_screen`: include_screenshot/include_ocr/engine/clickable_only）。
- `ocr-worker/`：独立进程 `odebug-ocr-worker`（arm64，13.4 MB）承载全部推理，插件宿主不链接 Vision/Paddle 头文件。`main.mm` 使用 4 字节大端长度 + JSON 帧、32 MB 请求 / 1 MB 响应上限、60 s 空闲退出、512 MB phys_footprint 看门狗（`_exit(75)`），按 `engine` 分派 `paddleocr`（默认）或 `vision`，单引擎失败不回退到另一引擎。
- `ocr-worker/VisionOCR.mm`：系统 Vision 框架，支持 ROI（top-left 归一化转 bottom-left）、languages 过滤与 iOS 14+ 自动中英默认、fast/accurate 降级（`fast_unsupported_languages`）、长边 1600 下采样，结果框换算回全屏 top-left 归一化坐标。
- `ocr-worker/PaddleOCR.mm` + `third_party/paddleocr/`：PP-OCRv5_mobile 检测/识别模型与 ONNX Runtime 1.20.1（CPUExecutionProvider），环境变量改名 `odebug-paddleocr` 避免与旧 worker 冲突；仅支持中英文，其他语言明确报错。
- `src/plugin/ODOCRWorkerClient.h/.m`：`posix_spawn` 启动、socketpair + stderr 管道、`F_SETNOSIGPIPE`/`O_NONBLOCK`、`CLOEXEC`、非阻塞轮询分片检查取消与超时（0.05–120 s）、busy 锁、异常响应/超时/取消/崩溃杀 worker 并返回具体错误（附 stderr 尾部 ≤4 KB）、空闲退出自动回收重生、`shutdown` 幂等。
- `src/plugin/ODOCRService.h/.m`：纯逻辑编排，依赖注入 capture/worker/frontmost/screenshot 四个 provider，可在宿主机完整测试。`ocr_screen` 严格校验 engine/languages/min_confidence/fast/region，ROI 裁剪到屏幕内并按固定竖屏坐标归一化，结果输出 `text/confidence/rect/tap` 与 `recognition`（含 engine、provider、runtime、model、revision、languages、adjustments、worker_pid 等）及 `screen`。`describe_screen` 组合 AX（`get_ui_elements` clickable_only 默认 YES、visible_only、max_elements 2000）+ 可选 OCR + 可选 JPEG 截图，任一层失败不整体失败而是返回 `degraded:true`、`degraded_components` 与对应 `*_error`，`source` 记录实际来源（`accessibility`/`ocr`/`none` 组合）。
- `src/plugin/ODScreenManager.h/.m`：新增 `ODScreenCaptureForOCR`（固定竖屏 upright PNG，按屏幕 scale 渲染并限制 ≤12 MP、≤24 MB、≤8192 边长，orientation=1）与 `ODScreenCaptureJPEGPayload`（点尺寸 JPEG base64 + mimeType + width/height）。
- `src/plugin/ODAppInfo.h`：导出 `ODAppFrontmostInfo`；`ODOCRCapabilities.m`：在 jbroot / `/var/jb` / 根路径下解析 worker 与模型目录，`dispatch_once` 共享 worker client，注册两项能力。
- 打包：`tools/stage_ocr_worker.sh` 在根 `Makefile` 的 `after-stage::` 中按需构建 worker 并安装到 `/usr/libexec/odebug-ocr-worker` 与 `/usr/share/opendebug/paddleocr/`（模型、字典、sha256.json、各许可原文）；`docs/merge/02-licenses.md` 增补 PaddleOCR（Apache-2.0）/ONNX Runtime（MIT）/模型归属章节；`docs/merge/01-tool-ledger.md` 两项状态改为 `已实现待验证`。

### 验证结果

- `tests/test_ocr_worker_client.sh`：`OCR worker client host tests passed (34 assertions)`（假 Python worker 覆盖缺失 worker/资源、非法请求、echo 与 resources 参数、pid 复用、stderr 噪声、应用层错误保活、200 KB 响应、坏 JSON/长度越界杀进程、崩溃 stderr 透出与重生、超时、预取消与 I/O 取消、busy 锁、shutdown 幂等、空闲退出回收重生）。
- `tests/test_ocr_service.sh`：`OCR service host tests passed (115 assertions)`（参数校验、ROI 裁剪与全出屏空结果、两引擎输出归一化与坐标换算、低置信度过滤、取消/超时/错误透传、不回退另一引擎、describe 的 AX/OCR/截图组合与各降级路径、默认值）。
- `tests/test_batch4_contract.py`（10 项）：唯一注册与风险档位、schema 对照、推理隔离（插件源码不含 Vision/Paddle/ONNX 符号）、单次 worker 调用不回退、worker client 限额与生命周期、屏幕捕获扩展、路径解析、打包脚本与许可/模型文件、主机测试无设备依赖、台账状态。
- `./test.sh`：Python 293 项全部通过；21 个主机脚本全部通过（含新增 2 个 OCR 脚本），结束输出“离线测试全部通过”。
- `make -j1` 与 `SKIP_TESTS=1 ./build.sh`：arm64/arm64e 插件（`ODebug.dylib` 含 OCR 符号与字符串）、daemon、Settings、arm64 OCR worker 构建打包成功；`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（21909640 字节，SHA-256 `324ce594c3f14762b6e494070410950b260d3710706272c72989130c7fc085b7`），确认包内含 `/usr/libexec/odebug-ocr-worker`、`/usr/share/opendebug/paddleocr/{det.onnx,rec.onnx,dictionary.json,sha256.json,LICENSE-*,ONNXRuntime-ThirdPartyNotices.txt}`。
- 仅生成构建产物，未安装到手机。

### 尚未做 / 下一批

- 真机验收：在真机上确认 Vision/PaddleOCR 两引擎识别结果与坐标映射（竖屏/横屏/ROI/裁剪）、低置信度过滤、首次模型加载耗时与内存看门狗、worker 崩溃/超时后的自动重生、`describe_screen` 的 AX+OCR+截图组合及各降级路径，以及 8090 MCP 全链路；需另行确认。
- 批次 5（文件/安装/日志/崩溃）与上传下载端点尚未开始。
- FLEX 未接入；默认令牌保持 `opendebug`。

## 3 AX 元素定位与等待（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，默认令牌未改。

### 已完成

- **5 项 AX 工具（台账批次 3）**：`tap_element`、`wait_for_element`、`wait_for_disappear`、`get_ui_elements`、`get_element_at_point` 全部注册到统一能力表且无重复，风险档位为 `tap_element=control`、其余四项 `view`，参数 schema 与旧 MCP 合同对齐。
- `src/plugin/ODAXRuntime.h/.m`（约 458 行）：动态加载 AXRuntime / AXFrontBoardUtils / AccessibilityUtilities 符号，numeric attributes（label/frame/traits/value/identifier/type/children）读取前先读取 ApplicationAccessibility 与 VoiceOver 基线；仅当本插件开启开关时记录所有权并在无 lease 后恢复原状态，缺少基线/符号时拒绝激活。查询在主线程有界串行执行，1.25s 总预算、2048 节点、64 层深度上限；超时、节点/深度截断、未知屏幕范围或缺失 frame 均返回失败，不以截断树冒充完整树，并记录诊断（active/coverage/cleanupPending/lastError/screen_bounds）。
- `src/plugin/ODAXSession.h/.m`：共享会话管理 backend lease，首个 acquire 激活、最后一个 release 后 2 秒空闲恢复；generation 防止旧 idle timer 关闭新会话；后台串行队列调用，禁止主线程同步等待；查询结果按当前屏幕 bounds 裁剪 `visible_rect` 并生成 `tap_point`，匹配支持 text/identifier/role/aliases，identifier 精确优先，`visible_rect` 不存在不作为匹配。
- `src/plugin/ODAXTools.h/.m`：五项工具的实现复用统一参数校验，拒绝非有限数值、非整数 index/limit/max_elements 与非布尔开关；等待使用单调时钟，默认 5000ms、最大 30000ms，默认间隔 500ms、最小 100ms，20ms 分段检查取消并按上限指数退避；查询失败/超时/取消分别返回，绝不当作元素消失；点击前再次检查取消，空 tap handler 返回 `tap_failed`；`get_element_at_point` 返回最小包含矩形的候选元素并明确 `occlusion_verified:NO`；`get_ui_elements` 输出过滤计数与 `truncated`。
- `src/plugin/ODAXCapabilities.m`：五项静态 handler 委托 `ODAXExecuteTool` 与共享会话，点击复用现有 `ODHIDManager tapAtPoint:error:`，不引入第二套 HID 实现。
- 许可归属：新增 `docs/merge/02-licenses.md`，保留 ios-mcp MIT 版权声明与 AX 适配引用说明。

### 验证结果

- `tests/test_ax_tools.sh`：`AX host tests passed (155 assertions)`，覆盖匹配/别名/role、屏幕坐标裁剪、过滤/truncated、等待出现/消失/超时/取消、lease idle 恢复、旧 timer 失效、空 tap/取消不注入等。
- `tests/test_batch3_contract.py`（5 项）：台账五项逐项对账与唯一注册、风险档位、schema 对照、模块行数/自动编译、Runtime 有界与恢复静态约束、Session/Tools 取消与诚实结果约束。
- `./test.sh`：Python 283 项全部通过；19 个主机脚本全部通过，结束输出“离线测试全部通过”。
- `make -j1` 与 `SKIP_TESTS=1 ./build.sh`：arm64/arm64e 插件、daemon、Settings 构建打包成功；`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（454484 字节，SHA-256 `68a0ff7b157d0e816ded3b1572015ad9a03df0c1f8ca95863b483544b59680b2`），确认包内无 `.DS_Store`。
- 仅生成构建产物，未安装到手机。

### 尚未做 / 下一批

- 真机验收：在真机上确认 AX 激活/关闭开关的读回与恢复、元素树/屏幕坐标/点击命中、等待取消与超时、`get_element_at_point` 的几何候选语义，以及 8090 MCP 全链路；需另行确认。
- 批次 4（OCR/画面描述）、批次 5（文件/安装/日志/崩溃）与上传下载端点尚未开始。
- FLEX 未接入；默认令牌保持 `opendebug`。

## 2 基础操作（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，令牌默认值未改。

### 已完成

- **30 项基础操作工具（台账批次 2）**：全部注册到统一能力表，每个工具只登记一次，风险档位与设置页 46 项目录一致。
  - `src/plugin/ODHIDManager.h/.m`、`ODIOHIDPrivate.h`：新增消费页/键盘页 HID 事件、音量加/减、电源、Home、静音、唤醒序列、双击、路径拖拽、Unicode 文本注入、特殊按键与 ASCII 回退；保持动态触摸屏 SenderID 与注入前屏幕状态检查。
  - `ODCapabilitySupport.h`：统一数字/整数/字符串/布尔/JSON 参数校验；`ODCapability` 只校验基础类型，`drag_and_drop` 的点数组等复合参数在 handler 内显式校验。
  - `ODControlCapabilities.m`：`press_volume_up/down`、`press_power/home`、`toggle_mute`、`wake_and_home`；返回前后屏幕状态与 `verify_required`，唤醒序列仅显式调用，失败不重试。
  - `ODGestureCapabilities.m`：`swipe_screen`、`long_press`、`double_tap`、`drag_and_drop`；滑动与长按对齐 MCP 参数，拖拽支持 points 或四坐标两种写法。
  - `ODInputCapabilities.m`：`input_text`、`type_text`、`press_key`；空文本与非法按键拒绝，`type_text` 默认 50ms 间隔。
  - `ODClipboardCapabilities.m`：`get_clipboard`、`set_clipboard`；直接读取失败时回退缓存，读 3 秒/写 5 秒超时，剪贴板内容不写日志。
  - `ODAppCapabilities.m`：`launch_app`、`kill_app`、`list_apps`、`list_running_apps`、`get_frontmost_app`、`get_app_info`、`open_url`；使用 `LSApplicationWorkspace`/`LSApplicationProxy`/`FBSSystemService` 与 `SBApplicationController`，列出 App 支持 user/system/all 过滤，终止 SpringBoard 明确拒绝。
  - `ODConsoleCapabilities.m`：移除已迁移的旧处理函数，`get_screen_info` 输出结构化屏幕字段，`screenshot` 的 MCP schema 改为 `debug` 布尔参数。
  - `src/daemon/ODDaemonCapabilities.m`：`get_device_info` 增加 debug 参数与设备/存储/内存/电池字段；`get_brightness`/`set_brightness` 使用 BKS 背光接口，`get_volume`/`set_volume` 使用 AVSystemController；设置类工具标记为 system 风险。
- **MCP 与设置页接线**：新增插件能力随 `capabilities.list`/状态快照自动进入 `/mcp` 工具列表；无需换端口或改默认令牌，仍有 46 项白名单过滤。
- **测试**：
  - `tests/test_batch2_contract.py`（6 项）：台账 30 项与能力注册逐项对账、无重复、风险档位一致、参数 schema 与 MCP 合同一致、新模块行数/自动编译、控制/手势/输入/App/剪贴板/系统控制源码行为检查。
  - `tests/test_capability_support.m/.sh`：宿主参数校验覆盖必填/默认值/类型拒绝/整数取整/布尔与 JSON 输出。
- **打包修复**：`tools/finalize_deb_control.py` 在重新打包前从解包 payload 中剔除 Finder 重新生成的 `.DS_Store`，避免根目录脏文件进入 deb。

### 验证结果

- `./test.sh`：Python 278 项全部通过；18 个主机编译/脚本测试全部通过，结束输出“离线测试全部通过”。
- `SKIP_TESTS=1 ./build.sh`：roothide 包构建成功，`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（426372 字节，SHA-256 `2172aac4a1e494a6b186c4d2c205f5d6e6c5050956cd10073689b72d6ea0aa02`）；确认包内无 `.DS_Store`；仅编译打包，未安装到手机。
- 快照：`docs/merge/snapshots/OpenDebug-2-src.tar.gz`（1501 项），SHA-256 `e2346d8a360c2332372251cdecd5fd40f0a97e0be0a5a23afed64aaf417f9f71`；逐文件源码哈希 `OpenDebug-2-src-sha256.txt`（73 个 `src/` 文件）。

### 尚未做 / 下一批

- 真机验收：硬件按键/静音/唤醒、文本输入与特殊键、剪贴板、App 启动/终止/列表、亮度/音量、8090 MCP 调用与权限开关尚未执行（另行确认）。
- 批次 3（AX 元素定位与等待）、批次 4（OCR/画面描述）、批次 5（文件/安装/日志/崩溃）与上传下载端点尚未开始。
- FLEX 未接入；默认令牌保持 `opendebug`。

## 1e 设置页换新（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，令牌默认值未改。

### 已完成

- **设置页六个自有文件**：
  - `Settings/ODSettingsRootController.h/.m`：状态卡、三档权限开关（操作/操控手机/系统管理）、WLAN 直连开关、安全模式开关、令牌子页、调试目标应用、使用说明入口；开关变更二次确认，system/WLAN 危险项使用红色确认按钮；安全模式沿用偏好键加 Darwin 通知，由 SpringBoard 插件负责标记文件与 respring。
  - `Settings/ODSettingsStatus.h/.m`：读取 `com.tanyou.opendebug.status` 的 15 秒新鲜快照；无快照/过期时三项权限对应能力显示“未支持”，快照新鲜但能力缺失显示“未开启”；46 项 MCP 合同工具按 5 组归类并保留原顺序；维护 `com.tanyou.opendebug.settings` 的权限、WLAN、令牌、安全模式读取/写入；默认令牌仍为 `opendebug`。
  - `Settings/ODSettingsCapabilitiesController.h/.m`：搜索过滤、三态胶囊、风险副标题、46 项清单与可用状态说明。
  - `Settings/ODSettingsTokenController.h/.m`：令牌只读展示（打码）、子页确认修改、空令牌拒绝、保存后提示重启 SpringBoard 与 odebugd。
  - `Settings/ODSettingsHelpController.h/.m`：怎么连接、三个端口、AI/电脑 46 工具、旧控制台命令速查、排错、安全须知、关于（读取 CFBundleVersion）。
  - `Settings/ODSettingsCells.h/.m`：状态/三态/风险/说明变量 cell，保持系统原生外观与动态颜色。
- **旧入口退役与目录收拢**：`TANOpenDebugRootController.*`、`Resources/Root.plist` 删除；旧详情控制器和 AltList 26 个文件整体移入 `Settings/Vendor/AltList/`；`Resources/OpenDebugSettings.plist` 改指 `ODSettingsRootController`。
- **构建配置**：`Settings/Makefile` 显式 `TARGET := iphone:clang:latest:15.0`、`ARCHS = arm64 arm64e`，并链接 `../src/shared/ODStatusSnapshot.m` 与新设置源码。
- **离线测试**：
  - 新增 `tests/test_settings_state.m/.sh`：覆盖 46 工具目录唯一性/分组/风险档位、nil/新鲜/过期快照三态、权限矩阵、运行/未就绪/未知、默认令牌与空令牌拒绝、常量值。
  - 新增 `tests/test_settings_contract_1e.py`（8 项）：覆盖六文件与行数、旧入口退役、AltList 收拢、Makefile 配置、46 工具名与 MCP 合同一致、偏好键与三态逻辑、三开关确认与安全模式通知、令牌保存/帮助/Cells/Capabilities、plist entry。

### 验证结果

- `./test.sh`：Python 272 项全部通过；17 个主机编译/脚本测试全部通过，结束输出“离线测试全部通过”。
- `SKIP_TESTS=1 ./build.sh`：roothide 包构建成功，`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（400260 字节，SHA-256 `23bf1d815574c21e0eb2cd7a4e6b734b93337f86f660a0917d141d7aeeb9e6b9`）；仅编译打包，未安装到手机。
- 快照：`docs/merge/snapshots/OpenDebug-1e-src.tar.gz`，SHA-256 `6b728d934ff305342d5698b9f232463e98d6fb6b47fe4f148b264b222f4f159f`；逐文件源码哈希 `OpenDebug-1e-src-sha256.txt`。

### 尚未做 / 下一批

- 真机设置页浅色/深色截图、三开关写入与状态卡刷新、安全模式/恢复流程、AltList 应用列表与令牌保存验收尚未执行（另行确认）。
- 真实设备上的状态心跳写入与设置页读取联调尚未执行；FLEX 未接入。
- 后续继续按方案推进工具迁移与真机验收；不改变默认令牌、不提前接入 FLEX。

## 1d MCP 8090 薄适配试点（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，令牌默认值未改。

### 已完成

- **MCP 适配器（`src/daemon/ODMCP.h/.m`）**：
  - loopback HTTP 服务，支持 HTTP/1.1、`Content-Length` 与 chunked 请求；默认端口 8090，被占用时返回“旧 ios-mcp 可能在线”，不换端口、不并行启动第二套服务。
  - 配置令牌非空时所有端点要求 `Authorization: Bearer`；`GET /health` 返回状态、版本、端口、协议版本、认证与能力计数。
  - `POST /mcp` 支持 `initialize`、`ping`、`tools/list`、`tools/call`，协议版本 `2025-11-25`/`2025-06-18`/`2025-03-26`；只暴露台账 46 个工具名。
  - `screenshot` 复用 `ODRouter` 的 `screenshot` 能力，以临时 JPEG 路径取图后返回 base64 `image/jpeg` 并清理临时文件；`tap_screen` 返回 `Tapped at (%.1f, %.1f)`，失败返回 `Tap failed: ...`。
  - 工具调用统一走 `ODRouter`（参数校验、三档权限、串行队列、幂等账本、超时），未知工具返回 JSON-RPC `-32602`。
- **daemon/plugin 接线**：
  - 新增 `src/daemon/ODDaemonMCP.h/.m`：用 `ODChannelCallLoopback` 向插件 4321 查询 `capabilities.list` 并转发 `capability`（带 `forwarded` 防回环）；目录缓存成功 5s、空目录 1s。
  - `odebugd.m` 在状态心跳线程之后启动 `ODDaemonStartMCP()`。
  - `ODRouter` 增加远端能力描述与执行回调；读取不到手机偏好时回退 `/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist`。
  - `ODPluginRPC.m` 提供 `capabilities.list`，并继续合并插件能力写入状态偏好。
- **测试**：
  - 新增 `tests/test_mcp_adapter.m/.sh`：宿主 mock 验证端口占用、Bearer 401/200、`initialize`、`tools/list` 46 项过滤、截图 base64 与临时文件清理、tap 文本与参数、幂等/冲突、schema 校验失败、未知工具、截图失败与解析错误。
  - 新增 `tests/test_refactor_contract_1d.py`：检查文件规模、daemon/plugin 接线、46 工具名与台账一致、HTTP/JSON-RPC 合同及路由偏好回退。

### 验证结果

- `./test.sh`：Python 264 项全部通过；16 个主机编译/脚本测试全部通过，结束输出“离线测试全部通过”。
- `SKIP_TESTS=1 ./build.sh`：roothide 包构建成功，`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（361432 字节，SHA-256 `2112d5a16874c0864417813eb9f9cb65da45537fe34f87de900eb4cc329cdae0`）；仅编译打包，未安装到手机。
- 快照：`docs/merge/snapshots/OpenDebug-1d-src.tar.gz`，SHA-256 `1d0aa436fb7655a1e1deffe67fd7b02b0b9d223ff621c9f42aad0371aadfd5ce`；逐文件哈希 `OpenDebug-1d-src-sha256.txt`。

### 尚未做 / 下一批

- 真机 8090 联通、锁屏/权限策略实测、真实截图与点击验收尚未执行（另行确认）。
- 46 项工具中大部分能力尚未迁入；`/upload_file`、`/download_file` 留待后续；1e 设置页换新尚未开始。
- FLEX 仍在后续评估项，未接入。

## 1c 统一底座、内部通道与状态快照（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，令牌默认值未改。

### 已完成

- **统一控制面（`src/shared/`）**：
  - `ODRouter.h/.m`：`ODRequest`、入口枚举（console/MCP/computer）、权限策略（view/control 默认开启、system 默认关闭，读取偏好域 `com.tanyou.opendebug.settings`）、变更类串行执行、幂等账本（同编号同参数复用、同编号异参数冲突、超时不重放）、取消与审计日志。
  - `ODPath.h/.m`：显式设备根/越狱根解析，拒绝相对路径与越界访问。
  - `ODLog.h/.m`：统一日志入口。
  - `ODStatusSnapshot.h/.m`：能力目录/心跳快照，15 秒新鲜度阈值与运行/未就绪/未知状态；设置页后续批次读取。
  - `ODChannel.h/.m`：本机内部通道客户端与分块传输（内联阈值 256 KiB、分块 96 KiB、句柄 TTL 60 秒、最多 32 个句柄、单输出 8 MiB / 重组 16 MiB），支持旧命令转发与自动分块重组。
- **跨进程接线**：
  - 新增 `src/daemon/ODDaemonRPC.m`：处理内部通道 RPC 的 `channel.chunk`、`legacy`、`status.publish` 状态发布；新增后台心跳线程每 5 秒把能力目录与版本交给 SpringBoard 插件。
  - 新增 `src/plugin/ODPluginRPC.m`：处理插件侧 RPC，合并插件本进程能力后写入 `com.tanyou.opendebug.status`；对未知能力转发给 daemon。
  - 控制台重复命令收敛：`!ps`、`!ls`、`!cat`、`!sys`、`!plist`、`!safe` 及发送类 `!notify` 由插件转发到 daemon 的唯一实现，daemon 未被占用时明确返回“后台服务 odebugd 未响应，命令未执行”，本地不重复执行；`!notify watch/list/log/clear` 仍留在插件观察器。
  - `odebugd.m` 启动时拉起状态心跳线程并 detach。
- **测试**：
  - 新增 `tests/test_router_core.m/.sh` 覆盖权限、幂等/冲突/超时、取消、串行、路径越界、状态快照三态与新鲜度。
  - 新增 `tests/test_channel_transport.m/.sh` 覆盖内联响应、超阈值分块与重组、缺失句柄、loopback 旧命令转发、错误令牌拒绝。
  - 新增 `tests/test_refactor_contract_1c.py` 检查共享文件规模、心跳归属与写入方、重复命令转发及 RPC 入口。
  - 修复含新 RPC 引用后的 `tests/test_re_namespace.sh` 链接清单（加入 `src/shared/*.m` 与插件 RPC 文件），行为断言未放宽。

### 验证结果

- `./test.sh`：Python 258 项全部通过；15 个主机编译/脚本测试全部通过，结束输出“离线测试全部通过”。
- `SKIP_TESTS=1 ./build.sh`：roothide 包构建成功，`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（341872 字节，SHA-256 `03bf197018e409c92fee0cfbba4d8895e6f04b162c57b55ee08d0d3c24f09d04`）；仅编译打包，未安装到手机。
- 快照：`docs/merge/snapshots/OpenDebug-1c-src.tar.gz`，SHA-256 `07654f294927729f19866871d17ab16f5b1c5997a81e6abf3a35620e22c1839b`；逐文件哈希 `OpenDebug-1c-src-sha256.txt`。

### 尚未做 / 下一批

- 真机安装、心跳写入偏好与设置页读取、旧命令实际输出对照、截图验收尚未执行（按约定另行确认）。
- 设置页换新（状态卡、三开关、功能列表、帮助子页）在 1e；MCP 薄适配试点（`/health`、`tools/list`、`screenshot`、`tap`）在 1d。
- 下一批：1d 由 daemon 提供 MCP 8090 薄适配，复用 `ODRouter` 与能力注册表，先接入只读/试点工具并做离线合同测试。

## 1b 拆分与能力登记（2026-12-25，离线完成）

状态：离线测试、离线构建通过；未连接手机、未安装、未重载；FLEX 未接入，令牌默认值未改；旧命令路径保持原分发逻辑。

### 已完成

- **插件控制台拆分**：`TANDebugConsole.m`（427 行）保留入口/认证/静态分发与帮助；命令处理按功能移入 `ODConsoleApps.m`、`ODConsoleEval.m`、`ODConsoleInput.m`、`ODConsoleInspect.m`、`ODConsoleMemory.m`、`ODConsoleRuntime.m`，私有声明集中到 `ODConsoleInternal.h`（81 行）。
- **后台管家拆分**：`odebugd.m`（429 行）保留 dispatch/main；实现移入 `ODDaemonCore.m`、`ODDaemonInject.m`、`ODDaemonDlopen.m`、`ODDaemonDebugCmds.m`、`ODDaemonProbeCmds.m`、`ODDaemonIO.m`，共享声明/全局/函数原型集中到 `ODDaemonInternal.h`（186 行）。
- **能力登记薄壳**：
  - 新增 `ODConsoleCapabilities.m`（29 个 `OD_CAPABILITY`、27 个 `OD_LEGACY`）与 `ODDaemonCapabilities.m`（36 个 `OD_CAPABILITY`、36 个 `OD_LEGACY`）。每个薄壳把参数还原为旧命令文本并调用原有唯一实现，旧分发逻辑未复制。
  - 重名旧命令暂按归属只登记一次：daemon 拥有 `!safe/!ps/!ls/!cat/!plist/!notify/!sys/!re` 等共享命令；插件拥有 `!token` 及插件独有命令。插件本地 `!re` 登记为 `debug_re_local`（不带 `OD_LEGACY`），与 daemon `debug_re` 的上下文收敛留待 1c；`!help`/`!exit` 属连接层处理，不进入能力表。
- **测试迁移与新增**：
  - 旧测试从“只读 `odebugd.m`”改为读取拆分组（`tests/support/daemon_source.py` 与 shell 脚本中的 `src/daemon/*.m`）；`tests/test_re_namespace.sh` 链接 `ODCapability.m`/`ODResult.m` 以支持能力登记目标文件。
  - 新增 `tests/test_refactor_layout_1b.py`：拆分后文件 ≤800 行、旧分发入口仍唯一、两侧能力登记非空且无重名。
  - 迁移断言只改源码定位与去 static 后的签名，未放宽行为断言。
- **快照**：`docs/merge/snapshots/OpenDebug-1b-src.tar.gz`，SHA-256 `5fc036a2806a3f729627ab37639b193629db4a5efcdc122cb8178af089a4ceb2`；逐文件源码哈希见 `OpenDebug-1b-src-sha256.txt`。

### 验证结果

- `./test.sh`：Python 253 项全部通过；全部主机编译与脚本测试通过（build_all、能力注册表、hook、layout rescue、odebug rescue、RE namespace/hook evidence、rescue transactions、safe marker、settings image、USB 回退、userspace reboot、VC dump、window state）。
- `timeout 300 make package FINALPACKAGE=1 DEBUG=0 -j1`：构建打包成功，产物 `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（299288 字节，SHA-256 `c1e9810f98667406f73867ae94d39e3104d12e8f052b693262afac2a733822b8`）；仅编译打包，未安装到手机。

### 尚未做 / 下一批

- 真机安装、运行、旧命令实际输出对照与截图验收尚未执行（按约定另行确认）。
- 能力薄壳当前仅完成登记与离线构建，统一路由/权限/排队/幂等/超时（`ODRouter`）与内部通道、状态快照在 1c；重名命令的上下文收敛也在 1c。
- 下一批：1c 实现 `ODRouter`、`ODPath`、`ODLog`、内部通道与状态快照，并完成重名命令去重与旧命令别名一致性测试。

## 1a 极简骨架（2026-12-25，离线完成）

状态：离线构建、离线测试通过；未连接手机、未安装、未重载；FLEX 未接入，原业务日志与旧命令行为保持不变。

### 已完成

- **v3 目录落地**：旧调试/救援文件平铺搬到 `src/plugin/`、`src/daemon/`、`src/rescue/`；新增 `src/shared/`。
- **共享核心**：
  - `src/shared/ODResult.h/.m`：状态（成功/失败/未支持/未知）、错误码、`dictionaryRepresentation`。
  - `src/shared/ODCapability.h/.m`：`OD_CAPABILITY` / `OD_LEGACY` 自注册宏、风险等级（view/control/system）、能力与旧命令查重、中文说明与 JSON 参数结构校验、注册错误清单、`capabilitiesJSON`。
- **构建入口**：
  - `Makefile` 改为通配收集 `src/shared`、`src/plugin`、`src/daemon`、`src/rescue`，新增源文件无需改文件清单。
  - 去掉写死的设备 IP 与安装后 `killall -9 SpringBoard`。
  - 三个目标（插件、守护进程、救援启动器）及 Settings 的 clang 模块缓存统一放进工程内 `.theos/module-cache`，适配只允许工作区写入的构建环境。
  - 新增 `build.sh`（默认先测后打包）、`test.sh`（Python 单测 + 全部主机编译/脚本测试）、`install.sh <设备IP或主机名>`（必须显式传目标，只安装不自动重启桌面）。
- **模板与文档**：`docs/templates/plugin.m`、`docs/templates/daemon.m`、`docs/guide/新增功能.md`。
- **离线测试**：
  - 新增 `tests/test_capability_registry.m/.sh`（注册、查重、参数结构、缺参/错类型/未知参数、嵌套 items）与 `tests/test_capability_registry_source.py`（静态扫描注册宏、重复与空说明等）。
  - 新增 `tests/test_repository_layout.py`，原有 Python 与 shell 测试路径同步新目录。
- **快照**：`docs/merge/snapshots/OpenDebug-1a-src.tar.gz`，SHA-256 `ac27dfea7176d3533ae9736e4d6a80dc9a46c78f439e4c102e7d5d370d1a9ea4`；逐文件哈希见 `OpenDebug-1a-src-sha256.txt`。

### 验证结果

- `./test.sh`：Python 250 项全部通过；主机编译与脚本测试全部通过（build_all 环境、能力注册表、布局救援、救援启动器、RE/hook、救援事务、安全标记、设置页图像采集、USB 端口回退、用户态重启、VC dump 边界、窗口状态证据等）。
- `SKIP_TESTS=1 ./build.sh`：roothide 包构建成功，产出 `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb`（275 KB，SHA-256 `7debf1c3afb02ef87ec6e3b49594aeb871cf4bf0507221a8096c9c154364bd77`）；仅编译与打包，未安装到手机。

### 尚未做 / 下一批

- 旧命令尚未注册为 `OD_CAPABILITY` / `OD_LEGACY`，注册表当前为空，等 1b 拆文件后逐个登记；`ODRouter`、内部通道、状态快照与心跳在 1c。
- 真机编译运行、功能对照与截图验收另行确认后执行；目前只证明离线测试与离线构建通过。
- 下一批：1b 按单功能拆分 `odebugd.m`、`TANDebugConsole.m`，旧命令输出保持一致，单文件 ≤800 行，并开始登记能力与旧命令别名。
