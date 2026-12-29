# The C++ runtime without cmake: libunwind, libc++abi, libc++ (static + shared) and
# libc++experimental (static). Sources are each project's src/ minus the files cmake would leave
# out for a Linux/ELF/pthread/compiler-rt configuration (`skip`) Flags and __config_site are what
# that cmake configure produces.
load("../../../bootstrap/lib.star", "archive", "ccflags", "compile", "copy_tree", "item", "note", "target_profile", "unpack")

def _lib(name, dir, globs, flags, posix_flags, std = "c++26", skip = [], extra = [], globs_windows = [], skip_windows = [], so = None, carries = [], dll = False):
    return struct(
        name = name,
        dir = dir,
        globs = globs,
        flags = flags.split(" "),
        posix_flags = posix_flags.split(" "),
        std = std,
        skip = skip,
        extra = extra,
        globs_windows = globs_windows,
        skip_windows = skip_windows,
        so = so,
        carries = carries,
        dll = dll,
    )

# glibc dlopens libunwind.so.1 and dlsyms __gcc_personality_v0 too (glibc-unwind-origin.patch).
# posix_flags name the libraries a posix link pulls in; windows compiles support/win32 instead and
# leaves the tzdb sources out. `carries`: the layers below that the static archive has too. `dll`:
# built shared on PE too (libc++abi is folded into libc++ there)
_LIBS = [
    _lib(
        "unwind",
        "libunwind/src",
        ["*.cpp", "*.c", "*.S"],
        "-D_LIBUNWIND_IS_NATIVE_ONLY -fno-exceptions -fno-rtti -fstrict-aliasing",
        "-D_LIBUNWIND_LINK_DL_LIB -D_LIBUNWIND_LINK_PTHREAD_LIB",
        std = "c++17",
        skip = ["Unwind_AIXExtras.cpp"],
        extra = ["compiler-rt/lib/builtins/gcc_personality_v0.c"],
        so = ["-lc"],
        dll = True,
    ),
    # cmake would also pass -DHAVE___CXA_THREAD_ATEXIT_IMPL (its probe is fooled by COMPILER_WORKS=ON);
    # musl lacks that symbol and libc++abi's own fallback is fine on glibc too
    # cxa_noexception.cpp is the -fno-exceptions alternative to cxa_exception/cxa_personality
    _lib(
        "c++abi",
        "libcxxabi/src",
        ["*.cpp"],
        "-D_LIBCPP_BUILDING_LIBRARY -D_LIBCXXABI_BUILDING_LIBRARY -DLIBCXX_BUILDING_LIBCXXABI -fstrict-aliasing -fsized-deallocation -Ilibcxx/src",
        "-D_LIBCXXABI_LINK_PTHREAD_LIB",
        skip = ["cxa_noexception.cpp"],
        so = ["-lunwind", "-lc"],
        carries = ["unwind"],
    ),
    # new.cpp lives in libc++abi (stdlib_new_delete.cpp) when built against it. int128 builtins come
    # from compiler-rt. libdispatch is the Apple PSTL backend. support/ibm is another OS
    _lib(
        "c++",
        "libcxx/src",
        ["*.cpp", "filesystem/*.cpp", "ryu/*.cpp", "pstl/*.cpp"],
        "-D_LIBCPP_BUILDING_LIBRARY -D_LIBCPP_LINK_RT_LIB -D_LIBCPP_REMOVE_TRANSITIVE_INCLUDES -DLIBCXX_BUILDING_LIBCXXABI -DLIBC_NAMESPACE=__llvm_libc_common_utils -fvisibility=hidden -faligned-allocation -fsized-deallocation -Ilibcxx/src -Ilibc",
        "-D_LIBCPP_LINK_PTHREAD_LIB",
        skip = ["new.cpp", "filesystem/int128_builtins.cpp", "pstl/libdispatch.cpp"],
        globs_windows = ["support/win32/*.cpp"],
        so = ["-lc++abi", "-lunwind", "-lc"],
        carries = ["unwind", "c++abi"],
        dll = True,
    ),
    _lib(
        "c++experimental",
        "libcxx/src/experimental",
        ["*.cpp"],
        "-D_LIBCPP_BUILDING_LIBRARY -D_LIBCPP_LINK_RT_LIB -D_LIBCPP_REMOVE_TRANSITIVE_INCLUDES -DLIBCXX_BUILDING_LIBCXXABI -D_LIBCPP_ENABLE_EXPERIMENTAL -fvisibility=hidden -faligned-allocation -fsized-deallocation",
        "-D_LIBCPP_LINK_PTHREAD_LIB",
        skip_windows = ["chrono_exception.cpp", "time_zone.cpp", "tzdb.cpp", "tzdb_list.cpp"],
    ),
]

# libcxx/include/__config_site.in as cmake fills it for: stable ABI v1 namespace __1, pthreads,
# filesystem + localization + unicode + wide chars + tzdb on, std::thread PSTL backend,
# hardening "fast" (4) with the hardening-dependent assertion semantic (2), as libcxx/CMakeLists.txt
# encodes LIBCXX_HARDENING_MODE / LIBCXX_ASSERTION_SEMANTIC
_CONFIG_SITE = """#ifndef _LIBCPP___CONFIG_SITE
#define _LIBCPP___CONFIG_SITE
#define _LIBCPP_ABI_VERSION 1
#define _LIBCPP_ABI_NAMESPACE __1
#define _LIBCPP_ABI_FORCE_ITANIUM 0
#define _LIBCPP_ABI_FORCE_MICROSOFT 0
#define _LIBCPP_HAS_THREADS 1
#define _LIBCPP_HAS_MONOTONIC_CLOCK 1
#define _LIBCPP_HAS_MUSL_LIBC %d
#define _LIBCPP_HAS_THREAD_API_PTHREAD 0
#define _LIBCPP_HAS_THREAD_API_EXTERNAL 0
#define _LIBCPP_HAS_THREAD_API_WIN32 0
#define _LIBCPP_HAS_THREAD_API_C11 0
#define _LIBCPP_HAS_VENDOR_AVAILABILITY_ANNOTATIONS 0
#define _LIBCPP_HAS_FILESYSTEM 1
#define _LIBCPP_HAS_RANDOM_DEVICE 1
#define _LIBCPP_HAS_LOCALIZATION 1
#define _LIBCPP_HAS_UNICODE 1
#define _LIBCPP_HAS_WIDE_CHARACTERS 1
#define _LIBCPP_HAS_TIME_ZONE_DATABASE %d
#define _LIBCPP_INSTRUMENTED_WITH_ASAN 0
#define _LIBCPP_PSTL_BACKEND_STD_THREAD
#define _LIBCPP_HARDENING_MODE_DEFAULT 4
#define _LIBCPP_ASSERTION_SEMANTIC_DEFAULT 2
#define _LIBCPP_LIBC_PICOLIBC 0
#define _LIBCPP_LIBC_NEWLIB 0
#define _LIBCPP_LIBC_LLVM_LIBC 0
#endif
"""

# include/ as `ninja install` would lay it out: c++/v1 (+ the two generated headers), cxxabi.h, unwind.h & co.
def _install_headers(src, inc):
    v1 = inc + "/c++/v1"
    mkdir(v1)
    cp("-r", src + "/libcxx/include/.", v1)
    sh("rm -f $v1/CMakeLists.txt $v1/__config_site.in $v1/module.modulemap.in")
    write(v1 + "/__config_site", _CONFIG_SITE % (1 if getenv("libc") == "musl" else 0, 0 if getenv("os") == "windows" else 1))
    sh("cp $src/libcxx/vendor/llvm/default_assertion_handler.in $v1/__assertion_handler")
    sh("cp $src/libcxxabi/include/cxxabi.h $src/libcxxabi/include/__cxxabi_config.h $inc")
    copy_tree(src + "/libunwind/include", inc, "**/*.h")

# compile items for one of _LIBS, per-file -std by extension
def _lib_items(l, obj, posix):
    skip = l.skip + ([] if posix else l.skip_windows)

    # sorted over all patterns: the order of the members of the archive
    files = sorted([f for g in l.globs for f in glob("%s/%s" % (l.dir, g))])
    if not posix:
        files += [f for g in l.globs_windows for f in glob("%s/%s" % (l.dir, g))]
    files = [f for f in files if f.removeprefix(l.dir + "/") not in skip] + l.extra
    std = lambda f: ["-std=" + l.std] if f.endswith(".cpp") else ["-std=c11"] if f.endswith(".c") else []
    return [item(f, "%s/%s/%s.o" % (obj, l.name, f), std(f)) for f in files]

# ELF link-time names next to the real libraries
def _elf_link_names(lib):
    # libc++.so.1 carries c++abi and unwind, so no INPUT() script as upstream installs: zig's linker
    # resolves script members in its own -L list only
    for l in ["unwind", "c++abi", "c++"]:
        sh("ln -s lib$l.so.1 $lib/lib$l.so")

    # rustc's and go's prebuilt std hard-code -lgcc_s for the unwinder. libunwind has the same _Unwind_* ABI
    write(lib + "/libgcc_s.so", "INPUT(-lunwind)\n")
    sh("ln -s libunwind.a $lib/libgcc_s.a")

    # GCC-world build files add -latomic for __atomic_* libcalls. compiler-rt's builtins (always
    # linked) provide them, so the name only has to resolve
    write(lib + "/libatomic.so", "/* compiler-rt builtins */\n")

def main():
    out = getenv("out")
    lib = out + "/lib"
    p = target_profile()

    # libc++ 21 includes llvm-libc's internal headers (libc/shared, from_chars) The rest of the monorepo stays packed
    src = unpack("llvm", "libcxx", "libcxxabi", "libunwind", "compiler-rt/lib/builtins", "libc/shared", "libc/src/__support", "libc/include", "libc/hdr", "runtimes", "cmake")
    obj = getenv("NIX_BUILD_TOP") + "/obj"
    _install_headers(src, out + "/include")
    mkdir(lib)
    cd(src)

    common = ccflags() + p.pic + (
        "-O2 -nostdinc++ -fvisibility-inlines-hidden -ffunction-sections -fdata-sections -funwind-tables -DNDEBUG " +
        "-D_LIBCPP_HAS_NO_PRAGMA_SYSTEM_HEADER -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS"
    ).split(" ") + ["-I%s/include/c++/v1" % out, "-Ilibcxxabi/include", "-Ilibunwind/include", "-w"]
    link = ccflags() + ["-nostdlib++", "-shared", "-L" + lib] + (["-Wl,-z,defs"] if p.posix else [])
    coff = getenv("binfmt") == "coff"

    # PE: the static archive must not dllexport (it would re-export libc++ from whatever links it),
    # the DLL's objects must. So two object sets there, one elsewhere
    static_only = ["-D_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS", "-D_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS", "-D_LIBUNWIND_HIDE_SYMBOLS"] if coff else []

    # objects per library built so far: each static archive carries the layers below it (upstream's
    # LIBCXX{,ABI}_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY), so `-static -lc++` needs no -lc++abi -lunwind
    static, shared = {}, {}
    for l in _LIBS:
        items = _lib_items(l, obj, p.posix)
        note("lib" + l.name, "%d files" % len(items))
        flags = common + l.flags + (l.posix_flags if p.posix else [])
        static[l.name] = compile(flags + static_only, items)
        if coff:
            shared[l.name] = compile(flags, [item(i.src, i.obj + ".dll.o", i.flags) for i in items])
        objs = static[l.name] + [o for b in l.carries for o in static[b]]
        archive("%s/lib%s.a" % (lib, l.name), objs)
        if l.so and p.shared:
            so = "lib%s.so.1" % l.name
            sh("clang $link -Wl,-soname,$so -o $lib/$so.0 $objs $libs", libs = l.so)
            sh("ln -s $so.0 $lib/$so")
        elif coff and l.dll:
            # as llvm-mingw: libunwind.dll, and libc++.dll with libc++abi inside. -l<name> finds the import library first
            mkdir(out + "/bin")
            objs = shared[l.name] + [o for b in l.carries for o in shared[b]]
            outputs = ["-o", "%s/bin/lib%s.dll" % (out, l.name), "-Wl,--out-implib,%s/lib%s.dll.a" % (lib, l.name)]
            sh("clang $link $outputs $objs $libs", libs = when(l.carries, "-lunwind"))
    if p.shared:
        _elf_link_names(lib)
