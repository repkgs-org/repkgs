load("../core.star", "note", "project_dir", "test_jobs")

# meson setup / compile / test / install.
OPTIONS = {
    "defs": {"default": {}, "doc": "-D options, merged over prefix/libdir/buildtype defaults"},
    "flags": {"default": [], "doc": "extra arguments for meson setup"},
    "skipTests": {"default": [], "doc": "regexes on `meson test --list` names"},
}

def _setup(c):
    pass

# out-of-tree
def _workdir(c):
    return c.build

# a value as it stands in a -D option
def _text(v):
    if type(v) == "bool":
        return "true" if v else "false"
    return str(v)

# machine file values are meson literals: 'str', [list], true, 1. No recursion in Starlark: a
# list holds only plain values
def _literal(v):
    if type(v) == "list":
        return "[%s]" % ", ".join([_plain_literal(e) for e in v])
    return _plain_literal(v)

def _plain_literal(v):
    return "'%s'" % v if type(v) == "string" else _text(v)

def _machine_file(path, sections):
    write(path, "\n\n".join([
        "\n".join(["[%s]" % name] + ["%s = %s" % (k, _literal(v)) for k, v in kv.items()])
        for name, kv in sections.items()
    ]))
    return path

# cross: meson takes machines from files, not the environment. The host (target) machine is our
# cc/c++, the build machine cc-build with a pkg-config that finds nothing, so build-time tools
# never link target libraries. sizeof/alignment go in as properties so cc.sizeof() & co. need
# no exe wrapper; the emulator still serves cc.run()/tests.
def _cross_files(c):
    p = c.platform
    binaries = {"c": "cc", "cpp": "c++", "ar": "llvm-ar", "nm": "llvm-nm", "strip": "llvm-strip", "objcopy": "llvm-objcopy", "pkg-config": "pkg-config", "cmake": "cmake"}
    if p.os == "macos":
        binaries |= dict(objc = "cc", objcpp = "c++")
    if p.emulator:
        binaries |= dict(exe_wrapper = p.emulator)
    host_machine = dict(system = p.osNames["meson"], kernel = p.osNames["mesonKernel"], cpu_family = p.names["meson"], cpu = p.cpu, endian = "little")
    if p.os == "macos":
        host_machine |= dict(subsystem = "macos")
    host = _machine_file(c.build + "/cross.ini", dict(
        binaries = binaries,
        properties = dict(
            needs_exe_wrapper = True,
            sizeof_void_p = 8,
            sizeof_long = 4 if p.os == "windows" else 8,
            sizeof_size_t = 8,
            alignment_void_p = 8,
            alignment_double = 8,
            sys_root = getenv("PKGS_SYSROOT", ""),
            pkg_config_libdir = getenv("PKG_CONFIG_PATH", ""),
        ),
        host_machine = host_machine,
    ))
    native = _machine_file(c.build + "/native.ini", dict(
        binaries = {
            "c": getenv("CC_FOR_BUILD"),
            "cpp": getenv("CXX_FOR_BUILD"),
            "ar": "llvm-ar",
            "strip": "llvm-strip",
            "pkg-config": getenv("PKG_CONFIG_FOR_BUILD"),
        },
    ))
    return ["--cross-file", host, "--native-file", native]

# meson setup with prefix/libdir/buildtype defaults, a generated cross file when cross, then `meson.defs`
def _configure(c):
    o = c.options.meson
    opts = dict(
        prefix = c.out,
        libdir = "lib",
        sbindir = "bin",
        buildtype = "plain",  # cc brings -O2 -g itself
        default_library = "shared",
        wrap_mode = "nodownload",
        auto_features = "disabled",  # nothing found by accident; packages enable what they declare
    ) | o.defs
    cross = _cross_files(c) if c.platform.cross else []
    argv = cross + ["-D%s=%s" % (k, _text(v)) for k, v in opts.items()] + o.flags
    sh("meson setup . $src $argv", src = project_dir(c, "meson"))

# ninja
def _build(c):
    sh("ninja -j$n", n = c.njobs)

# meson test. meson has no exclude flag: every test no meson.skipTests regex matches is named
def _test(c):
    skip = c.options.meson.skipTests
    names = [t for t in sh_out("meson test --list").splitlines() if not any([re_find(s, t) for s in skip])] if skip else []
    if skip and not names:
        note("meson-test", "every test matches meson.skipTests")
        return
    sh("meson test --no-rebuild --print-errorlogs --num-processes $n $names", n = test_jobs(c))

# meson install
def _install(c):
    sh("meson install --no-rebuild")

meson = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    test = _test,
    install = _install,
)
