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
BATCH5 = [
    "run_command", "install_app", "uninstall_app", "list_dir", "read_file",
    "write_file", "get_syslog", "get_crash_logs", "read_crash_log",
]
RISKS = {
    "run_command": "system", "install_app": "system", "uninstall_app": "system",
    "list_dir": "view", "read_file": "view", "write_file": "system",
    "get_syslog": "view", "get_crash_logs": "view", "read_crash_log": "view",
}


class Batch5SystemContractTests(unittest.TestCase):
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

    def batch_tools(self, batch):
        names = []
        for line in self.read("docs/merge/01-tool-ledger.md").splitlines():
            cells = [cell.strip() for cell in line.split("|")]
            if len(cells) > 8 and cells[1].isdigit() and cells[6] == batch:
                names.append(cells[2])
        return names

    def test_batch5_tools_registered_once_in_daemon(self):
        names = self.batch_tools("5")
        self.assertEqual(set(names), set(BATCH5))
        rows = self.registrations()
        counts = Counter(row["name"] for row in rows)
        self.assertEqual([name for name, count in counts.items() if count > 1], [])
        by_name = {row["name"]: row for row in rows}
        for name in BATCH5:
            with self.subTest(tool=name):
                self.assertEqual(by_name[name]["risk"], RISKS[name])
                self.assertEqual(by_name[name]["path"].name, "ODDaemonSystemCapabilities.m")
                self.assertEqual(by_name[name]["handler"], "ODCap_" + name)
                self.assertTrue(by_name[name]["description"].strip())
        # Plugin must not host these privileged system tools.
        plugin_names = {row["name"] for row in rows if row["path"].parent.name == "plugin"}
        self.assertFalse(plugin_names & set(BATCH5))

    def test_old_legacy_registrations_removed_from_daemon_capabilities(self):
        legacy = self.read("src/daemon/ODDaemonCapabilities.m")
        for name in BATCH5:
            self.assertNotIn("ODCap_" + name + "(", legacy)
            self.assertNotIn('OD_CAPABILITY(@"' + name + '"', legacy)

    def test_schemas_match_legacy_mcp_contract(self):
        by_name = {row["name"]: row for row in self.registrations()}

        def schema(name):
            self.assertEqual(by_name[name]["schema"]["type"], "object")
            return by_name[name]["schema"]

        run = schema("run_command")
        self.assertEqual(set(run["properties"]), {"command", "timeout"})
        self.assertEqual(run["properties"]["command"]["type"], "string")
        self.assertEqual(run["properties"]["timeout"]["type"], "number")
        self.assertEqual(run["required"], ["command"])

        install = schema("install_app")
        self.assertEqual(set(install["properties"]), {"path"})
        self.assertEqual(install["properties"]["path"]["type"], "string")
        self.assertEqual(install["required"], ["path"])

        uninstall = schema("uninstall_app")
        self.assertEqual(set(uninstall["properties"]), {"bundle_id", "package_id"})
        self.assertEqual(uninstall["properties"]["bundle_id"]["type"], "string")
        self.assertEqual(uninstall["properties"]["package_id"]["type"], "string")
        self.assertEqual(uninstall["anyOf"], [{"required": ["bundle_id"]}, {"required": ["package_id"]}])
        self.assertNotIn("required", uninstall)

        listing = schema("list_dir")
        self.assertEqual(set(listing["properties"]), {"path"})
        self.assertEqual(listing["properties"]["path"]["type"], "string")
        self.assertEqual(listing["required"], ["path"])

        read = schema("read_file")
        self.assertEqual(set(read["properties"]), {"path", "max_bytes", "binary"})
        self.assertEqual(read["properties"]["path"]["type"], "string")
        self.assertEqual(read["properties"]["max_bytes"]["type"], "number")
        self.assertEqual(read["properties"]["binary"]["type"], "boolean")
        self.assertEqual(read["required"], ["path"])

        write = schema("write_file")
        self.assertEqual(set(write["properties"]), {"path", "content", "encoding"})
        for key in ("path", "content", "encoding"):
            self.assertEqual(write["properties"][key]["type"], "string")
        self.assertEqual(write["required"], ["path", "content"])

        syslog = schema("get_syslog")
        self.assertEqual(set(syslog["properties"]), {"process", "level", "last_seconds", "max_lines"})
        self.assertEqual(syslog["properties"]["process"]["type"], "string")
        self.assertEqual(syslog["properties"]["level"]["type"], "string")
        self.assertEqual(syslog["properties"]["last_seconds"]["type"], "number")
        self.assertEqual(syslog["properties"]["max_lines"]["type"], "number")
        self.assertNotIn("required", syslog)

        crash = schema("get_crash_logs")
        self.assertEqual(set(crash["properties"]), {"bundle_id", "limit"})
        self.assertEqual(crash["properties"]["bundle_id"]["type"], "string")
        self.assertEqual(crash["properties"]["limit"]["type"], "number")
        self.assertNotIn("required", crash)

        crash_read = schema("read_crash_log")
        self.assertEqual(set(crash_read["properties"]), {"path"})
        self.assertEqual(crash_read["properties"]["path"]["type"], "string")
        self.assertEqual(crash_read["required"], ["path"])

    def test_handlers_wire_services_and_guards(self):
        cap = self.read("src/daemon/ODDaemonSystemCapabilities.m")
        for token in (
            "ODRunProcess(", "ODResolvedJailbreakPath(@\"/bin/sh\")", "512u * 1024u",
            "Command timed out after", "Command cancelled", "Command exited with status",
            "\"\\n... (output truncated)\"",
            "installPackageAtPath:path error:", "uninstallPackageIdentifier:identifier error:",
            "uninstallBundleIdentifier:identifier error:",
            "Provide either bundle_id or package_id, not both",
            "Missing required parameter: bundle_id or package_id",
            "listDirectoryAtPath:path error:", "readFileAtPath:path maxBytes:",
            "writeFileAtPath:path content:content encoding:encoding error:",
            "syslogWithProcess:process level:level lastSeconds:lastSeconds maxLines:maxLines error:",
            "crashLogsForBundleId:bundleId limit:limit error:",
            "crashLogContentAtPath:path error:",
            "OD_RISK_SYSTEM", "OD_RISK_VIEW",
        ):
            self.assertIn(token, cap)
        # All success paths return structured payloads; invalid arguments are rejected
        # before any service call (uninstall_app validates both identifiers plus exclusivity).
        self.assertEqual(cap.count("okWithPayload:"), 9)
        self.assertEqual(cap.count("ODCodeInvalidArgument"), 11)

    def test_mcp_structured_content_gate(self):
        mcp = self.read("src/daemon/ODMCP.m")
        block = re.search(r"ODMCPStructuredToolNames\(void\)\s*\{.*?return names;", mcp, re.S)
        self.assertIsNotNone(block)
        names = set(re.findall(r'@"([a-z_]+)"', block.group(0)))
        self.assertEqual(names, set(BATCH5) - {"install_app", "uninstall_app"})
        for token in ("structuredContent", "text mirror omitted", "2025-03-26",
                      "ODMCPClientSupportsStructuredContent", "16u * 1024u",
                      "ODMCPStructuredToolResult(payload, !result.isSuccess, headers)"):
            self.assertIn(token, mcp)
        # install_app / uninstall_app stay plain-text messages.
        tail = mcp[mcp.index("ODMCPStructuredToolResult(payload"):]
        self.assertNotIn("install_app", tail.split("return ")[0])
        self.assertLessEqual(len(mcp.splitlines()), 800)

    def test_process_runner_invariants(self):
        runner = self.read("src/daemon/ODDaemonProcessRunner.m")
        for token in ('"/dev/null"', "POSIX_SPAWN_CLOEXEC_DEFAULT", "SIGKILL", "poll(",
                      "WNOHANG", "waitpid", "ODResolvedJailbreakPath", "ODJailbreakEnvironment",
                      "DYLD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH"):
            self.assertIn(token, runner)
        header = self.read("src/daemon/ODDaemonProcessRunner.h")
        self.assertIn("ODRunProcess", header)
        self.assertIn("ODJailbreakEnvironment", header)

    def test_file_service_limits_and_safety(self):
        service = self.read("src/daemon/ODDaemonFileService.m")
        for token in ("512u * 1024u", "4u * 1024u * 1024u",
                      "base64EncodedStringWithOptions", "initWithBase64EncodedString",
                      "NSDataWritingAtomic", "symlink_target", "mode", "mtime",
                      "resolved_path", "truncated", "encoding"):
            self.assertIn(token, service)

    def test_log_service_limits_and_helper(self):
        service = self.read("src/daemon/ODDaemonLogService.m")
        for token in ("kODLogDefaultMaxLines = 500", "kODLogHardMaxLines = 5000",
                      "kODLogDefaultSeconds = 5", "kODLogMaxSeconds = 60",
                      "kODCrashDefaultLimit = 30", "4u * 1024u * 1024u",
                      "odebug-logreader timed out after %.0f seconds", "live_stream",
                      "CrashReporter", "Retired", "NSFileSystemFileNumber",
                      "directory_status", "total_matched", "file_errors", "partial"):
            self.assertIn(token, service)
        make = self.read("logreader/Makefile")
        for token in ("TOOL_NAME = odebug-logreader", "odebug-logreader_FILES = main.m",
                      "odebug-logreader_INSTALL_PATH = /usr/bin", "entitlements.plist"):
            self.assertIn(token, make)
        helper = self.read("logreader/main.m")
        for token in ("OSLogEventLiveStream", "_summary", "_error", "NDJSON"):
            self.assertIn(token, helper)
        entitlements = self.read("logreader/entitlements.plist")
        for token in ("com.tanyou.odebug.logreader", "com.apple.private.logging.stream",
                      "com.apple.diagnosticd.stream", "com.apple.private.logging.diagnostic",
                      "com.apple.private.security.no-sandbox", "platform-application"):
            self.assertIn(token, entitlements)
        stage = self.read("tools/stage_logreader.sh")
        for token in ("odebug-logreader", "usr/bin", "install -m 0755",
                      'HELPER_BIN="$HELPER_DIR/.theos/obj/odebug-logreader"'):
            self.assertIn(token, stage)
        # Never ship the unsigned per-arch intermediate: only the signed final binary
        # carries the diagnosticd entitlements.
        self.assertNotIn(".theos/obj/arm64/odebug-logreader", stage)
        worker_stage = self.read("tools/stage_ocr_worker.sh")
        self.assertIn('WORKER_BIN="$WORKER_DIR/.theos/obj/odebug-ocr-worker"', worker_stage)
        self.assertNotIn(".theos/obj/arm64/odebug-ocr-worker", worker_stage)
        root_make = self.read("Makefile")
        self.assertIn("tools/stage_logreader.sh", root_make)
        self.assertIn("tools/stage_ocr_worker.sh", root_make)
        self.assertNotIn("logreader/main.m", root_make.split("after-stage::")[0])

    def test_install_service_safety_invariants(self):
        service = self.read("src/daemon/ODDaemonInstallService.m")
        for token in ('@"-i"', '@"-r"', '@"-s"', "Status: install ok installed",
                      "installApplication:withOptions:error:", "uninstallApplication:withOptions:",
                      "isApplicationInstalled:", "@\"PackageType\": @\"Customer\"",
                      "@\"-9\", @\"SpringBoard\"", "kODInstallProcessTimeout = 180.0",
                      "kODInstallMaxOutputBytes = 512u * 1024u", "odebug-dpkg-",
                      "Cannot stage DEB package", "removeItemAtPath:staged", "0.8", "10.0", "0.25"):
            self.assertIn(token, service)
        for forbidden in ("fakesign", "ldid", "codesign", "amfi", "csops", "jailbreakd"):
            self.assertNotIn(forbidden, service.lower())
        header = self.read("src/daemon/ODDaemonInstallService.h")
        self.assertIn("ODInstallPackageIDIsSafe", header)
        self.assertIn("installPackageAtPath", header)
        self.assertIn("uninstallBundleIdentifier", header)
        self.assertIn("uninstallPackageIdentifier", header)

    def test_host_tests_present_and_device_free(self):
        files = [
            "tests/test_daemon_process_runner.m", "tests/test_daemon_process_runner.sh",
            "tests/test_daemon_file_service.m", "tests/test_daemon_file_service.sh",
            "tests/test_daemon_log_service.m", "tests/test_daemon_log_service.sh",
            "tests/test_daemon_install_service.m", "tests/test_daemon_install_service.sh",
        ]
        for relative in files:
            self.assertTrue((ROOT / relative).is_file(), relative)
            text = self.read(relative)
            self.assertNotIn("172.20.10.1", text)
            self.assertNotIn("ios-mcp", text)
            self.assertNotIn("ssh ", text)
        self.assertIn("ODRunProcess", self.read("tests/test_daemon_process_runner.m"))
        self.assertIn("ODDaemonFileService", self.read("tests/test_daemon_file_service.m"))
        self.assertIn("ODDaemonLogService", self.read("tests/test_daemon_log_service.m"))
        self.assertIn("ODDaemonInstallService", self.read("tests/test_daemon_install_service.m"))


if __name__ == "__main__":
    unittest.main()
