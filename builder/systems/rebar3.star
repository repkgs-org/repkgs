load("../beam.star", "install_escript", "unpack")
load("../build-cache.star", "key", "restore_dir", "store_dir")
load("../core.star", "base", "note", "project_dir")

# rebar3 with the locked Hex packages as _checkouts/, which it takes over the lock without
# asking a registry. Compiled deps round-trip through the cache
OPTIONS = {
    "flags": {"default": [], "doc": "extra arguments for rebar3 compile"},
}

def _key(c):
    return key(c, "rebar3-deps/" + base(c.options.rebar3.deps), [])

def _setup(c):
    o = c.options.rebar3
    setenv(
        HOME = c.build,
        REBAR_CACHE_DIR = c.build + "/rebar3-cache",
        REBAR_OFFLINE = "1",
        ERL_AFLAGS = "+B",
        LANG = "C.UTF-8",
        ERL_COMPILER_OPTIONS = "deterministic",
    )
    for tar in glob(o.deps + "/packages/hexpm/*.tar"):
        # <name>-<version>.tar: hex names are [a-z0-9_], versions may have hyphens (2.0.0-rc.2)
        unpack(tar, "_checkouts/" + re_sub("-\\d[^/]*$", "", base(tar)))
    note("rebar3-deps", "restored" if restore_dir(c, _key(c), "_build/default/checkouts") else "cold")

def _workdir(c):
    return project_dir(c, "rebar3")

def _build(c):
    sh("rebar3 compile $flags", flags = c.options.rebar3.flags)
    store_dir(c, _key(c), "_build/default/checkouts")

# opt-in ("rebar3.test" in phases): the test profile's deps are not in rebar.lock
def _test(c):
    sh("rebar3 eunit")

def _install(c):
    sh("rebar3 escriptize")
    for f in glob("_build/default/bin/*"):
        install_escript(c, f)

rebar3 = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
