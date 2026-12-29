# The set's compiler: clang, lld and the object tools for all targets against libLLVM.so and
# stage1's glibc and libc++ (bootstrap/default.nix). Shared so plugins can link against it.
load("../../../bootstrap/lib.star", "archive", "base", "compile", "cores", "item", "note", "tool", "unpack")

_TOOLS = (
    "llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip llvm-objdump llvm-readelf llvm-readobj llvm-size " +
    "llvm-strings llvm-symbolizer llvm-cxxfilt llvm-cov llvm-profdata llvm-rc llvm-mt llvm-ml llvm-lib llvm-dlltool llvm-windres " +
    "llvm-install-name-tool llvm-lipo llvm-otool dsymutil"
).split(" ")

_FLAGS = (
    "-DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=cc -DCMAKE_CXX_COMPILER=c++ -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON " +
    "-DLLVM_LINK_LLVM_DYLIB=ON -DLLVM_BUILD_LLVM_DYLIB=ON -DCLANG_LINK_CLANG_DYLIB=ON " +
    "-DLLVM_ENABLE_ZLIB=FORCE_ON -DZLIB_USE_STATIC_LIBS=ON -DLLVM_ENABLE_ZSTD=FORCE_ON -DLLVM_USE_STATIC_ZSTD=ON " +
    "-DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF " +
    "-DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF " +
    "-DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF " +
    "-DCLANG_TOOL_CLANG_REPL_BUILD=OFF -DCLANG_ENABLE_HLSL=OFF " +
    "-DCLANG_DEFAULT_LINKER=lld -DCLANG_DEFAULT_RTLIB=compiler-rt -DCLANG_DEFAULT_UNWINDLIB=libunwind " +
    "-DCLANG_DEFAULT_CXX_STDLIB=libc++ -DCLANG_DEFAULT_OBJCOPY=llvm-objcopy -DLLVM_INSTALL_TOOLCHAIN_ONLY=ON"
).split(" ")

# compressed debug sections, both kinds (rustc asks lld for zlib): static, into one prefix cmake finds
def _complibs():
    lib = getenv("NIX_BUILD_TOP") + "/complibs"
    for d in ["include", "lib", "obj"]:
        mkdir("%s/%s" % (lib, d))

    def static(name, flags, srcs, headers):
        archive("%s/lib/%s" % (lib, name), compile(["-O2", "-fPIC"] + flags, [item(f, "%s/obj/%s.o" % (lib, base(f))) for f in srcs], cc = "cc"))
        for h in headers:
            cp(h, lib + "/include/")

    zstd = getenv("zstd") + "/lib"
    zlib = getenv("zlib")
    static(
        "libzstd.a",
        ["-DZSTD_DISABLE_ASM", "-DZSTD_LEGACY_SUPPORT=0", "-DZSTD_MULTITHREAD"],
        [f for d in ["common", "compress", "decompress"] for f in glob("%s/%s/*.c" % (zstd, d))],
        ["%s/%s" % (zstd, h) for h in ["zstd.h", "zdict.h", "zstd_errors.h"]],
    )
    static("libz.a", ["-DHAVE_UNISTD_H", "-D_LARGEFILE64_SOURCE=1"], glob(zlib + "/*.c"), [zlib + "/zlib.h", zlib + "/zconf.h"])
    return lib

# offload/sycl wrappers, refactoring tools, python scripts, the C API libraries: not in the toolchain
def _unwanted(out):
    bins = glob(out + "/bin/clang-*") + glob(out + "/bin/*-arch") + ["%s/bin/%s" % (out, n) for n in ["diagtool", "git-clang-format", "hmaptool"]]
    libs = [f for n in ["clang", "LTO", "Remarks"] for f in glob("%s/lib/lib%s.so*" % (out, n))]
    return [f for f in bins if not re_find("^clang-[0-9]", base(f))] + libs + [out + d for d in ["/share", "/include/llvm-c", "/include/clang-c"]]

def main():
    out = getenv("out")
    src = unpack("llvm-project", "llvm", "clang", "lld", "libc", "cmake", "third-party", "libunwind/include", "runtimes/cmake")
    cd(src)
    for p in getenv("patches").split(" "):
        sh("patch -p1 -i $p")
    build = getenv("NIX_BUILD_TOP") + "/build"
    triple = getenv("clangTarget")
    flags = _FLAGS + ["-D%s=%s" % kv for kv in {
        "CMAKE_MAKE_PROGRAM": tool("make"),
        "CMAKE_INSTALL_PREFIX": out,
        "CMAKE_AR": tool("llvm-ar"),
        "CMAKE_RANLIB": tool("llvm-ranlib"),
        "CMAKE_PREFIX_PATH": _complibs(),
        "Python3_EXECUTABLE": tool("python3"),
        "CMAKE_INSTALL_RPATH": "$ORIGIN/../lib",
        "LLVM_ENABLE_PROJECTS": "clang;lld",
        "LLVM_TARGETS_TO_BUILD": getenv("targets"),
        "LLVM_HOST_TRIPLE": triple,
        "LLVM_DEFAULT_TARGET_TRIPLE": triple,
        "LLVM_PARALLEL_LINK_JOBS": min(4, cores()),
        "LLVM_TOOLCHAIN_TOOLS": ";".join(_TOOLS),
    }.items()]
    sh('cmake -S llvm -B $build -G "Unix Makefiles" $flags')
    sh("make -C $build -j $n SHELL=$sh", n = cores(), sh = tool("sh"))
    sh("make -C $build install SHELL=$sh", sh = tool("sh"))

    rm("-rf", _unwanted(out))
    binaries = [f for f in glob(out + "/bin/*") + glob(out + "/lib/*.so*") if stat(f).kind == "file"]
    sh("llvm-strip --strip-all $binaries")
    for n in ["ar", "ranlib", "nm", "objcopy", "objdump", "strip", "readelf", "size", "strings", "c++filt", "addr2line"]:
        sh("ln -s -f -n llvm-$n $out/bin/$n")

    # everything bin/ links, next to it for $ORIGIN/../lib
    libs = [f for n in ["c++", "c++abi", "unwind"] for f in glob("%s/lib/lib%s.so.?" % (getenv("sysroot"), n))]
    for l in libs:
        if re_find("\\.so\\.[0-9]$", l):
            # the name of the file behind the link
            cp(realpath(l), out + "/lib/")
    note("toolchain", sh_out("$out/bin/clang --version").splitlines()[0])
