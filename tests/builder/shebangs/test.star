# core.star fix_shebangs: interpreters from PATH, arguments kept, undo restores the original
load("checks.star", "done", "expect")
load("core.star", "fix_shebangs")

CASES = {
    "env": "#!/usr/bin/env sh\necho",
    "args": "#! /usr/bin/env sh -e\necho",
    "abs": "#!/usr/local/bin/bsdtar --stdin\n1",
    "sh": "#!/bin/sh\necho",
    "body": "#!/bin/sh\n#!/bin/bash in the body",
    "stub": "#!/bin/sh\nexec ruby -x \"$0\"\n#!/usr/bin/env bsdtar\n1",
    "missing": "#!/usr/bin/nonexistent\n",
}

def test():
    dir = mktemp("-d")
    setenv(NIX_BUILD_TOP = mktemp("-d"))
    for name, text in CASES.items():
        write(dir + "/" + name, text)
        chmod("+x", dir + "/" + name)
    sh_bin, tar = which("sh"), which("bsdtar")

    def got(n):
        return read(dir + "/" + n)

    fix_shebangs(dir)
    expect("env", got("env") == "#!%s\necho" % sh_bin)
    expect("escript: no extra line", len(got("abs").splitlines()) == 2)
    expect("arguments kept", got("args").splitlines()[0] == "#!%s -e" % sh_bin)
    expect("absolute", got("abs").splitlines()[0] == "#!%s --stdin" % tar)
    expect("/bin/sh stays", got("sh") == CASES["sh"])
    expect("absolute only on the first line", got("body") == CASES["body"])
    expect("env on any line", got("stub").splitlines()[2] == "#!" + tar)
    expect("not on PATH: untouched", got("missing") == CASES["missing"])
    sh("sh $f", f = dir + "/args")

    # written by a build system after prepare (pyapp entry points): not prepare's to undo
    generated = "#!%s\nimport sys" % sh_bin
    write(dir + "/generated", generated)
    fix_shebangs(dir, undo = True)
    for n in ["env", "args", "abs", "stub"]:
        expect("undo (%s)" % n, got(n) == CASES[n])

    # an npm package without dependencies has no node_modules
    fix_shebangs(dir + "/no-folder")
    expect("generated stays", got("generated") == generated)

test()
done()
