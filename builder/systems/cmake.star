load("../build-cache.star", cache_key = "key", cache_restore = "restore", cache_store = "store")
load("../core.star", "note", "project_dir", "test_jobs")

_SYSROOT_LIBS = beside("sysroot-libs.cmake")

# cmake configure / build / ctest / install with Ninja
OPTIONS = {
    "defs": {"default": {}, "doc": "-D cache entries. true/false render ON/OFF, packages their store path"},
    "generator": {"default": "Ninja", "doc": "cmake -G"},
    "flags": {"default": [], "doc": "extra arguments for cmake at configure time"},
    "skipTests": {"default": [], "doc": "ctest -E regexes"},
}

# -D values: bools as ON/OFF, everything else as written
def _render(v):
    if type(v) == "bool":
        return "ON" if v else "OFF"
    return str(v)

def _setup(c):
    pass

# out-of-tree
def _workdir(c):
    return c.build

# cmake -G Ninja with prefix/libdir/prefix-path/shared/testing defaults, cross system + emulator, then `cmake.defs`
def _configure(c):
    o, p = c.options.cmake, c.platform
    defs = dict(
        CMAKE_INSTALL_PREFIX = c.out,
        CMAKE_BUILD_TYPE = "Release",
        CMAKE_INSTALL_LIBDIR = "lib",
        CMAKE_INSTALL_SBINDIR = "bin",
        # GNUInstallDirs would set these, but a project may include it only under if(UNIX) and
        # still interpolate them: empty, "${CMAKE_INSTALL_INCLUDEDIR}/foo" installs to /foo, and
        # a RUNTIME DESTINATION lands beside the prefix root where nothing looks for a DLL
        CMAKE_INSTALL_INCLUDEDIR = "include",
        CMAKE_INSTALL_BINDIR = "bin",
        CMAKE_PREFIX_PATH = ";".join([d.root for d in c.deps]),
        CMAKE_SYSTEM_PREFIX_PATH = p.sysroot,
        # find_library results inside the sysroot become -l / -framework
        CMAKE_PROJECT_TOP_LEVEL_INCLUDES = _SYSROOT_LIBS,
        PKGS_SYSROOT = p.sysroot,
        BUILD_SHARED_LIBS = True,
        BUILD_TESTING = c.testsRun,
    )
    if p.cross:
        defs |= dict(CMAKE_SYSTEM_NAME = p.osNames["cmake"], CMAKE_SYSTEM_PROCESSOR = p.cpu)

        # setting CMAKE_SYSTEM_NAME by hand leaves this empty, and projects derive _WIN32_WINNT from it (zeromq)
        if p.os == "windows":
            defs |= dict(CMAKE_SYSTEM_VERSION = "10.0")

    # Darwin.cmake finds usr/ and the frameworks from this
    if p.os == "macos":
        defs |= dict(CMAKE_OSX_SYSROOT = p.sysroot)
    if p.emulator:
        defs |= dict(CMAKE_CROSSCOMPILING_EMULATOR = ";".join(p.emulator))
    defs |= o.defs
    srcdir = project_dir(c, "cmake")

    # build cache: CMakeCache.txt's INTERNAL entries (check_*, try_compile, pkg_check_modules) become
    # the next same-key build's initial cache. The key pins sources, flags, dependencies and prefix,
    # so they are carried whole, paths included
    args = ["-D%s=%s" % (k, _render(v)) for k, v in defs.items()] + o.flags

    # _SYSROOT_LIBS counts with its content: its path changes with each edit in builder/
    scripts = glob(srcdir + "/**/CMakeLists.txt") + glob(srcdir + "/**/*.cmake") + [_SYSROOT_LIBS]
    key = cache_key(c, "cmake", scripts, [o.generator] + [a.replace(_SYSROOT_LIBS, "") for a in args])
    init = c.build + "/probe-init.cmake"
    had = cache_restore(c, key, init)
    note("cmake-probes", "restored" if had else "cold")
    argv = ["-G", o.generator] + (["-C", init] if had else []) + args
    sh("cmake -S $srcdir -B . $argv")
    if not had:
        # not cmake's own: those follow from our -D flags and toolchain file
        entries = [
            "set([[%s]] [==[%s]==] CACHE INTERNAL \"\")" % (k, v)
            for k, v in _internal_entries(read("CMakeCache.txt"))
            if not k.startswith("CMAKE_") and not re_find("-(ADVANCED|STRINGS|MODIFIED)$", k)
        ]
        write(init, "\n".join(entries))
        cache_store(c, key, init)

# cmake --build
def _build(c):
    sh("cmake --build . -j$n", n = c.njobs)

# ctest, tests.parallel as -j, cmake.skipTests joined into one -E regex
def _test(c):
    skip = c.options.cmake.skipTests
    exclude = ["-E", "|".join(skip)] if skip else []
    sh("ctest --output-on-failure -j $n $exclude", n = test_jobs(c))

# cmake --install
def _install(c):
    sh("cmake --install .")

# the INTERNAL entries of a CMakeCache.txt as (key, value), parsed as cmState::ParseCacheEntry does
# (`"key":` when the key has a colon, trailing blanks dropped, 'quoted ' values unwrapped)
def _internal_entries(text):
    out = []
    for l in text.splitlines():
        m = re_find('^(?:"([^"]*)"|([^=:]*)):([^=]*)=(.*[^\\r\\t ]|[\\r\\t ]*)[\\r\\t ]*$', l)
        if m and m[3] == "INTERNAL":
            v = m[4]
            out.append((m[2] or m[1], v[1:-1] if re_find("^'.*'$", v) else v))
    return out

cmake = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    test = _test,
    install = _install,
    internal_entries = _internal_entries,
)
