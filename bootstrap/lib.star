# Helpers shared by all bootstrap recipes. Only rig + clang, llvm-ar, bsdtar, toybox from PATH.
load("../builder/log.star", _note = "note")

note = _note

def base(p):
    return p.rpartition("/")[2]

def parent(p):
    return p.rpartition("/")[0]

# the file name without its last extension
def stem(p):
    return base(p).rpartition(".")[0] or base(p)

# parallelism granted by Nix (NIX_BUILD_CORES, 0 = all)
def cores():
    return int(getenv("NIX_BUILD_CORES", "1")) or cpu_count()

# Absolute path of a tool on PATH (configure scripts write it into #! lines, so "sh" is not enough).
def tool(name):
    return which(name) or fail(name + " not on PATH")

# Copy the (already unpacked) $src to $NIX_BUILD_TOP/<name>, writable. `only` limits it to subdirectories.
def unpack(name, *only):
    src = getenv("src")
    dest = getenv("NIX_BUILD_TOP") + "/" + name
    mkdir(dest)

    # -p: the store's uniform mtimes keep generated files "newer" than their inputs for make
    if not only:
        sh("cp -r -p $src/. $dest")
    for d in only:
        mkdir(parent(dest + "/" + d))
        sh("cp -r -p $src/$d $dest/$d")
    chmod("-R", "u+w", dest)
    return dest

# Copy the files under `dir` matching `pattern` to `to`, keeping relative paths. read and write, not
# cp: modes from the store are not wanted
def copy_tree(dir, to, pattern = "**/*"):
    dir = realpath(dir)
    files = [f[len(dir) + 1:] for f in glob(dir + "/" + pattern) if stat(f).kind == "file"]
    for d in {parent(to + "/" + f): None for f in files}:
        mkdir(d)
    par(lambda f: write(to + "/" + f, read(dir + "/" + f)), files, jobs = 4)

# Lines of a vendored list file.
def read_list(file):
    return [l for l in read(file).splitlines() if l]

# What a libc (musl, glibc headers stage, or a fetched SDK) tells the toolchain steps after it,
# as files under etc/cc/ so compiler-rt.star and cc.star carry no per-libc layout knowledge:
#   include-dirs   header dirs relative to the libc output, one per line (compiler-rt.star)
#   flags          driver flags with the literal word SYSROOT for the final sysroot (cc.star).
#                  Absent: the ELF default (--sysroot, our libunwind/libc++)
#   cxxflags       what c++ adds on top. Absent: -stdlib=libc++
def cc_facts(out, facts):
    mkdir(out + "/etc/cc")
    for k, v in facts.items():
        write("%s/etc/cc/%s" % (out, k), "\n".join(v) + "\n")

# the lines of one of these files, or None
def cc_fact(libc, name):
    f = "%s/etc/cc/%s" % (libc, name)
    return read_list(f) if exists(f) else None

# What differs per binary format / libc in the llvm recipes, decided once. rt: where the clang
# driver looks for a clang_rt library, relative to the resource dir. ldFlavor/ldEmulation: what
# bin/ld must pass so a bare `ld` behaves as the target's linker (libtool probes `ld --help`)
def target_profile():
    t = getenv("clangTarget")
    cpu = getenv("cpu")
    binfmt = getenv("binfmt")
    coff = dict(posix = False, pic = [], shared = False, exe = ".exe", ldFlavor = None, ldEmulation = None, bfd = None)
    unix = dict(posix = True, pic = ["-fPIC"], shared = True, exe = "", ldFlavor = None, ldEmulation = None, bfd = None)
    if binfmt == "coff" and getenv("libc") == "mingw":
        return struct(**(coff | dict(
            lld = "ld.lld",
            ldEmulation = {"x86_64": "i386pep", "aarch64": "arm64pe"}[cpu],
            rt = lambda n: "lib/windows/libclang_rt.%s-%s.a" % (n, cpu),
            bfd = {"x86_64": "pe-x86-64", "aarch64": "pe-aarch64-little"}[cpu],
            dlltoolMachine = {"x86_64": "i386:x86-64", "aarch64": "arm64"}[cpu],
        )))
    if binfmt == "coff":
        return struct(**(coff | dict(lld = "lld-link", ldFlavor = "link", rt = lambda n: "lib/%s/clang_rt.%s.lib" % (t, n))))
    if binfmt == "macho":
        return struct(**(unix | dict(
            lld = "ld64.lld",
            ldFlavor = "darwin",
            rt = lambda n: "lib/darwin/libclang_rt.%sosx.a" % ("" if n == "builtins" else n + "_"),
        )))
    return struct(**(unix | dict(lld = "ld.lld", rt = lambda n: "lib/%s/libclang_rt.%s.a" % (t, n))))

# --target plus the platform's -march/hardening flags (nix/platforms.nix).
def target():
    return ["--target=" + getenv("clangTarget")] + getenv("flags").split(" ")

# Compile/link against $sysroot with the raw clang (recipes that run before `cc` exists,
# or that build the things `cc` is made of). -unwindlib=none because our clang defaults to
# libunwind, which is built last. Plain C needs no unwinder.
def ccflags(unwindlib = "-unwindlib=none"):
    sysroot = getenv("sysroot")
    return target() + ["--sysroot=" + sysroot, "-resource-dir=%s/lib/clang" % sysroot, "-rtlib=compiler-rt"] + ([unwindlib] if unwindlib else []) + ["-fuse-ld=lld"]

# one item for `compile`
def item(src, obj, flags = []):
    return struct(src = src, obj = obj, flags = flags)

# Parallel compile of `item`s. Returns the object paths.
def compile(common, items, cc = "clang"):
    def one(it):
        mkdir(parent(it.obj) or ".")
        return sh_result("$cc $common $flags -c $src -o $obj", flags = it.flags, src = it.src, obj = it.obj)

    failed = [(it, r) for it, r in zip(items, par(one, items, jobs = cores())) if r.code != 0]
    for it, r in failed[:3]:
        log("--- %s\n%s" % (it.src, r.err))
    if failed:
        fail("%d of %d compiles failed" % (len(failed), len(items)))
    return [it.obj for it in items]

# Static archive via response file (libc.a exceeds argv limits).
def archive(out, objs):
    write(out + ".rsp", "\n".join(objs))
    rm("-f", out)
    sh("llvm-ar rcsD $out @$out.rsp")
    rm(out + ".rsp")
