import os
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class Batch6TransferContractTests(unittest.TestCase):
    """批次 6：/upload_file、/download_file 流式端点的静态合同。"""

    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_transfer_module_and_tests_exist(self):
        for relative in (
            "src/daemon/ODMCPTransfer.h",
            "src/daemon/ODMCPTransfer.m",
            "tests/test_mcp_transfer.m",
            "tests/test_mcp_transfer.sh",
        ):
            with self.subTest(file=relative):
                self.assertTrue((ROOT / relative).is_file())
        self.assertLessEqual(len(self.read("src/daemon/ODMCP.m").splitlines()), 800)
        self.assertTrue(os.access(ROOT / "tests/test_mcp_transfer.sh", os.X_OK))

    def test_adapter_wires_streaming_endpoints(self):
        adapter = self.read("src/daemon/ODMCP.m")
        self.assertIn('#import "ODMCPTransfer.h"', adapter)
        self.assertIn("ODMCPHandleTransfer(fd, method, target, headers, leftover)", adapter)
        self.assertIn('if (outLeftover) *outLeftover = raw;', adapter)
        self.assertIn("*outPath = target;", adapter)
        self.assertIn("shutdown(fd, SHUT_WR)", adapter)
        transfer = self.read("src/daemon/ODMCPTransfer.m")
        self.assertTrue("Allow: %@" in transfer)
        self.assertIn('ODTransferMethodNotAllowed(fd, @"POST")', transfer)
        self.assertIn('ODTransferMethodNotAllowed(fd, @"GET")', transfer)

    def test_reply_helpers_live_in_transfer_module(self):
        adapter = self.read("src/daemon/ODMCP.m")
        transfer = self.read("src/daemon/ODMCPTransfer.m")
        self.assertNotIn("static BOOL ODMCPWriteResponse", adapter)
        self.assertIn("BOOL ODMCPWriteResponse(int fd, int status, NSString *reason", transfer)
        self.assertIn("BOOL ODMCPReplyText(int fd, int status, NSString *reason", transfer)
        self.assertIn("void ODMCPReplyJSON(int fd, id object, int status)", transfer)
        header = self.read("src/daemon/ODMCPTransfer.h")
        for name in ("ODMCPWriteResponse", "ODMCPReplyText", "ODMCPReplyJSON", "ODMCPHandleTransfer"):
            self.assertIn(name, header)

    def test_transfer_is_streaming_not_whole_file_buffering(self):
        transfer = self.read("src/daemon/ODMCPTransfer.m")
        self.assertIn("500ULL * 1024 * 1024", transfer)
        self.assertIn("64 * 1024", transfer)
        self.assertIn("recv(fd, chunk.mutableBytes, want, 0)", transfer)
        self.assertIn("ODTransferWriteAll(outFD, chunk.bytes, (size_t)received)", transfer)
        self.assertIn("read(inFD, buffer.mutableBytes, want)", transfer)
        self.assertIn("ODTransferWriteAll(fd, buffer.bytes, (size_t)got)", transfer)
        for banned in (
            "dataWithContentsOfFile",
            "dataWithContentsOfURL",
            "contentsAtPath",
            "initWithContentsOfFile",
            "stringWithContentsOfFile",
            "dataWithBytesNoCopy:",
            "NSInputStream",
        ):
            self.assertNotIn(banned, transfer)

    def test_upload_safety_and_errors(self):
        transfer = self.read("src/daemon/ODMCPTransfer.m")
        self.assertIn("O_CREAT | O_EXCL | O_WRONLY, 0644", transfer)
        self.assertIn("removeItemAtPath:destination", transfer)
        self.assertIn("HTTP/1.1 100 Continue\\r\\n\\r\\n", transfer)
        self.assertIn("multipart/form-data is not supported", transfer)
        self.assertIn("Chunked transfer encoding is not supported for file upload", transfer)
        self.assertIn("Content-Length is required for file upload", transfer)
        self.assertIn("Invalid Content-Length", transfer)
        self.assertIn("File upload is too large", transfer)
        self.assertIn("Incomplete file upload", transfer)
        self.assertIn("Failed to write uploaded file", transfer)
        self.assertIn("lastPathComponent", transfer)
        self.assertIn('@"upload.bin"', transfer)
        self.assertIn("ODTransferParseContentLength", transfer)
        self.assertIn("ODEBUG_MCP_UPLOAD_DIR", transfer)
        self.assertIn("com.tanyou.opendebug/uploads", transfer)

    def test_download_path_and_header_controls(self):
        transfer = self.read("src/daemon/ODMCPTransfer.m")
        self.assertIn('if (![filePath hasPrefix:@"/"])', transfer)
        self.assertIn("path must be an absolute path", transfer)
        self.assertIn("ODTransferQueryParameter(target, @\"path\")", transfer)
        self.assertIn("S_ISREG(precheck.st_mode)", transfer)
        self.assertIn("O_RDONLY | O_NONBLOCK", transfer)
        self.assertIn("S_ISREG(info.st_mode)", transfer)
        self.assertIn("ODTransferHeaderSafeFileName", transfer)
        self.assertIn("ODTransferResolvedPath(filePath)", transfer)
        self.assertIn("attachment; filename=", transfer)
        self.assertIn("ODMCPMaxUploadBytes", transfer)
        self.assertIn("path is not a regular file", transfer)
        self.assertIn("Missing required query parameter: path", transfer)
        self.assertIn("File not found", transfer)
        self.assertIn("path is a directory", transfer)
        self.assertIn("File is not readable", transfer)

    def test_host_tests_compile_transfer_and_cover_scenarios(self):
        adapter_sh = self.read("tests/test_mcp_adapter.sh")
        transfer_sh = self.read("tests/test_mcp_transfer.sh")
        self.assertIn("ODMCPTransfer.m", adapter_sh)
        self.assertIn("ODMCPTransfer.m", transfer_sh)
        self.assertIn("ODMCP.m", transfer_sh)
        adapter_m = self.read("tests/test_mcp_adapter.m")
        self.assertIn("NSString *gJbroot = nil;", adapter_m)
        test_m = self.read("tests/test_mcp_transfer.m")
        for marker in (
            "5 * 1024 * 1024 + 123",
            "6 * 1024 * 1024 + 7",
            "1024 * 1024, 0x7654321",
            "Expect: 100-continue",
            "HTTP/1.1 100 Continue",
            "mkfifo(fifoPath.fileSystemRepresentation, 0600)",
            "X-Injected: yes",
            "gJbroot = jbroot;",
            "MCP_TRANSFER_OK",
            "Incomplete file upload",
            "File upload is too large",
            "Invalid Content-Length",
        ):
            with self.subTest(marker=marker):
                self.assertIn(marker, test_m)

    def test_ledger_marks_transfer_endpoints_implemented(self):
        ledger = self.read("docs/merge/01-tool-ledger.md")
        rows = {line.split("|")[1].strip(): line for line in ledger.splitlines()
                if line.startswith("| `POST /upload_file`") or line.startswith("| `GET /download_file?path=`")}
        self.assertEqual(len(rows), 2)
        for name, row in rows.items():
            with self.subTest(endpoint=name):
                self.assertIn("ODMCPTransfer.m", row)
                self.assertIn("已实现待验证", row)
                self.assertNotIn("未开始", row)
        self.assertIn("批次6", ledger)

    def test_daemon_makefile_picks_up_transfer_source(self):
        makefile = self.read("Makefile")
        self.assertIn("$(wildcard src/daemon/*.m)", makefile)
        self.assertNotIn("ODMCPTransfer", self.read("src/plugin/Tweak.xm"))


if __name__ == "__main__":
    unittest.main()
