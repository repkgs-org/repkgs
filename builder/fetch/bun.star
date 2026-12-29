# Producer for fetch.bunDeps { source, root? }.
#
# bun.lock (text JSONC, lockfileVersion >= 1) maps each resolved package to
#   ["name@version", "<registry url or empty>", {metadata}, "sha512-…"]
# Registry packages become builtin:fetchurl derivations fixed by that integrity and are unpacked
# into the output: { p/<name>@<version>/…, index.json [{id, dir}] }. builder/bun.star links those
# directories into $BUN_INSTALL_CACHE_DIR under the names bun expects (builder/systems/bun-cache.ts).
# workspace: entries are the project itself; github:/git:/file: ones carry no hash and are rejected.
load("./dyn-drv.star", "collect", "fetchurls", "json_file", "lock_path", "uniq_by")
load("./npm-registry.star", "flat_name", "split_id", "tarball_url")

def main():
    entries = lock_entries(read_jsonc(read(lock_path("bun.lock")))["packages"])
    unhashed = [e["id"] for e in entries if not e["integrity"] and "@workspace:" not in e["id"]]
    if unhashed:
        fail("bunDeps: bun.lock has no integrity for %s (git/github/file dependencies)" % ", ".join(unhashed))
    rows = []
    for e in uniq_by([e for e in entries if e["integrity"]], "id"):
        name, version = split_id(e["id"])
        flat = flat_name(name)
        rows.append(dict(
            id = e["id"],
            dir = "p/%s@%s" % (flat, version),
            file = "%s-%s.tgz" % (flat, version),
            url = tarball_url(name, version, e["registry"]),
            integrity = e["integrity"],
        ))
    fetched = fetchurls(rows)
    layout = [dict(unpack = p["out"], to = p["dir"]) for p in fetched]
    layout.append(json_file("index.json", [dict(id = p["id"], dir = p["dir"]) for p in fetched]))
    collect("bun-deps", layout, [p["drv"] for p in fetched])

# [{id, registry, integrity}]. integrity is None without a sha512: workspace members are just
# ["name@workspace:path"], and git and file dependencies have another last field
def lock_entries(packages):
    entries = []
    for e in packages.values():
        last = e[-1]
        hashed = type(last) == "string" and last.startswith("sha512-")
        entries.append(dict(id = e[0], registry = e[1] if len(e) > 1 else "", integrity = last if hashed else None))
    return entries

# bun writes trailing commas but no comments
def read_jsonc(text):
    return from_json(re_sub(",(\\s*[}\\]])", "${1}", text))
