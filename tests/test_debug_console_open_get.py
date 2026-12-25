from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from console_source import console_source
from daemon_source import daemon_source


class DebugConsoleOpenGetTests(unittest.TestCase):
    def setUp(self):
        self.console = console_source(ROOT)
        self.daemon = daemon_source(ROOT)
        self.readme = (ROOT / "README.md").read_text(encoding="utf-8")

    def source_block(self, source, start, end):
        start_at = source.index(start)
        end_at = source.index(end, start_at)
        return source[start_at:end_at]

    def assert_contains(self, token, text):
        self.assertTrue(token in text, f"missing expected source text: {token}")

    def test_open_runs_off_main_thread_and_has_bounded_result(self):
        body = self.source_block(
            self.console,
            'if ([raw isEqualToString:@"!open"]',
            'if ([raw isEqualToString:@"!screen"])',
        )
        self.assertNotIn("TANEvidenceCaptureOnMain", body)
        for token in (
            "dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)",
            "dispatch_semaphore_wait(done,",
            "(int64_t)waitMs * NSEC_PER_MSEC",
            "waitMs 0..10000",
            "openSensitiveURL:withOptions:",
            "openApplicationWithBundleID:",
            "OK: 已确认前台=%@",
            "ACCEPTED: 系统已接受打开请求",
            "PENDING: 打开请求在 %ldms 等待窗内未返回",
            "参数不能含空白",
        ):
            self.assert_contains(token, body)
        self.assert_contains("!open <bundleId|URL> [waitMs]", self.console)
        self.assert_contains("!open", self.readme)

    def test_get_is_bounded_regular_file_base64_reader(self):
        body = self.source_block(self.daemon, "NSString *cmdGetBase64", "NSString *cmdDpkgInstall")
        for token in (
            "4 * 1024 * 1024",
            "stat(path.fileSystemRepresentation, &st)",
            "S_ISREG(st.st_mode)",
            "st.st_size > limit",
            "readDataOfLength:(NSUInteger)limit + 1",
            "-----BEGIN BASE64-----",
            "-----END BASE64-----",
        ):
            self.assert_contains(token, body)
        self.assert_contains('if ([cmd hasPrefix:@"!get "]) return cmdGetBase64([cmd substringFromIndex:5]);', self.daemon)
        self.assert_contains("!get <路径> [字节]", self.daemon)
        self.assert_contains("!get", self.readme)

    def test_package_version_and_sileo_changelog_constraints(self):
        control = (ROOT / "control").read_text(encoding="utf-8")
        fields = {}
        for line in control.splitlines():
            if ":" in line:
                key, value = line.split(":", 1)
                fields[key.strip()] = value.strip()
        self.assertEqual(fields["Version"], "1.0.203")
        self.assert_contains('NSString *gVersion = @"1.0.203";', self.daemon)
        self.assertLessEqual(len(fields["Changelog"]), 1000)
        self.assertFalse(any(bad in fields["Changelog"] for bad in ("｜", "—", "×")))
        self.assertTrue(fields["Changelog"].startswith("1.0.203:"))

    def test_readme_documents_quick_start_and_manual_operations(self):
        for token in (
            "## 快速上手（先看这里）",
            "### 5. 手机操作：打开 App、截图、触摸与取回文件",
            "#### 5.1 `!open <bundleId|URL> [waitMs]`",
            "#### 5.2 `!screen` 与 `!shot`",
            "#### 5.3 `!tap`、`!swipe`、`!long`、`!drag`",
            "#### 5.4 `!get <路径> [最大字节]`",
            "#### 5.6 主机客户端 `tools/odebug_mobile.py`",
            "!hid status",
            "tools/odebug_mobile.py",
            "OK: 已确认前台=",
            "ACCEPTED:",
            "source=dynamic|fallback",
            "--verify",
            "!tap x y",
            "!swipe x1 y1 x2 y2 [ms] [steps]",
            "!long x y [ms]",
            "!drag x1 y1 x2 y2 [holdMs] [moveMs] [steps]",
            "!shot [绝对路径]",
            "!get /tmp/ODebugShot.jpg",
            "-----BEGIN BASE64-----",
            "!safe respring",
            "python3 tools/odebug_mobile.py smoke",
            "verify: screen changed=YES",
        ):
            self.assert_contains(token, self.readme)


if __name__ == "__main__":
    unittest.main()
