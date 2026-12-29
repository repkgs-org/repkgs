# compiler-rt without cmake: builtins (per-target file list in $list = pkgs/ll/llvm/builtins-*.txt,
# written by the update hook next to it), and on ELF crtbegin/crtend plus the profile runtime. Flags
# are the ones cmake would use. The output is laid out as a clang resource dir (include/ + lib/) so
# -resource-dir= works.
load("../../../bootstrap/lib.star", "archive", "base", "cc_fact", "compile", "copy_tree", "item", "note", "parent", "read_list", "target", "target_profile", "unpack")

# Only libc *headers* exist at this point (libc itself links against what is built here). The
# libc names its header dirs in etc/cc/include-dirs (bootstrap/lib.star cc_facts)
def _libc_includes():
    libc = getenv("libcHeaders")
    dirs = ["%s/%s" % (libc, d) for d in cc_fact(libc, "include-dirs")]
    if getenv("linuxHeaders", None):
        dirs.append(getenv("linuxHeaders") + "/include")

    # the libc's case-insensitive header overlay (windows-sdk), relative to its own location
    flags = [f.replace("SYSROOT", libc, 1) for f in cc_fact(libc, "flags") or []]
    vfs = [w for i, f in enumerate(flags) if f == "-ivfsoverlay" for w in [f, flags[i + 1]]]
    return ["-nostdlibinc"] + [w for d in dirs for w in ["-isystem", d]] + vfs

# One compile item per list entry. "@lse/outline_atomic_<op><size>_<model>.S" stands for
# aarch64/lse.S built with those three defines (cmake generates the same by symlinking).
def _builtin_item(b, obj, f):
    to = "%s/%s.o" % (obj, f)
    lse = re_find("^@lse/outline_atomic_([a-z]+)([0-9]+)_([0-9])\\.S$", f)
    if lse:
        _, op, size, model = lse
        return item(b + "/aarch64/lse.S", to, ["-DL_" + op, "-DSIZE=" + size, "-DMODEL=" + model])
    std = ["-std=c++17", "-fno-exceptions", "-fno-rtti", "-nostdinc++"] if f.endswith(".cpp") else ["-std=gnu11"]
    return item("%s/%s" % (b, f), to, std)

def _rt_lib(out, name):
    return "%s/%s" % (out, target_profile().rt(name))

# ELF only: crtbegin/crtend (vcruntime and libSystem bring their own) and GCC's crt names for
# glibc's Makeconfig, which links them even when configure saw compiler-rt
def _elf_extras(b, out, common):
    libdir = "%s/lib/%s" % (out, getenv("clangTarget"))
    flags = ["-DCRT_HAS_INITFINI_ARRAY", "-DEH_USE_FRAME_REGISTRY"]
    compile(common, [item("%s/%s.c" % (b, n), "%s/clang_rt.%s.o" % (libdir, n), flags) for n in ["crtbegin", "crtend"]])
    for n in ["crtbegin.o", "crtbeginS.o", "crtbeginT.o"]:
        sh("ln -s clang_rt.crtbegin.o $libdir/$n")
    for n in ["crtend.o", "crtendS.o"]:
        sh("ln -s clang_rt.crtend.o $libdir/$n")

# runtime for -coverage / -fprofile-instr-generate, where clang looks for it per binfmt. On ELF it
# needs kernel headers (mmap flags), so stage1 only
def _profile_runtime(src, out):
    binfmt = getenv("binfmt")
    if binfmt == "elf" and not getenv("linuxHeaders", None):
        return
    dir = src + "/compiler-rt/lib/profile"

    # *ROCm* is the separate clang_rt.profile_rocm (needs the sanitizer interception layer),
    # WindowsMMap the win32 mmap port
    skip = "ROCm" if binfmt == "coff" else "^WindowsMMap|ROCm"
    srcs = [f for f in sorted(glob(dir + "/*.c") + glob(dir + "/*.cpp")) if not re_find(skip, base(f))]
    p = target_profile()
    has = ["-DCOMPILER_RT_HAS_ATOMICS=1"] + p.pic
    if p.posix:
        has += ["-DCOMPILER_RT_HAS_FCNTL_LCK=1", "-DCOMPILER_RT_HAS_FLOCK=1", "-DCOMPILER_RT_HAS_UNAME=1"]
    flags = target() + _libc_includes() + ["-O2", "-nostdinc++", "-w", "-I%s/compiler-rt/include" % src, "-I" + dir] + has
    obj = getenv("NIX_BUILD_TOP") + "/obj/profile"
    archive(_rt_lib(out, "profile"), compile(flags, [item(f, "%s/%s.o" % (obj, base(f))) for f in srcs]))

def main():
    out = getenv("out")
    cpu = getenv("cpu")
    src = unpack("llvm", "compiler-rt", "third-party/siphash")
    b = src + "/compiler-rt/lib/builtins"
    obj = getenv("NIX_BUILD_TOP") + "/obj"

    # no -DCOMPILER_RT_HAS_FLOAT16 on ppc: clang has no _Float16 there (cmake probes the same)
    percpu = {
        "powerpc64le": [],
        "aarch64": ["-DCOMPILER_RT_HAS_FLOAT16", "-DENABLE_BAREMETAL_AARCH64_FMV", "-DHAS_ASM_LSE"],
    }.get(cpu, ["-DCOMPILER_RT_HAS_FLOAT16"])
    common = target() + _libc_includes() + target_profile().pic + percpu + [
        "-O2",
        "-fno-builtin",
        "-fno-lto",
        "-fvisibility=hidden",
        "-fomit-frame-pointer",
        "-ffreestanding",
        "-DVISIBILITY_HIDDEN",
        "-I" + b,
        "-I%s/third-party/siphash/include" % src,
    ]

    items = [_builtin_item(b, obj, f) for f in read_list(getenv("list"))]
    note("builtins", "%s: %d objects" % (cpu, len(items)))
    lib = _rt_lib(out, "builtins")
    mkdir(parent(lib))
    archive(lib, compile(common, items))

    # resource dir = these libs + clang's own intrinsics headers (shipped with the compiler)
    copy_tree(sh_out("clang --print-resource-dir") + "/include", out + "/include")
    if getenv("binfmt") == "elf":
        _elf_extras(b, out, common)
    _profile_runtime(src, out)
