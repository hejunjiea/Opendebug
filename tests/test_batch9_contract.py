#!/usr/bin/env python3
"""Contract checks for batch 9: console text/key input and duplicate cleanup."""

import re
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def slice_function(source, marker):
    start = source.index(marker)
    end = source.index("\n}\n", start) + 3
    return source[start:end]


class Batch9ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.input = (ROOT / "src" / "plugin" / "ODConsoleInput.m").read_text(encoding="utf-8")
        cls.header = (ROOT / "src" / "plugin" / "ODConsoleInternal.h").read_text(encoding="utf-8")
        cls.console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        cls.caps = (ROOT / "src" / "plugin" / "ODConsoleCapabilities.m").read_text(encoding="utf-8")
        cls.router = (ROOT / "src" / "plugin" / "ODPluginRPC.m").read_text(encoding="utf-8")
        cls.inspect = (ROOT / "src" / "plugin" / "ODConsoleInspect.m").read_text(encoding="utf-8")
        cls.runtime = (ROOT / "src" / "plugin" / "ODConsoleRuntime.m").read_text(encoding="utf-8")
        cls.daemon_main = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        cls.daemon_core = (ROOT / "src" / "daemon" / "ODDaemonCore.m").read_text(encoding="utf-8")
        cls.mobile = (ROOT / "tools" / "odebug_mobile.py").read_text(encoding="utf-8")
        cls.mobile_tests = (ROOT / "tests" / "test_odebug_mobile.py").read_text(encoding="utf-8")
        cls.readme = (ROOT / "README.md").read_text(encoding="utf-8")
        cls.tools_readme = (ROOT / "tools" / "README.md").read_text(encoding="utf-8")
        cls.ledger = (ROOT / "docs" / "merge" / "01-tool-ledger.md").read_text(encoding="utf-8")

    def test_console_text_and_key_use_unified_router(self):
        self.assertIn('#import "ODRouter.h"', self.input)
        helper = slice_function(self.input, "static NSString *ODConsoleRunInputCapability(")
        self.assertIn("[[ODRouter sharedRouter] executeRequest:request]", helper)
        self.assertIn("initWithCapability:capability", helper)
        self.assertIn("entry:ODEntryConsole", helper)
        self.assertIn("result.isSuccess", helper)
        self.assertIn("result.message", helper)

        text = slice_function(self.input, "BOOL tan_cmd_text(int fd, NSString *raw)")
        self.assertIn('ODConsoleRunInputCapability(@"input_text", @{@"text": text})', text)
        self.assertIn('[raw isEqualToString:@"!type"] || [raw hasPrefix:@"!type "]', text)
        self.assertIn("用法: !text <文本>", text)
        self.assertIn("✅ 已输入 %lu 个字符", text)
        self.assertIn("❌ 输入失败：%@", text)
        self.assertNotIn("[ODHIDManager sharedInstance]", text)
        self.assertNotIn("sendText", text)
        self.assertNotIn("pressKey", text)

        key = slice_function(self.input, "BOOL tan_cmd_key(int fd, NSString *raw)")
        self.assertIn('ODConsoleRunInputCapability(@"press_key", @{@"key": key})', key)
        self.assertIn('[raw isEqualToString:@"!key"] || [raw hasPrefix:@"!key "]', key)
        self.assertIn("用法: !key <按键名>", key)
        self.assertIn("✅ 已发送按键：%@", key)
        self.assertIn("❌ 按键失败：%@", key)
        self.assertNotIn("[ODHIDManager sharedInstance]", key)
        self.assertNotIn("pressKey:", key)

    def test_header_declarations_match_dispatch_and_help(self):
        declared = set(re.findall(r"BOOL (tan_cmd_[A-Za-z0-9_]+)\(int fd, NSString \*raw\);", self.header))
        self.assertIn("tan_cmd_text", declared)
        self.assertIn("tan_cmd_key", declared)
        dispatched = set(re.findall(r"if \((tan_cmd_[A-Za-z0-9_]+)\(fd, raw\)\) return;", self.console))
        self.assertLessEqual(declared, dispatched)
        forward = self.console.index("ODPluginForwardCanonicalCommand(fd, raw)")
        self.assertLess(forward, self.console.index("if (tan_cmd_text(fd, raw)) return;"))
        self.assertLess(self.console.index("if (tan_cmd_text(fd, raw)) return;"),
                        self.console.index("if (tan_cmd_notify(fd, raw)) return;"))
        self.assertIn("if (tan_cmd_key(fd, raw)) return;", self.console)
        self.assertIn("!text <文本>            向当前焦点输入文本（!type 为别名；不自动回车）", self.console)
        self.assertIn("!key <按键名>           发送特殊按键（如 home、enter、delete、volumeUp）", self.console)

    def test_legacy_shells_registered_once(self):
        for name in ("!text", "!type", "!key"):
            self.assertEqual(self.caps.count('OD_LEGACY(@"%s", ODPluginLegacyParser)' % name), 1)
        legacy = re.findall(r'OD_LEGACY\(@"([^"]+)"', self.caps)
        self.assertEqual(len(legacy), len(set(legacy)), "legacy shell names must be unique")
        self.assertEqual(len(legacy), self.caps.count("OD_LEGACY(@"))

    def test_plugin_duplicate_implementations_removed(self):
        plugin = "\n".join(
            path.read_text(encoding="utf-8") for path in sorted((ROOT / "src" / "plugin").glob("*.[hm]"))
        )
        for dead in ("tan_cmd_safe", "tan_cmd_ps", "tan_cmd_ls", "tan_cmd_cat", "tan_cmd_sys",
                     "tan_listProcesses"):
            self.assertNotIn(dead, plugin, "plugin still carries duplicate %s" % dead)
            self.assertNotIn(dead, self.header)
        self.assertNotIn("KERN_PROC_ALL", self.inspect)
        self.assertNotIn("KERN_PROC_ALL", self.runtime)
        for alive in ("tan_cmd_vc", "tan_cmd_front", "tan_cmd_vcapp", "tan_cmd_class",
                      "tan_cmd_inheritance", "tan_cmd_ivars", "tan_cmd_process"):
            self.assertIn("BOOL %s(int fd, NSString *raw)" % alive, self.inspect)
        self.assertNotIn("sysctl", self.runtime)

    def test_canonical_commands_forward_to_daemon(self):
        self.assertIn('[command isEqualToString:@"!ps"] || [command hasPrefix:@"!ps "]', self.router)
        for token in ('@"!ls"', '@"!cat "', '@"!sys"', '@"!plist "', '@"!safe"'):
            self.assertIn(token, self.router)
        self.assertIn("ODChannelForwardLegacy(4322, tan_debugToken(), raw, &error)", self.router)
        self.assertIn('if ([cmd hasPrefix:@"!ps"]) return allProcs(trim([cmd substringFromIndex:3]));',
                      self.daemon_main)
        self.assertIn('@"!safe"', self.daemon_main)
        body = slice_function(self.daemon_core, "NSString *allProcs(NSString *filter)")
        self.assertIn("KERN_PROC_ALL", body)
        self.assertIn("containsString:filter.lowercaseString", body)
        self.assertIn("shown >= 400", body)
        self.assertIn("用户ID=", body)

    def test_mobile_text_and_key_commands(self):
        self.assertIn('response = client.console("!text " + text)', self.mobile)
        self.assertIn('response = client.console("!key " + key)', self.mobile)
        self.assertIn('if any(ch in text for ch in ("\\r", "\\n", "\\x00")):', self.mobile)
        self.assertIn('raise ODebugError("text requires non-empty text")', self.mobile)
        self.assertIn('key = require_line_value(args.key, "key")', self.mobile)
        self.assertIn('sub.add_parser("text", help="向当前焦点输入文本', self.mobile)
        self.assertIn('sub.add_parser("key", help="发送特殊按键', self.mobile)
        self.assertIn("text \"文本\" / key enter", self.mobile)
        self.assertIn("def test_text_preserves_spaces_and_rejects_newlines_before_network", self.mobile_tests)
        self.assertIn("def test_key_command_reports_success_and_failure", self.mobile_tests)

    def test_mobile_help_outputs_chinese_for_new_commands(self):
        for command, expected in (("text", "要输入的文本"), ("key", "按键名")):
            result = subprocess.run(
                [sys.executable, str(ROOT / "tools" / "odebug_mobile.py"), command, "--help"],
                capture_output=True, text=True, timeout=20,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(expected, result.stdout)
            self.assertRegex(result.stdout, r"[\u4e00-\u9fff]")

    def test_docs_and_ledger_updated(self):
        self.assertIn("| `!text <文本>` |", self.readme)
        self.assertIn("| `!key <按键名>` |", self.readme)
        self.assertIn("| `text <文本>` |", self.readme)
        self.assertIn("| `key <按键名>` |", self.readme)
        self.assertIn("`text`/`key`", self.tools_readme)
        self.assertIn("## 6. 批次9 说明（2026-12-26）", self.ledger)
        self.assertIn("`!text <文本>`（别名 `!type`）", self.ledger)
        self.assertIn("`tools/odebug_mobile.py` 新增 `text` / `key` 子命令", self.ledger)
        self.assertRegex(self.ledger, r"\| 旧控制台 `odebug\.sh` \|.*\| 已实现待验证 \|")


if __name__ == "__main__":
    unittest.main()
