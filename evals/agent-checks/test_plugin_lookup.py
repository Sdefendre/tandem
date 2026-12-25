"""Regression tests for the helper's terminal plugin diagnostics. No real Swift."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run


class PluginLookupTests(unittest.TestCase):
    def check_unavailable(self, selector, reason):
        with tempfile.TemporaryDirectory() as name:
            work = Path(name).resolve()
            run.setup(work, "agent-check")
            if selector is not None:
                (work / "tools/xcode-select").write_text("#!/bin/sh\n" + selector + "\n")
            home = work / "request"
            process = run.launch(work / "checkout", home, "agent-check",
                                 {"command": "test"}, ["missing-plugin"], library=False)
            status, output = run.finish(process)
            self.assertEqual(status, 1)
            self.assertIn(reason, output)
            self.assertIn("Do not retry", output)
            self.assertEqual([args for args in run.trace(home) if args[0] == "swift"],
                             [["swift", "test", "-j", "2"]])
            return run.trace(home)

    def test_only_compiler_summaries_allow_plugin_recovery(self):
        for response, expected in [("emit-plugin", 0), ("color-plugin", 0),
                                   ("mixed-plugin-error", 1), ("mixed-build-error", 1)]:
            with self.subTest(response=response), tempfile.TemporaryDirectory() as name:
                work = Path(name).resolve()
                run.setup(work, "agent-check")
                home = work / "request"
                process = run.launch(work / "checkout", home, "agent-check",
                                     {"command": "test"}, [response, "pass"])
                status, output = run.finish(process)
                self.assertEqual(status, expected, output)
                trace = run.trace(home)
                self.assertEqual([args[0] for args in trace],
                                 ["swift", "xcode-select", "swift"] if expected == 0 else ["swift"])
                if expected == 0:
                    self.assertIn("-load-plugin-library", trace[-1])

    def test_library_missing(self):
        self.assertEqual(self.check_unavailable(None, "libTestingMacros.dylib is missing"),
                         [["swift", "test", "-j", "2"], ["xcode-select", "-p"]])

    def test_selector_failed(self):
        self.check_unavailable("exit 1", "developer directory unavailable")

    def test_empty_selector(self):
        self.check_unavailable("exit 0", "developer directory unavailable")


if __name__ == "__main__":
    unittest.main()
