"""Tests for tools/reports/junit_to_html.py (mocked: synthetic JUnit XML)."""

import os
import sys
import unittest

from helpers import ROOT, TempDir, write

sys.path.insert(0, os.path.join(ROOT, "tools", "reports"))
import junit_to_html  # noqa: E402

XML = """<?xml version="1.0"?>
<testsuites><testsuite name="demo" tests="3">
<testcase classname="a.B" name="ok" time="0.5"/>
<testcase classname="a.B" name="bad" time="0.1"><failure message="boom">x &lt;y&gt; trace</failure></testcase>
<testcase classname="a.B" name="skip"><skipped message="why"/></testcase>
</testsuite></testsuites>
"""


class JunitToHtmlTest(unittest.TestCase):
    def test_renders_results_and_label(self):
        with TempDir() as d:
            xml = write(d, "r.xml", XML)
            out = os.path.join(d, "o", "index.html")
            self.assertEqual(0, junit_to_html.main(["x", out, xml]))
            with open(out, encoding="utf-8") as fh:
                html = fh.read()
        self.assertIn("Mocked unit tests (no TTS runtime)", html)
        self.assertIn("3 tests: 1 passed, 1 failed, 0 errors, 1 skipped", html)
        self.assertIn("x &lt;y&gt; trace", html)
        self.assertNotIn("<y>", html)

    def test_missing_and_broken_reports_are_visible(self):
        with TempDir() as d:
            bad = write(d, "bad.xml", "<testsuites>")
            html = junit_to_html.render([("m", os.path.join(d, "nope.xml")), ("b", bad)])
        self.assertIn("Not produced: nope.xml", html)
        self.assertIn("Unreadable report", html)

    def test_usage_error(self):
        self.assertEqual(2, junit_to_html.main(["x"]))


if __name__ == "__main__":
    unittest.main()
