# configure.py needs python, python needs zlib (a cmake package) → cycle, so the source list
# is ours: src/*.cc minus tests, benchmarks, re2c inputs, the python browse tool and the other
# OS's port. Windows also wants the bundled getopt.
def build(c):
    windows = c.platform.os == "windows"

    other_port = "-posix.cc" if windows else "-win32.cc"
    excluded = ("_test.cc", "_perftest.cc", "_bench.cc", ".in.cc")
    cxx_srcs = [
        f
        for f in glob(c.src + "/src/*.cc")
        if not (f.endswith(excluded) or f.endswith(other_port) or f.rpartition("/")[2] in ("test.cc", "browse.cc"))
    ]
    c_srcs = [c.src + "/src/getopt.c"] if windows else []

    flags = ["-O2", "-DNDEBUG", "-fvisibility=hidden", "-Wno-deprecated", "-DNINJA_PYTHON=\"python3\""]
    if windows:
        flags += ["-DNOMINMAX", "-D_CRT_SECURE_NO_WARNINGS"]

    cd(c.build)
    obj = lambda src: src.rpartition("/")[2].rpartition(".")[0] + ".o"
    par(lambda s: sh("c++ $flags -c $s -o $o", o = obj(s)), cxx_srcs, jobs = int(c.njobs))
    for s in c_srcs:
        sh("cc $flags -c $s -o $o", o = obj(s))
    sh("c++ $objs -o ninja$exe", exe = c.platform.ext.exe, objs = [obj(s) for s in cxx_srcs + c_srcs])
