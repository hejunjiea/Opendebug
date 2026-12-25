import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class StatusPipelineContractTests(unittest.TestCase):
    """Regression contracts for the device-observed status heartbeat failures."""

    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_console_frames_raw_bytes_before_utf8_decoding(self):
        console = self.read("src/plugin/TANDebugConsole.m")
        buffer = self.read("src/shared/ODByteLineBuffer.m")
        self.assertIn('#import "ODByteLineBuffer.h"', console)
        self.assertIn("initWithMaxLineBytes:65536", console)
        self.assertRegex(console, r"\[inbox appendBytes:\(const uint8_t \*\)tmp length:\(NSUInteger\)n\]")
        self.assertRegex(console, r"initWithData:frame\s+encoding:NSUTF8StringEncoding")
        self.assertNotRegex(console, r"initWithBytes:tmp\s+length:")
        self.assertIn("memchr(cursor, '\\n', remaining)", buffer)
        self.assertIn("SO_NOSIGPIPE", console)
        self.assertIn("send(fd, cursor, remaining, 0)", console)

    def test_rpc_reply_is_wire_only_and_compact(self):
        console = self.read("src/plugin/TANDebugConsole.m")
        rpc = self.read("src/plugin/ODPluginRPC.m")
        self.assertIn("tan_writeResponseFrame(fd, response.length ? response : @\"{}\");", console)
        self.assertIn("__ODEBUG_END__", console)
        self.assertIn("@\"snapshot\": published.dictionaryRepresentation", rpc)
        self.assertIn("@\"capabilities\": @(compact.count)", rpc)
        self.assertIn("@{@\"name\": name, @\"risk\": risk, @\"available\": @(available)}", rpc)
        for forbidden in ("ODStatusStore", "ODStatusPreferencesDomain", "CFPreferences"):
            self.assertNotIn(forbidden, rpc)

    def test_daemon_publishes_only_plugin_confirmed_snapshot_and_serves_memory(self):
        daemon = self.read("src/daemon/ODDaemonRPC.m")
        self.assertIn("pthread_mutex_t gODDaemonStatusLock", daemon)
        self.assertIn("ODStatusSnapshot *published = confirmed", daemon)
        self.assertIn("if (ok && published)", daemon)
        self.assertIn("ODDaemonCacheStatusSnapshot(published.dictionaryRepresentation)", daemon)
        self.assertIn('[payload[@"snapshot"] isKindOfClass:NSDictionary.class]', daemon)
        self.assertIn('isEqualToString:@"status.read"', daemon)
        self.assertIn("ODDaemonCopyCachedStatusSnapshot()", daemon)
        self.assertNotIn("ODStatusStore", daemon)

    def test_settings_renders_fetched_snapshot_instead_of_reading_other_process_prefs(self):
        root = self.read("Settings/ODSettingsRootController.m")
        capabilities = self.read("Settings/ODSettingsCapabilitiesController.m")
        client = self.read("Settings/ODSettingsLogClient.m")
        status = self.read("Settings/ODSettingsStatus.m")
        for controller in (root, capabilities):
            self.assertIn("od_statusSnapshot", controller)
            self.assertIn("od_statusRefreshGeneration", controller)
            self.assertIn("dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)", controller)
            self.assertIn("dispatch_async(dispatch_get_main_queue()", controller)
            self.assertIn("statusSnapshotWithToken:token", controller)
            self.assertIn("summaryForSnapshotAtDate:self.od_statusSnapshot", controller)
            self.assertNotIn("currentSummaryAtDate", controller)
            self.assertNotIn("currentSnapshot", controller)
            self.assertNotIn("ODStatusStore", controller)
        self.assertIn(
            r'@"!__rpc {\"op\":\"status.read\",\"request_id\":\"settings-status\"}"',
            client,
        )
        self.assertIn('[requestID isEqualToString:@"settings-status"]', client)
        self.assertIn("!ok || !ok.boolValue", client)
        self.assertNotIn("com.tanyou.opendebug.status", status)
        self.assertNotIn("ODStatusStore", status)

    def test_runtime_status_model_has_no_preferences_persistence(self):
        for relative in ("src/shared/ODStatusSnapshot.h", "src/shared/ODStatusSnapshot.m"):
            source = self.read(relative)
            self.assertNotIn("ODStatusStore", source)
            self.assertNotIn("CFPreferences", source)
            self.assertNotIn("com.tanyou.opendebug.status", source)


if __name__ == "__main__":
    unittest.main()
