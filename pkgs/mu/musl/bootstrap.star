# musl with rig + clang directly (its configure/Makefile need sh and make, which do not exist yet).
# Mirrors musl's Makefile: generated headers, arch overrides, per-file flag classes.
# With $headersOnly it stops after the headers (compiler-rt needs them before libc.so can link).
load("../../../bootstrap/lib.star", "archive", "base", "cc_facts", "compile", "copy_tree", "cores", "item", "note", "parent", "stem", "target", "unpack")

_GUARD = """#if defined(__NEED_%s) && !defined(__DEFINED_%s)
%s
#define __DEFINED_%s
#endif
"""

# Port of tools/mkalltypes.sed.
def _mkalltypes(*files):
    def line(l):
        for pattern, kind in [
            ("^TYPEDEF (.*) ([^ ]*);$", "typedef"),
            ("^STRUCT * ([^ ]*) (.*);$", "struct"),
            ("^UNION * ([^ ]*) (.*);$", "union"),
        ]:
            m = re_find(pattern, l)
            if m and kind == "typedef":
                return _GUARD % (m[2], m[2], "typedef %s %s;" % (m[1], m[2]), m[2])
            if m:
                name = "%s_%s" % (kind, m[1])
                return _GUARD % (name, name, "%s %s %s;" % (kind, m[1], m[2]), name)
        return l

    return "\n".join([line(l) for l in "".join([read(f) for f in files]).splitlines()]) + "\n"

def _headers(src, inc, arch):
    copy_tree(src + "/include", inc, "**/*.h")
    copy_tree(src + "/arch/generic/bits", inc + "/bits", "*.h")
    copy_tree("%s/arch/%s/bits" % (src, arch), inc + "/bits", "*.h")
    write(inc + "/bits/alltypes.h", _mkalltypes("%s/arch/%s/bits/alltypes.h.in" % (src, arch), src + "/include/alltypes.h.in"))
    sc = read("%s/arch/%s/bits/syscall.h.in" % (src, arch))
    sys = [l.replace("__NR_", "SYS_", 1) for l in sc.splitlines() if "__NR_" in l]
    write(inc + "/bits/syscall.h", sc + "\n".join(sys) + "\n")

# Source set as the Makefile computes it: <dir>/*.c, where <dir>/<cpu>/*.[csS] replaces the same stem.
def _sources(src, arch):
    dirs = glob(src + "/src/*", dirs = True) + [src + "/src/malloc/mallocng", src + "/crt", src + "/ldso"]
    generic = [f for d in dirs for f in glob(d + "/*.c")]
    specific = [f for d in dirs for ext in ["c", "s", "S"] for f in glob("%s/%s/*.%s" % (d, arch, ext))]
    overridden = set(["%s/%s" % (parent(parent(f)), stem(f)) for f in specific])
    return sorted([f for f in generic if f.removesuffix(".c") not in overridden] + specific)

# Per-file flag classes from the Makefile (OPTIMIZE_GLOBS, MEMOPS, NOSSP, CRT).
def _file_flags(rel):
    kind, subdir = rel.split("/")[:2]  # kind: src | crt | ldso
    name = stem(rel)
    flags = []
    if subdir in ("internal", "malloc", "string"):
        flags.append("-O3")
    if name in ("memcpy", "memmove", "memcmp", "memset"):
        flags.append("-fno-builtin")
    if kind == "crt":
        flags.append("-DCRT")
    if kind != "src" or name in ("__libc_start_main", "__init_tls", "__stack_chk_fail", "__set_thread_area", "memset", "memcpy"):
        flags.append("-fno-stack-protector")
    if name in ("Scrt1", "rcrt1"):
        flags.append("-fPIC")
    return flags

def main():
    out = getenv("out")
    arch = getenv("cpu")
    src = unpack("musl")
    obj = getenv("NIX_BUILD_TOP") + "/obj"
    inc = out + "/include"
    _headers(src, inc, arch)
    cc_facts(out, {"include-dirs": ["include"]})
    if getenv("headersOnly", None):
        return
    mkdir(obj + "/src/internal")
    write(obj + "/src/internal/version.h", '#define VERSION "%s"\n' % read(src + "/VERSION").strip())

    # what musl's configure picks for clang. -nostdinc: musl brings its own stdarg/stddef
    common = target() + (
        "-std=c99 -nostdinc -ffreestanding -fexcess-precision=standard -frounding-math -fno-strict-aliasing -Wa,--noexecstack " +
        "-D_XOPEN_SOURCE=700"
    ).split(" ") + ["-I" + d for d in [
        "%s/arch/%s" % (src, arch),
        src + "/arch/generic",
        obj + "/src/internal",
        src + "/src/include",
        src + "/src/internal",
        inc,
    ]] + (
        "-O2 -pipe -fomit-frame-pointer -fno-unwind-tables -fno-asynchronous-unwind-tables -ffunction-sections -fdata-sections -fPIC " +
        "-w -Qunused-arguments -Werror=implicit-function-declaration -Werror=implicit-int -Werror=pointer-sign -Werror=pointer-arith " +
        "-Werror=int-conversion -Werror=incompatible-pointer-types"
    ).split(" ")
    files = [f[len(src) + 1:] for f in _sources(src, arch)]
    libc = [f for f in files if f.startswith("src/")]
    note("musl", "%d libc sources, %d jobs" % (len(libc), cores()))
    mkdir(out + "/lib")

    # everything is -fPIC, so one object set serves libc.a and libc.so (musl's Makefile builds .o and .lo
    # separately only to allow a non-PIC static lib)
    def objects(files, to):
        return compile(common, [item(src + "/" + f, to(f), _file_flags(f)) for f in files])

    objs = objects(libc, lambda f: "%s/%s.o" % (obj, f))
    ldso = objects([f for f in files if f.startswith("ldso/")], lambda f: "%s/%s.o" % (obj, f))
    objects([f for f in files if f.startswith("crt/")], lambda f: "%s/lib/%s.o" % (out, stem(f)))

    archive(out + "/lib/libc.a", objs)
    for n in ["m", "rt", "pthread", "crypt", "util", "xnet", "resolv", "dl"]:
        sh("llvm-ar rcD $out/lib/lib$n.a")  # empty compat libs
    rsp = obj + "/libc.so.rsp"
    write(rsp, "\n".join(objs + ldso))
    link = ["-fuse-ld=lld", "-nostdlib", "-shared"] + ["-Wl," + f for f in [
        "-e,_dlstart",
        "--sort-section,alignment",
        "--sort-common",
        "--gc-sections",
        "--hash-style=both",
        "--no-undefined",
        "--exclude-libs=ALL",
        "--dynamic-list=%s/dynamic.list" % src,
    ]]
    builtins = "%s/lib/%s/libclang_rt.builtins.a" % (getenv("compilerRt"), getenv("clangTarget"))
    sh("clang $target $link -o $out/lib/libc.so @$rsp $builtins", target = target())
    sh("ln -s libc.so $out/lib/ld-musl-$arch.so.1")
    note("musl", "%d files in lib/" % len(glob(out + "/lib/*")))
