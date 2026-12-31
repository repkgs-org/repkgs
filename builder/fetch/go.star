# Producer for fetch.goModules { source, root?, locks?, libs? }.
#
# go.sum names every module version but its h1: hashes are over a file tree, not a file, so the
# .mod/.zip sha256s come from the repo-wide locks/go.toml (`uptrack lock` fills it from
# proxy.golang.org). Each becomes a builtin:fetchurl; the output lays this package's subset out as
# a GOPROXY=file:// tree, <module>/@v/<version>.{info,mod,zip}. Edits to the shared table that do
# not touch this package's modules leave the output unchanged.
load("./dyn-drv.star", "collect", "fetchurls", "json_file", "lines", "lock_path", "uniq_by")

PROXY = "https://proxy.golang.org"

def main():
    table = from_toml(read(getenv("locks")))["go"]
    modules = go_sum(read(lock_path("go.sum")))
    missing = [m["key"] for m in modules if m["key"] not in table]
    if missing:
        fail("goModules: %d modules not in locks/go.toml (`uptrack lock <pkg>` adds them):" % len(missing), *missing[:5])

    # .mod and .zip for each module version, plus the <version>.info the proxy protocol also wants
    rows = []
    infos = []
    for m in modules:
        dir = proxy_case(m["path"]) + "/@v/"
        for ext, sri in table[m["key"]].items():
            file = proxy_case(m["version"]) + "." + ext
            rows.append(dict(to = dir + file, file = m["path"] + "-" + file, url = PROXY + "/" + dir + file, integrity = sri))
        infos.append(json_file(dir + proxy_case(m["version"]) + ".info", dict(Version = m["version"])))
    files = fetchurls(rows)
    collect("go-modules", [dict(link = f["out"], to = f["to"]) for f in files] + infos, [f["drv"] for f in files])

# [{key: "path@version", path, version}], one per module version (go.sum lists most twice: tree and /go.mod)
def go_sum(text):
    rows = []
    for line in lines(text):
        if line:
            path, version = line.split(" ")[:2]
            version = version.removesuffix("/go.mod")
            rows.append(dict(key = path + "@" + version, path = path, version = version))
    return uniq_by(rows, "key")

# the proxy's case encoding for module paths and versions (v1.0.0-RC1): "github.com/BurntSushi" -> "github.com/!burnt!sushi"
def proxy_case(path):
    return re_sub("([A-Z])", "!${1}", path).lower()
