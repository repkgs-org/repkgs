# Producer for fetch.npmDeps { source, root?, lockFile? }: every registry package in a
# package-lock.json (v2/v3) has `resolved` (tarball URL) and `integrity` (SRI), so each becomes a
# builtin:fetchurl fixed by that very hash. The collector writes a package-lock.json whose
# `resolved` point at the store tarballs; npm.star drops it in and `npm ci --offline` verifies
# integrity itself.
load("./dyn-drv.star", "collect", "fetchurls", "json_file", "lock_path", "uniq_by", "url_path")

# bundled deps have no `resolved`, workspace links resolve to a directory
def is_remote(entry):
    return entry.get("resolved") != None and entry.get("link") != True

def remote_entries(packages):
    return {key: e for key, e in packages.items() if is_remote(e)}

# `resolved` of fetched entries pointed at the store tarballs
def relock(packages, by_url):
    return {
        key: e | dict(resolved = "file:" + by_url[e["resolved"]]) if is_remote(e) else e
        for key, e in packages.items()
    }

def main():
    lock = from_json(read(lock_path("package-lock.json")))
    if lock.get("lockfileVersion", 1) < 2:
        fail("npmDeps: package-lock.json v1 is not supported (run `npm i --lockfile-version 3`)")

    # everything fetched needs `integrity`
    remote = remote_entries(lock["packages"])
    foreign = [key for key, e in remote.items() if not re_find("^https?://", e["resolved"])]
    if foreign:
        fail("npmDeps: unsupported `resolved` (git/file) for:", *foreign)
    unhashed = [key for key, e in remote.items() if e.get("integrity") == None]
    if unhashed:
        fail("npmDeps: no `integrity` for:", *unhashed)

    # the same tarball can appear under several node_modules paths: fetch once per URL
    rows = [
        dict(url = e["resolved"], integrity = e["integrity"], file = url_path(e["resolved"]).split("/")[-1])
        for e in remote.values()
    ]
    fetched = fetchurls(uniq_by(rows, "url"))
    by_url = {f["url"]: f["out"] for f in fetched}
    new_lock = {
        key: relock(value, by_url) if key == "packages" else value
        for key, value in lock.items()
        if key != "dependencies"
    }

    # structured attrs: the lock is far beyond execve's env limit
    collect("npm-deps", [json_file("package-lock.json", new_lock)], [f["drv"] for f in fetched])
