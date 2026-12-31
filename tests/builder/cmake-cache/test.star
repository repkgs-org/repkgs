# cmake.star internal_entries reads CMakeCache.txt the way cmake writes it (cmCacheManager::OutputKey/OutputValue),
# and configure keys the probe results on cmake's command line
load("checks.star", "done", "expect")
load("systems/cmake.star", "cmake")

# the key that configure asks jigd for, with stand-ins for cmake and jig
def _key(dir, **given):
    options = struct(cmake = struct(**(dict(root = ".", defs = {"A": True}, generator = "Ninja", flags = [], skipTests = []) | given)))
    platform = struct(sysroot = "/sysroot", cross = False, os = "linux", emulator = [])
    cd(dir + "/build")
    cmake.configure(struct(options = options, platform = platform, out = "/out", deps = [], roots = [], src = dir + "/src", build = dir + "/build", testsRun = True, cache = True))
    return read(dir + "/key")

def _test_key():
    dir = mktemp("-d")
    for d in ["bin", "src", "build"]:
        mkdir(dir + "/" + d)
    write(dir + "/src/CMakeLists.txt", "project(x)\n")
    write(dir + "/bin/cmake", "#!%s\n: > CMakeCache.txt\n" % which("sh"))
    write(dir + "/bin/jig", '#!%s\n[ "$2" = put ] || { echo "$3" > %s/key; exit 1; }\n' % (which("sh"), dir))
    sh("chmod +x $dir/bin/cmake $dir/bin/jig")
    setenv(PATH = dir + "/bin:" + getenv("PATH"), PKGS_CC = "{}")
    base = _key(dir)
    expect("equal command lines share a key", _key(dir) == base)
    for given in [dict(defs = {"A": False}), dict(flags = ["--fresh"]), dict(generator = "Unix Makefiles")]:
        expect("another key with %s" % given, _key(dir, **given) != base)

def main():
    cache = """# comment
//help text
FOO:INTERNAL=1
BAR:STRING=not internal
"odd:key":INTERNAL=a=b;c
TRAIL:INTERNAL='v '
P:INTERNAL=/nix/store/x/include;/nix/store/y/include
E:INTERNAL=
""" + "CR:INTERNAL=z\r\n"
    got = cmake.internal_entries(cache)
    values = dict(got)
    expect("only INTERNAL entries", [k for k, _ in got] == ["FOO", "odd:key", "TRAIL", "P", "E", "CR"])
    expect("quoted key with a colon", values["odd:key"] == "a=b;c")
    expect("single quotes around a trailing blank removed", values["TRAIL"] == "v ")
    expect("paths and lists verbatim", values["P"] == "/nix/store/x/include;/nix/store/y/include")
    expect("empty value", values["E"] == "")
    expect("trailing CR dropped", values["CR"] == "z")
    scoped(_test_key)
    done()
