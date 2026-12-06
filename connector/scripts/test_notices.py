"""Tests for connector/scripts/notices.py (third-party licence notices generator).

Uses a fake module cache and fake `go version -m` output; nothing is built. Run by `make test-connector`.
"""

import importlib.util
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


notices = load("connector_notices", os.path.join(HERE, "notices.py"))

MIT = """MIT License

Copyright (c) 2024 Example Author

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED.
"""

BSD2 = """Copyright (c) 2013 Example Author. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS".
"""

BSD3 = """Copyright 2009 The Go Authors.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

   * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
   * Neither the name of Google LLC nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS".
"""

GPL = """GNU GENERAL PUBLIC LICENSE
Version 3, 29 June 2007

Everyone is permitted to copy and distribute verbatim copies of this license document.
"""

# MIT wording plus an advertising clause is not a standard licence: it must not be guessed.
ODD = MIT + "\nAll advertising materials mentioning features of this software must display credit.\n"

INFO = """/x/meeplemesh-connector: go1.24.7
\tpath\texample.org/connector/cmd/connector
\tmod\texample.org/connector\t(devel)\t
\tdep\texample.com/Alpha\tv1.0.0\th1:aaa=
\tdep\texample.com/beta\tv2.1.0\th1:bbb=
\tbuild\t-compiler=gc
"""


class NoticesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.cache = os.path.join(self.tmp.name, "mod")
        self.goroot = os.path.join(self.tmp.name, "goroot")
        os.makedirs(self.goroot)
        self.write(os.path.join(self.goroot, "LICENSE"), BSD3)
        # Module cache escapes capitals: example.com/Alpha -> example.com/!alpha
        self.add("example.com/!alpha@v1.0.0", "LICENSE", MIT)
        self.add("example.com/beta@v2.1.0", "LICENSE.md", BSD2)
        # In the cache (and go.mod) but not linked, like test-only modules: must never appear.
        self.add("example.com/testonly@v9.9.9", "LICENSE", MIT)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, path, text):
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)

    def add(self, directory, filename, text):
        d = os.path.join(self.cache, directory)
        os.makedirs(d, exist_ok=True)
        self.write(os.path.join(d, filename), text)

    def gen(self, info=INFO):
        return notices.generate(info, self.cache, self.goroot)

    def test_lists_linked_modules_with_full_texts_and_toolchain(self):
        text = self.gen()
        go, mods = notices.parse_notices(text)
        self.assertEqual("go1.24.7", go)
        self.assertEqual({("example.com/Alpha", "v1.0.0"), ("example.com/beta", "v2.1.0")}, mods)
        self.assertIn("(MIT)", text)
        self.assertIn("(BSD-2-Clause)", text)
        self.assertIn("(BSD-3-Clause)", text)
        # Full licence text, not just a name.
        self.assertIn("Permission is hereby granted, free of charge", text)
        self.assertIn("Redistributions in binary form must reproduce", text)
        self.assertIn("Neither the name of Google LLC", text)

    def test_test_only_module_is_excluded(self):
        self.assertNotIn("testonly", self.gen())

    def test_deterministic(self):
        self.assertEqual(self.gen(), self.gen())

    def test_missing_licence_file_fails(self):
        os.remove(os.path.join(self.cache, "example.com", "beta@v2.1.0", "LICENSE.md"))
        with self.assertRaises(notices.NoticeError) as ctx:
            self.gen()
        self.assertIn("no licence file found for linked module example.com/beta", str(ctx.exception))

    def test_module_missing_from_cache_fails(self):
        with self.assertRaises(notices.NoticeError) as ctx:
            self.gen(INFO + "\tdep\texample.com/gamma\tv0.1.0\th1:ccc=\n")
        self.assertIn("not in the module cache", str(ctx.exception))

    def test_disallowed_licence_fails(self):
        self.add("example.com/beta@v2.1.0", "LICENSE.md", GPL)
        with self.assertRaises(notices.NoticeError) as ctx:
            self.gen()
        self.assertIn("not on the allow-list", str(ctx.exception))
        self.assertIn("example.com/beta", str(ctx.exception))

    def test_ambiguous_licence_fails(self):
        self.add("example.com/beta@v2.1.0", "LICENSE.md", MIT + BSD3)
        with self.assertRaises(notices.NoticeError):
            self.gen()

    def test_classify(self):
        self.assertEqual("MIT", notices.classify(MIT))
        self.assertEqual("BSD-2-Clause", notices.classify(BSD2))
        self.assertEqual("BSD-3-Clause", notices.classify(BSD3))
        self.assertIsNone(notices.classify(GPL))
        self.assertIsNone(notices.classify(ODD))
        self.assertIsNone(notices.classify(""))

    def test_unusable_toolchain_licence_fails(self):
        self.write(os.path.join(self.goroot, "LICENSE"), GPL)
        with self.assertRaises(notices.NoticeError):
            self.gen()
        os.remove(os.path.join(self.goroot, "LICENSE"))
        with self.assertRaises(notices.NoticeError):
            self.gen()

    def test_replaced_module_fails(self):
        with self.assertRaises(notices.NoticeError):
            self.gen(INFO + "\t=>\t../local\t\n")

    def test_not_build_info(self):
        with self.assertRaises(notices.NoticeError):
            notices.parse_build_info("")


if __name__ == "__main__":
    unittest.main()
