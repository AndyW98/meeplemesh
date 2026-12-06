#!/usr/bin/env python3
"""Render JUnit XML reports as one static HTML page (standard library only).

Used by the Pages workflow (#34) because JUnit XML is not readable in a browser.
Every page is labelled as mocked unit tests: no Tabletop Simulator runtime runs.

Usage: python3 tools/reports/junit_to_html.py OUT.html IN.xml [IN.xml ...]
Missing input files are listed as "not produced" so a failed run is still visible.
"""

import os
import sys
import xml.etree.ElementTree as ET
from html import escape

STYLE = """body{font:15px/1.5 system-ui,sans-serif;background:#1d2028;color:#eceef2;max-width:60rem;margin:2rem auto;padding:0 1rem}
a{color:#f2b84b}table{border-collapse:collapse;width:100%;margin:.5rem 0 1.5rem}
th,td{border-bottom:1px solid #333a46;padding:.3rem .5rem;text-align:left;vertical-align:top}
.pass{color:#6fcf97}.failure,.error{color:#eb5757}.skipped{color:#f2c94c}
.banner{border-left:4px solid #f2b84b;background:#252a33;padding:.6rem 1rem;margin:1rem 0}
pre{background:#171a20;padding:.5rem;overflow:auto;white-space:pre-wrap}"""


def parse(path):
    """Return a list of (suite, classname, name, outcome, seconds, detail)."""
    rows = []
    for suite in ET.parse(path).getroot().iter("testsuite"):
        for case in suite.iter("testcase"):
            outcome, detail = "pass", ""
            for kind in ("failure", "error", "skipped"):
                node = case.find(kind)
                if node is not None:
                    outcome = kind
                    detail = (node.text or node.get("message") or "").strip()
                    break
            rows.append((suite.get("name", ""), case.get("classname", ""), case.get("name", ""),
                         outcome, float(case.get("time") or 0), detail))
    return rows


def render(sources):
    """sources: list of (label, path). Returns the HTML document as a string."""
    parts = []
    totals = {"pass": 0, "failure": 0, "error": 0, "skipped": 0}
    for label, path in sources:
        parts.append("<h2>%s</h2>" % escape(label))
        if not os.path.isfile(path):
            parts.append('<p class="error">Not produced: %s</p>' % escape(os.path.basename(path)))
            totals["error"] += 1
            continue
        try:
            rows = parse(path)
        except ET.ParseError as exc:
            parts.append('<p class="error">Unreadable report: %s</p>' % escape(str(exc)))
            totals["error"] += 1
            continue
        counts = {k: sum(1 for r in rows if r[3] == k) for k in totals}
        for k, v in counts.items():
            totals[k] += v
        parts.append("<p>%d tests: %d passed, %d failed, %d errors, %d skipped.</p>"
                     % (len(rows), counts["pass"], counts["failure"], counts["error"], counts["skipped"]))
        parts.append("<table><tr><th>Result</th><th>Suite</th><th>Test</th><th>Time (s)</th></tr>")
        for suite, classname, name, outcome, secs, detail in rows:
            title = escape(("%s %s" % (classname, name)).strip())
            if detail:
                title += "<pre>%s</pre>" % escape(detail)
            parts.append('<tr><td class="%s">%s</td><td>%s</td><td>%s</td><td>%.3f</td></tr>'
                         % (outcome, outcome.upper(), escape(suite), title, secs))
        parts.append("</table>")
    bad = totals["failure"] + totals["error"]
    summary = "%d passed, %d failed or errored, %d skipped" % (totals["pass"], bad, totals["skipped"])
    return ("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>MeepleMesh unit test report</title>"
            "<style>%s</style></head><body><h1>Unit test report</h1>"
            "<div class=\"banner\"><strong>Mocked unit tests (no TTS runtime).</strong> These tests run against "
            "stubs of the Tabletop Simulator API. They are not in-game results. Summary: %s.</div>%s"
            "<p><a href=\"../../\">Back to the documentation</a></p></body></html>\n"
            % (STYLE, escape(summary), "".join(parts)))


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    out = argv[1]
    sources = [(os.path.splitext(os.path.basename(p))[0], p) for p in argv[2:]]
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(render(sources))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
