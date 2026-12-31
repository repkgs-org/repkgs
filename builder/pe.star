# PE has no RUNPATH and no dependable symlinks: bin/foo.exe is a *copy* of launch.exe, the record's
# PATH names the store dirs holding its DLLs (also the reference Nix sees). The program itself moves
# to bin/.real/foo.exe, keeping its name: the loader names a process after the file it was started
# from, and LLVM's multi-call tools (ld.lld, clang++) pick their personality from that, not argv[0].
load("./core.star", "base", "note", "parent", "storerel", "uniq")
load("./exports.star", "exports_file", "exports_of")

# a DLL the OS provides: the toolchain has an import library for it (mingw lib/, SDK um/, ucrtbase under ucrt/)
def _system_dll(sysroot, n):
    stem = n.removesuffix(".dll")
    return (n.startswith("api-ms-win-") or n.startswith("ext-ms-") or exists("%s/lib/lib%s.a" % (sysroot, stem)) or
            bool(glob("%s/sdk/lib/*/um/*/%s.lib" % (sysroot, stem)) + glob("%s/sdk/lib/*/ucrt/*/%s.lib" % (sysroot, stem))))

# lowercased, delay-loaded ones (probed at run time, optional) left out
def _imports(f):
    text = sh_out("llvm-readobj --coff-imports $f")
    return [m[1].lower() for m in re_find_all("(?m)^\\s*Import \\{\\s*Name: (\\S+)", text)]

# One PATH for the package: every dir, own or a dependency's, holding a DLL that any of our PEs
# imports, plus what those dependencies recorded for *their* DLLs (dllDirs, transitively filled).
# An import found nowhere and not in the OS is an undeclared dependency: an error now, not at run time
def pe(c, env):
    # the closure: linking libgit2 through pkg-config also links its Requires, libssh2
    deps = [d.root for d in c.deps]
    pes = sorted([f for ext in ("exe", "dll", "pyd") for f in glob("%s/**/*.%s" % (c.out, ext))])

    # the toolchain's runtime DLLs (libc++, libunwind) count like a dependency's, by their real dir
    dirs = [parent(f) for f in pes] + [d + sub for d in deps for sub in ("/bin", "/lib")] + [c.platform.sysroot + "/bin"]
    has = {}
    for d in uniq(dirs):
        for f in glob(d + "/*") if exists(d) else []:
            has.setdefault(base(f).lower(), f)
    need = []
    for n in uniq([n for f in pes for n in _imports(f)]):
        if n in has:
            need.append(parent(realpath(has[n])))
        elif not _system_dll(c.platform.sysroot, n):
            fail(n + " is imported but neither the package, a dependency nor the OS provides it")
    need = uniq(need + [d for dep in deps for d in exports_of(dep).dllDirs])
    foreign = [d for d in need if not d.startswith(c.out)]
    exes = [f for f in pes if f.endswith(".exe")]

    # an alias (ld.lld.exe -> lld.exe) becomes a copy of what it names, before any of them is moved
    # aside: once lld.exe is a launcher the link would name that, and the store holds no symlinks on
    # windows anyway (finish.star copies with cp -rL)
    for f in exes:
        if stat(f).kind == "link":
            cp("-L", f, f + ".tmp")
            mv("-f", f + ".tmp", f)
    for f in exes:
        dir = parent(f)
        path = [storerel(d, c.out) for d in need if d != dir] + env.get("PATH", {}).get("prepend", [])
        if not path and not env:
            continue
        rel = f.removeprefix(c.out + "/")

        # out of its own dir the program no longer finds the package's DLLs beside it: that dir goes
        # on PATH as well, first, though the loader searches it only after System32
        own = [storerel(dir, c.out)] if dir in need else []

        # argv0 as invoked, for programs that read their name from the command line
        record = dict(
            env = env | {"PATH": {"prepend": own + path}},
            program = "%s/.real/%s" % (storerel(dir, c.out), base(f)),
            argv0 = "{argv0}",
        )
        mkdir(dir + "/.real")
        mv(f, dir + "/.real/")
        cp(c.platform.launch, f)
        write("%s/.%s.launch" % (dir, base(f)), to_json(record))
        note("launcher", "%s: PATH += %s" % (rel, " ".join([base(parent(d)) for d in foreign])))
    if foreign:
        f = exports_file(c.out)
        mkdir(parent(f))
        write(f, to_json((from_json(read(f)) if exists(f) else {}) | {"dllDirs": foreign}, indent = 2))
