# The process environment every build step inherits. Each function returns a dict, `load_env`
# sets them in order: sandbox dirs, reproducibility pins, the toolchain's view of the
# dependencies, default flags, then the build tools' and the spec's own `env` on top.
load("./core.star", "base", "parent", "uniq")
load("./exports.star", "dep_dirs", "exports_of")
load("./hardening.star", "enabled_flags")

# writable HOME and XDG dirs for tools with per-user caches (npm, pnpm, bun, luarocks, gem),
# TMPDIR inside the build, CI=true and TERM=dumb so nothing prompts or redraws a status line (the
# builder's stdout is a pty: ninja would overwrite instead of logging each step)
def _sandbox_dirs(a, out):
    top = getenv("NIX_BUILD_TOP")
    home = top + "/home"
    mkdir(home)
    return dict(
        PATH = ":".join([d + "/bin" for d in a["buildDependencies"]]),
        HOME = home,
        XDG_CACHE_HOME = home + "/.cache",
        XDG_DATA_HOME = home + "/.local/share",
        XDG_CONFIG_HOME = home + "/.config",
        TMPDIR = top,
        CI = "true",
        TERM = "dumb",
        out = out,
    )

# no wall clock, locale, timezone or hash randomisation in outputs. 1980-01-01 is the earliest
# mtime ZIP archives (wheels, jars) can store. clang derives __DATE__ from SOURCE_DATE_EPOCH
def _reproducible(a):
    return dict(
        SOURCE_DATE_EPOCH = "315532800",
        TZ = "UTC",
        LC_ALL = "C.UTF-8",
        ZERO_AR_DATE = "1",
        PERL_HASH_SEED = "0",
        PYTHONHASHSEED = "0",
        KBUILD_BUILD_TIMESTAMP = "@315532800",
        KBUILD_BUILD_USER = "pkgs",
        KBUILD_BUILD_HOST = "pkgs",
        CONFIG_SITE = a["CONFIG_SITE"],
    )

# every store dir this build reads from: the dependency closure (lock trees included), build
# tools, and what the toolchain lists in its etc/roots (sysroot, seed headers). jig maps masked
# manifest paths back to files through exactly this list
def _store_roots(a, deps):
    cc = which("cc")
    roots = read(parent(cc, 2) + "/etc/roots").split(" ") if cc else []
    return uniq([d.root for d in deps] + a["buildDependencies"] + [r for r in roots if r])

# how compilers and build systems find the dependencies, and what jig needs for its cache keys:
# content identity (a rebuilt but identical dependency still hits), the store roots masked
# header names map back to, and a prefix map so no build or store path lands in DWARF/__FILE__
def _toolchain(a, deps):
    top = getenv("NIX_BUILD_TOP")
    mask = lambda p, under: "%s=/%s/%s" % (p, under, base(p)[33:])
    return dict(
        CC = "cc",
        CXX = "c++",
        AR = "llvm-ar",
        RANLIB = "llvm-ranlib",
        NM = "llvm-nm",
        STRIP = "llvm-strip",
        PKG_CONFIG_PATH = ":".join(dep_dirs(deps, "pkgconfigDirs")),
        CMAKE_PREFIX_PATH = ";".join([d.root for d in deps]),
        ACLOCAL_PATH = ":".join(dep_dirs(deps, "aclocalDirs")),
        JIG_LOG = top + "/jig.log",
        JIG_LOG_ARGS = top + "/jig-uncached.log",
        JIG_STORE_IDENTITY = "content",
        JIG_STORE_ROOTS = " ".join(_store_roots(a, deps)),
        PKGS_PREFIX_MAP = ":".join(
            [top + "=/build"] + [mask(d.root, "deps") for d in deps] + [mask(d, "tools") for d in a["buildDependencies"]],
        ),
    )

# $PKGS_CC: what jig adds to every target cc command line (dependency dirs, defaults, hardening,
# the package's cc.*flags), keyed by toolchain root so cc-build gets none of it. Not CFLAGS:
# a Makefile that sets CFLAGS must not lose them
def _package_cc(a, platform, deps):
    cc = a["spec"].get("cc") or {}
    h = enabled_flags(platform, cc)

    # spec.debug for cc and for cargo's release profile
    debug = a["spec"]["debug"]

    # dependency dirs as -isystem and trailing -L: searched after the project's own, like /usr would be
    flags = dict(
        cflags = ["-isystem" + d for d in dep_dirs(deps, "includeDirs")] +
                 ["-O2", "-g" if debug else "-g0", "-fno-omit-frame-pointer", "-mno-omit-leaf-frame-pointer"] +
                 h["cflags"] + (cc.get("cflags") or []),
        cxxflags = h["cxxflags"] + (cc.get("cxxflags") or []),
        ldflags = ["-L" + d for d in dep_dirs(deps, "libDirs")] + h["ldflags"] + (cc.get("ldflags") or []),
    )
    root = parent(realpath(which("cc")), 2)
    return dict(
        PKGS_CC = to_json({root: flags}),
        CARGO_PROFILE_RELEASE_DEBUG = "full" if debug else "none",
        CARGO_PROFILE_RELEASE_STRIP = "none",
    )

# rustc and go go through jig only when the environment says so, and more than their own build
# system runs them (maturin from pyapp, cargo from napi-rs npm packages, `go build` from
# Makefiles), so this is decided here for every build. RUSTC is absolute so the cache key names
# the toolchain. Incremental artefacts are not cacheable
def compiler_caches():
    env = {}
    if which("rustc"):
        env |= dict(RUSTC = which("rustc"), RUSTC_WRAPPER = which("rustcwrap"), CARGO_INCREMENTAL = "0")
    if which("go"):
        env |= dict(GOCACHEPROG = which("gocacheprog"))
    return env

def load_env(a, platform, deps, out):
    setenv(**_sandbox_dirs(a, out))
    setenv(**_reproducible(a))
    setenv(**_toolchain(a, deps))
    setenv(**_package_cc(a, platform, deps))

    # exported env is for what runs during the build: from build tools, not target dependencies
    for d in a["buildDependencies"]:
        setenv(**exports_of(d).env)
    setenv(**(a["spec"].get("env") or {}))
