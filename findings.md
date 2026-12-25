# 批次 11 发现与决定

- 设置页多语言此前没有资源，全部为直接中文字面量，没有 `.lproj`/`.strings`；决定把语言解析、表加载、缓存、回退与安全格式化收敛到 Foundation-only 的 `ODSettingsLocalization`，不在各控制器复制译表或语言分支。
- 首选语言和覆盖值需要区分：显式 `zh-Hant`/`zh-TW`/`zh-HK`/`zh-MO` 与 `zh_HK` 等下划线写法稳定映射到繁体，`zh-Hans`/`zh-CN`/其他中文到简体；系统首选链先匹配首个受支持语言，否则英文。运行只读系统语言，测试通过 `ODEBUG_SETTINGS_LANG`、`ODEBUG_SETTINGS_RESOURCES` 与 `reset` 注入。
- 缺资源或键时返回 key，而不是强制英文：这保留未带资源的宿主测试期望，也为损坏／缺项资源提供确定性回退；缺项由直接跨表一致性合同另测，不能让回退掩盖发布漏项。
- 能力与状态模型曾被 `dispatch_once` 缓存；若在 init 中提前翻译，切换语言会保留陈旧文本。决定模型只存原文，getter 按当前语言查表；分组统计和分组名匹配也使用显示名称，避免英文／繁体分组不能归类。
- 界面文案在共享加载器与单元格集中处理，动态属性经 `odTitle`／`odSubtitle`／`odValue`／`odStateTitle`／`odBody`／`odPlaceholder` 读取；帮助正文必须在翻译后量高，避免英文长度按原中文计算而裁切。命令名、能力标识、协议关键字、数值、偏好键、默认令牌及日志正文不翻译。
- 不改部署加载路径：资源由 `Settings/Makefile` stage 后复制进现有 `OpenDebugSettings.bundle/<语言>.lproj`；Theos 正常把表编译为 Apple 二进制 plist，因此核验用 `plistlib` 逐键比较包内 224 项与源表，而不是要求包内字节等于 UTF-8 OpenStep 源文本。
- 宿主状态脚本只编译部分模型，未发现能力控制器的格式调用括号笔误；完整 Theos arm64/arm64e 编译发现并修复。结论：宿主编译测试不能替代真实交叉编译，资源存在也不能替代解包检查。
- 约束与范围：没改 `src/`、MCP、daemon、令牌默认或偏好，没连手机、没安装/重载、没动 FLEX。离线已验证表内容、原生编译、回退与动态语言切换；真机设置页外观、深浅色、字号、VoiceOver 与系统语言实际切换仍待设备验收。剩余工作还有日志导出／清理界面及过大动态调试文件／`ODMCP.m` 的继续拆分。
