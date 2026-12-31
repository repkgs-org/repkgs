# Derivation entry point: `rig run.star RECIPE`. Export the structured attrs as environment (lists
# space-joined, that is how recipes split them), run main of the recipe in this process, print the
# compile-cache summary, then clear group/other write bits on $out (the sandbox umask leaves them
# set, the daemon rejects that).
def main():
    attrs = from_json(read(getenv("NIX_ATTRS_JSON_FILE")))
    env = {
        k: " ".join([str(i) for i in v]) if type(v) == "list" else v
        for k, v in attrs.items()
        if k not in ("outputs", "args", "builder") and v != None
    }
    env["out"] = attrs["outputs"]["out"]
    env["JIG_LOG"] = getenv("NIX_BUILD_TOP") + "/jig.log"
    setenv(JIG_STORE_ROOTS = _store_roots(env), **env)
    load_module(args[0]).main()
    _cache_summary()
    chmod("-R", "go-w", getenv("out"))

# content-identity compile cache (default.nix `common`): every store path handed to the recipe, and
# whatever a sysroot links to, is a root that headers in a depfile may resolve into
def _store_roots(env):
    store = getenv("NIX_STORE", "/nix/store") + "/"
    roots = [v for v in env.values() if type(v) == "string" and store in v]
    via_sysroot = env.get("sysroot", "/none") + "/roots"
    return " ".join(roots + ([read(via_sysroot)] if exists(via_sysroot) else []))

# tool<TAB>outcome<TAB>subject<TAB>ms, as _cache_summary of builder/finish.star reads it
def _cache_summary():
    file = getenv("JIG_LOG")
    if not exists(file):
        return
    kinds = {}
    for l in read(file).splitlines():
        kind = l.split("\t")[1]
        if kind != "query":
            kinds[kind] = kinds.get(kind, 0) + 1
    log("== cache: " + " ".join(["%s=%d" % k for k in kinds.items()]))
