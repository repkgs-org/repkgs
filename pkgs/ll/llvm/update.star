# uptrack hook. builtins-<platform>.txt = the lib/builtins sources cmake would select per target,
# derived from the pinned llvm-project. pkgs/ll/llvm/compiler-rt.star compiles that list so stage0
# needs no cmake.

# list name -> (triple, cmake system name)
_TARGETS = {
    "x86_64": ("x86_64-unknown-linux-gnu", "Linux"),
    "aarch64": ("aarch64-unknown-linux-gnu", "Linux"),
    "riscv64": ("riscv64-unknown-linux-gnu", "Linux"),
    "loongarch64": ("loongarch64-unknown-linux-gnu", "Linux"),
    "powerpc64le": ("powerpc64le-unknown-linux-gnu", "Linux"),
    "x86_64-windows-msvc": ("x86_64-pc-windows-msvc", "Windows"),
    "x86_64-windows-gnu": ("x86_64-w64-mingw32", "Windows"),
    "aarch64-windows-msvc": ("aarch64-pc-windows-msvc", "Windows"),
}

# compiler-rt's Apple path shells out to xcrun and PlistBuddy, so it cannot be configured here.
# What it does to the ELF selection is short (lib/builtins/CMakeLists.txt `if(APPLE)` blocks and
# Darwin-excludes/osx.txt): derive the list instead.
_APPLE = {
    "aarch64-macos": struct(
        start = "aarch64",
        add = [
            "atomic_flag_clear.c",
            "atomic_flag_clear_explicit.c",
            "atomic_flag_test_and_set.c",
            "atomic_flag_test_and_set_explicit.c",
            "atomic_signal_fence.c",
            "atomic_thread_fence.c",
        ],
    ),
}

def _apple_sources(src, linux, add):
    excludes = read(src + "/compiler-rt/lib/builtins/Darwin-excludes/osx.txt").splitlines()
    files = [f for f in linux + add if f.split("/")[-1].rpartition(".")[0] not in excludes]
    return sorted(set(files) - set(["enable_execute_stack.c"]))

def _in_shell(*cmd):
    pkgs = ["cmake", "ninja", "llvmPackages.clang-unwrapped", "llvmPackages.lld", "llvmPackages.llvm"]
    return sh_out("nix-shell -p $pkgs --run $cmd", cmd = " ".join(cmd))

# aarch64 outline atomics are generated outline_atomic_<op><size>_<model>.S -> "@lse/..."
def _source(obj):
    rel = re_sub("^CMakeFiles/[^/]+\\.dir/(.*)\\.o(bj)?$", "${1}", obj)
    if re_find("outline_atomic_helpers\\.dir/|/outline_atomic_", rel):
        return "@lse/" + rel.split("/")[-1]
    return rel

# Configure lib/builtins for one target and read the source list off ninja's targets.
def _builtins_sources(src, key, triple, system):
    build = "%s/build-%s" % (src, key)
    flags = [
        "-G Ninja",
        "-DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_ASM_COMPILER=clang",
        # cmake's Windows-Clang platform wants an rc and all three languages to agree
        "-DCMAKE_RC_COMPILER=llvm-rc",
        "-DCMAKE_C_COMPILER_TARGET=" + triple,
        "-DCMAKE_CXX_COMPILER_TARGET=" + triple,
        "-DCMAKE_ASM_COMPILER_TARGET=" + triple,
        "-DCMAKE_C_COMPILER_WORKS=ON -DCMAKE_CXX_COMPILER_WORKS=ON",
        "-DCMAKE_SYSTEM_NAME=" + system,
        "-DCMAKE_SYSTEM_PROCESSOR=" + key.split("-")[0],
        "-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON -DCOMPILER_RT_BUILTINS_HIDE_SYMBOLS=ON",
        # as bootstrap builds it: atomic.c in (no libatomic.so), "baremetal" = without the three files
        # that need a hosted libc (emutls, enable_execute_stack, eprintf), crtbegin/crtend separately
        "-DCOMPILER_RT_EXCLUDE_ATOMIC_BUILTIN=OFF -DCOMPILER_RT_BAREMETAL_BUILD=ON -DCOMPILER_RT_BUILD_CRT=OFF",
    ]
    _in_shell("cmake -S %s/compiler-rt/lib/builtins -B %s" % (src, build), *(flags + [">%s.log 2>&1" % build]))

    # every object ninja would build for clang_rt.builtins, mapped back to its source under lib/builtins
    targets = _in_shell("ninja -C %s -t targets all" % build)
    return sorted(set([_source(m[1]) for m in re_find_all("(?m)^(CMakeFiles/clang_rt\\.builtins[^:\\n]*\\.o(?:bj)?):", targets)]))

# files stage: {relative path: content}
def files(entry):
    url = [s["url"] for s in entry["sources"] if s["key"] == "default"][0]
    tarball = from_json(sh_out("nix store prefetch-file --json $url"))["storePath"]
    src = mktemp("-d")
    sh_out('tar -xf $tarball -C $src --strip-components 1 --wildcards "*/compiler-rt" "*/cmake"')
    lists = dict(par(lambda t: (t[0], _builtins_sources(src, t[0], *t[1])), _TARGETS.items(), 4))
    for key, t in _APPLE.items():
        lists[key] = _apple_sources(src, lists[t.start], t.add)
    rm("-rf", src)
    for key, names in lists.items():
        log("  %s: %d builtins sources" % (key, len(names)))
    return {"builtins-%s.txt" % key: "\n".join(names) + "\n" for key, names in lists.items()}
