import tempfile
import unittest
from pathlib import Path
from ui_test_shards import GROUPS, plan, verify


class ShardTests(unittest.TestCase):
    def test_partition(self):
        matrix = plan()["include"]
        self.assertEqual(len(matrix), 4)
        self.assertEqual(len({name for group in matrix for name in group["expected"]}),
                         sum(len(group["expected"]) for group in matrix))
        # Les tests d'encre tournent une seule fois, dans leur groupe isolé.
        ink = [group for group in matrix if "SidenotesInkTests" in group["filters"]]
        self.assertEqual(len(ink), 1)
        self.assertEqual(ink[0]["group"], "encre-rendu")
        self.assertEqual(ink[0]["filters"], ["SidenotesInkTests"])
        self.assertIn("testExtraLargeInk", ink[0]["expected"])

    def test_ink_name_clash_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "UITests").mkdir()
            (root / "InkTests").mkdir()
            (root / "UITests" / "Tests.swift").write_text(
                "\n".join(f"func {name}() {{}}" for names in GROUPS.values() for name in names))
            (root / "InkTests" / "Tests.swift").write_text("func testTapOpensNotebook() {}")
            with self.assertRaises(ValueError):
                plan(root)

    def test_new_unassigned_test_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "UITests").mkdir()
            (root / "InkTests").mkdir()
            (root / "UITests" / "Tests.swift").write_text(
                "\n".join(f"func {name}() {{}}" for names in GROUPS.values() for name in names)
                + "\nfunc testNew() {}")
            (root / "InkTests" / "Tests.swift").write_text("func testInk() {}")
            with self.assertRaises(ValueError):
                plan(root)

    def test_missing_skipped_and_wrong_results_rejected(self):
        good = {"totalTestCount": 1, "passedTests": 1, "failedTests": 0, "skippedTests": 0}
        log = "Test Case '-[Example testOne]' passed (1.0 seconds)."
        verify(["testOne"], good, log)
        for summary, text in [
            (dict(good, skippedTests=1), log),
            (dict(good, passedTests=0), log),
            (good, ""),
            (good, log.replace("testOne", "testOther")),
            (good, log + "\n" + log),
        ]:
            with self.assertRaises(ValueError):
                verify(["testOne"], summary, text)
