from pathlib import Path
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = ("en", "zh-Hans", "zh-Hant")
ENTRY = re.compile(r'^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)";$')
PLACEHOLDER = re.compile(r"%(?:%|@|l?[du]|s)")


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8")


def parse_strings(relative):
    """Parse the generated OpenStep strings table and reject silent duplicates."""
    entries = {}
    for number, line in enumerate(read(relative).splitlines(), 1):
        if not line or line.startswith("/*"):
            continue
        match = ENTRY.fullmatch(line)
        if match is None:
            raise AssertionError("%s:%d is not a quoted string entry" % (relative, number))
        key = json.loads('"' + match.group(1) + '"')
        value = json.loads('"' + match.group(2) + '"')
        if key in entries:
            raise AssertionError("%s:%d duplicates %r" % (relative, number, key))
        entries[key] = value
    return entries


class Batch11ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tables = {
            language: parse_strings(
                "Settings/Resources/%s.lproj/Localizable.strings" % language
            )
            for language in LANGUAGES
        }

    def test_three_complete_equivalent_tables(self):
        expected = set(self.tables["en"])
        self.assertEqual(len(expected), 224)
        for language in LANGUAGES:
            self.assertEqual(set(self.tables[language]), expected, language)
        for language in ("en", "zh-Hans", "zh-Hant"):
            directory = ROOT / "Settings" / "Resources" / (
                language + ".lproj"
            )
            self.assertEqual(
                [path.name for path in directory.iterdir()],
                ["Localizable.strings"],
            )

    def test_simplified_and_traditional_have_real_distinct_translations(self):
        simplified = self.tables["zh-Hans"]
        traditional = self.tables["zh-Hant"]
        english = self.tables["en"]
        self.assertTrue(all(simplified[key] == key for key in simplified))
        differences = [key for key in simplified if simplified[key] != traditional[key]]
        self.assertGreaterEqual(len(differences), 200)
        self.assertEqual(traditional["调试令牌"], "除錯令牌")
        self.assertEqual(traditional["已开启"], "已開啟")
        self.assertEqual(traditional["端口无效"], "連接埠無效")
        self.assertEqual(traditional["使用说明"], "使用說明")
        self.assertEqual(english["调试令牌"], "Debug Token")
        self.assertEqual(english["使用说明"], "Help")
        self.assertEqual(english["端口无效"], "Invalid Port")
        self.assertEqual(traditional["好"], "好")

    def test_english_table_is_localized_without_chinese_prose(self):
        for key, value in self.tables["en"].items():
            self.assertFalse(
                re.search(r"[\u3400-\u9fff]", value),
                "English value contains Han characters for %r: %r" % (key, value),
            )
            if re.search(r"[\u3400-\u9fff]", key) and key != "好":
                self.assertNotEqual(value, key, key)
            self.assertEqual(value, value.rstrip(), key)
            if key.startswith("\n"):
                self.assertEqual(len(value) - len(value.lstrip("\n")), 2, key)
            else:
                self.assertEqual(value, value.lstrip(), key)
        # Only the interpunct, en dash and arrow are intentionally non-ASCII.
        self.assertEqual(
            {char for value in self.tables["en"].values() for char in value if ord(char) > 127},
            {"·", "–", "→"},
        )
        self.assertEqual(
            self.tables["en"]["令牌用于 4321 插件控制台、4322 odebugd 与 8090 MCP。\n"
                            "修改后需重启 SpringBoard，odebugd 也要重启才读取新令牌；留空不会保存。"],
            "Tokens are used by the 4321 plugin console, 4322 odebugd and 8090 MCP.\n"
            "Restart SpringBoard after changing it; odebugd must also restart to read the new token. "
            "An empty value is not saved.",
        )

    def test_printf_contract_is_preserved_in_every_language(self):
        for key, source in self.tables["zh-Hans"].items():
            expected = PLACEHOLDER.findall(source)
            for language in LANGUAGES:
                value = self.tables[language][key]
                self.assertEqual(
                    PLACEHOLDER.findall(value), expected,
                    "%s changed placeholders for %r" % (language, key),
                )
                self.assertNotIn(
                    "%", PLACEHOLDER.sub("", value),
                    "%s has an unsupported format directive for %r" % (language, key),
                )
            for language in ("zh-Hans", "zh-Hant"):
                value = self.tables[language][key]
                original_newlines = source.count("\n")
                if language == "zh-Hant":
                    # The translated prose may not change command/log line structure.
                    if "\n" in source:
                        self.assertEqual(value.count("\n"), original_newlines, key)

    def test_loader_is_foundation_only_with_explicit_fallbacks(self):
        header = read("Settings/ODSettingsLocalization.h")
        impl = read("Settings/ODSettingsLocalization.m")
        self.assertIn("#import <Foundation/Foundation.h>", header)
        self.assertNotIn("UIKit", header + impl)
        for token in (
            "ODSettingsLocalized",
            "ODSettingsLocalizedFormat",
            "NS_FORMAT_FUNCTION(1, 2)",
            "@interface ODSettingsLocalization",
            "+ (NSArray<NSString *> *)supportedLanguages;",
            "+ (NSString *)currentLanguage;",
            "+ (NSDictionary<NSString *, NSString *> *)stringsForLanguage:(NSString *)language;",
            "+ (NSString *)localizedStringForKey:(NSString *)key;",
            "+ (void)reset;",
        ):
            self.assertIn(token, header)
        for token in (
            '@"ODEBUG_SETTINGS_LANG"',
            '@"ODEBUG_SETTINGS_RESOURCES"',
            "[NSLocale preferredLanguages]",
            "@\"hant\"",
            "@\"tw\"",
            "@\"hk\"",
            "@\"mo\"",
            "NSPropertyListSerialization",
            "NSPropertyListOpenStepFormat",
            "@synchronized (self)",
            "sODSettingsTableResourcePath",
            "return key;",
            "initWithFormat:localized arguments:arguments",
        ):
            self.assertIn(token, impl)
        self.assertIn('return @[@"en", @"zh-Hans", @"zh-Hant"];', impl)
        self.assertIn("return @\"en\";", impl)

    def test_cells_cover_all_visible_copy_and_accessibility(self):
        cells = read("Settings/ODSettingsCells.m")
        self.assertIn('#import "ODSettingsLocalization.h"', cells)
        for key in (
            "动态调试 · 操控手机", "可用功能", "手机操作员", "连接方式",
            "已开启", "已关闭", "显示令牌", "隐藏令牌", "监听端口",
        ):
            self.assertRegex(cells, r"ODSettingsLocalized\(\s*@\"" + re.escape(key) + r"\"" )
        for key in ("%@，%@", "%@，%@，%@"):
            self.assertGreaterEqual(
                len(re.findall(r'ODSettingsLocalizedFormat\(\s*@"' + re.escape(key) + '"', cells)), 1
            )
        for key in ("odTitle", "odSubtitle", "odValue", "odStateTitle", "odBody", "odPlaceholder"):
            self.assertIn('ODSettingsLocalized([specifier propertyForKey:@"' + key + '"]', cells)
        # The long status accessibility format is split across source lines.
        self.assertRegex(cells, r'ODSettingsLocalizedFormat\(\s*@"OpenDebug，%@，%@，功能 %ld/%ld 可用，手机操作员%@，连接方式%@"')
        self.assertEqual(cells.count("ODSettingsLocalizedFormat("), 6)

    def test_help_localizes_before_measuring_and_all_section_titles(self):
        help_source = read("Settings/ODSettingsHelpController.m")
        self.assertIn('#import "ODSettingsLocalization.h"', help_source)
        localized_title = help_source.index("title = ODSettingsLocalized(title")
        localized_body = help_source.index("body = ODSettingsLocalized(body")
        measured = help_source.index("ODSettingsHelpTextHeight(body", localized_body)
        self.assertLess(localized_title, measured)
        self.assertLess(localized_body, measured)
        for key in (
            "使用说明", "怎么连接", "三个端口", "AI 与电脑工具",
            "旧控制台命令速查", "排错", "安全须知", "关于",
        ):
            self.assertRegex(
                help_source, r'ODSettingsLocalized\(\s*@"' + re.escape(key) + '"'
            )
        for key in ("%@（构建 %@）", "%@ · 动态调试与手机操作插件。设置页只负责显示和写偏好，手机操作统一走路由。"):
            self.assertRegex(
                help_source, r'ODSettingsLocalizedFormat\(\s*@"' + re.escape(key) + '"'
            )

    def test_every_settings_controller_uses_shared_localizer(self):
        required = {
            "Settings/ODSettingsRootController.m": [
                "ODSettingsLocalized(name", "ODSettingsLocalized(footer",
                "ODSettingsLocalized(title", "ODSettingsLocalized(message",
                "ODSettingsLocalized(@\"取消\")", "ODSettingsLocalized(@\"好\")",
                "ODSettingsLocalized(@\"\\n\\n当前仍是默认令牌 opendebug",
            ],
            "Settings/ODSettingsMCPController.m": [
                "ODSettingsLocalized(@\"MCP 服务\")", "ODSettingsLocalized(@\"保存\")",
                "ODSettingsLocalized(@\"启用 MCP 服务\")", "ODSettingsLocalized(@\"端口无效\")",
                "ODSettingsLocalized(@\"保存失败\")", "ODSettingsLocalized(@\"已保存\")",
            ],
            "Settings/ODSettingsTokenController.m": [
                "ODSettingsLocalized(@\"调试令牌\")", "ODSettingsLocalized(@\"保存\")",
                "ODSettingsLocalized(@\"令牌不能为空\")", "ODSettingsLocalized(@\"保存失败\")",
                "ODSettingsLocalized(@\"已保存\")",
            ],
            "Settings/ODSettingsCapabilitiesController.m": [
                "ODSettingsLocalized(@\"全部功能\")",
                "ODSettingsLocalized(@\"搜索功能名称、说明或工具名\")",
                "ODSettingsLocalizedFormat(@\"%@（%ld/%ld 可用）\"",
                "ODSettingsLocalized(@\"没有匹配的功能\")",
                "ODSettingsLocalized(@\"换个关键词，或清空搜索查看全部 46 项\")",
            ],
        }
        for relative, fragments in required.items():
            source = read(relative)
            self.assertIn('#import "ODSettingsLocalization.h"', source, relative)
            for fragment in fragments:
                self.assertIn(fragment, source, (relative, fragment))
        for relative in ("Settings/ODSettingsMCPController.m", "Settings/ODSettingsTokenController.m"):
            source = read(relative)
            self.assertRegex(source, r'ODSettingsLocalized\(\s*@"令牌用于 4321' if "Token" in relative else r'ODSettingsLocalized\(\s*@"MCP 是 AI 客户端')
            self.assertRegex(source, r'ODSettingsLocalized\(\s*@"端口范围 1024' if "MCP" in relative else r'ODSettingsLocalized\(\s*@"令牌不能为空"')

    def test_status_catalog_translates_dynamically_not_only_once(self):
        status = read("Settings/ODSettingsStatus.m")
        self.assertIn('#import "ODSettingsLocalization.h"', status)
        for token in (
            "return ODSettingsLocalized(_rawTitle);",
            "return ODSettingsLocalized(_rawSummary);",
            "return ODSettingsLocalized(_rawGroupName);",
            "return ODSettingsLocalized(_rawName);",
            'ODSettingsLocalized(@"可用")',
            'ODSettingsLocalized(@"未开启")',
            'ODSettingsLocalized(@"未支持")',
            'ODSettingsLocalized(@"运行中")',
            'ODSettingsLocalized(@"未就绪")',
            'ODSettingsLocalized(@"已加载")',
            'ODSettingsLocalized(@"已关闭")',
            'ODSettingsLocalizedFormat(@"开启 · %ld", (long)[self mcpPort])',
            'ODSettingsLocalizedFormat(@"%lu 个 App", (unsigned long)[(NSArray *)object count])',
        ):
            self.assertIn(token, status)
        for raw in ("屏幕与界面", "按键与输入", "应用与剪贴板", "设备与系统", "文件与安装"):
            self.assertIn('@"' + raw + '"', status)
        # One shared catalog backs all display paths; no stale localized cache result.
        self.assertNotIn("_title = ODSettingsLocalized", status)
        self.assertGreaterEqual(status.count("ODSettingsLocalized("), 23)

    def test_makefile_and_test_runner_stage_and_link_locales(self):
        makefile = read("Settings/Makefile")
        self.assertIn("ODSettingsLocalization.m", makefile)
        self.assertRegex(
            makefile,
            r'cp -R Resources/\*\.lproj "\$\(THEOS_STAGING_DIR\)/Library/PreferenceBundles/OpenDebugSettings\.bundle/"',
        )
        shell = read("tests/test_settings_localization.sh")
        self.assertIn('ODSettingsLocalization.m', shell)
        self.assertIn('clang', shell)
        self.assertIn('test_settings_localization', shell)
        native = read("tests/test_settings_localization.m")
        for language in LANGUAGES:
            self.assertIn(language, native)
        for token in (
            "ODEBUG_SETTINGS_LANG", "ODEBUG_SETTINGS_RESOURCES",
            "ODSettingsLocalization", "ODSettingsLocalizedFormat",
            "reset", "zh-TW", "zh_HK", "missing",
        ):
            self.assertIn(token, native)
        state_shell = read("tests/test_settings_state.sh")
        self.assertIn("ODSettingsLocalization.m", state_shell)

    def test_documentation_reports_localization_scope_and_pending_device_acceptance(self):
        readme = read("README.md")
        self.assertIn("### Settings 多语言", readme)
        for token in (
            "en / zh-Hans / zh-Hant", "Localizable.strings", "ODEBUG_SETTINGS_LANG",
            "ODEBUG_SETTINGS_RESOURCES", "zh-Hant", "zh-TW", "zh-HK",
            "英文", "简体中文", "繁体中文", "缺资源", "原样返回", "Objective-C API",
            "未连接真机", "外观",
        ):
            self.assertIn(token, readme)
        ledger = read("docs/merge/01-tool-ledger.md")
        row = next(line for line in ledger.splitlines() if line.startswith("| 多语言资源（en / zh-Hans / zh-Hant）"))
        self.assertIn("已实现待验证", row)
        self.assertIn("批次11", row)
        self.assertIn("## 8. 批次11 说明", ledger)
        self.assertIn("224", ledger)
        progress = read("docs/merge/04-progress.md")
        self.assertIn("## 11 Settings 多语言", progress)
        self.assertIn("离线测试通过", progress)
        self.assertIn("Settings/Resources/zh-Hant.lproj/Localizable.strings", progress)
        for relative in ("task_plan.md", "findings.md", "progress.md"):
            self.assertIn("批次 11", read(relative))
            self.assertIn("多语言", read(relative))


if __name__ == "__main__":
    unittest.main()
