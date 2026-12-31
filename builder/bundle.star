# `<pkg>.bundle`: one of our outputs as a self-contained tree, the shape upstream binary tarballs
# have and `prebuilt = true` unpacks: libraries taken from other store paths copied under lib/,
# NEEDED and RUNPATH pointing there, the standard absolute PT_INTERP, launchers replaced by their
# programs. Nix supplies the closure (exportReferencesGraph) and refuses any reference left over
# (allowedReferences = []). For `repkgs bootstrap`, where upstream ships no binary for a cpu.
load("./core.star", "base", "is_elf", "normal", "parent", "uniq")

_LIBC = ["libc.so.6", "libm.so.6", "libdl.so.2", "libpthread.so.0", "librt.so.1", "libresolv.so.2", "libutil.so.1"]

def _elves(dir):
    return [e.path for e in walk(dir) if e.kind == "file" and is_elf(e.path)]

# struct(needed, runpath, interp)
def _dyn(f):
    d = sh_out("llvm-readelf -dW $f").splitlines()

    def pick(tag):
        found = [re_find("\\[(.*)\\]", l) for l in d if "(%s)" % tag in l]
        return [m[1] for m in found if m]

    # a library has no .interp: readelf warns about that on stderr and exits 0
    r = sh_result("llvm-readelf -p .interp $f")
    if r.code != 0:
        fail("llvm-readelf (%s): %s" % (f, r.err.strip()))
    lines = r.out.splitlines()
    interps = [m[1] for m in [re_find("^\\s*\\[\\s*\\w+\\]\\s*(.+)$", l) for l in lines] if m]
    return struct(needed = pick("NEEDED"), runpath = [p for r in pick("RUNPATH") for p in r.split(":")], interp = interps[0] if interps else "")

# lib/ as seen from `dir` under `root`: "", "/../lib", "/../../lib"
def _rel_lib(root, dir):
    down = [p for p in dir.removeprefix(root).split("/") if p != ""]
    return "" if down == ["lib"] else "/" + "/".join([".." for _ in down] + ["lib"])

def main():
    attrs = from_json(read(getenv("NIX_ATTRS_JSON_FILE")))

    # with structured attributes Nix sets no environment: PATH is only in the file
    setenv(PATH = attrs["PATH"])
    src = attrs["package"]
    out = attrs["outputs"]["out"]

    # the closure Nix computed, minus the package itself: where foreign libraries may come from
    closure_paths = [p["path"] for p in attrs["closure"] if p["path"] != src]
    cp("-r", src, out)
    chmod("-R", "u+w", out)
    sh("rm -rf -- $out/nix-support $out/lib/debug")

    # launchers: bin/x -> launch, bin/.x the program, bin/.x.launch the record
    for l in glob(out + "/bin/.*.launch"):
        name = re_sub("^\\.(.*)\\.launch$", "${1}", base(l))
        sh("rm -f -- $out/bin/$name $l")
        sh("mv $out/bin/.$name $out/bin/$name")

    lib = out + "/lib"
    mkdir(lib)

    # a foreign library by soname: the first closure member that has it
    def find(soname):
        found = [p for p in ["%s/lib/%s" % (r, soname) for r in closure_paths] if exists(p)]
        return found[0] if found else None

    # fixes one ELF file and gives the libraries that it had to copy
    def fix(f):
        if "DYNAMIC" not in sh_out("llvm-readelf -lW $f"):
            return []
        d = _dyn(f)
        reldir = _rel_lib(out, parent(f))

        # anything not resolved inside the tree already ($ORIGIN/x, a binary's $ORIGIN/../lib/x) and
        # not libc: copy it next to ours
        def inside(n):
            return n.startswith("$ORIGIN") and normal(n.replace("$ORIGIN", parent(f), 1)).startswith(out + "/")

        copied = []
        for n in [n for n in d.needed if not inside(n) and base(n) not in _LIBC and "ld-linux" not in n]:
            soname = base(n)
            found = find(soname)
            if found == None:
                if "/" in n:
                    fail("bundle: %s: %s not in the closure" % (f, n))
                continue
            to = lib + "/" + soname
            if not exists(to):
                cp("-L", found, to)
                chmod("u+w", to)
                copied.append(to)
            if "/" in n:
                sh("formatelf --replace-needed $n $new $f", new = "$ORIGIN%s/%s" % (reldir, soname))
        keep = [r for r in d.runpath if not re_find("[a-z0-9]{32}-", r)]
        sh("formatelf --set-rpath $rpath $f", rpath = ":".join(uniq(keep + ["$ORIGIN" + reldir])))

        # our executables name ld.so relative to themselves for the entry stub. With the standard
        # absolute path the kernel loads it and the stub only hands over
        if d.interp.startswith("../"):
            sh("formatelf --set-interpreter $interp $f", interp = "/lib/" + base(d.interp))
        return copied

    seen = closure(_elves(out), fix)
    libs = [f for f in glob(lib + "/*") if stat(f).kind == "file" and not base(f).startswith(".")]
    log("bundle: %d ELF files, %d in lib/" % (len(seen), len(libs)))
