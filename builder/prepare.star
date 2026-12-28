# Everything before the first build-system phase: the environment (env.star), the platform, the
# source tree (unpacked and patched, or restored for a tests derivation), and the build `c`
# every later step reads.
load("./core.star", "fix_shebangs", "join", "merge_options", "note", "parent")
load("./env.star", "compiler_caches", "load_env")
load("./exports.star", "dep_closure")

# cross: does the builder's binfmt_misc run target binaries transparently (probe = target ld.so)?
# If not, build systems that support one get the explicit emulator
def _resolve_platform(p):
    transparent = p["cross"] and sh_ok("$probe --version", probe = p["probe"])
    if p["cross"]:
        note("platform", "%s binfmt=%s" % (p["name"], transparent))
    p = p | dict(emulator = [] if transparent else p["emulator"], transparent = transparent, ext = struct(**p["ext"]))
    env = _build_machine_tools(p) | dict(PKGS_EMULATOR = " ".join(p["emulator"]))
    if p["cross"]:
        # qemu-user otherwise hands out guest mappings above 2^48 (mmap hints from V8's code range land
        # there), where a real arm64 process has no addresses and PAC keeps its signature, so signed
        # return addresses stop authenticating. binfmt-registered qemu reads it too
        # The reservation has to fit the *host* address space: with 4-level paging user space ends at
        # 2^47, so 2^48 cannot be mapped at all and qemu dies with "Unable to find a guest_base to
        # satisfy all guest address mapping requirements". Only hosts with 5-level paging (la57) have
        # the room; elsewhere cap at 2^46, which is still below the 2^48 the comment above is about.
        la57 = exists("/proc/cpuinfo") and re_find("(^|\\s)la57(\\s|$)", read("/proc/cpuinfo"))
        env["QEMU_RESERVED_VA"] = "0x1000000000000" if la57 else "0x400000000000"
    if p["os"] == "windows":
        env |= dict(
            WINEPREFIX = getenv("NIX_BUILD_TOP") + "/wine",
            WINEDEBUG = "-all,err+module",
            WINEDLLOVERRIDES = "mscoree,mshtml=",
        )
    setenv(**env)
    return struct(**p)

# The *_FOR_BUILD convention (AX_PROG_CC_FOR_BUILD, glib, meson's native file reads the same
# names through meson.star): build-machine compiler, no target flags, and a pkg-config that finds
# nothing rather than target libraries. cc-rs and pkg-config-rs (build scripts, proc macros)
# read the same per triple as <VAR>_<build triple>
def _build_machine_tools(p):
    if not p["cross"]:
        return dict(CC_FOR_BUILD = "cc", CXX_FOR_BUILD = "c++", CPP_FOR_BUILD = "cc -E", PKG_CONFIG_FOR_BUILD = "pkg-config")
    dir = getenv("NIX_BUILD_TOP") + "/for-build"
    mkdir(dir + "/no-pc")
    pkg_config = dir + "/pkg-config"
    write(pkg_config, "#!/bin/sh\nPKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=%s/no-pc exec pkg-config \"$@\"\n" % dir)
    chmod("+x", pkg_config)
    rs = p["buildRustTriple"].replace("-", "_")
    return {
        "CC_FOR_BUILD": "cc-build",
        "CXX_FOR_BUILD": "c++-build",
        "CPP_FOR_BUILD": "cc-build -E",
        "PKG_CONFIG_FOR_BUILD": pkg_config,
        "CFLAGS_FOR_BUILD": "",
        "CXXFLAGS_FOR_BUILD": "",
        "CPPFLAGS_FOR_BUILD": "",
        "LDFLAGS_FOR_BUILD": "",
        "CC_" + rs: "cc-build",
        "CXX_" + rs: "c++-build",
        "PKG_CONFIG_" + rs: pkg_config,
    }

# sources arrive unpacked (nix/sources.nix). cp -p: the store's uniform mtimes keep generated
# files "newer" than their inputs for make
def _unpack(a, src, njobs):
    note("unpack", a["src"])
    cp("-r", "-p", a["src"] + "/.", src)
    chmod("-R", "u+w", src)
    cd(src)

    # -F0: a hunk whose context does not match is an error, not applied somewhere similar
    for p in a["patches"]:
        note("patch", p)
        sh("patch -p1 -F0 -i $p")
    fix_shebangs(".", njobs)

# tests derivation: the kept source+build tree back at the same absolute paths, so configured
# paths inside it stay valid
def _restore(tree, src):
    note("restore", tree)
    top = getenv("NIX_BUILD_TOP")
    for d in ("source", "build"):
        sh_out("cp -a $tree/$d $top")
        sh_out("chmod -R u+w $top/$d")
    cd(src)

# `systems`: name of each build system in `uses` -> its OPTIONS table. `from_tree`: for the tests
# derivation, restore the package's tree instead of unpacking
def prepare(a, systems, from_tree = None):
    spec = a["spec"] | {bs: merge_options(bs, table, a["spec"].get(bs) or {}) for bs, table in systems.items()}
    top = getenv("NIX_BUILD_TOP")

    # the build installs outside the store, finish moves it (docs/design.md, Relocatable). In the
    # tests derivation $out is the built package and our own output just the log
    out = a["package"] if from_tree else top + "/prefix"
    setenv(PKGS_RESULT = a["outputs"]["out"])

    # 0 is nix for "all of them"
    njobs = int(getenv("NIX_BUILD_CORES", "0")) or cpu_count()
    deps = dep_closure(a["dependencies"])
    load_env(a, struct(**a["platform"]), deps, out)
    platform = _resolve_platform(a["platform"])
    cache = exists(parent(getenv("NIX_STORE")) + "/var/nix/jigd/socket")
    if cache:
        setenv(**compiler_caches())

    src, build = top + "/source", top + "/build"
    mkdir(src)
    mkdir(build)
    if from_tree:
        _restore(from_tree, src)
    else:
        _unpack(a, src, njobs)
    cd(join(src, spec.get("root") or "."))

    # cross tests need transparent binfmt: every harness (libtool wrappers, meson runners, ctest
    # execute_process) execs target binaries somewhere an explicit emulator hook does not reach
    wanted = (spec.get("tests") or {}).get("run") != False
    can_run = not platform.cross or platform.transparent
    if wanted and not can_run and not from_tree:
        note("untested", platform.name + ": no binfmt on this builder")
    return new_build(
        spec,
        list(systems),
        out = out,
        dest = a["outputs"]["out"],
        deps = deps,
        roots = getenv("JIG_STORE_ROOTS").split(" "),
        njobs = njobs,
        src = getenv("PWD"),
        build = build,
        platform = platform,
        testsRun = bool(from_tree or (wanted and can_run)),
        cache = cache,
    )
