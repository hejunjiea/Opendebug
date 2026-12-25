"""Regression contracts for Settings link navigation found during device acceptance."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8")


class Batch13ContractTests(unittest.TestCase):
    def setUp(self):
        self.root = read("Settings/ODSettingsRootController.m")
        self.cells = read("Settings/ODSettingsCells.m")

    def test_links_are_owned_by_root_and_use_the_link_cell_type(self):
        start = self.root.index("- (PSSpecifier *)od_linkSpecifierWithTitle:")
        end = self.root.index("- (void)tableView:", start)
        link = self.root[start:end]
        self.assertIn("ODSettingsCellSpecifier([ODSettingsLinkCell class], title, 64.0)", link)
        self.assertIn("spec.target = self;", link)
        self.assertIn("spec.cellType = PSLinkCell;", link)
        self.assertIn("spec.detailControllerClass = detailClass;", link)

    def test_link_selection_explicitly_pushes_the_registered_detail_controller(self):
        start = self.root.index("- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:")
        end = self.root.index("- (NSMutableArray *)od_buildSpecifiers", start)
        route = self.root[start:end]
        expected = (
            "PSSpecifier *spec = [self specifierAtIndex:[self indexForIndexPath:indexPath]];",
            "Class detailClass = spec.detailControllerClass;",
            "if (!detailClass) {",
            "[self.navigationController pushViewController:controller animated:YES];",
            "[tableView deselectRowAtIndexPath:indexPath animated:YES];",
        )
        for token in expected:
            self.assertIn(token, route)
        self.assertLess(route.index("if (!detailClass)"), route.index("[[detailClass alloc] init]"))
        self.assertLess(route.index("deselectRowAtIndexPath"), route.index("pushViewController"))

    def test_custom_link_cell_removes_native_accessory_after_every_refresh(self):
        start = self.cells.index("@implementation ODSettingsLinkCell")
        end = self.cells.index("@end", start)
        cell = self.cells[start:end]
        refresh = cell[cell.index("- (void)refreshCellContentsWithSpecifier:"):]
        self.assertIn("[super refreshCellContentsWithSpecifier:specifier];", refresh)
        # PSLinkCell routes correctly, but Preferences may also add its own accessory.
        # The row draws and lays out a custom chevron, so suppress the native one.
        self.assertIn("self.accessoryType = UITableViewCellAccessoryNone;", refresh)
        self.assertIn("self.accessoryView = nil;", refresh)
        self.assertLess(refresh.index("self.chevronView.hidden = !disclosure;"),
                        refresh.index("self.accessoryType = UITableViewCellAccessoryNone;"))
        self.assertIn('[UIImage systemImageNamed:@"chevron.right"]', cell)

    def test_all_links_named_by_root_still_expose_a_detail_class(self):
        calls = self.root.count("od_linkSpecifierWithTitle:")
        expected = calls - 1  # the helper declaration and implementation is one call site
        # Count actual messages from od_buildSpecifiers, not the declaration.
        build = self.root[self.root.index("- (NSMutableArray *)od_buildSpecifiers"):]
        self.assertEqual(build.count("[self od_linkSpecifierWithTitle:"), expected)
        self.assertEqual(build.count("detailClass:"), expected)
        for class_name in (
            "ODSettingsCapabilitiesController", "ODSettingsMCPController",
            "ODSettingsLogsController", "ODSettingsTokenController",
            "TANOpenDebugAltListController",
        ):
            self.assertRegex(build, r"detailClass:\[" + class_name + r" class\]")

    def test_acceptance_docs_separate_verified_behaviour_from_remaining_coverage(self):
        report = read("docs/merge/13-device-acceptance.md")
        for token in (
            "验收进行中", "PSLinkCell", "accessoryType = UITableViewCellAccessoryNone",
            "accessoryView = nil", "4cfc3d8cef170580303d36a2e879a5e5e10f2ae556f2ec8121b66934a649655a",
            "032d6a0adf3b58ddabbc5743e9864550382d185d7554a7ca32b9bfb636071f47",
            "22,150,380", "22,152,628", "195,800,243", "196,584,285", "正在清理运行日志",
            "日志已清理", "尚未完成的验收", "VoiceOver", "46 项",
        ):
            self.assertIn(token, report)
        # Live authentication lines stay in ignored device evidence, not in the report.
        self.assertNotIn("AUTH ", report)
        readme = read("README.md")
        self.assertIn("13-device-acceptance.md", readme)
        self.assertIn("首轮真机验收发现并修复", readme)
        ledger = read("docs/merge/01-tool-ledger.md")
        self.assertIn("## 10. 批次13 说明", ledger)
        self.assertIn("已实现待验证", ledger)
        for relative in ("docs/merge/04-progress.md", "task_plan.md", "findings.md", "progress.md"):
            text = read(relative)
            self.assertIn("批次 13", text)
            self.assertIn("真机", text)
            self.assertIn("391", text)
            self.assertIn("396", text)


if __name__ == "__main__":
    unittest.main()
