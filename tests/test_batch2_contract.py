from collections import Counter
from pathlib import Path
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
REGISTRATION = re.compile(
    r'OD_CAPABILITY\(@"([a-z_]+)",\s*OD_RISK_(VIEW|CONTROL|SYSTEM),\s*'
    r'@"((?:\\.|[^"\\])*)",\s*@"((?:\\.|[^"\\])*)",\s*([A-Za-z0-9_]+)\)',
    re.S,
)


class Batch2ContractTests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def registrations(self):
        rows = []
        for path in list((ROOT / "src/plugin").glob("*.m")) + list(
            (ROOT / "src/daemon").glob("*.m")
        ):
            for match in REGISTRATION.finditer(path.read_text(encoding="utf-8")):
                schema = json.loads('"' + match.group(4) + '"')
                rows.append(
                    {
                        "name": match.group(1),
                        "risk": match.group(2).lower(),
                        "description": match.group(3),
                        "schema": json.loads(schema),
                        "handler": match.group(5),
                        "path": path,
                    }
                )
        return rows

    def batch2_tools(self):
        names = []
        for line in self.read("docs/merge/01-tool-ledger.md").splitlines():
            cells = [cell.strip() for cell in line.split("|")]
            if len(cells) > 8 and cells[1].isdigit() and cells[6] == "2":
                names.append(cells[2])
        return names

    def test_batch2_tools_registered_exactly_once_with_contract_risk(self):
        names = self.batch2_tools()
        self.assertEqual(len(names), 30)
        rows = self.registrations()
        counts = Counter(row["name"] for row in rows)
        self.assertEqual([name for name, count in counts.items() if count > 1], [])
        by_name = {row["name"]: row for row in rows}
        self.assertEqual({name for name in names if name not in by_name}, set())

        catalog = self.read("Settings/ODSettingsStatus.m")
        rows_block = catalog[
            catalog.index("ODSettingsBuildCatalog"):catalog.index("ODSettingsGroupOrder")
        ]
        risks = dict(
            re.findall(
                r'@\[@"([a-z_]+)",\s*@"[^"]+",\s*@"[^"]+",\s*'
                r"ODSettingsGroup\w+,\s*@\"(view|control|system)\"\]",
                rows_block,
            )
        )
        self.assertEqual(len(risks), 46)
        for name in names:
            with self.subTest(tool=name):
                self.assertEqual(by_name[name]["risk"], risks[name])

        contract = self.read("src/daemon/ODMCP.m")
        contract_block = contract[
            contract.index("ODMCPContractToolNames"):contract.index(
                "ODMCPSupportedProtocolVersions"
            )
        ]
        contract_names = set(re.findall(r'@"([a-z_]+)"', contract_block))
        self.assertTrue(set(names).issubset(contract_names))

    def test_batch2_input_schemas_match_mcp_contract(self):
        expected = {
            "double_tap": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}, "interval": {"type": "number"}}, "required": ["x", "y"]},
            "drag_and_drop": {"type": "object", "properties": {"points": {"type": "array", "items": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}}, "required": ["x", "y"]}}, "fromX": {"type": "number"}, "fromY": {"type": "number"}, "toX": {"type": "number"}, "toY": {"type": "number"}, "hold_duration": {"type": "number"}, "move_duration": {"type": "number"}, "steps": {"type": "integer"}}},
            "get_app_info": {"type": "object", "properties": {"bundle_id": {"type": "string"}}, "required": ["bundle_id"]},
            "get_brightness": {"type": "object", "properties": {}},
            "get_clipboard": {"type": "object", "properties": {}},
            "get_device_info": {"type": "object", "properties": {"debug": {"type": "boolean"}}},
            "get_frontmost_app": {"type": "object", "properties": {"debug": {"type": "boolean"}}},
            "get_screen_info": {"type": "object"},
            "get_volume": {"type": "object", "properties": {}},
            "input_text": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]},
            "kill_app": {"type": "object", "properties": {"bundle_id": {"type": "string"}}, "required": ["bundle_id"]},
            "launch_app": {"type": "object", "properties": {"bundle_id": {"type": "string"}}, "required": ["bundle_id"]},
            "list_apps": {"type": "object", "properties": {"type": {"type": "string", "enum": ["user", "system", "all"]}}},
            "list_running_apps": {"type": "object"},
            "long_press": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}, "duration": {"type": "number"}}, "required": ["x", "y"]},
            "open_url": {"type": "object", "properties": {"url": {"type": "string"}}, "required": ["url"]},
            "press_home": {"type": "object", "properties": {"duration": {"type": "number"}}},
            "press_key": {"type": "object", "properties": {"key": {"type": "string"}}, "required": ["key"]},
            "press_power": {"type": "object", "properties": {"duration": {"type": "number"}}},
            "press_volume_down": {"type": "object", "properties": {"duration": {"type": "number"}}},
            "press_volume_up": {"type": "object", "properties": {"duration": {"type": "number"}}},
            "screenshot": {"type": "object", "properties": {"debug": {"type": "boolean"}}},
            "set_brightness": {"type": "object", "properties": {"level": {"type": "number"}}, "required": ["level"]},
            "set_clipboard": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]},
            "set_volume": {"type": "object", "properties": {"level": {"type": "number"}}, "required": ["level"]},
            "swipe_screen": {"type": "object", "properties": {"fromX": {"type": "number"}, "fromY": {"type": "number"}, "toX": {"type": "number"}, "toY": {"type": "number"}, "duration": {"type": "number"}, "steps": {"type": "integer"}}, "required": ["fromX", "fromY", "toX", "toY"]},
            "tap_screen": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}}, "required": ["x", "y"]},
            "toggle_mute": {"type": "object", "properties": {"duration": {"type": "number"}}},
            "type_text": {"type": "object", "properties": {"text": {"type": "string"}, "delay_ms": {"type": "number"}}, "required": ["text"]},
            "wake_and_home": {"type": "object", "properties": {"sequence": {"type": "string", "enum": ["auto", "power_then_home", "home_twice"]}, "duration": {"type": "number"}, "delay_ms": {"type": "number"}}},
        }
        rows = {row["name"]: row for row in self.registrations()}
        self.assertEqual(set(expected), set(self.batch2_tools()))
        for name, schema in expected.items():
            with self.subTest(tool=name):
                self.assertEqual(rows[name]["schema"], schema)

    def test_batch2_modules_are_bounded_and_wired(self):
        files = (
            "src/plugin/ODControlCapabilities.m",
            "src/plugin/ODGestureCapabilities.m",
            "src/plugin/ODInputCapabilities.m",
            "src/plugin/ODClipboardCapabilities.m",
            "src/plugin/ODAppCapabilities.m",
            "src/plugin/ODCapabilitySupport.h",
            "src/daemon/ODDaemonCapabilities.m",
        )
        for relative in files:
            with self.subTest(file=relative):
                lines = len(self.read(relative).splitlines())
                self.assertLessEqual(lines, 800)
        makefile = self.read("Makefile")
        self.assertIn("$(wildcard src/plugin/*.m)", makefile)
        self.assertIn("$(wildcard src/daemon/*.m)", makefile)

    def test_control_gesture_input_and_app_contract_checks(self):
        control = self.read("src/plugin/ODControlCapabilities.m")
        self.assertIn("used = on ? @\"home_twice\" : @\"power_then_home\";", control)
        self.assertIn("verify_required", control)
        self.assertIn("after_state", control)
        for symbol in (
            "ODHIDButtonPower",
            "ODHIDButtonHome",
            "ODHIDButtonVolumeUp",
            "ODHIDButtonVolumeDown",
            "ODHIDButtonMute",
        ):
            self.assertIn(symbol, control + self.read("src/plugin/ODHIDManager.m"))

        gesture = self.read("src/plugin/ODGestureCapabilities.m")
        self.assertIn("@\"points\"", gesture)
        self.assertIn("@\"fromX\"", gesture)
        self.assertIn("ODHIDManager sharedInstance] doubleTapAtPoint", gesture)
        self.assertIn("dragAlongPoints", gesture)

        hid = self.read("src/plugin/ODHIDManager.m")
        self.assertIn("IOHIDEventCreateKeyboardEvent", hid)
        self.assertIn("kODHIDPageConsumer", hid)
        self.assertIn("kODHIDPageKeyboard", hid)
        self.assertIn("sendText", self.read("src/plugin/ODInputCapabilities.m"))
        self.assertIn("pressKey", self.read("src/plugin/ODInputCapabilities.m"))

        apps = self.read("src/plugin/ODAppCapabilities.m")
        self.assertIn("tan_frontmostBundleId()", apps)
        self.assertIn("LSApplicationWorkspace", apps)
        self.assertIn("FBSSystemService", apps)
        self.assertIn("terminateApplication:forReason:andReport:withDescription:", apps)
        self.assertIn("Refusing to terminate SpringBoard", apps)
        self.assertIn("@\"user\"", apps)
        self.assertIn("@\"system\"", apps)
        self.assertIn("entitlements", apps)

    def test_clipboard_and_system_controls_are_safe(self):
        clipboard = self.read("src/plugin/ODClipboardCapabilities.m")
        self.assertIn("UIPasteboard", clipboard)
        self.assertIn("CC_SHA1", clipboard)
        self.assertIn("3 * NSEC_PER_SEC", clipboard)
        self.assertIn("5 * NSEC_PER_SEC", clipboard)
        self.assertNotIn("NSLog", clipboard)
        self.assertNotIn("stringWithFormat:cluster", clipboard)
        self.assertIn("set_clipboard", clipboard)
        self.assertIn("get_clipboard", clipboard)

        daemon = self.read("src/daemon/ODDaemonCapabilities.m")
        self.assertIn("BKSDisplayBrightnessGetCurrent", daemon)
        self.assertIn("BKSDisplayBrightnessSet", daemon)
        self.assertIn("AVSystemController", daemon)
        self.assertIn("volume", daemon.lower())
        self.assertIn("ios_version", daemon)
        self.assertIn("jailbreak_type", daemon)
        self.assertIn("battery", daemon)
        self.assertIn("storage", daemon)
        self.assertIn("memory", daemon)
        self.assertIn("MAX(0.0, MIN(1.0, level))", daemon)
        self.assertIn("isfinite(level)", daemon)

    def test_old_duplicate_handlers_were_removed(self):
        legacy = self.read("src/plugin/ODConsoleCapabilities.m")
        for name in (
            "ODCap_swipe_screen",
            "ODCap_long_press",
            "ODCap_drag_and_drop",
            "ODCap_launch_app",
            "ODCap_open_url",
            "ODCap_list_apps",
            "ODCap_get_app_info",
        ):
            self.assertNotIn(name, legacy)


if __name__ == "__main__":
    unittest.main()
