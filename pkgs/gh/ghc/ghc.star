load("build-cache.star", "key", "restore_dir", "store_dir")
load("core.star", "attrs", "base", "dep_root", "note", "tool")
load("ghc-bindist.star", "TOOLCHAIN", install_bindist = "install")

def _hadrian(c, *args):
    cd(c.src)
    exe = sh_out("cabal list-bin --project-dir=$dir $flags exe:hadrian", dir = c.src + "/hadrian", flags = c.options.cabal.flags)
    flavour = "release+no_profiled_libs+split_sections" + ("+debug_info" if c.spec["debug"] else "")
    sh("$exe --directory $src -j$n --docs=none --flavour=$flavour $args", src = c.src, n = c.njobs)

def configure(c):
    cd(c.src)
    libs = []
    for flag, dep, inc in [("ffi", "libffi", "include"), ("gmp", "gmp", "include"), ("curses", "ncurses", "include/ncursesw")]:
        r = dep_root(c, dep, "ghc links it")
        libs += ["--with-%s-includes=%s/%s" % (flag, r, inc), "--with-%s-libraries=%s/lib" % (flag, r)]

    # no automake for autoreconf's aclocal, and AC_PATH_PROG only takes an absolute preset
    flags = ["--prefix=" + c.out, "--with-system-libffi"] + libs + ["GHC=ghc", "AutoreconfCmd=" + tool("autoconf")] + TOOLCHAIN
    sh("sh ./configure $flags")

# _build round-trips through jigd. Not keyed on $out, which changes with every recipe edit and
# only matters from the bindist's configure on
def _key(c):
    a = attrs()
    return key(c, "hadrian/" + base(a["src"]), a["patches"], with_out = False)

def build(c):
    dir = c.src + "/_build"
    note("hadrian-cache", "restored" if restore_dir(c, _key(c), dir) else "cold")
    _hadrian(c, "binary-dist-dir")
    store_dir(c, _key(c), dir)

def install(c):
    cd(glob(c.src + "/_build/bindist/ghc-*", dirs = True)[0])
    install_bindist(c)
