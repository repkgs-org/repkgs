# Producer for fetch.pnpmDeps { source, root? }: pnpm-lock.yaml v9 lists every registry package
# under `packages:` as `name@version` with `resolution.integrity` (SRI); the tarball URL is the
# registry's canonical one unless `resolution.tarball` says otherwise. Each becomes a
# builtin:fetchurl fixed by that hash, laid out as a registry mirror (registry/<url path>) that
# pnpm.star installs from with registry=file:/… --offline: pnpm derives the same paths from the lock.
load("./dyn-drv.star", "collect", "fetchurls", "lock_path", "uniq_by", "url_path")
load("./npm-registry.star", "split_id", "tarball_url")

def main():
    lock = from_yaml(read(lock_path("pnpm-lock.yaml")))
    v = str(lock.get("lockfileVersion", "0"))
    if not v.startswith("9."):
        fail("pnpmDeps: pnpm-lock.yaml version %s, only 9.x is supported (pnpm >= 9)" % v)
    rows = []
    foreign = []
    for id, p in (lock.get("packages") or {}).items():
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
