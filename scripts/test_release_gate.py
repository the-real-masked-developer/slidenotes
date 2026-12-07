import unittest
from release_gate import state


class GateTests(unittest.TestCase):
    def run_data(self, number=1, sha="a", status="completed", conclusion="success", branch="main", event="push"):
        return dict(id=number, head_sha=sha, status=status, conclusion=conclusion, head_branch=branch, event=event)

    def test_no_other_sha_branch_or_event(self):
        self.assertEqual(state([self.run_data(sha="b"), self.run_data(branch="other"),
                                self.run_data(event="pull_request")], "a"), "pending")

    def test_xctest_artifact_verification_keeps_upload_step(self):
        from pathlib import Path
        workflow = (Path(__file__).resolve().parents[1] / ".github/workflows/ui-tests.yml").read_text()
        self.assertIn("grep -E '^\\./Products/[^/]+\\.xctestrun$' test-package/archive-list.txt", workflow)
        self.assertIn("      - name: Transférer les binaires de test\n        uses: actions/upload-artifact@", workflow)
        self.assertIn("needs: [plan, build-tests, ui-tests]", workflow)
        for line in ("  plan:", "  build-tests:", "  ui-tests:", "  validation:",
                     "      - name: Transférer les binaires de test"):
            self.assertEqual(workflow.splitlines().count(line), 1, line)

    def test_latest_run(self):
        self.assertEqual(state([self.run_data(), self.run_data(number=2, status="in_progress")], "a"), "pending")
        self.assertEqual(state([self.run_data(), self.run_data(number=2, conclusion="cancelled")], "a"), "failure")
        self.assertEqual(state([self.run_data(conclusion="failure"), self.run_data(number=2)], "a"), "success")


if __name__ == "__main__":
    unittest.main()
