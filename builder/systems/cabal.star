load("../core.star", "base", "note", "parent", "project_dir", "tool")
load("../sys-libs.star", "check_names", "wanted_for")

# cabal v2-build against the set's shared hackage repository (locks/hackage.toml), with
# ghc-bootstrap. Dependencies are cached per unit: cabal's unit-id already hashes source, flags,
# compiler version and the dependency closure, the key adds the ghc build, so a unit built
# once on this host (by any package) is fetched from jigd instead of compiled. The store
# directory is the same fixed path in every sandbox so the paths inside cached units agree.
OPTIONS = {
    "flags": {"default": [], "doc": "extra arguments for every cabal subcommand (--flags=…, --allow-newer)"},
    "exes": {"default": [], "doc": "exe components to build and install"},
    "project": {"default": "", "doc": "extra cabal.project text (allow-newer:, constraints:)"},
}

_STORE = "/build/cabal-store"

# cabal's storeDirectory: <store>/<ghc --info "Project Unit Id">
def _unit_dir():
    return getenv("CABAL_UNITS")

# CABAL_DIR with config: no hackage, the set as file+noindex repository, fixed store dir
def _setup(c):
    o = c.options.cabal

    # cabal writes its index cache into a noindex repository's directory: a writable one of symlinks
    repo = c.build + "/repo"
    mkdir(repo)
    ln("-s", glob(o.deps + "/*.tar.gz") + glob(o.deps + "/*.cabal"), repo)
    unit_id = re_find('"Project Unit Id","([^"]+)"', sh_out("ghc --info"))[1]
    setenv(CABAL_DIR = c.build + "/cabal", CABAL_UNITS = _STORE + "/" + unit_id, CABAL_UNIT_KEY = "hs:" + base(parent(tool("ghc"), 2)))
    mkdir(getenv("CABAL_DIR"))
    mkdir(_unit_dir() + "/package.db")

    # ghc refuses a package.db directory without package.cache
    sh("ghc-pkg recache --package-db=$db", db = _unit_dir() + "/package.db")

    # `semaphore`: cabal passes -jsem to ghc itself, outside the ghc-options that unit ids hash.
    # jsem (pkgs/js/jsem) feeds it from jigd's slots
    ghc = c.build + "/ghc"
    write(ghc, "#!%s\nexec %s %s \"$@\"\n" % (tool("sh"), tool("jsem"), tool("ghc")))
    chmod("+x", ghc)
    write(getenv("CABAL_DIR") + "/config", """repository local
  url: file+noindex://%s
store-dir: %s
jobs: %d
semaphore: True
with-compiler: %s
with-hc-pkg: %s
""" % (repo, _STORE, c.njobs, ghc, tool("ghc-pkg")))
    write("cabal.project.local", "program-locations\n  gcc-location: %s\npackage *\n  split-sections: True\n%s%s" % (
        tool("cc"),
        "  ghc-options: -g\n" if c.spec["debug"] else "",
        o.project,
    ))

def _workdir(c):
    return project_dir(c, "cabal")

# `cabal.flags` ("--flags=…", "--allow-newer", …) go to every cabal subcommand: build, test and list-bin must agree
def _targets(o):
    return o.flags + ["exe:" + e for e in o.exes]

# dependency units of the build plan
def _plan():
    plan = from_json(read(glob("dist-newstyle/cache/plan.json")[0]))["install-plan"]
    return [p for p in plan if p["type"] == "configured" and p.get("style") == "global"]

# cached units -> the store, before cabal builds
def _restore(c):
    units = [p["id"] for p in _plan()]

    def one(id):
        tar = "%s/%s.tar.zst" % (c.build, id)
        if not sh_ok("jig cache get $key $tar", key = "%s/%s" % (getenv("CABAL_UNIT_KEY"), id)):
            return None
        sh("bsdtar -xf $tar -C $dir", dir = _unit_dir())
        rm(tar)
        return id

    got = [id for id in par(one, units, jobs = c.njobs) if id != None]
    sh("ghc-pkg recache --package-db=$db", db = _unit_dir() + "/package.db")
    note("cabal", "%d/%d units cached" % (len(got), len(units)))

# what the store has (`files`: not only directories), without names with a dot at the start
def _stored(files):
    found = glob(_unit_dir() + "/*", dirs = True) + (glob(_unit_dir() + "/*") if files else [])
    return [base(p) for p in found if not base(p).startswith(".")]

# units cabal built this run -> the cache. Executable units (alex, happy: build tools of other
# packages) have no package.db entry, just bin/
def _save_units(c, before):
    new = [n for n in _stored(False) if n not in ("package.db", "incoming") and n not in before]

    def one(id):
        tar = "%s/%s.tar.zst" % (c.build, id)
        conf = [f for f in ["package.db/%s.conf" % id] if exists(_unit_dir() + "/" + f)]
        sh("bsdtar -c --zstd -f $tar -C $dir $id $conf", dir = _unit_dir())

        # a unit that is not stored is built again next time
        sh_ok("jig cache put $key $tar", key = "%s/%s" % (getenv("CABAL_UNIT_KEY"), id))
        rm(tar)

    par(one, new, jobs = c.njobs)
    note("cabal", "%d units stored" % len(new))

# plan, restore cached units, cabal build, store new units
def _build(c):
    o = c.options.cabal
    sh("cabal build --dry-run $targets", targets = _targets(o))

    # hackage packages that bind a C library need it among dependencies ([pin] sys, sys-libs.star)
    check_names(wanted_for("hackage", [p["pkg-name"] for p in _plan()]), c.spec.get("sys"), "lock")
    if c.cache:
        _restore(c)
    before = _stored(True)
    sh("cabal build $targets", targets = _targets(o))
    if c.cache:
        _save_units(c, before)

def _test(c):
    o = c.options.cabal

    # cabal test errors out (Cabal-7043) when the package declares no test-suite, executable-only packages often do not
    cabals = [f for f in glob("**/*.cabal") if not f.startswith("dist-newstyle/")]
    if cabals and all([not re_find("(?im)^\\s*test-suite\\s", read(f)) for f in cabals]):
        note("cabal", "no test suites")
        return

    # the package's own test suites (`all:tests` in the project's package, flags still apply)
    sh("cabal test --enable-tests $flags all:tests", flags = o.flags)

# the built executables -> $out/bin
def _install(c):
    o = c.options.cabal
    mkdir(c.out + "/bin")
    for e in o.exes:
        # list-bin takes exactly one target
        built = sh_out("cabal list-bin $flags exe:$e", flags = o.flags).strip()
        cp(built, "%s/bin/%s" % (c.out, e))

cabal = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
