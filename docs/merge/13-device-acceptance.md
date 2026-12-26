# 批次13：真机验收记录（验收进行中）

日期：2026-12-26。目标为用户指定的已越狱设备，使用 OpenDebug 的 4321 插件控制台、4322 守护进程与宿主客户端进行验收；令牌不写入本文档。原始截图、安装日志和备份只保存在本机忽略目录 `docs/merge/baseline/`，不进入提交或源码快照。

## 已完成的保护与安装

- 改动前先盘点并备份真机原安装文件，保存安装包清单、原二进制、恢复相关信息，并生成可回退的原始版本安装包；回滚包已构建核验，尚未实际用于整机回滚。关键资产由宿主客户端 `upload_bytes` 分块上传并在设备上以 MD5 校验。
- 真机安装前版本显示为 `1.0.203-1+debug`；升级后的三个验证候选均为 `1.0.203`。测试中只结束并重新打开 Preferences 以加载设置二进制，没有为此主动重启整机或 SpringBoard。
- 安装 `dpkg` 在配置阶段会短暂返回 `half-configured`；等待后台完成后 `dpkg-query` 为 `1.0.203_install ok installed`。安装守护进程更新时 odebugd 会重启，之后 `!ps`、`!screen`、`!ps Preferences` 均恢复；此自重启不是崩溃。
- 验收时有另一路设备控制活动以及旧的悬浮视图工具残留，导致额外的 `respring`、窗口切换或 3D 视图；按守护日志与 PID 变化区分后，未将它们归因为 OpenDebug 候选导致的崩溃。旧悬浮栏隐藏后，正常 Settings 列表可用。

## 真机发现与修复

### 1. 自定义链接看得见，点击不跳转

批次12的简体中文根页能打开，开关和返回按钮都有响应，但“全部功能”“MCP 服务”“运行日志”等自绘链接停在根页。只给 specifier 设置 `target = self` 的第一轮修复在真机仍不复现跳转，因此没有把该中间包当验收通过。

最终修复位于 `Settings/ODSettingsRootController.m`：

- 自定义链接 `spec.target = self`，`spec.cellType = PSLinkCell`，`detailControllerClass` 仍指向对应详情类。
- `tableView:didSelectRowAtIndexPath:` 查回该行的 specifier；存在详情类时创建控制器，取消行选中并通过 `self.navigationController pushViewController:animated:` 打开；不存在详情类时交回 `super`。
- 真机上随后能打开运行日志页，并从返回按钮回到根页；也验证了“全部功能”和“MCP 服务”页的渲染。

### 2. 修复跳转后出现双 chevron

采用 `PSLinkCell` 后，Preferences 的原生 accessory 与 `ODSettingsLinkCell` 自己绘制的箭头并存，真机根页每个链接右侧出现两个箭头。最终在 `Settings/ODSettingsCells.m` 的刷新方法中、调用父类之后设置 `accessoryType = UITableViewCellAccessoryNone` 与 `accessoryView = nil`，保留自绘箭头、点击选择与显式路由。最终候选的真实根页截图只显示一个箭头，点击运行日志仍正常。

新增 `tests/test_batch13_contract.py` 覆盖链接归属、显式 push、空详情类回退、所有详情类注册，以及自定义单元格在刷新后移除原生 accessory。

### 3. 根页长期显示“0/46 可用”“未知操作员”

首轮候选实际运行了设置、日志与分享功能，但根页运行状态一直停在 0/46 可用、未知操作员。只把它当界面文案会掩盖实际链路故障：关闭/重开设置并不能解决；当时 4321 在一次 `status.publish` 后还会停止响应新连接。

最终定位到两个相邻问题：

- **按网络分片解码 UTF-8 会丢整条命令**。旧控制台每次 `read` 后立即以 UTF-8 解码当前 4096 字节，再把成功解码的片段追加到行缓冲。状态发布回复含中文且体积可跨读取边界，多字节字符被拆开时该整片解码返回 nil，代码直接跳过这一段，连其中的换行也丢失，串行监听线程继续等一个永远不完整的帧。daemon 实际只读回 88 字节欢迎语，随后报“内部响应缺少结束标记”；手动重放同一有效请求则可成功，说明调用端、令牌和 JSON 不是问题。
- **SpringBoard 监听线程不应写其他进程的业务偏好**。旧 `status.publish` 在同一控制台线程调用 `CFPreferencesAppSynchronize`；真机上调用能落下一份文件，却迟迟没有应答，随后 4321 不再接受新连接的欢迎语。因此发布路径不再写偏好，也不把异步后台写或 `cfprefsd` 可达性当修复。

最终实现：

- `src/shared/ODByteLineBuffer.h/.m` 只做带 64 KiB 上限的原始字节 LF 分帧；完整帧才交给命令层做 UTF-8 校验。非法 UTF-8 或超长行单独丢弃并返回诊断，不会吞掉后续帧。控制台响应使用按实际长度写出的 UTF-8 帧并设置 `SO_NOSIGPIPE`；内部 RPC 回复只走线协议，不写入普通控制台日志与 grep 历史。
- `src/daemon/ODDaemonRPC.m` 是状态唯一维护者。5 秒周期把 daemon 注册表交给插件；只有收到 `ok=true` 且带合法 `payload.snapshot` 的确认才替换受互斥保护的内存快照。设置页通过 `status.read` 取快照，未就绪时返回可用错误原因。
- `src/plugin/ODPluginRPC.m` 只在本进程补齐 SpringBoard 能力、合并为 `{name,risk,available}` 紧凑列表，回传带新 `updated_at` 的确认快照；不再使用状态偏好或同步持久化。`src/shared/ODStatusSnapshot.m` 只保留模型和三态计算，删除 `ODStatusStore`。
- `Settings/ODSettingsLogClient` 增加经过认证、请求 ID 关联与结构校验的只读 `status.read`；根页与能力页在后台队列取数、回主线程渲染，用 generation 丢弃旧回调结果，不再同步读另一进程的状态偏好。权限开关仍由设置自身业务偏好决定三态映射。

最终包真机证据（原始响应与截图只保存在忽略目录，不写入令牌）：

- 安装后仅执行一次 `!safe respring`：05:38:28 +08，daemon PID 86575 保持存活，SpringBoard 从 85607 切换为 86694；Preferences 后续 PID 86725。
- `status.read` 在 05:38:42、05:38:48、05:38:54 与 05:41:14 均返回 `ok=true`；内部合并快照为 98 个唯一能力条目（包含 daemon 与插件注册表，不等同于设置页的 46 项目录），`operator_loaded=true`、版本 `1.0.203`。对应 `updated_at` 为 05:38:39、05:38:44、05:38:54 和约 05:41:09，连续刷新；最后一轮查询时快照年龄约 4.75 秒，低于 15 秒阈值。
- 简体中文真机根页显示绿色“运行中”、40/46 可用、“已加载”手机操作员；当前查看手机、操作手机开启，系统管理关闭，三态计数与开关相符。等待超过 15 秒后返回根页仍显示运行中与 40/46；进入“全部功能”显示“屏幕与界面（14/14 可用）”、逐项“可用”。这验证了真实 UI 消费新快照，而不只是守护内存里有值。
- 最终安装包校验与活文件核对：上传设备包 MD5 与宿主一致；包内 `ODebug.dylib` SHA-256 `6830f88fbfaf269b14a4a8641707d20910a989f61e0c2181d58c47dbc404af07`，设备读回插件字节数 1,254,448、哈希与包内完全一致。daemon 经安装脚本用设备 `ldid` 按 entitlement 重签，字节哈希与包内成员不同；包内与设备活文件均含“状态快照已更新”“状态快照未更新”新 UTF-16 字面量，未含旧的“状态快照已交给插件写入”。设备 Settings 含新 `statusSnapshotWithToken:`、`summaryForSnapshotAtDate:now:` 与 `od_statusRefreshGeneration`，未含旧 `currentSummaryAtDate`；本地签名差异不作为篡改或失败。真机界面与刷新证据确认实际加载的是新实现。
- 结束后只读 `doctor` 三项全部通过，4321 `!screen`/HID、4322 `!ps` 正常，odebugd 86575、SpringBoard 86694 与 Preferences 86725 均存活。未整机重启、未关闭/改动开关、未改令牌、未接 FLEX；删除或迁移旧状态 plist 不是运行依赖。

## 最终候选

| 项目 | 实测值 |
|---|---|
| 本地文件 | `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` |
| 字节数 | 22,152,628 |
| SHA-256 | `032d6a0adf3b58ddabbc5743e9864550382d185d7554a7ca32b9bfb636071f47` |
| MD5 | `510ebafd990864366eb31d0350dd4f18` |
| 设备上传副本 MD5 | 与本地一致 |
| 安装状态 | `1.0.203_install ok installed`；后台 dpkg 安装后 daemon PID 更新为 86575 |
| 安装后的 Settings 与插件 | 新符号／字面量在设备活文件可见；插件哈希与包内一致，Settings 与 daemon 为设备本地签名版本 |
| 最终宿主连接检查 | 4321 `!screen`、4321 动态 HID 发送自检、4322 `!ps odebugd` 全部通过 |

首轮交付的导航修复包为 22,150,380 字节、SHA-256 `4cfc3d8cef170580303d36a2e879a5e5e10f2ae556f2ec8121b66934a649655a`；它已完成日志验收，但运行状态仍缺少实时快照，现由本表候选取代。新候选保留既有导航、日志、多语言与安全特性，在真机完成运行状态链路复验；最终包没有因增加主机测试或文档而再次改写，二进制与上表一致。

## 真机行为证据

### 根页与权限

- Settings → 插件 → OpenDebug 打开简体中文根页；栏目“AI 与电脑工具”、三档权限开关、“全部功能”、MCP、运行日志、WLAN 直连等显示正常。
- 点“查看手机”开关两次，真机由开启变关闭再恢复开启；屏幕返回键、详情返回键与滚动均有效。验收结束时查看手机、操作手机为开启，系统管理为关闭。“调试令牌”值保持为现场既有配置，不在此记录。
- “全部功能”页和 MCP 页已实机打开，显示能力分组、搜索框、MCP 启用开关与 8090 端口。运行状态缺陷修复前根页显示 0/46 可用及未知操作员；修复后的实际读数与刷新证据见上文“根页长期显示…”，最终根页为运行中、40/46 可用、手机操作员已加载，能力页逐项状态与开关相符。
- `!safe status` 显示安全模式标记不存在、系统正常注入。未启用安全模式，未接入 FLEX。

### 运行日志：查看、导出、清理

1. 点击根页“运行日志”进入 `UIViewController` 日志页：标题“运行日志”、左上返回、右上“导出”、只读等宽正文与底部红色“清理日志”。
2. 首次真实预览包含 `OpenDebug log export`、UTC 时间、每文件上限 `524288`、范围说明，以及真实 `odebugd.log` 的内容和 `truncated=yes`；最大时实际受管文件约 195 MB。清理后刷新文本确认 `odebugd.log/out/err` 分节、字节数和截断状态。
3. 点“导出”出现系统分享面板，附件名以 `OpenDebug-logs-20261226-` 开头，类型“文本文稿”；路由修复包上约 1.1 MB，最终包上约 635 KB，均有隔空投送、信息、邮件、Filza、拷贝等系统活动。未把该附件另外发送给任何人。分享面板出现和文件名可见已验收；没有独立取得临时目录中的附件副本做逐字节比对，因此不主张已验证附件与响应 SHA-256 一致。
4. 清理前真机实测 `odebugd.log=195,800,243`、`odebugd.out=6,591`、`odebugd.err=196,584,285` 字节。点“清理日志”弹确认框，标题“清理运行日志？”，正文说明仅清理 odebugd 生成日志、操作不可撤销、本次清理会记入新日志。
5. 点“取消”后三文件仍存在且实测大小保持约 195,800,243／6,591／196,584,285 字节，证明取消路径未清空文件。再次清理并确认，界面先禁用按钮显示“正在清理运行日志…”；约数秒后弹“日志已清理”，按钮恢复可用。
6. 成功页自动刷新为新报告：`generated_at_utc: 2026-12-25T20:48:16Z`、`odebugd.log (bytes=788,truncated=no)`、`odebugd.out (bytes=0,truncated=no)`、`odebugd.err (bytes=572,truncated=no)`。随后真机 `wc -c` 实测 `odebugd.log=2,854`、`odebugd.out=0`、`odebugd.err=2,638`，是清理后的新请求继续追加；odebugd PID 与 Preferences PID 均存活，没有因清理停服。点“好”后完整刷新文本可见。
7. 最终候选重启守护进程后再次载入历史日志尾部并导出成功，弹窗关闭后页面稳定。实际导出文件留在 Preferences 沙盒的 App 临时目录；未另行清理该测试附件或改动证明目录。

### 宿主工具链

- 验收全程实际使用了 `odebug_mobile.py` 的打开 App、截图、点击、滑动、控制台/守护命令；上传最终包实际使用 `upload_bytes` 对设备 MD5 校验。
- 最终构建后 `odebug_mobile.py doctor` 三项只读检查全部通过并给出“连接正常，可以开始操作手机”。此前 `!hid status` 的 lastRequest 与触摸计数确实更新；开关、返回、滚动、详情跳转 proven。
- `!dpkg` 请求能执行安装并在稍后完成；一次中间调用客户端回显不完整，未据此判断安装失败，之后通过设备状态与包内二进制核对。

### MCP 8090：真实握手、目录、查询与远程点击（2026-12-26 续验）

- 对最终候选的 `172.20.10.1:8090` 使用标准 HTTP JSON-RPC 从宿主发起真实请求，不经过离线 mock。未带认证的 `GET /health` 返回 401；带现有认证返回 200，正文 `status=ok`、`server=OpenDebug`、`port=8090`、`version=1.0.203`、`transport=http`、`authRequired=1`，能力统计为 `total=46, local=14, remote=32`、协议 `2025-11-25`。这验证了实际监听与鉴权，不记录凭据。
- `POST /mcp` 的 `ping` 返回空结果；`initialize`（请求 `2025-11-25`）返回服务器 `OpenDebug 1.0.203`、工具能力及协议兼容列表；`tools/list` 返回 46 个工具，名称与白名单一致，全部声明 object 类型的 `inputSchema`。宿主到设备响应约 2–5 ms（本次链路观测，不是性能承诺）。
- 通过 `tools/call` 经 daemon 路由器实际调用：`get_screen_info` 返回竖屏、430×932 逻辑尺寸、原生缩放 3、1290×2796 像素、亮屏未锁定且允许交互；`get_frontmost_app` 返回前台“设置”／`com.apple.Preferences`；`get_device_info` 返回 iOS 17.2.1、roothide、iPhone16,2、守护 PID 86575、版本 1.0.203；`get_clipboard` 正常返回无非文本内容；`screenshot` 返回可解码的 430×932 JPEG（90,302 字节）。这些是只读查询与截图，不改业务设置。
- 又经 MCP `tap_screen` 传入 `(62,78)`，返回 `Tapped at (62.0, 78.0)`，随后 MCP `screenshot` 返回新的 430×932 JPEG（71,837 字节）；人工查看新图，前台从 OpenDebug 设置根页返回“插件”列表，证明远控点击经路由器到设备界面确实生效，不只是返回成功文案。结束时 odebugd 86575 仍存活。原始响应和两张截图仅保存在忽略的本机验收目录。
- 本轮证明的是默认配置下的健康检查、鉴权、协议握手、46 项目录、五类只读调用及一个真实远程点击；未逐一调用全部 46 项，也未执行写配置、改端口、重启或安全模式恢复。

### 英文真机外观与修复（2026-12-26）

- 在系统设置中临时加入 English 并设为首选语言，实际打开重新签入的 OpenDebug 根页、运行日志页和能力页。首次截图确认一个真实布局缺陷：英文状态副标题被截成 `Dynamic debugging · P...`，`Available Features` 被截成 `Available Feat...`；开关和链接说明虽设置两行标签，32 点标签高度在一次真机字号下只显示一行并以省略号结尾。
- 修复 `ODSettingsCells.m`：状态副标题与三列指标说明启用宽度自适应；开关/链接的两行说明区增为 42 点。`ODSettingsRootController.m` 将两类行高从 66/64 点增为 76 点。英文标题改为较紧凑的 `Debugging & phone control`，WLAN 直连说明改为 `LAN ports 4321/4322/8090; token required`，避免以缩得难读来代替完整本地化句子。中文标题、功能说明、开关值及协议没有改动。
- 最终候选重新装到设备，经 MCP 仅结束并重开 Preferences 进程加载新 bundle，未为此次重签手动重启 SpringBoard。英文根页上下两屏人工查看：`Debugging & phone control`、`Available Features`、`Phone Operator`、`Connection` 均完整；`View Phone`、`Control Phone`、`System Management`、`All Features`、`MCP Service`、`Allow WLAN`、`Debug Token`、`Debug Target Apps`、`Safe Mode`、`Help` 的英文说明完整显示，无省略号。真实英文运行日志页显示 `Runtime Logs`、`Export`、`Clear Logs`、实时 `OpenDebug log export` 报告与 `odebugd.log`/`odebugd.out`/`odebugd.err` 分节。
- 验收后通过系统设置重新排序简体中文为唯一首选语言，删除临时 English，系统确认后重新加载；截图确认语言列表只剩“简体中文”，没有添加语言以外的系统配置变化。随后 MCP 重开 Preferences 并以原简体中文打开 OpenDebug，状态仍为绿色“运行中”、40/46 可用、已加载、WLAN；加高后的行距无重叠，新增两行说明正常。最终观测 odebugd PID 87435、SpringBoard 87823、Preferences 88055；`status.read ok=true`、98 项能力、年龄约 3 秒。
- 字体更大档、VoiceOver、浅色和其他配置矩阵未由此项推定通过。原始截图与安装输出仅保存在忽略的本机验收目录。

### 繁体中文真机外观（2026-12-26）

- 在同一最终候选上，临时加入繁體中文并设为首选。重新签入的 Preferences 显示繁體中文系统界面，从“設定”进入“插件”再打开 OpenDebug。根页实际显示“動態除錯 · 操控手機”“執行中”“40/46”“已載入”“手機操作員”“WLAN”“連接方式”；“查看手機／操作手機／系統管理”“全部功能”的标题、说明与权限值均为繁体，无截断或重叠。
- 滚到下半页查看所有分组：`MCP 服務`、`執行日誌`、`WLAN 直連`、`除錯令牌`、`除錯目標應用程式`、`安全模式`、`使用說明` 的繁体标题、说明和值完整；繁体文字较长时在 76 点行高内正常换行（如 WLAN、目标应用说明），没有像旧版英文一样被截成省略号。
- 点击真实的“執行日誌”进入详情页，标题、右上“匯出”、底部红色“清理日誌”均为繁体；页面加载实时 `OpenDebug log export` 文本与受管文件分节，没有为验收触发导出或清理。
- 验收后通过系统设置重新排列简体中文为首选、删除临时繁體中文并完成确认。截图复查语言列表只剩“简体中文”；最终 odebugd PID 87435 持续、SpringBoard 88659；`status.read ok=true`、98 项能力、`operator_loaded=true`、version `1.0.203`、年龄 2.56 秒。没有改业务开关、默认令牌或安装另一候选；语言重建由系统设置自然触发，未整机重启。

### AX 元素查询、音量读取与最终候选（2026-12-26 续验）

- `ODAXRuntime` 改为保留可用框架镜像并从同一句柄绑定核心传输与私有自动化握手，保留受限回退与诊断计数。最终源码重建后包 22,159,012 字节，SHA-256 `3cff818807431a56735136a9efb098e0a97cc329689d768f6ec404b3aa17f539`、MD5 `677b785a2913cd0765760d8e684fe36f`；最终包经设备安装、仅安全重建 SpringBoard 后 daemon 92698、SpringBoard 92811，随后启动 Preferences 新 PID 92829。
- 经认证 MCP 真正调用：`get_ui_elements` 返回 `coverage=complete/nodeCount=89/visitedCount=89/missingFrames=0` 的可读设置元素树；`get_element_at_point(125,275)` 命中“插件”；`wait_for_element("插件")` 约 99ms 正向找到；`tap_element("插件",index=0)` 点中 390×49 行并实际进入插件列表，`wait_for_element("AppData")` 找到，截图验证；`ocr_screen` 约 1.5 秒识别 34–36 段，`get_screen_info`、亮度/音量读取、`list_running_apps`、`get_app_info`、`list_dir` 均返回有效结构。`get_volume=0.5` 同时验证延迟加载音量修复。
- 限制与反例：辅助功能首次启用即时查询曾返回 -25215，等待后连续查询成功；最终重装启动 Preferences 后首次查询已成功。对 SpringBoard 无可用前台 AX PID 的情况返回明确身份错误，不伪造结果。当前 AX 文本节点仍标为 `element/clickable=false`，按标签但非仅 clickable 的点击可用，语义分类偏保守。`run_command("id")` 在系统管理关闭时返回“当前权限开关不允许此操作”，保留门控且未改开关。一次 `tap_element("设置",0)` 命中全屏根节点误导航到无关详情页，随后仅触摸返回，无开关写入。未逐一调用全部46项，不把本轮成功外推。
- 离线：`SKIP_TESTS=1 ./build.sh` exit 0。全量 `./test.sh` 最初传输大包用例瞬态失败，孤立重跑通过；第二次全量 exit 0：Python **402**，30 个主机 shell。原始截图/响应只在忽略的证据目录，不入库。

### AX 语义分类与按角色操作闭环（2026-12-26 续验）

- **真机发现**：上一候选可查询和按标签点击，但返回的 88 个节点全为 `type=element/clickable=false`。iOS 17 的原始类型 @5003 实际返回 `PSTableCell`、`PSSwitchTableCell`、`UISwitch`、`_UITableCellAccessoryButton` 等 UIKit 类名，旧代码只匹配数值表。仅在展示层增加别名不够，因为 `clickable_only`、按 `role` 等待与点击都依赖运行时/宿主统一的语义性判断，且不能把全屏根节点或文本当控件。
- **实现**：`ODAXSession` 集中提供数值兼容与类名精确/后缀识别；`ODAXRuntime` 用该规则在源节点设置 `clickable`，宿主紧凑归一化消费源布尔值或旧 `control`。普通视图、静态文本、分隔线、图像及明确 `clickable=false` 保持不可操作；识别只表示候选动作语义，不保证元素已启用或实际生效。新增纯宿主用例覆盖类名、优先级、负例、数值兼容与显式布尔，并扩展运行时静态合同。
- **最终真机候选**：`SKIP_TESTS=1 ./build.sh` exit 0；包 22,160,724 字节，SHA-256 `d325544aead8cfd5ca07f27ad3b4aaa26185ea54bbe1b0d160cfab845abdfff2`、MD5 `a8f18a7de82ab3405ca5954ce204b366`。经认证上传安装后 daemon 93957，一次 `!safe respring` 后 SpringBoard 94076，`doctor` 三项通过；以 MCP `launch_app` 重启 Preferences 并确认前台后开始真机交互测试。
- **按角色闭环**：预热后 `get_ui_elements(clickable_only=true)` 为 28 个 `control/clickable=true` 节点，其中 14 个表格/账户行、13 个 `_UITableCellAccessoryButton`、1 个原生 `UISwitch`；不再混入 `PreferencesAppController`、UILabel、UIWindow、分隔线或普通视图。`get_element_at_point(215,276.83)` 返回 390×49“插件”行的元素；`wait_for_element(text="AppData",role="control")` 在根页返回未找到；`tap_element(text="插件",role="control",index=0)` 仅匹配 1 项并命中行中点 `(215,276.83)`，随后真实截图显示插件列表；在该页等待“AppData”仅用约 78ms 即找到；最后 MCP 触摸返回设置根页，截图复核正常。没有变换业务开关或默认令牌。
- **剩余观察**：安全 respring 后启动 Preferences 的首个立即查询返回 91 个含临时节点的树，12 个 `PSTableCell` 标签为空（账户行仍为 `APPLE_ACCOUNT`）；随后稳定查询为 88 个节点，所有待操作行有完整标签。这是本轮实际观察到的 AX 冷启动延迟，没有把第一次结果算作标签完整验收，也未声称已消除该延迟。全程仅导航/读取/截图，未整机重启；原始响应和截图在忽略目录。
- **离线回归**：最终源码全量 `./test.sh` exit 0，Python **402** 项、31 个主机 shell，AX 宿主测试 **192** 个断言通过。真机候选由同一源码构建后实装；文档同步不改写候选。原始 MCP 响应、截图只保留在本机忽略的证据目录。

### MCP 核心交互与等待反例（2026-12-26 续验）

- **滑动与拖拽**：`swipe_screen` 从设置根页向上滑后截图显示通知、通用等较低行，再向下滑恢复顶部；随后先用 `drag_and_drop` 从 `(400,820)` 按住 150ms、分步上拖到 `(400,300)`，截图同样显示列表下段，再反向拖回顶部。两条工具均实际改变滚动位置，未打开其他页面或修改业务设置。
- **多击、长按、路径拖拽**：通过 MCP 启动系统计算器，截图确认旧值为非零后先点 AC 清到 0；`double_tap(163,610,interval=120)` 后显示 55，回执记录 120ms 间隔；再次清到 0 并 `kill_app`，前台返回主屏。主屏 `long_press(66,662,duration=850)` 使图标进入抖动编辑态，`press_home` 退出且未删除、移动图标。`drag_and_drop` 在设置表滚动而不是跨应用拖放文件；未将滚动成功外推为任意落点/复杂路径。
- **输入与按键**：设置搜索框由远程触摸聚焦，`input_text` 输入“蓝牙”后系统实际显示蓝牙结果；`type_text("X")` 逐字符追加后截图显示“蓝牙X”且结果消失，`press_key("backspace")` 删除 X 后结果恢复，`press_key("escape")` 清空输入并收起键盘。实际测试的是系统设置搜索框和当前输入法，非任意受保护输入框。
- **剪贴板**：`get_clipboard` 读取既有内容但不记录原值；`set_clipboard` 写入临时中文测试串，再由 `get_clipboard` 读回同值；随后将先前读到的原值写回并读回确认。未读取其他应用隐私存储。
- **应用、按键、深链**：`get_frontmost_app` 返回当前设置，`press_home` 后返回 SpringBoard 且截图为主屏，`launch_app(com.apple.Preferences)` 再确认其前台；计算器同样完成启动、操作、终止并回设置。`open_url(prefs:root=General&path=About)` 约 3.1 秒返回成功，真实截图显示系统“关于本机”；该截图含设备标识，只保存在本机忽略目录，不写入报告或提交。
- **等待反例**：`wait_for_disappear` 对仍可见的文本在超时后给出未消失结果；导航离开该文本所在页面后再调用，及时返回已消失并截图确认设置根页。验证的是该工具的正反例，不把请求返回等同于目标已消失。

### Vision OCR 权限根因与最终复验（2026-12-26 续验）

- **故障**：旧 worker 在 iOS 17 真机运行 Vision 时错误为 `Failed to create CVPixelBuffer ... Format = '420f' (NSOSStatusErrorDomain:-6662)`。将输入改为显式 BGRA 仍失败；仅从 Preferences 子进程切换到根上下文直接请求也复现旧错误，不能把它简单归为单个调用者的 sandbox。
- **内核证据**：通过 MCP `get_syslog(level=all)` 读取真实 `structuredContent`，定位到 `odebug-ocr-worker` 的 IOSurface 创建失败及 kernel `deny(1) iokit-open-user-client`，明确涉及 `AGXDeviceUserClient`、`AppleJPEGDriverUserClient`、`IOSurfaceRootUserClient`，并提示写入 `com.apple.security.iokit-user-client-class`。有效日志只摘取相关最小证据保存在忽略目录，未保存或提交完整系统日志。
- **代码修复**：`ocr-worker/entitlements.plist` 保留原有权限，增加只含上述三类的数组；`VisionOCR.mm` 的输入由 Vision 隐式转换改为显式 BGRA `CVPixelBuffer`，逐项处理创建/锁定/绘制/解锁失败并释放；`CoreVideo` 加入链接。此处权限 allowlist 是根因修复，BGRA 是独立可读、可校验的改进。`tools/stage_ocr_worker.sh` 增加授权文件哈希 stamp、独立 Theos 工程/暂存目录与每次增量构建，避免授权或源码更改后静默复用旧 worker；新增 `tests/test_vision_ocr_contract.py` 三项。
- **最终设备验证**：最终包 22,161,356 字节，SHA-256 `21962c491112b5a5d818485c2ebeae39320d7140ad426c63a301dbea923a9c82`、MD5 `b518ede988503de1aa4fa6c72e9c2a1f`。经认证上传后 `!dpkg` exit 0，`doctor` 三项通过；设备 worker 为 13,634,752 字节 `0755`，宿主签名二进制 MD5 `84771bd3057cba34d29945dd69e71f86`，设备 `ldid -e` 已核对三项 IOKit 客户端。最终包真实 MCP 结果：Vision fast（en-US）303ms 识别 14 段，accurate（zh-Hans、en-US）546ms 识别 25 段，PaddleOCR 1365ms 识别 34 段；`describe_screen(include_ocr=true,include_screenshot=false,engine=vision,fast=true)` 432ms 返回 28 个元素并标明 accessibility+ocr。同功能前序授权修订版还测得 `get_device_info` 25ms、`get_crash_logs(limit=2)` 399ms 有界结构，以及设备根上下文显式 worker 请求返回含 `texts`、`recognition` 的 1,513 字节结果。未修改系统设置/默认令牌、未整机重启；本轮未新增 respring，已删除临时诊断文件。
- **边界**：最终包实装后复核的是当前竖屏、设置页面可见文字；未把这组结果外推为所有语言、旋转、ROI、低置信度、异常输入或长时间内存压力。最终注释修订后重新构建、安装并实跑四种 OCR 路径；源树、最终包和已部署 worker 一致。
- **离线**：`SKIP_TESTS=1 ./build.sh` exit 0，实际编译 Vision、链接并签名新 worker；全量 `./test.sh` exit 0，Python **405** 项通过，31 个主机 shell 脚本通过。回归包括显式像素格式、失败释放、权限精确集合、增量重签与主机旧合同；真机授权与识别另以设备结果证明。

### 实际回滚往返与最终版本恢复（2026-12-26）

- 为验证备份恢复可用，而不是只核验归档内容，将已安装的最终候选和备份回滚包暂存到设备临时目录，核对宿主／设备副本哈希后，用已认证的 daemon `!dpkg` 安装回滚包。安装请求后连接中断，只有空换行返回；随后 4322 与 8090 拒绝连接，插件普通命令因无法转发只返回连接失败，等待后 `!ps odebugd` 仍为 0 条、没有自动恢复守护。SpringBoard 之后自然重建，载入旧插件；旧插件本地帮助和本地只读命令可用，但没有新版的 `!text`、`!key`、`!get` 命令。故此次实际回滚**没有通过“安装后自动恢复完整服务”的验收**，不能把备份包存在或 dpkg 返回当作无中断回滚。
- 恢复过程中使用插件本地 `!shot` 写截图、`!tap` 与 URL 打开 Filza，借 USB 转发的既有 SSH 身份只读取回截图、检查进程和安装状态；没有修改默认令牌、业务配置或整机重启。Filza 的 root 安装终端实际执行 `dpkg -i`，重装宿主已核验的最终候选并完成后处理：`/usr/bin/odebugd` 89707 启动，4321/4322/8090 重新监听。
- 新 daemon 与仍在内存中的旧插件组合时，首次 `status.read` 仍报告“尚未就绪（已收 88 字节）”，`/health` remote 为 0；说明只替换 daemon 还不足以恢复整套服务。随后经旧插件只触发一次 `!safe respring`，SpringBoard 更新为 89833，daemon 89707 保持存活。此时 `status.read ok=true`、内部 98 项、`operator_loaded=true`、version `1.0.203`、快照年龄 0.93 秒；认证 `/health` 为 ok、46 工具＝14 local＋32 remote；`doctor` 三项通过，真实截图为可正常操作的主屏幕。最终源码与回归测试未因恢复操作改动；这次记录同时暴露了回滚后处理需继续修复，安全回滚仍列未通过。

### 回滚后处理修复与加固候选真机复验（2026-12-26）

- **未通过项的根因**：原始回滚归档的数据成员 `usr/bin/odebugd`、`usr/libexec/odebug_rescue_launcher`、`odebug-ensure-safe-marker`、`odebug-rescue` 都是 `0644`。`dpkg` 解包保留权限，设备本地签名只处理签名，不会补可执行位，launchd 因而不能重新启动旧 daemon。原坏归档保留不改，作为根因证据。
- **修复**：`layout/DEBIAN/postinst` 在签名及 launchd 探测前调用 `ensure_executable()` 恢复包内工具为 `0755`，并用 `-f` 查找实际 `.jbroot` 内的包文件，兼容文件已经落盘但暂时不能执行的情况。重打包工具在临时副本上修正并验证归档，逐成员保留原有内容、符号链接及非可执行权限；默认拒绝覆盖已有回滚包，也不污染源备份。
- **加固最终候选**：`SKIP_TESTS=1 ./build.sh` exit 0；`packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` 22,152,984 字节，SHA-256 `184682146f9e9e674dd84e4c126cc30b6a008d9aa0fae53cfa54326101e3c847`，MD5 `9f79b33044974778ecab21f03cded52b`。包内 daemon、救援启动器、两个辅助件及 Settings 均为 `0755`；预检全部通过。修正回滚包 366,884 字节，MD5 `920ac03e709da887ef6cb65e0eaf3325`，宿/设备副本校验相同。
- **实际修正回滚**：经认证 daemon 安装修正回滚包后，旧 daemon 自动以 PID 90132 启动，4322 恢复监听；无需 Filza 或手动 respring。`!ls` 显示 daemon `755`，旧 daemon、dylib、Settings 三个 MD5 与原始备份清单一致，`doctor` 三项通过。该版本原生没有 MCP 8090 或 `status.read`，所以这些新接口不可用属于版本边界；实测恢复目标是原始安装版本。
- **恢复并升级最终版**：使用已恢复的旧 daemon 先升级至 `7dc5d201…`，再安装加固候选。加固候选最终 daemon 90474、SpringBoard 90283，4321/4322/8090 开放，`status.read ok=true`、内部 98 能力、操作员已加载、v1.0.203、最后年龄 3.08 秒；认证 health 为 ok、46 工具＝14 local＋32 remote，doctor 三项通过，`dpkg-query` 为 1.0.203。截图和脱敏文本位于本机忽略证据目录；本阶段未整机重启、未手动 respring、默认令牌未改。旧回滚中断账仍保留为历史，最近一次修复往返通过，不外推未完成矩阵。

## 离线验证

- `python3 -m unittest tests.test_batch13_contract tests.test_batch12_contract tests.test_batch11_contract tests.test_batch7_contract` 已通过；英文适配在批次13合同新增布局与完整短译文断言，定向 `test_batch13_contract` 6 项通过。
- 导航阶段全量 `./test.sh`：Python 391 项、30 个主机 shell 脚本通过。运行状态修复新增 `tests/test_status_pipeline_contract.py` 5 项、`tests/test_byte_line_buffer.m/.sh` 原始字节分帧测试、Settings 回环客户端快照响应用例；最终一组源码与测试（含更新的回归合同）实跑 `./test.sh` exit 0：Python **396** 项与 30 个主机 shell 脚本通过。之后只同步文档与验收记录，不改写真机候选；提交前再次运行文档合同和全量复核。
- `SKIP_TESTS=1 ./build.sh`：exit 0，arm64 + arm64e 双架构完成；最终实际包内容与校验值见上表。
- 英文适配后最终候选：22,151,908 字节，SHA-256 `7dc5d201a7fe9482392e504fd49c515d70a80864ffde51c31bdc408927984af1`，MD5 `a0bdb942c4089107be8efefc6bc2e6be`；全量 `./test.sh` exit 0，Python **397** 项、30 个主机 shell 脚本通过。
- 回滚加固后最终候选：22,152,984 字节，SHA-256 `184682146f9e9e674dd84e4c126cc30b6a008d9aa0fae53cfa54326101e3c847`，MD5 `9f79b33044974778ecab21f03cded52b`；新增回滚后处理/归档权限两项回归，全量 `./test.sh` exit 0，Python **399** 项、31 个主机 shell 脚本通过，已安装并真机验证自动回滚及恢复最终候选。

## 尚未完成的验收

- 深浅色、动态字体、增大字体长文、VoiceOver、iPad popover 尚未完整验收；简体、英文、繁体根页及英文/繁体日志页已实机查看，系统已恢复为唯一简体首选。本轮设置根页的深色与浅色系统外观均在实际截图中出现，但仅浅色根页的 AX 分类有本轮新证据，不外推全页面主题适配。
- Token 编辑、MCP 开关/端口写入与重启后监听结果、调试目标 App 注入清单修改、安全模式启用恢复、WLAN 鉴权正反例、其他系统的深浅色外观未完成；MCP 默认 8090 的上述已测子集不等同于这些配置场景。
- 46 项能力的完整矩阵仍在继续：已验状态快照、根页/能力列表、目录、AX 查询/等待/按角色点击、基础手势与按键、剪贴板读写及恢复、应用启停、URL 深链、亮度/音量读取、设备/屏幕/进程/目录/App 信息、受管日志查看导出清理、Vision fast/accurate/描述组合与 PaddleOCR、部分崩溃日志结构。尚未全量覆盖所有正常/异常分支、设置写入、证据包导出、大文件传输与系统管理调试；不把抽样或聚合结果替代逐项全量验收。
- 修正回滚包已实际安装并自动恢复原版 daemon，随后可恢复并升级到加固最终候选；批次16的中断记录保留为历史，最近一次连续往返通过。其余外观、配置、安全模式和逐项工具矩阵仍未完成。
