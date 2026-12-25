from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RefactorContract1DTests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_mcp_files_exist_and_stay_bounded(self):
        for relative in (
            "src/daemon/ODMCP.h",
            "src/daemon/ODMCP.m",
            "src/daemon/ODDaemonMCP.h",
            "src/daemon/ODDaemonMCP.m",
        ):
            path = ROOT / relative
            with self.subTest(file=relative):
                self.assertTrue(path.is_file())
                self.assertLessEqual(len(path.read_text(encoding="utf-8").splitlines()), 800)

    def test_daemon_wires_mcp_through_plugin_internal_rpc(self):
        main = self.read("src/daemon/odebugd.m")
        bridge = self.read("src/daemon/ODDaemonMCP.m")
        adapter = self.read("src/daemon/ODMCP.m")
        plugin_rpc = self.read("src/plugin/ODPluginRPC.m")
        self.assertIn("ODDaemonStartMCP();", main)
        # 批次7：端口改为读取统一偏好（默认 8090），不再是写死的常量。
        self.assertIn("ODPreferencesMCPServicePort(preferences, &invalidPort)", bridge)
        self.assertIn("configuration.port = port;", bridge)
        self.assertIn("configuration.tokenProvider", bridge)
        self.assertIn("loadToken()", bridge)
        self.assertIn("ODChannelCallLoopback(4321", bridge)
        self.assertIn('@"op": @"capabilities.list"', bridge)
        self.assertIn('@"op": @"capability"', bridge)
        self.assertIn('@"forwarded": @YES', bridge)
        self.assertIn('@"capabilities.list"', plugin_rpc)
        self.assertIn("ODCapabilityRegistry capabilitiesJSON", plugin_rpc)
        self.assertIn("ODMCPStartServer(configuration, &error)", bridge)
        self.assertIn("端口 %u 已被占用（旧 ios-mcp 可能在线）", adapter)
        self.assertNotIn("8091", adapter)
        self.assertNotIn("destinationPort", adapter)

    def test_contract_tool_names_match_ledger(self):
        ledger = self.read("docs/merge/01-tool-ledger.md")
        expected = set()
        for line in ledger.splitlines():
            match = re.match(r"\|\s*\d+\s*\|\s*([a-z_]+)\s*\|", line)
            if match:
                expected.add(match.group(1))
        self.assertEqual(len(expected), 46)
        adapter = self.read("src/daemon/ODMCP.m")
        block = adapter[adapter.index("ODMCPContractToolNames"):adapter.index("ODMCPSupportedProtocolVersions")]
        actual = set(re.findall(r'@"([a-z_]+)"', block))
        self.assertEqual(actual, expected)

    def test_http_and_jsonrpc_contract(self):
        adapter = self.read("src/daemon/ODMCP.m")
        for token in (
            '@"/health"', '@"/mcp"', '@"initialize"', '@"tools/list"',
            '@"tools/call"', '@"authorization"', "Bearer", "401",
            "2025-11-25", "2025-06-18", "2025-03-26",
            "Tapped at (%.1f, %.1f)", "Tap failed:", "image/jpeg",
        ):
            self.assertIn(token, adapter)
        self.assertIn("ODMCPStartServer", self.read("src/daemon/ODMCP.h"))
        self.assertIn("remoteDescriptorProvider", adapter)
        self.assertIn("remoteCapabilityExecutor", adapter)

    def test_router_remote_hooks_and_mobile_preferences_fallback(self):
        header = self.read("src/shared/ODRouter.h")
        router = self.read("src/shared/ODRouter.m")
        self.assertIn("ODRemoteDescriptorProvider", header)
        self.assertIn("ODRemoteCapabilityExecutor", header)
        self.assertIn("remoteDescriptorProvider", router)
        self.assertIn("remoteCapabilityExecutor", router)
        self.assertIn("ODSettingsPreferencesDomain stringByAppendingPathExtension", router)
        self.assertIn("/var/mobile/Library/Preferences", router)

    def test_screenshot_and_tap_reuse_daemon_capabilities(self):
        adapter = self.read("src/daemon/ODMCP.m")
        bridge = self.read("src/daemon/ODDaemonMCP.m")
        self.assertIn('executeCapability:@"screenshot"', adapter)
        self.assertIn('@"path"', adapter)
        self.assertIn('lstat(', adapter)
        self.assertIn("unlink(", adapter)
        self.assertIn("tools/call", adapter)
        self.assertIn("remoteExecutor", bridge)


if __name__ == "__main__":
    unittest.main()
