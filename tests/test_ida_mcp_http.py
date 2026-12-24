import io
import json
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stdout
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from ida_mcp_http import BatchConfigError, McpHttp, main as module_main, run_batch


class Handler(BaseHTTPRequestHandler):
    requests = []
    states = {}
    tools_call_response_id = None

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        state = type(self).states.get(self.path, {})
        type(self).requests.append((
            payload,
            self.headers.get("Mcp-Session-Id"),
            self.headers.get("MCP-Protocol-Version"),
            self.path,
        ))
        if payload["method"] == "tools/call":
            barrier = state.get("barrier")
            if barrier is not None:
                barrier.wait(timeout=2)
            delay = state.get("tools_call_delay", 0)
            if delay:
                time.sleep(delay)
            if state.get("tools_call_failures", 0) > 0:
                state["tools_call_failures"] -= 1
                self.send_response(503)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

        self.send_response(200)
        if payload["method"] == "initialize":
            self.send_header("Mcp-Session-Id", "session-test")
        self.send_header("Content-Type", "application/json")
        if payload.get("id") is not None:
            response_id = payload["id"]
            if (payload["method"] == "tools/call" and
                    type(self).tools_call_response_id is not None):
                response_id = type(self).tools_call_response_id
            result = state.get(
                "tools_call_result",
                {
                    "ok": True,
                    "protocolVersion": "2025-06-18"
                    if payload["method"] == "initialize" else None,
                },
            )
            response = {
                "jsonrpc": "2.0",
                "id": response_id,
                "result": result,
            }
            body = json.dumps(response).encode()
        else:
            body = b"Accepted"
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def start_server():
    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, thread


class IdaMcpHttpTests(unittest.TestCase):
    def setUp(self):
        Handler.requests = []
        Handler.states = {}
        Handler.tools_call_response_id = None

    def test_initialize_session_then_tools_call(self):
        server, thread = start_server()
        try:
            client = McpHttp(f"http://127.0.0.1:{server.server_port}/mcp", 2)
            first = client.call("decompile", {"address": "0x123"})
            second = client.call("xrefs_to", {"addrs": ["0x123"]})
            self.assertEqual(first["result"]["ok"], True)
            self.assertEqual(second["result"]["ok"], True)
            self.assertEqual(
                [item[0]["method"] for item in Handler.requests],
                [
                    "initialize",
                    "notifications/initialized",
                    "tools/call",
                    "tools/call",
                ],
            )
            self.assertEqual(Handler.requests[2][1], "session-test")
            self.assertEqual(Handler.requests[3][1], "session-test")
            self.assertEqual(Handler.requests[3][2], "2025-06-18")
        finally:
            server.shutdown()
            thread.join()
            server.server_close()

    def test_list_tools_uses_tools_list_method(self):
        server, thread = start_server()
        try:
            client = McpHttp(f"http://127.0.0.1:{server.server_port}/mcp", 2)
            result = client.list_tools()
            self.assertEqual(result["result"]["ok"], True)
            self.assertEqual(
                [item[0]["method"] for item in Handler.requests],
                ["initialize", "notifications/initialized", "tools/list"],
            )
        finally:
            server.shutdown()
            thread.join()
            server.server_close()

    def test_tools_call_rejects_response_for_a_different_request_id(self):
        Handler.tools_call_response_id = 999999
        server, thread = start_server()
        try:
            client = McpHttp(f"http://127.0.0.1:{server.server_port}/mcp", 2)
            with self.assertRaisesRegex(RuntimeError, "no response for request id"):
                client.call("decompile", {"addr": "0x123"})
        finally:
            server.shutdown()
            thread.join()
            server.server_close()

    def test_transient_tools_call_failure_retries_with_a_new_request_id(self):
        Handler.states["/mcp"] = {"tools_call_failures": 1}
        server, thread = start_server()
        try:
            client = McpHttp(
                f"http://127.0.0.1:{server.server_port}/mcp",
                2,
                retries=1,
                retry_backoff=0,
            )
            result = client.call("lookup_funcs", {"queries": ["0x1000"]})

            self.assertEqual(result["result"]["ok"], True)
            tool_calls = [
                request[0]
                for request in Handler.requests
                if request[0]["method"] == "tools/call"
            ]
            self.assertEqual([call["id"] for call in tool_calls], [2, 3])
            self.assertEqual(result["id"], 3)
        finally:
            server.shutdown()
            thread.join()
            server.server_close()

    def test_batch_queries_instances_in_parallel_and_keeps_config_order(self):
        barrier = threading.Barrier(2)
        Handler.states["/main/mcp"] = {
            "barrier": barrier,
            "tools_call_delay": 0.15,
            "tools_call_result": {
                "isError": False,
                "structuredContent": [
                    {
                        "query": "0x2000",
                        "fn": {"addr": "0x2000", "name": "Second", "size": "0x20"},
                        "error": None,
                    },
                    {
                        "query": "0x1000",
                        "fn": {"addr": "0x1000", "name": "First", "size": "0x10"},
                        "error": None,
                    },
                ],
            },
        }
        Handler.states["/prefs/mcp"] = {
            "barrier": barrier,
            "tools_call_result": {
                "isError": False,
                "structuredContent": [
                    {
                        "query": "0x9000",
                        "fn": {"addr": "0x9000", "name": "Settings", "size": "0x30"},
                        "error": None,
                    },
                ],
            },
        }
        first, first_thread = start_server()
        second, second_thread = start_server()
        try:
            config = {
                "timeout": 1.5,
                "retries": 0,
                "instances": [
                    {
                        "label": "main-runtime",
                        "endpoint": f"http://127.0.0.1:{first.server_port}/main/mcp",
                        "functions": ["0x1000", "0x2000"],
                    },
                    {
                        "label": "preferences",
                        "endpoint": f"http://127.0.0.1:{second.server_port}/prefs/mcp",
                        "functions": ["0x9000"],
                    },
                ],
            }
            report = run_batch(config, workers=2)

            self.assertEqual(report["schema"], "odebug-ida-function-batch-v1")
            self.assertTrue(report["readOnly"])
            self.assertFalse(report["dryRun"])
            self.assertEqual(
                [item["label"] for item in report["instances"]],
                ["main-runtime", "preferences"],
            )
            main_functions = report["instances"][0]["functions"]
            self.assertEqual(
                [item["query"] for item in main_functions],
                ["0x1000", "0x2000"],
            )
            self.assertEqual(main_functions[0]["function"]["name"], "First")
            self.assertEqual(report["summary"]["instancesSucceeded"], 2)
            self.assertEqual(report["summary"]["queriesRequested"], 3)
            self.assertEqual(report["summary"]["queriesReturned"], 3)
        finally:
            for server in (first, second):
                server.shutdown()
            for thread in (first_thread, second_thread):
                thread.join()
            for server in (first, second):
                server.server_close()

    def test_batch_config_rejects_duplicate_instance_labels_before_network(self):
        config = {
            "instances": [
                {"label": "same", "port": 13337, "functions": ["0x1000"]},
                {"label": "same", "port": 13338, "functions": ["0x2000"]},
            ]
        }
        with self.assertRaisesRegex(BatchConfigError, "duplicate instance label"):
            run_batch(config)

    def test_cli_dry_run_writes_reviewable_json_without_network(self):
        config = {
            "timeout": 7,
            "retries": 2,
            "instances": [
                {
                    "label": "main-runtime",
                    "port": 13337,
                    "functions": ["0x1000", "0x2000"],
                },
                {
                    "label": "preferences",
                    "endpoint": "http://127.0.0.1:13342/mcp",
                    "functions": ["0x9000"],
                },
            ],
        }
        with tempfile.TemporaryDirectory() as directory:
            config_path = Path(directory) / "instances.json"
            output_path = Path(directory) / "report.json"
            config_path.write_text(json.dumps(config), encoding="utf-8")
            output = io.StringIO()
            with mock.patch("ida_mcp_http.McpHttp") as client_type, \
                    redirect_stdout(output):
                exit_code = module_main(
                    [
                        "--config",
                        str(config_path),
                        "--dry-run",
                        "--out",
                        str(output_path),
                    ]
                )

            self.assertEqual(exit_code, 0)
            client_type.assert_not_called()
            stdout_report = json.loads(output.getvalue())
            file_report = json.loads(output_path.read_text(encoding="utf-8"))
            self.assertEqual(stdout_report, file_report)
            self.assertTrue(stdout_report["dryRun"])
            self.assertEqual(stdout_report["summary"]["queriesPlanned"], 3)
            self.assertEqual(
                [item["timeout"] for item in stdout_report["instances"]],
                [7, 7],
            )
            self.assertEqual(
                [item["retries"] for item in stdout_report["instances"]],
                [2, 2],
            )


if __name__ == "__main__":
    unittest.main()
