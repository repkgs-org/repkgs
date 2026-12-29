load("../beam.star", "install_escript", "unpack")
load("../build-cache.star", "key", "restore_dir", "store_dir")
load("../core.star", "base", "note", "project_dir", "tool_root")

# mix at MIX_ENV=prod with deps/ unpacked from fetch.hexDeps, the way `mix deps.get` leaves it:
# deps/<app>/ plus a .hex manifest Hex.SCM.lock_status accepts ("name,version,inner,repo").
# deps.get itself would want registry entries offline. Compiled deps round-trip through the cache
OPTIONS = {
    "escript": {"default": [], "doc": "escripts `mix escript.build` writes, installed into bin/. Empty: a mix release"},
    "flags": {"default": [], "doc": "extra arguments for mix compile"},
}

def _setup(c):
    o = c.options.mix
    setenv(
        MIX_ENV = "prod",
        MIX_HOME = c.build + "/mix-home",
        MIX_ARCHIVES = tool_root("hex") + "/lib/archives",
        MIX_REBAR3 = which("rebar3") or "",
        MIX_OS_DEPS_COMPILE_PARTITION_COUNT = c.njobs,
        HEX_HOME = c.build + "/hex-home",
        HEX_OFFLINE = "1",
        ERL_AFLAGS = "+B",
        LANG = "C.UTF-8",
        ERL_COMPILER_OPTIONS = "deterministic",  # no absolute paths or times in .beam files
    )

    # "app": {:hex, :package, "version", "inner", …}
    lock = re_find_all('"(\\w+)": \\{:hex, :(\\w+), "([^"]+)", "([0-9a-f]{64})"', read("mix.lock"))
    for _, app, name, version, inner in lock:
        unpack("%s/packages/hexpm/%s-%s.tar" % (o.deps, name, version), "deps/" + app)
        write("deps/%s/.hex" % app, "%s,%s,%s,hexpm" % (name, version, inner))
    k = key(c, "mix-deps/" + base(o.deps), [])
    note("mix-deps", "restored" if restore_dir(c, k, "_build/prod/lib") else "cold")
    sh("mix deps.compile --skip-umbrella-children")
    store_dir(c, k, "_build/prod/lib")

def _workdir(c):
    return project_dir(c, "mix")

def _build(c):
    sh("mix compile --no-deps-check $flags", flags = c.options.mix.flags)

# opt-in ("mix.test" in phases): test-only deps are usually not fetched at MIX_ENV=prod
def _test(c):
    sh("mix test --no-deps-check")

def _install(c):
    o = c.options.mix
    if not o.escript:
        rel = "%s/lib/%s" % (c.out, c.spec["name"])
        sh("mix release --overwrite --path $rel")
        mkdir(c.out + "/bin")
        for f in glob(rel + "/bin/*"):
            if not base(f).startswith("."):
                ln("-s", "../lib/%s/bin/%s" % (c.spec["name"], base(f)), c.out + "/bin/")
    else:
        sh("mix escript.build --no-deps-check")
        for e in o.escript:
            install_escript(c, e)

mix = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
