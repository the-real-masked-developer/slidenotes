import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ci_modules import RULES, SWIFT, changed_paths, fingerprint, impact, swift_sources


class ImpactTests(unittest.TestCase):
    def targets(self, *paths):
        return set(impact(paths)["targets"])

    def test_quality_source_transitive(self):
        self.assertEqual(self.targets("Sidenotes/Services/QualitySupport.swift"),
                         {"quality", "app", "ipa", "simulator", "mac"})

    def test_quality_domains_and_layout_transitive(self):
        for path in ("Sidenotes/Services/Quality/PageResourceCache.swift",
                     "Sidenotes/Services/PageLayoutIndex.swift"):
            self.assertEqual(self.targets(path), {"quality", "app", "ipa", "simulator", "mac"})

    def test_share_transitive(self):
        self.assertEqual(self.targets("Sidenotes/Services/ShareCrypto.swift"),
                         {"share", "app", "ipa", "simulator", "mac", "pc"})

    def test_ui_only(self):
        self.assertEqual(self.targets("UITests/SidenotesUITests.swift"),
                         {"partition", "simulator"})

    def test_editor_not_assumed_independent(self):
        self.assertEqual(self.targets("Sidenotes/Views/NotebookCanvas.swift"),
                         {"app", "ipa", "simulator", "mac"})

    def test_pc_only(self):
        self.assertEqual(self.targets("pc/Sidenotes.PC/Main.cs"), {"pc"})

    def test_release(self):
        self.assertEqual(self.targets("scripts/release_metadata.py"), {"release", "ipa"})

    def test_docs(self):
        self.assertEqual(self.targets("README.md", "docs/memory/STATUS.md"), set())

    def test_unknown_fails_open_to_full(self):
        result = impact(["new/dependency.lock"])
        self.assertTrue(result["full"])
        self.assertEqual(set(result["targets"]), set(RULES))
        self.assertEqual(result["unknown"], ["new/dependency.lock"])

    def test_full_and_union(self):
        self.assertEqual(set(impact([], True)["targets"]), set(RULES))
        self.assertEqual(self.targets("UITests/a.swift", "pc/a.cs"),
                         {"partition", "simulator", "pc"})

    @patch("ci_modules.subprocess.check_output")
    def test_diff_includes_both_rename_paths(self, command):
        command.side_effect = ["abc\n", b"old.swift\0new.swift\0"]
        self.assertEqual(changed_paths("origin/main"), ["old.swift", "new.swift"])
        self.assertIn("--no-renames", command.call_args.args[0])

    def test_workflow_native_cache_hit_and_miss(self):
        # Exercise the actual shell blocks with a stub: always execute checks,
        # only request a fresh compilation when there is no exact cache hit.
        import os
        import subprocess
        workflow = (Path(__file__).resolve().parents[1] /
                    ".github/workflows/ci-module.yml").read_text()
        for target, label in (("quality", "QualityChecks"), ("share", "ShareChecks")):
            step = workflow.split(f"- name: Compiler si nécessaire, exécuter {label}\n", 1)[1]
            block = step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0]
            script = "python3() { printf '%s\\n' \"$@\"; }\n" + block
            for hit in ("true", "false", "", None):
                with self.subTest(target=target, hit=hit):
                    env = dict(os.environ, RUNNER_TEMP="/tmp/with space")
                    env.pop("HIT", None)
                    if hit is not None:
                        env["HIT"] = hit
                    output = subprocess.check_output(
                        ["bash", "-c", script], env=env, text=True).splitlines()
                    expected = ["scripts/ci_modules.py", "run", "--target", target,
                                "--cache-dir", "/tmp/with space/sidenotes-module-cache"]
                    if hit != "true":
                        expected.append("--fresh")
                    self.assertEqual(output, expected)

    def test_exact_cache_key(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            names = set(SWIFT["quality"] + SWIFT["share"]) | {
                "scripts/ci_modules.py", "tests/vectors/share-v1.json"}
            for name in names:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(name)
            domain = root / "Sidenotes/Services/Quality/Domain.swift"
            domain.parent.mkdir(parents=True, exist_ok=True)
            domain.write_text("first")
            self.assertIn(domain.relative_to(root).as_posix(), swift_sources("quality", root))
            old = fingerprint("quality", root, ("Xcode A",))
            domain.write_text("second")
            self.assertNotEqual(old, fingerprint("quality", root, ("Xcode A",)))
            domain.write_text("first")
            old_share = fingerprint("share", root, ("Xcode A",))
            self.assertEqual(old, fingerprint("quality", root, ("Xcode A",)))
            self.assertNotEqual(old, fingerprint("quality", root, ("Xcode B",)))
            (root / "tests/vectors/share-v1.json").write_text("new")
            self.assertEqual(old, fingerprint("quality", root, ("Xcode A",)))
            self.assertNotEqual(old_share, fingerprint("share", root, ("Xcode A",)))
            (root / SWIFT["quality"][0]).write_text("changed")
            self.assertNotEqual(old, fingerprint("quality", root, ("Xcode A",)))


if __name__ == "__main__":
    unittest.main()
