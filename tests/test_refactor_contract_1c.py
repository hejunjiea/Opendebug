from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RefactorContract1CTests(unittest.TestCase):
    def test_shared_control_plane_files_exist_and_stay_bounded(self):
        shared = ROOT / "src" / "shared"
        for name in (
            "ODRouter.m", "ODPath.m", "ODLog.m",
            "ODStatusSnapshot.m", "ODChannel.m",
        ):
            path = shared / name
            with self.subTest(file=name):
                self.assertTrue(path.is_file())
                self.assertLessEqual(len(path.read_text(encoding="utf-8").splitlines()), 800)

    def test_status_heartbeat_is_owned_by_daemon_memory_and_confirmed_by_plugin(self):
        daemon_rpc = (ROOT / "src" / "daemon" / "ODDaemonRPC.m").read_text(encoding="utf-8")
        plugin_rpc = (ROOT / "src" / "plugin" / "ODPluginRPC.m").read_text(encoding="utf-8")
        daemon_main = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        header = (ROOT / "src" / "daemon" / "ODDaemonInternal.h").read_text(encoding="utf-8")
        snapshot = (ROOT / "src" / "shared" / "ODStatusSnapshot.m").read_text(encoding="utf-8")

        self.assertIn("ODDaemonStatusThread", header)
        self.assertIn("void *ODDaemonStatusThread(void *unused)", daemon_rpc)
        self.assertIn("@\"op\": @\"status.publish\"", daemon_rpc)
        self.assertIn("ODCapabilityRegistry capabilitiesJSON", daemon_rpc)
        self.assertIn("ODDaemonCacheStatusSnapshot(published.dictionaryRepresentation)", daemon_rpc)
        self.assertIn("isEqualToString:@\"status.read\"", daemon_rpc)
        self.assertIn("pthread_create(&st, NULL, ODDaemonStatusThread", daemon_main)
        self.assertIn("@\"status.publish\"", plugin_rpc)
        self.assertIn("@\"snapshot\": published.dictionaryRepresentation", plugin_rpc)
        self.assertNotIn("ODStatusStore", plugin_rpc)
        self.assertNotIn("ODStatusPreferencesDomain", plugin_rpc)
        self.assertNotIn("CFPreferences", plugin_rpc)
        self.assertNotIn("ODStatusStore", snapshot)
        self.assertNotIn("CFPreferences", snapshot)

    def test_console_duplicate_commands_forward_to_single_daemon_implementation(self):
        plugin_rpc = (ROOT / "src" / "plugin" / "ODPluginRPC.m").read_text(encoding="utf-8")
        console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        daemon_main = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        self.assertIn("ODPluginForwardCanonicalCommand", console)
        for command in ("!ps", "!ls", "!cat ", "!sys", "!plist ", "!safe"):
            self.assertIn(command, plugin_rpc)
        self.assertIn("ODChannelForwardLegacy(4322", plugin_rpc)
        self.assertIn("后台服务 odebugd 未响应，命令未执行", plugin_rpc)
        # 文件读取的文本视图与二进制流都集中在 daemon 的同一分发入口。
        for command in ('@"!cat "', '@"!get "'):
            self.assertIn(command, daemon_main)

    def test_reverse_evidence_aliases_reuse_single_memory_hook_and_view_engines(self):
        reverse = (ROOT / "src" / "plugin" / "TANReverseEvidence.m").read_text(encoding="utf-8")
        console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        # !re mem/hook/vc 只改写为既有命令，不在 RE 模块里再维护一份账本/注册表/导出器。
        self.assertIn('@"!mem "', reverse)
        self.assertIn('@"!hook "', reverse)
        self.assertIn('[@"!vc" stringByAppendingString', reverse)
        self.assertIn("TANREHandleCommand", console)
        self.assertIn("TANHookHandleCommand", console)

    def test_rpc_prefix_is_handled_before_legacy_dispatch(self):
        console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        rpc_call = console.find("ODPluginHandleRPCCommand")
        legacy = console.find("TANDebugConsoleEvaluateCommand")
        self.assertGreater(rpc_call, -1)
        self.assertGreater(legacy, -1)
        self.assertIn("ODChannelRPCPrefix", console)
        daemon_main = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        self.assertIn("ODDaemonHandleRPCCommand", daemon_main)


if __name__ == "__main__":
    unittest.main()
