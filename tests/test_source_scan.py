#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_source_scan.py"


class SourceScanTests(unittest.TestCase):
    def test_scan_methods_and_hooks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            header = root / "ReplicaView.h"
            header.write_text(
                """
@interface ReplicaViewReplica : NSObject
// evidence: ida:0x200
@property (nonatomic) BOOL enabled;
@property (nonatomic, readonly) NSInteger count;
@property (nonatomic, getter=isReady, setter=markReady:) BOOL ready;
@property (nonatomic, copy) NSArray *items;
@end

@interface ReplicaViewReplica (RuntimeOnly)
@property (nonatomic) BOOL categoryOnly;
@end
""",
                encoding="utf-8",
            )
            source = root / "Replica.m"
            source.write_text(
                """
@implementation ReplicaView
// evidence: ida:0x12340
- (void)layoutSubviews { }
- (CGSize)sizeForItem:(id)item mode:(NSInteger)mode { return CGSizeZero; }
- (void)multiLine:(id)value
            second:(NSInteger)value {
}
@end

%hook ReplicaProvider
- (id)provide:(id)value { return value; }
%end

@implementation ReplicaViewReplica
- (BOOL)enabled { return YES; }
- (void)refresh { }
@end

@implementation SourceIdentifierAdapter
- (void)mapMe { }
@end

static void install(void) {
  MSHookMessageEx(NSClassFromString(@"RuntimeView"), @selector(update:), hook, &orig);
}
""",
                encoding="utf-8",
            )
            out = root / "source.json"
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(root),
                    "--out",
                    str(out),
                    "--strip-suffix",
                    "Replica",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            document = json.loads(out.read_text())
            selectors = {
                (item["class"], item["selector"], item["hookMode"])
                for item in document["methods"]
            }
            self.assertIn(("ReplicaView", "layoutSubviews", "source"), selectors)
            self.assertIn(("ReplicaView", "sizeForItem:mode:", "source"), selectors)
            self.assertIn(("ReplicaView", "multiLine:second:", "source"), selectors)
            self.assertIn(("ReplicaProvider", "provide:", "hook"), selectors)
            self.assertIn(("RuntimeView", "update:", "runtime-hook"), selectors)
            self.assertIn(("ReplicaView", "refresh", "source"), selectors)
            self.assertIn(("ReplicaView", "enabled", "source"), selectors)
            self.assertIn(("ReplicaView", "setEnabled:", "property-synthesized"), selectors)
            self.assertIn(("ReplicaView", "count", "property-synthesized"), selectors)
            self.assertNotIn(("ReplicaView", "setCount:", "property-synthesized"), selectors)
            self.assertIn(("ReplicaView", "isReady", "property-synthesized"), selectors)
            self.assertIn(("ReplicaView", "markReady:", "property-synthesized"), selectors)
            self.assertIn(("ReplicaView", "items", "property-synthesized"), selectors)
            self.assertIn(("ReplicaView", "setItems:", "property-synthesized"), selectors)
            self.assertNotIn(("ReplicaView", "categoryOnly", "property-synthesized"), selectors)

            class_map = root / "class-map.json"
            class_map.write_text(
                json.dumps({"maps": {"OriginalIdentifier": "SourceIdentifierAdapter"}}),
                encoding="utf-8",
            )
            mapped_out = root / "mapped-source.json"
            mapped = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(root),
                    "--out",
                    str(mapped_out),
                    "--map-file",
                    str(class_map),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(mapped.returncode, 0, mapped.stderr)
            mapped_document = json.loads(mapped_out.read_text())
            self.assertEqual(
                mapped_document["classMap"],
                {"SourceIdentifierAdapter": "OriginalIdentifier"},
            )
            self.assertIn(
                ("OriginalIdentifier", "mapMe"),
                {(item["class"], item["selector"]) for item in mapped_document["methods"]},
            )


if __name__ == "__main__":
    unittest.main()
