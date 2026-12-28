load("core.star", "dep_root", "edit", "parent", "tools_by_name")

# digits compare as numbers
def _natural(s):
    return [(int(m[0]), "") if m[0].isdigit() else (-1, m[0]) for m in re_find_all("[0-9]+|[^0-9]+", s)]

# perl's Configure is its own script, perl-cross adds cross support on top.
# -Duserelocatableinc: @INC is found relative to the perl binary, so the tree relocates
def configure(c):
    cd(c.src)
    write("config.over", 'osvers="gnulinux"\nmyuname="pkgs"\nmyhostname="pkgs"\ncf_by="pkgs"\ncf_time="1970-01-01"\n')
    z = dep_root(c, "zlib", "Compress::Raw::Zlib links it")
    write("cpan/Compress-Raw-Zlib/config.in", "BUILD_ZLIB = False\nINCLUDE = %s/include\nLIB = %s/lib\nOLD_ZLIB = False\nGZIP_OS_CODE = AUTO_DETECT\nUSE_ZLIB_NG = False\nZLIB_INCLUDE = %s/include\nZLIB_LIB = %s/lib\n" % (z, z, z, z))

    # relocatable @INC starts from $^X, which is argv[0] unless perl can ask the OS. The Linux probe
    # runs `ls -l /proc/self/exe` and looks for "/ls" (ours is .coreutils), the macOS one cannot run
    self_exe = {
        "linux": ["-Dd_procselfexe=define", '-Dprocselfexe="/proc/self/exe"'],
        "macos": ["-Dusensgetexecutablepath=define"],
    }.get(c.platform.os, [])

    # startperl/perlpath: the scripts perl installs name it by PATH, finish's launchers bind them
    common = [
        "-Dprefix=" + c.out,
        "-Dcc=cc",
        "-Uinstallusrbinperl",
        "-Dinstallstyle=lib/perl5",
        "-Duserelocatableinc",
    ] + self_exe + [
        "-Dstartperl=#!/usr/bin/env perl",
        "-Dperlpath=perl",
        "-Dman1dir=%s/share/man/man1" % c.out,
        "-Dman3dir=%s/share/man/man3" % c.out,
        "-Accflags=-D_GNU_SOURCE -fno-strict-aliasing",
    ]
    if c.platform.cross:
        sh("command cp -r $PERL_CROSS/. .")
        sh("patch -p1 -F0 -i $PERL_CROSS_PATCH")

        # perl-cross ships one patchset per perl release. A point release it does not know yet
        # gets the previous one's
        want = "cnf/diffs/perl5-" + c.spec["version"]
        if not exists(want):
            series = re_sub("\\.[0-9]+$", "", c.spec["version"]).replace(".", "\\.")
            found = glob("cnf/diffs/*") + glob("cnf/diffs/*", dirs = True)
            have = sorted([p for p in found if re_find(series, p)], key = _natural)[-1]
            sh("command cp -r $have $want")

        # --sysroot: Errno_pm.PL and h2ph parse the target's C headers from there
        sh(
            "AR=llvm-ar RANLIB=llvm-ranlib READELF=llvm-readelf OBJDUMP=llvm-objdump NM=llvm-nm $CONFIG_SHELL ./configure --target=$target --host-cc=cc-build --sysroot=$PERL_SYSROOT $common",
            target = c.platform.gnuTriple,
        )
    else:
        sh("$CONFIG_SHELL ./Configure -des $common")

# Config.pm and friends record how perl was built: full paths to the seed's tools, the sysroot,
# dependency dirs. Installed, those are store references to things not there at run time.
# Tool paths become bare names, other foreign store paths are dropped
def scrub(c):
    arch = parent(glob(c.out + "/lib/perl5/5.*/*/Config_heavy.pl")[0])

    # RE2 has no lookahead: the own output stands aside while the foreign paths go
    own = "\x01out\x01"
    foreign = "(?:-I|-L|--sysroot=)?/nix/store/[^'\" ]+ ?"

    def change(text):
        text = tools_by_name(text).replace(c.out, own)
        return re_sub(foreign, "", text).replace(own, ".../..")

    # -Duserelocatableinc made every path perl uses `.../..`. Configure still records the literal
    # -Dprefix in config_args and initialinstalllocation (by design, "where it was first
    # installed"): the same notation there
    for f in ["Config.pm", "Config_heavy.pl", "CORE/config.h"]:
        edit(arch + "/" + f, change)
    left = [l for l in read(arch + "/Config_heavy.pl").split("\n") if "/nix/store/" in l and c.out not in l]
    if left:
        fail("Config_heavy.pl still names foreign store paths: " + left[0])
