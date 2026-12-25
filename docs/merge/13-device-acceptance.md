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

## 最终候选

| 项目 | 实测值 |
|---|---|
| 本地文件 | `packages/com.tanyou.odebug_1.0.203_iphoneos-arm64e.deb` |
| 字节数 | 22,150,380 |
| SHA-256 | `4cfc3d8cef170580303d36a2e879a5e5e10f2ae556f2ec8121b66934a649655a` |
| MD5 | `dbced8a4bd3d6fcfac123505b3549f7d` |
| 设备上传副本 MD5 | 与本地一致 |
| 安装状态 | `1.0.203_install ok installed` |
| 安装后的 Settings 二进制 MD5 | `fdc4717bd2ab1eb0563208180e240db6`，与候选包内成员一致 |
| 最终构建后的 daemon | 实际重启、`odebugd` 存活并可应答 |
| 最终宿主连接检查 | 4321 `!screen`、4321 动态 HID 发送自检、4322 `!ps odebugd` 全部通过 |

最终候选保留了批次12的共享导出、回环认证客户端与日志 UI，仅相对已验证的路由修复包增加原生 accessory 去除。最终包重新加载后实际打开根页与运行日志页；之前的路由修复包上已走完导出、确认与清除全链路。最终包上再次点导出也正常出现附件。

## 真机行为证据

### 根页与权限

- Settings → 插件 → OpenDebug 打开简体中文根页；栏目“AI 与电脑工具”、三档权限开关、“全部功能”、MCP、运行日志、WLAN 直连等显示正常。
- 点“查看手机”开关两次，真机由开启变关闭再恢复开启；屏幕返回键、详情返回键与滚动均有效。验收结束时查看手机、操作手机为开启，系统管理为关闭。“调试令牌”值保持为现场既有配置，不在此记录。
- “全部功能”页和 MCP 页已实机打开，显示能力分组、搜索框、MCP 启用开关与 8090 端口。根页与能力页当时显示 0/46 可用、个别状态“未知／未支持”；此读数的来源与三态准确性尚未单独验收，不将其直接当作功能不可用。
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

## 离线验证

- `python3 -m unittest tests.test_batch13_contract tests.test_batch12_contract tests.test_batch11_contract tests.test_batch7_contract`：29 项通过。
- 最终一组代码与文档更新后的全量 `./test.sh`：Python 391 项通过，30 个主机 shell 脚本通过，exit 0。
- `SKIP_TESTS=1 ./build.sh`：exit 0，arm64 + arm64e 双架构完成；最终实际包内容与校验值见上表。

## 尚未完成的验收

- 英文与繁体中文的真机界面、系统语言／地区切换、深浅色、动态字体、增大字体长文、VoiceOver、iPad popover 尚未完整验收。
- Token 编辑、MCP 开关/端口写入与重启后监听结果、调试目标 App 注入清单修改、安全模式启用恢复、WLAN 鉴权正反例、其他系统的深浅色外观未完成。
- 46 项能力逐项实机验证、状态卡片 0/46 与“未知／未支持”的语义确认、全量调试/系统管理工具、崩溃/证据导出、大文件传输与 OCR 等没有在本轮全量验收；不能用本次 UI 与日志成功替代。
- 未实际回滚设备至原始备份来验证恢复流程；仅生成了回滚包并核验。最终决定保留已安装并运行的新版本。
