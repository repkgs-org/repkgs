# Locked third-party packages that link a C library, per ecosystem: which package of ours provides
# it (`pkg`) and how the build is told to use it instead of a bundled copy (`env`, plus `tags` for
# go and `flags` for bundler; `{root}` stands for the library's store path).
#
# Decided when the package is pinned: uptrack looks the lock files of the tree it just hashed up
# here (`wanted`) and writes `sys = [..]` into [pin] of sources.toml, nix/package.nix makes those
# dependencies. At build time the build-system module applies `env_for`/`go_tags`/
# `gem_build_flags` for the libraries present and `check`s the lock still agrees with sys.
#
# Explicit on purpose: linking a system library is a decision. Packages that only ever vendor
# (ring, aws-lc-sys, modernc.org/sqlite) or are plain OS bindings have no entry.
# The tables are builder/sys-libs.json (nix/python.nix reads the python one too): per ecosystem,
# locked name -> {pkg, env, …}. python entries may lack `pkg` and carry `tools` (build programs
# by package name) and `configSettings` for the sdist build

TABLES = from_json(read(beside("sys-libs.json")))

# --- lock side: uptrack writes [pin] sys, the build checks it --------------------------------------

LOCKS = {"cargo": "Cargo.lock", "go": "go.sum", "python": "uv.lock", "gems": "Gemfile.lock"}

# package names in a lock file
def _locked(ecosystem, f):
    text = read(f)
    if ecosystem in ("cargo", "python"):
        return [p["name"] for p in from_toml(text).get("package", [])]
    if ecosystem == "go":
        return [l.split(" ")[0] for l in text.splitlines() if l]
    return [m[1] for m in re_find_all("(?m)^    ([A-Za-z0-9_.-]+) \\(", text)]

# our packages the locked `names` of one ecosystem can link, sorted
def wanted_for(ecosystem, names):
    names = set(names)
    return sorted(set([e["pkg"] for n, e in TABLES[ecosystem].items() if n in names and e.get("pkg")]))

# our packages the lock files in `dir` can link, sorted: what [pin] sys should say
def wanted(dir):
    found = [(eco, dir + "/" + f) for eco, f in LOCKS.items()]
    return sorted(set([p for eco, f in found if exists(f) for p in wanted_for(eco, _locked(eco, f))]))

# build time: the lock can link libraries [pin] sys does not name -> the pin is stale. None: no
# sources.toml, dependencies are by hand. (Names the set lacks on this platform are fine:
# nix/package.nix drops those and the locked package vendors)
def check(dir, sys):
    check_names(wanted(dir), sys, "rehash")

def check_names(wanted, sys, cmd):
    missing = [n for n in wanted if n not in sys] if sys != None else []
    if missing:
        fail("sys-libs: the lock can link %s, missing from [pin] sys in sources.toml. `repkgs update %s <pkg>` rewrites it" % (", ".join(missing), cmd))

# python packages that build from sdist whenever they appear (fetch/pypi.star)
def sdist_packages():
    return [locked for locked, e in TABLES["python"].items() if e.get("pkg") != None]

# --- builder side (cargo.star, go.star, bundler.star, pyapp.star): configure for the libraries present ----

# (locked name, entry, root) of `ecosystem` whose library is among `deps` (c.deps)
def _active(ecosystem, deps):
    roots = {d.name: d.root for d in deps}
    return [(n, e, roots[e["pkg"]]) for n, e in TABLES[ecosystem].items() if e.get("pkg") in roots]

# env vars from the matching entries, {root} replaced by the library's store path
def env_for(ecosystem, deps):
    return {k: v.replace("{root}", root) for _, e, root in _active(ecosystem, deps) for k, v in e["env"].items()}

# go: build tags that switch a module to the system library
def go_tags(deps):
    return list({t: None for _, e, _ in _active("go", deps) for t in e.get("tags") or []})

# bundler: gem -> `bundle config build.<gem>` argument string
def gem_build_flags(deps):
    return {n: " ".join([f.replace("{root}", root) for f in e["flags"]]) for n, e, root in _active("gems", deps) if e.get("flags")}
