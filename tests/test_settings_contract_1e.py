from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class SettingsContract1ETests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_new_settings_files_exist_and_stay_bounded(self):
        names = (
            "ODSettingsRootController",
            "ODSettingsCapabilitiesController",
            "ODSettingsTokenController",
            "ODSettingsHelpController",
            "ODSettingsCells",
            "ODSettingsStatus",
        )
        for name in names:
            for extension in (".h", ".m"):
                relative = f"Settings/{name}{extension}"
                path = ROOT / relative
                with self.subTest(file=relative):
                    self.assertTrue(path.is_file())
                    self.assertLessEqual(
                        len(path.read_text(encoding="utf-8").splitlines()), 800
                    )

    def test_legacy_root_retired_and_altlist_vendored(self):
        self.assertFalse((ROOT / "Settings/TANOpenDebugRootController.h").exists())
        self.assertFalse((ROOT / "Settings/TANOpenDebugRootController.m").exists())
        self.assertFalse((ROOT / "Settings/Resources/Root.plist").exists())
        self.assertFalse((ROOT / "Settings/TANOpenDebugAltListController.m").exists())
        vendor = ROOT / "Settings/Vendor/AltList"
        self.assertGreaterEqual(len(list(vendor.glob("*.m"))), 12)
        self.assertGreaterEqual(len(list(vendor.iterdir())), 20)
        self.assertTrue((vendor / "TANOpenDebugAltListController.m").is_file())
        entry = self.read("Settings/Resources/OpenDebugSettings.plist")
        self.assertIn("<string>ODSettingsRootController</string>", entry)
        self.assertIn("<string>OpenDebugSettings</string>", entry)
        self.assertNotIn("TANOpenDebugRootController", entry)

    def test_settings_makefile_targets_ios15_and_links_new_sources(self):
        makefile = self.read("Settings/Makefile")
        self.assertIn("TARGET := iphone:clang:latest:15.0", makefile)
        self.assertIn("ARCHS = arm64 arm64e", makefile)
        common = makefile.index("include $(THEOS)/makefiles/common.mk")
        self.assertLess(makefile.index("TARGET :="), common)
        self.assertLess(makefile.index("ARCHS ="), common)
        for token in (
            "ODSettingsRootController.m",
            "ODSettingsCapabilitiesController.m",
            "ODSettingsTokenController.m",
            "ODSettingsHelpController.m",
            "ODSettingsCells.m",
            "ODSettingsStatus.m",
            "../src/shared/ODStatusSnapshot.m",
            "Vendor/AltList/TANOpenDebugAltListController.m",
            "-fobjc-arc",
            "-I../src/shared",
        ):
            self.assertIn(token, makefile)

    def test_capability_catalog_matches_mcp_contract(self):
        ledger = self.read("docs/merge/01-tool-ledger.md")
        expected = set()
        for line in ledger.splitlines():
            match = re.match(r"\|\s*\d+\s*\|\s*([a-z_]+)\s*\|", line)
            if match:
                expected.add(match.group(1))
        self.assertEqual(len(expected), 46)

        adapter = self.read("src/daemon/ODMCP.m")
        block = adapter[
            adapter.index("ODMCPContractToolNames"):adapter.index(
                "ODMCPSupportedProtocolVersions"
            )
        ]
        self.assertEqual(set(re.findall(r'@"([a-z_]+)"', block)), expected)

        status = self.read("Settings/ODSettingsStatus.m")
        catalog_block = status[
            status.index("ODSettingsBuildCatalog"):status.index("ODSettingsGroupOrder")
        ]
        rows = re.findall(
            r'@\[@"([a-z_]+)",\s*@"[^"]+",\s*@"[^"]+",\s*ODSettingsGroup\w+,\s*@"(view|control|system)"\]',
            catalog_block,
        )
        self.assertEqual(len(rows), 46)
        self.assertEqual({name for name, _ in rows}, expected)
        self.assertEqual({risk for _, risk in rows}, {"view", "control", "system"})

        order = status[
            status.index("ODSettingsGroupOrder"):status.index("@implementation ODSettingsStatus")
        ]
        order = order[order.index("return @"):]
        self.assertEqual(len(re.findall(r"ODSettingsGroup\w+", order)), 5)
        for group in (
            "ODSettingsGroupScreen",
            "ODSettingsGroupButtons",
            "ODSettingsGroupApps",
            "ODSettingsGroupDevice",
            "ODSettingsGroupFiles",
        ):
            self.assertIn(group, catalog_block)
            self.assertIn(group, order)

    def test_status_logic_preferences_and_three_states(self):
        status = self.read("Settings/ODSettingsStatus.m")
        self.assertIn('@"com.tanyou.opendebug.settings"', status)
        self.assertNotIn('@"com.tanyou.opendebug.status"', status)
        self.assertNotIn("ODStatusStore", status)
        self.assertIn("summaryForSnapshotAtDate:", status)
        self.assertIn('static NSString * const ODSettingsDefaultToken = @"opendebug"', status)
        self.assertIn("CFPreferencesSetAppValue", status)
        self.assertIn("CFPreferencesAppSynchronize", status)
        for token in (
            "ODSettingsAllowViewKey",
            "ODSettingsAllowControlKey",
            "ODSettingsAllowSystemKey",
            "ODSettingsWLANKey",
            "ODSettingsTokenKey",
            "ODSettingsSafeModeKey",
            "ODSettingsSafeModeFlagPath",
            "ODSettingsSafeModeOnNotification",
            "ODSettingsSafeModeOffNotification",
        ):
            self.assertIn(token, status)
        compact_status = re.sub(r"\s+", "", status)
        self.assertIn("ODSettingsAllowViewKeydefaultValue:YES", compact_status)
        self.assertIn("ODSettingsAllowControlKeydefaultValue:YES", compact_status)
        self.assertIn("ODSettingsAllowSystemKeydefaultValue:NO", compact_status)
        self.assertIn("ODSettingsWLANKeydefaultValue:NO", compact_status)
        for token in (
            "ODSettingsCapabilityStateUnsupported",
            "ODSettingsCapabilityStateDisabled",
            "ODSettingsCapabilityStateEnabled",
            "@\"可用\"",
            "@\"未开启\"",
            "@\"未支持\"",
            "availabilityAtDate:now",
        ):
            self.assertIn(token, status)
        self.assertIn("@\"未知\"", status)
        self.assertIn("@\"未就绪\"", status)
        self.assertIn("@\"运行中\"", status)
        self.assertIn("@\"WLAN\"", status)
        self.assertIn("@\"本机\"", status)

    def test_root_switches_confirm_and_safe_mode_notification(self):
        root = self.read("Settings/ODSettingsRootController.m")
        for token in (
            "ODSettingsAllowViewKey",
            "ODSettingsAllowControlKey",
            "ODSettingsAllowSystemKey",
            "ODSettingsWLANKey",
            "ODSettingsSafeModeKey",
            "ODSettingsStatus setBoolValue:",
            "ODSettingsStatus boolValueForKey:",
            "od_presentConfirmWithTitle:",
            "UIAlertActionStyleDestructive",
            "CFNotificationCenterPostNotification",
            "CFNotificationCenterGetDarwinNotifyCenter",
            "fileExistsAtPath:ODSettingsSafeModeFlagPath",
            "ODSettingsSafeModeOnNotification",
            "ODSettingsSafeModeOffNotification",
            "od_reloadSpecifiers",
            "UIRefreshControl",
            "TANOpenDebugAltListController",
        ):
            self.assertIn(token, root)
        compact = re.sub(r"\s+", "", root)
        self.assertIn("ODSettingsAllowSystemKey]&&on", compact)
        self.assertIn("ODSettingsWLANKey]&&on", compact)
        self.assertIn("CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter()", compact)
        self.assertNotIn("createFileAtPath", root)
        self.assertNotIn("removeItemAtPath", root)
        self.assertNotIn("writeToFile", root)
        self.assertIn("maskedToken", root)

    def test_token_help_and_capability_ui(self):
        token = self.read("Settings/ODSettingsTokenController.m")
        self.assertIn("pendingToken", token)
        self.assertIn("currentToken", token)
        self.assertEqual(token.count("saveToken:"), 1)
        self.assertIn("令牌不能为空", token)
        self.assertIn("重启 SpringBoard", token)

        help_text = self.read("Settings/ODSettingsHelpController.m")
        for heading in (
            "怎么连接",
            "三个端口",
            "AI 与电脑工具",
            "旧控制台命令速查",
            "排错",
            "安全须知",
            "关于",
        ):
            self.assertIn(heading, help_text)
        self.assertIn("手机操作员", help_text)
        self.assertNotIn("逻辑运算器", help_text)
        self.assertIn("CFBundleVersion", help_text)
        self.assertIn("构建 %@", help_text)

        capabilities = self.read("Settings/ODSettingsCapabilitiesController.m")
        self.assertIn("UISearchController", capabilities)
        self.assertIn("updateSearchResultsForSearchController", capabilities)
        self.assertIn("没有匹配的功能", capabilities)
        self.assertIn("全部功能", capabilities)
        self.assertIn("odStateTitle", capabilities)
        self.assertIn("odState", capabilities)

        cells = self.read("Settings/ODSettingsCells.m")
        for token in (
            "动态调试 · 操控手机",
            "● %@",
            "可用功能",
            "手机操作员",
            "连接方式",
            "systemGreenColor",
            "systemOrangeColor",
            "systemGrayColor",
        ):
            self.assertIn(token, cells)

    def test_open_settings_entry_and_help_structure(self):
        plist = self.read("Settings/Resources/OpenDebugSettings.plist")
        for token in (
            "<key>entry</key>",
            "<string>OpenDebugSettings</string>",
            "<string>ODSettingsRootController</string>",
            "<string>OpenDebug</string>",
        ):
            self.assertIn(token, plist)
        self.assertNotIn("Root.plist", plist)


if __name__ == "__main__":
    unittest.main()
