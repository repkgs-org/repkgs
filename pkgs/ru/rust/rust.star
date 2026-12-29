# rust's own phases: bootstrap.toml for x.py, then build and install through it
load("core.star", "dep_root", "parent", "tool", "tool_root")
load("sys-libs.star", "check_names", "env_for", "wanted")

# fix_shebangs edited vendored scripts: keep the crate checksums, drop the per-file ones
def _vendor_checksums():
    for f in glob("vendor/*/.cargo-checksum.json"):
        write(f, to_json(from_json(read(f)) | {"files": {}}))

# std for these needs no libc or linker, so it ships with the compiler (as in nixpkgs)
FREESTANDING = ["wasm32-unknown-unknown", "wasm32v1-none", "bpfel-unknown-none", "bpfeb-unknown-none"]

def _host():
    return re_find("(?m)^host: (.*)$", sh_out("rustc -vV"))[1]

# x.py reads bootstrap.toml: our llvm, the rust-bootstrap binaries as stage0, one host triple.
# What cargo.star sets for the [pin] sys libraries stays for x.py's cargo runs
def configure(c):
    # x.py drives cargo itself, so cargo.star never runs and nothing checks [pin] sys: a crate
    # linking a library it does not name becomes an undeclared dependency, found only by the
    # import check on windows. cargo is its own workspace, and the only one naming libssh2-sys
    names = {n: None for dir in [c.src, c.src + "/src/tools/cargo"] for n in wanted(dir)}
    check_names(sorted(names), c.spec.get("sys"), "rehash")
    setenv(**({"PKG_CONFIG_ALLOW_CROSS": "1"} | env_for("cargo", c.deps)))
    _vendor_checksums()
    triple = c.platform.rustTriple
    rb = parent(tool("rustc"), 2)  # rust-bootstrap, a build tool
    host = _host()
    target = {triple: {
        "llvm-config": _llvm_config(c),
        "cc": tool("cc"),
        "cxx": tool("c++"),
        "linker": tool("cc"),
        "ar": tool("ar"),
        "ranlib": tool("ranlib"),
        "crt-static": False,
    }}
    target |= _host_target(c, host, llvm = True)

    # rust#132802: optimized builtins for wasm want a wasm C toolchain
    target |= {t: {"optimized-compiler-builtins": False, "profiler": False} for t in FREESTANDING}
    write("bootstrap.toml", to_toml({
        "change-id": "ignore",
        "profile": "dist",
        # use-libcxx: rustc_llvm links -lstdc++ otherwise, this toolchain has libc++ only
        "llvm": {"link-shared": True, "download-ci-llvm": False, "use-libcxx": True},
        "build": {
            "build": host,
            "host": [triple],
            "target": [triple] + FREESTANDING,
            "rustc": rb + "/bin/rustc",
            "cargo": rb + "/bin/cargo",
            "docs": False,
            "extended": True,
            "tools": ["cargo", "clippy", "rustfmt", "rustdoc", "rust-analyzer-proc-macro-srv"],
            "vendor": True,
            "locked-deps": True,
            "build-dir": c.build,
            "jobs": c.njobs,
            "optimized-compiler-builtins": False,
            "description": "repkgs",  # `rustc --version` names its builder
        },
        "install": {"prefix": c.out, "sysconfdir": "etc"},
        "rust": {
            "channel": "stable",
            # dist has line tables for std only. 1 = line tables for compiler and tools too, full
            # DWARF (2) would be gigabytes
            "debuginfo-level": 1 if c.spec["debug"] else 0,
            "remap-debuginfo": True,
            "frame-pointers": True,
            "lld": False,
            "llvm-tools": False,
            "llvm-bitcode-linker": False,
            "codegen-backends": ["llvm"],
            "codegen-tests": False,  # want FileCheck, which our llvm does not install
        },
        "target": target,
        # include-mingw-linker would copy gcc/ld and libunwind.dll beside rustc.exe: the launcher finds it
        "dist": {"compression-formats": ["gz"], "src-tarball": False, "include-mingw-linker": False},
    }))

def build(c):
    # the full path, as in python.star: x.py runs sys.executable again
    sh("$py x.py build --stage 2", py = tool("python3"))

def install(c):
    sh("$py x.py install", py = tool("python3"))

    # rust-installer bookkeeping, install.log carries a timestamp
    for name in ["install.log", "uninstall.sh", "manifest-*", "components", "rust-installer-version"]:
        rm("-f", glob("%s/lib/rustlib/%s" % (c.out, name)))

# a cross llvm's own llvm-config is a target binary, host/llvm-config runs here (llvm/package.nix)
def _llvm_config(c):
    return dep_root(c, "llvm22", "libLLVM") + ("/host" if c.platform.cross else "/bin") + "/llvm-config"

# cross: the build machine's stage tools and build scripts link with its cc (and the stage1
# rustc with its libLLVM)
def _host_target(c, host, llvm = False):
    if not c.platform.cross:
        return {}
    cc = tool(getenv("CC_FOR_BUILD"))
    tools = {"cc": cc, "cxx": tool(getenv("CXX_FOR_BUILD")), "linker": cc, "ar": tool("llvm-ar")}
    if llvm:
        tools["llvm-config"] = tool_root("llvm22") + "/bin/llvm-config"
    return {host: tools}

# rust-std: the installed rust as stage0, std for the target only, linked with the target cc
def std_configure(c):
    _vendor_checksums()
    host = _host()
    triple = c.platform.rustTriple
    rust = parent(tool("rustc"), 2)
    write("bootstrap.toml", to_toml({
        "change-id": "ignore",
        "profile": "dist",
        "build": {
            "build": host,
            "host": [],
            "target": [triple],
            "rustc": rust + "/bin/rustc",
            "cargo": rust + "/bin/cargo",
            "local-rebuild": True,
            "docs": False,
            "vendor": True,
            "locked-deps": True,
            "build-dir": c.build,
            "jobs": c.njobs,
            "optimized-compiler-builtins": False,
        },
        "install": {"prefix": c.out, "sysconfdir": "etc"},
        "rust": {
            "channel": "stable",
            "debuginfo-level-std": 1 if c.spec["debug"] else 0,
            "remap-debuginfo": True,
            "frame-pointers": True,
            "lld": False,
            "llvm-tools": False,
        },
        "llvm": {"download-ci-llvm": False},
        "target": {triple: {
            "cc": tool("cc"),
            "cxx": tool("c++"),
            "linker": tool("cc"),
            "ar": tool("llvm-ar"),
            "ranlib": tool("llvm-ranlib"),
            "crt-static": False,
        }} | _host_target(c, host),
        "dist": {"compression-formats": ["gz"], "src-tarball": False},
    }))

def std_build(c):
    sh("$py x.py build --stage 0 library", py = tool("python3"))

def std_install(c):
    # x.py install has no stage 0 path. bootstrap only recognises cargo's old target/deps layout,
    # so with the current one the stage0 sysroot gets self-contained/ and nothing else: take that,
    # and the hashed rlibs (metadata split into .rmeta) from where cargo now puts them
    host = _host()
    triple = c.platform.rustTriple
    lib = "lib/rustlib/%s/lib" % triple
    to = c.out + "/" + lib
    mkdir(parent(to))
    cp("-r", "%s/%s/stage0-sysroot/%s" % (c.build, host, lib), to)
    for ext in ["rlib", "rmeta", "so"]:
        for f in glob("%s/%s/stage0-std/%s/dist/build/*/*/out/*.%s" % (c.build, host, triple, ext)):
            cp(f, to + "/")

    # natively x.py builds nothing and the sysroot copy above is already the whole std
    if not glob(to + "/*.rlib"):
        fail("rust.std_install: no %s rlibs" % triple)
