from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from console_source import console_source


class DebugConsoleProcessListingTests(unittest.TestCase):
    def setUp(self):
        self.source = console_source(ROOT)

    def function_body(self):
        # 批次 9 起进程列表只剩 odebugd 的 allProcs 一份实现，4321 的 !ps 原样转发。
        daemon_core = (ROOT / "src" / "daemon" / "ODDaemonCore.m").read_text(encoding="utf-8")
        start = daemon_core.index("NSString *allProcs(NSString *filter)")
        end = daemon_core.index("\n}\n", start) + 3
        return daemon_core[start:end]

    def test_process_listing_is_read_only_and_bounded(self):
        body = self.function_body()
        self.assertIn("KERN_PROC_ALL", body)
        self.assertIn("containsString:filter.lowercaseString", body)
        self.assertIn("shown >= 400", body)
        self.assertIn("用户ID=", body)
        for forbidden in (
            "kill(",
            "system(",
            "popen(",
            "posix_spawn",
            "task_for_pid",
            "mach_vm_",
        ):
            self.assertNotIn(forbidden, body)

    def test_console_routes_exact_and_filtered_ps_commands(self):
        self.assertIn("ODPluginForwardCanonicalCommand", self.source)
        router = (ROOT / "src" / "plugin" / "ODPluginRPC.m").read_text(encoding="utf-8")
        daemon_main = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        self.assertIn('[command isEqualToString:@"!ps"] || [command hasPrefix:@"!ps "]', router)
        self.assertIn('[cmd hasPrefix:@"!ps"]', daemon_main)
        self.assertIn("allProcs(trim([cmd substringFromIndex:3]))", daemon_main)
        # 插件侧不再保留第二份进程列表实现或它的文本命令处理函数。
        self.assertNotIn("tan_listProcesses", self.source)
        self.assertNotIn("BOOL tan_cmd_ps(", self.source)
        self.assertIn('@"  !ps [过滤]              进程列表', self.source)

    def test_both_4321_response_paths_emit_protocol_end_marker(self):
        hook_source = (ROOT / "src" / "plugin" / "TANHookConsole.m").read_text(encoding="utf-8")
        marker = '@"\\n__ODEBUG_END__\\n"'
        self.assertIn(marker, self.source)
        self.assertIn(marker, hook_source)

    def test_darwin_notification_watch_is_read_only_and_clearable(self):
        for token in (
            "tan_notifyCallback",
            '@"watch"',
            '@"log"',
            '@"clear"',
            "CFNotificationCenterAddObserver",
            "CFNotificationCenterRemoveObserver",
            "CFNotificationSuspensionBehaviorDeliverImmediately",
        ):
            self.assertIn(token, self.source)
        notify_start = self.source.index("NSString *tan_notifyCommand")
        notify_end = self.source.index("\n}\n", notify_start) + 3
        body = self.source[notify_start:notify_end]
        for forbidden in (
            "CFNotificationCenterPostNotification",
            "CFPreferencesSet",
            "kill(",
            "posix_spawn",
        ):
            self.assertNotIn(forbidden, body)
        self.assertIn('containsString:@" WATCH-START "', body)
        self.assertIn("sessionStart", body)


if __name__ == "__main__":
    unittest.main()
