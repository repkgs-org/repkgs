# `prebuilt = true`: upstream ELF binaries get our dynamic linker, the relocation stub and a
# RUNPATH written into them by formatelf, then pass through reloc-fixup like our own builds.
load("./core.star", "base", "is_elf", "note", "parent", "uniq")
load("./exports.star", "dep_dirs")

# Every dynamically linked ELF under bin/, lib/, libexec/ of `dir` (default $out) gets what our
# linker would have given it:
#   - a RUNPATH over libc and the dependencies' lib dirs, padded so reloc-fixup can rewrite it
#     in place afterwards (the slack sizes match pkgs/ji/jig/src/driver.cc)
#   - for executables also our ld.so as interpreter and the relocation stub as entry point
# The binary keeps a real /proc/self/exe this way, which bun and node need to re-exec.
#
# `dir` is for bindists whose install step runs the binaries from the unpacked tree before they
# reach $out (ghc's `make install` calls the just-installed ghc-pkg). That tree gets interpreter
# and RUNPATH but no stub, since the stub only works after reloc-fixup, which runs over $out.
# Idempotent: a second pass over the same files writes the same strings into the same place.
def implant(c, dir = None):
    dir = dir or c.out
    libc = parent(c.platform.interp)
    interp = libc + "/" + "./" * 12 + base(c.platform.interp)
    libdirs = [libc] + dep_dirs(c.deps, "libDirs")
    stub = ["--set-entry-stub", c.platform.relocStub] if dir == c.out else []

    def one(f):
        headers = sh_out("llvm-readelf --program-headers $f")

        # static executables and object files have nothing to resolve
        if "DYNAMIC " not in headers:
            return None

        # upstream's own entries ($ORIGIN/..) stay, an earlier pass's padding entry goes
        old = sh_out("formatelf --print-rpath $f").strip().split(":")
        dirs = uniq([d for d in libdirs + old if re_find("^[/$][^_]", d)])
        runpath = ":".join(dirs) + ":/" + "_" * (len(dirs) * 48 - 1)
        exe = stub + ["--set-interpreter", interp] if "INTERP " in headers else []
        chmod("u+w", f)
        sh("formatelf $exe --set-rpath $runpath $f")
        return f.removeprefix(dir + "/")

    files = [f for d in ("bin", "lib", "libexec") for f in glob("%s/%s/**/*" % (dir, d)) if exists(f) and stat(realpath(f)).kind == "file"]
    for f in sorted([f for f in par(one, [f for f in files if is_elf(f)]) if f]):
        note("implant", f)
