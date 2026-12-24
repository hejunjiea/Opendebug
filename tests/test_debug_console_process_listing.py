from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "TANDebugConsole.m"


class DebugConsoleProcessListingTests(unittest.TestCase):
    def setUp(self):
        self.source = SOURCE.read_text(encoding="utf-8")

    def function_body(self):
        start = self.source.index("static NSString *tan_listProcesses")
        end = self.source.index("\n}\n", start) + 3
        return self.source[start:end]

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
        self.assertIn(
            '[raw isEqualToString:@"!ps"] || [raw hasPrefix:@"!ps "]',
            self.source,
        )
        self.assertIn("tan_sendRsp(fd, tan_listProcesses(filter));", self.source)
        self.assertIn('@"  !ps [过滤]              进程列表', self.source)

    def test_both_4321_response_paths_emit_protocol_end_marker(self):
        hook_source = (ROOT / "src" / "TANHookConsole.m").read_text(encoding="utf-8")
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
        notify_start = self.source.index("static NSString *tan_notifyCommand")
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
