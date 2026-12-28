# `load("checks.star", …)` in tests/builder/*/test.star. $pkg, $debug: the package under test
def expect(what, ok):
    if not ok:
        fail("FAIL: " + what)

def fails(what, body, *args):
    expect(what, not attempt(body, *args).ok)

def has_section(f, s):
    return s in sh_out("llvm-readelf -S $f", f = getenv("pkg") + "/" + f)

# split right: no DWARF left, .symtab kept, the DWARF in a .debug under the file's build-id
def has_debug(f):
    m = re_find("Build ID: ([0-9a-f]+)", sh_out("llvm-readelf -n $f", f = getenv("pkg") + "/" + f))
    expect(f + " has a build-id", m != None)
    expect(f + " DWARF moved out", not has_section(f, ".debug_info"))
    expect(f + " keeps .symtab", has_section(f, ".symtab"))
    d = "%s/lib/debug/.build-id/%s/%s.debug" % (getenv("debug"), m[1][:2], m[1][2:])
    expect(f + " has its .debug with DWARF", exists(d) and ".debug_info" in sh_out("llvm-readelf -S $d"))

def done():
    mkdir(getenv("out"))
