"""RG-88: lightweight guard for the ten editor domain owners."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
DOMAINS = ROOT / "Sidenotes" / "Models" / "Editor"
OWNERS = (
    "EditorLayoutController", "EditorHistoryController", "EditorMediaCache",
    "EditorToolPreferences", "EditorInkController", "EditorSelectionController",
    "EditorRichTextController", "EditorPersistenceController",
    "EditorSyncController", "EditorCaptureController",
)


class EditorBoundariesTests(unittest.TestCase):
    def test_domain_owners_do_not_depend_on_facade_or_siblings(self):
        for owner in OWNERS:
            with self.subTest(owner=owner):
                source = (DOMAINS / f"{owner}.swift").read_text(encoding="utf-8")
                # Remove comment-only lines; a forbidden reference in code is
                # intentionally rejected, even if it is only a type annotation.
                source = "\n".join(line for line in source.splitlines()
                                   if not line.lstrip().startswith("//"))
                forbidden = set(OWNERS) - {owner}
                forbidden.update(("NotebookEditorModel", "LibraryStore", "BackupManager"))
                for symbol in sorted(forbidden):
                    self.assertIsNone(re.search(r"\b" + re.escape(symbol) + r"\b", source),
                                      f"{owner} depends on {symbol}")

    def test_task_and_capture_bookkeeping_remain_private(self):
        rich = (DOMAINS / "EditorRichTextController.swift").read_text(encoding="utf-8")
        capture = (DOMAINS / "EditorCaptureController.swift").read_text(encoding="utf-8")
        for field in ("richSaveTask", "richCommitTask"):
            self.assertRegex(rich, r"private var " + field + r"\b")
        for field in ("handledRequests", "lastNudge", "nudgeCount"):
            self.assertRegex(capture, r"private var " + field + r"\b")
        for field in ("chatBusy", "pendingNotes"):
            self.assertRegex(capture, r"private\(set\) var " + field + r"\b")


if __name__ == "__main__":
    unittest.main()
