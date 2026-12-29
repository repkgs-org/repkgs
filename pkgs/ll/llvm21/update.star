# uptrack hook. The LLVM major is zig's choice: cmake/Findllvm.cmake of the pinned zig says
# "expected LLVM <N>.x", and only releases of that major are candidates.
load("datasource.star", "versions")
load("http.star", "DAY", "http_cached")
load("purl.star", "purl_parse")

def resolve(pkg):
    zig = from_toml(read(pkg["dir"] + "/../../zi/zig/sources.toml"))["pin"]["version"]
    url = "https://codeberg.org/ziglang/zig/raw/tag/%s/cmake/Findllvm.cmake" % zig
    r = http_cached(url, DAY)
    if r.status != 200:
        fail("GET %s → %d" % (url, r.status))
    major = re_find("expected LLVM ([0-9]+)\\.x", r.body)[1]
    purl = purl_parse(pkg["upstream"]["purl"])
    purl["qualifiers"]["releases"] = 100
    return [v for v in versions(purl) if v["version"].split(".")[0] == major]
