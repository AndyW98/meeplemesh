#!/usr/bin/env python3
"""Run the tooling tests (tests/tools/test_*.py) and write a JUnit XML report.

Standard library only: unittest discovery plus a small JUnit writer, so CI
and the Pages site (#34) get a report without extra packages.

Usage: python3 tests/tools/run.py [--junit build/reports/tests/tools-junit.xml]
"""

import argparse
import os
import sys
import time
import unittest
from xml.sax.saxutils import escape, quoteattr

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


class RecordingResult(unittest.TextTestResult):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.records = []
        self._started = {}

    def startTest(self, test):
        self._started[test.id()] = time.monotonic()
        super().startTest(test)

    def _record(self, test, outcome, detail=""):
        elapsed = time.monotonic() - self._started.get(test.id(), time.monotonic())
        self.records.append((test.id(), outcome, detail, elapsed))

    def addSuccess(self, test):
        super().addSuccess(test)
        self._record(test, "pass")

    def addFailure(self, test, err):
        super().addFailure(test, err)
        self._record(test, "failure", self._exc_info_to_string(err, test))

    def addError(self, test, err):
        super().addError(test, err)
        self._record(test, "error", self._exc_info_to_string(err, test))

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self._record(test, "skipped", reason)


def write_junit(path, records, total_time):
    failures = sum(1 for r in records if r[1] == "failure")
    errors = sum(1 for r in records if r[1] == "error")
    skipped = sum(1 for r in records if r[1] == "skipped")
    lines = ['<?xml version="1.0" encoding="UTF-8"?>',
             '<testsuites name="tools (mocked: fake TTS server, no TTS)">',
             '  <testsuite name="tests/tools" tests="%d" failures="%d" errors="%d" skipped="%d" time="%.3f">'
             % (len(records), failures, errors, skipped, total_time)]
    for test_id, outcome, detail, elapsed in records:
        classname, _, name = test_id.rpartition(".")
        lines.append('    <testcase classname=%s name=%s time="%.3f">'
                     % (quoteattr(classname), quoteattr(name), elapsed))
        if outcome in ("failure", "error"):
            lines.append('      <%s message=%s>%s</%s>' % (outcome, quoteattr(detail.splitlines()[-1] if detail
                                                                         else outcome), escape(detail), outcome))
        elif outcome == "skipped":
            lines.append('      <skipped message=%s/>' % quoteattr(detail))
        lines.append('    </testcase>')
    lines += ['  </testsuite>', '</testsuites>', '']
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines))


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--junit", help="write a JUnit XML report here")
    args = parser.parse_args(argv)
    os.chdir(ROOT)
    sys.dont_write_bytecode = True
    suite = unittest.defaultTestLoader.discover(HERE, pattern="test_*.py", top_level_dir=HERE)
    runner = unittest.TextTestRunner(resultclass=RecordingResult, verbosity=2)
    start = time.monotonic()
    result = runner.run(suite)
    if args.junit:
        write_junit(args.junit, result.records, time.monotonic() - start)
        print("JUnit report: %s" % args.junit)
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main())
