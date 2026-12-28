# grep exits 1 for "no match" and 2 for an error. A check that reads only its output takes the
# error for "nothing found" and passes
load("checks.star", "done", "expect", "fails")
load("core.star", "fix_shebangs", "grep_files")
load("finish.star", "to_store")

def test():
    dir = mktemp("-d")
    setenv(NIX_BUILD_TOP = mktemp("-d"))
    write(dir + "/hit", "names /the/prefix")
    write(dir + "/miss", "names nothing")
    expect("hit", grep_files("-rlF", "/the/prefix", dir) == [dir + "/hit"])
    expect("no match is an empty list", grep_files("-rlF", "/elsewhere", dir) == [])
    fails("an error stops", grep_files, "-rlF", "/the/prefix", dir + "/absent")

    # prepare: a script that cannot be read
    src = mktemp("-d")
    write(src + "/script", "#!/usr/bin/env sh\n")
    chmod("100", src + "/script")
    fails("fix_shebangs stops", fix_shebangs, src)

    # finish: sudo-like modes (0111) hid a file from the check for the install prefix
    out = mktemp("-d")
    mkdir(out + "/share")
    write(out + "/share/secret", "root=" + out)
    chmod("111", out + "/share/secret")
    r = attempt(to_store, out, out + "-store", [], False)
    expect("unreadable file is checked: %s" % r.error, not r.ok and "not relocatable: 1 files" in r.error)

test()
done()
