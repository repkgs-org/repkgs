# Producer for fetch.hexDeps { source, root? }: mix.lock or rebar.lock -> one builtin:fetchurl
# per package (both locks carry repo.hex.pm's outer tarball sha256), laid out as Hex's cache:
# packages/hexpm/<name>-<version>.tar
load("./dyn-drv.star", "collect", "fetchurls", "lock_path")

REPO = "https://repo.hex.pm/tarballs"

def main():
    mix = lock_path("mix.lock")
    pkgs = mix_lock(read(mix)) if exists(mix) else rebar_lock(read(lock_path("rebar.lock")))
    rows = []
    for name, version, sha256 in pkgs:
        file = "%s-%s.tar" % (name, version)
        rows.append(dict(file = file, url = REPO + "/" + file, sha256 = sha256))
    files = fetchurls(rows)
    collect("hex-deps", [dict(link = f["out"], to = "packages/hexpm/" + f["file"]) for f in files], [f["drv"] for f in files])

def refuse(lock, foreign):
    if foreign:
        fail("hexDeps: %s has non-hex entries:" % lock, *[name for _, name in foreign])

# "app": {:hex, :name, "version", "inner", [tools], [deps], "hexpm", "outer"} -> [(name, version, outer)]
def mix_lock(text):
    refuse("mix.lock", re_find_all('"(\\w+)": \\{:(?:git|path)\\b', text))
    hex = re_find_all('\\{:hex, :(\\w+), "([^"]+)", "[0-9a-f]{64}",.*?"hexpm", "([0-9a-f]{64})"\\}', text)
    return [m[1:] for m in hex]

# {<<"name">>,{pkg,<<"name">>,<<"version">>},_} in the first term, {<<"name">>, <<"SHA">>} under pkg_hash_ext
def rebar_lock(text):
    refuse("rebar.lock", re_find_all('\\{<<"([^"]+)">>,\\{(?:git|hg|path)\\b', text))
    ext = re_find("(?s)\\{pkg_hash_ext,\\[(.*?)\\]\\}", text)
    hashes = {m[1]: m[2].lower() for m in re_find_all('\\{<<"([^"]+)">>, <<"([0-9A-F]{64})">>\\}', ext[1] if ext else "")}
    pkgs = re_find_all('\\{pkg,<<"([^"]+)">>,<<"([^"]+)">>', text)
    return [(m[1], m[2], hashes[m[1]]) for m in pkgs if m[1] in hashes]
