# locks.toml [go] from a source tree's go.sum: every module version go.sum names, with the sha256
# of its proxy.golang.org .zip and .mod (go.sum's h1: is a hash over the zip's file list, not of
# the zip, so Nix cannot fix a download by it). fetch.goModules turns the lock into one
# builtin:fetchurl per file; `go` re-verifies h1: against go.sum when it reads them.

# module path as the proxy spells it: upper case -> !lower
def _escape(m):
    return re_sub("([A-Z])", "!${1}", m).lower()

def _prefetch(url):
    return from_json(sh_out("nix store prefetch-file --json --hash-type sha256 $url"))["hash"]

# {"<module>@<version>": {mod: sri, zip?: sri}} for the go.sum under `folder`. `old` is the previous
# lock: hashes already there are not fetched again (another package may have recorded the
# module mod-only; the zip is added when this go.sum needs it)
def lock(folder, old):
    # go.sum lists h1 for go.mod alone when only the module graph needed it: no zip then
    zips = {}
    for line in read(folder + "/go.sum").splitlines():
        if line:
            mod, ver = line.split(" ")[:2]
            key = (mod, ver.removesuffix("/go.mod"))
            zips[key] = zips.get(key, False) or not ver.endswith("/go.mod")

    def one(item):
        (mod, ver), zip = item
        key = mod + "@" + ver
        prev = old.get(key, {})
        base = "https://proxy.golang.org/%s/@v/%s" % (_escape(mod), _escape(ver))
        val = {"mod": prev.get("mod") or _prefetch(base + ".mod")}
        if prev.get("zip") or zip:
            val["zip"] = prev.get("zip") or _prefetch(base + ".zip")
        if val != prev:
            log("  " + key)
        return key, val

    return dict(sorted(par(one, zips.items(), 8)))
