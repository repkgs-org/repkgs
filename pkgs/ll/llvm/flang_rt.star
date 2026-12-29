# bin/{gfortran,flang,fortran} of flang-rt (pkgs/fl/flang-rt, a variant of llvm): jig with a jig.json that
# runs the build machine's `flang` for `target` against cc's sysroot and this runtime
def gfortran(c, toolchain, flang, *target):
    # on windows the static runtime is .static (beside where a DLL's import library would
    # go), flang links -lflang_rt.runtime
    for f in glob(c.out + "/lib/clang/*/lib/*/libflang_rt.runtime.static.a"):
        cp(f, f.replace(".static.a", ".a"))

    # "@/" is jig's own prefix (driver.cc), so the conf survives the move to the store
    rt = glob(c.out + "/lib/clang/*/lib/*", dirs = True)[0].replace(c.out, "@")
    finclude = glob(c.out + "/lib/clang/*/finclude/flang/*", dirs = True)[0].replace(c.out, "@")
    fflags = ["-B%s/bin" % toolchain] + list(target)
    fflags += ["-resource-dir=%s/lib/clang" % c.platform.sysroot, "-rtlib=compiler-rt", "-fintrinsic-modules-path", finclude, "-L" + rt]
    conf = from_json(read(toolchain + "/etc/jig.json"))
    conf = {k: v for k, v in conf.items() if k not in ("flags", "cxxflags", "prefix-map")}
    mkdir(c.out + "/bin")
    mkdir(c.out + "/etc")
    write(c.out + "/etc/jig.json", to_json(conf | {"fc": flang, "fflags": fflags}, indent = 2))
    sh("cp $toolchain/etc/roots $out/etc/")
    sh("cp $toolchain/bin/jig $out/bin/")
    for n in ["gfortran", "flang", "fortran"]:
        sh("ln -s jig $out/bin/$n")
