load("./make.star", "make")

# autoconf configure, then make.star's build/test/install
load("../build-cache.star", cache_key = "key", cache_restore = "restore", cache_store = "store")
load("../core.star", "attrs", "edit", "grep_files", "note", "project_dir")

OPTIONS = {
    "flags": {"default": [], "doc": "extra arguments for configure"},
    "makeFlags": {"default": [], "doc": "arguments for every make invocation (build, test, install)"},
    "configureScript": {"default": "configure", "doc": "configure script relative to the project"},
    "outOfTree": {"default": True, "doc": "configure from a separate build directory"},
    "installFlags": {"default": [], "doc": "arguments for `make install` only"},
    "buildTarget": {"default": [], "doc": "make goals for build (empty: the makefile's default goal)"},
    "testTarget": {"default": ["check"], "doc": "make goals for test"},
    "installTarget": {"default": ["install"], "doc": "make goals for install"},
}

def _workdir(c):
    return c.build if c.options.autotools.outOfTree else project_dir(c, "autotools")

# Fixes newer upstreams ship, applied to the generated copies old tarballs carry. Each entry:
# the name of the files, the text as shipped, its replacement
BACKPORTS = [
    # gnulib gettext.h without NLS: `((void) d, gettext (s))` hides the literal from -Wformat-security
    ("gettext.h", "((void) (Domainname), gettext (Msgid))", "gettext (Msgid)"),
    ("gettext.h", "((void) (Category), dgettext (Domainname, Msgid))", "dgettext (Domainname, Msgid)"),
    # libtool < 2.5 loses compiler-rt's builtins (___chkstk_ms, __divti3) relinking a C++ library
    # -nostdlib: configure keeps only -l/-L words of `$CC -v`, ltmain drops static archive deplibs
    ("configure", "    -L* | -R* | -l*)\n       # Some compilers place", "    -L* | -R* | -l* | */libclang_rt.*.a)\n       # Some compilers place"),
    # config.sub between 2018-05 and 2020-12 validates cpu names and predates loongarch
    ("config.sub", "| riscv | riscv32 | riscv64 \\", "| loongarch32 | loongarch64 | riscv | riscv32 | riscv64 \\"),
    ("ltmain.sh", "\t    # Linking convenience modules into shared libraries is allowed,\n", "\t    case $deplib in */libgcc*.$libext | */libclang_rt*.$libext) deplibs=\"$deplib $deplibs\"; continue ;; esac\n\t    # Linking convenience modules into shared libraries is allowed,\n"),
]

# mtimes kept: a configure newer than the shipped docs has make regenerate them (flex.info: makeinfo)
def _backports(src):
    for name, old, new in BACKPORTS:
        for f in glob("%s/**/%s" % (src, name)):
            if old in read(f):
                mtime = stat(f).mtime
                edit(f, lambda text: text.replace(old, new))
                touch("-d", "@" + mtime, f)

# configure's INSTALL. Some packages record it in installed files (ruby's rbconfig.rb, python's
# sysconfig): the seed's store path there would be a runtime reference, and a bare `install`
# gets ../ prepended per subdirectory by configure. So INSTALL is a copy in the build directory,
# and _unrecord_install_tool rewrites that path to plain `install` in the output afterwards. The
# copy is the seed's static binary, which runs from anywhere
def _install_tool(c):
    return c.build + "/install"

def _unrecord_install_tool(c):
    # grep, not walk and read: the tree can be big
    chmod("-R", "u+rwX", c.out)  # some install -m 0111
    for f in grep_files("-rlFI", _install_tool(c), c.out):
        edit(f, lambda text: text.replace(_install_tool(c), "install"))

# ./configure. Prefix, cache file and INSTALL through the environment (nix/config.site), so
# configure's recorded argv has no build paths
def _configure(c):
    o = c.options.autotools
    script = project_dir(c, "autotools") + "/" + o.configureScript

    # always passed: --build names the build machine, --host the target. Natively they
    # coincide, so configure runs its test programs; when cross they differ and it does not
    flags = ["--host=" + c.platform.gnuTriple, "--build=" + c.platform.buildTriple] + o.flags
    cache = c.build + "/config.cache"
    key = cache_key(c, "autoconf", [script], flags)
    note("config.cache", "restored" if cache_restore(c, key, cache) else "cold")
    _backports(c.src)
    cp(attrs()["seed"] + "/bin/install", _install_tool(c))
    sh("""
        PKGS_PREFIX=$out PKGS_CONFIG_CACHE=$cache INSTALL="$tool -c" $CONFIG_SHELL $script (
            --disable-nls --disable-dependency-tracking --disable-static --enable-shared
            $flags
        )
        """, tool = _install_tool(c))
    cache_store(c, key, cache)
    if not c.platform.posix:
        _stub_gnulib_tests(c, _workdir(c))

# gnulib's own tests: their nanosleep/pthread replacements collide with winpthreads' inline ones
def _stub_gnulib_tests(c, build):
    for dir in ("gnulib-tests", "tests"):
        for mf in glob("%s/%s/Makefile" % (build, dir)):
            if "test-nanosleep" in read(mf):
                write(mf, "all install check clean distclean:\n\t@:\n.PHONY: all install check clean distclean\n")
                note("gnulib-tests", "%s: skipped on %s" % (dir, c.platform.os))

def _build(c):
    o = c.options.autotools
    make.run_build(c, o.makeFlags, o.buildTarget)

def _test(c):
    o = c.options.autotools
    make.run_test(c, o.makeFlags, o.testTarget)

def _install(c):
    o = c.options.autotools
    make.run_install(c, o.makeFlags + o.installFlags, o.installTarget)
    _unrecord_install_tool(c)

autotools = struct(
    OPTIONS = OPTIONS,
    setup = make.setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    test = _test,
    install = _install,
)
