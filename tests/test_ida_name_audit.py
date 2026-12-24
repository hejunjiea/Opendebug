#!/usr/bin/env python3

import importlib.util
import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_ida_name_audit.py"

SPEC = importlib.util.spec_from_file_location("odebug_ida_name_audit", TOOL)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


def response(payload):
    return {"result": {"structuredContent": payload, "isError": False}}


class FakeMcp:
    def __init__(self):
        self.calls = []
        self.functions = {}
        self.comments = {}
        self.globals = {}
        self.disasm_payload = None

    def add_function(self, address, name, size="0x20"):
        self.functions[hex(address)] = {"addr": hex(address), "name": name, "size": size}

    def add_comment(self, address, text):
        self.comments.setdefault(hex(address), []).append(text)

    def add_global(self, address, name):
        self.globals[hex(address)] = {"addr": hex(address), "name": name}

    def call(self, name, arguments):
        self.calls.append((name, arguments))
        if name == "lookup_funcs":
            rows = []
            for query in arguments["queries"]:
                address = MODULE.hex_address(query)
                function = self.functions.get(address)
                rows.append(
                    {
                        "query": query,
                        "fn": function,
                        "error": None if function else "Not a function",
                    }
                )
            return response(rows)
        if name == "search_text":
            fragment = arguments["pattern"]
            hits = []
            start = MODULE.parse_address(arguments["start"])
            for address, comments in self.comments.items():
                if MODULE.parse_address(address) != start:
                    continue
                matches = [
                    {"kind": "comment", "text": comment}
                    for comment in comments
                    if fragment in comment
                ]
                if matches:
                    hits.append({"addr": address, "matches": matches})
            return response(
                {
                    "n": len(hits),
                    "hits": hits,
                    "cursor": {"done": True},
                }
            )
        if name == "disasm":
            return response(self.disasm_payload)
        if name == "entity_query":
            query = arguments["queries"][0]
            address = MODULE.hex_address(query["min_addr"])
            row = self.globals.get(address)
            return response(
                [
                    {
                        "kind": "globals",
                        "data": [row] if row else [],
                        "next_offset": None,
                        "total": 1 if row else 0,
                        "error": None,
                    }
                ]
            )
        raise AssertionError(f"unexpected MCP tool: {name}")


class IdaNameAuditTests(unittest.TestCase):
    def _audit_four_byte_function(self, client):
        client.add_function(0x90528, "TOJBMultiScreenReplayExitWindowReset", size="4")
        record = {
            "functions": [{
                "address": "0x90528",
                "size": 4,
                "newName": "TOJBMultiScreenReplayExitWindowReset",
                "expectedCommentFragment": "完整中文原版注释片段",
            }]
        }
        return MODULE.audit_record(
            client, record, record_path=Path("record.json"), port=13337, dry_run=False
        )

    def test_four_byte_empty_search_uses_exact_disasm_comment(self):
        client = FakeMcp()
        client.disasm_payload = {
            "addr": "0x90528",
            "asm": {
                "start_ea": "0x90528",
                "name": "TOJBMultiScreenReplayExitWindowReset",
                "lines": [{
                    "addr": "90528",
                    "instruction": "B ...",
                    "comments": ["前缀完整中文原版注释片段后缀"],
                }],
            },
            "instruction_count": 1,
        }

        report = self._audit_four_byte_function(client)

        self.assertTrue(report["ok"])
        self.assertTrue(report["functions"][0]["comment"]["ok"])
        self.assertEqual(report["functions"][0]["comment"]["evidenceSource"], "disasm")
        self.assertEqual([name for name, _ in client.calls], ["lookup_funcs", "search_text", "disasm"])
        self.assertEqual(client.calls[-1][1], {"addr": "0x90528", "max_instructions": 1})

    def test_disasm_fallback_rejects_instruction_wrong_address_and_neighbor_line(self):
        bad_payloads = [
            {"addr": "0x90528", "asm": {"start_ea": "0x90528", "lines": [{"addr": "90528", "instruction": "完整中文原版注释片段", "comments": []}]}},
            {"addr": "0x90528", "asm": {"start_ea": "0x90528", "lines": [{"addr": "9052c", "comments": ["完整中文原版注释片段"]}]}},
            {"addr": "0x9052c", "asm": {"start_ea": "0x90528", "lines": [{"addr": "90528", "comments": ["完整中文原版注释片段"]}]}},
            {"addr": "0x90528", "asm": {"start_ea": "0x90528", "lines": [{"addr": "90528", "comments": ["其他注释"]}]}},
            {"error": "disasm failed"},
        ]
        for payload in bad_payloads:
            with self.subTest(payload=payload):
                client = FakeMcp()
                client.disasm_payload = payload
                report = self._audit_four_byte_function(client)
                self.assertFalse(report["functions"][0]["comment"]["ok"])

    def test_empty_record_is_rejected_before_network(self):
        client = FakeMcp()

        with self.assertRaisesRegex(
            MODULE.AuditError,
            "no functions or globals",
        ):
            MODULE.audit_record(
                client,
                {},
                record_path=Path("record.json"),
                port=13337,
                dry_run=False,
            )

        self.assertEqual(client.calls, [])

    def test_record_with_only_skipped_items_is_not_a_success(self):
        client = FakeMcp()
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": None,
                    "renamed": False,
                }
            ]
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13337,
            dry_run=False,
        )

        self.assertFalse(report["ok"])
        self.assertEqual(report["summary"]["functionsChecked"], 0)
        self.assertEqual(report["summary"]["functionsSkipped"], 1)

    def test_passes_names_comments_and_globals(self):
        client = FakeMcp()
        client.add_function(0x1000, "TOJBExample")
        client.add_comment(0x1000, "复刻同步：TOJBExample 的原版行为")
        client.add_global(0x2000, "g_TOJBExample")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": "TOJBExample",
                    "comment": "复刻同步：TOJBExample 的原版行为",
                }
            ],
            "globals": [
                {"address": "0x2000", "newName": "g_TOJBExample"}
            ],
            "idbSave": {"ok": True, "path": "Example.i64"},
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13337,
            dry_run=True,
        )

        self.assertTrue(report["ok"])
        self.assertEqual(report["summary"]["functionsPassed"], 1)
        self.assertEqual(report["summary"]["globalsPassed"], 1)
        self.assertEqual(report["idbSave"]["status"], "passed")
        self.assertTrue(report["readOnly"])
        self.assertEqual(
            [call[0] for call in client.calls],
            ["lookup_funcs", "search_text", "entity_query"],
        )

    def test_reports_function_name_mismatch(self):
        client = FakeMcp()
        client.add_function(0x1000, "WrongName")
        client.add_comment(0x1000, "expected comment")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": "ExpectedName",
                    "comment": "expected comment",
                }
            ]
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13337,
            dry_run=False,
        )

        self.assertFalse(report["ok"])
        row = report["functions"][0]
        self.assertFalse(row["nameOk"])
        self.assertEqual(row["currentName"], "WrongName")
        self.assertIn("name mismatch", row["errors"][0])

    def test_reports_missing_comment(self):
        client = FakeMcp()
        client.add_function(0x1000, "TOJBExample")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": "TOJBExample",
                    "expectedCommentFragment": "必须存在的注释",
                }
            ]
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13339,
            dry_run=False,
        )

        self.assertFalse(report["ok"])
        self.assertFalse(report["functions"][0]["comment"]["ok"])
        self.assertIn("not found", report["functions"][0]["comment"]["error"])

    def test_new_name_does_not_substitute_for_missing_comment_field(self):
        client = FakeMcp()
        client.add_function(0x1000, "TOJBExample")
        client.add_comment(0x1000, "TOJBExample")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": "TOJBExample",
                }
            ]
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13337,
            dry_run=False,
        )

        self.assertFalse(report["ok"])
        comment = report["functions"][0]["comment"]
        self.assertFalse(comment["ok"])
        self.assertEqual(comment["source"], "unavailable")
        self.assertIn("does not provide a comment", comment["error"])

    def test_field_variants_and_camera_kept_function_are_compatible(self):
        client = FakeMcp()
        client.add_function(0x1000, "KeyboardName")
        client.add_comment(0x1000, "KeyboardName 中文说明")
        client.add_function(0x1100, "SettingsName")
        client.add_comment(0x1100, "【复刻同步】SettingsName 中文说明")
        client.add_function(0x1200, "CameraName")
        client.add_comment(0x1200, "【复刻同步】CameraName 中文说明")
        client.add_global(0x2000, "g_GlobalName")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "new_name": "KeyboardName",
                    "comment": "KeyboardName 中文说明",
                },
                {
                    "address": "0x1100",
                    "newName": "SettingsName",
                    "chineseComment": "【复刻同步】SettingsName 中文说明",
                },
                {
                    "address": "0x1200",
                    "newName": "CameraName",
                    "idaComment": "【复刻同步】CameraName 中文说明",
                },
                {
                    "address": "0x1300",
                    "newName": None,
                    "renamed": False,
                },
            ],
            "globals": [
                {"address": "0x2000", "newName": "g_GlobalName"}
            ],
            "saved": "Example.i64",
        }

        report = MODULE.audit_record(
            client,
            record,
            record_path=Path("record.json"),
            port=13342,
            dry_run=False,
        )

        self.assertTrue(report["ok"])
        self.assertEqual(report["summary"]["functionsPassed"], 3)
        self.assertEqual(report["summary"]["functionsSkipped"], 1)
        self.assertEqual(report["summary"]["globalsPassed"], 1)
        self.assertEqual(report["idbSave"]["status"], "recorded")

    def test_cli_json_dry_run_uses_mcp_and_emits_only_json(self):
        client = FakeMcp()
        client.add_function(0x1000, "TOJBExample")
        client.add_comment(0x1000, "TOJBExample 注释")
        record = {
            "functions": [
                {
                    "address": "0x1000",
                    "newName": "TOJBExample",
                    "comment": "TOJBExample 注释",
                }
            ]
        }
        output = io.StringIO()
        with mock.patch.object(MODULE, "McpHttp", return_value=client), \
                mock.patch.object(MODULE, "load_record", return_value=record), \
                redirect_stdout(output):
            exit_code = MODULE.main(
                ["ignored.json", "--port", "13337", "--dry-run", "--json"]
            )

        self.assertEqual(exit_code, 0)
        parsed = json.loads(output.getvalue())
        self.assertTrue(parsed["dryRun"])
        self.assertTrue(parsed["readOnly"])
        self.assertTrue(parsed["ok"])
        self.assertNotIn("rename", [call[0] for call in client.calls])
        self.assertNotIn("append_comments", [call[0] for call in client.calls])
        self.assertNotIn("idb_save", [call[0] for call in client.calls])


if __name__ == "__main__":
    unittest.main()
