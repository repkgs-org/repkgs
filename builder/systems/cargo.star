load("../core.star", "install_bins", "note", "parent", "project_dir", "test_jobs", "tool", "tool_root")
load("../exports.star", "exports_of")
load("../sys-libs.star", sys_check = "check", sys_env_for = "env_for")

# cargo build/test/install, offline against a vendored registry snapshot. rustc goes through jig's cache.
OPTIONS = {
    "features": {"default": [], "doc": "--features"},
    "noDefaultFeatures": {"default": False, "doc": "--no-default-features"},
    "flags": {"default": [], "doc": "extra arguments for cargo build and cargo test"},
    "skipTests": {"default": [], "doc": "cargo test --skip filters (substring of the test path)"},
    "cratePatches": {"default": {}, "doc": "crate name -> patches applied to its vendored copy (-p1 inside the crate)"},
}

# features and `cargo.flags`, for build and test alike
def _args(o):
    out = []
    if o.noDefaultFeatures:
        out.append("--no-default-features")
    if o.features:
        out.append("--features=" + ",".join(o.features))
    return out + o.flags

# CARGO_HOME + config.toml (vendored registry, offline, linker=cc), path remaps
def _setup(c):
    o = c.options.cargo
    vendor = o.deps if not o.cratePatches else _patched_vendor(c, o.deps, o.cratePatches)
    sys_check(project_dir(c, "cargo"), c.spec["sys"])
    _configure(c, vendor, c.build + "/cargo-home")

# Also used for a cargo run inside another build system (pyapp's Rust sdists). `vendor` is None
# when the source vendors its own crates, `home` becomes CARGO_HOME
def _configure(c, vendor, home):
    setenv(CARGO_HOME = home, CARGO_TARGET_DIR = c.build + "/target", RUSTC = tool("rustc"))
    mkdir(home)
    host = [l.removeprefix("host: ") for l in sh_out("rustc -vV").splitlines() if l.startswith("host: ")][0]
    target = c.platform.rustTriple
    setenv(CARGO_BUILD_TARGET = target)

    # -sys crates: link our libraries (builder/sys-libs.star). pkg-config, their usual probe,
    # refuses to answer under --target without ALLOW_CROSS
    sys = sys_env_for("cargo", c.deps)
    setenv(**(dict(PKG_CONFIG_ALLOW_CROSS = "1") | sys))
    if sys:
        note("sys-libs", " ".join(sys.keys()))

    # bindgen asks a clang executable for its include dirs: ours, not a bare one found on PATH
    setenv(CLANG_PATH = tool("cc"))

    # cross: the toolchain carries std for the build machine only, the target's is <toolchain>-std
    # (cargo.tools): one sysroot of symlinks over both
    sysroot = []
    if c.platform.cross:
        s = c.build + "/rust-sysroot"
        toolchain = parent(tool("rustc"), 2)
        std = tool_root(exports_of(toolchain).name + "-std")
        libs = s + "/lib/rustlib/"
        mkdir(libs)
        sh("ln -s $toolchain/lib/rustlib/* $libs")
        sh("ln -s $std/lib/rustlib/$target $libs")
        sysroot = ["--sysroot=" + s]

    # rustflags in config (RUSTFLAGS from the environment would replace them): panic strings embed
    # source paths, map build tree, cargo home and vendor dir away. Frame pointers like the C side
    # `deps` None: the source vendors (or has no) dependencies. An empty FROM would match every path
    remap = ["--remap-path-prefix=%s=%s" % (f, to) for to, f in [("/src", c.src), ("/cargo", home), ("/vendor", vendor)] if f != None]
    rustflags = remap + ["-Cforce-frame-pointers=yes"] + sysroot
    config = {} if vendor == None else {"source": {"crates-io": {"replace-with": "vendored"}, "vendored": {"directory": vendor}}}

    # host first: natively it is the target and cc wins
    targets = {host: dict(linker = getenv("CC_FOR_BUILD"), rustflags = rustflags)}
    targets[target] = dict(linker = "cc", rustflags = rustflags)
    config |= dict(net = dict(offline = True), build = dict(jobs = c.njobs), target = targets)
    write(home + "/config.toml", to_toml(config))
    unsetenv("RUSTFLAGS")

# the vendor dir with the named crates copied out and patched, the rest symlinked
def _patched_vendor(c, deps, patches):
    dir = c.build + "/vendor"
    mkdir(dir)
    names = sh_out("ls $deps").splitlines()
    for n in names:
        sh("ln -s $deps/$n $dir/$n")
    for crate, files in patches.items():
        hits = [n for n in names if (re_find("^(.+)-\\d[^-]*$", n) or (n, ""))[1] == crate]
        if not hits:
            fail("cargo.cratePatches: no vendored crate " + crate)
        for n in hits:
            sh("rm $dir/$n")
            sh("cp -r $deps/$n $dir/$n")
            sh("chmod -R u+w $dir/$n")
            for f in files:
                note("patch", "%s: %s" % (n, f))
                sh("patch -d $dir/$n -p1 -F0 -i $f")
    return dir

def _workdir(c):
    return project_dir(c, "cargo")

# cargo build --release
def _build(c):
    sh("cargo build --release --offline $args", args = _args(c.options.cargo))

# cargo test --release, tests.parallel as --test-threads, cargo.skipTests as --skip filters
def _test(c):
    o = c.options.cargo
    skips = [a for s in o.skipTests for a in ["--skip", s]]
    argv = _args(o) + ["--", "--test-threads", test_jobs(c)] + skips
    sh("cargo test --release --offline $argv")

# the executables cargo built -> $out/bin (those in `bin` when the spec names some), as go does
def _install(c):
    # with CARGO_BUILD_TARGET set cargo always builds into target/<triple>/
    release = "%s/%s/release" % (getenv("CARGO_TARGET_DIR"), getenv("CARGO_BUILD_TARGET"))

    # cargo's own files there: lib*.rlib/.so/.d and .cargo-lock; the rest are the [[bin]] targets
    built = [
        f.rpartition("/")[2]
        for f in glob(release + "/*")
        if stat(f).kind == "file" and not re_find("^lib|\\.(d|rlib|pdb)$|^\\.", f.rpartition("/")[2])
    ]
    exe, bins = c.platform.ext.exe, c.spec.get("bin")
    install_bins(c, release, *[b for b in built if bins == None or b.removesuffix(exe) in bins])

cargo = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    test = _test,
    install = _install,
)
