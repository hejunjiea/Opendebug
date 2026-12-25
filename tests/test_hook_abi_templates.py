import unittest
from pathlib import Path


SOURCE = Path(__file__).resolve().parents[1] / "src" / "plugin" / "TANHookConsole.m"


class HookABITemplateTests(unittest.TestCase):
    def test_required_encodings_have_matching_dispatch_and_description(self):
        source = SOURCE.read_text(encoding="utf-8")
        for encoding, implementation in (
            ("B@:@@", "tan_hook_BII"),
            ("B@:@", "tan_hook_BI"),
            ("B@:@B", "tan_hook_BIB"),
            ("v@:{CGPoint=dd}", "tan_hook_vPoint"),
            ("v@:@?", "tan_hook_vIBlock"),
            ("v@:BB", "tan_hook_vBB"),
            ("{CGSize=dd}@:d", "tan_hook_SzD"),
            ("{CGSize=dd}@:dd", "tan_hook_SzDD"),
            ("d@:", "tan_hook_D"),
            ("d@:dd", "tan_hook_DDD"),
            ("{CGRect={CGPoint=dd}{CGSize=dd}}@:", "tan_hook_Rect0"),
            ("@@:{CGPoint=dd}@", "tan_hook_IPointI"),
            ("B@:{CGPoint=dd}@", "tan_hook_BPointI"),
            ("@@:{CGPoint=dd}", "tan_hook_IPoint"),
        ):
            with self.subTest(encoding=encoding):
                self.assertIn(f'if ([s isEqualToString:@"{encoding}"]) return (IMP){implementation};', source)
                self.assertIn(f'@"{encoding}"', source[source.index("static NSString *tan_hookSigDesc"):])

    def test_point_handler_forwards_original_struct_argument(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static void tan_hook_vPoint", 1)[1].split("static IMP tan_hookImpForEncoding", 1)[0]
        self.assertIn("orig(self, _cmd, point)", body)
        self.assertIn("point.x, point.y", body)

    def test_void_block_handler_has_exact_void_abi(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static void tan_hook_vIBlock", 1)[1].split(
            "\n}\n", 1
        )[0]
        self.assertIn("void (*orig)(id, SEL, id, id) =", body)
        self.assertIn("orig(self, _cmd, p1, p2)", body)
        self.assertNotIn("tan_hook_IIII", body)

    def test_two_object_void_handler_has_exact_forwarding(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static void tan_hook_vIIForSlot", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("void (*orig)(id, SEL, id, id) =", body)
        self.assertIn("orig(self, _cmd, p1, p2)", body)
        self.assertEqual(body.count("orig(self, _cmd, p1, p2)"), 1)
        self.assertNotIn("tan_hook_IIII", body)
        self.assertNotIn("object_getClass(self)", body)
        self.assertIn('if (isVII) newImp = tan_hook_vIIForIndex(idx);', source)
        self.assertIn('@"v@:@@"', source[source.index("static NSString *tan_hookSigDesc"):])

    def test_hook_log_keeps_legacy_prefix_and_adds_main_after_selector(self):
        source = SOURCE.read_text(encoding="utf-8")
        emit = source.split("static void tan_hookEmit", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("thread=%p %s[%s %s] main=%d", emit)
        self.assertIn("pthread_main_np() != 0", emit)

    def test_application_launch_bool_object_bool_abi(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static BOOL tan_hook_BIB", 1)[1].split(
            "\n}\n", 1
        )[0]
        self.assertIn("BOOL (*orig)(id, SEL, id, BOOL) =", body)
        self.assertIn("orig(self, _cmd, p1, p2)", body)
        self.assertIn("p2 ? 1 : 0", body)

    def test_two_bool_void_handler_keeps_exact_abi(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static void tan_hook_vBB", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("void (*orig)(id, SEL, BOOL, BOOL) =", body)
        self.assertEqual(body.count("orig(self, _cmd, a, b)"), 1)
        self.assertIn("a ? 1 : 0", body)
        self.assertIn("b ? 1 : 0", body)
        self.assertNotIn("object_getClass(self) arg", body)

    def test_size_returning_handlers_forward_once_and_log_scalars(self):
        source = SOURCE.read_text(encoding="utf-8")
        for name, signature, args in (
            ("tan_hook_SzD", "TANLayoutSz (*orig)(id, SEL, double) =", "orig(self, _cmd, scale)"),
            ("tan_hook_SzDD", "TANLayoutSz (*orig)(id, SEL, double, double) =", "orig(self, _cmd, scale, minimum)"),
        ):
            with self.subTest(handler=name):
                body = source.split("static TANLayoutSz " + name, 1)[1].split("\n}\n", 1)[0]
                self.assertIn(signature, body)
                self.assertEqual(body.count(args), 1)
                self.assertIn("r.w, r.h", body)

    def test_double_returning_handlers_keep_d0_return(self):
        source = SOURCE.read_text(encoding="utf-8")
        for name, signature, call in (
            ("tan_hook_D", "double (*orig)(id, SEL) =", "orig(self, _cmd)"),
            ("tan_hook_DDD", "double (*orig)(id, SEL, double, double) =", "orig(self, _cmd, scale, minimum)"),
        ):
            with self.subTest(handler=name):
                body = source.split("static double " + name, 1)[1].split("\n}\n", 1)[0]
                self.assertIn(signature, body)
                self.assertEqual(body.count(call), 1)
                self.assertIn("return r;", body)


    def test_rect_returning_handler_forwards_once_and_logs_origin_and_size(self):
        source = SOURCE.read_text(encoding="utf-8")
        body = source.split("static TANRect tan_hook_Rect0", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("TANRect (*orig)(id, SEL) =", body)
        self.assertEqual(body.count("orig(self, _cmd)"), 1)
        self.assertIn("objc_msgSend)(self, _cmd)", body)
        self.assertIn("r.x, r.y, r.w, r.h", body)
        self.assertIn("return r;", body)

    def test_hit_test_cgpoint_handlers_forward_struct_and_event(self):
        source = SOURCE.read_text(encoding="utf-8")
        for name, return_type, call in (
            ("tan_hook_IPointI", "id", "id r = orig ? orig(self, _cmd, point, event) : nil;"),
            ("tan_hook_BPointI", "BOOL", "return orig ? orig(self, _cmd, point, event) : NO;"),
        ):
            with self.subTest(handler=name):
                body = source.split("static %s %s" % (return_type, name), 1)[1].split("\n}\n", 1)[0]
                # CGPoint 必须以真实 2×double 结构转发，且 event 仍是独立对象参数
                self.assertIn("%s (*orig)(id, SEL, TANLayoutPt, id) =" % return_type, body)
                self.assertIn(call, body)
                self.assertIn("point.x, point.y", body)
        single = source.split("static id tan_hook_IPoint(id self", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("id r = orig ? orig(self, _cmd, point) : nil;", single)
        self.assertIn("TANLayoutPt", single)


if __name__ == "__main__":
    unittest.main()
