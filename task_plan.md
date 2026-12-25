# 任务计划：批次 11 Settings 多语言（en / zh-Hans / zh-Hant）

## 目标
补齐重构方案 v3 遗留的设置页多语言资源与运行接线，在不改变工具名、协议、偏好键、端口、令牌值及现有无资源测试语义的前提下，支持英文、简体中文、繁体中文；完成宿主与全量离线测试、双架构离线打包核验、文档、源码快照与 GitHub 推送，真机外观验收单列。

## 步骤与状态
- [x] 审计现有 Settings：确认无 `.lproj`/`.strings`；盘点根页、状态卡片、能力目录、帮助、MCP、令牌与告警的可本地化文字、无障碍文案和格式占位符。
- [x] 新增 Foundation-only 本地化加载器 `Settings/ODSettingsLocalization.h/.m`：三语选择、地区与下划线兼容、资源加载/缓存/重置、缺省原文回退、安全格式化。
- [x] 新增三份 `Settings/Resources/{en,zh-Hans,zh-Hant}.lproj/Localizable.strings`，每份 224 个同键条目；英文完整译文、简体原文、繁体术语，占位符一致。
- [x] 接入设置单元、根控制器、能力列表、帮助、MCP、令牌与状态模型；动态摘要和能力目录按当前语言取值，帮助译文后量高，协议和值不翻译。
- [x] 更新 `Settings/Makefile` 与宿主状态测试链接；新增 `tests/test_settings_localization.m/.sh` 真实编译运行，新增 `tests/test_batch11_contract.py` 11 项。
- [x] 全量 `./test.sh` exit 0：Python 379 项通过，28 个主机 shell 测试全部通过。
- [x] `SKIP_TESTS=1 ./build.sh` exit 0；核验双架构设置二进制、三项 `.lproj`、打包后 224 项语义等同源表、无退役 `Root.plist` 或 `.DS_Store`。
- [x] 文档：README 多语言说明、台账多语言行与批次11节、`docs/merge/04-progress.md` 顶部批次11段、本计划与发现/进度。
- [x] 生成 `docs/merge/snapshots/OpenDebug-11-src.tar.gz`、`OpenDebug-11-src-sha256.txt` 并更新快照索引；tar 被忽略不入库，索引记录实测哈希。
- [x] 提交本批变更并推送 `origin/main`，核对工作区和远端提交一致（哈希见 Git 历史与本轮交付报告）。

## 约束
不连手机、不安装/重载、不动 FLEX、默认令牌保持 `opendebug`；不把静态/宿主验证说成真机外观验收。Git 提交与推送遵循用户每完成一步功能即持续提交的要求，只提交源码、资源、测试和文档，不提交仓库忽略的本地产物。
