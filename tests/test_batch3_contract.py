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


class Batch3AXContractTests(unittest.TestCase):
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

    def batch3_tools(self):
        names = []
        for line in self.read("docs/merge/01-tool-ledger.md").splitlines():
            cells = [cell.strip() for cell in line.split("|")]
            if len(cells) > 8 and cells[1].isdigit() and cells[6] == "3":
                names.append(cells[2])
        return names

    def test_batch3_tools_registered_once_with_contract_risk(self):
        names = self.batch3_tools()
        self.assertEqual(
            set(names),
            {
                "tap_element",
                "wait_for_element",
                "wait_for_disappear",
                "get_ui_elements",
                "get_element_at_point",
            },
        )
        rows = self.registrations()
        counts = Counter(row["name"] for row in rows)
        self.assertEqual([name for name, count in counts.items() if count > 1], [])
        by_name = {row["name"]: row for row in rows}
        self.assertEqual({name for name in names if name not in by_name}, set())
        for name in names:
            with self.subTest(tool=name):
                self.assertEqual(
                    by_name[name]["risk"],
                    "control" if name == "tap_element" else "view",
                )
                self.assertEqual(by_name[name]["path"].name, "ODAXCapabilities.m")

        capability = self.read("src/plugin/ODAXCapabilities.m")
        self.assertIn("ODAXExecuteTool(name, params, request, [ODAXSession sharedSession]", capability)
        self.assertIn("tapAtPoint:CGPointMake(x, y) error:error", capability)

    def test_batch3_schemas_match_mcp_contract(self):
        selector = {
            "text": {"type": "string"},
            "identifier": {"type": "string"},
            "role": {"type": "string"},
            "match": {"type": "string"},
        }
        wait = {
            "type": "object",
            "properties": {
                **selector,
                "timeout_ms": {"type": "number"},
                "interval_ms": {"type": "number"},
            },
        }
        expected = {
            "tap_element": {
                "type": "object",
                "properties": {
                    **selector,
                    "index": {"type": "integer"},
                },
            },
            "wait_for_element": wait,
            "wait_for_disappear": wait,
            "get_ui_elements": {
                "type": "object",
                "properties": {
                    "visible_only": {"type": "boolean"},
                    "clickable_only": {"type": "boolean"},
                    "limit": {"type": "integer"},
                    "max_elements": {"type": "integer"},
                    "debug": {"type": "boolean"},
                },
            },
            "get_element_at_point": {
                "type": "object",
                "properties": {
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "debug": {"type": "boolean"},
                },
                "required": ["x", "y"],
            },
        }
        rows = {row["name"]: row for row in self.registrations()}
        self.assertEqual(set(expected), set(self.batch3_tools()))
        for name, schema in expected.items():
            with self.subTest(tool=name):
                self.assertEqual(rows[name]["schema"], schema)

    def test_batch3_modules_are_bounded_and_auto_compiled(self):
        for relative in (
            "src/plugin/ODAXRuntime.h",
            "src/plugin/ODAXRuntime.m",
            "src/plugin/ODAXSession.h",
            "src/plugin/ODAXSession.m",
            "src/plugin/ODAXTools.h",
            "src/plugin/ODAXTools.m",
            "src/plugin/ODAXCapabilities.m",
        ):
            with self.subTest(file=relative):
                self.assertLessEqual(len(self.read(relative).splitlines()), 800)
        makefile = self.read("Makefile")
        self.assertIn("$(wildcard src/plugin/*.m)", makefile)
        self.assertTrue((ROOT / "tests/test_ax_tools.sh").is_file())
        self.assertTrue((ROOT / "tests/test_ax_tools.m").is_file())

    def test_runtime_uses_bounded_ax_runtime_and_restores_state(self):
        runtime = self.read("src/plugin/ODAXRuntime.m")
        for symbol in (
            "AXUIElementCreateApplication",
            "AXUIElementCopyAttributeValue",
            "AXUIElementCopyMultipleAttributeValues",
            "AXUIElementSetMessagingTimeout",
            "__AXSetRequestingClient",
            "_AXAddAssociatedPid",
            "_AXIsPidAssociated",
            "_AXIsPidAssociatedWithDisplayType",
            "_AXSApplicationAccessibilityEnabled",
            "_AXSVoiceOverTouchUsageConfirmed",
        ):
            self.assertIn(symbol, runtime)
        # The no-argument FrontBoard C function returned garbage on iOS
        # 17.2.1. The focused SBApplication owns a typed processState.pid.
        self.assertNotIn("AXFrontBoardFocusedAppPID", runtime)
        self.assertIn('ODAXObject(front, @"processState")', runtime)
        self.assertIn('ODAXIntegerPID(ODAXObject(front, @"processState"), @"pid")', runtime)
        self.assertIn("signature.numberOfArguments != 2", runtime)
        self.assertIn("AX.setRequestingClient(2)", runtime)
        self.assertIn("ODAXAssociateRemotePID(pid)", runtime)
        # Private automation symbols are not guaranteed to be in RTLD_DEFAULT.
        # Keep and search explicitly opened accessibility images as fallback.
        self.assertIn("#import <mach-o/dyld.h>", runtime)
        self.assertIn("dlsym(ODAXHandles[i], name)", runtime)
        self.assertIn("RTLD_GLOBAL | RTLD_NOLOAD", runtime)
        self.assertIn("_AXSetRequestingClient", runtime)
        self.assertIn("Bind the core transport and its private automation handshake", runtime)
        self.assertIn("ODAXBoundHandle = chosen + 1", runtime)
        for attr in ("@2001", "@2003", "@2004", "@2006", "@5019", "@5003", "@5001"):
            self.assertIn(attr, runtime)
        self.assertNotIn("@import UIKit", runtime)
        self.assertNotIn("UIAccessibility", runtime)
        self.assertIn("ODAXNodeLimit = 2048", runtime)
        self.assertIn("ODAXDeadline = 1.25", runtime)
        self.assertIn("Read-before-write is mandatory", runtime)
        self.assertIn("AX.setApplicationEnabled(YES)", runtime)
        self.assertIn("AX.setApplicationEnabled(NO)", runtime)
        self.assertIn("AXOwnApplication", runtime)
        self.assertIn("AXOwnUsage", runtime)
        self.assertIn("cleanupPending", runtime)
        self.assertIn("coverage", runtime)
        self.assertIn("AX.voiceOverEnabled()", runtime)
        self.assertIn("if (!AX.applicationEnabled())", runtime)
        self.assertIn("@\"partial\"", runtime)
        self.assertIn("MIN(depth, (NSUInteger)64)", runtime)
        # Raw AX types on iOS 17 expose UIKit class names rather than only the legacy numeric enum.
        # Runtime classification is shared with the host-tested session normalizer.
        self.assertIn('#import "ODAXSession.h"', runtime)
        self.assertIn("ODAXClassifyElementType(values[@5003])", runtime)
        self.assertIn("if (ODAXElementTypeIsClickable(type)) node[@\"clickable\"] = @YES;", runtime)
        self.assertNotIn("static NSString *ODAXType(id value)", runtime)

    def test_session_and_tools_enforce_cancel_bounds_and_honest_results(self):
        tools = self.read("src/plugin/ODAXTools.m")
        self.assertIn("@finally { [session releaseLease]; }", tools)
        self.assertIn("ODCodeInvalidArgument", tools)
        self.assertIn("floor(*v) != *v", tools)
        self.assertIn("isfinite(*v)", tools)
        self.assertIn("CFBooleanGetTypeID()", tools)
        self.assertIn("maxElements = MIN(maxElements, 2000)", tools)
        self.assertIn("if (request.isCancelled) return ODAXCancelled();", tools)
        self.assertIn("if (!tap || !tap(", tools)
        self.assertIn("AX失败/截断绝不作为“消失”", tools)
        self.assertNotIn("query failed as disappeared", tools.lower())
        self.assertIn("smallest_containing_rect", tools)
        self.assertIn("occlusion_verified", tools)
        self.assertIn("truncated", tools)
        session = self.read("src/plugin/ODAXSession.m")
        self.assertIn("visible_rect", session)
        self.assertIn("CGRectIntersection(frame, screen)", session)
        self.assertIn("rangeOfString:needle", session)
        self.assertIn("@\"aliases\"", session)
        self.assertIn("AX query must run off the main thread", session)
        self.assertIn("AX lease required", session)
        self.assertIn("@try", session)
        self.assertIn("@catch (NSException *exception)", session)
        self.assertIn("_generation", session)
        self.assertIn("dispatch_after", session)
        self.assertIn("ODAXQuery(session, request, &error)", tools)
        self.assertEqual(tools.count("AX失败/截断绝不作为“消失”"), 1)
        self.assertIn("return ODAXQueryError(error, request);", tools)
        self.assertNotIn("matches.count == 0) return ODAXJSON(@{@\"disappeared\": @YES", tools)


if __name__ == "__main__":
    unittest.main()
