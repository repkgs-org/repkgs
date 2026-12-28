# builder/fetch/*.star: what the producers refuse, and the layout of the derivation that they write
load("fetch/assemble.star", assemble = "main")
load("fetch/cargo.star", "vendor_layout")
load("fetch/dyn-drv.star", "json_file", "parse_sri")

cd(mktemp("-d"))

def check(what, ok):
    if not ok:
        fail("FAIL:", what)

# a crate from git has no checksum in the lock. The error names it
bad = attempt(vendor_layout, '[[package]]\nname = "a"\nversion = "1"\nsource = "git+https://h/a#1"\n')
check("cargo: a git source is an error", not bad.ok and "a git+https://h/a#1" in bad.error)

# workspace members have no source, and a lock with nothing else needs no jig
own = vendor_layout('[[package]]\nname = "app"\nversion = "1"\n')
check("cargo: own crates are not fetched", own.layout == [] and own.drvs == [])

check("sri: the first of several", parse_sri("sha256-AAH/ sha1-xx") == dict(algo = "sha256", hex = "0001ff", sri = "sha256-AAH/"))

def test_layout():
    top = getenv("PWD")
    mkdir("in/c-1/bin")
    write("in/c-1/bin/run", "#!/bin/sh\n")
    write("in/c-1/a", "text\n")
    chmod("555", "in/c-1/bin/run")
    chmod("444", "in/c-1/a")
    sh("$seed/bin/bsdtar -cf ../c.crate c-1", cwd = "in", seed = getenv("seed"))
    sh("printf '\\377\\000end' >bytes")
    layout = [
        dict(unpack = top + "/c.crate", to = "v/c-1"),
        json_file("v/c-1/.sum", dict(files = {}, n = [1])),
        dict(link = top + "/bytes", to = "deep/er/link"),
        dict(copy = top + "/bytes", append = "\n// more", to = "copied"),
    ]
    write("attrs.json", to_json(dict(outputs = dict(out = top + "/result"), seed = getenv("seed"), layout = layout)))
    setenv(NIX_ATTRS_JSON_FILE = top + "/attrs.json")
    assemble()
    check("only these files", glob("result/**/*") == ["result/copied", "result/deep/er/link", "result/v/c-1/.sum", "result/v/c-1/a", "result/v/c-1/bin/run"])
    check("write", read("result/v/c-1/.sum") == '{\n  "files": {},\n  "n": [\n    1\n  ]\n}')
    check("copy keeps the bytes", read("result/copied") == read("bytes") + "\n// more")
    check("link", test("-L", "result/deep/er/link") and read("result/deep/er/link") == read("bytes"))
    check("an executable stays one", test("-x", "result/v/c-1/bin/run") and not test("-x", "result/v/c-1/a"))

    # nothing here is an entry of a layout
    write("attrs.json", to_json(dict(outputs = dict(out = top + "/result2"), seed = getenv("seed"), layout = [dict(to = "x")])))
    check("an entry of no kind is an error", not attempt(assemble).ok)

def main():
    test_layout()
    mkdir(getenv("out"))
