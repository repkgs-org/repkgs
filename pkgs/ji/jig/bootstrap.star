# jig (src/*.cc + BLAKE3), built once for the build machine against the musl sysroot, static-pie.
# Installed here conf-less as bin/clang and bin/clang++: the compile cache in front of the seed
# clang for the rest of the bootstrap. cc.star copies the same binary next to a per-platform conf.
# The unit tests run first. A failing assert fails the derivation.
load("../../../bootstrap/lib.star", "base", "ccflags", "compile", "item", "note", "stem")

# BLAKE3: portable C plus the hand-written SIMD for this cpu (x86-64: .S files, aarch64: NEON intrinsics)
def _simd(b3):
    cpu = getenv("cpu")
    if cpu == "x86_64":
        return ["%s/blake3_%s_x86-64_unix.S" % (b3, n) for n in ["avx2", "avx512", "sse2", "sse41"]], []
    if cpu == "aarch64":
        return [b3 + "/blake3_neon.c"], ["-DBLAKE3_USE_NEON=1"]
    return [], ["-DBLAKE3_NO_SSE2", "-DBLAKE3_NO_SSE41", "-DBLAKE3_NO_AVX2", "-DBLAKE3_NO_AVX512", "-DBLAKE3_USE_NEON=0"]

def main():
    out = getenv("out")
    b3 = getenv("blake3") + "/c"
    zstd = getenv("zstd") + "/lib"
    jsn = getenv("NIX_BUILD_TOP") + "/json"
    mkdir(jsn)
    mkdir(out + "/bin")
    cp(getenv("json_hpp"), jsn + "/json.hpp")
    cd(getenv("NIX_BUILD_TOP"))

    srcs, defs = _simd(b3)
    srcs = ["%s/%s" % (b3, n) for n in ["blake3.c", "blake3_dispatch.c", "blake3_portable.c"]] + srcs
    b3objs = compile(ccflags() + ["-O3", "-fPIC", "-I" + b3] + defs, [item(f, "obj/%s.o" % base(f)) for f in srcs])

    # libzstd from source: single-threaded, no legacy formats, no asm (huf_decompress_amd64.S wants
    # CET notes we do not emit), no dictBuilder/deprecated
    srcs = [f for d in ["common", "compress", "decompress"] for f in glob("%s/%s/*.c" % (zstd, d))]
    zobjs = compile(
        ccflags() + ["-O2", "-fPIC", "-DZSTD_DISABLE_ASM", "-DZSTD_LEGACY_SUPPORT=0", "-DXXH_NAMESPACE=ZSTD_"],
        [item(f, "obj/zstd/%s.o" % base(f)) for f in srcs],
    )

    cxxflags = ccflags(unwindlib = None) + [
        "-x",
        "c++",
        "-std=c++26",
        "-stdlib=libc++",
        "-O2",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-Wno-unused-command-line-argument",
        # every [] / front() / subspan / optional deref is bounds-checked and traps (no exceptions needed)
        "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE",
        "-fno-exceptions",
        # every integer overflow / truncation / bad shift / OOB array index in our code traps too
        # (BLAKE3 objects are compiled separately without: hashing wraps by design)
        "-fsanitize=signed-integer-overflow,unsigned-integer-overflow,shift,integer-divide-by-zero,implicit-integer-truncation,implicit-integer-sign-change,bounds,pointer-overflow",
        "-fsanitize-trap=all",
        "-fno-sanitize-recover=all",
        '-DJIG_STORE_DIR="%s"' % getenv("storeDir"),
        "-isystem",
        b3,
        "-isystem",
        jsn,
        "-isystem",
        zstd,
        "-I" + getenv("jig"),
    ]
    objs = compile(cxxflags, [item(f, "obj/%s.o" % stem(f)) for f in glob(getenv("jig") + "/*.cc")])
    common = [o for o in objs if base(o) not in ("main.o", "jig_test.o")] + b3objs + zobjs
    link = ccflags(unwindlib = "-unwindlib=libunwind") + ["-stdlib=libc++", "-static-pie"]
    clang = getenv("llvm") + "/bin/clang++"
    sh("$clang $link -o jig_test obj/jig_test.o $common")
    sh("./jig_test")
    sh("$clang $link -o $out/bin/jig obj/main.o $common")
    sh("llvm-strip $out/bin/jig")

    # symlinks keep /proc/self/exe = jig (no etc/ conf here -> JIG_CC mode) "++" in the name selects C++
    sh("ln -s jig $out/bin/clang")
    sh("ln -s jig $out/bin/clang++")
    note("jig", "%d entries in bin/" % len(glob(out + "/bin/*")))
