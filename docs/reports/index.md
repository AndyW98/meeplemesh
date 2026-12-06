# Test & coverage reports

The Pages workflow publishes the reports from the latest run on `main` next to these docs. They are
published even when tests fail, so failures are visible here. Release gating lives in CI, not here.

!!! warning "Mocked unit tests, not in-game results"
    Every test behind these reports runs against stubs of the Tabletop Simulator API (no TTS
    runtime). In-game results appear only in iteration checkpoint pages written from actual runs.

- <a href="tests/index.html">Unit test report</a>: busted (Lua 5.2) and tooling tests, each case
  with its result.
- <a href="coverage/index.html">Coverage report (LuaCov)</a>: line coverage by file.
- Raw JUnit XML: <a href="tests/lua-junit.xml">Lua</a>, <a href="tests/tools-junit.xml">tooling</a>.

These links only work on the published site. Locally, generate the reports with:

```sh
make check && make coverage
python3 tools/reports/junit_to_html.py build/reports/tests/index.html \
  build/reports/tests/lua-junit.xml build/reports/tests/tools-junit.xml
# build/reports/tests/index.html, build/reports/coverage/index.html
```

See [Testing](../TESTING.md) for what the tests cover.
