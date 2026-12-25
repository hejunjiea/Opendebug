# 批次 11 进度：Settings 多语言

- [x] 盘点 Settings 控制器、模型与单元格的中文文案、无障碍标签和格式串，确认此前无本地化资源。
- [x] `ODSettingsLocalization.h/.m`：三语覆盖与首选语言解析、下划线地区兼容、资源读取／缓存／重置、缺省原文回退、`ODSettingsLocalizedFormat` 与动态状态。
- [x] 三份资源 `Settings/Resources/{en,zh-Hans,zh-Hant}.lproj/Localizable.strings`，各 224 项、键集合一致、占位符一致。
- [x] 接线 Cells、Root、Capabilities、MCP、Token、Help、Status；帮助先翻译再量高，能力 getter 动态本地化，标识／端口／令牌不译。
- [x] Makefile 打包 `.lproj`、宿主状态测试链接新模块；新增 `tests/test_settings_localization.m/.sh` 与 `tests/test_batch11_contract.py`（11 项）。
- [x] 离线原生设置测试通过；全量 `./test.sh` exit 0：Python 379 项通过，28 个主机 shell 测试通过。
- [x] `SKIP_TESTS=1 ./build.sh` exit 0；实测 deb 22,135,356 字节，SHA-256 `75cec86909fed4730a203bdf36b8ca28401ad52efb6d347f86e1809208543448`。
- [x] 解包核验：`OpenDebugSettings` 为 `arm64 + arm64e`，三表已转为二进制 plist 并与 224 项源表逐键相同；无 `Root.plist`、无 `.DS_Store`。
- [x] 文档：README、台账多语言行与批次11说明、04-progress、planning 三文件。
- [x] 快照 `OpenDebug-11-src.tar.gz` 与 `src` 哈希清单；快照哈希、字节与条目记录在 `docs/merge/snapshots/README.md`（索引不纳入归档）。
- [x] 提交并推送 `origin/main`，远端与本地最终提交核对一致。
- 未做／保留：真机设置外观、深色模式、字号、VoiceOver、系统语言切换验收；未安装或重载设备，未改 FLEX、默认令牌或 `src/`；日志导出／清理和超大文件继续拆分仍属后续。
