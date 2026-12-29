# glibc via its own configure/make under the seed's dash + make, compiled by clang with this
# platform's compiler-rt. With $headersOnly it stops after install-headers (compiler-rt needs
# libc headers before libc can be linked against compiler-rt).
load("../../../bootstrap/lib.star", "cc_facts", "cores", "target", "tool", "unpack")

# per-cpu configure arguments: probes that cannot run when cross compiling, ABI choices, and
# checks for GCC-only flags clang does not need (upstream-ppc64le-clang.patch)
_CPU_FLAGS = {
    "x86_64": ["--enable-cet", "libc_cv_have_x86_lahf_sahf=yes", "libc_cv_have_x86_movbe=yes"],
    # power9: preconfigure reads the cpu from GCC's `.machine`. No fortify: libc lacks the ieee128
    # __vasprintf_chk clang's wrapper calls. mlong_double_128: the probe is a nested function
    "powerpc64le": ["--with-cpu=power9", "--enable-fortify-source=no", "libc_cv_no_gnu_attr_ok=yes", "libc_cv_mlong_double_128=yes"],
}

_BINUTILS = dict(
    LD = "ld.lld",
    AR = "llvm-ar",
    NM = "llvm-nm",
    OBJCOPY = "llvm-objcopy",
    OBJDUMP = "llvm-objdump",
    READELF = "llvm-readelf",
    STRIP = "llvm-strip",
)

# A constant prefix compiled in: the output's bytes must not depend on $out (lld orders merged
# strings by content hash, so a CA rebuild under another scratch path would differ).
# glibc-prefix-relative.patch finds the data directories from the loaded libc.so instead. This
# path never exists at run time. Not builder/prepare.star's /build/prefix: libc.a carries the
# literal into every static binary, where finish would take it for an unrelocated install path
_PREFIX = "/build/glibc"

def _patched_source():
    src = unpack("glibc")
    cd(src)
    for p in getenv("patches").split(" "):
        sh("patch -p1 -i $p")

    # GCC-only asm constraints (an int as "=f", a 128-bit float as "+frm"/"+dwa"): generic versions
    if getenv("cpu") == "loongarch64":
        found = sh_out("grep -rl '\"=f\" (\\(x_cond\\|fn_cond\\|cls\\))' sysdeps/loongarch").splitlines()
        rm(found)
    sh("rm -f sysdeps/loongarch/fpu/math-barriers.h sysdeps/powerpc/fpu/math-barriers.h")
    return src

# CXX=false: a working c++ would make the build compile a C++ test helper against our headers.
# The link flags sit in no-unused-arguments because configure probes with `-Werror -S`
def _configure(src, rt, shell):
    cc = "clang %s -resource-dir=%s --start-no-unused-arguments -rtlib=compiler-rt -unwindlib=none -fuse-ld=lld --end-no-unused-arguments" % (" ".join(target()), rt)
    write("configparms", "with-clang = yes\n")  # sysdeps Makefiles branch on it
    setenv(
        CONFIG_SHELL = shell,
        CC = cc,
        CXX = "false",
        BUILD_CC = "cc",
        LDFLAGS = "-L%s/lib/%s" % (rt, getenv("clangTarget")),
        **_BINUTILS
    )
    flags = [
        "--prefix=" + _PREFIX,
        "--sysconfdir=/etc",
        "--host=" + getenv("clangTarget"),
        "--build=x86_64-build-linux-gnu",
        "--with-headers=%s/include" % getenv("linuxHeaders"),
        "--enable-kernel=5.10",
        "--disable-werror",
        "--disable-nscd",
        "--enable-bind-now",
        "--enable-fortify-source",
        "--enable-stack-protector=strong",
        "libc_cv_slibdir=%s/lib" % _PREFIX,
        "libc_cv_rtlddir=%s/lib" % _PREFIX,
    ]
    sh("sh $src/configure $flags $cpu_flags", cpu_flags = _CPU_FLAGS.get(getenv("cpu"), []))

# `make install` went to DESTDIR/PREFIX: that tree becomes $out. The shell scripts (ldd, sotruss,
# xtrace, tzselect) and the libc.so/libm.so linker scripts name PREFIX: relative to the script,
# and bare library names the linker looks up next to the script
def _install_tree(dest, out):
    mkdir(out)
    sh("mv $tree/* $out", tree = dest + _PREFIX)
    for n in ["ldd", "sotruss", "xtrace", "tzselect"]:
        f = "%s/bin/%s" % (out, n)
        if exists(f):
            write(f, read(f).replace(_PREFIX, "${0%/*}/.."))
    for n in ["libc.so", "libc.a", "libm.so", "libm.a"]:
        f = "%s/lib/%s" % (out, n)
        if exists(f) and read(f, 16) == "/* GNU ld script":
            write(f, read(f).replace(_PREFIX + "/lib/", ""))

# C.UTF-8 so LC_ALL=C.UTF-8 works without a locales package (~360 K), compiled by the fresh localedef
def _c_utf8_locale(src, out):
    mkdir(out + "/lib/locale")
    sh(
        "I18NPATH=$src/localedata $out/lib/$interp --library-path $out/lib $out/bin/localedef --no-archive -i C -f UTF-8 $out/lib/locale/C.utf8",
        interp = getenv("interp"),
    )

def main():
    out = getenv("out")
    top = getenv("NIX_BUILD_TOP")
    src = _patched_source()

    # the headers-only pass runs before compiler-rt exists: the compiler's resource dir has the headers
    rt = getenv("compilerRt", None) or sh_out("clang --print-resource-dir")
    shell = tool("sh")
    mkdir(top + "/build")
    cd(top + "/build")
    scoped(_configure, src, rt, shell)

    # sysincludes: configure derives it from a GCC layout. gnulib-extralibdir: Makeconfig otherwise
    # runs `$(CC) -print-file-name=libgcc_s.so.1` ~600 times for an empty answer. zonedir: the time
    # zone database is the machine's and updated apart from libc (glibc-tzdir-etc-zoneinfo.patch)
    make = [
        "-j",
        str(cores()),
        "SHELL=" + shell,
        "sysincludes=-nostdinc -isystem %s/include -isystem %s/include" % (rt, getenv("linuxHeaders")),
        "gnulib-extralibdir=",
        "zonedir=/usr/share/zoneinfo",
    ]
    dest = top + "/dest"
    if getenv("headersOnly", None):
        sh("make $make install-headers DESTDIR=$dest")
        _install_tree(dest, out)
        touch(out + "/include/gnu/stubs.h")
    else:
        sh("make $make")

        # parallel install races on the .dt -> .d depfile moves
        sh("make $make install -j1 DESTDIR=$dest")
        _install_tree(dest, out)
        if getenv("locale") == "true":
            _c_utf8_locale(src, out)
    cc_facts(out, {"include-dirs": ["include"]})
