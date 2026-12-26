from pathlib import Path
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = ("en", "zh-Hans", "zh-Hant")
ENTRY = re.compile(r'^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)";$')
NEW_KEYS = (
    "运行日志", "查看、导出或清理 odebugd 日志", "正在读取运行日志…",
    "正在清理运行日志…", "导出", "导出日志文件", "导出失败", "清理日志",
    "清理运行日志？",
    "仅清理 odebugd 生成的日志；操作不可撤销。当前清理请求会记入新的日志。",
    "清理", "日志已清理", "清理失败", "无法写入临时日志文件，请稍后重试。",
    "未连接到 odebugd。请确认守护进程正在运行后重试。",
    "认证失败或令牌无效。请在“调试令牌”中确认后重试。",
    "等待 odebugd 响应超时，请稍后重试。", "odebugd 返回了无效响应。",
    "odebugd 拒绝了请求",
)


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8")


def strings_table(language):
    result = {}
    path = "Settings/Resources/%s.lproj/Localizable.strings" % language
    for number, line in enumerate(read(path).splitlines(), 1):
        if not line or line.startswith("/*"):
            continue
        match = ENTRY.fullmatch(line)
        if match is None:
            raise AssertionError("%s:%d is not a quoted string entry" % (path, number))
        key = json.loads('"' + match.group(1) + '"')
        if key in result:
            raise AssertionError("%s:%d duplicates %r" % (path, number, key))
        result[key] = json.loads('"' + match.group(2) + '"')
    return result


class Batch12ContractTests(unittest.TestCase):
    def test_shared_export_is_bounded_and_only_manages_daemon_logs(self):
        impl = read("src/shared/ODLogExport.m")
        header = read("src/shared/ODLogExport.h")
        self.assertIn(
            'return @[@"odebugd.log", @"odebugd.out", @"odebugd.err"];', impl
        )
        self.assertIn("512U * 1024U", impl)
        self.assertNotIn("odebug-logreader", impl)
        for token in (
            "lstat(", "O_NOFOLLOW", "O_NONBLOCK", "O_CLOEXEC", "fstat(",
            "st_dev != before.st_dev || st.st_ino != before.st_ino",
            "S_ISREG", "st_nlink != 1", "lseek(", "ftruncate(fd, 0)", "fsync(fd)",
        ):
            self.assertIn(token, impl)
        # Preflight all managed paths before the first destructive truncation.
        self.assertLess(impl.index("Refuse the whole request"),
                        impl.index("ftruncate(fd, 0)"))
        for symbol in (
            "ODLogExportManagedNames", "ODLogExportText", "ODLogExportClear",
            "ODLogExportErrorNotRegularFile", "ODLogExportErrorLinkedFile",
            "ODLogExportDefaultMaxBytes",
        ):
            self.assertIn(symbol, header)

    def test_daemon_keeps_existing_tail_and_routes_new_modes_through_shared_export(self):
        source = read("src/daemon/ODDaemonIO.m")
        self.assertIn('#import "ODLogExport.h"', source)
        for token in (
            '[mode isEqualToString:@"clear"]',
            '[mode isEqualToString:@"export"]',
            "ODLogExportClear(directory, &cleared, &released, &error)",
            "ODLogExportText(gLogPath.stringByDeletingLastPathComponent,",
            "ODLogExportDefaultMaxBytes",
            "tailFileFromEnd(gLogPath, 512 * 1024)",
        ):
            self.assertIn(token, source)
        self.assertIn("已清理 %lu 个日志文件", source)
        self.assertIn("导出日志失败", source)
        self.assertLess(source.index("ODLogExportClear(directory"),
                        source.index("tailFileFromEnd(gLogPath, 512 * 1024)"))

    def test_settings_client_is_loopback_authenticated_and_bounded(self):
        source = read("Settings/ODSettingsLogClient.m")
        for token in (
            "uint16_t const ODSettingsLogClientDefaultPort = 4322;",
            "8U * 1024U * 1024U", "INADDR_LOOPBACK", "SO_NOSIGPIPE",
            "O_NONBLOCK", '@"AUTH %@ %@\\n"', '@"!log export"',
            '@"!log clear"', '@"__ODEBUG_END__\\n"',
            "OpenDebug log export\\n", '@"OK:"', '@"❌"',
            "ODSettingsLogClientErrorInvalidArgument",
            "ODSettingsLogClientErrorTimeout", "ODSettingsLogClientErrorRejected",
            "isfinite(timeout) || timeout <= 0.0",
            "NSCharacterSet whitespaceAndNewlineCharacterSet",
            "if (rc == 0) {", "if (ODSettingsLogNow() >= deadline) return 0;",
        ):
            self.assertIn(token, source)
        header = read("Settings/ODSettingsLogClient.h")
        normalized_header = " ".join(header.split())
        for token in (
            "+ (nullable NSString *)exportLogsWithToken:(NSString *)token port:(uint16_t)port",
            "+ (nullable NSString *)clearLogsWithToken:(NSString *)token port:(uint16_t)port",
            "ODSettingsLogClientResponseKey",
        ):
            self.assertIn(token, normalized_header)

    def test_logs_ui_reads_asynchronously_exports_only_loaded_text_and_confirms_clear(self):
        source = read("Settings/ODSettingsLogsController.m")
        self.assertIn('#import "ODSettingsLogClient.h"', source)
        self.assertIn('#import "ODSettingsLocalization.h"', source)
        self.assertIn("UIViewController", read("Settings/ODSettingsLogsController.h"))
        for token in (
            "self.busy", "dispatch_get_global_queue",
            "dispatch_get_main_queue", "weakSelf",
            "ODSettingsLogClientDefaultPort", "ODSettingsStatus.currentToken",
            "self.loadedText", "writeToFile:path atomically:YES",
            "UIActivityViewController", "UIAlertActionStyleDestructive",
            'ODSettingsLocalized(@"取消")', 'ODSettingsLocalized(@"清理")',
            "self.logView.accessibilityLabel", "self.logView.accessibilityValue",
        ):
            self.assertIn(token, source)
        loading = source.index("- (void)od_loadLogs")
        export = source.index("- (void)od_exportTapped")
        clear = source.index("- (void)od_clearTapped")
        self.assertLess(loading, export)
        self.assertLess(export, clear)
        self.assertIn('alertControllerWithTitle:ODSettingsLocalized(@"清理运行日志？")', source)
        self.assertIn('od_showMessage:ODSettingsLocalized(@"导出失败")', source)
        self.assertIn('od_showMessage:ODSettingsLocalized(@"清理失败")', source)

    def test_root_exposes_logs_without_changing_other_settings(self):
        root = read("Settings/ODSettingsRootController.m")
        self.assertIn('#import "ODSettingsLogsController.h"', root)
        self.assertIn('od_linkSpecifierWithTitle:@"运行日志"', root)
        self.assertIn('detailClass:[ODSettingsLogsController class]', root)
        self.assertIn('@"查看、导出或清理 odebugd 日志"', root)
        makefile = read("Settings/Makefile")
        for name in (
            "ODSettingsLogsController.m", "ODSettingsLogClient.m",
            "ODSettingsLocalization.m",
        ):
            self.assertIn(name, makefile)
        self.assertIn("OpenDebugSettings_FRAMEWORKS = UIKit CoreGraphics", makefile)
        self.assertNotIn("OpenDebugSettings_PRIVATE_FRAMEWORKS", makefile)
        # The daemon already links the wildcard shared sources, no second export implementation.
        self.assertIn("odebugd_FILES = $(wildcard src/shared/*.m)", read("Makefile"))
        self.assertFalse((ROOT / "src/plugin/ODDaemonIO.m").exists())

    def test_added_copy_is_equivalent_and_translated_in_all_three_resources(self):
        tables = {language: strings_table(language) for language in LANGUAGES}
        base = tables["en"]
        self.assertEqual(len(base), 243)
        for language in LANGUAGES:
            self.assertEqual(set(tables[language]), set(base), language)
        root = read("Settings/ODSettingsRootController.m")
        for key in NEW_KEYS:
            self.assertIn(key, tables["zh-Hans"])
            self.assertEqual(tables["zh-Hans"][key], key)
            self.assertNotEqual(tables["en"][key], key)
            if key != "清理":
                self.assertNotEqual(tables["zh-Hant"][key], key)
            self.assertFalse(re.search(r"[\u3400-\u9fff]", tables["en"][key]), key)
            self.assertEqual(set(re.findall(r"%(?:%|@|l?[du]|s)", tables["en"][key])),
                             set(re.findall(r"%(?:%|@|l?[du]|s)", key)), key)
        cells = read("Settings/ODSettingsCells.m")
        self.assertIn(
            'self.odSubtitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odSubtitle"] ?: @"");',
            cells,
        )
        for key in NEW_KEYS:
            explicit = 'ODSettingsLocalized(@"%s")' % key in (
                read("Settings/ODSettingsLogsController.m") + root
            )
            # Root link subtitles are stored as source keys and localized by LinkCell.
            cell_localized = (
                '@"%s"' % key in root
                and 'od_linkSpecifierWithTitle:@"运行日志"' in root
            )
            self.assertTrue(explicit or cell_localized, key)
        self.assertEqual(tables["en"]["运行日志"], "Runtime Logs")
        self.assertEqual(tables["zh-Hant"]["清理日志"], "清理日誌")

    def test_native_and_contract_tests_are_discovered_and_documented(self):
        for relative in (
            "tests/test_log_export.m", "tests/test_log_export.sh",
            "tests/test_settings_log_client.m", "tests/test_settings_log_client.sh",
        ):
            self.assertTrue((ROOT / relative).is_file(), relative)
        export_native = read("tests/test_log_export.m")
        client_native = read("tests/test_settings_log_client.m")
        for token in (
            "ODLogExportText", "ODLogExportClear", "symlink", "hardlink", "FIFO",
            "zero tail limit", "oversized export limit", "export rejects",
        ):
            self.assertIn(token, export_native)
        for token in (
            "exportLogsWithToken", "clearLogsWithToken", "AUTH ", "loopback",
            "Timeout", "Rejected", "InvalidResponse",
        ):
            self.assertIn(token, client_native)
        readme = read("README.md")
        self.assertIn("### 运行日志", readme)
        for token in ("运行日志", "导出", "清理日志", "odebugd-managed", "4322", "未连接真机"):
            self.assertIn(token, readme)
        ledger = read("docs/merge/01-tool-ledger.md")
        self.assertIn("## 9. 批次12 说明", ledger)
        self.assertIn("ODLogExport", ledger)
        self.assertIn("已实现待验证", ledger)
        self.assertIn("243", ledger)
        progress = read("docs/merge/04-progress.md")
        self.assertTrue(progress.startswith("# 执行进度\n\n## 20 真机验收续"))
        self.assertIn("\n## 19 真机验收续", progress)
        self.assertIn("\n## 18 真机验收续", progress)
        self.assertIn("\n## 16 真机验收续", progress)
        self.assertIn("\n## 15 真机验收续", progress)
        self.assertIn("\n## 14 真机验收续", progress)
        self.assertIn("\n## 12 运行日志查看、导出与受管清理", progress)
        for token in ("ODLogExport", "ODSettingsLogClient", "ODSettingsLogsController", "未连接手机"):
            self.assertIn(token, progress)
        for relative in ("task_plan.md", "findings.md", "progress.md"):
            text = read(relative)
            self.assertIn("批次 12", text)
            self.assertIn("日志", text)
        snapshots = read("docs/merge/snapshots/README.md")
        row = next((line for line in snapshots.splitlines()
                    if line.startswith("| 12 | `OpenDebug-12-src.tar.gz`")), "")
        self.assertIn("批次 12", row)
        self.assertRegex(row, r"`[0-9a-f]{64}` \|$")


if __name__ == "__main__":
    unittest.main()
