# 批次 13 发现与决定

- 历史：批次 11 多语言与批次 12 日志导出/清理的离线结论不变；真机阶段开始后，先前“未连接手机”等仅作为历史验证范围，不再代表当前状态。现场 Token 保持既有配置，不在报告或源码中写入实际值。
- 真机首要缺陷不是日志协议：Settings 根页开关和返回有反应，但自绘链接点击停顿。仅设置 specifier 的 `target = self` 不足以让 Preferences 路由；最终选择 `cellType = PSLinkCell`、保留 `detailControllerClass` 并在 `tableView:didSelectRowAtIndexPath:` 中显式创建详情 UIViewController 后推入当前导航栈。无详情类交父类，取消选中在推入前执行。
- 为什么不用手写触摸选择逻辑替代：显式路由仍复用 Settings 原生表选择、返回和详情类，只补足自定义 specifier 缺失的路径；真实设备验证了中途包仍失败，因此必须以最终安装包复验为准。
- `PSLinkCell` 的原生 accessory 会与自定义 `ODSettingsLinkCell` 的 chevron 重叠。所以保留自定义绘制以实现状态、本地化无障碍与布局一致性，在父类刷新和自定义箭头设置后同时清除 `accessoryType` 与 `accessoryView`。仅改隐藏状态不够，系统仍在右侧布局第二个控件。
- 离线测试捕获不了 PreferenceLoader/Preferences 的运行时路由与 accessory 行为；真机验收是必要的集成证据。新增合同锁定 owner、链接类型、push 分支、空详情回退、所有详情类注册和 accessory 清理，不把字符串合同冒充真机测试。
- 日志页真机行为与离线设计一致：长期日志尾部读用上限截断；分享面板显示实际附件；取消是真正的无操作；确认后多个大日志被截断并产生少量新日志，daemon 与 Preferences 存活。分享面板中的附件大小与 UI 报告可见，但未独立取得沙盒附件逐字节比对，不主张超出证据的校验。
- 设备上同时存在其他 HID、respring 与旧悬浮诊断工具，出现额外窗口切换或 3D 视图时根据 PID、守护日志和恢复后截图辨别；不误判为候选崩溃。重启 Preferences 进程是为加载更新后的 Settings bundle。
- 未完成项仍包括多语言真机外观、深浅色、字号、VoiceOver、配置写入、安全模式、WLAN 鉴权与全量工具矩阵；根页 0/46 与未知/未支持仅记录为观测，尚未完成其状态来源的验收，不急于宣称缺陷。
- 退出条件：修复与离线回归落盘、文档如实区分实测/未测、Git 提交并推送、设备保持健康。最终全量 `./test.sh` 为 Python 391 项与 30 个 shell 脚本通过；后续继续已列验收矩阵，不以此次修复替代全量验收。
