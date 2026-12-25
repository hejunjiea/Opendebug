from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Batch7ContractTests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_shared_preferences_and_keys(self):
        header = self.read("src/shared/ODPreferences.h")
        impl = self.read("src/shared/ODPreferences.m")
        for name in (
            "ODPreferencesMCPServiceEnabledKey",
            "ODPreferencesMCPServicePortKey",
            "ODPreferencesAuthTokenKey",
            "ODPreferencesBindAllKey",
            "ODPreferencesPortIsValid",
            "ODPreferencesMCPServiceEnabled",
            "ODPreferencesMCPServicePort",
        ):
            self.assertIn(name, header)
        self.assertIn('@"mcpEnabled"', impl)
        self.assertIn('@"mcpPort"', impl)
        self.assertIn('@"debugAuthToken"', impl)
        self.assertIn('@"debugBindAll"', impl)
        self.assertIn("ODPreferencesDefaultMCPServicePort = 8090", impl)
        self.assertIn("ODPreferencesMinimumMCPServicePort = 1024", impl)
        self.assertIn("ODPreferencesMaximumMCPServicePort = 65535", impl)
        for relative in ("src/shared/ODPreferences.h", "src/shared/ODPreferences.m"):
            self.assertLessEqual(len(self.read(relative).splitlines()), 800)
        status_header = self.read("Settings/ODSettingsStatus.h")
        self.assertIn("#define ODSettingsMCPServiceKey ODPreferencesMCPServiceEnabledKey", status_header)
        self.assertIn("#define ODSettingsMCPPortKey ODPreferencesMCPServicePortKey", status_header)

    def test_daemon_reads_preferences_at_startup(self):
        m = self.read("src/daemon/ODDaemonMCP.m")
        self.assertIn('#import "ODPreferences.h"', m)
        self.assertIn("ODDaemonMCPPreferences", m)
        self.assertIn('@"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist"', m)
        self.assertIn("ODPreferencesMCPServiceEnabled(preferences)", m)
        self.assertIn("ODPreferencesMCPServicePort(preferences, &invalidPort)", m)
        self.assertIn("configuration.port = port;", m)
        self.assertNotIn("configuration.port = 8090", m)
        self.assertIn("MCP 服务已按设置关闭", m)
        self.assertIn("已回退默认端口", m)
        self.assertIn('return @"opendebug";', self.read("src/daemon/odebugd.m"))
        mcp = self.read("src/daemon/ODMCP.m")
        self.assertNotIn("绑定 8090 失败", mcp)
        self.assertIn("绑定端口 %u 失败", mcp)

    def test_plugin_refuses_wlan_with_default_token(self):
        console = self.read("src/plugin/TANDebugConsole.m")
        guard = console.index('bindAll && [tan_debugToken() isEqualToString:@"opendebug"]')
        bind = console.index("a.sin_addr.s_addr = bindAll ? htonl(INADDR_ANY)")
        self.assertLess(guard, bind)
        block = console[guard:bind]
        self.assertIn("bindAll = NO;", block)
        self.assertIn("4321 已降级为仅回环", block)
        self.assertIn('NSString *token = @"opendebug";', console)

    def test_settings_mcp_page(self):
        controller = self.read("Settings/ODSettingsMCPController.m")
        for token in (
            "ODSettingsMCPController",
            "ODSettingsSwitchCell",
            "ODSettingsPortCell",
            "ODSettingsMCPServiceKey",
            "ODSettingsMCPPortKey",
            "setIntegerValue:",
            "ODPreferencesPortIsValid",
            "1024–65535",
            "端口无效",
            "重启 odebugd",
            "reloadSpecifiers",
            "defaultValue:YES",
        ):
            self.assertIn(token, controller)
        self.assertLessEqual(len(controller.splitlines()), 800)
        root = self.read("Settings/ODSettingsRootController.m")
        self.assertIn('#import "ODSettingsMCPController.h"', root)
        self.assertIn("ODSettingsMCPController class", root)
        self.assertIn("mcpServiceSummary", root)
        self.assertIn("4321/4322/8090", root)
        self.assertIn("当前仍是默认令牌 opendebug", root)
        cells = self.read("Settings/ODSettingsCells.m")
        self.assertIn("@implementation ODSettingsPortCell", cells)
        self.assertIn("UIKeyboardTypeNumberPad", cells)
        self.assertIn('@"监听端口"', cells)
        self.assertIn("ODSettingsPortCell", self.read("Settings/ODSettingsCells.h"))
        makefile = self.read("Settings/Makefile")
        self.assertIn("ODSettingsMCPController.m", makefile)
        self.assertIn("../src/shared/ODPreferences.m", makefile)
        self.assertIn("ODPreferences.m", self.read("tests/test_settings_state.sh"))

    def test_status_helpers(self):
        status = self.read("Settings/ODSettingsStatus.m")
        for token in (
            "integerValueForKey:",
            "setIntegerValue:",
            "mcpServiceSummary",
            "mcpPort",
            "ODPreferencesMCPServicePort(preferences, NULL)",
            '@"已关闭"',
            '@"开启 · %ld"',
        ):
            self.assertIn(token, status)

    def test_ledger_preferences_row(self):
        ledger = self.read("docs/merge/01-tool-ledger.md")
        row = next(line for line in ledger.splitlines() if line.startswith("| 偏好键 `enabled`"))
        self.assertIn("已实现待验证", row)
        for token in (
            "mcpEnabled",
            "mcpPort",
            "debugAuthToken",
            "debugBindAll",
            "批次7",
            "debugLoggingEnabled",
        ):
            self.assertIn(token, row)


if __name__ == "__main__":
    unittest.main()
