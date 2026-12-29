# mingw-w64 headers, crt and winpthreads via their configure/make, as llvm-mingw builds them.
# With $headersOnly it stops after the headers (compiler-rt needs them first).
load("../../../bootstrap/lib.star", "cc_facts", "cores", "note", "target", "target_profile", "tool", "unpack")

_BINUTILS = dict(
    AR = "llvm-ar",
    RANLIB = "llvm-ranlib",
    DLLTOOL = "llvm-dlltool",
    NM = "llvm-nm",
    OBJCOPY = "llvm-objcopy",
    STRIP = "llvm-strip",
    RC = "llvm-windres",
    WINDRES = "llvm-windres",
)

def _configure_make(src, sub, flags, **vars):
    def run():
        build = "%s/build-%s" % (getenv("NIX_BUILD_TOP"), sub.replace("/", "-"))
        shell = tool("sh")
        mkdir(build)
        cd(build)
        setenv(CONFIG_SHELL = shell, **(_BINUTILS | vars))
        common = ["--prefix=" + getenv("out"), "--host=" + getenv("clangTarget"), "--build=x86_64-build-linux-gnu", "--disable-dependency-tracking"]
        sh("sh $src/$sub/configure $common $flags")
        sh("make -j $n SHELL=$shell", n = cores())
        sh("make install SHELL=$shell")

    scoped(run)

def main():
    out = getenv("out")
    src = unpack("mingw-w64")
    _configure_make(src, "mingw-w64-headers", ["--enable-idl", "--with-default-msvcrt=ucrt", "--with-default-win32-winnt=0x0A00"])
    cc_facts(out, {"include-dirs": ["include"]})
    if getenv("headersOnly", None):
        return

    cc = "clang %s -resource-dir=%s -isystem %s/include --start-no-unused-arguments -rtlib=compiler-rt -unwindlib=none -fuse-ld=lld -L%s/lib --end-no-unused-arguments" % (" ".join(target()), getenv("compilerRt"), out, out)
    inc = "-I%s/include" % out
    libdir = ["--disable-lib32", "--disable-lib64", "--enable-libarm64"] if getenv("cpu") == "aarch64" else ["--disable-lib32", "--enable-lib64"]
    _configure_make(src, "mingw-w64-crt", libdir + ["--with-default-msvcrt=ucrt", "--enable-cfguard"], CC = cc, CCAS = cc, CPPFLAGS = inc)

    # clang adds -lssp -lssp_nonshared for -fstack-protector, mingw-w64 has that in libmingwex
    for l in ["ssp", "ssp_nonshared"]:
        sh("llvm-ar rcs $out/lib/lib$l.a")

    # Rust's std imports combase.dll by name (raw-dylib), mingw-w64 ships its .def for arm32 only
    sh("llvm-dlltool -m $m -d $src/mingw-w64-crt/libarm32/combase.def -l $out/lib/libcombase.a", m = target_profile().dlltoolMachine)
    _configure_make(
        src,
        "mingw-w64-libraries/winpthreads",
        ["--enable-static", "--enable-shared"],
        CC = cc,
        CPPFLAGS = inc,
        RCFLAGS = inc,
        LDFLAGS = "-L%s/lib" % out,
    )
    note("mingw-w64", "%d files in lib/" % len(glob(out + "/lib/*")))
