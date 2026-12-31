# Everything after the last phase, in the order `finish` lists it.
load("./core.star", "attrs", "base", "edit", "fix_shebangs", "grep_files", "join", "normal", "note", "parent", "uniq")
load("./debug.star", "split_debug", "split_debug_macho", "strip_archives")
load("./exports.star", "exports_file", "exports_of", "write_exports")
load("./implant.star", "implant")
load("./launchers.star", "launchers")

# keep_tree: tests.separate, save source+build tree for the tests derivation
def finish(c, keep_tree = False):
    outputs = attrs()["outputs"]
    _remove(c)
    _install_map(c)
    if keep_tree:
        _save_tree(outputs["tree"])
    if not exists(c.out):
        fail("nothing was installed into $out")
    exe = c.platform.ext.exe
    for b in _bins(c):
        if not exists("%s/bin/%s%s" % (c.out, b, exe)):
            fail("bin/%s%s missing in output" % (b, exe))
    chmod("-R", "u+rwX", c.out)  # what follows reads every file, and some install -m 0111 (sudo)
    inv = prune(c.out, inventory(c.out))
    layout_check(c.out)

    # installed copies of source scripts carry the build env's path from prepare: not a dependency
    fix_shebangs(c.out, c.njobs, undo = True)
    mkdir(outputs["debug"])
    _relocate(c, inv, outputs["debug"])
    write_exports(c.out, c.spec, c.platform, c.deps)
    note("exports", to_json(from_json(read(exports_file(c.out)))))
    cd(getenv("NIX_BUILD_TOP"))
    to_store(c.out, c.dest, inv, c.platform.os == "windows")
    _version_check(c)
    _cache_summary()

# tests derivation output: a result marker. The package itself is untouched
def finish_tests(c):
    result = getenv("PKGS_RESULT")
    mkdir(result)
    write(result + "/result.json", to_json({"package": c.out, "passed": True}, indent = 2))
    note("tests", "passed")

# those of `files` that have `text` in them
def _naming(text, files):
    return [f for f in files if text in read(f)]

# Rewrite the absolute prefix in `files` as `<var>/../..`, i.e. relative to the file itself:
# ${pcfiledir} for .pc files, ${CMAKE_CURRENT_LIST_DIR} for autoconf-substituted FooConfig.cmake
# (fftw), which is what cmake-generated ones use
def _relativize_text(prefix, var, files):
    for f in _naming(prefix, files):
        up = "/".join([".."] * f.removeprefix(prefix + "/").count("/"))
        edit(f, lambda text: text.replace(prefix, "${%s}/%s" % (var, up)))

# documentation quoting the configured prefix has no relative form
def _generic_man_prefix(prefix, pages):
    hits = _naming(prefix, pages)
    for f in hits:
        edit(f, lambda text: text.replace(prefix, "/usr"))
    if hits:
        note("man", "%d pages named the prefix, now /usr" % len(hits))

_FROM_0 = 'prefix=$(cd "$(dirname "$0")/.." && pwd -P)'

# foo-config style sh scripts: prefix from $0
def _relativize_scripts(prefix):
    bare = lambda l: re_sub("[\"']", "", l) == "prefix=" + prefix

    # listed afresh: launchers renamed bin/x to bin/.x
    for f in _naming(prefix, [f for f in glob(prefix + "/bin/*") if stat(f).kind == "file"]):
        lines = read(f).splitlines()
        if not re_find("^#!.*sh$", lines[0]) or not any([bare(l) for l in lines]):
            continue
        write(f, "\n".join([_FROM_0 if bare(l) else l.replace(prefix, "${prefix}") for l in lines]))
        note("script", "bin/%s: prefix from $0" % base(f))

# prefix -> store, anything still naming the prefix is an error
def to_store(prefix, dest, inv, copy_links):
    chmod("-R", "u+rwX", prefix)  # some install -m 0444, or 0111 (sudo), which the checks could not read
    files = [e for e in inv if e.kind == "file"]
    _relativize_text(prefix, "pcfiledir", [e.path for e in files if e.rel.endswith(".pc")])
    _relativize_text(prefix, "CMAKE_CURRENT_LIST_DIR", [e.path for e in files if e.rel.endswith(".cmake")])
    _generic_man_prefix(prefix, [e.path for e in files if e.rel.startswith("share/man/")])
    _relativize_scripts(prefix)
    _relativize_links(prefix, dest)
    hits = grep_files("-rlF", prefix, prefix)
    if hits:
        detail = []
        for f in hits[:10]:
            found = sh_out("strings -n $n $f", n = len(prefix)).splitlines()
            found = [l.replace(prefix, "$out")[:121] for l in uniq([l for l in found if prefix in l])[:3]]
            detail.append("  %s: %s" % (f.removeprefix(prefix + "/"), ", ".join(found)))
        if len(hits) > 10:
            detail.append("  ... and %d more" % (len(hits) - 10))
        fail("not relocatable: %d files name the install prefix (shown as $out). Make the path relative to the file (reloc.h RELOC, ${pcfiledir}, $ORIGIN) or configure it away:\n%s" % (len(hits), "\n".join(detail)))

    # a Windows store (and tar on a runner) holds no symlinks: openssl's 5600 man aliases become copies
    if copy_links:
        cp("-r", "-L", prefix, dest)
        rm("-rf", prefix)
    else:
        mv(prefix, dest)

# spec.remove [glob]: what the build installs and nobody wants. A name that is not there is an error, so the list
# does not get old. Before spec.install, which can put another file in its place
def _remove(c):
    for name in c.spec.get("remove") or []:
        dirs = glob("%s/%s" % (c.out, name), dirs = True)
        found = [f for f in glob("%s/%s" % (c.out, name)) + dirs if not any([f.startswith(d + "/") for d in dirs])]
        if not found:
            fail("remove: nothing matches %s" % name)
        rm("-r", found)

# spec.install {"<dest under $out>": glob | [globs]} relative to the source tree, a dest ending
# in / is a directory. spec.links {"<path>": "<target>"}, bin/ entries get the platform's exe suffix
def _install_map(c):
    for dest, globs in (c.spec.get("install") or {}).items():
        to = c.out + "/" + dest
        found = [f for g in ([globs] if type(globs) == "string" else globs) for f in sorted(glob(g) + glob(g, dirs = True))]
        if not found:
            fail("install %s: nothing matches %s" % (dest, globs))
        mkdir(to if dest.endswith("/") or len(found) > 1 else parent(to))
        cp("-r", "-p", found, to)
    for path, target in (c.spec.get("links") or {}).items():
        exe = c.platform.ext.exe if path.startswith("bin/") else ""
        to = c.out + "/" + path + exe
        mkdir(parent(to))
        ln("-s", "-f", "-n", target + exe, to)

# source and build tree as a plain directory: the store and binary caches compress and dedup
# files, a tarball would defeat both. The store sets every mtime to 1, and with all of them
# equal make has nothing to rebuild
def _save_tree(tree):
    mkdir(tree)
    sh("cp -a source build $tree", cwd = getenv("NIX_BUILD_TOP"))

# `bin`, defaulting to the package's name when bin/<name> got installed
def _bins(c):
    if c.spec.get("bin") != None:
        return c.spec["bin"]
    name = c.spec["name"]
    return [name] if exists("%s/bin/%s%s" % (c.out, name, c.platform.ext.exe)) else []

# the tree walked once, later steps filter it: struct(path, rel, kind, size)
def inventory(out):
    return [struct(path = e.path, rel = e.rel, kind = e.kind, size = e.size) for e in walk(out)]

_JUNK = "(\\.la|/perllocal\\.pod|/\\.packlist|^lib/charset\\.alias)$"

# docs, junk with absolute paths or timestamps. Returns the inventory minus what it removed.
# x.dSYM is what `clang -g a.c -o x` leaves on Darwin. split_debug_macho makes its own
def prune(out, inv):
    dirs = ["share/doc", "share/info", "share/gtk-doc"] + [e.rel for e in inv if e.kind == "dir" and e.rel.endswith(".dSYM")]
    junk = [e.rel for e in inv if e.kind == "file" and re_find(_JUNK, e.rel)]
    rm("-rf", [out + "/" + rel for rel in dirs + junk])
    gone = set(junk)
    inside = lambda rel: rel in gone or any([rel == d or rel.startswith(d + "/") for d in dirs])
    inv = [e for e in inv if not inside(e.rel)]

    is_gz = lambda e: e.kind == "file" and re_find("^share/man/.*\\.gz$", e.rel)
    gz = [e.path for e in inv if is_gz(e)]
    if gz:
        sh("gzip -d $gz")
    pch = [e.rel for e in inv if e.kind == "file" and re_find("\\.[pg]ch$", e.rel)]
    if pch:
        fail("precompiled headers in output do not relocate: " + " ".join(pch[:3]))
    return [
        struct(path = e.path.removesuffix(".gz"), rel = e.rel.removesuffix(".gz"), kind = e.kind, size = e.size) if is_gz(e) else e
        for e in inv
    ]

# lib/ and bin/ only
def layout_check(out):
    for d in ("lib64", "sbin"):
        if exists(out + "/" + d):
            fail(d + "/ in output: configure with --libdir/--sbindir so it installs into lib/ and bin/")

# absolute links become relative to their place in the store, none may dangle
def _relativize_links(prefix, dest):
    store = getenv("NIX_STORE") + "/"

    # listed afresh: launchers added links
    for l in walk(prefix):
        if l.kind != "link":
            continue

        # where it points once the tree is at dest
        at = dest + "/" + l.rel
        if l.target.startswith(prefix + "/"):
            target = dest + l.target.removeprefix(prefix)
        else:
            target = normal(join(parent(at), l.target))
        if not target.startswith(store):
            fail("symlink %s -> %s leaves the store" % (l.rel, l.target))
        if l.target.startswith("/"):
            ln("-s", "-f", "-n", _relative_link(at, target), l.path)
        here = prefix + target.removeprefix(dest) if target.startswith(dest + "/") else target
        if not stat(here):
            fail("symlink %s -> %s dangles" % (l.rel, l.target))

# link at `at` pointing to `to`, both absolute: the relative target
def _relative_link(at, to):
    f, t = parent(at).split("/"), to.split("/")
    common = 0
    for a, b in zip(f, t):
        if a != b:
            break
        common += 1
    return "/".join([".."] * (len(f) - common) + t[common:])

# What the binaries of each format need before reloc-fixup. prebuilt `true` implants interp +
# stub, "ldso" stays byte-identical behind a launcher.
# --deny: a cross output must not mention build-machine packages, --sdk: system dylibs must be in it
def _relocate(c, inv, debug):
    files = [e for e in inv if e.kind == "file"]
    fmt, prebuilt = c.platform.binfmt, c.spec.get("prebuilt")
    if fmt == "elf":
        if c.spec["debug"]:
            split_debug(c.out, debug, c.njobs, files)
        if prebuilt == True:
            implant(c)
        launchers(c)
    elif fmt == "macho":
        if c.spec["debug"]:
            split_debug_macho(debug, c.njobs, files)
    else:
        # no debug output yet, but CodeView LF_BUILDINFO in static libraries names the compiler's store path
        strip_archives([e for e in files if re_find("\\.(lib|obj|a)$", e.rel)])
        launchers(c)
    if prebuilt == "ldso":
        return
    a = attrs()
    flags = ["--sdk", c.platform.sysroot] if fmt == "macho" else []
    if c.platform.cross:
        flags += [w for d in a["buildDependencies"] if d not in a["dependencies"] for w in ("--deny", d)]
    sh("reloc-fixup $prefix --dest $dest $flags", prefix = c.out, dest = c.dest)

# tests.version: a command whose output must contain the pinned version (true = --version), its
# first word picks the binary. Run in place and from a copy of the closure under another root
# (env -i), where an absolute store path would show. Under dlaudit: a failed dlopen is an error
def _version_check(c):
    p, tests, out = c.platform, c.spec.get("tests") or {}, c.dest
    has = lambda b: exists("%s/bin/%s%s" % (out, b, p.ext.exe))
    bins = c.spec.get("bin")
    if bins == None:
        bins = [c.spec["name"]] if has(c.spec["name"]) else []
    line = tests.get("version")
    if line == None:
        line = bool(bins)

    # qemu-user does not follow launch's execve of the real binary, wine's CreateProcess stays inside
    if line == False or (p.cross and not c.testsRun and (p.os != "windows" or not p.emulator)):
        return
    words = ["--version"] if line == True else line.split(" ")
    cmd = words if words[0] in bins else bins[:1] + words
    want = re_sub("-r[0-9]+$", "", c.spec["version"])
    top = getenv("NIX_BUILD_TOP")
    audit_out = top + "/dlaudit.txt"

    # via qemu's -E when emulated. The audit libc needs surplus static TLS (librustc_driver),
    # taken from every thread's stack: 64K, tokio workers have 2M
    audit = ["LD_AUDIT=" + p.dlaudit, "DLAUDIT_OUT=" + audit_out, "GLIBC_TUNABLES=glibc.rtld.optional_static_tls=0x10000"] if p.dlaudit else []
    if p.emulator:
        audit = [w for e in audit for w in ("-E", e)]

    # empty environment but for HOME (rebar3 crashes without) and the emulator's own
    keep = [l for l in sh_out("env").splitlines() if re_find("^(WINE|QEMU_)", l)]
    shown = " ".join(cmd)

    def run(root):
        argv = ["HOME=" + top] + keep + p.emulator + audit + ["%s/bin/%s%s" % (root, cmd[0], p.ext.exe)] + cmd[1:]

        rm("-f", audit_out)

        # bzip2 --version goes on to compress stdin: stdout can be binary
        r = sh_result("env -i $argv", cwd = "/")
        if r.code != 0 or want not in r.out + r.err:
            fail("version check: `%s` did not print %s (exit %d)\n%s%s" % (shown, want, r.code, r.out, r.err))
        optional = tests.get("dlopen") or []
        missed = [n for n in uniq(read(audit_out).splitlines()) if n not in optional] if exists(audit_out) else []
        if missed:
            fail("version check: `%s` dlopens %s, not in the closure (a missing dependency, or tests.dlopen = [names] if optional)" % (shown, ", ".join(missed)))

    run(out)

    # beside the copy: every store root the build saw, launch (bin/ launchers link to it), and the
    # transitive DLL dirs a PE launcher names (an ELF reaches those through the real store)
    root = top + "/relocated"
    dlls = ["/".join(d.split("/")[:4]) for d in exports_of(out).dllDirs]
    links = uniq(c.roots + [parent(p.launch, 2)] + dlls)
    sh_out("mkdir $root")
    ln("-s", "-f", links, root)
    cp("-r", out, root)
    run(root + "/" + base(out))
    rm("-rf", root)
    note("version", "%s -> %s" % (shown, want))

def _counts(items):
    out = {}
    for i in items:
        out[i] = out.get(i, 0) + 1
    return out

# "jig: cc cached=812/855 (95%) compiled=40 …" from $JIG_LOG (tool, outcome, subject, ms per run)
def _cache_summary():
    log_file = getenv("JIG_LOG")
    if not exists(log_file):
        return

    # `query` (cc -v, -dM, -print-*) is not a build step and stays out of the counts
    runs = [r for r in [l.split("\t") for l in read(log_file).splitlines()] if len(r) > 2 and r[1] != "query"]
    tools = {}
    for r in runs:
        tools.setdefault(r[0], []).append(r)
    parts = []
    for t, rows in tools.items():
        counts = _counts([r[1] for r in rows])
        cached = counts.pop("cached", 0)
        parts.append(" ".join(["%s cached=%d/%d (%d%%)" % (t, cached, len(rows), cached * 100 // len(rows))] + ["%s=%d" % i for i in counts.items()]))
    if parts:
        note("jig", ", ".join(parts))

    # only cc subjects say why ("<source> new-key|inputs-changed:<path>|object-gone")
    for t, rows in tools.items():
        reasons = [r[2].split(" ")[-1] for r in rows if r[1].startswith("compiled") and " " in r[2]]
        if not reasons:
            continue
        note(t + "-misses", " ".join(["%s=%d" % i for i in _counts([r.split(":")[0] for r in reasons]).items()]))
        stale = _counts([r.removeprefix("inputs-changed:") for r in reasons if r.startswith("inputs-changed:")])
        if stale:
            top = sorted(stale.items(), key = lambda i: i[1], reverse = True)[:5]
            note(t + "-stale", ", ".join(["%s ×%d" % i for i in top]))

    # a few of what jig would not cache
    uncached = getenv("JIG_LOG_ARGS")
    for l in read(uncached).splitlines()[:5] if exists(uncached) else []:
        note("uncached", l[:301])
