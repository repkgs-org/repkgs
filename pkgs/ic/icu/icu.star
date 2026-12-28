load("core.star", "base", "edit", "parent", "tool")

# Cross compiling, configure --with-cross-build wants the *build tree* of a native ICU for its
# data tools. The installed native ICU has the same tools in bin/, so a small tree pointing at
# them stands in: bin/ symlinks plus the two config files the data Makefiles include
def cross_buildroot(c):
    native = parent(tool("icupkg"), 2)
    root = getenv("NIX_BUILD_TOP") + "/native-icu"
    for d in ["config", "bin", "lib"]:
        mkdir(root + "/" + d)
    for f in glob(native + "/bin/*"):
        ln("-s", f, root + "/bin/" + base(f))
    write(root + "/config/icucross.mk", "\n".join([
        "CROSS_ICU_VERSION=" + c.spec["version"],
        "TOOLEXEEXT=",
        "TOOLBINDIR=$(cross_buildroot)/bin",
        "TOOLLIBDIR=$(cross_buildroot)/lib",
        "INVOKE=",
        "PKGDATA_INVOKE=",
    ]))

    # empty, so CURR_FULL_DIR stays unset and data/Makefile reads the .res files it just built
    # rather than the native tree's
    write(root + "/config/icucross.inc", "")

# lib/icu/<version>/{Makefile,pkgdata}.inc are for building ICU data packages against this
# install and name the prefix. Make it relative to the including Makefile
def relative_prefix(c):
    def makefile(text):
        text = text.replace("prefix = " + c.out, "prefix = $(abspath $(dir $(lastword $(MAKEFILE_LIST)))../../..)", 1)
        return re_sub("(?m)^SHELL = .*", "SHELL = /bin/sh", text)

    def pkgdata(text):
        text = text.replace("-I%s/include" % c.out, "-I$(prefix)/include")
        text = text.replace("-install_name %s/" % c.out, "-install_name $(prefix)/")
        return text.replace("-rpath,%s/" % c.out, "-rpath,$(prefix)/")

    for f in glob(c.out + "/lib/icu/*/Makefile.inc"):
        edit(f, makefile)
    for f in glob(c.out + "/lib/icu/*/pkgdata.inc"):
        edit(f, pkgdata)
