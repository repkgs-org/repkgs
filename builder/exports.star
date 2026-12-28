# nix-support/exports.json: what a package offers dependents (include, lib, pkgconfig, aclocal dirs relative
# to its root, libs, env, propagate), read with defaults from the tree and written by finish.
# env.star turns the closure of these into search paths. In nix-support/ because `nix profile` and
# nixpkgs' buildEnv skip that directory: at the root, any two packages would clash on it
load("./names.star", "linkable_libs")

def exports_file(root):
    return root + "/nix-support/exports.json"

# a package's exports with defaults filled in, as a dict in the order of the file
def _read(p):
    f = exports_file(p)
    e = from_json(read(f)) if exists(f) else {}
    existing = lambda *rels: [d for d in rels if exists(p + "/" + d)]
    store = p.rpartition("/")[0]
    expand = lambda s: s.replace("{root}", p).replace("{store}", store) if type(s) == "string" else s
    get = lambda k, default: default if e.get(k) == None else e[k]
    return dict(
        # package name as build systems key on it (sys-libs.star, dep_root); the store name is <hash>-<name>[-<platform>]
        name = get("name", re_sub("-(x86_64|aarch64|riscv64|loongarch64|powerpc64le)-[\\w-]+$", "", p.split("/")[-1][33:])),
        includeDirs = get("includeDirs", existing("include")),
        libDirs = get("libDirs", existing("lib")),
        libs = get("libs", []),
        pkgconfigDirs = get("pkgconfigDirs", existing("lib/pkgconfig", "share/pkgconfig")),
        aclocalDirs = get("aclocalDirs", existing("share/aclocal")),
        # `{root}` in values: this package's own store path (kept relative in exports.json so the output stays relocatable)
        env = {k: expand(v) for k, v in get("env", {}).items()},
        propagate = get("propagate", []),
        # PE: what RUNPATH would record (builder/launchers.star)
        dllDirs = [expand(d) for d in get("dllDirs", [])],
    )

# the same for a dependency: struct(root, name, includeDirs, libDirs, …)
def exports_of(p):
    return struct(root = p, **_read(p))

# dependencies plus everything they `propagate`, breadth first, each once
def dep_closure(roots):
    found = {}

    def next(p):
        found[p] = exports_of(p)
        return found[p].propagate

    return [found[p] for p in closure(roots, next)]

# absolute directories of one exports field (libDirs, includeDirs, …) across dependencies
def dep_dirs(deps, field):
    return [d.root + "/" + rel for d in deps for rel in getattr(d, field)]

# exports.json: spec.exports over the defaults, exports = false: nothing to link against
def write_exports(out, spec, platform, deps):
    own = spec.get("exports")
    if own == False:
        own = {k: [] for k in ("includeDirs", "libDirs", "libs", "pkgconfigDirs", "aclocalDirs")}
    e = _read(out) | dict(libs = linkable_libs(platform, out + "/lib")) | (own or {}) | dict(name = spec["name"])
    e["propagate"] = _uniq(e["propagate"] + _required_deps(out, deps, e))
    store = getenv("NIX_STORE")
    if e["dllDirs"]:
        e["dllDirs"] = [d.replace(out, "{root}").replace(store, "{store}") for d in e["dllDirs"]]
    else:
        e.pop("dllDirs")
    mkdir(out + "/nix-support")
    write(exports_file(out), to_json(e, indent = 2))

def _uniq(items):
    return list({i: None for i in items})

# dependencies our .pc files (Requires) and cmake configs (find_dependency) name: a consumer
# needs those on its search paths too. Names no dependency provides are optional backends
# (curl: GnuTLS) or our own sibling .pc files
def _required_deps(out, deps, e):
    names = {}
    for d in e["pkgconfigDirs"]:
        for f in glob("%s/%s/*.pc" % (out, d)):
            for _, line in re_find_all("(?m)^Requires(?:\\.private)?:[ \\t]*(.*)", read(f)):
                for n in re_sub("[,\\s]+", " ", line).split(" "):
                    if re_find("^[A-Za-z_][\\w.+-]*$", n):
                        names[(n + ".pc").lower()] = True
    for f in glob(out + "/lib/cmake/**/*.cmake"):
        for _, n in re_find_all("find_dependency\\s*\\(\\s*([\\w-]+)", read(f)):
            names[n.lower()] = True
    if not names:
        return []

    # <dep>/{lib,share}/pkgconfig/<name>.pc and <dep>/{lib,share}/cmake/<Name>
    def provides(root):
        found = glob(root + "/*/pkgconfig/*.pc") + glob(root + "/*/cmake/*") + glob(root + "/*/cmake/*", dirs = True)
        return any([f.split("/")[-1].lower() in names for f in found])

    return sorted([d.root for d in deps if d.root != out and provides(d.root)])
