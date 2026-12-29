load("./fixtures.star", "dep_store", "output")

# The steps of builder/finish.star on an installed prefix of the size of a mid-sized package.
load("../builder/core.star", "fix_shebangs")
load("../builder/debug.star", "split_debug")
load("../builder/exports.star", "exports_of", "write_exports")
load("../builder/finish.star", "inventory", "layout_check", "prune")

# a new copy for each round: the steps change the tree
def _on_copy(out, body):
    to = out + ".run"
    rm("-rf", to)
    cp("-r", "-p", out, to)
    body(to)

def benches(tmp, seed):
    out = output("%s/store/%s-pkg" % (tmp, "p" * 32), seed)
    deps = [struct(root = r) for r in dep_store(tmp + "/depstore")]
    n = len([e for e in walk(out) if e.kind == "file"])
    platform = struct(binfmt = "elf", ext = struct(shared = ".so"))

    def split(o):
        mkdir(o + "-debug")
        split_debug(o, o + "-debug", 8, [e for e in inventory(o) if e.kind == "file"])

    def on_copy(name, note, body):
        return struct(name = name, note = note, run = lambda: _on_copy(out, body))

    return [
        on_copy("finish/copy-only", "the per-round cp the other finish benches include", lambda o: None),
        on_copy("finish/prune", "%d files: .la, docs, pch, man .gz" % n, lambda o: prune(o, inventory(o))),
        on_copy("finish/layout-check", "%d files, 60 symlinks" % n, lambda o: layout_check(o)),
        on_copy("finish/fix-shebangs-undo", "%d files" % n, lambda o: fix_shebangs(o, 8, undo = True)),
        on_copy("finish/split-debug", "120 ELF with DWARF, 8 jobs", split),
        struct(name = "finish/exports-of", note = "include, lib, pkgconfig scan", run = lambda: exports_of(out)),
        struct(name = "finish/write-exports", note = "6 .pc + 1 cmake config resolved against 60 deps", run = lambda: write_exports(out, {"name": "pkg"}, platform, deps)),
    ]
