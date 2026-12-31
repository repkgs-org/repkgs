# Installing a GHC bindist (upstream's for ghc-bootstrap, hadrian's for ghc) into c.out.
load("./implant.star", "implant")

TOOLCHAIN = ["CC=cc", "CXX=c++", "LD=ld", "AR=ar", "RANLIB=ranlib", "STRIP=llvm-strip", "NM=llvm-nm", "OBJDUMP=llvm-objdump", "LLC=llc", "OPT=opt", "LLVMAS=clang"]

# [pattern, replacement] pairs applied to each file in place. Literal unless `regex`: the
# replacements carry sh `$top`/`${1}` that regex mode would read as capture groups
def _rewrite(files, pairs, regex = False):
    for f in files:
        s = read(f)
        for pattern, repl in pairs:
            s = re_sub(pattern, repl, s) if regex else s.replace(pattern, repl)
        write(f, s)

# regular files, no links
def _plain(pattern):
    return [f for f in glob(pattern) if stat(f).kind == "file"]

# the package db leaves gmp, libffi, curses (and Debian's rts libnuma) to an ambient search
# path: name our lib dirs, then recache
def _close_db(c, db):
    for conf, dep in [("ghc-bignum", "gmp"), ("rts", "libffi"), ("rts", "numactl"), ("terminfo", "ncurses")]:
        roots = [d.root for d in c.deps if d.name == dep]
        if roots:
            _rewrite(glob("%s/%s-*.conf" % (db, conf)), [("(?m)^((dynamic-)?library-dirs:)", "${1} %s/lib" % roots[0])], regex = True)
    sh("$ghc_pkg recache", ghc_pkg = c.out + "/bin/ghc-pkg")

# from the unpacked bindist in the current directory
def install(c):
    sh("sh ./configure --prefix=$prefix $TOOLCHAIN", prefix = c.out)
    sh("make install")

    # bin/ wrappers spell out $out: derive it from the script's location (sh builtins, PATH may be empty)
    _rewrite(_plain(c.out + "/bin/*"), [("#!/bin/sh", "#!/bin/sh\ntop=$(cd \"${0%/*}/..\" && pwd)"), (c.out, "$top")])
    _close_db(c, glob(c.out + "/lib/ghc-*/lib/package.conf.d", dirs = True)[0])

# from Debian's unpacked .deb in the current directory, for platforms upstream has no bindist for
def install_deb(c):
    rm("-f", "usr/lib/ghc/lib/package.conf.d")  # a symlink into /var

    # ghc-pkg runs below, before finish: interpreter and RUNPATH now, the stub when finish repeats it
    implant(c, c.src + "/usr")
    mkdir(c.out + "/lib")
    cp("-r", "usr/lib/ghc", c.out + "/lib/ghc")
    cp("-r", "usr/bin", c.out + "/bin")
    lib = c.out + "/lib/ghc/lib"
    cp("-r", "var/lib/ghc/package.conf.d", lib + "/package.conf.d")
    _rewrite(glob(lib + "/package.conf.d/*.conf"), [("/usr/lib/ghc/lib", "${pkgroot}")])

    # Debian's tool names (x86_64-linux-gnu-gcc, /usr/bin/x86_64-linux-gnu-ld, llc-21) -> ours
    _rewrite([lib + "/settings"], [
        ('"[^"]*-gcc"', '"cc"'),
        ('"[^"]*-g\\+\\+"', '"c++"'),
        ('"[^"]*-ld"', '"ld"'),
        ('"[^"]*-ar"', '"ar"'),
        ('"[^"]*-ranlib"', '"ranlib"'),
        ('"(llc|opt)-[0-9]+"', '"$1"'),
        ('"clang-[0-9]+"', '"clang"'),
    ], regex = True)
    _rewrite(_plain(c.out + "/bin/*"), [
        ("#!/bin/bash", "#!/bin/sh\ntop=$(cd \"${0%/*}/..\" && pwd)"),
        ("/usr/lib/ghc", "$top/lib/ghc"),
        ('"/usr/bin"', '"$top/bin"'),
    ])
    _close_db(c, lib + "/package.conf.d")
