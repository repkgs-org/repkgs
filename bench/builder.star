load("./fixtures.star", "dep_store", "jig_log", "prefix", "source_tree")

# The paths of the builder, one per package, that touch each file of a source tree or of an output.
load("../builder/core.star", "fix_shebangs", "is_elf")
load("../builder/exports.star", "dep_closure", "exports_of")

# the tally that the summary of the jig log does, on the format of the fixture
def _cache_summary(log_file):
    kinds = [l.split(" ")[0] for l in read(log_file).splitlines() if not l.startswith("gocacheprog")]

    # runs of equal kinds, as `uniq -c` counts them in nushell: each kind once
    counts = {}
    for k in kinds:
        counts[k] = counts.get(k, 0) + 1
    return len(counts)

def benches(tmp, seed):
    src = source_tree(tmp + "/source")
    deps = dep_store(tmp + "/store")
    out = prefix("%s/store/%s-out" % (tmp, "o" * 32), seed + "/bin/bsdtar")
    log_file = jig_log(tmp + "/jig.log")

    def shebangs():
        cp("-r", "-p", src, src + ".run")
        fix_shebangs(src + ".run", 8)
        rm("-rf", src + ".run")

    def elf_scan():
        files = [f for d in ("bin", "lib", "libexec") for f in glob("%s/%s/**/*" % (out, d))]
        return len([f for f in files if is_elf(f)])

    return [
        struct(name = "prepare/fix-shebangs", note = "3000 files, 120 env scripts", run = shebangs),
        struct(name = "prepare/dep-closure", note = "8 roots, 60 store paths via propagate", run = lambda: len(dep_closure(deps[:8]))),
        struct(name = "core/exports-of", note = "one dependency, defaults from the tree", run = lambda: exports_of(deps[-1])),
        struct(name = "finish/elf-scan", note = "380 files under bin+lib, is-elf each", run = elf_scan),
        struct(name = "finish/cache-summary", note = "20k-line jig.log tallied by kind", run = lambda: _cache_summary(log_file)),
    ]
