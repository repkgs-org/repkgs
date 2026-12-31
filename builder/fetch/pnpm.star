# Producer for fetch.pnpmDeps { source, root? }: pnpm-lock.yaml v9 lists every registry package
# under `packages:` as `name@version` with `resolution.integrity` (SRI); the tarball URL is the
# registry's canonical one unless `resolution.tarball` says otherwise. Each becomes a
# builtin:fetchurl fixed by that hash, laid out as a registry mirror (registry/<url path>) that
# pnpm.star installs from with registry=file:/… --offline: pnpm derives the same paths from the lock.
load("./dyn-drv.star", "collect", "fetchurls", "lock_path", "uniq_by", "url_path")
load("./npm-registry.star", "split_id", "tarball_url")

# {id: entry} of what `pnpm install` takes from the registry. pnpm 11 can write two documents. The last
# one is the project's lock. The first one locks pnpm itself, which we do not need, and the
# configDependencies, which `pnpm install` reads together with their optionalDependencies
def locked_packages(text):
    # `---` at the start of a line is always the mark between two documents, also in a block of text
    docs = [from_yaml(d) or {} for d in re_sub("(?m)^---[ \\t\\r]*$", "\x00", text).split("\x00") if d.strip()]
    if len(docs) > 2:
        fail("pnpmDeps: pnpm-lock.yaml has %d documents, 1 or 2 are supported" % len(docs))
    env, lock = ([{}, {}] + docs)[-2:]
    v = str(lock.get("lockfileVersion", "0"))
    if not v.startswith("9."):
        fail("pnpmDeps: pnpm-lock.yaml version %s, only 9.x is supported (pnpm >= 9)" % v)
    config = ((env.get("importers") or {}).get(".") or {}).get("configDependencies") or {}
    wanted = ["%s@%s" % (name, d["version"]) for name, d in config.items()]
    snapshots = env.get("snapshots") or {}
    for id in list(wanted):
        optional = (snapshots.get(id) or {}).get("optionalDependencies") or {}
        wanted += ["%s@%s" % o for o in optional.items()]
    extra = {id: p for id, p in (env.get("packages") or {}).items() if id in wanted}
    return (lock.get("packages") or {}) | extra

def main():
    rows = []
    foreign = []
    for id, p in locked_packages(read(lock_path("pnpm-lock.yaml"))).items():
        resolution = p.get("resolution") or {}
        if resolution.get("integrity") == None:
            foreign.append(id)
            continue
        url = resolution.get("tarball") or tarball_url(*split_id(id))
        rows.append(dict(file = url_path(url).lstrip("/"), url = url, integrity = resolution["integrity"]))
    if foreign:
        fail("pnpmDeps: no integrity (git/file/directory resolution) for:", *foreign)
    fetched = fetchurls(uniq_by(rows, "file"))
    collect("pnpm-deps", [dict(link = f["out"], to = "registry/" + f["file"]) for f in fetched], [f["drv"] for f in fetched])
