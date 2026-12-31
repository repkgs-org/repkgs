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
        fail("hexDeps: %s has non-hex entries:" % lock, *[m[1] for m in foreign])

# "app": {:hex, :name, "version", "inner", [tools], [deps], "hexpm", "outer"} -> [(name, version, outer)]
def mix_lock(text):
    refuse("mix.lock", re_find_all('"(\\w+)": \\{:(?:git|path)\\b', text))
    hex = re_find_all('\\{:hex, :(\\w+), "([^"]+)", "[0-9a-f]{64}",.*?"hexpm", "([0-9a-f]{64})"\\}', text)
    return [m[1:] for m in hex]

# {<<"app">>,{pkg,<<"name">>,<<"version">>},_} in the first term, {<<"app">>, <<"SHA">>} under
# pkg_hash_ext. rebar3 wraps entries of the first term over 80 columns
def rebar_lock(text):
    # the name is empty for an entry that is not a pkg
    pkgs = re_find_all('\\{<<"([^"]+)">>,\\s*\\{(?:pkg,\\s*<<"([^"]+)">>,\\s*<<"([^"]+)">>)?', text)
    refuse("rebar.lock", [m for m in pkgs if not m[2]])
    ext = re_find("(?s)\\{pkg_hash_ext,\\[(.*?)\\]\\}", text)
    hashes = {m[1]: m[2].lower() for m in re_find_all('\\{<<"([^"]+)">>, <<"([0-9A-F]{64})">>\\}', ext[1] if ext else "")}
    unhashed = [m[2] for m in pkgs if m[1] not in hashes]
    if unhashed:
        fail("hexDeps: rebar.lock has no pkg_hash_ext (rebar3 >= 3.14) for:", *unhashed)
    return [(m[2], m[3], hashes[m[1]]) for m in pkgs]
