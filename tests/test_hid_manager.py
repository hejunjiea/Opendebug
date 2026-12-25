import re
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from console_source import console_source


class HIDManagerTests(unittest.TestCase):
    def test_dynamic_sender_and_coordinate_space_contract(self):
        source = (ROOT / "src" / "plugin" / "ODHIDManager.m").read_text(encoding="utf-8")
        self.assertIn("0x8000000817319372", source)
        self.assertIn("ODHIDTouchscreenSenderID", source)
        self.assertIn("IOHIDServiceClientGetRegistryID", source)
        self.assertIn("touchscreenSenderID", source)
        self.assertIn("fixedCoordinateSpace", source)
        self.assertIn("OD_HID_TAP_PHASE_DELAY_US", source)
        self.assertIn("0xb0019", source)
        self.assertIn("0xb0007", source)
        self.assertIn("DISPATCH_QUEUE_SERIAL", source)

    def test_p0_commands_are_routed_without_http_or_ax(self):
        source = console_source(ROOT)
        for command in ("!tap", "!swipe", "!long", "!drag"):
            self.assertRegex(source, re.escape(command) + r'[" ]')
        self.assertIn('@"!screen"', source)
        self.assertIn('@"!shot', source)
        self.assertIn("ODHIDManager", source)
        self.assertIn("ODScreenSnapshotInteractionAllowed", source)
        self.assertNotIn("MCPServer", source)
        self.assertNotIn("AXUIElementCreateApplication", source)

    def test_makefile_links_hid_source(self):
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn("$(wildcard src/plugin/*.m)", makefile)
        self.assertIn("$(wildcard src/shared/*.m)", makefile)

    def test_screen_manager_fails_closed_on_unknown_state(self):
        source = (ROOT / "src" / "plugin" / "ODScreenManager.m").read_text(encoding="utf-8")
        self.assertIn("screen/lock state unknown", source)
        self.assertIn("lock-screen visibility unknown", source)
        self.assertIn("screen/lock sources conflict", source)
        self.assertIn("protectedDataAvailable", source)
        self.assertIn("SBLockScreenManager", source)
        self.assertIn("SBBacklightController", source)
        hid = (ROOT / "src" / "plugin" / "ODHIDManager.m").read_text(encoding="utf-8")
        self.assertIn("screenStateAllowsInjection", hid)

    def test_screenshot_uses_private_fallbacks_and_point_size(self):
        source = (ROOT / "src" / "plugin" / "ODScreenManager.m").read_text(encoding="utf-8")
        self.assertIn("_UICreateScreenUIImage", source)
        self.assertIn("createScreenIOSurface", source)
        self.assertIn("UICreateCGImageFromIOSurface", source)
        self.assertIn("format.scale = 1.0", source)
        self.assertIn("/tmp/ODebugShot.jpg", source)

    def test_hid_status_is_read_only_and_reports_sender_and_last_submission(self):
        header = (ROOT / "src" / "plugin" / "ODHIDManager.h").read_text(encoding="utf-8")
        manager = (ROOT / "src" / "plugin" / "ODHIDManager.m").read_text(encoding="utf-8")
        console = console_source(ROOT)
        self.assertIn("- (NSString *)statusText;", header)
        self.assertIn("lastSubmissionSenderID", manager)
        self.assertIn("lastSubmissionUsedFallback", manager)
        self.assertIn("submissionCount", manager)
        self.assertIn("source=%@", manager)
        self.assertIn("fallbackSenderID=0x%016llx", manager)
        self.assertIn("last=尚未提交过 HID 事件", manager)
        self.assertIn("不能证明系统消费了事件或页面已变化", manager)
        self.assertIn('@"!hid"', console)
        self.assertIn('arg isEqualToString:@"status"', console)
        self.assertIn("tan_lastHIDRequest", console)


if __name__ == "__main__":
    unittest.main()
