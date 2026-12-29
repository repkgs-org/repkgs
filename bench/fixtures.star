# Synthetic inputs shaped like what the builder meets. Sizes are parameters.

def _fresh(folder):
    rm("-rf", folder)

def _executable(path):
    chmod("+x", path)

# a nested tree: each `script_every`th file is an executable env script, some are 2 MiB executables
def source_tree(folder, files = 3000, script_every = 25):
    _fresh(folder)
    big = ("x" * 1024) * 2048
    for i in range(files):
        d = "%s/d%d/s%d" % (folder, i % 40, i % 7)
        mkdir(d)
        f = "%s/f%d.txt" % (d, i)
        if i % script_every == 0:
            write(f, "#!/usr/bin/env python3\nprint('hi')\n")
            _executable(f)
        elif i % 500 == 1:
            write(f, big)
            _executable(f)
        else:
            write(f, "line %d\n" % i)
    return folder

# false store paths with lib*.so and exports.json. Each one propagates the next `fanout`
def dep_store(store, n = 60, fanout = 2):
    _fresh(store)
    name = lambda i: "%s/%s-dep%d" % (store, "abcdefghijklmnopqrstuvwxyz"[i % 26] * 32, i)
    for i in range(n):
        p = name(i)
        for d in ("include", "lib/pkgconfig", "share/aclocal", "lib/cmake/Dep%d" % i, "nix-support"):
            mkdir(p + "/" + d)
        for l in "abc".elems():
            write("%s/lib/lib%s%d.so" % (p, l, i), "")
        write("%s/lib/pkgconfig/dep%d.pc" % (p, i), "")
        write("%s/lib/cmake/Dep%d/Dep%dConfig.cmake" % (p, i, i), "")
        propagate = [name(i + k) for k in range(1, fanout + 1) if i + k < n]
        exports = {"env": {"DEP%d_HOME" % i: "{root}/share"}, "propagate": propagate}
        write(p + "/nix-support/exports.json", to_json(exports, indent = 2))
    return [name(i) for i in range(n)]

# an installed prefix: ELF files and scripts in bin/, ELF files between data files in lib/.
# `elf` is the file that each ELF file is a copy of
def prefix(out, elf, elfs = 40, scripts = 40, libfiles = 300):
    _fresh(out)
    mkdir(out + "/bin")
    mkdir(out + "/lib/sub")
    copy = lambda to: cp(elf, to)
    for i in range(elfs):
        copy("%s/bin/prog%d" % (out, i))
    for i in range(scripts):
        f = "%s/bin/script%d" % (out, i)
        write(f, "#!/usr/bin/env sh\necho %d\n" % i)
        _executable(f)
    for i in range(libfiles):
        if i % 10 == 0:
            copy("%s/lib/sub/lib%d.so" % (out, i))
        else:
            write("%s/lib/sub/f%d.dat" % (out, i), "data %d" % i)
    chmod("-R", "u+w", out)
    return out

def cargo_lock(n = 600):
    packages = [
        "[[package]]\nname = \"crate%d\"\nversion = \"1.%d.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\nchecksum = \"%s\"\n" % (i, i, str(i % 10) * 64)
        for i in range(n)
    ]
    return "\n".join(["version = 4\n"] + packages)

# go.sum, and the record of locks/go.toml that goes with it
def go_sum(n = 900):
    mods = [("github.com/Org%d/mod%d" % (i % 50, i), "v1.%d.0" % i) for i in range(n)]
    text = "\n".join(["%s %s h1:xxx=\n%s %s/go.mod h1:yyy=" % (p, v, p, v) for p, v in mods])
    sri = "sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
    locks = {"%s@%s" % m: {"mod": sri, "zip": sri} for m in mods}
    return struct(sum = text, locks = {"go": locks})

_MARKERS = [
    "python_full_version >= '3.9'",
    "sys_platform == 'win32'",
    "python_full_version < '3.11' and platform_machine != 'wasm32'",
    "(sys_platform == 'darwin' or sys_platform == 'linux') and python_version >= '3.8'",
    "implementation_name == 'pypy'",
]

def _dependency(i, at, item):
    d = {"name": "pkg%d" % item}
    if (i + at) % 3 == 0:
        d["marker"] = _MARKERS[(i + at) % len(_MARKERS)]
    return d

# a record shaped like uv.lock, a third of the edges with markers
def uv_lock(n = 300):
    packages = []
    for i in range(n):
        items = [d for d in (i + 1, i + 2, i * 2 + 3) if d < n]
        url = "https://files.pythonhosted.org/pkg%d-%d.0.1" % (i, i)
        wheel = lambda tag, c: {"url": url + tag, "hash": "sha256:" + c * 64}
        deps = [_dependency(i, at, item) for at, item in enumerate(items)]
        packages.append({
            "name": "pkg%d" % i,
            "version": "%d.0.1" % i,
            "source": {"registry": "https://pypi.org/simple"},
            "dependencies": deps,
            "sdist": {"url": url + ".tar.gz", "hash": "sha256:" + "a" * 64},
            "wheels": [
                wheel("-py3-none-any.whl", "b"),
                wheel("-cp313-cp313-manylinux_2_17_x86_64.whl", "c"),
                wheel("-cp313-cp313-win_amd64.whl", "d"),
            ],
        })
    project = {"name": "project", "version": "0", "source": {"editable": "."}, "dependencies": [{"name": "pkg0"}, {"name": "pkg1"}]}
    return {"version": 1, "requires-python": ">=3.12", "package": [project] + packages}

def jig_log(file, lines = 20000):
    kinds = ["cached", "cached", "cached", "cached", "compiled", "uncacheable", "cached", "rustc-cached"]
    rows = ["%s /build/source/f%d.c" % (kinds[i % len(kinds)], i) for i in range(lines)]
    write(file, "\n".join(rows + ["gocacheprog gets=100 hits=90 puts=10"]))
    return file

# an installed prefix like a library package with tools: ELF files with DWARF and a build-id in bin/
# and lib/, archives, headers, python files, man pages (some gzipped), .la files, absolute links into
# itself
def output(out, seed, elfs = 120, data = 3000):
    _fresh(out)
    for d in ("bin", "lib/pkgconfig", "lib/python3/site-packages/pkg", "include/pkg", "share/man/man1", "share/doc/pkg"):
        mkdir(out + "/" + d)
    src = out + "/../fixture.c"

    # some DWARF bulk so that objcopy has work
    structs = ["struct s%d { int a[%d]; double b; }; int f%d(struct s%d *p) { return p->a[0] + %d; }" % (i, i + 1, i, i, i) for i in range(200)]
    write(src, "\n".join(structs) + "\nint entry(void) { return 0; }\n")
    clang = seed + "/bin/clang"
    ar = seed + "/bin/llvm-ar"
    so = out + "/lib/libfix.so"
    obj = out + "/lib/fix.o"
    sh_out("$clang -g -O0 -shared -fPIC -nostdlib -Wl,--build-id=sha1 $src -o $so")
    sh_out("$clang -g -O0 -c $src -o $obj")
    sh_out("$ar rc $a $obj", a = out + "/lib/libfix.a")
    rm(obj)

    # distinct build-ids: link again with a different symbol each
    for i in range(elfs):
        to = "%s/%s/elf%d.so" % (out, "bin" if i % 3 == 0 else "lib", i)
        sym = "-Wl,--defsym=id%d=entry" % i
        sh_out("$clang -g -O0 -shared -fPIC -nostdlib -Wl,--build-id=sha1 $sym $src -o $to")
    env = which("env")
    site = out + "/lib/python3/site-packages/pkg"
    for i in range(data):
        kind = i % 6
        if kind == 0:
            write("%s/m%d.py" % (site, i), "#!%s python3\nprint(%d)\n" % (env, i))
        elif kind == 1:
            write("%s/include/pkg/h%d.h" % (out, i), "#define X%d %d\n" % (i, i))
        elif kind == 2:
            write("%s/share/man/man1/t%d.1" % (out, i), ".TH t%d 1\n" % i)
        elif kind == 3:
            write("%s/share/doc/pkg/d%d.txt" % (out, i), "doc %d\n" % i)
        elif kind == 4:
            write("%s/d%d.dat" % (site, i), "data %d\n" % i)
        else:
            write("%s/lib/l%d.la" % (out, i), "# libtool\n")
    for i in range(20):
        sh_out("gzip -n $f", f = "%s/share/man/man1/t%d.1" % (out, 2 + 6 * i))

    # absolute, into the prefix as the benches see it (a copy at <out>.run)
    for i in range(60):
        to = "%s.run/lib/elf%d.so" % (out, 1 + 3 * (i % 30))
        ln("-s", to, "%s/lib/link%d.so" % (out, i))

    # 6 .pc files that require each other and 10 dependencies, one cmake config with 8 find_dependency
    for i in range(6):
        pc = "Name: fix%d\nRequires: fix%d, dep%d >= 1.0 dep%d\nRequires.private: zlib\n" % (i, (i + 1) % 6, i, 40 + i)
        write("%s/lib/pkgconfig/fix%d.pc" % (out, i), pc)
    mkdir(out + "/lib/cmake/Fix")
    find = ["find_dependency(Dep%d)" % (i * 5) for i in range(8)] + ["find_dependency(Threads)"]
    write(out + "/lib/cmake/Fix/FixConfig.cmake", "\n".join(find))
    chmod("-R", "u+w", out)
    return out
