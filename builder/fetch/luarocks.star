# Producer for fetch.luaRocksSet { locks? }: the set's rock versions (locks/luarocks.toml, `uptrack
# lock` maintains it) as a directory luarocks reads as a rocks server: <name>-<version>.src.rock
# files plus the manifest-<lua major.minor> naming exactly those. One version per rock, so `luarocks make` against it
# resolves every range to the locked version or fails loudly.
load("./dyn-drv.star", "collect", "fetchurls")

LUAROCKS = "https://luarocks.org"

def main():
    table = from_toml(read(getenv("locks")))["luarocks"]
    rows = []
    for name, e in table.items():
        file = "%s-%s.src.rock" % (name, e["version"])
        rows.append(dict(file = file, url = LUAROCKS + "/" + file, integrity = e["sha256"]))
    files = fetchurls(rows)
    manifest = "\n".join(
        ["commands = {}", "modules = {}", "repository = {"] +
        ['   ["%s"] = { ["%s"] = { { arch = "src" } } },' % (name, e["version"]) for name, e in table.items()] +
        ["}"],
    )
    log("luaRocksSet: %d rocks" % len(table))
    layout = [dict(link = f["out"], to = f["file"]) for f in files]
    layout.append(dict(write = manifest, to = "manifest-" + ".".join(getenv("luaVersion").split(".")[:2])))
    collect("luarocks-set", layout, [f["drv"] for f in files])
